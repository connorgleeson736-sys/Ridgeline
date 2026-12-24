// NZ Topo close in, on background threads: hill shading, and contours traced from LINZ's 1 m
// LiDAR heights in Topo50's ink, with 10, 5, 2 and 1 m lines between its 20 m ones where the
// ground leaves room (core/contours.js). Clear tiles, laid over the land's colours and under
// its water, tracks and names (map/topo-fine.js). Where the land is not surveyed
// (data/lidar-cover.bin.gz) the contours are the 20 m ones alone.
import { INK, ICE_INK, blur, settle, stepAt, shading, trace, lengthOf, corners, Cover } from '../core/contours.js';
import { decode } from '../core/mvt.js';
import { BLACK, LOOSE, loose } from '../map/topo-marks.js';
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
function labels(lines, at, every, sizeOf, inside, density, under) {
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
      if (!inside(cx, cy) || under(cx, cy, turn, size * (0.29 * String(l.level).length + 0.2), size * 0.45)) continue;
      out.push({ x: cx, y: cy, turn, level: l.level, size });
    }
  }
  return out;
}

/** What the map writes and draws over the contours here, for no height to go under it: its
 * names (`names`, boxes in the tile's own measure, turned), and roads, tracks and railways with
 * the names along them, streams and buildings. Coarse: 4 pixels of the tile to a cell. */
const COARSE = 4;
function taken(over, names, z, x, y, density) {
  const { c, g } = canvas(OUT / COARSE), n = 2 ** z;
  g.scale(1 / COARSE, 1 / COARSE); g.fillStyle = g.strokeStyle = '#000'; g.lineJoin = 'round';
  for (const [u, v, x0, y0, x1, y1, turn] of names || []) {
    g.save(); g.translate(u * OUT, v * OUT); g.rotate(turn); g.scale(density, density); g.fillRect(x0, y0, x1 - x0, y1 - y0); g.restore();
  }
  if (over.length) {
    const lines = [new Path2D(), new Path2D(), new Path2D()], solid = new Path2D();
    for (const f of over) {
      const p = f.properties, water = f.layer === 'water_lines', to = f.type === 3 ? solid : lines[water ? 0 : p.name ? 2 : 1];
      for (const part of f.paths) part.forEach(([lon, lat], i) => to[i ? 'lineTo' : 'moveTo']((lonToX(lon) * n - x) * OUT, (latToY(lat) * n - y) * OUT));
    }
    g.fill(solid);
    lines.forEach((path, i) => { g.lineWidth = [3, 13, 30][i] * density; g.stroke(path); });
  }
  const ink = g.getImageData(0, 0, c.width, c.height).data;
  /** Whether a height `a` by `b` (half its size), turned so, would touch any of it. */
  return (cx, cy, turn, a, b) => {
    const u = Math.cos(turn), v = Math.sin(turn);
    for (let s = -a; s <= a; s += a / 4) for (let t = -b; t <= b; t += b) {
      const i = Math.floor((cx + s * u - t * v) / COARSE), j = Math.floor((cy + s * v + t * u) / COARSE);
      if (i >= 0 && j >= 0 && i < c.width && j < c.height && ink[4 * (j * c.width + i) + 3] > 60) return true;
    }
    return false;
  };
}

/** Bridges and tunnels, as printed: a rail along each side of the road or railway with a tick out
 * at its ends; a footbridge a bar with split ends; a tunnel dashes between two brackets. All show
 * from under the road, which the map draws over them; LINZ gives them as lines of their own. */
