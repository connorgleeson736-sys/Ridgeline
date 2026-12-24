// NZ Topo close in, on background threads: hill shading, and contours traced from LINZ's 1 m
// LiDAR heights in Topo50's ink, with 10, 5, 2 and 1 m lines between its 20 m ones where the
// ground leaves room (core/contours.js). Clear tiles, laid over the land's colours and under
// its water, tracks and names (map/topo-fine.js). Where the land is not surveyed
// (data/lidar-cover.bin.gz) the contours are the 20 m ones alone.
import { INK, ICE_INK, blur, settle, stepAt, shading, trace, lengthOf, corners, Cover } from '../core/contours.js';
import { decode } from '../core/mvt.js';
import { lonToX, latToY } from '../core/geo.js';
import { keeper } from '../core/kept.js';

const OUT = 512, HEIGHT = 256, PAD = 40, FINEST = 17;
let urls = null, cover = null;

/** Recent results by key, shared by the tiles that need them: not cancelled with one of them. */
const memo = (keep, make) => {
  const kept = new Map();
  return (...at) => {
    const k = at.join('/');
    let p = kept.get(k);
    if (p) { kept.delete(k); kept.set(k, p); return p; }
    p = make(...at);
    p.catch(() => kept.delete(k));
    kept.set(k, p);
    while (kept.size > keep) kept.delete(kept.keys().next().value);
    return p;
  };
};
const load = async (url, z, x, y, options) => {
  const r = await fetch(url.replace('{z}', z).replace('{x}', x).replace('{y}', y));
  if (r.status === 204 || r.status === 404) return null;
  if (!r.ok) throw new Error(`Tile ${r.status}`);
  return createImageBitmap(await r.blob(), options);
};
const canvas = (w, h = w) => { const c = new OffscreenCanvas(w, h); return { c, g: c.getContext('2d', { willReadFrequently: true }) }; };
/** LINZ's elevation tile as heights in metres. */
const heights = memo(60, async (z, x, y) => {
  const img = await load(urls.elevation, z, x, y, { colorSpaceConversion: 'none', premultiplyAlpha: 'none' });
  if (!img) return null;
  const { g } = canvas(HEIGHT);
  g.imageSmoothingEnabled = false;
  g.drawImage(img, 0, 0, HEIGHT, HEIGHT); img.close();
  const d = g.getImageData(0, 0, HEIGHT, HEIGHT).data, h = new Float32Array(HEIGHT * HEIGHT);
  for (let i = 0, j = 0; i < h.length; i++, j += 4) h[i] = -10000 + (d[j] * 65536 + d[j + 1] * 256 + d[j + 2]) * 0.1;
  return h;
});
/** The heights (from LINZ's tiles of the same zoom: a sample to two pixels) under a tile and PAD samples round it: { g, size, per: output pixels per sample }. */
async function ground(z, x, y) {
  const ez = Math.min(FINEST, z), k = 2 ** (z - ez), samples = HEIGHT * 2 ** (ez - z);
  const size = samples + 2 * PAD, g = new Float32Array(size * size);
  const left = x / k * HEIGHT - PAD, top = y / k * HEIGHT - PAD;
  const x0 = Math.floor(left / HEIGHT), x1 = Math.floor((left + size - 1) / HEIGHT), y0 = Math.floor(top / HEIGHT), y1 = Math.floor((top + size - 1) / HEIGHT);
  const want = [];
  for (let ty = y0; ty <= y1; ty++) for (let tx = x0; tx <= x1; tx++) want.push(heights(ez, tx, ty).then((h) => [tx, ty, h]));
  const tiles = await Promise.all(want);
  for (const [tx, ty, h] of tiles) {
    const fx = Math.max(left, tx * HEIGHT), tox = Math.min(left + size, (tx + 1) * HEIGHT);
    for (let v = Math.max(top, ty * HEIGHT); v < Math.min(top + size, (ty + 1) * HEIGHT); v++) {
      const o = (v - top) * size + fx - left;
      if (h) g.set(h.subarray((v - ty * HEIGHT) * HEIGHT + fx - tx * HEIGHT, (v - ty * HEIGHT) * HEIGHT + tox - tx * HEIGHT), o);
    }
  }
  return { g, size, per: OUT / samples, ez };
}

