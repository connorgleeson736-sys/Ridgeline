// Every tree along a flyover's route, from LINZ's data: where and how tall from the laser
// surface less the ground, each crown as wide and as lopsided as it was measured, and the aerial photo to tell trees from rock, roofs and snow.
import { treetops, crowns, fill, corridor } from '../core/canopy.js';
import { mercX, mercY } from '../core/light.js';
import { use, mix, pick } from '../core/species.js';

let key = '';
const S = 256, PAD = 5, STRIDE = 11; // numbers a tree: east, ground, south, turn, height, half-length, shaded to, which of `kinds`, half-width, crown's foot (part of the height), how high the canopy stands about it (the same)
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
// Each kind's crown foot, as a part of its height, and which other kind stands in for it.
const FOOT = [0.29, 0.24, 0.22, 0.336, 0.128, 0.24, 0.064, 0.24, 0.288, 0.16], ALIKE = [1, 0, 1, 4, 0, 6, 4, 2, 3, 4], MOST = 7;
let species = null; // the national grid of what grows where, fetched once
const grid = () => (species ||= fetch('/img/trees/forest.json').then((r) => (r.ok ? r.json() : Promise.reject(new Error(`forest ${r.status}`)))).then(use).catch((e) => { species = null; throw e; }));
const heights = (p) => { const h = new Float32Array(S * S); for (let i = 0; i < h.length; i++) h[i] = -10000 + (p.d[i * 4] * 65536 + p.d[i * 4 + 1] * 256 + p.d[i * 4 + 2]) * 0.1; return h; };
async function each(items, n, fn) { let i = 0; await Promise.all(Array.from({ length: n }, async () => { while (i < items.length) await fn(items[i++]); })); }
const random = (seed) => () => { seed = (seed + 0x6D2B79F5) | 0; let t = Math.imul(seed ^ (seed >>> 15), 1 | seed); t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t; return ((t ^ (t >>> 14)) >>> 0) / 4294967296; };

// How a crown's colour differs from the forest about it: `pale` 0 to 1 for the bleached grey of a
// dead one, `bronze` and `fresh` -1 to 1 for browner and for brighter, yellower green.
function look(r, g, b, u) {
  const v = r + g + b, w = u.r + u.g + u.b, lift = v / w, green = g / (r + b + 1) / (u.g / (u.r + u.b + 1)), red = r / (g + 1) / (u.r / (u.g + 1));
  const c = (x) => Math.max(-1, Math.min(1, x));
  return { pale: Math.max(0, c((lift - 1.35) * 1.6)) * Math.max(0, c((0.93 - green) * 8)), bronze: lift < 0.6 ? 0 : c((red - 1) * 5), fresh: lift < 0.6 ? 0 : c((lift - 1.1) * 1.5 + (green - 1) * 3) };
}

// The lowest ground in each square of a coarse grid (about 27 m) over all the tiles: what is
// behind that is surely behind the hill. -1e9 where nothing is known.
function relieved(tiles, relief, n, origin, unit) {
  const xs = tiles.map((t) => t.x), ys = tiles.map((t) => t.y), x = Math.min(...xs), y = Math.min(...ys), G = 16, step = S / G;
  const columns = (Math.max(...xs) - x + 1) * G, rows = (Math.max(...ys) - y + 1) * G, low = new Float32Array(columns * rows).fill(-1e9);
  let top = -1e9;
  for (const t of tiles) for (let j = 0; j < G; j++) for (let i = 0; i < G; i++) {
    let v = Infinity;
    for (let b = j * step; b < (j + 1) * step; b += 2) for (let a = i * step; a < (i + 1) * step; a += 2) v = Math.min(v, t.g[b * S + a]);
    low[((t.y - y) * G + j) * columns + (t.x - x) * G + i] = v * relief; top = Math.max(top, v * relief);
  }
  return { low, columns, rows, top, x: (x / n - origin[0]) / unit, y: (y / n - origin[1]) / unit, cell: 1 / n / unit / G };
}

/** One tile's trees, in patches: `t` the tile with its ground (`g`), `pad` its canopy with a border
 * from the tiles about it, `photo` the aerial tile it is a quarter of. `way`: the route, beyond which
 * the forest thins out by `reach` metres. `coloured`: each tree also carries its colour in the photo. */