function crossings(g, streets, land, z, x, y, density, zoom) {
  const n = 2 ** z, m = land && 2 ** land.z, px = ([lon, lat]) => [(lonToX(lon) * n - x) * OUT, (latToY(lat) * n - y) * OUT];
  const roads = streets.filter((f) => !f.properties.bridge && !f.properties.tunnel);
  // An end at the edge of LINZ's tile is only where it was cut.
  const cut = ([lon, lat]) => { const u = lonToX(lon) * m - land.x, v = latToY(lat) * m - land.y; return u < 0 || v < 0 || u > 1 || v > 1; };
  const grown = zoom < 16 ? 1 + 0.125 * Math.max(0, zoom - 14) : 1.25 + 0.317 * (zoom - 16);
  /** Half the width of what crosses at [mx, my]: the nearest road going the same way. */
  const halfOf = (mx, my, ux, uy) => {
    let near = 7 * density, half = 5.7;
    for (const f of roads) for (const part of f.paths) for (let i = 1, a = px(part[0]), b; i < part.length; i++, a = b) {
      b = px(part[i]);
      const dx = b[0] - a[0], dy = b[1] - a[1], l = Math.hypot(dx, dy) || 1, t = Math.max(0, Math.min(1, ((mx - a[0]) * dx + (my - a[1]) * dy) / (l * l)));
      const away = Math.hypot(a[0] + t * dx - mx, a[1] + t * dy - my);
      if (away < near && Math.abs(dx * ux + dy * uy) > 0.8 * l) { near = away; const p = f.properties; half = !p.lane_count ? 2 : p.lane_count === 1 ? 4.35 : p.lane_count === 2 ? 5.7 : 7.4; }
    }
    return half;
  };
  g.save(); g.scale(density, density); g.strokeStyle = BLACK; g.lineJoin = 'round'; g.lineCap = 'butt';
  for (const f of streets) {
    const { bridge, tunnel, use_1: use } = f.properties;
    if (!bridge && !tunnel) continue;
    for (const part of f.paths) {
      const line = part.map(px).map(([u, v]) => [u / density, v / density]), last = line.length - 1;
      if (last < 1 || line.every(([u, v]) => u < -40 || v < -40 || u > OUT / density + 40 || v > OUT / density + 40)) continue;
      const ends = [[0, 1], [last, last - 1]].map(([i, j]) => { const dx = line[i][0] - line[j][0], dy = line[i][1] - line[j][1], l = Math.hypot(dx, dy) || 1; return { at: line[i], u: [dx / l, dy / l], cut: cut(part[i]) }; });
      const long = lengthOf(line.flat()), foot = use === 'foot traffic', least = tunnel ? 0 : foot ? 11 : 9;
      if (long < least && !ends[0].cut && !ends[1].cut) for (const [e, i] of [[ends[0], 0], [ends[1], last]]) line[i] = e.at = [e.at[0] + e.u[0] * (least - long) / 2, e.at[1] + e.u[1] * (least - long) / 2];
      g.beginPath();
      // From an end: `out` along the way it goes, `side` across it.
      const from = (e, out, side) => [e.at[0] + e.u[0] * out - e.u[1] * side, e.at[1] + e.u[1] * out + e.u[0] * side];
      if (tunnel) {
        g.setLineDash([9, 7]); g.lineWidth = 1.3; line.forEach((p, i) => g[i ? 'lineTo' : 'moveTo'](...p)); g.stroke();
        g.setLineDash([]); g.lineWidth = 2; g.beginPath();
        for (const e of ends) if (!e.cut) { g.moveTo(...from(e, 3.5, -11)); g.lineTo(...from(e, 0, -7)); g.lineTo(...from(e, 0, 7)); g.lineTo(...from(e, 3.5, 11)); }
        g.stroke();
        continue;
      }
      if (foot || use === 'farm') {
        g.lineWidth = 3.6; line.forEach((p, i) => g[i ? 'lineTo' : 'moveTo'](...p)); g.stroke();
        g.lineWidth = 2.4; g.beginPath();
        for (const e of ends) if (!e.cut) { if (foot) { g.moveTo(...from(e, 6.5, -6)); g.lineTo(...from(e, -0.5, 0)); g.lineTo(...from(e, 6.5, 6)); } else { g.moveTo(...from(e, 0, -5)); g.lineTo(...from(e, 0, 5)); } }
        g.stroke();
        continue;
      }
      const a = ends[0].at, b = ends[1].at, l = Math.hypot(b[0] - a[0], b[1] - a[1]) || 1, mid = line[last >> 1], c = [(line[(last + 1) >> 1][0] + mid[0]) / 2, (line[(last + 1) >> 1][1] + mid[1]) / 2];
      const half = use === 'train' ? 8.6 * grown : halfOf(c[0] * density, c[1] * density, (b[0] - a[0]) / l, (b[1] - a[1]) / l) * grown;
      g.lineWidth = 2.6;
      for (const side of [-half, half]) {
        line.forEach((p, i) => { const q = line[Math.max(0, i - 1)], r = line[Math.min(last, i + 1)], w = Math.hypot(r[0] - q[0], r[1] - q[1]) || 1; g[i ? 'lineTo' : 'moveTo'](p[0] - (r[1] - q[1]) / w * side, p[1] + (r[0] - q[0]) / w * side); });
        // `u` points out of the bridge, so across it is the other way round at its two ends.
        for (const e of ends) if (!e.cut) { g.moveTo(...from(e, 0, side)); g.lineTo(...from(e, 0, side + Math.sign(side) * 5.8 * grown)); }
      }
      g.stroke();
    }
  }
  g.restore();
}