/** A line's straight pieces, in output pixels. */
function lineTo(g, p, at, closed) {
  g.moveTo(at(p[0]), at(p[1]));
  for (let i = 2; i < p.length; i += 2) g.lineTo(at(p[i]), at(p[i + 1]));
  if (closed) g.closePath();
}

/** Heights along the lines, as on the print: in the ink, the line broken for them. */
function labels(lines, at, every, sizeOf, inside, density) {
  const out = [];
  for (const l of lines) {
    if (l.level % every) continue;
    const p = l.points, n = p.length / 2, size = sizeOf(l.level), half = size * 1.35;
    let run = 0, next = 45 * density;
    for (let i = 1; i < n; i++) {
      run += Math.hypot(at(p[2 * i]) - at(p[2 * i - 2]), at(p[2 * i + 1]) - at(p[2 * i - 1]));
      if (run < next) continue;
      next = run + 12 * density;
      const x = at(p[2 * i]), y = at(p[2 * i + 1]);
      // Whole in this tile (a neighbour would not draw the rest), and clear of the others.
      const reach = Math.max(half + 4, 40 * density);
      if (x < reach || y < reach || x > OUT - reach || y > OUT - reach) continue;
      if (out.some((o) => Math.hypot(o.x - x, o.y - y) < (o.level === l.level ? 165 : 85) * density)) continue;
      // A straight stretch, the height's width long.
      let a = i, b = i;
      while (a > 0 && Math.hypot(at(p[2 * a]) - x, at(p[2 * a + 1]) - y) < half) a--;
      while (b < n - 1 && Math.hypot(at(p[2 * b]) - x, at(p[2 * b + 1]) - y) < half) b++;
      const ax = at(p[2 * a]), ay = at(p[2 * a + 1]), bx = at(p[2 * b]), by = at(p[2 * b + 1]), chord = Math.hypot(bx - ax, by - ay);
      if (chord < half * 1.8) continue;
      let bend = 0;
      for (let q = a; q <= b; q++) bend = Math.max(bend, Math.abs((bx - ax) * (at(p[2 * q + 1]) - ay) - (by - ay) * (at(p[2 * q]) - ax)) / chord);
      if (bend > size * 0.28) continue;
      let turn = Math.atan2(by - ay, bx - ax);
      if (turn > Math.PI / 2) turn -= Math.PI; else if (turn < -Math.PI / 2) turn += Math.PI;
      const cx = (ax + bx) / 2, cy = (ay + by) / 2;
      if (!inside(cx, cy)) continue;
      out.push({ x: cx, y: cy, turn, level: l.level, size });
    }
  }
  return out;
}

/** The snow and ice in LINZ's tile (z, x, y of m.land), as a path in the drawn tile's pixels; null where there is none. */
function iceIn(land, z, x, y) {
  if (!land?.bytes.byteLength) return null;
  const n = 2 ** z, path = new Path2D();
  let any = false;
  for (const f of decode(land.bytes, land.z, land.x, land.y, new Set(['land']))) {
    if (f.type !== 3 || f.properties.kind !== 'ice') continue;
    any = true;
    for (const ring of f.paths) { ring.forEach(([lon, lat], i) => path[i ? 'lineTo' : 'moveTo']((lonToX(lon) * n - x) * OUT, (latToY(lat) * n - y) * OUT)); path.closePath(); }
  }
  return any ? path : null;
}

