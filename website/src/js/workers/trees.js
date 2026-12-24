// Every tree along a flyover's route, from LINZ's data: where and how tall from the laser
// surface less the ground, and the aerial photo to tell trees from rock, roofs and snow.
import { treetops, fill, crown, corridor } from '../core/canopy.js';
import { mercX, mercY } from '../core/light.js';

let key = '';
const S = 256, PAD = 5, STRIDE = 8; // numbers a tree: east, ground, south, turn, height, radius, shaded to, kind + 0.9 x steepness
const LINZ = 'https://basemaps.linz.govt.nz/v1/tiles';
async function pixels(url) {
  for (let go = 0; go < 3; go++) {
    try {
      const r = await fetch(url);
      if (r.status === 404 || r.status === 204) return null;
      if (!r.ok) throw new Error(r.status);
      const bitmap = await createImageBitmap(await r.blob(), { colorSpaceConversion: 'none', premultiplyAlpha: 'none' });
      const g = new OffscreenCanvas(S, S).getContext('2d', { willReadFrequently: true });
      g.drawImage(bitmap, 0, 0, bitmap.width, bitmap.height, 0, 0, S, S);
      const same = bitmap.width === S;
      bitmap.close();
      return { same, d: g.getImageData(0, 0, S, S).data };
    } catch { await new Promise((r) => setTimeout(r, 300 * 3 ** go)); }
  }
  return null;
}
const heights = (p) => { const h = new Float32Array(S * S); for (let i = 0; i < h.length; i++) h[i] = -10000 + (p.d[i * 4] * 65536 + p.d[i * 4 + 1] * 256 + p.d[i * 4 + 2]) * 0.1; return h; };
async function each(items, n, fn) { let i = 0; await Promise.all(Array.from({ length: n }, async () => { while (i < items.length) await fn(items[i++]); })); }
const random = (seed) => () => { seed = (seed + 0x6D2B79F5) | 0; let t = Math.imul(seed ^ (seed >>> 15), 1 | seed); t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t; return ((t ^ (t >>> 14)) >>> 0) / 4294967296; };