/** What `test` wants of a layer of LINZ's tile (m.land), as a path in the pixels of the drawn tile (z, x, y); null where there is none. */
function areas(land, z, x, y, layer, test) {
  if (!land?.bytes.byteLength) return null;
  const n = 2 ** z, path = new Path2D();
  let any = false;
  for (const f of decode(land.bytes, land.z, land.x, land.y, new Set([layer]))) {
    if (f.type !== 3 || !test(f.properties)) continue;
    any = true;
    for (const ring of f.paths) { ring.forEach(([lon, lat], i) => path[i ? 'lineTo' : 'moveTo']((lonToX(lon) * n - x) * OUT, (latToY(lat) * n - y) * OUT)); path.closePath(); }
  }
  return any ? path : null;
}

/** Buildings, as printed: a small one is a square turned as it stands, a big one its own shape, and
 * sheds and those in built-up ground are left out. Closer in the map has them all as they are (`nzt-Buildings`). */
const SQUARE = 7.9;
function houses(g, land, z, x, y, density) {
  if (!land?.bytes.byteLength) return;
  const n = 2 ** z, side = SQUARE * density, edge = side * 2, all = [];
  for (const f of decode(land.bytes, land.z, land.x, land.y, new Set(['buildings']))) {
    if (f.type !== 3 || f.properties.kind !== 'building') continue;
    const ring = f.paths[0].map(([lon, lat]) => [(lonToX(lon) * n - x) * OUT, (latToY(lat) * n - y) * OUT]);
    // The way it stands: that of its walls, the long ones counting most (a quarter turn is the same).
    let area = 0, cx = 0, cy = 0, c = 0, s = 0;
    for (let i = 0; i < ring.length; i++) {
      const [ax, ay] = ring[i], [bx, by] = ring[(i + 1) % ring.length], k = ax * by - bx * ay, dx = bx - ax, dy = by - ay, d2 = dx * dx + dy * dy, t = 4 * Math.atan2(dy, dx);
      area += k / 2; cx += (ax + bx) * k; cy += (ay + by) * k; c += d2 * Math.cos(t); s += d2 * Math.sin(t);
    }
    if (Math.abs(area) < 5 * density * density) continue; // a shed
    const turn = Math.atan2(s, c) / 4, px = cx / (6 * area), py = cy / (6 * area), u = Math.cos(turn), v = Math.sin(turn);
    let wide = 0, high = 0;
    for (const [a, b] of ring) { wide = Math.max(wide, Math.abs((a - px) * u + (b - py) * v)); high = Math.max(high, Math.abs((b - py) * u - (a - px) * v)); }
    const reach = 2 * Math.max(wide, high);
    if (px + reach < -edge || py + reach < -edge || px - reach > OUT + edge || py - reach > OUT + edge) continue;
    all.push({ ring, area: Math.abs(area), px, py, u, v, own: reach > side * 1.9 || Math.abs(area) > side * side });
  }
  if (!all.length) return;
  const put = [], town = areas(land, z, x, y, 'land', (p) => p.kind === 'residential');
  g.beginPath();
  for (const b of all.sort((a, b) => b.area - a.area)) {
    if (town && g.isPointInPath(town, b.px, b.py, 'evenodd')) continue;
    if (b.own) { b.ring.forEach((p, i) => g[i ? 'lineTo' : 'moveTo'](...p)); g.closePath(); continue; }
    if (put.some((o) => Math.hypot(o.px - b.px, o.py - b.py) < side * 0.8)) continue; // one of the same house
    put.push(b);
    const h = side / 2;
    [[-h, -h], [h, -h], [h, h], [-h, h]].forEach(([p, q], i) => g[i ? 'lineTo' : 'moveTo'](b.px + p * b.u - q * b.v, b.py + p * b.v + q * b.u)); g.closePath();
  }
  g.fillStyle = BLACK; g.fill();
}

