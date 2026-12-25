//! Lines from a texture shared with neighbours (painted for an ancestor when the
//! pool is short) land where the tile's own texture puts them: the same tilted view
//! of 80 tiles, every one with lines, drawn with a pool of 12 MiB (32 textures, so
//! the further tiles share) and of 64 MiB (each its own), compared pixel by pixel.
//! Actual GPU execution.
use ridgeline_renderer::{CartographicPath, Renderer, TileId};
fn main() {
    pollster::block_on(run());
}
const W: u32 = 512;
const H: u32 = 512;
async fn draw(pool: usize, stand_in: bool) -> (Vec<u8>, usize, usize, usize) {
    let mut descriptor = wgpu::InstanceDescriptor::new_without_display_handle();
    descriptor.backends = wgpu::Backends::VULKAN;
    let instance = wgpu::Instance::new(descriptor);
    let mut r = Renderer::new(&instance, None, Some(wgpu::TextureFormat::Rgba8Unorm), W, H).await.unwrap();
    r.set_tile_budget(256);
    r.set_overlay_layers(pool);
    let (x0, y0) = (1991 * 8, 1300 * 8);
    let tile = |c: u32, row: u32| TileId { z: 14, x: x0 + c, y: y0 + row };
    for c in 0..10 {
        for row in 0..8 {
            if stand_in && (c, row) == (9, 7) {
                continue;
            }
            r.upload(tile(c, row), &vec![500.; 129 * 129], &[120u8, 120, 120, 255].repeat(256 * 256)).unwrap();
        }
    }
    // One photo still loading, its place held by a coarse one covering most of the view.
    if stand_in {
        r.upload(TileId { z: 11, x: 1991, y: 1300 }, &vec![500.; 129 * 129], &[120u8, 120, 120, 255].repeat(256 * 256)).unwrap();
        r.upload(TileId { z: 11, x: 1992, y: 1300 }, &vec![500.; 129 * 129], &[120u8, 120, 120, 255].repeat(256 * 256)).unwrap();
    }
    let (a, b) = (tile(0, 0).bounds(), tile(9, 7).bounds());
    // Diagonal lines (any misplacement shows) across every tile, one dashed.
    let mut lines = Vec::new();
    for k in 0..12 {
        let t = k as f64 / 12.;
        let y = a[1] + (b[3] - a[1]) * t;
        lines.push(CartographicPath { points: vec![[a[0], y], [b[2], y + (b[3] - a[1]) * 0.3]], color: [0., 1., 0., 1.], width: 3., dash: if k % 3 == 0 { [3.6, 2.4] } else { [0., 0.] } });
    }
    r.set_cartography(lines);
    let output = r.device.create_texture(&wgpu::TextureDescriptor {
        label: Some("share parity"),
        size: wgpu::Extent3d { width: W, height: H, depth_or_array_layers: 1 },
        mip_level_count: 1,
        sample_count: 1,
        dimension: wgpu::TextureDimension::D2,
        format: wgpu::TextureFormat::Rgba8Unorm,
        usage: wgpu::TextureUsages::RENDER_ATTACHMENT | wgpu::TextureUsages::COPY_SRC,
        view_formats: &[],
    });
    let target = output.create_view(&Default::default());
    let centre = [(a[0] + b[2]) / 2., (a[1] + b[3]) / 2. + (b[3] - a[1]) * 0.25];
    for i in 0..80 {
        r.render(&target, centre, 11.6, 20., 55., 500.);
        if i > 20 && !r.overlays_pending() {
            break;
        }
    }
    r.render(&target, centre, 11.6, 20., 55., 500.);
    let (shown, missing) = r.overlay_coverage();
    let shared = r.overlay_tiles().iter().filter(|t| t.z < 14).count();
    let buffer = r.device.create_buffer(&wgpu::BufferDescriptor { label: None, size: (W * H * 4) as u64, usage: wgpu::BufferUsages::COPY_DST | wgpu::BufferUsages::MAP_READ, mapped_at_creation: false });
    let mut encoder = r.device.create_command_encoder(&Default::default());
    encoder.copy_texture_to_buffer(
        output.as_image_copy(),
        wgpu::TexelCopyBufferInfo { buffer: &buffer, layout: wgpu::TexelCopyBufferLayout { offset: 0, bytes_per_row: Some(W * 4), rows_per_image: Some(H) } },
        wgpu::Extent3d { width: W, height: H, depth_or_array_layers: 1 },
    );
    r.queue.submit([encoder.finish()]);
    let (tx, rx) = std::sync::mpsc::channel();
    buffer.slice(..).map_async(wgpu::MapMode::Read, move |x| tx.send(x).unwrap());
    r.device.poll(wgpu::PollType::wait_indefinitely()).unwrap();
    rx.recv().unwrap().unwrap();
    let pixels = buffer.slice(..).get_mapped_range().unwrap().to_vec();
    (pixels, shown, missing, shared)
}
async fn run() {
    check(false).await;
    check(true).await;
}
async fn check(stand_in: bool) {
    println!("{}", if stand_in { "with a coarse photo standing in:" } else { "every photo loaded:" });
    let (small, shown_s, missing_s, shared) = draw(12, stand_in).await;
    let (big, shown_b, missing_b, _) = draw(64, stand_in).await;
    if let Ok(path) = std::env::var("SHARE_PNG") {
        std::fs::write(format!("{path}-{stand_in}-12.rgba"), &small).unwrap();
        std::fs::write(format!("{path}-{stand_in}-64.rgba"), &big).unwrap();
    }
    let green = |p: &[u8], i: usize| p[i * 4 + 1] as i32 - p[i * 4] as i32 > 40;
    let n = (W * H) as usize;
    let lit_big = (0..n).filter(|&i| green(&big, i)).count();
    let lit_small = (0..n).filter(|&i| green(&small, i)).count();
    // A line pixel in one image with no line pixel within 1 px in the other.
    let near = |p: &[u8], i: usize| {
        let (x, y) = ((i as u32 % W) as i32, (i as u32 / W) as i32);
        (-1..=1).any(|dy| (-1..=1).any(|dx| {
            let (u, v) = (x + dx, y + dy);
            u >= 0 && v >= 0 && u < W as i32 && v < H as i32 && green(p, (v as u32 * W + u as u32) as usize)
        }))
    };
    let stray = (0..n).filter(|&i| green(&small, i) && !near(&big, i)).count();
    let gone = (0..n).filter(|&i| green(&big, i) && !near(&small, i)).count();
    println!("pool 12: {shown_s} shown, {missing_s} missing, {shared} shared textures · pool 64: {shown_b} shown, {missing_b} missing");
    println!("line pixels: own textures {lit_big}, shared {lit_small}; shared lines away from the own ones {stray}, own lines missing from the shared {gone}");
    assert!(shared > 0, "the small pool shares textures");
    assert_eq!(missing_s, 0, "no tile without its lines");
    assert!(lit_big > 2000, "lines drawn ({lit_big})");
    assert!((stray as f64) < lit_big as f64 * 0.01 && (gone as f64) < lit_big as f64 * 0.01, "lines in the same places ({stray} stray, {gone} gone of {lit_big})");
    println!("PASS shared overlay textures: lines where each tile's own texture puts them (Vulkan)");
}
