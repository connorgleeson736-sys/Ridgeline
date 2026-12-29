//! The renderer as a native app drives it, shared by the Android (android.rs, JNI)
//! and iOS (ios.rs, C) bridges: sessions (a drawing surface and its renderer) and
//! every engine call, taking packed byte buffers. A bridge only unwraps its
//! platform's arguments (a JNI direct buffer; a C pointer and length) into a Buf,
//! so both apps run exactly the same code.
use super::*;
use std::sync::{
    Mutex, OnceLock,
    atomic::{AtomicU64, Ordering},
};

/// A byte buffer handed over by a bridge: a JNI direct buffer's memory, or a C
/// pointer and length. Invalid when the platform could not provide it (the call then
/// fails as it did when JNI could not read the buffer).
#[derive(Clone, Copy)]
pub(crate) struct Buf {
    ptr: *mut u8,
    len: usize,
    valid: bool,
    null: bool,
}
impl Buf {
    /// No buffer (a null argument).
    pub(crate) const NULL: Buf = Buf { ptr: std::ptr::null_mut(), len: 0, valid: false, null: true };
    /// A buffer the platform could not read.
    pub(crate) const INVALID: Buf = Buf { ptr: std::ptr::null_mut(), len: 0, valid: false, null: false };
    /// [len] bytes at [ptr] (a null pointer gives NULL).
    pub(crate) fn new(ptr: *mut u8, len: usize) -> Buf {
        if ptr.is_null() { Buf::NULL } else { Buf { ptr, len, valid: true, null: false } }
    }
    pub(crate) fn is_null(&self) -> bool {
        self.null
    }
}
#[derive(Debug)]
pub(crate) struct BridgeError;
/// Reads a Buf the way the calls read JNI direct buffers (they keep those calls).
pub(crate) struct Env;
impl Env {
    pub(crate) fn get_direct_buffer_capacity(&self, b: &Buf) -> Result<usize, BridgeError> {
        if b.valid { Ok(b.len) } else { Err(BridgeError) }
    }
    pub(crate) fn get_direct_buffer_address(&self, b: &Buf) -> Result<*mut u8, BridgeError> {
        if b.valid && !b.ptr.is_null() { Ok(b.ptr) } else { Err(BridgeError) }
    }
}

#[cfg(target_os = "android")]
#[link(name = "log")]
unsafe extern "C" {
    fn __android_log_write(
        priority: i32,
        tag: *const std::ffi::c_char,
        text: *const std::ffi::c_char,
    ) -> i32;
}
/// The renderer's messages: Android's log; elsewhere standard error (Xcode's console).
pub(crate) fn log(message: &str) {
    #[cfg(target_os = "android")]
    if let Ok(text) = std::ffi::CString::new(message) {
        unsafe {
            __android_log_write(4, c"RidgelineNative".as_ptr(), text.as_ptr());
        }
    }
    #[cfg(not(target_os = "android"))]
    eprintln!("RidgelineNative: {message}");
}

/// A platform's drawing surface (an Android window, an iOS Metal layer): the wgpu
/// instance for a backend, and the surface on it, made again when it is lost.
pub(crate) trait SurfaceSource: Send {
    fn instance(&self, backend: wgpu::Backends) -> wgpu::Instance;
    /// # Safety
    /// The platform surface must outlive the returned surface (the session keeps the source).
    unsafe fn surface(&self, instance: &wgpu::Instance) -> Result<wgpu::Surface<'static>, String>;
    fn boxed(&self) -> Box<dyn SurfaceSource>;
}

fn configure_surface(
    surface: &wgpu::Surface<'_>,
    renderer: &Renderer,
    config: &wgpu::SurfaceConfiguration,
) -> Result<(), String> {
    let scope = renderer
        .device
        .push_error_scope(wgpu::ErrorFilter::Validation);
    surface.configure(&renderer.device, config);
    match pollster::block_on(scope.pop()) {
        Some(error) => Err(error.to_string()),
        None => Ok(()),
    }
}
pub(crate) struct Session {
    pending_frame: Option<wgpu::SurfaceTexture>,
    presentation: crate::presentation::Presentation,
    acquire_ns: u64,
    latch_ns: u64,
    submitted_revision: u64,
    surface: Option<wgpu::Surface<'static>>,
    instance: wgpu::Instance,
    device_lost: std::sync::Arc<std::sync::atomic::AtomicBool>,
    renderer: Renderer,
    config: wgpu::SurfaceConfiguration,
    /// Dropped after the surface (fields drop in order): the platform surface it draws to.
    source: Box<dyn SurfaceSource>,
}
static STATES: OnceLock<Mutex<HashMap<u64, Session>>> = OnceLock::new();
static NEXT: AtomicU64 = AtomicU64::new(1);
static PICKING: OnceLock<
    Mutex<HashMap<u64, std::sync::Arc<crate::picking_snapshot::PickingSnapshot>>>,
> = OnceLock::new();
fn picking()
-> &'static Mutex<HashMap<u64, std::sync::Arc<crate::picking_snapshot::PickingSnapshot>>> {
    PICKING.get_or_init(|| Mutex::new(HashMap::new()))
}