function plant(t, { pad, photo, n, origin, unit, relief, patchesAcross: PATCHES, way = [], reach = 1e6, tally, coloured = false }) {
    const STRIDE = coloured ? 13 : 11, w = S + PAD * 2, cell = 1 / n / S / unit, chunks = [];
    const rnd = random(t.x * 7919 + t.y), found = treetops(pad, w, w, cell, PAD), open = crowns(pad, w, w, cell, PAD, found);
    // How near this tile comes to the route: further off the trees can stand a little wider.
    const mx = ((t.x + 0.5) / n - origin[0]) / unit, my = ((t.y + 0.5) / n - origin[1]) / unit, half = S * cell * 0.71;
    let off = way.length ? Infinity : 0;
    for (const p of way) off = Math.min(off, Math.hypot(p[0] - mx, p[1] - my));
    const inside = off + half < reach * 0.85;
    for (const v of fill(pad, w, w, cell, PAD, [], rnd, 1 + 0.4 * Math.min(1, off / reach), open.taken)) found.push(v);
    // Outlined again now that the trees between are known: each stops where the next begins.
    const { each } = crowns(pad, w, w, cell, PAD, found);
    const data = new Float32Array((found.length / 3) * STRIDE);
    // What grows here: one mix for each quarter of the tile, about 200 m across.
    const lat = (Math.atan(Math.sinh(Math.PI * (1 - (2 * (t.y + 0.5)) / n))) * 180) / Math.PI;
    const mixes = [0, 1, 2, 3].map((i) => mix(((t.x + 0.25 + (i & 1) * 0.5) / n) * 360 - 180, lat + (i & 2 ? -0.25 : 0.25) * (360 / n) * Math.cos((lat * Math.PI) / 180)));
    // The forest's usual colour in this part of the photo, to judge each crown's against: the same
    // tree is a different green in every survey's photos.
    let ur = 0, ug = 0, ub = 0, um = 0;
    if (photo) for (let v = 0; v < S / 2; v += 3) for (let u = 0; u < S / 2; u += 3) { if (pad[(v * 2 + PAD) * w + u * 2 + PAD] < 4) continue; const q = (((t.y & 1) * S / 2 + v) * S + (t.x & 1) * S / 2 + u) * 4; ur += photo[q]; ug += photo[q + 1]; ub += photo[q + 2]; um++; }
    const usual = um > 200 ? { r: ur / um, g: ug / um, b: ub / um } : null;
    let k = 0;
    for (let f = 0; f < found.length; f += 3) {
      const e = (f / 3) * 7, px = Math.max(0, Math.min(S - 0.01, each[e])), py = Math.max(0, Math.min(S - 0.01, each[e + 1]));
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
      const ax = Math.max(0, ix - 4), bx = Math.min(S - 1, ix + 4), ay = Math.max(0, iy - 4), by = Math.min(S - 1, iy + 4);
      const sides = [t.g[iy * S + ax], t.g[iy * S + bx], t.g[ay * S + ix], t.g[by * S + ix]];
      const slope = Math.hypot((sides[1] - sides[0]) / (bx - ax), (sides[3] - sides[2]) / (by - ay)) / cell;
      // 0 on a ridge to 1 in a gully: the ground here against that 4 cells either way.
      const gully = Math.max(0, Math.min(1, 0.4 + ((sides[0] + sides[1] + sides[2] + sides[3]) / 4 - ground) / 3));
      const half = (r) => Math.min(height * 0.55, Math.max(0.9, height * 0.11, r * cell * 1.15)), long = half(each[e + 2]), short = half(each[e + 3]), drop = each[e + 5];
      // The canopy about it, 7 m or so out: below that little light comes in from the sides.
      const reachOut = Math.max(2, Math.round((4 + long) / cell)), diag = Math.round(reachOut * 0.7), cy = iy + PAD, cx = ix + PAD, near = (u, v) => { const a = cx + u, b = cy + v; return a < 0 || b < 0 || a >= w || b >= w ? height : pad[b * w + a]; };
      const ring = [near(reachOut, 0), near(-reachOut, 0), near(0, reachOut), near(0, -reachOut), near(diag, diag), near(-diag, diag), near(diag, -diag), near(-diag, -diag)];
      let around = 0, beside = 0;
      for (const v of ring) { around += Math.min(v, height * 1.6) / 8; beside += v / 8; }
      let kind = pick(mixes[(px < S / 2 ? 0 : 1) + (py < S / 2 ? 0 : 2)], { height, altitude: ground, slope, point: each[e + 6], ratio: Math.sqrt(long * short) / height, lat, random: rnd, above: height - beside, gully, ...(usual && m ? look(r, g, b, usual) : null) });
      if (kind === 4 && rnd() < 0.8) kind = 9; // broadleaf comes in two shapes: domed, and ragged as kamahi and rata are
      tally[kind]++;
      height *= edge;
      const o = k * STRIDE;
      data[o] = x; data[o + 1] = ground * relief - 0.6; data[o + 2] = y; data[o + 3] = (rnd() < 0.5 ? Math.PI : 0) - each[e + 4];
      data[o + 4] = height + 0.6; data[o + 5] = long * Math.sqrt(edge); data[o + 6] = Math.min(0.95, shaded / Math.max(1, height)); data[o + 7] = kind; data[o + 8] = short * Math.sqrt(edge); data[o + 9] = FOOT[kind] * Math.max(0.4, 1.1 - 1.6 * drop);
      data[o + 10] = Math.min(1.3, around / Math.max(1, height / edge));
      if (coloured) {
        // Its own colour in the photo, and that of what stands about it (some 40 m across).
        let ar = 0, ag = 0, ab = 0, am = 0;
        if (photo) { const cx = ((t.x & 1) * S + px) >> 1, cy = ((t.y & 1) * S + py) >> 1; for (let v = -6; v <= 6; v += 3) for (let u = -6; u <= 6; u += 3) { const qx = cx + u, qy = cy + v; if (qx < 0 || qy < 0 || qx >= S || qy >= S) continue; const q = (qy * S + qx) * 4; ar += photo[q]; ag += photo[q + 1]; ab += photo[q + 2]; am++; } }
        data[o + 11] = Math.round(r) + Math.round(g) * 256 + Math.round(b) * 65536;
        data[o + 12] = am ? Math.round(ar / am) + Math.round(ag / am) * 256 + Math.round(ab / am) * 65536 : data[o + 11];
      }
      k++;
    }
    if (!k) return { k, chunks };
    // Largest first (roughly): from far off, only the first of them are drawn (map/trees.js).
    const size = Float32Array.from({ length: k }, (_, i) => data[i * STRIDE + 5] * data[i * STRIDE + 8] * (0.35 + rnd()));
    // In patches about 110 m across, so that what is out of view or behind a hill can be left out.
    const x0 = (t.x / n - origin[0]) / unit, y0 = (t.y / n - origin[1]) / unit, patch = (S * cell) / PATCHES, patches = Array.from({ length: PATCHES * PATCHES }, () => []), which = (v) => Math.max(0, Math.min(PATCHES - 1, Math.floor(v / patch)));
    for (let i = 0; i < k; i++) patches[which(data[i * STRIDE + 2] - y0) * PATCHES + which(data[i * STRIDE] - x0)].push(i);
    patches.forEach((order, q) => {
      if (!order.length) return;
      order.sort((a, b) => size[b] - size[a]);
      const sorted = new Float32Array(order.length * STRIDE);
      let lo = Infinity, hi = -Infinity, wide = 0;
      order.forEach((i, j) => {
        sorted.set(data.subarray(i * STRIDE, (i + 1) * STRIDE), j * STRIDE);
        lo = Math.min(lo, data[i * STRIDE + 1]); hi = Math.max(hi, data[i * STRIDE + 1] + data[i * STRIDE + 4]); wide = Math.max(wide, data[i * STRIDE + 5], data[i * STRIDE + 8]);
      });
      const half = patch / 2 + wide * 1.2;
      chunks.push({ data: sorted, count: order.length, at: [x0 + ((q % PATCHES) + 0.5) * patch, (lo + hi) / 2, y0 + (Math.floor(q / PATCHES) + 0.5) * patch], half, high: hi, radius: Math.hypot(half * 1.415, (hi - lo) / 2) });
    });
  return { k, chunks };
}