/** Sand, in black dots over the contours. Tidal flats are both sand and mud in LINZ's tiles, and
 * blue on the print: the map draws the mud. */
function sand(g, land, z, x, y, density) {
  const all = areas(land, z, x, y, 'land', (p) => p.kind === 'sand');
  if (!all) return;
  const mud = areas(land, z, x, y, 'land', (p) => p.kind === 'mud'), size = Math.round(LOOSE * density), square = canvas(size), over = canvas(OUT);
  square.g.scale(size / LOOSE, size / LOOSE);
  loose(square.g, BLACK, false);
  const dots = g.createPattern(square.c, 'repeat');
  dots.setTransform(new DOMMatrix().translate(-(x * OUT % size), -(y * OUT % size))); // on from the next tile's
  over.g.fillStyle = dots; over.g.fill(all, 'evenodd');
  if (mud) { over.g.globalCompositeOperation = 'destination-out'; over.g.fillStyle = BLACK; over.g.fill(mud, 'evenodd'); }
  g.drawImage(over.c, 0, 0);
}

/** What is drawn by hand on Topo50, copied off the print (tools/topo-print/drawn.py) in zoom-10
 * squares: the strokes of its reefs (`r`: each a start and then steps, in half pixels at zoom 16),
 * and which of OUTCROPS each rock outcrop is (`o`: x, y, which). Null where there is none. */
let squares = null, drawings;
const reefed = new Map();
async function byHand(z, x, y) {
  const up = 2 ** (z - 10), key = `${Math.floor(x / up)}-${Math.floor(y / up)}`;
  const json = (path) => fetch(new URL(path, drawings)).then((r) => { if (!r.ok) throw new Error(`Drawn ${r.status}`); return r.json(); });
  const all = await (squares ||= json('index.json').catch(() => { squares = null; return []; }));
  if (!all.includes(key)) return null;
  if (!reefed.has(key)) {
    if (reefed.size > 12) reefed.delete(reefed.keys().next().value);
    reefed.set(key, json(`${key}.json`).catch(() => { reefed.delete(key); return null; }));
  }
  return reefed.get(key);
}
/** The nine rock outcrops there are, in the map's pixels from the outcrop's point. */
const OUTCROPS = [
  'M-17.5,0.0L18.2,2.2M-8.8,0.5L-8.2,-4.0L-6.5,-12.5L-0.6,-12.8M1.5,1.2L-0.6,-12.8L1.0,-18.5L6.0,-18.5L7.5,-7.8L9.2,1.8', // twin
  'M-18.2,7.9L19.2,-5.2M-13.2,6.0L-12.0,-4.0L-8.5,-16.2L-3.2,-16.2M-5.8,3.2L-3.2,-16.2L-1.2,-24.6L4.8,-24.6L5.5,-19.2L5.0,-0.5M5.5,-19.2L11.1,-18.8L12.2,-3.0', // triple-up
  'M-11.5,5.8L12.2,-4.2M-6.5,3.5L-6.2,-5.2L-2.5,-14.8L1.2,-14.8M1.0,0.0L1.2,-14.0L3.5,-20.5L7.0,-20.5L9.2,-14.6L9.0,-2.8', // twin-up
  'M-11.5,-5.2L11.5,7.2M-7.0,-3.0L-5.8,-12.8L-3.0,-20.0L2.2,-20.0L2.8,-14.2L0.8,1.5M2.8,-14.2L6.5,-13.8L8.0,-6.5L7.2,5.0', // twin-down
  'M-23.5,-0.8L20.8,2.0M-14.8,-0.2L-12.5,-13.2L-11.0,-15.0L-5.1,-15.2M-3.2,0.5L-5.1,-15.2L-3.2,-24.2L2.8,-23.8L3.2,-17.8L3.8,0.8M3.2,-17.8L12.0,-17.5L12.5,-9.0L13.8,1.5', // triple
  'M-17.5,-7.2L18.0,9.8M-11.2,-4.5L-7.8,-19.8L-2.0,-19.5M-3.0,-0.2L-2.0,-19.5L-0.2,-24.5L5.0,-24.0L6.2,-15.0L6.2,4.0M6.2,-15.0L12.0,-14.5L13.5,-5.2L13.5,7.5', // triple-down
  'M-12.2,0.2L11.0,1.9M-5.0,0.8L-4.0,-7.0L-2.2,-13.8L3.8,-14.6L5.0,1.5', // one
  'M-9.9,-5.2L10.0,7.4M-5.0,-2.2L-2.2,-16.0L4.8,-13.8L5.9,-9.5L5.8,4.5', // one-down
  'M-10.8,4.5L9.9,-1.9M-6.8,3.1L-4.4,-8.4L-2.4,-14.9L4.4,-16.5L6.0,-0.8', // one-up
].map((d) => typeof Path2D === 'undefined' ? null : new Path2D(d));
function outcrops(g, all, z, x, y, density) {
  const up = 2 ** (z - 10), k = OUT * up / 32768, edge = 30 * density;
  g.strokeStyle = BLACK; g.lineJoin = g.lineCap = 'round'; g.lineWidth = 1.2;
  for (const [u, v, which] of all) {
    const px = u * k - x % up * OUT, py = v * k - y % up * OUT;
    if (px < -edge || py < -edge || px > OUT + edge || py > OUT + edge) continue;
    g.save(); g.translate(px, py); g.scale(density, density); g.stroke(OUTCROPS[which]); g.restore();
  }
}
function copied(g, lines, z, x, y, density, zoom) {
  const up = 2 ** (z - 10), k = OUT * up / 32768, left = x % up * OUT, top = y % up * OUT, edge = 120 * k;
  g.save(); g.beginPath();
  for (const l of lines) {
    let u = l[0], v = l[1];
    // A stroke is short: one that starts well away does not come in.
    if (u * k - left < -edge || v * k - top < -edge || u * k - left > OUT + edge || v * k - top > OUT + edge) continue;
    g.moveTo(u * k - left, v * k - top);
    for (let i = 2; i < l.length; i += 2) g.lineTo((u += l[i]) * k - left, (v += l[i + 1]) * k - top);
  }
  g.strokeStyle = BLACK; g.lineJoin = g.lineCap = 'round'; g.lineWidth = density * Math.max(1.3, 1.95 * 2 ** ((zoom - 14) * 0.5));
  g.stroke(); g.restore();
}