fn states() -> &'static Mutex<HashMap<u64, Session>> {
    STATES.get_or_init(|| Mutex::new(HashMap::new()))
}
pub(crate) fn recover_poisoned_state() {
    if !states().is_poisoned() {
        return;
    }
    if let Err(poisoned) = states().lock() {
        let mut guard = poisoned.into_inner();
        guard.clear();
        states().clear_poison();
        log("Discarded interrupted GPU state; native renderer can be recreated");
    }
}
pub(crate) fn protect<T: Default>(f: impl FnOnce() -> T) -> T {
    std::panic::catch_unwind(std::panic::AssertUnwindSafe(f)).unwrap_or_default()
}
static ARRAY_MODE: AtomicU64 = AtomicU64::new(0);
/// The backend that last worked (1 Vulkan, 2 GL): Android tries it first next time.
pub(crate) static PREFERRED_BACKEND: AtomicU64 = AtomicU64::new(0);
fn state_for_backend(
    source: &dyn SurfaceSource,
    w: i32,
    h: i32,
    backend: wgpu::Backends,
) -> Result<Session, String> {
    let instance = source.instance(backend);
    // SAFETY: the Session owns the source until after its Surface drops.
    let surface = unsafe { source.surface(&instance) }?;
    let selected = match ARRAY_MODE.load(Ordering::Relaxed) {
        1 => TextureBackend::Separate,
        2 => TextureBackend::Arrays,
        _ => TextureBackend::Auto,
    };
    let build = |backend| {
        pollster::block_on(Renderer::new_with_texture_backend(
            &instance,
            Some(&surface),
            None,
            w.max(1) as u32,
            h.max(1) as u32,
            MipmapMode::Auto,
            backend,
        ))
    };
    let renderer = match build(selected) {
        Ok(renderer) => renderer,
        Err(_) if selected == TextureBackend::Arrays => {
            log("Array texture startup unavailable; using compatibility textures");
            build(TextureBackend::Separate)?
        }
        Err(error) => return Err(error),
    };
    // Vulkan benefits from removing CPU submission stalls. GLES software-driver
    // timings varied/regressed between trials, so preserve its validated path.
    renderer.set_upload_batching(backend == wgpu::Backends::VULKAN || backend == wgpu::Backends::METAL);
    let config = wgpu::SurfaceConfiguration {
        usage: wgpu::TextureUsages::RENDER_ATTACHMENT,
        format: renderer.format,
        color_space: wgpu::SurfaceColorSpace::Auto,
        view_formats: vec![],
        alpha_mode: wgpu::CompositeAlphaMode::Auto,
        width: w.max(1) as u32,
        height: h.max(1) as u32,
        desired_maximum_frame_latency: if backend == wgpu::Backends::VULKAN {
            1
        } else {
            2
        },
        present_mode: wgpu::PresentMode::AutoVsync,
    };
    configure_surface(&surface, &renderer, &config)?;
    let device_lost = std::sync::Arc::new(std::sync::atomic::AtomicBool::new(false));
    let flag = device_lost.clone();
    renderer
        .device
        .set_device_lost_callback(move |reason, _message| {
            log(&format!("GPU device lost: {reason:?}"));
            flag.store(true, Ordering::Release);
        });
    let presentation = crate::presentation::Presentation::new(&renderer.device);
    Ok(Session {
        pending_frame: None,
        presentation,
        acquire_ns: 0,
        latch_ns: 0,
        submitted_revision: 0,
        surface: Some(surface),
        instance,
        device_lost,
        renderer,
        config,
        source: source.boxed(),
    })
}
fn restore_surface(state: &mut Session) -> Result<(), String> {
    state.surface.take();
    // SAFETY: as in state_for_backend.
    let surface = unsafe { state.source.surface(&state.instance) }?;
    configure_surface(&surface, &state.renderer, &state.config)?;
    state.surface = Some(surface);
    Ok(())
}
/// A session drawing to [source], with the first of [backends] that works: its
/// handle, or 0.
pub(crate) fn create(source: &dyn SurfaceSource, w: i32, h: i32, backends: &[wgpu::Backends]) -> i64 {
    protect(|| {
        recover_poisoned_state();
        let _ = crate::GPU_ERROR_REPORT.set(|text| log(&format!("GPU error: {text}")));
        let result = (|| -> Result<i64, String> {
            let mut selected = None;
            let mut errors = Vec::new();
            for &backend in backends {
                match state_for_backend(source, w, h, backend) {
                    Ok(state) => {
                        PREFERRED_BACKEND.store(
                            if backend == wgpu::Backends::GL { 2 } else { 1 },
                            Ordering::Relaxed,
                        );
                        log(&format!(
                            "Native surface ready: {backend:?}; cpu_mips={}",
                            state.renderer.uses_cpu_mips()
                        ));
                        selected = Some(state);
                        break;
                    }
                    Err(error) => errors.push(format!("{backend:?}: {error}")),
                }
            }
            let state = selected.ok_or_else(|| errors.join("; "))?;
            let id = NEXT.fetch_add(1, Ordering::Relaxed);
            states()
                .lock()
                .map_err(|_| "Native state poisoned")?
                .insert(id, state);
            Ok(id as i64)
        })();
        match result {
            Ok(id) => id,
            Err(e) => {
                log(&format!("Initialization failed: {e}"));
                0
            }
        }
    })
}
/// The renderer calls [wake] when GPU work it was waiting on completes (a frame
/// worth drawing): the app schedules one.
pub(crate) fn frame_wake(handle: i64, wake: crate::frame_work::Wake) {
    if let Ok(mut map) = states().lock() {
        if let Some(s) = map.get_mut(&(handle as u64)) {
            s.renderer.completion_wake.set(Some(wake));
        }
    }
}
fn acquire_state(s: &mut Session, w: i32, h: i32) -> i32 {
    s.pending_frame.take();
    if s.device_lost.load(Ordering::Acquire) {
        return -6;
    }
    if s.surface.is_none() && restore_surface(s).is_err() {
        return -4;
    }
    if w < 1 || h < 1 {
        return 0;
    }
    if s.config.width != w as u32 || s.config.height != h as u32 {
        s.config.width = w as u32;
        s.config.height = h as u32;
        s.renderer.resize(w as u32, h as u32);
        if let Err(error) = configure_surface(s.surface.as_ref().unwrap(), &s.renderer, &s.config) {
            log(&format!("Surface configuration failed: {error}"));
            return 0;
        }
    }
    if !s.presentation.poll(s.surface.as_ref().unwrap()) {
        return -7;
    }
    let started = std::time::Instant::now();
    let acquired = s.surface.as_ref().unwrap().get_current_texture();
    s.acquire_ns = started.elapsed().as_nanos() as u64;
    let frame = match acquired {
        wgpu::CurrentSurfaceTexture::Success(frame)
        | wgpu::CurrentSurfaceTexture::Suboptimal(frame) => frame,
        wgpu::CurrentSurfaceTexture::Timeout => return -1,
        wgpu::CurrentSurfaceTexture::Occluded => return -2,
        wgpu::CurrentSurfaceTexture::Outdated => {
            if let Err(error) =
                configure_surface(s.surface.as_ref().unwrap(), &s.renderer, &s.config)
            {
                log(&format!("Surface reconfigure failed: {error}"));
                return -4;
            }
            return -3;
        }
        wgpu::CurrentSurfaceTexture::Lost => {
            if let Err(error) = restore_surface(s) {
                log(&format!("Surface recreation failed: {error}"));
            }
            return -4;
        }
        wgpu::CurrentSurfaceTexture::Validation => return -5,
    };
    s.pending_frame = Some(frame);
    1
}








// Upload acknowledgement: 1 accepted/resident, 0 retryable capacity,
// -1 invalid data, -2 unavailable/lost GPU. Legacy Boolean exports stay compatible.



