async function trees({ points, km, z, most, origin, unit, relief }) {
  let tiles = corridor(points, km, z, mercX, mercY);
  const cut = tiles.length > most;
  if (cut) tiles = tiles.slice(0, most); // the nearest to the route
  const PATCHES = z > 15 ? 4 : 8;
  const n = 2 ** z, got = new Map(), photos = new Map(), tally = new Float64Array(10);
  let missing = 0;
  const where = grid();
  where.catch(() => {}); // awaited below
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
  await where;
  const w = S + PAD * 2, chunks = [];
  const reach = (km * 1000), way = points.map((p) => [(mercX(p[0]) - origin[0]) / unit, (mercY(p[1]) - origin[1]) / unit]).filter((p, i, a) => !i || i === a.length - 1 || i % Math.max(1, Math.floor(a.length / 220)) === 0);
  let count = 0;
  const land = relieved([...got.values()], relief, n, origin, unit);
  for (const t of got.values()) {
    const pad = new Float32Array(w * w);
    for (let j = -1; j <= 1; j++) for (let i = -1; i <= 1; i++) {
      const o = got.get(`${t.x + i}/${t.y + j}`);
      if (!o) continue;
      const x0 = i < 0 ? S - PAD : 0, x1 = i > 0 ? PAD : S, y0 = j < 0 ? S - PAD : 0, y1 = j > 0 ? PAD : S;
      for (let y = y0; y < y1; y++) pad.set(o.c.subarray(y * S + x0, y * S + x1), (PAD + j * S + y) * w + PAD + i * S + x0);
    }
    const { k, chunks: patches } = plant(t, { pad, photo: photos.get(`${t.x >> 1}/${t.y >> 1}`), n, origin, unit, relief, patchesAcross: PATCHES, way, reach, tally });
    count += k; chunks.push(...patches);
  }
  // Only the commonest kinds are drawn, as each needs its own pictures: a rare one gives way to its like.
  const kinds = [...tally.keys()].filter((i) => tally[i] > count * 0.002).sort((a, b) => tally[b] - tally[a]).slice(0, MOST), slot = [];
  for (let i = 0; i < 10; i++) { let j = i; for (let k = 0; k < 4 && !kinds.includes(j); k++) j = ALIKE[j]; slot.push(Math.max(0, kinds.indexOf(j))); }
  for (const c of chunks) for (let i = 7; i < c.data.length; i += STRIDE) c.data[i] = slot[c.data[i]];
  return { count, chunks, missing, tiles: tiles.length, cut, kinds, land, tally: [...tally] };
}