async function draw({ z, x, y, density, land }, signal) {
  const { across, cells } = cover.within(z, x, y), { g: raw, size, per, ez } = await ground(z, x, y), { c, g } = canvas(OUT);
  if (signal.aborted) return null;
  const lat = Math.atan(Math.sinh(Math.PI * (1 - 2 * (y + 0.5) / 2 ** z))), metres = 40_075_016.7 * Math.cos(lat) / 2 ** ez / HEIGHT;
  const side = size - 2 * PAD, relief = canvas(side);
  relief.g.putImageData(new ImageData(shading(raw, size, size, metres, Math.max(1, Math.min(8, Math.round(9 / metres)))), size, size), -PAD, -PAD);
  g.imageSmoothingQuality = 'high';
  g.drawImage(relief.c, 0, 0, OUT, OUT);
  // The map's zoom (256-pixel tiles count one more than MapLibre's): finer steps as it grows.
  const zoom = z - Math.log2(density), step = stepAt(zoom);
  const cell = OUT / across, whole = cells.length === across * across, has = new Set(cells.map(([i, j]) => j * across + i));
  const surveyed = (px, py) => has.has(Math.min(across - 1, Math.max(0, Math.floor(py / cell))) * across + Math.min(across - 1, Math.max(0, Math.floor(px / cell))));
  const at = (v) => (v + 0.5 - PAD) * per;
  // On snow and ice the contours are blue, as printed: drawn apart, then tinted there.
  const ice = iceIn(land, z, x, y), lines = ice ? canvas(OUT) : { c, g };
  const paint = (heights, step, inside, clip) => {
    const { g } = lines;
    const edge = (v) => v <= 0 || v >= size - 1;
    const traced = trace(heights, size, size, step).filter((l) => {
      // One that runs on past what is known here is kept: the next tile may know it to be long.
      const p = l.points, n = p.length;
      if (!l.closed && (edge(p[0]) || edge(p[1]) || edge(p[n - 2]) || edge(p[n - 1]))) return true;
      const long = lengthOf(l.points) * per / density;
      return long > (l.step === 20 ? 14 : l.closed ? 34 : l.step < 5 ? 60 : 28);
    });
    // With Topo50's corners.
    const drawn = traced.map((l) => ({ ...l, points: corners(l.points, 1.15 * density / per, PAD - 0.5, size - PAD - 0.5) }));
    g.save();
    if (clip) { g.beginPath(); clip(g); g.clip(); }
    g.strokeStyle = g.fillStyle = INK; g.lineJoin = 'bevel'; g.lineCap = 'butt';
    const every = zoom < 14.75 ? 100 : zoom < 15.75 ? 20 : 10;
    const sizeOf = (level) => Math.round(density * (level % 100 ? 10.5 : 14.5));
    const written = labels([...traced].sort((a, b) => (b.level % 100 === 0) - (a.level % 100 === 0) || b.step - a.step), at, every, sizeOf, inside, density);
    // Lines stop either side of a height written on them.
    if (written.length) {
      g.save(); g.beginPath(); g.rect(0, 0, OUT, OUT);
      for (const l of written) {
        const u = Math.cos(l.turn), v = Math.sin(l.turn), a = l.size * (0.29 * String(l.level).length + 0.16), b = l.size * 0.42;
        const q = [[-a, -b], [-a, b], [a, b], [a, -b]].map(([s, t]) => [l.x + s * u - t * v, l.y + s * v + t * u]);
        g.moveTo(...q[0]); for (const s of q.slice(1)) g.lineTo(...s); g.closePath();
      }
      g.clip('evenodd');
    }
    const minor = density * (zoom < 14.75 ? 1.6 : 1.55) * (density < 1.5 ? 1.25 : 1); // thin lines pale on plain screens
    for (const [test, width] of [[(l) => l.step < 5, 0.45], [(l) => l.step === 5, 0.62], [(l) => l.step === 10, 0.72], [(l) => l.step === 20 && l.level % 100 !== 0, 1], [(l) => l.level % 100 === 0, 1.85]]) {
      g.beginPath();
      for (const l of drawn) if (test(l)) lineTo(g, l.points, at, l.closed);
      g.lineWidth = width * minor; g.stroke();
    }
    if (written.length) g.restore();
    g.textAlign = 'center'; g.textBaseline = 'middle';
    for (const l of written) { g.save(); g.font = `${l.size}px "Helvetica Neue", Helvetica, Arial, sans-serif`; g.translate(l.x, l.y); g.rotate(l.turn); g.fillText(String(l.level), 0, 1); g.restore(); }
    g.restore();
  };
  if (cells.length) {
    paint(settle(raw, size, size, metres), step, (px, py) => whole || surveyed(px, py), whole ? null : (g) => { for (const [i, j] of cells) g.rect(i * cell, j * cell, cell, cell); });
  }
  // No survey: LINZ's older 8 m heights, made from Topo50's own 20 m contours, so none closer than 10.
  if (!whole) paint(blur(raw, size, size, Math.max(1, Math.round(5 / metres)), 2), Math.max(10, step), (px, py) => !surveyed(px, py), cells.length ? (g) => { for (let j = 0; j < across; j++) for (let i = 0; i < across; i++) if (!has.has(j * across + i)) g.rect(i * cell, j * cell, cell, cell); } : null);
  if (ice) { lines.g.globalCompositeOperation = 'source-atop'; lines.g.fillStyle = ICE_INK; lines.g.fill(ice, 'evenodd'); g.drawImage(lines.c, 0, 0); }
  return c.transferToImageBitmap();
}

