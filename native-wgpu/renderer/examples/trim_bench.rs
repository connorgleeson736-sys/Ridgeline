//! Eviction cost: uploads synthetic tiles across a z14 grid past the tile
//! budget and reports the time per upload (which includes the trims).
use ridgeline_renderer::{Renderer, TileId};
use std::time::Instant;
fn main() {
    pollster::block_on(run());
}
async fn run() {
    let instance = wgpu::Instance::new(wgpu::InstanceDescriptor::new_without_display_handle());
    let mut r = Renderer::new(&instance, None, Some(wgpu::TextureFormat::Rgba8Unorm), 512, 512)
        .await
        .unwrap();
    let budget: usize = std::env::args().nth(1).and_then(|v| v.parse().ok()).unwrap_or(160);
    r.set_tile_budget(budget);
    let target = r.device.create_texture(&wgpu::TextureDescriptor {
        label: None,
        size: wgpu::Extent3d { width: 512, height: 512, depth_or_array_layers: 1 },
        mip_level_count: 1,
        sample_count: 1,
        dimension: wgpu::TextureDimension::D2,
        format: wgpu::TextureFormat::Rgba8Unorm,
        usage: wgpu::TextureUsages::RENDER_ATTACHMENT,
        view_formats: &[],
    });
    let view = target.create_view(&Default::default());
    let heights: Vec<f32> = (0..129 * 129).map(|i| (i % 129) as f32).collect();
    let rgba = vec![128u8; 256 * 256 * 4];
    let (cx, cy, z) = (16100u32, 10300u32, 14u8);
    let n = 1u32 << z;
    let center = [(cx as f64 + 0.5) / n as f64, (cy as f64 + 0.5) / n as f64];
    r.render(&view, center, 14.5, 0., 60., 500.);
    let mut times = Vec::new();
    for ring in 0..16u32 {
        for dy in 0..=2 * ring {
            for dx in 0..=2 * ring {
                if dx != 0 && dx != 2 * ring && dy != 0 && dy != 2 * ring {
                    continue;
                }
                let id = TileId { z, x: cx + dx - ring, y: cy + dy - ring };
                let t = Instant::now();
                let _ = r.upload(id, &heights, &rgba);
                times.push(t.elapsed().as_secs_f64() * 1e3);
            }
        }
        if ring % 4 == 3 {
            r.render(&view, center, 14.5, 0., 60., 500.);
        }
    }
    // Mixed levels: parents and children of tiles near the centre, so trims
    // also meet tiles with resident ancestors and descendants.
    for dy in 0..6u32 {
        for dx in 0..6u32 {
            let base = TileId { z, x: cx - 3 + dx, y: cy - 3 + dy };
            let _ = r.upload(base.parent().unwrap(), &heights, &rgba);
            let _ = r.upload(base.children()[(dx + dy) as usize % 4], &heights, &rgba);
        }
    }
    r.render(&view, center, 14.5, 0., 60., 500.);
    let t = Instant::now();
    r.set_tile_budget(24);
    println!("bulk trim to 24: {:.2} ms", t.elapsed().as_secs_f64() * 1e3);
    let over: Vec<f64> = times[budget.min(times.len())..].to_vec();
    let mean = |v: &[f64]| v.iter().sum::<f64>() / v.len().max(1) as f64;
    println!(
        "uploads {} mean {:.3} ms; past budget {} mean {:.3} ms",
        times.len(),
        mean(&times[..budget.min(times.len())]),
        over.len(),
        mean(&over)
    );
}
