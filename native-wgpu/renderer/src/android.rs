//! The Android bridge (NativeBridge.kt, JNI): Android's window as the renderer's
//! surface, and each JNI call unwrapped to the shared engine call (session.rs).
use super::session::{self, Buf, SurfaceSource};
use ndk::native_window::NativeWindow;
use raw_window_handle::{DisplayHandle, HandleError, HasDisplayHandle, HasWindowHandle};
use std::{
    ffi::c_void,
    sync::{Arc, atomic::Ordering},
};
#[derive(Debug)]
struct AndroidDisplay;
impl HasDisplayHandle for AndroidDisplay {
    fn display_handle(&self) -> Result<DisplayHandle<'_>, HandleError> {
        // SAFETY: Android's display token is stateless; ANativeWindow ownership
        // remains with the session, beyond the lifetime of its surface.
        Ok(unsafe {
            DisplayHandle::borrow_raw(raw_window_handle::AndroidDisplayHandle::new().into())
        })
    }
}
/// The app's window (a SurfaceView's Surface) as the renderer's drawing surface.
struct AndroidWindow(NativeWindow);
impl SurfaceSource for AndroidWindow {
    fn instance(&self, backend: wgpu::Backends) -> wgpu::Instance {
        let mut descriptor =
            wgpu::InstanceDescriptor::new_with_display_handle(Box::new(AndroidDisplay));
        descriptor.backends = backend;
        // Older Vulkan drivers (including emulator SwiftShader) reject the
        // newly standardized WGSL OpSource debug-language enum. Source debug
        // metadata is optional; retain API validation without emitting it.
        descriptor.flags.remove(wgpu::InstanceFlags::DEBUG);
        wgpu::Instance::new(descriptor)
    }
    unsafe fn surface(&self, instance: &wgpu::Instance) -> Result<wgpu::Surface<'static>, String> {
        // SAFETY: the session owns the ANativeWindow until after its Surface drops.
        let target = wgpu::SurfaceTargetUnsafe::RawHandle {
            raw_display_handle: Some(raw_window_handle::AndroidDisplayHandle::new().into()),
            raw_window_handle: self.0.window_handle().map_err(|e| e.to_string())?.as_raw(),
        };
        unsafe { instance.create_surface_unsafe(target) }.map_err(|e| e.to_string())
    }
    fn boxed(&self) -> Box<dyn SurfaceSource> {
        Box::new(AndroidWindow(self.0.clone()))
    }
}
/// A JNI direct ByteBuffer's memory; a null object gives Buf::NULL, one JNI cannot
/// read Buf::INVALID (the call then fails as before).
unsafe fn direct(env: *mut jni::sys::JNIEnv, obj: jni::sys::jobject) -> Buf {
    if obj.is_null() {
        return Buf::NULL;
    }
    let mut env = unsafe { jni::EnvUnowned::from_raw(env) };
    match env
        .with_env(|env| -> Result<Buf, jni::errors::Error> {
            let buffer = unsafe { jni::objects::JByteBuffer::from_raw(env, obj) };
            let capacity = env.get_direct_buffer_capacity(&buffer)?;
            let address = env.get_direct_buffer_address(&buffer)?;
            Ok(Buf::new(address, capacity))
        })
        .into_outcome()
    {
        jni::Outcome::Ok(buffer) => buffer,
        _ => Buf::INVALID,
    }
}
#[unsafe(no_mangle)]
pub unsafe extern "system" fn Java_nz_ridgeline_nativeapp_NativeBridge_create(
    env: *mut c_void,
    _class: *mut c_void,
    surface: *mut c_void,
    w: i32,
    h: i32,
) -> i64 {
    session::protect(|| {
        let Some(window) = (unsafe { NativeWindow::from_surface(env.cast(), surface.cast()) }) else {
            session::log("Initialization failed: No native window");
            return 0;
        };
        // A surface must be owned by one graphics API. Probing both at once
        // can connect the same Android buffer queue twice on emulated Vulkan.
        let backends = if session::PREFERRED_BACKEND.load(Ordering::Relaxed) == 2 {
            [wgpu::Backends::GL, wgpu::Backends::VULKAN]
        } else {
            [wgpu::Backends::VULKAN, wgpu::Backends::GL]
        };
        session::create(&AndroidWindow(window), w, h, &backends)
    })
}
#[unsafe(no_mangle)]
pub unsafe extern "system" fn Java_nz_ridgeline_nativeapp_NativeBridge_frameWake(
    raw: *mut jni::sys::JNIEnv,
    _class: jni::sys::jclass,
    handle: i64,
    callback: jni::sys::jobject,
) {
    let mut env = unsafe { jni::EnvUnowned::from_raw(raw) };
    let _ = env
        .with_env(|env| -> Result<(), jni::errors::Error> {
            let callback = unsafe { jni::objects::JObject::from_raw(env, callback) };
            let global = env.new_global_ref(callback)?;
            let vm = env.get_java_vm()?;
            let wake = Arc::new(move || {
                let _ = vm.attach_current_thread(|env| -> Result<(), jni::errors::Error> {
                    env.call_method(&global, jni::jni_str!("run"), jni::jni_sig!("()V"), &[])?;
                    Ok(())
                });
            });
            session::frame_wake(handle, wake);
            Ok(())
        })
        .into_outcome();
}
#[unsafe(no_mangle)]
pub unsafe extern "system" fn Java_nz_ridgeline_nativeapp_NativeBridge_destroy(
    _env: *mut jni::sys::JNIEnv,
    _class: jni::sys::jclass,
    handle: i64,
) {
    session::destroy(handle)
}
#[unsafe(no_mangle)]
pub unsafe extern "system" fn Java_nz_ridgeline_nativeapp_NativeBridge_acquire(
    _env: *mut jni::sys::JNIEnv,
    _class: jni::sys::jclass,
    handle: i64,
    w: i32,
    h: i32,
) -> i32 {
    session::acquire(handle, w, h)
}
#[unsafe(no_mangle)]
pub unsafe extern "system" fn Java_nz_ridgeline_nativeapp_NativeBridge_prepareFrame(
    _env: *mut jni::sys::JNIEnv,
    _class: jni::sys::jclass,
    handle: i64,
    nanos: i64,
    idle: u8,
) {
    session::prepare_frame(handle, nanos, idle)
}
#[unsafe(no_mangle)]
pub unsafe extern "system" fn Java_nz_ridgeline_nativeapp_NativeBridge_render(
    _env: *mut jni::sys::JNIEnv,
    _class: jni::sys::jclass,
    handle: i64,
    w: i32,
    h: i32,
    lon: f64,
    lat: f64,
    zoom: f64,
    logical_zoom: f64,
    bearing: f32,
    pitch: f32,
    elevation: f32,
    camera_revision: i64,
    camera_input_ns: i64,
    camera_latch_ns: i64,
) -> i32 {
    session::render(handle, w, h, lon, lat, zoom, logical_zoom, bearing, pitch, elevation, camera_revision, camera_input_ns, camera_latch_ns)
}
#[unsafe(no_mangle)]
pub unsafe extern "system" fn Java_nz_ridgeline_nativeapp_NativeBridge_upload(
    env: *mut jni::sys::JNIEnv,
    _class: jni::sys::jclass,
    handle: i64,
    z: i32,
    x: i32,
    y: i32,
    heights: jni::sys::jobject,
    rgba: jni::sys::jobject,
) -> u8 {
    let heights = unsafe { direct(env, heights) };
    let rgba = unsafe { direct(env, rgba) };
    unsafe { session::upload(handle, z, x, y, heights, rgba) }
}
#[unsafe(no_mangle)]
pub unsafe extern "system" fn Java_nz_ridgeline_nativeapp_NativeBridge_tileBudget(
    _env: *mut jni::sys::JNIEnv,
    _class: jni::sys::jclass,
    handle: i64,
    tiles: i32,
) {
    session::tile_budget(handle, tiles)
}
/// Advanced view: disk-cache coverage grid (COVERAGE_SIZE squared RGBA) over
/// Mercator [west, north, east, south]; a null buffer hides it.
#[unsafe(no_mangle)]
pub unsafe extern "system" fn Java_nz_ridgeline_nativeapp_NativeBridge_coverage(
    env: *mut jni::sys::JNIEnv,
    _class: jni::sys::jclass,
    handle: i64,
    rgba: jni::sys::jobject,
    west: f64,
    north: f64,
    east: f64,
    south: f64,
) -> u8 {
    let rgba = unsafe { direct(env, rgba) };
    unsafe { session::coverage(handle, rgba, west, north, east, south) }
}
/// Dynamic resolution: render at `scale` now, keep `prepare`'s targets ready.
#[unsafe(no_mangle)]
pub unsafe extern "system" fn Java_nz_ridgeline_nativeapp_NativeBridge_renderScale(
    _env: *mut jni::sys::JNIEnv,
    _class: jni::sys::jclass,
    handle: i64,
    scale: f32,
    prepare: f32,
) {
    session::render_scale(handle, scale, prepare)
}
/// The centre of perspective raised by [fraction] of the view's height (a sheet over
/// the map's lower part): crate::set_view_shift.
#[unsafe(no_mangle)]
pub unsafe extern "system" fn Java_nz_ridgeline_nativeapp_NativeBridge_viewShift(
    _env: *mut jni::sys::JNIEnv,
    _class: jni::sys::jclass,
    fraction: f32,
) {
    session::view_shift(fraction)
}
/// Overlay texture pool size (1 MiB each), chosen from device RAM.
#[unsafe(no_mangle)]
pub unsafe extern "system" fn Java_nz_ridgeline_nativeapp_NativeBridge_overlayBudget(
    _env: *mut jni::sys::JNIEnv,
    _class: jni::sys::jclass,
    handle: i64,
    layers: i32,
) {
    session::overlay_budget(handle, layers)
}
#[unsafe(no_mangle)]
pub unsafe extern "system" fn Java_nz_ridgeline_nativeapp_NativeBridge_plan(
    env: *mut jni::sys::JNIEnv,
    _class: jni::sys::jclass,
    w: i32,
    h: i32,
    lon: f64,
    lat: f64,
    zoom: f64,
    bearing: f32,
    pitch: f32,
    elevation: f32,
    budget: i32,
    target: f64,
    max_zoom: i32,
    margin: f64,
    output: jni::sys::jobject,
) -> i32 {
    let output = unsafe { direct(env, output) };
    unsafe { session::plan(w, h, lon, lat, zoom, bearing, pitch, elevation, budget, target, max_zoom, margin, output) }
}
#[unsafe(no_mangle)]
pub unsafe extern "system" fn Java_nz_ridgeline_nativeapp_NativeBridge_planFocused(
    env: *mut jni::sys::JNIEnv,
    _class: jni::sys::jclass,
    w: i32,
    h: i32,
    lon: f64,
    lat: f64,
    zoom: f64,
    bearing: f32,
    pitch: f32,
    elevation: f32,
    budget: i32,
    target: f64,
    max_zoom: i32,
    margin: f64,
    focus_lon: f64,
    focus_lat: f64,
    focus_range: f64,
    output: jni::sys::jobject,
) -> i32 {
    let output = unsafe { direct(env, output) };
    unsafe { session::plan_focused(w, h, lon, lat, zoom, bearing, pitch, elevation, budget, target, max_zoom, margin, focus_lon, focus_lat, focus_range, output) }
}
#[unsafe(no_mangle)]
pub unsafe extern "system" fn Java_nz_ridgeline_nativeapp_NativeBridge_stats(
    env: *mut jni::sys::JNIEnv,
    _class: jni::sys::jclass,
    output: jni::sys::jobject,
) -> i32 {
    let output = unsafe { direct(env, output) };
    unsafe { session::stats(output) }
}
#[unsafe(no_mangle)]
pub unsafe extern "system" fn Java_nz_ridgeline_nativeapp_NativeBridge_pick(
    env: *mut jni::sys::JNIEnv,
    _class: jni::sys::jclass,
    handle: i64,
    x: f64,
    y: f64,
    output: jni::sys::jobject,
) -> u8 {
    let output = unsafe { direct(env, output) };
    unsafe { session::pick(handle, x, y, output) }
}
#[unsafe(no_mangle)]
pub unsafe extern "system" fn Java_nz_ridgeline_nativeapp_NativeBridge_uploadGeometry(
    env: *mut jni::sys::JNIEnv,
    _class: jni::sys::jclass,
    handle: i64,
    z: i32,
    x: i32,
    y: i32,
    data: jni::sys::jobject,
) -> u8 {
    let data = unsafe { direct(env, data) };
    unsafe { session::upload_geometry(handle, z, x, y, data) }
}
#[unsafe(no_mangle)]
pub unsafe extern "system" fn Java_nz_ridgeline_nativeapp_NativeBridge_uploadImage(
    env: *mut jni::sys::JNIEnv,
    _class: jni::sys::jclass,
    handle: i64,
    z: i32,
    x: i32,
    y: i32,
    data: jni::sys::jobject,
) -> u8 {
    let data = unsafe { direct(env, data) };
    unsafe { session::upload_image(handle, z, x, y, data) }
}
#[unsafe(no_mangle)]
pub unsafe extern "system" fn Java_nz_ridgeline_nativeapp_NativeBridge_uploadGeometryResult(
    env: *mut jni::sys::JNIEnv,
    _class: jni::sys::jclass,
    handle: i64,
    z: i32,
    x: i32,
    y: i32,
    data: jni::sys::jobject,
) -> i32 {
    let data = unsafe { direct(env, data) };
    unsafe { session::upload_geometry_result(handle, z, x, y, data) }
}
#[unsafe(no_mangle)]
pub unsafe extern "system" fn Java_nz_ridgeline_nativeapp_NativeBridge_uploadImageResult(
    env: *mut jni::sys::JNIEnv,
    _class: jni::sys::jclass,
    handle: i64,
    z: i32,
    x: i32,
    y: i32,
    data: jni::sys::jobject,
) -> i32 {
    let data = unsafe { direct(env, data) };
    unsafe { session::upload_image_result(handle, z, x, y, data) }
}
#[unsafe(no_mangle)]
pub unsafe extern "system" fn Java_nz_ridgeline_nativeapp_NativeBridge_replaceImageResult(
    env: *mut jni::sys::JNIEnv,
    _class: jni::sys::jclass,
    handle: i64,
    z: i32,
    x: i32,
    y: i32,
    data: jni::sys::jobject,
) -> i32 {
    let data = unsafe { direct(env, data) };
    unsafe { session::replace_image_result(handle, z, x, y, data) }
}
#[unsafe(no_mangle)]
pub unsafe extern "system" fn Java_nz_ridgeline_nativeapp_NativeBridge_uploadResult(
    env: *mut jni::sys::JNIEnv,
    _class: jni::sys::jclass,
    handle: i64,
    z: i32,
    x: i32,
    y: i32,
    heights: jni::sys::jobject,
    rgba: jni::sys::jobject,
) -> i32 {
    let heights = unsafe { direct(env, heights) };
    let rgba = unsafe { direct(env, rgba) };
    unsafe { session::upload_result(handle, z, x, y, heights, rgba) }
}
#[unsafe(no_mangle)]
pub unsafe extern "system" fn Java_nz_ridgeline_nativeapp_NativeBridge_residency(
    env: *mut jni::sys::JNIEnv,
    _class: jni::sys::jclass,
    handle: i64,
    output: jni::sys::jobject,
) -> u8 {
    let output = unsafe { direct(env, output) };
    unsafe { session::residency(handle, output) }
}
#[unsafe(no_mangle)]
pub unsafe extern "system" fn Java_nz_ridgeline_nativeapp_NativeBridge_mipmapProof(
    env: *mut jni::sys::JNIEnv,
    _class: jni::sys::jclass,
    handle: i64,
    output: jni::sys::jobject,
) -> u8 {
    let output = unsafe { direct(env, output) };
    unsafe { session::mipmap_proof(handle, output) }
}
#[unsafe(no_mangle)]
pub unsafe extern "system" fn Java_nz_ridgeline_nativeapp_NativeBridge_routes(
    env: *mut jni::sys::JNIEnv,
    _class: jni::sys::jclass,
    handle: i64,
    input: jni::sys::jobject,
) -> u8 {
    let input = unsafe { direct(env, input) };
    unsafe { session::routes(handle, input) }
}
#[unsafe(no_mangle)]
pub unsafe extern "system" fn Java_nz_ridgeline_nativeapp_NativeBridge_waypoints(
    env: *mut jni::sys::JNIEnv,
    _class: jni::sys::jclass,
    handle: i64,
    output: jni::sys::jobject,
) -> i32 {
    let output = unsafe { direct(env, output) };
    unsafe { session::waypoints(handle, output) }
}
/// Immutable bounded source demand, applied by the GPU owner before uploads.
#[unsafe(no_mangle)]
pub unsafe extern "system" fn Java_nz_ridgeline_nativeapp_NativeBridge_demand(
    env: *mut jni::sys::JNIEnv,
    _class: jni::sys::jclass,
    handle: i64,
    input: jni::sys::jobject,
) -> u8 {
    let input = unsafe { direct(env, input) };
    unsafe { session::demand(handle, input) }
}
#[unsafe(no_mangle)]
pub unsafe extern "system" fn Java_nz_ridgeline_nativeapp_NativeBridge_cameraSafety(
    env: *mut jni::sys::JNIEnv,
    _class: jni::sys::jclass,
    handle: i64,
    w: i32,
    h: i32,
    lon: f64,
    lat: f64,
    zoom: f64,
    bearing: f32,
    pitch: f32,
    elevation: f32,
    output: jni::sys::jobject,
) -> u8 {
    let output = unsafe { direct(env, output) };
    unsafe { session::camera_safety(handle, w, h, lon, lat, zoom, bearing, pitch, elevation, output) }
}
/// Background source-worker metadata; never analyze terrain in the frame loop.
#[unsafe(no_mangle)]
pub unsafe extern "system" fn Java_nz_ridgeline_nativeapp_NativeBridge_terrainProfile(
    env: *mut jni::sys::JNIEnv,
    _class: jni::sys::jclass,
    data: jni::sys::jobject,
) -> u8 {
    let data = unsafe { direct(env, data) };
    unsafe { session::terrain_profile(data) }
}
#[unsafe(no_mangle)]
pub unsafe extern "system" fn Java_nz_ridgeline_nativeapp_NativeBridge_releaseUnused(
    _env: *mut jni::sys::JNIEnv,
    _class: jni::sys::jclass,
    handle: i64,
) {
    session::release_unused(handle)
}
#[unsafe(no_mangle)]
pub unsafe extern "system" fn Java_nz_ridgeline_nativeapp_NativeBridge_gpuBacklog(
    _env: *mut jni::sys::JNIEnv,
    _class: jni::sys::jclass,
    handle: i64,
) -> i32 {
    session::gpu_backlog(handle)
}
/// Uncaptured GPU errors since launch (diagnostics).
#[unsafe(no_mangle)]
pub unsafe extern "system" fn Java_nz_ridgeline_nativeapp_NativeBridge_gpuErrors(
    _env: *mut jni::sys::JNIEnv,
    _class: jni::sys::jclass,
) -> i64 {
    session::gpu_errors()
}
#[unsafe(no_mangle)]
pub unsafe extern "system" fn Java_nz_ridgeline_nativeapp_NativeBridge_textureBackend(
    _env: *mut jni::sys::JNIEnv,
    _class: jni::sys::jclass,
    mode: i32,
) {
    session::texture_backend(mode)
}
#[unsafe(no_mangle)]
pub unsafe extern "system" fn Java_nz_ridgeline_nativeapp_NativeBridge_configure(
    env: *mut jni::sys::JNIEnv,
    _class: jni::sys::jclass,
    handle: i64,
    input: jni::sys::jobject,
) -> u8 {
    let input = unsafe { direct(env, input) };
    unsafe { session::configure(handle, input) }
}
#[unsafe(no_mangle)]
pub unsafe extern "system" fn Java_nz_ridgeline_nativeapp_NativeBridge_clearImages(
    _env: *mut jni::sys::JNIEnv,
    _class: jni::sys::jclass,
    handle: i64,
) {
    unsafe { session::clear_images(handle) }
}
#[unsafe(no_mangle)]
pub unsafe extern "system" fn Java_nz_ridgeline_nativeapp_NativeBridge_cartography(
    env: *mut jni::sys::JNIEnv,
    _class: jni::sys::jclass,
    handle: i64,
    input: jni::sys::jobject,
) -> i32 {
    let input = unsafe { direct(env, input) };
    unsafe { session::cartography(handle, input) }
}
#[unsafe(no_mangle)]
pub unsafe extern "system" fn Java_nz_ridgeline_nativeapp_NativeBridge_project(
    env: *mut jni::sys::JNIEnv,
    _class: jni::sys::jclass,
    handle: i64,
    input: jni::sys::jobject,
    output: jni::sys::jobject,
) -> i32 {
    let input = unsafe { direct(env, input) };
    let output = unsafe { direct(env, output) };
    unsafe { session::project(handle, input, output) }
}
/// As project, for the points of a curve in order (Renderer::project_curve).
#[unsafe(no_mangle)]
pub unsafe extern "system" fn Java_nz_ridgeline_nativeapp_NativeBridge_projectCurve(
    env: *mut jni::sys::JNIEnv,
    _class: jni::sys::jclass,
    handle: i64,
    input: jni::sys::jobject,
    output: jni::sys::jobject,
) -> i32 {
    let input = unsafe { direct(env, input) };
    let output = unsafe { direct(env, output) };
    unsafe { session::project_curve(handle, input, output) }
}
/// Terrain visibility of every current label candidate, for collision
/// placement: writes one byte per label (255 visible, 0 hidden or off screen)
/// and returns the visibility revision, or -1 before the first readback of
/// the current candidates (or if [output] is too small).
#[unsafe(no_mangle)]
pub unsafe extern "system" fn Java_nz_ridgeline_nativeapp_NativeBridge_labelVisibility(
    env: *mut jni::sys::JNIEnv,
    _class: jni::sys::jclass,
    handle: i64,
    output: jni::sys::jobject,
    count: i32,
) -> i64 {
    let output = unsafe { direct(env, output) };
    unsafe { session::label_visibility(handle, output, count) }
}
#[unsafe(no_mangle)]
pub unsafe extern "system" fn Java_nz_ridgeline_nativeapp_NativeBridge_labelAtlas(
    env: *mut jni::sys::JNIEnv,
    _class: jni::sys::jclass,
    handle: i64,
    width: i32,
    height: i32,
    rgba: jni::sys::jobject,
    metadata: jni::sys::jobject,
) -> u8 {
    let rgba = unsafe { direct(env, rgba) };
    let metadata = unsafe { direct(env, metadata) };
    unsafe { session::label_atlas(handle, width, height, rgba, metadata) }
}
/// Newly drawn label rows only: [rgba] holds rows y0.. of an atlas of the
/// same size as the renderer's. Returns 1, 2 if the sizes differ, 0 if invalid.
#[unsafe(no_mangle)]
pub unsafe extern "system" fn Java_nz_ridgeline_nativeapp_NativeBridge_labelAtlasRows(
    env: *mut jni::sys::JNIEnv,
    _class: jni::sys::jclass,
    handle: i64,
    width: i32,
    height: i32,
    y0: i32,
    rgba: jni::sys::jobject,
    metadata: jni::sys::jobject,
) -> i32 {
    let rgba = unsafe { direct(env, rgba) };
    let metadata = unsafe { direct(env, metadata) };
    unsafe { session::label_atlas_rows(handle, width, height, y0, rgba, metadata) }
}
#[unsafe(no_mangle)]
pub unsafe extern "system" fn Java_nz_ridgeline_nativeapp_NativeBridge_placeLabels(
    env: *mut jni::sys::JNIEnv,
    _class: jni::sys::jclass,
    handle: i64,
    input: jni::sys::jobject,
) -> u8 {
    let input = unsafe { direct(env, input) };
    unsafe { session::place_labels(handle, input) }
}
#[unsafe(no_mangle)]
pub unsafe extern "system" fn Java_nz_ridgeline_nativeapp_NativeBridge_inspect(
    _env: *mut jni::sys::JNIEnv,
    _class: jni::sys::jclass,
    handle: i64,
    longitude: f64,
    latitude: f64,
    enabled: u8,
) -> u8 {
    unsafe { session::inspect(handle, longitude, latitude, enabled) }
}
#[unsafe(no_mangle)]
pub unsafe extern "system" fn Java_nz_ridgeline_nativeapp_NativeBridge_location(
    _env: *mut jni::sys::JNIEnv,
    _class: jni::sys::jclass,
    handle: i64,
    longitude: f64,
    latitude: f64,
    enabled: u8,
) -> u8 {
    unsafe { session::location(handle, longitude, latitude, enabled) }
}
#[unsafe(no_mangle)]
pub unsafe extern "system" fn Java_nz_ridgeline_nativeapp_NativeBridge_clearGeometry(
    _env: *mut jni::sys::JNIEnv,
    _class: jni::sys::jclass,
    handle: i64,
) {
    unsafe { session::clear_geometry(handle) }
}
#[unsafe(no_mangle)]
pub unsafe extern "system" fn Java_nz_ridgeline_nativeapp_NativeBridge_pickSnapshot(
    env: *mut jni::sys::JNIEnv,
    _class: jni::sys::jclass,
    handle: i64,
    x: f64,
    y: f64,
    width: i32,
    height: i32,
    lon: f64,
    lat: f64,
    zoom: f64,
    bearing: f32,
    pitch: f32,
    elevation: f32,
    three_d: u8,
    relief: f32,
    output: jni::sys::jobject,
) -> u8 {
    let output = unsafe { direct(env, output) };
    unsafe { session::pick_snapshot(handle, x, y, width, height, lon, lat, zoom, bearing, pitch, elevation, three_d, relief, output) }
}
#[unsafe(no_mangle)]
pub unsafe extern "system" fn Java_nz_ridgeline_nativeapp_NativeBridge_uploadPlaneResult(
    _env: *mut jni::sys::JNIEnv,
    _class: jni::sys::jclass,
    handle: i64,
    z: i32,
    x: i32,
    y: i32,
) -> i32 {
    session::upload_plane_result(handle, z, x, y)
}
#[unsafe(no_mangle)]
pub unsafe extern "system" fn Java_nz_ridgeline_nativeapp_NativeBridge_labelMetadata(
    env: *mut jni::sys::JNIEnv,
    _class: jni::sys::jclass,
    handle: i64,
    input: jni::sys::jobject,
) -> u8 {
    let input = unsafe { direct(env, input) };
    unsafe { session::label_metadata(handle, input) }
}
#[unsafe(no_mangle)]
pub unsafe extern "system" fn Java_nz_ridgeline_nativeapp_NativeBridge_uploadInterior(
    env: *mut jni::sys::JNIEnv,
    _class: jni::sys::jclass,
    handle: i64,
    z: i32,
    x: i32,
    y: i32,
    token: i64,
    input: jni::sys::jobject,
) -> u8 {
    let input = unsafe { direct(env, input) };
    unsafe { session::upload_interior(handle, z, x, y, token, input) }
}
#[unsafe(no_mangle)]
pub unsafe extern "system" fn Java_nz_ridgeline_nativeapp_NativeBridge_clearInterior(
    _env: *mut jni::sys::JNIEnv,
    _class: jni::sys::jclass,
    handle: i64,
    z: i32,
    x: i32,
    y: i32,
    token: i64,
) {
    session::clear_interior(handle, z, x, y, token)
}
#[unsafe(no_mangle)]
pub unsafe extern "system" fn Java_nz_ridgeline_nativeapp_NativeBridge_frameStats(
    env: *mut jni::sys::JNIEnv,
    _class: jni::sys::jclass,
    handle: i64,
    buffer: jni::sys::jobject,
) {
    let buffer = unsafe { direct(env, buffer) };
    unsafe { session::frame_stats(handle, buffer) }
}
#[unsafe(no_mangle)]
pub unsafe extern "system" fn Java_nz_ridgeline_nativeapp_NativeBridge_discardFrame(
    _env: *mut jni::sys::JNIEnv,
    _class: jni::sys::jclass,
    handle: i64,
) {
    session::discard_frame(handle)
}