/** Reefs with no print to copy: uneven strokes in from the edge, fanned round its corners, joined in twos
 * and threes along it. None where a reef's edge is the shore. */
const STROKES = [11, 9.8, 8, 11.2, 10.6, 9, 11.6, 10.2, 7.4, 10.8, 9.2, 11.4], STEPS = [0, 0.5, 2.4, 0.2, 0, 2, 2.7, 0.4, 0, 1.5, 0.2, 2.2], APART = 3.8;
function reefs(g, land, z, x, y, density) {
  if (!land?.bytes.byteLength) return;
  const n = 2 ** z, path = new Path2D(), shore = areas(land, z, x, y, 'boundaries', () => true), far = 24 * density;
  // LINZ's tile, whose cut edge (just outside it) is no reef's.
  const wide = OUT * 2 ** (z - land.z), west = land.x * wide - x * OUT, north = land.y * wide - y * OUT;
  let any = false;
  g.save(); g.lineWidth = 3 * density;
  const ashore = (px, py) => shore && (g.isPointInPath(shore, px, py, 'evenodd') || g.isPointInStroke(shore, px, py));
  for (const f of decode(land.bytes, land.z, land.x, land.y, new Set(['land']))) {
    if (f.type !== 3 || f.properties.kind !== 'bare_rock') continue;
    const rock = new Path2D(), rings = f.paths.map((ring) => ring.map(([lon, lat]) => [(lonToX(lon) * n - x) * OUT, (latToY(lat) * n - y) * OUT]));
    for (const ring of rings) { ring.forEach((p, i) => rock[i ? 'lineTo' : 'moveTo'](...p)); rock.closePath(); }
    for (const ring of rings) {
      // Where the strokes stand: evenly along the edge.
      const at = [];
      for (let i = 0, left = 0; i < ring.length; i++) {
        const a = ring[i], b = ring[(i + 1) % ring.length], dx = b[0] - a[0], dy = b[1] - a[1], d = Math.hypot(dx, dy);
        if (!d) continue;
        for (; left < d; left += APART * density) at.push([a[0] + dx * left / d, a[1] + dy * left / d]);
        left -= d;
      }
      let last = null;
      for (let k = 0; k < at.length; k++) {
        const [px, py] = at[k];
        if (px < -far || py < -far || px > OUT + far || py > OUT + far || px < west || py < north || px > west + wide || py > north + wide || ashore(px, py)) { last = null; continue; }
        // Square to the way the edge goes hereabouts, so they fan round a corner. The inside is on
        // the right (a tile's rings run clockwise, holes the other way).
        const p = at[(k + at.length - 3) % at.length], q = at[(k + 3) % at.length], d = Math.hypot(q[0] - p[0], q[1] - p[1]) || 1;
        const u = -(q[1] - p[1]) / d * density, v = (q[0] - p[0]) / d * density, step = STEPS[k % 12];
        let long = STROKES[k % 12];
        // Short enough not to run into the other side.
        while (long > 3 && !g.isPointInPath(rock, px + u * (long + 2), py + v * (long + 2), 'evenodd')) long -= 1.5;
        const from = [px + u * step, py + v * step];
        any = true;
        path.moveTo(px + u * long, py + v * long); path.lineTo(...from);
        if (last && k % 6 !== 0 && k % 6 !== 3) path.lineTo(...last);
        last = from;
      }
    }
  }
  if (any) {
    if (shore) { const sea = new Path2D(shore); sea.rect(-OUT, -OUT, 3 * OUT, 3 * OUT); g.clip(sea, 'evenodd'); }
    g.strokeStyle = BLACK; g.lineWidth = 1.45 * density; g.lineJoin = 'miter'; g.stroke(path);
  }
  g.restore();
}