// ---- Engine calls (shared by the Android and iOS bridges) ----
pub(crate) fn destroy(handle: i64) -> () {
    protect(|| {
        if let Ok(mut s) = states().lock() {
            if let Some(state) = s.get(&(handle as u64)) {
                state.renderer.completion_wake.set(None);
            }
            s.remove(&(handle as u64));
            let retired = picking()
                .lock()
                .ok()
                .and_then(|mut snapshots| snapshots.remove(&(handle as u64)));
            drop(retired);
        }
    });
}
pub(crate) fn acquire(handle: i64, w: i32, h: i32) -> i32 {
    protect(|| {
        recover_poisoned_state();
        let Ok(mut map) = states().lock() else {
            return 0;
        };
        let Some(s) = map.get_mut(&(handle as u64)) else {
            return 0;
        };
        acquire_state(s, w, h)
    })
}
pub(crate) fn prepare_frame(handle: i64, nanos: i64, idle: u8) -> () {
    protect(|| {
        if let Ok(mut map) = states().lock() {
            if let Some(s) = map.get_mut(&(handle as u64)) {
                if !s.device_lost.load(Ordering::Acquire) {
                    s.renderer
                        .prepare_frame_work(nanos.max(0) as u64, idle != 0);
                }
            }
        }
    });
}
pub(crate) fn render(handle: i64, w: i32, h: i32, lon: f64, lat: f64, zoom: f64, logical_zoom: f64, bearing: f32, pitch: f32, elevation: f32, camera_revision: i64, camera_input_ns: i64, camera_latch_ns: i64) -> i32 {
    protect(|| {
        recover_poisoned_state();
        let Ok(mut states) = states().lock() else {
            return 0;
        };
        let Some(s) = states.get_mut(&(handle as u64)) else {
            return 0;
        };
        let Some(frame) = s.pending_frame.take() else {
            return -3;
        };
        if s.config.width != w as u32 || s.config.height != h as u32 {
            return -3;
        }
        s.renderer.logical_zoom = Some(logical_zoom);
        s.renderer.render(
            &frame.texture.create_view(&Default::default()),
            mercator(lon, lat),
            zoom,
            bearing,
            pitch,
            elevation,
        );
        if let Some(snapshot) = s.renderer.picking_snapshot() {
            let retired = picking()
                .lock()
                .ok()
                .and_then(|mut snapshots| snapshots.insert(handle as u64, snapshot));
            // A retired scene may own the last references to large heightfields.
            // Release them after the input worker can acquire its snapshot.
            drop(retired);
        }
        s.latch_ns = camera_latch_ns.max(0) as u64;
        s.submitted_revision = camera_revision.max(0) as u64;
        s.presentation.submit(
            s.surface.as_ref().unwrap(),
            s.submitted_revision,
            camera_input_ns.max(0) as u64,
        );
        s.renderer.queue.present(frame);
        s.renderer
            .next_adaptive_frame()
            .map_or(1, |delay| 2 + delay.min(10000) as i32)
    })
}
pub(crate) unsafe fn upload(handle: i64, z: i32, x: i32, y: i32, heights: Buf, rgba: Buf) -> u8 {
    let env = &Env;
    // As JNI's with_env did: a panic or an unreadable buffer gives the default.
    match std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| -> Result<u8, BridgeError> {
            if !(0..=22).contains(&z) || x < 0 || y < 0 || x >= 1i32 << z || y >= 1i32 << z {
                return Ok(0);
            }
            if env.get_direct_buffer_capacity(&heights)? != 129 * 129 * 4
                || env.get_direct_buffer_capacity(&rgba)? != 256 * 256 * 4
            {
                return Ok(0);
            }
            let Ok(mut states) = states().lock() else {
                return Ok(0);
            };
            let Some(s) = states.get_mut(&(handle as u64)) else {
                return Ok(0);
            };
            let id = TileId {
                z: z as u8,
                x: x as u32,
                y: y as u32,
            };
            if s.renderer.touch(id) {
                return Ok(1);
            }
            let bytes = unsafe {
                std::slice::from_raw_parts(env.get_direct_buffer_address(&heights)?, 129 * 129 * 4)
            };
            let heights: Vec<f32> = bytes
                .chunks_exact(4)
                .map(|b| f32::from_le_bytes(b.try_into().unwrap()))
                .collect();
            let rgba = unsafe {
                std::slice::from_raw_parts(env.get_direct_buffer_address(&rgba)?, 256 * 256 * 4)
            };
            Ok(s.renderer.upload(id, &heights, rgba).is_ok() as u8)
    })) {
        Ok(Ok(v)) => v,
        _ => 0,
    }
}
pub(crate) fn tile_budget(handle: i64, tiles: i32) -> () {
    protect(|| {
        if let Ok(mut states) = states().lock() {
            if let Some(s) = states.get_mut(&(handle as u64)) {
                s.renderer.set_coordinated_retention(tiles.max(0) as usize);
            }
        }
    });
}
/// Advanced view: disk-cache coverage grid (COVERAGE_SIZE squared RGBA) over
/// Mercator [west, north, east, south]; a null buffer hides it.
pub(crate) unsafe fn coverage(handle: i64, rgba: Buf, west: f64, north: f64, east: f64, south: f64) -> u8 {
    let env = &Env;
    // As JNI's with_env did: a panic or an unreadable buffer gives the default.
    match std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| -> Result<u8, BridgeError> {
            let Ok(mut all) = states().lock() else {
                return Ok(0);
            };
            let Some(state) = all.get_mut(&(handle as u64)) else {
                return Ok(0);
            };
            if rgba.is_null() {
                state.renderer.set_coverage(None);
                return Ok(1);
            }
            let buffer = rgba;
            let size = env.get_direct_buffer_capacity(&buffer)?;
            let n = crate::COVERAGE_SIZE as usize;
            if size != n * n * 4 || ![west, north, east, south].iter().all(|v| v.is_finite()) {
                return Ok(0);
            }
            let bytes = unsafe { std::slice::from_raw_parts(env.get_direct_buffer_address(&buffer)?, size) };
            state.renderer.set_coverage(Some((bytes, [west, north, east, south])));
            Ok(1)
    })) {
        Ok(Ok(v)) => v,
        _ => 0,
    }
}
/// Dynamic resolution: render at `scale` now, keep `prepare`'s targets ready.
pub(crate) fn render_scale(handle: i64, scale: f32, prepare: f32) -> () {
    protect(|| {
        if let Ok(mut states) = states().lock() {
            if let Some(s) = states.get_mut(&(handle as u64)) {
                s.renderer.set_render_scales(scale, prepare);
            }
        }
    });
}
/// The centre of perspective raised by [fraction] of the view's height (a sheet over
/// the map's lower part): crate::set_view_shift.
pub(crate) fn view_shift(fraction: f32) -> () {
    protect(|| crate::set_view_shift(fraction));
}
/// Overlay texture pool size (1 MiB each), chosen from device RAM.
pub(crate) fn overlay_budget(handle: i64, layers: i32) -> () {
    protect(|| {
        if let Ok(mut states) = states().lock() {
            if let Some(s) = states.get_mut(&(handle as u64)) {
                s.renderer.set_overlay_layers(layers.max(0) as usize);
            }
        }
    });
}
pub(crate) unsafe fn plan(w: i32, h: i32, lon: f64, lat: f64, zoom: f64, bearing: f32, pitch: f32, elevation: f32, budget: i32, target: f64, max_zoom: i32, margin: f64, output: Buf) -> i32 {
    unsafe {
        plan_into(w, h, lon, lat, zoom, bearing, pitch, elevation, budget, target, max_zoom,
            margin, output, None,
        )
    }
}
pub(crate) unsafe fn plan_focused(w: i32, h: i32, lon: f64, lat: f64, zoom: f64, bearing: f32, pitch: f32, elevation: f32, budget: i32, target: f64, max_zoom: i32, margin: f64, focus_lon: f64, focus_lat: f64, focus_range: f64, output: Buf) -> i32 {
    let focus = if focus_lon.is_finite()
        && focus_lat.is_finite()
        && (-180.0..=180.0).contains(&focus_lon)
        && (-85.0..=85.0).contains(&focus_lat)
    {
        Some(crate::selection::SurfaceFocus {
            center: mercator(focus_lon, focus_lat),
            range: focus_range,
        })
    } else {
        None
    };
    unsafe {
        plan_into(w, h, lon, lat, zoom, bearing, pitch, elevation, budget, target, max_zoom,
            margin, output, focus,
        )
    }
}
unsafe fn plan_into(w: i32, h: i32, lon: f64, lat: f64, zoom: f64, bearing: f32, pitch: f32, elevation: f32, budget: i32, target: f64, max_zoom: i32, margin: f64, output: Buf, focus: Option<crate::selection::SurfaceFocus>) -> i32 {
    let env = &Env;
    // As JNI's with_env did: a panic or an unreadable buffer gives the default.
    match std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| -> Result<i32, BridgeError> {
            if w < 1
                || h < 1
                || ![
                    lon,
                    lat,
                    zoom,
                    bearing as f64,
                    pitch as f64,
                    elevation as f64,
                ]
                .iter()
                .all(|v| v.is_finite())
            {
                return Ok(0);
            }
            let capacity = env.get_direct_buffer_capacity(&output)?;
            if !target.is_finite() || !margin.is_finite() {
                return Ok(0);
            }
            let ids = crate::selection::plan_with_surface_focus(
                &crate::selection::View {
                    width: w as u32,
                    height: h as u32,
                    center: mercator(lon, lat),
                    zoom,
                    bearing,
                    pitch,
                    elevation,
                },
                budget.max(16) as usize,
                target,
                max_zoom.clamp(4, 22) as u8,
                margin,
                focus,
            );
            if capacity < ids.len() * 12 {
                return Ok(0);
            }
            let bytes = unsafe {
                std::slice::from_raw_parts_mut(
                    env.get_direct_buffer_address(&output)?,
                    ids.len() * 12,
                )
            };
            for (row, id) in bytes.chunks_exact_mut(12).zip(&ids) {
                for (slot, n) in row.chunks_exact_mut(4).zip([id.z as u32, id.x, id.y]) {
                    slot.copy_from_slice(&n.to_le_bytes());
                }
            }
            Ok(ids.len() as i32)
    })) {
        Ok(Ok(v)) => v,
        _ => 0,
    }
}
pub(crate) unsafe fn stats(output: Buf) -> i32 {
    let env = &Env;
    // As JNI's with_env did: a panic or an unreadable buffer gives the default.
    match std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| -> Result<i32, BridgeError> {
            if env.get_direct_buffer_capacity(&output)? < 12 {
                return Ok(0);
            }
            let Ok(states) = states().lock() else {
                return Ok(0);
            };
            let bytes = unsafe {
                std::slice::from_raw_parts_mut(env.get_direct_buffer_address(&output)?, 12)
            };
            let values = [
                states.len() as u32,
                states
                    .values()
                    .map(|s| s.renderer.frames)
                    .sum::<u64>()
                    .min(u32::MAX as u64) as u32,
                states
                    .values()
                    .map(|s| s.renderer.resident_count() as u32)
                    .sum(),
            ];
            for (slot, value) in bytes.chunks_exact_mut(4).zip(values) {
                slot.copy_from_slice(&value.to_le_bytes());
            }
            Ok(1)
    })) {
        Ok(Ok(v)) => v,
        _ => 0,
    }
}
pub(crate) unsafe fn pick(handle: i64, x: f64, y: f64, output: Buf) -> u8 {
    let env = &Env;
    // As JNI's with_env did: a panic or an unreadable buffer gives the default.
    match std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| -> Result<u8, BridgeError> {
            if env.get_direct_buffer_capacity(&output)? < 24 {
                return Ok(0);
            }
            let Ok(mut states) = states().lock() else {
                return Ok(0);
            };
            let Some(state) = states.get_mut(&(handle as u64)) else {
                return Ok(0);
            };
            let Some(point) = state.renderer.pick_at(x, y) else {
                return Ok(0);
            };
            let bytes = unsafe {
                std::slice::from_raw_parts_mut(env.get_direct_buffer_address(&output)?, 24)
            };
            for (slot, value) in bytes.chunks_exact_mut(8).zip(point) {
                slot.copy_from_slice(&value.to_le_bytes());
            }
            Ok(1)
    })) {
        Ok(Ok(v)) => v,
        _ => 0,
    }
}
unsafe fn upload_source(handle: i64, z: i32, x: i32, y: i32, data: Buf, geometry: bool) -> i32 {
    unsafe { upload_source_mode(handle, z, x, y, data, geometry, false) }
}
/// [replace]: an image tile already held gets the new pixels (Renderer::replace_image).
unsafe fn upload_source_mode(handle: i64, z: i32, x: i32, y: i32, data: Buf, geometry: bool, replace: bool) -> i32 {
    let env = &Env;
    // As JNI's with_env did: a panic or an unreadable buffer gives the default.
    match std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| -> Result<i32, BridgeError> {
            if !(0..=22).contains(&z) || x < 0 || y < 0 || x >= 1i32 << z || y >= 1i32 << z {
                return Ok(-1);
            }
            let size = if geometry {
                129 * 129 * 4
            } else {
                256 * 256 * 4
            };
            let capacity = env.get_direct_buffer_capacity(&data)?;
            if capacity != size && (!geometry || capacity != size + 16) {
                return Ok(-1);
            }
            let Ok(mut states) = states().lock() else {
                return Ok(-2);
            };
            let Some(state) = states.get_mut(&(handle as u64)) else {
                return Ok(-2);
            };
            if state.device_lost.load(Ordering::Acquire) {
                return Ok(-2);
            }
            let id = TileId {
                z: z as u8,
                x: x as u32,
                y: y as u32,
            };
            if if geometry {
                state.renderer.touch_geometry(id)
            } else {
                !replace && state.renderer.touch_image(id)
            } {
                return Ok(1);
            }
            let bytes = unsafe {
                std::slice::from_raw_parts(env.get_direct_buffer_address(&data)?, capacity)
            };
            let result = if geometry {
                let heights: Vec<f32> = bytes[..size]
                    .chunks_exact(4)
                    .map(|b| f32::from_le_bytes(b.try_into().unwrap()))
                    .collect();
                let result = state.renderer.upload_geometry_owned(id, heights);
                if result.is_ok() && capacity == size + 16 {
                    state.renderer.set_geometry_profile(
                        id,
                        [
                            f64::from_le_bytes(bytes[size..size + 8].try_into().unwrap()),
                            f64::from_le_bytes(bytes[size + 8..size + 16].try_into().unwrap()),
                        ],
                    );
                }
                result
            } else if replace {
                state.renderer.replace_image(id, bytes)
            } else {
                state.renderer.upload_image(id, bytes)
            };
            Ok(match result {
                Ok(()) => 1,
                Err(UploadError::Capacity) => 0,
                Err(UploadError::InvalidGeometry | UploadError::InvalidImagery) => -1,
            })
    })) {
        Ok(Ok(v)) => v,
        _ => -1,
    }
}
pub(crate) unsafe fn upload_geometry(handle: i64, z: i32, x: i32, y: i32, data: Buf) -> u8 {
    (unsafe { upload_source(handle, z, x, y, data, true) } == 1) as u8
}
pub(crate) unsafe fn upload_image(handle: i64, z: i32, x: i32, y: i32, data: Buf) -> u8 {
    (unsafe { upload_source(handle, z, x, y, data, false) } == 1) as u8
}
pub(crate) unsafe fn upload_geometry_result(handle: i64, z: i32, x: i32, y: i32, data: Buf) -> i32 {
    unsafe { upload_source(handle, z, x, y, data, true) }
}
pub(crate) unsafe fn upload_image_result(handle: i64, z: i32, x: i32, y: i32, data: Buf) -> i32 {
    unsafe { upload_source(handle, z, x, y, data, false) }
}
pub(crate) unsafe fn replace_image_result(handle: i64, z: i32, x: i32, y: i32, data: Buf) -> i32 {
    unsafe { upload_source_mode(handle, z, x, y, data, false, true) }
}
pub(crate) unsafe fn upload_result(handle: i64, z: i32, x: i32, y: i32, heights: Buf, rgba: Buf) -> i32 {
    let geometry = unsafe { upload_source(handle, z, x, y, heights, true) };
    if geometry != 1 {
        return geometry;
    }
    unsafe { upload_source(handle, z, x, y, rgba, false) }
}
pub(crate) unsafe fn residency(handle: i64, output: Buf) -> u8 {
    let env = &Env;
    // As JNI's with_env did: a panic or an unreadable buffer gives the default.
    match std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| -> Result<u8, BridgeError> {
            let Ok(states) = states().lock() else {
                return Ok(0);
            };
            let Some(state) = states.get(&(handle as u64)) else {
                return Ok(0);
            };
            let g = state
                .renderer
                .tiles
                .values()
                .filter(|t| t.field.complete())
                .count();
            let images = state.renderer.images.len();
            let size = 8 + (g + images) * 8;
            if env.get_direct_buffer_capacity(&output)? < size {
                return Ok(0);
            }
            let bytes = unsafe {
                std::slice::from_raw_parts_mut(env.get_direct_buffer_address(&output)?, size)
            };
            bytes[..4].copy_from_slice(&(g as u32).to_le_bytes());
            bytes[4..8].copy_from_slice(&(images as u32).to_le_bytes());
            for (slot, id) in bytes[8..].chunks_exact_mut(8).zip(
                state
                    .renderer
                    .tiles
                    .iter()
                    .filter(|(_, t)| t.field.complete())
                    .map(|(id, _)| id)
                    .chain(state.renderer.images.keys()),
            ) {
                let key = ((id.z as u64) << 44) | ((id.x as u64) << 22) | id.y as u64;
                slot.copy_from_slice(&key.to_le_bytes());
            }
            Ok(1)
    })) {
        Ok(Ok(v)) => v,
        _ => 0,
    }
}
pub(crate) unsafe fn mipmap_proof(handle: i64, output: Buf) -> u8 {
    let env = &Env;
    // As JNI's with_env did: a panic or an unreadable buffer gives the default.
    match std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| -> Result<u8, BridgeError> {
            if env.get_direct_buffer_capacity(&output)? < 108 {
                return Ok(0);
            }
            let Ok(states) = states().lock() else {
                return Ok(0);
            };
            let Some(state) = states.get(&(handle as u64)) else {
                return Ok(0);
            };
            let report = match state.renderer.mipmap_diagnostics() {
                Ok(v) => v,
                Err(e) => {
                    log(&format!("Mipmap diagnostic failed: {e}"));
                    return Ok(0);
                }
            };
            let bytes = unsafe {
                std::slice::from_raw_parts_mut(env.get_direct_buffer_address(&output)?, 108)
            };
            for (slot, value) in bytes.chunks_exact_mut(4).zip(report.into_iter().flatten()) {
                slot.copy_from_slice(&value.to_le_bytes());
            }
            Ok(1)
    })) {
        Ok(Ok(v)) => v,
        _ => 0,
    }
}
pub(crate) unsafe fn routes(handle: i64, input: Buf) -> u8 {
    let env = &Env;
    // As JNI's with_env did: a panic or an unreadable buffer gives the default.
    match std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| -> Result<u8, BridgeError> {
            let size = env.get_direct_buffer_capacity(&input)?;
            if !(4..=1_603_100).contains(&size) {
                return Ok(0);
            }
            let bytes =
                unsafe { std::slice::from_raw_parts(env.get_direct_buffer_address(&input)?, size) };
            let mut offset = 4;
            let count = u32::from_le_bytes(bytes[..4].try_into().unwrap()) as usize;
            if count > 50 {
                return Ok(0);
            }
            let mut paths = Vec::with_capacity(count);
            let mut total = 0;
            let mut first_count = 0;
            for _ in 0..count {
                if offset + 12 > size {
                    return Ok(0);
                }
                let count =
                    u32::from_le_bytes(bytes[offset..offset + 4].try_into().unwrap()) as usize;
                let color = u32::from_le_bytes(bytes[offset + 4..offset + 8].try_into().unwrap());
                let selected =
                    i32::from_le_bytes(bytes[offset + 8..offset + 12].try_into().unwrap());
                offset += 12;
                total += count;
                if count > 2000 || total > 100000 || offset + count * 16 > size {
                    return Ok(0);
                }
                let mut points = Vec::with_capacity(count);
                // A line that leaves New Zealand (a recording made overseas) is left
                // out on its own, keeping its place; the other lines still draw.
                let mut outside = false;
                for pair in bytes[offset..offset + count * 16].chunks_exact(16) {
                    let lon = f64::from_le_bytes(pair[..8].try_into().unwrap());
                    let lat = f64::from_le_bytes(pair[8..].try_into().unwrap());
                    if !lon.is_finite() || !lat.is_finite() {
                        return Ok(0);
                    }
                    if !(165.0..=180.0).contains(&lon) || !(-49.0..=-33.0).contains(&lat) {
                        outside = true;
                    }
                    points.push(mercator(lon, lat));
                }
                if outside {
                    points.clear();
                }
                if paths.is_empty() {
                    first_count = count;
                }
                offset += count * 16;
                paths.push(RoutePath {
                    points,
                    color: [
                        ((color >> 16) & 255) as f32 / 255.,
                        ((color >> 8) & 255) as f32 / 255.,
                        (color & 255) as f32 / 255.,
                        ((color >> 24) & 255) as f32 / 255.,
                    ],
                    selected: if selected >= 0 && !outside {
                        Some(selected as usize)
                    } else {
                        None
                    },
                    shape: vec![],
                    colors: vec![],
                });
            }
            // Optional: the first path's followed-track flags (u32 count, then one
            // byte a point, 0 or 1), points drawn without a waypoint dot.
            if offset + 4 <= size && !paths.is_empty() {
                let n = u32::from_le_bytes(bytes[offset..offset + 4].try_into().unwrap()) as usize;
                offset += 4;
                // None here, but a gradient after it.
                let shaped = n != 0;
                if shaped && n != first_count || offset + n > size {
                    return Ok(0);
                }
                let mut shape = Vec::with_capacity(n);
                for &b in &bytes[offset..offset + n] {
                    if b > 1 {
                        return Ok(0);
                    }
                    shape.push(b == 1);
                }
                offset += n;
                if shaped && paths[0].points.len() == n {
                    paths[0].shape = shape;
                }
            }
            // Optional, last: the line in the colours of its gradient (u32 count, then for each
            // point its longitude, latitude and the ARGB colour of the way to the next;
            // see RoutePath.colors).
            if offset + 4 <= size && !paths.is_empty() {
                let n = u32::from_le_bytes(bytes[offset..offset + 4].try_into().unwrap()) as usize;
                offset += 4;
                if n > 20000 || offset + n * 20 > size {
                    return Ok(0);
                }
                let (mut points, mut colors) = (Vec::with_capacity(n), Vec::with_capacity(n));
                for row in bytes[offset..offset + n * 20].chunks_exact(20) {
                    let lon = f64::from_le_bytes(row[..8].try_into().unwrap());
                    let lat = f64::from_le_bytes(row[8..16].try_into().unwrap());
                    if !(165.0..=180.0).contains(&lon) || !(-49.0..=-33.0).contains(&lat) {
                        return Ok(0);
                    }
                    let c = u32::from_le_bytes(row[16..].try_into().unwrap());
                    points.push(mercator(lon, lat));
                    colors.push([
                        ((c >> 16) & 255) as f32 / 255.,
                        ((c >> 8) & 255) as f32 / 255.,
                        (c & 255) as f32 / 255.,
                        ((c >> 24) & 255) as f32 / 255.,
                    ]);
                }
                offset += n * 20;
                paths.push(RoutePath { points, color: [0.; 4], selected: None, shape: vec![], colors });
            }
            if offset != size {
                return Ok(0);
            }
            let Ok(mut states) = states().lock() else {
                return Ok(0);
            };
            let Some(state) = states.get_mut(&(handle as u64)) else {
                return Ok(0);
            };
            state.renderer.set_routes(paths);
            Ok(1)
    })) {
        Ok(Ok(v)) => v,
        _ => 0,
    }
}
pub(crate) unsafe fn waypoints(handle: i64, output: Buf) -> i32 {
    let env = &Env;
    // As JNI's with_env did: a panic or an unreadable buffer gives the default.
    match std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| -> Result<i32, BridgeError> {
            let size = env.get_direct_buffer_capacity(&output)?;
            let Ok(states) = states().lock() else {
                return Ok(0);
            };
            let Some(state) = states.get(&(handle as u64)) else {
                return Ok(0);
            };
            let points = state.renderer.project_waypoints();
            if points.len() * 12 > size {
                return Ok(0);
            }
            let bytes = unsafe {
                std::slice::from_raw_parts_mut(env.get_direct_buffer_address(&output)?, size)
            };
            for (slot, value) in bytes.chunks_exact_mut(4).zip(points.iter().flatten()) {
                slot.copy_from_slice(&value.to_le_bytes());
            }
            Ok(points.len() as i32)
    })) {
        Ok(Ok(v)) => v,
        _ => 0,
    }
}
/// Immutable bounded source demand, applied by the GPU owner before uploads.
pub(crate) unsafe fn demand(handle: i64, input: Buf) -> u8 {
    let env = &Env;
    // As JNI's with_env did: a panic or an unreadable buffer gives the default.
    match std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| -> Result<u8, BridgeError> {
            let size = env.get_direct_buffer_capacity(&input)?;
            if !(8..=4616).contains(&size) {
                return Ok(0);
            }
            let bytes =
                unsafe { std::slice::from_raw_parts(env.get_direct_buffer_address(&input)?, size) };
            let read = |i: usize| u32::from_le_bytes(bytes[i..i + 4].try_into().unwrap());
            let g = read(0) as usize;
            let n = read(4) as usize;
            if g > 192 || n > 192 || size != 8 + (g + n) * 12 {
                return Ok(0);
            }
            let mut ids = Vec::with_capacity(g + n);
            for i in 0..g + n {
                let pos = 8 + i * 12;
                let z = read(pos);
                let x = read(pos + 4);
                let y = read(pos + 8);
                if z > 22 || x >= 1u32 << z || y >= 1u32 << z {
                    return Ok(0);
                }
                ids.push(TileId { z: z as u8, x, y });
            }
            let Ok(mut states) = states().lock() else {
                return Ok(0);
            };
            let Some(state) = states.get_mut(&(handle as u64)) else {
                return Ok(0);
            };
            state
                .renderer
                .set_demand(ids[..g].to_vec(), ids[g..].to_vec());
            Ok(1)
    })) {
        Ok(Ok(v)) => v,
        _ => 0,
    }
}
pub(crate) unsafe fn camera_safety(handle: i64, w: i32, h: i32, lon: f64, lat: f64, zoom: f64, bearing: f32, pitch: f32, elevation: f32, output: Buf) -> u8 {
    let env = &Env;
    // As JNI's with_env did: a panic or an unreadable buffer gives the default.
    match std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| -> Result<u8, BridgeError> {
            if w <= 0
                || h <= 0
                || ![
                    lon,
                    lat,
                    zoom,
                    bearing as f64,
                    pitch as f64,
                    elevation as f64,
                ]
                .iter()
                .all(|x| x.is_finite())
            {
                return Ok(0);
            }
            if env.get_direct_buffer_capacity(&output)? < 12 {
                return Ok(0);
            }
            let Ok(mut states) = states().lock() else {
                return Ok(0);
            };
            let Some(state) = states.get_mut(&(handle as u64)) else {
                return Ok(0);
            };
            let values = state.renderer.camera_safety(&crate::selection::View {
                width: w as u32,
                height: h as u32,
                center: mercator(lon, lat),
                zoom,
                bearing,
                pitch,
                elevation,
            });
            let bytes = unsafe {
                std::slice::from_raw_parts_mut(env.get_direct_buffer_address(&output)?, 12)
            };
            for (slot, value) in bytes.chunks_exact_mut(4).zip(values) {
                slot.copy_from_slice(&value.to_le_bytes());
            }
            Ok(1)
    })) {
        Ok(Ok(v)) => v,
        _ => 0,
    }
}
/// Background source-worker metadata; never analyze terrain in the frame loop.
pub(crate) unsafe fn terrain_profile(data: Buf) -> u8 {
    let env = &Env;
    // As JNI's with_env did: a panic or an unreadable buffer gives the default.
    match std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| -> Result<u8, BridgeError> {
            let size = 129 * 129 * 4;
            if env.get_direct_buffer_capacity(&data)? != size + 16 {
                return Ok(0);
            }
            let bytes = unsafe {
                std::slice::from_raw_parts_mut(env.get_direct_buffer_address(&data)?, size + 16)
            };
            let heights: Vec<_> = bytes[..size]
                .chunks_exact(4)
                .map(|b| f32::from_le_bytes(b.try_into().unwrap()))
                .collect();
            let Some(errors) = ridgeline_core::adaptive::profile(&heights) else {
                return Ok(0);
            };
            for (slot, error) in bytes[size..].chunks_exact_mut(8).zip(errors) {
                slot.copy_from_slice(&error.to_le_bytes());
            }
            Ok(1)
    })) {
        Ok(Ok(v)) => v,
        _ => 0,
    }
}
pub(crate) fn release_unused(handle: i64) -> () {
    protect(|| {
        if let Ok(mut states) = states().lock() {
            if let Some(state) = states.get_mut(&(handle as u64)) {
                state.renderer.release_unused();
            }
        }
    });
}
pub(crate) fn gpu_backlog(handle: i64) -> i32 {
    protect(|| {
        states()
            .lock()
            .ok()
            .and_then(|s| {
                s.get(&(handle as u64)).map(|state| {
                    if state.device_lost.load(Ordering::Acquire) {
                        0
                    } else {
                        state.renderer.gpu_backlog() as i32
                    }
                })
            })
            .unwrap_or(0)
    })
}
/// Uncaptured GPU errors since launch (diagnostics).
pub(crate) fn gpu_errors() -> i64 {
    let _ = crate::GPU_ERROR_REPORT.set(|text| log(&format!("GPU error: {text}")));
    crate::GPU_ERRORS.load(Ordering::Relaxed) as i64
}
pub(crate) fn texture_backend(mode: i32) -> () {
    ARRAY_MODE.store(mode.clamp(0, 2) as u64, Ordering::Relaxed);
}
pub(crate) unsafe fn configure(handle: i64, input: Buf) -> u8 {
    let env = &Env;
    // As JNI's with_env did: a panic or an unreadable buffer gives the default.
    match std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| -> Result<u8, BridgeError> {
            let buffer = input;
            // 24 bytes (before slope shading) or 28 (with its flag).
            let size = env.get_direct_buffer_capacity(&buffer)?;
            if size != 24 && size != 28 {
                return Ok(0);
            }
            let bytes =
                unsafe { std::slice::from_raw_parts(env.get_direct_buffer_address(&buffer)?, size) };
            let Some(style) = crate::MapStyle::from_packet(bytes) else {
                return Ok(0);
            };
            let Ok(mut all) = states().lock() else {
                return Ok(0);
            };
            let Some(state) = all.get_mut(&(handle as u64)) else {
                return Ok(0);
            };
            state.renderer.set_map_style(style);
            Ok(1)
    })) {
        Ok(Ok(v)) => v,
        _ => 0,
    }
}
pub(crate) unsafe fn clear_images(handle: i64) -> () {
    if let Ok(mut all) = states().lock() {
        if let Some(state) = all.get_mut(&(handle as u64)) {
            state.renderer.clear_images();
        }
    }
}
pub(crate) unsafe fn cartography(handle: i64, input: Buf) -> i32 {
    let env = &Env;
    // As JNI's with_env did: a panic or an unreadable buffer gives the default.
    match std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| -> Result<i32, BridgeError> {
            let buffer = input;
            let size = env.get_direct_buffer_capacity(&buffer)?;
            if !(4..=24_000_000).contains(&size) {
                return Ok(0);
            }
            let bytes = unsafe {
                std::slice::from_raw_parts(env.get_direct_buffer_address(&buffer)?, size)
            };
            let Some(groups) = crate::overlay::parse_line_packet(bytes) else {
                return Ok(0);
            };
            let Ok(mut all) = states().lock() else {
                return Ok(0);
            };
            let Some(state) = all.get_mut(&(handle as u64)) else {
                return Ok(0);
            };
            // 2: a referenced group is gone; the caller re-sends every body.
            Ok(if state.renderer.set_overlay_group_inputs(groups) { 1 } else { 2 })
    })) {
        Ok(Ok(v)) => v,
        _ => 0,
    }
}
pub(crate) unsafe fn project(handle: i64, input: Buf, output: Buf) -> i32 {
    let env = &Env;
    // As JNI's with_env did: a panic or an unreadable buffer gives the default.
    match std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| -> Result<i32, BridgeError> {
            let size = env.get_direct_buffer_capacity(&input)?;
            if size % 16 != 0
                || size > 512 * 16
                || env.get_direct_buffer_capacity(&output)? < size / 16 * 12
            {
                return Ok(0);
            }
            let bytes =
                unsafe { std::slice::from_raw_parts(env.get_direct_buffer_address(&input)?, size) };
            let points: Vec<_> = bytes
                .chunks_exact(16)
                .map(|r| {
                    [
                        f64::from_le_bytes(r[..8].try_into().unwrap()),
                        f64::from_le_bytes(r[8..].try_into().unwrap()),
                    ]
                })
                .collect();
            if points
                .iter()
                .flatten()
                .any(|v| !v.is_finite() || !(0. ..=1.).contains(v))
            {
                return Ok(0);
            }
            let Ok(all) = states().lock() else {
                return Ok(0);
            };
            let Some(state) = all.get(&(handle as u64)) else {
                return Ok(0);
            };
            let projected = state.renderer.project_points(&points);
            let out = unsafe {
                std::slice::from_raw_parts_mut(
                    env.get_direct_buffer_address(&output)?,
                    projected.len() * 12,
                )
            };
            for (slot, value) in out.chunks_exact_mut(4).zip(projected.iter().flatten()) {
                slot.copy_from_slice(&value.to_le_bytes());
            }
            Ok(projected.len() as i32)
    })) {
        Ok(Ok(v)) => v,
        _ => 0,
    }
}
/// As project, for the points of a curve in order (Renderer::project_curve).
pub(crate) unsafe fn project_curve(handle: i64, input: Buf, output: Buf) -> i32 {
    let env = &Env;
    // As JNI's with_env did: a panic or an unreadable buffer gives the default.
    match std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| -> Result<i32, BridgeError> {
            let size = env.get_direct_buffer_capacity(&input)?;
            if size % 16 != 0
                || size > 512 * 16
                || env.get_direct_buffer_capacity(&output)? < size / 16 * 12
            {
                return Ok(0);
            }
            let bytes =
                unsafe { std::slice::from_raw_parts(env.get_direct_buffer_address(&input)?, size) };
            let points: Vec<_> = bytes
                .chunks_exact(16)
                .map(|r| {
                    [
                        f64::from_le_bytes(r[..8].try_into().unwrap()),
                        f64::from_le_bytes(r[8..].try_into().unwrap()),
                    ]
                })
                .collect();
            if points
                .iter()
                .flatten()
                .any(|v| !v.is_finite() || !(0. ..=1.).contains(v))
            {
                return Ok(0);
            }
            let Ok(all) = states().lock() else {
                return Ok(0);
            };
            let Some(state) = all.get(&(handle as u64)) else {
                return Ok(0);
            };
            let projected = state.renderer.project_curve(&points);
            let out = unsafe {
                std::slice::from_raw_parts_mut(
                    env.get_direct_buffer_address(&output)?,
                    projected.len() * 12,
                )
            };
            for (slot, value) in out.chunks_exact_mut(4).zip(projected.iter().flatten()) {
                slot.copy_from_slice(&value.to_le_bytes());
            }
            Ok(projected.len() as i32)
    })) {
        Ok(Ok(v)) => v,
        _ => 0,
    }
}
/// Terrain visibility of every current label candidate, for collision
/// placement: writes one byte per label (255 visible, 0 hidden or off screen)
/// and returns the visibility revision, or -1 before the first readback of
/// the current candidates (or if [output] is too small).
pub(crate) unsafe fn label_visibility(handle: i64, output: Buf, count: i32) -> i64 {
    let env = &Env;
    // As JNI's with_env did: a panic or an unreadable buffer gives the default.
    match std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| -> Result<i64, BridgeError> {
            let Ok(all) = states().lock() else {
                return Ok(-1);
            };
            let Some(state) = all.get(&(handle as u64)) else {
                return Ok(-1);
            };
            let Some((revision, bytes)) = state.renderer.label_visibility() else {
                return Ok(-1);
            };
            if count < 0 || bytes.len() != count as usize || env.get_direct_buffer_capacity(&output)? < bytes.len() {
                return Ok(-1);
            }
            let out = unsafe {
                std::slice::from_raw_parts_mut(env.get_direct_buffer_address(&output)?, bytes.len())
            };
            out.copy_from_slice(bytes);
            Ok(revision as i64)
    })) {
        Ok(Ok(v)) => v,
        _ => -1,
    }
}
pub(crate) unsafe fn label_atlas(handle: i64, width: i32, height: i32, rgba: Buf, metadata: Buf) -> u8 {
    let env = &Env;
    // As JNI's with_env did: a panic or an unreadable buffer gives the default.
    match std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| -> Result<u8, BridgeError> {
            if !(1..=2048).contains(&width) || !(1..=2048).contains(&height) {
                return Ok(0);
            }
            let size = env.get_direct_buffer_capacity(&metadata)?;
            if !(4..=4 + 512 * 40).contains(&size)
                || env.get_direct_buffer_capacity(&rgba)? != (width * height * 4) as usize
            {
                return Ok(0);
            }
            let bytes = unsafe {
                std::slice::from_raw_parts(env.get_direct_buffer_address(&metadata)?, size)
            };
            let count = u32::from_le_bytes(bytes[..4].try_into().unwrap()) as usize;
            if count > 512 || size != 4 + count * 40 {
                return Ok(0);
            }
            let mut sprites = Vec::with_capacity(count);
            for row in bytes[4..].chunks_exact(40) {
                let point = [
                    f64::from_le_bytes(row[..8].try_into().unwrap()),
                    f64::from_le_bytes(row[8..16].try_into().unwrap()),
                ];
                let f = |i| f32::from_le_bytes(row[i..i + 4].try_into().unwrap());
                let uv = [f(16), f(20), f(24), f(28)];
                let size = [f(32), f(36)];
                if point
                    .iter()
                    .any(|v| !v.is_finite() || !(0. ..=1.).contains(v))
                    || uv.iter().any(|v| !v.is_finite() || !(0. ..=1.).contains(v))
                    || size
                        .iter()
                        .any(|v| !v.is_finite() || *v <= 0. || *v > 2048.)
                {
                    return Ok(0);
                }
                sprites.push(crate::LabelSprite { point, uv, size });
            }
            let pixels = unsafe {
                std::slice::from_raw_parts(
                    env.get_direct_buffer_address(&rgba)?,
                    (width * height * 4) as usize,
                )
            };
            let Ok(mut all) = states().lock() else {
                return Ok(0);
            };
            let Some(state) = all.get_mut(&(handle as u64)) else {
                return Ok(0);
            };
            state
                .renderer
                .set_label_atlas(width as u32, height as u32, pixels, sprites);
            Ok(1)
    })) {
        Ok(Ok(v)) => v,
        _ => 0,
    }
}
/// Newly drawn label rows only: [rgba] holds rows y0.. of an atlas of the
/// same size as the renderer's. Returns 1, 2 if the sizes differ, 0 if invalid.
pub(crate) unsafe fn label_atlas_rows(handle: i64, width: i32, height: i32, y0: i32, rgba: Buf, metadata: Buf) -> i32 {
    let env = &Env;
    // As JNI's with_env did: a panic or an unreadable buffer gives the default.
    match std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| -> Result<i32, BridgeError> {
            if !(1..=2048).contains(&width) || !(1..=2048).contains(&height) {
                return Ok(0);
            }
            let size = env.get_direct_buffer_capacity(&metadata)?;
            if !(4..=4 + 512 * 40).contains(&size)
                || y0 < 0
                || y0 >= height
                || env.get_direct_buffer_capacity(&rgba)? == 0
                || env.get_direct_buffer_capacity(&rgba)? % (width * 4) as usize != 0
                || env.get_direct_buffer_capacity(&rgba)? / (width * 4) as usize + y0 as usize > height as usize
            {
                return Ok(0);
            }
            let bytes = unsafe {
                std::slice::from_raw_parts(env.get_direct_buffer_address(&metadata)?, size)
            };
            let count = u32::from_le_bytes(bytes[..4].try_into().unwrap()) as usize;
            if count > 512 || size != 4 + count * 40 {
                return Ok(0);
            }
            let mut sprites = Vec::with_capacity(count);
            for row in bytes[4..].chunks_exact(40) {
                let point = [
                    f64::from_le_bytes(row[..8].try_into().unwrap()),
                    f64::from_le_bytes(row[8..16].try_into().unwrap()),
                ];
                let f = |i| f32::from_le_bytes(row[i..i + 4].try_into().unwrap());
                let uv = [f(16), f(20), f(24), f(28)];
                let size = [f(32), f(36)];
                if point
                    .iter()
                    .any(|v| !v.is_finite() || !(0. ..=1.).contains(v))
                    || uv.iter().any(|v| !v.is_finite() || !(0. ..=1.).contains(v))
                    || size
                        .iter()
                        .any(|v| !v.is_finite() || *v <= 0. || *v > 2048.)
                {
                    return Ok(0);
                }
                sprites.push(crate::LabelSprite { point, uv, size });
            }
            let pixels = unsafe {
                std::slice::from_raw_parts(
                    env.get_direct_buffer_address(&rgba)?,
                    env.get_direct_buffer_capacity(&rgba)?,
                )
            };
            let Ok(mut all) = states().lock() else {
                return Ok(0);
            };
            let Some(state) = all.get_mut(&(handle as u64)) else {
                return Ok(0);
            };
            // 2: the renderer's atlas has another size; send the whole atlas.
            Ok(if state.renderer.set_label_atlas_rows(width as u32, height as u32, y0 as u32, pixels, sprites) { 1 } else { 2 })
    })) {
        Ok(Ok(v)) => v,
        _ => 0,
    }
}
pub(crate) unsafe fn place_labels(handle: i64, input: Buf) -> u8 {
    let env = &Env;
    // As JNI's with_env did: a panic or an unreadable buffer gives the default.
    match std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| -> Result<u8, BridgeError> {
            let buffer = input;
            let size = env.get_direct_buffer_capacity(&buffer)?;
            // Per placed sprite: row, offset x and y (dp) and turn (radians), 16 bytes.
            if !(4..=4 + 512 * 16).contains(&size) {
                return Ok(0);
            }
            let bytes = unsafe {
                std::slice::from_raw_parts(env.get_direct_buffer_address(&buffer)?, size)
            };
            let count = u32::from_le_bytes(bytes[..4].try_into().unwrap()) as usize;
            if count > 512 || size != 4 + count * 16 {
                return Ok(0);
            }
            let mut selection = Vec::with_capacity(count);
            for row in bytes[4..].chunks_exact(16) {
                let index = u32::from_le_bytes(row[..4].try_into().unwrap()) as usize;
                let offset = [
                    f32::from_le_bytes(row[4..8].try_into().unwrap()),
                    f32::from_le_bytes(row[8..12].try_into().unwrap()),
                ];
                let angle = f32::from_le_bytes(row[12..].try_into().unwrap());
                if index >= 512
                    || offset.iter().any(|v| !v.is_finite() || v.abs() > 2048.)
                    || !angle.is_finite()
                    || angle.abs() > 7.
                {
                    return Ok(0);
                }
                selection.push((index, offset, angle));
            }
            let Ok(mut all) = states().lock() else {
                return Ok(0);
            };
            let Some(state) = all.get_mut(&(handle as u64)) else {
                return Ok(0);
            };
            state.renderer.select_labels(selection);
            Ok(1)
    })) {
        Ok(Ok(v)) => v,
        _ => 0,
    }
}
pub(crate) unsafe fn inspect(handle: i64, longitude: f64, latitude: f64, enabled: u8) -> u8 {
    let point = if enabled != 0 {
        if !longitude.is_finite()
            || !latitude.is_finite()
            || !(165. ..=180.).contains(&longitude)
            || !(-49. ..=-33.).contains(&latitude)
        {
            return 0;
        };
        Some(mercator(longitude, latitude))
    } else {
        None
    };
    let Ok(mut all) = states().lock() else {
        return 0;
    };
    let Some(state) = all.get_mut(&(handle as u64)) else {
        return 0;
    };
    state.renderer.inspect_point(point);
    1
}
pub(crate) unsafe fn location(handle: i64, longitude: f64, latitude: f64, enabled: u8) -> u8 {
    let point = if enabled != 0 {
        if !longitude.is_finite()
            || !latitude.is_finite()
            || !(165. ..=180.).contains(&longitude)
            || !(-49. ..=-33.).contains(&latitude)
        {
            return 0;
        };
        Some(mercator(longitude, latitude))
    } else {
        None
    };
    let Ok(mut all) = states().lock() else {
        return 0;
    };
    let Some(state) = all.get_mut(&(handle as u64)) else {
        return 0;
    };
    state.renderer.location_point(point);
    1
}
pub(crate) unsafe fn clear_geometry(handle: i64) -> () {
    if let Ok(mut all) = states().lock() {
        if let Some(state) = all.get_mut(&(handle as u64)) {
            state.renderer.clear_geometry();
        }
    }
}
pub(crate) unsafe fn pick_snapshot(handle: i64, x: f64, y: f64, width: i32, height: i32, lon: f64, lat: f64, zoom: f64, bearing: f32, pitch: f32, elevation: f32, three_d: u8, relief: f32, output: Buf) -> u8 {
    let snapshot = picking()
        .lock()
        .ok()
        .and_then(|s| s.get(&(handle as u64)).cloned());
    let Some(snapshot) = snapshot else {
        return 0;
    };
    let v = &snapshot.view;
    if !snapshot.matches_style(three_d != 0, relief)
        || v.width != width as u32
        || v.height != height as u32
        || v.center != mercator(lon, lat)
        || v.zoom != zoom
        || v.bearing != bearing
        || v.pitch != pitch
        || v.elevation != elevation
    {
        return 0;
    }
    let Some(point) = snapshot.pick(x, y) else {
        return 0;
    };
    let env = &Env;
    // As JNI's with_env did: a panic or an unreadable buffer gives the default.
    match std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| -> Result<u8, BridgeError> {
            let buffer = output;
            if env.get_direct_buffer_capacity(&buffer)? < 24 {
                return Ok(0);
            }
            let bytes = unsafe {
                std::slice::from_raw_parts_mut(env.get_direct_buffer_address(&buffer)?, 24)
            };
            for (slot, value) in bytes.chunks_exact_mut(8).zip(point) {
                slot.copy_from_slice(&value.to_le_bytes());
            }
            Ok(1)
    })) {
        Ok(Ok(v)) => v,
        _ => 0,
    }
}
pub(crate) fn upload_plane_result(handle: i64, z: i32, x: i32, y: i32) -> i32 {
    if !(0..=22).contains(&z) || x < 0 || y < 0 || x >= 1i32 << z || y >= 1i32 << z {
        return -1;
    }
    let Ok(mut all) = states().lock() else {
        return -2;
    };
    let Some(s) = all.get_mut(&(handle as u64)) else {
        return -2;
    };
    if s.device_lost.load(Ordering::Acquire) {
        return -2;
    }
    match s.renderer.upload_plane(TileId {
        z: z as u8,
        x: x as u32,
        y: y as u32,
    }) {
        Ok(()) => 1,
        Err(UploadError::Capacity) => 0,
        Err(_) => -1,
    }
}
pub(crate) unsafe fn label_metadata(handle: i64, input: Buf) -> u8 {
    let env = &Env;
    // As JNI's with_env did: a panic or an unreadable buffer gives the default.
    match std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| -> Result<u8, BridgeError> {
            let size = env.get_direct_buffer_capacity(&input)?;
            if !(4..=4 + 512 * 40).contains(&size) {
                return Ok(0);
            }
            let bytes =
                unsafe { std::slice::from_raw_parts(env.get_direct_buffer_address(&input)?, size) };
            let count = u32::from_le_bytes(bytes[..4].try_into().unwrap()) as usize;
            if count > 512 || size != 4 + count * 40 {
                return Ok(0);
            }
            let mut sprites = Vec::with_capacity(count);
            for row in bytes[4..].chunks_exact(40) {
                let point = [
                    f64::from_le_bytes(row[..8].try_into().unwrap()),
                    f64::from_le_bytes(row[8..16].try_into().unwrap()),
                ];
                let f = |i| f32::from_le_bytes(row[i..i + 4].try_into().unwrap());
                let uv = [f(16), f(20), f(24), f(28)];
                let size = [f(32), f(36)];
                if point
                    .iter()
                    .any(|v| !v.is_finite() || !(0. ..=1.).contains(v))
                    || uv.iter().any(|v| !v.is_finite() || !(0. ..=1.).contains(v))
                    || size
                        .iter()
                        .any(|v| !v.is_finite() || *v <= 0. || *v > 2048.)
                {
                    return Ok(0);
                }
                sprites.push(crate::LabelSprite { point, uv, size });
            }
            let Ok(mut all) = states().lock() else {
                return Ok(0);
            };
            let Some(state) = all.get_mut(&(handle as u64)) else {
                return Ok(0);
            };
            state.renderer.set_label_metadata(sprites);
            Ok(1)
    })) {
        Ok(Ok(v)) => v,
        _ => 0,
    }
}
pub(crate) unsafe fn upload_interior(handle: i64, z: i32, x: i32, y: i32, token: i64, input: Buf) -> u8 {
    if !(1..=19).contains(&z) || x < 0 || y < 0 || x >= 1i32 << z || y >= 1i32 << z {
        return 0;
    }
    let env = &Env;
    // As JNI's with_env did: a panic or an unreadable buffer gives the default.
    match std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| -> Result<u8, BridgeError> {
            let size = 16 + 129 * 129 * 4;
            if env.get_direct_buffer_capacity(&input)? != size {
                return Ok(0);
            }
            let bytes =
                unsafe { std::slice::from_raw_parts(env.get_direct_buffer_address(&input)?, size) };
            let mut rect = [0; 4];
            for (i, row) in bytes[..16].chunks_exact(4).enumerate() {
                rect[i] = u32::from_le_bytes(row.try_into().unwrap()) as usize;
            }
            let heights = bytes[16..]
                .chunks_exact(4)
                .map(|row| f32::from_le_bytes(row.try_into().unwrap()))
                .collect();
            let Ok(mut all) = states().lock() else {
                return Ok(0);
            };
            let Some(state) = all.get_mut(&(handle as u64)) else {
                return Ok(0);
            };
            if state.device_lost.load(Ordering::Acquire) {
                return Ok(0);
            }
            Ok(state
                .renderer
                .upload_interior(
                    TileId {
                        z: z as u8,
                        x: x as u32,
                        y: y as u32,
                    },
                    token as u64,
                    heights,
                    rect,
                )
                .is_ok() as u8)
    })) {
        Ok(Ok(v)) => v,
        _ => 0,
    }
}
pub(crate) fn clear_interior(handle: i64, z: i32, x: i32, y: i32, token: i64) -> () {
    if !(1..=19).contains(&z) || x < 0 || y < 0 || x >= 1i32 << z || y >= 1i32 << z {
        return;
    }
    if let Ok(mut all) = states().lock() {
        if let Some(state) = all.get_mut(&(handle as u64)) {
            state.renderer.clear_interior(
                TileId {
                    z: z as u8,
                    x: x as u32,
                    y: y as u32,
                },
                token as u64,
            );
        }
    }
}
pub(crate) unsafe fn frame_stats(handle: i64, buffer: Buf) -> () {
    let env = &Env;
    // As JNI's with_env did: a panic or an unreadable buffer gives the default.
    match std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| -> Result<(), BridgeError> {
            let output = buffer;
            if env.get_direct_buffer_capacity(&output)? < 112 {
                return Ok(());
            }
            let bytes = unsafe {
                std::slice::from_raw_parts_mut(env.get_direct_buffer_address(&output)?, 112)
            };
            if let Ok(map) = states().lock() {
                if let Some(s) = map.get(&(handle as u64)) {
                    let values = [
                        s.acquire_ns,
                        s.latch_ns,
                        s.submitted_revision,
                        s.presentation.actual,
                        s.presentation.input_to_display,
                        s.presentation.revision,
                        s.presentation.pending(),
                        s.presentation.refresh,
                        s.presentation.available() as u64,
                        s.renderer.gpu_backlog() as u64,
                        s.renderer.route_gpu.uploaded_bytes,
                        s.renderer.overlay.texture_bytes(),
                        s.renderer.route_gpu.uploads,
                        s.renderer.overlay.renders,
                    ];
                    for (chunk, value) in bytes.chunks_exact_mut(8).zip(values) {
                        chunk.copy_from_slice(&value.to_le_bytes());
                    }
                }
            }
            Ok(())
    })) {
        Ok(Ok(v)) => v,
        _ => (),
    }
}
pub(crate) fn discard_frame(handle: i64) -> () {
    protect(|| {
        if let Ok(mut map) = states().lock() {
            if let Some(s) = map.get_mut(&(handle as u64)) {
                s.pending_frame.take();
            }
        }
    });
}