async function start(m) {
  urls = m.urls;
  const r = await fetch(m.cover);
  if (!r.ok) throw new Error(`Cover ${r.status}`);
  const b = await r.arrayBuffer(), v = new Uint8Array(b);
  // Unpacked here, unless the host already did.
  cover = new Cover(v[0] === 0x1f && v[1] === 0x8b ? await new Response(new Blob([b]).stream().pipeThrough(new DecompressionStream('gzip'))).arrayBuffer() : b);
}
// Finished tiles, kept for the next visit (about 80 MB at most). A change to how they look needs a new number.
const LOOK = 1;
const drawn = keeper(`ridgeline-topo-${LOOK}`, 400, 30);
const keyOf = (m) => `${m.density.toFixed(2)}/${m.z}/${m.x}/${m.y}`;
async function keep(m, image) {
  const { c, g } = canvas(OUT);
  g.drawImage(image, 0, 0);
  await drawn.put(keyOf(m), await c.convertToBlob({ type: 'image/webp', quality: 0.92 }));
}
let ready = null;
const running = new Map();
onmessage = async ({ data: m }) => {
  if (m.type === 'cancel') { running.get(m.target)?.abort(); return; }
  if (m.type === 'warm') { if (typeof caches !== 'undefined') caches.keys().then((all) => { for (const k of all) if (/^ridgeline-topo-/.test(k) && k !== `ridgeline-topo-${LOOK}`) caches.delete(k); }, () => {}); ready ||= start(m).catch(() => { ready = null; }); return; }
  // The tile itself if it is kept; if not, its heights are on their way for `draw`.
  if (m.type === 'begin') {
    urls ||= m.urls;
    const kept = await drawn.get(keyOf(m)), result = kept && await kept.blob().then(createImageBitmap).catch(() => null);
    if (result) { postMessage({ id: m.id, result }, [result]); return; }
    ground(m.z, m.x, m.y).catch(() => {});
    postMessage({ id: m.id });
    return;
  }
  const control = new AbortController();
  running.set(m.id, control);
  try {
    ready ||= start(m).catch((e) => { ready = null; throw e; });
    await ready;
    const result = control.signal.aborted ? null : await draw(m, control.signal);
    const copy = result && m.land ? await createImageBitmap(result) : null;
    if (!control.signal.aborted) postMessage({ id: m.id, result }, result ? [result] : []);
    else result?.close?.();
    if (copy) setTimeout(() => keep(m, copy).finally(() => copy.close()), 1500); // out of the way of the tiles still to draw
  } catch (error) {
    if (!control.signal.aborted) postMessage({ id: m.id, error: String(error?.message || error) });
  } finally { running.delete(m.id); }
};