async function draw({ z, x, y, density, land, names }, signal) {
  const { across, cells } = cover.within(z, x, y), { g: raw, size, per, ez } = await ground(z, x, y), { c, g } = canvas(OUT);
  if (signal.aborted) return null;
  const lat = Math.atan(Math.sinh(Math.PI * (1 - 2 * (y + 0.5) / 2 ** z))), metres = 40_075_016.7 * Math.cos(lat) / 2 ** ez / HEIGHT;
  const side = size - 2 * PAD, relief = canvas(side);
  relief.g.putImageData(new ImageData(shading(raw, size, size, metres, Math.max(1, Math.min(8, Math.round(9 / metres)))), size, size), -PAD, -PAD);
  g.imageSmoothingQuality = 'high';
  g.drawImage(relief.c, 0, 0, OUT, OUT);
  const shore = areas(land, z, x, y, 'boundaries', () => true);
  if (shore) { // none on the sea, where the heights are of waves
    const sea = new Path2D(shore); sea.rect(-OUT, -OUT, 3 * OUT, 3 * OUT);
    g.globalCompositeOperation = 'destination-out'; g.fill(sea, 'evenodd'); g.globalCompositeOperation = 'source-over';
  }
  // The map's zoom (256-pixel tiles count one more than MapLibre's): finer steps as it grows.
  const zoom = z - Math.log2(density), step = stepAt(zoom);
  const cell = OUT / across, whole = cells.length === across * across, has = new Set(cells.map(([i, j]) => j * across + i));
  const surveyed = (px, py) => has.has(Math.min(across - 1, Math.max(0, Math.floor(py / cell))) * across + Math.min(across - 1, Math.max(0, Math.floor(px / cell))));
  const at = (v) => (v + 0.5 - PAD) * per;
  houses(g, land, z, x, y, density);
  // On snow and ice the contours are blue, as printed: drawn apart, then tinted there.
  const ice = areas(land, z, x, y, 'land', (p) => p.kind === 'ice'), lines = ice ? canvas(OUT) : { c, g };
  const over = land?.bytes.byteLength ? decode(land.bytes, land.z, land.x, land.y, new Set(['streets', 'water_lines', 'buildings'])) : [];
  const under = taken(over, names, z, x, y, density);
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
    const written = labels([...traced].sort((a, b) => (b.level % 100 === 0) - (a.level % 100 === 0) || b.step - a.step), at, every, sizeOf, inside, density, under);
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
  sand(g, land, z, x, y, density);
  const drawn = await byHand(z, x, y);
  if (signal.aborted) return null;
  if (drawn?.r) copied(g, drawn.r, z, x, y, density, zoom); else reefs(g, land, z, x, y, density);
  if (drawn?.o) outcrops(g, drawn.o, z, x, y, density);
  crossings(g, over.filter((f) => f.layer === 'streets' && f.type === 2), land, z, x, y, density, zoom);
  return c.transferToImageBitmap();
}

async function start(m) {
  urls = m.urls; drawings = m.drawn;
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
