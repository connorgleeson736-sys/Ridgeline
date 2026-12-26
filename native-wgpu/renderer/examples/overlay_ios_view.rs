//! An iPhone's tilted view (390 x 844 points at 2x here), planned and drawn as the
//! iOS app does: imagery 96 tiles at the detail setting's target, terrain 48, every
//! image tile with map lines (a town or a dense track network), the camera panning
//! slowly. Reports, frame by frame, the visible tiles that show their lines and those
//! that do not, for each overlay pool size the app uses.
//!
//! cargo run --release --example overlay_ios_view [-- pool_mib detail pitch]
use ridgeline_renderer::selection::{View, plan_with_surface_focus};
use ridgeline_renderer::{CartographicPath, Renderer, TileId, mercator};
use std::collections::HashSet;

fn main() {
    pollster::block_on(run());
}

async fn run() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let pool: usize = args.first().and_then(|a| a.parse().ok()).unwrap_or(40);
    let detail: i32 = args.get(1).and_then(|a| a.parse().ok()).unwrap_or(1);
    let pitch: f32 = args.get(2).and_then(|a| a.parse().ok()).unwrap_or(70.);
    let (pw, ph, scale) = (390u32, 844u32, 2u32);
    let mut descriptor = wgpu::InstanceDescriptor::new_without_display_handle();
    descriptor.backends = wgpu::Backends::VULKAN;
    let instance = wgpu::Instance::new(descriptor);
    let mut r = Renderer::new(&instance, None, Some(wgpu::TextureFormat::Rgba8Unorm), pw * scale, ph * scale).await.unwrap();
    r.set_tile_budget(128);
    r.set_overlay_layers(pool);
    let output = r.device.create_texture(&wgpu::TextureDescriptor {
        label: Some("view"),
        size: wgpu::Extent3d { width: pw * scale, height: ph * scale, depth_or_array_layers: 1 },
        mip_level_count: 1,
        sample_count: 1,
        dimension: wgpu::TextureDimension::D2,
        format: wgpu::TextureFormat::Rgba8Unorm,
        usage: wgpu::TextureUsages::RENDER_ATTACHMENT | wgpu::TextureUsages::COPY_SRC,
        view_formats: &[],
    });
    let target = output.create_view(&Default::default());
    // DetailPolicy.target (TilePlanning.swift).
    let image_target = 256. / 2f64.powf(detail as f64 * 0.25);
    let terrain_target = (512. / 2f64.powf(1. * 0.25)).round();
    let (lon0, lat0, zoom, bearing, elevation) = (170.10, -43.62, 13.5, 30f32, 1200f32);
    // Lines everywhere: a grid every 400 m over a large area round the view.
    let c0 = mercator(lon0, lat0);
    let step = 400. / 40_075_016. / (lat0.to_radians().cos());
    let span = 0.004;
    let mut lines = Vec::new();
    let n = (span * 2. / step) as i32;
    for i in 0..n {
        let o = -span + i as f64 * step;
        lines.push(CartographicPath { points: vec![[c0[0] - span, c0[1] + o], [c0[0] + span, c0[1] + o]], color: [1., 0.9, 0.2, 1.], width: 2., dash: [0., 0.] });
        lines.push(CartographicPath { points: vec![[c0[0] + o, c0[1] - span], [c0[0] + o, c0[1] + span]], color: [1., 0.9, 0.2, 1.], width: 2., dash: [3.6, 2.4] });
    }
    r.set_cartography(lines);
    let heights = vec![elevation; 129 * 129];
    let rgba = [90u8, 110, 80, 255].repeat(256 * 256);
    let mut geometry_held: HashSet<TileId> = HashSet::new();
    let mut images_held: HashSet<TileId> = HashSet::new();
    let (mut worst, mut total_missing, mut frames_missing, mut lost_events) = (0usize, 0usize, 0usize, 0usize);
    let mut previous: HashSet<TileId> = HashSet::new();
    let frames = 90;
    let mut first_shown = 0;
    for f in 0..frames {
        // A slow pan forwards (about 25 m a frame), as a finger dragging the map.
        let d = f as f64 * 25. / 111_000.;
        let lat = lat0 + d * (bearing as f64).to_radians().cos();
        let lon = lon0 + d * (bearing as f64).to_radians().sin() / lat0.to_radians().cos();
        let center = mercator(lon, lat);
        let view = View { width: pw, height: ph, center, zoom, bearing, pitch, elevation };
        let images = plan_with_surface_focus(&view, 96, image_target, 19, 1.0, None);
        let geometry = plan_with_surface_focus(&view, 48, terrain_target, 22, 1.0, None);
        for id in &geometry {
            if geometry_held.insert(*id) {
                let _ = r.upload_geometry(*id, &heights);
            }
        }
        for id in &images {
            if images_held.insert(*id) {
                let _ = r.upload_image(*id, &rgba);
            }
        }
        r.set_demand(geometry.clone(), images.clone());
        r.logical_zoom = Some(zoom);
        r.render(&target, center, zoom + (scale as f64).log2(), bearing, pitch, elevation);
        let (shown, missing) = r.overlay_coverage();
        let held: HashSet<TileId> = r.overlay_tiles().into_iter().collect();
        // A tile that held lines last frame and lost its texture this frame while still planned.
        let planned: HashSet<TileId> = images.iter().copied().collect();
        let lost = previous.iter().filter(|t| planned.contains(t) && !held.contains(t)).count();
        previous = held;
        if f == 0 {
            first_shown = shown;
        }
        if f >= 5 {
            worst = worst.max(missing);
            total_missing += missing;
            if missing > 0 {
                frames_missing += 1;
            }
            lost_events += lost;
        }
        if f % 15 == 0 || missing > 0 && f % 5 == 0 {
            println!("frame {f:3}: images planned {:3}, terrain {:2}, visible tiles with lines {:3} = shown {shown:3} + missing {missing:3}, lost {lost}", images.len(), geometry.len(), shown + missing);
        }
    }
    let _ = first_shown;
    println!("textures painted: {}", r.cartography_jobs());
    println!(
        "pool {pool} MiB, imagery detail {detail}, pitch {pitch}: frames with tiles missing lines {frames_missing}/{} · worst {worst} · average {:.1} · textures lost while planned {lost_events}",
        frames - 5,
        total_missing as f64 / (frames - 5) as f64
    );
}
