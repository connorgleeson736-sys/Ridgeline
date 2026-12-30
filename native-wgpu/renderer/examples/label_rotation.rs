//! Labels must show at every rotation of the map. Flat ground (nothing can hide a
//! name), a grid of labels around the centre, the camera turned through a full
//! circle at several tilts. At each bearing, per label: on screen by the CPU
//! projection (placement's input), visible by the terrain probe (placement's
//! other input), and actually drawn (read back from the image). A label on screen
//! must be reported visible and be drawn, whatever the bearing.
use ridgeline_renderer::{LabelSprite, Renderer, TileId};
const SIZE: u32 = 320;
fn main() {
    pollster::block_on(run());
}
fn read(r: &Renderer, output: &wgpu::Texture) -> Vec<u8> {
    let buffer = r.device.create_buffer(&wgpu::BufferDescriptor {
        label: Some("readback"),
        size: (SIZE * SIZE * 4) as u64,
        usage: wgpu::BufferUsages::COPY_DST | wgpu::BufferUsages::MAP_READ,
        mapped_at_creation: false,
    });
    let mut encoder = r.device.create_command_encoder(&Default::default());
    encoder.copy_texture_to_buffer(
        output.as_image_copy(),
        wgpu::TexelCopyBufferInfo {
            buffer: &buffer,
            layout: wgpu::TexelCopyBufferLayout { offset: 0, bytes_per_row: Some(SIZE * 4), rows_per_image: Some(SIZE) },
        },
        wgpu::Extent3d { width: SIZE, height: SIZE, depth_or_array_layers: 1 },
    );
    r.queue.submit([encoder.finish()]);
    let (tx, rx) = std::sync::mpsc::channel();
    buffer.slice(..).map_async(wgpu::MapMode::Read, move |result| {
        tx.send(result).unwrap();
    });
    r.device.poll(wgpu::PollType::wait_indefinitely()).unwrap();
    rx.recv().unwrap().unwrap();
    let result = buffer.slice(..).get_mapped_range().unwrap().to_vec();
    buffer.unmap();
    result
}
const N: usize = 25;
/// Per bearing: (labels on screen, of those reported visible by the probe, of those drawn).
async fn sweep(instance: &wgpu::Instance, pitch: f32, bearings: &[f32], verbose: bool) -> Vec<(usize, usize, usize)> {
    let mut r = Renderer::new(instance, None, Some(wgpu::TextureFormat::Rgba8Unorm), SIZE, SIZE).await.unwrap();
    let id = TileId { z: 11, x: 1991, y: 1300 };
    let b = id.bounds();
    let (w, h) = (b[2] - b[0], b[3] - b[1]);
    // Flat ground at 500 m, black: a label's pixels are its colour times its opacity.
    r.upload(id, &vec![500.; 129 * 129], &[0u8, 0, 0, 255].repeat(256 * 256)).unwrap();
    let output = r.device.create_texture(&wgpu::TextureDescriptor {
        label: Some("rotation"),
        size: wgpu::Extent3d { width: SIZE, height: SIZE, depth_or_array_layers: 1 },
        mip_level_count: 1,
        sample_count: 1,
        dimension: wgpu::TextureDimension::D2,
        format: wgpu::TextureFormat::Rgba8Unorm,
        usage: wgpu::TextureUsages::RENDER_ATTACHMENT | wgpu::TextureUsages::COPY_SRC,
        view_formats: &[],
    });
    let target = output.create_view(&Default::default());
    // Label k: red 255, green 8k, blue 255.
    let mut atlas = Vec::new();
    for k in 0..N {
        for _ in 0..4 {
            atlas.extend_from_slice(&[255, (8 * k) as u8, 255, 255]);
        }
    }
    let width = (N * 4) as u32;
    // A 5 x 5 grid around the centre, within the middle of the tile.
    let points: Vec<[f64; 2]> = (0..N).map(|k| [b[0] + w * (0.3 + 0.1 * (k % 5) as f64), b[1] + h * (0.3 + 0.1 * (k / 5) as f64)]).collect();
    let sprites: Vec<LabelSprite> = (0..N)
        .map(|k| LabelSprite { point: points[k], uv: [(k * 4 + 1) as f32 / width as f32, 0., 2. / width as f32, 1.], size: [10., 6.] })
        .collect();
    r.set_label_atlas(width, 1, &atlas, sprites);
    r.select_labels((0..N).map(|k| (k, [-5., -3.], 0.)).collect());
    let centre = [b[0] + w * 0.5, b[1] + h * 0.5];
    let zoom = 12.0;
    let mut out = Vec::new();
    for &bearing in bearings {
        // Turn there in steps (as a two-finger rotation does), then hold still
        // long enough for the fades (0.2 s) and the probe's readback to settle.
        for _ in 0..30 {
            r.render(&target, centre, zoom, bearing, pitch, 1500.);
            std::thread::sleep(std::time::Duration::from_millis(16));
        }
        let pixels = read(&r, &output);
        let mut drawn = [false; N];
        for p in pixels.chunks_exact(4) {
            if p[0] < 120 || p[2] < 120 || (p[0] as i32 - p[2] as i32).abs() > 6 {
                continue;
            }
            let a = p[0] as f32 / 255.;
            let k = ((p[1] as f32 / a) / 8.).round() as usize;
            if k < N {
                drawn[k] = true;
            }
        }
        let projected = r.project_points(&points);
        // Well inside the image: a label at the very edge may be clipped legitimately.
        let inside: Vec<bool> = projected.iter().map(|p| p[2] != 0. && p[0] > 20. && p[1] > 20. && p[0] < SIZE as f32 - 20. && p[1] < SIZE as f32 - 20.).collect();
        let visible: Vec<bool> = match r.label_visibility() {
            Some((_, v)) => (0..N).map(|k| v.get(k).copied().unwrap_or(0) > 127).collect(),
            None => vec![false; N],
        };
        let on = inside.iter().filter(|x| **x).count();
        let seen = (0..N).filter(|&k| inside[k] && visible[k]).count();
        let shown = (0..N).filter(|&k| inside[k] && drawn[k]).count();
        if verbose {
            let row = |f: &dyn Fn(usize) -> bool| -> String { (0..N).map(|k| if !inside[k] { ' ' } else if f(k) { '#' } else { '.' }).collect() };
            println!("pitch {pitch:4} bearing {bearing:6}: on screen {on:2}, probe {seen:2} [{}], drawn {shown:2} [{}]", row(&|k| visible[k]), row(&|k| drawn[k]));
        }
        out.push((on, seen, shown));
    }
    out
}
async fn run() {
    let gles = std::env::args().any(|s| s == "--gles");
    let verbose = std::env::args().any(|s| s == "--verbose");
    let mut descriptor = wgpu::InstanceDescriptor::new_without_display_handle();
    descriptor.backends = if gles { wgpu::Backends::GL } else { wgpu::Backends::VULKAN };
    let instance = wgpu::Instance::new(descriptor);
    let bearings: Vec<f32> = (0..12).map(|i| -180. + 30. * i as f32).chain([7., 93., 181., 271., 359.]).collect();
    let mut missing_probe = 0;
    let mut missing_drawn = 0;
    let mut total = 0;
    for pitch in [0., 45., 70.] {
        for (on, seen, shown) in sweep(&instance, pitch, &bearings, verbose).await {
            total += on;
            missing_probe += on - seen;
            missing_drawn += on - shown;
        }
    }
    println!(
        "label rotation ({}): {total} label-views on screen; {missing_probe} not reported visible, {missing_drawn} not drawn",
        if gles { "GLES" } else { "Vulkan" }
    );
    if std::env::args().any(|s| s == "--check") {
        assert!(total > 0, "labels are on screen");
        assert_eq!(missing_probe, 0, "every label on screen over flat ground is visible to placement, at every bearing");
        assert_eq!(missing_drawn, 0, "every label on screen over flat ground is drawn, at every bearing");
        println!("PASS label rotation: every label shows at every bearing and tilt");
    }
}