/** The trees on one zoom-16 tile, for the 3D map: metres east, up and south of its north-west corner,
 * the ground not yet raised by the map's relief. `patches: []` where LINZ has no treetop heights. */
async function tile({ x, y }) {
  const z = 16, n = 2 ** z, q = `${z}/${x}/${y}`;
  const [top, base, photo] = await Promise.all([pixels(`${LINZ}/elevation-dsm/WebMercatorQuad/${q}.png?pipeline=terrain-rgb&api=${key}`), pixels(`${LINZ}/elevation/WebMercatorQuad/${q}.png?pipeline=terrain-rgb&api=${key}`), picture(`${x >> 1}/${y >> 1}`), grid()]);
  if (!top?.same || !base?.same) return { patches: [], count: 0 };
  const a = heights(top), g = heights(base), w = S + PAD * 2, pad = new Float32Array(w * w);
  let known = 0;
  for (let i = 0; i < a.length; i++) { const v = a[i] - g[i]; if (v > -30) known++; a[i] = v > 0 && v < 60 ? v : 0; }
  if (known < a.length * 0.02) return { patches: [], count: 0 };
  // Its border is its own edge again, so that a tile is the same whichever others are here.
  const at = (v) => Math.max(0, Math.min(S - 1, v - PAD));
  for (let j = 0; j < w; j++) for (let i = 0; i < w; i++) pad[j * w + i] = a[at(j) * S + at(i)];
  const lat = Math.atan(Math.sinh(Math.PI * (1 - (2 * (y + 0.5)) / n))), unit = 1 / (40_075_016.686 * Math.cos(lat)), tally = new Float64Array(10);
  const { k, chunks } = plant({ x, y, g }, { pad, photo, n, origin: [x / n, y / n], unit, relief: 1, patchesAcross: 4, tally, coloured: true });
  let low = Infinity;
  for (const v of g) if (v < low) low = v;
  return { patches: chunks, count: k, low, tally: [...tally] };
}
const recent = new Map(); // the last few aerial tiles: four tiles of trees share each
function picture(q) {
  if (!recent.has(q)) { recent.set(q, pixels(`${LINZ}/aerial/WebMercatorQuad/15/${q}.webp?api=${key}`).then((p) => p?.d)); if (recent.size > 8) recent.delete(recent.keys().next().value); }
  return recent.get(q);
}

self.onmessage = async ({ data: m }) => {
  if (m.type === 'key') { key = encodeURIComponent(m.key); return; }
  if (m.type === 'tile') {
    try { const result = await tile(m); postMessage({ id: m.id, result }, result.patches.map((c) => c.data.buffer)); } catch (error) { postMessage({ id: m.id, error: String(error?.message || error) }); }
    return;
  }
  if (m.type !== 'trees') return;
  try { const result = await trees(m); postMessage({ id: m.id, result }, [...(result.chunks || []).map((c) => c.data.buffer), ...(result.land ? [result.land.low.buffer] : [])]); } catch (error) { postMessage({ id: m.id, error: String(error?.message || error) }); }
};