#[cfg(test)]
mod tests {
    use super::*;
    fn buf(v: &mut [u8]) -> Buf {
        Buf::new(v.as_mut_ptr(), v.len())
    }
    #[test]
    fn plan_writes_tiles_into_the_buffer() {
        // Over Aoraki/Mount Cook, as the apps ask for tiles.
        let mut out = vec![0u8; 512 * 12];
        let n = unsafe { plan(1080, 2200, 170.14, -43.6, 11.0, 0., 60., 1500., 160, 2.0, 15, 0.1, buf(&mut out)) };
        assert!(n > 0, "tiles planned");
        for row in out[..n as usize * 12].chunks_exact(12) {
            let z = u32::from_le_bytes(row[0..4].try_into().unwrap());
            let x = u32::from_le_bytes(row[4..8].try_into().unwrap());
            let y = u32::from_le_bytes(row[8..12].try_into().unwrap());
            assert!(z <= 22 && x < 1 << z && y < 1 << z, "a valid tile {z}/{x}/{y}");
        }
    }
    #[test]
    fn unreadable_or_short_buffers_give_the_old_defaults() {
        // As when JNI could not read a buffer: the call's default, no panic.
        assert_eq!(unsafe { plan(1080, 2200, 170.14, -43.6, 11.0, 0., 60., 1500., 160, 2.0, 15, 0.1, Buf::INVALID) }, 0);
        assert_eq!(unsafe { plan(1080, 2200, 170.14, -43.6, 11.0, 0., 60., 1500., 160, 2.0, 15, 0.1, Buf::NULL) }, 0);
        let mut small = [0u8; 4];
        assert_eq!(unsafe { plan(1080, 2200, 170.14, -43.6, 11.0, 0., 60., 1500., 160, 2.0, 15, 0.1, buf(&mut small)) }, 0);
        assert_eq!(unsafe { stats(buf(&mut small)) }, 0);
        // Calls on a session that does not exist do nothing.
        let mut out = [0u8; 64];
        assert_eq!(unsafe { project(987_654, buf(&mut out), buf(&mut out.clone())) }, 0);
        assert_eq!(unsafe { coverage(987_654, Buf::NULL, 0., 0., 1., 1.) }, 0);
    }
    #[test]
    fn stats_counts_sessions() {
        let mut out = [0xffu8; 12];
        assert_eq!(unsafe { stats(buf(&mut out)) }, 1);
        assert_eq!(u32::from_le_bytes(out[0..4].try_into().unwrap()), states().lock().unwrap().len() as u32);
    }
}