async function trees({ points, km, z, most, origin, unit, relief }) {
  let tiles = corridor(points, km, z, mercX, mercY);
  const cut = tiles.length > most;
  if (cut) tiles = tiles.slice(0, most); // the nearest to the route
  const n = 2 ** z, got = new Map(), photos = new Map();
  let missing = 0;
  await each(tiles, 16, async (t) => {
    const q = `${z}/${t.x}/${t.y}`;
    const [top, base] = await Promise.all([pixels(`${LINZ}/elevation-dsm/WebMercatorQuad/${q}.png?pipeline=terrain-rgb&api=${key}`), pixels(`${LINZ}/elevation/WebMercatorQuad/${q}.png?pipeline=terrain-rgb&api=${key}`)]);
    if (!top?.same || !base?.same) { missing++; return; }
    const a = heights(top), g = heights(base), c = new Float32Array(S * S);
    let known = 0;
    // Where LINZ has no surface yet its tiles read 0 m or less: no trees are known there.
    for (let i = 0; i < c.length; i++) { const v = a[i] - g[i]; if (v > -30) known++; c[i] = v > 0 && v < 60 ? v : 0; }
    if (known < c.length * 0.02) { missing++; return; }
    got.set(`${t.x}/${t.y}`, { ...t, c, g });
  });
  if (!got.size) return { count: 0, missing, tiles: tiles.length, cut };
  // The photo a zoom coarser: a pixel is about half a crown.
  const wanted = new Set([...got.values()].map((t) => `${t.x >> 1}/${t.y >> 1}`));
  await each([...wanted], 16, async (q) => { photos.set(q, (await pixels(`${LINZ}/aerial/WebMercatorQuad/${z - 1}/${q}.webp?api=${key}`))?.d); });
  const w = S + PAD * 2, cell = 1 / n / S / unit, chunks = [];
  const reach = (km * 1000), way = points.map((p) => [(mercX(p[0]) - origin[0]) / unit, (mercY(p[1]) - origin[1]) / unit]).filter((p, i, a) => !i || i === a.length - 1 || i % Math.max(1, Math.floor(a.length / 220)) === 0);
  let count = 0;
  for (const t of got.values()) {
    const pad = new Float32Array(w * w);
    for (let j = -1; j <= 1; j++) for (let i = -1; i <= 1; i++) {
      const o = got.get(`${t.x + i}/${t.y + j}`);
      if (!o) continue;
      const x0 = i < 0 ? S - PAD : 0, x1 = i > 0 ? PAD : S, y0 = j < 0 ? S - PAD : 0, y1 = j > 0 ? PAD : S;
      for (let y = y0; y < y1; y++) pad.set(o.c.subarray(y * S + x0, y * S + x1), (PAD + j * S + y) * w + PAD + i * S + x0);
    }
    const photo = photos.get(`${t.x >> 1}/${t.y >> 1}`), rnd = random(t.x * 7919 + t.y), found = treetops(pad, w, w, cell, PAD), tops = [];
    for (let f = 0; f < found.length; f += 3) tops.push(found[f], found[f + 1], found[f + 2], crown(found[f + 2]) / cell);
    // How near this tile comes to the route: further off the trees can stand a little wider.
    const mx = ((t.x + 0.5) / n - origin[0]) / unit, my = ((t.y + 0.5) / n - origin[1]) / unit, half = S * cell * 0.71;
    let off = Infinity;
    for (const p of way) off = Math.min(off, Math.hypot(p[0] - mx, p[1] - my));
    const inside = off + half < reach * 0.85;
    for (const v of fill(pad, w, w, cell, PAD, tops, rnd, 1.2 + 0.4 * Math.min(1, off / reach))) found.push(v);
    const data = new Float32Array((found.length / 3) * STRIDE);
    let k = 0, low = Infinity, high = -Infinity;
    for (let f = 0; f < found.length; f += 3) {
      const px = found[f], py = found[f + 1];
      let height = found[f + 2];
      const ix = Math.min(S - 1, px | 0), iy = Math.min(S - 1, py | 0), ground = t.g[iy * S + ix];
      const x = ((t.x + px / S) / n - origin[0]) / unit, y = ((t.y + py / S) / n - origin[1]) / unit;
      // Smaller towards the edge of what was fetched, so the forest has no wall at its end.
      let d = inside ? 0 : Infinity;
      if (!inside) for (const p of way) { const e = (p[0] - x) ** 2 + (p[1] - y) ** 2; if (e < d) d = e; }
      const edge = Math.min(1, (reach - Math.sqrt(d)) / (reach * 0.12));
      if (edge < 0.15) continue;
      let r = 0, g = 0, b = 0, m = 0;
      if (photo) {
        const cx = ((t.x & 1) * S + px) / 2, cy = ((t.y & 1) * S + py) / 2;
        for (let v = -1; v <= 1; v++) for (let u = -1; u <= 1; u++) { const qx = Math.round(cx - 0.5) + u, qy = Math.round(cy - 0.5) + v; if (qx < 0 || qy < 0 || qx >= S || qy >= S) continue; const q = (qy * S + qx) * 4; r += photo[q]; g += photo[q + 1]; b += photo[q + 2]; m++; }
      }
      if (m) { r /= m; g /= m; b /= m; } else { r = 58; g = 72; b = 50; }
      // Roofs, snow, bare rock and water also stand above the ground (or seem to on cliffs): not trees.
      // Dark pixels say little (deep shade, brown beech), and nothing else is that tall and dark.
      if (r + g + b > 190 && (r > 165 || b > g * 1.12 || r > g * 1.22 || (r + g + b > 300 && g < r * 1.12))) continue;
      // What stands in the sun's way (from the north, half way up the sky) shades it that high.
      if (height < 5 && (r + g + b > 330 || r > g * 1.04)) continue; // tussock, grass and gravel
      let shaded = 0;
      for (const step of [4, 7, 11, 16]) {
        const q = Math.round(py + PAD - step / cell), v = q < 0 ? 0 : pad[q * w + ix + PAD];
        shaded = Math.max(shaded, v - step * 0.95);
      }
      // 0 to 1 between slopes of about 22 and 35 degrees, over 4 cells either way.
      const ax = Math.max(0, ix - 4), bx = Math.min(S - 1, ix + 4), ay = Math.max(0, iy - 4), by = Math.min(S - 1, iy + 4);
      const slope = Math.hypot((t.g[iy * S + bx] - t.g[iy * S + ax]) / (bx - ax), (t.g[by * S + ix] - t.g[ay * S + ix]) / (by - ay)) / cell, steep = Math.max(0, Math.min(1, (slope - 0.4) / 0.3));
      const wild = rnd(), radius = Math.min(height * 0.5, Math.max(height * 0.14, crown(height) * (0.85 + rnd() * 0.45)));
      const kind = height > 21 ? (wild < 0.5 ? 0 : wild < 0.85 ? 1 : 2) : height > 12 ? (wild < 0.3 ? 0 : wild < 0.7 ? 1 : 2) : (wild < 0.2 ? 0 : wild < 0.55 ? 1 : 2);
      height *= edge;
      const o = k * STRIDE;
      data[o] = x; data[o + 1] = ground * relief - 0.6; data[o + 2] = y; data[o + 3] = rnd() * 6.2832;
      data[o + 4] = height + 0.6; data[o + 5] = radius * Math.sqrt(edge); data[o + 6] = Math.min(0.95, shaded / Math.max(1, height)); data[o + 7] = kind + 0.9 * steep;
      low = Math.min(low, data[o + 1]); high = Math.max(high, data[o + 1] + height);
      k++;
    }
    if (!k) continue;
    count += k;
    const at = [((t.x + 0.5) / n - origin[0]) / unit, (low + high) / 2, ((t.y + 0.5) / n - origin[1]) / unit], size = S * cell;
    chunks.push({ data: data.slice(0, k * STRIDE), count: k, at, radius: Math.hypot(size * 0.71, (high - low) / 2) + 8 });
  }
  return { count, chunks, missing, tiles: tiles.length, cut };
}

self.onmessage = async ({ data: m }) => {
  if (m.type === 'key') { key = encodeURIComponent(m.key); return; }
  if (m.type !== 'trees') return;
  try { const result = await trees(m); postMessage({ id: m.id, result }, (result.chunks || []).map((c) => c.data.buffer)); } catch (error) { postMessage({ id: m.id, error: String(error?.message || error) }); }
};
