// How fast a tramper crosses real ground, for Beat the Track and Lost Tramper: what covers
// it (LINZ's topographic vector tiles, painted onto the height grid), Tobler's hiking
// speed for the slope, and the fastest way between two points.
import { length, pointAlong } from '../core/geo.js';
import { Heap } from './sight.js';

export const OPEN = 0, FOREST = 1, SCRUB = 2, SCREE = 3, ICE = 4, LAKE = 5, BLUFF = 6, TRACK = 7;
export const GROUND = ['Open tops', 'Bush', 'Scrub', 'Scree', 'Snow and ice', 'Lake', 'Bluffs', 'Track'];
/** Speed against a track's. */
const PACE = [0.6, 0.35, 0.25, 0.45, 0.35, 0.06, 0.1, 1];
const KIND = { forest: FOREST, scrub: SCRUB, scree: SCREE, shingle: SCREE, ice: ICE };
export const LAYERS = new Set(['land', 'water_polygons', 'streets']);
/** Steeper than this (45°) is a bluff, unless a track goes there. */
const STEEP = 1;

/** Calls `fill(cell)` for each cell inside rings ([lon, lat] points), even-odd. */
function paint(grid, rings, fill) {
  const pts = rings.map((r) => r.map(grid.at));
  let top = Infinity, bottom = -Infinity;
  for (const r of pts) for (const [, y] of r) { top = Math.min(top, y); bottom = Math.max(bottom, y); }
  for (let y = Math.max(0, Math.floor(top)); y < Math.min(grid.h, bottom); y++) {
    const m = y + 0.5, xs = [];
    for (const r of pts) for (let i = 0, j = r.length - 1; i < r.length; j = i++) { const [ax, ay] = r[i], [bx, by] = r[j]; if (ay > m !== by > m) xs.push(ax + ((m - ay) / (by - ay)) * (bx - ax)); }
    xs.sort((a, b) => a - b);
    for (let i = 0; i + 1 < xs.length; i += 2) for (let x = Math.max(0, Math.ceil(xs[i] - 0.5)); x < Math.min(grid.w, xs[i + 1] - 0.5); x++) fill(y * grid.w + x);
  }
}
/** Along a line, every cell within `wide` metres. */
function stroke(grid, line, wide, fill) {
  const r = wide / grid.cell, pts = line.map(grid.at);
  for (let i = 1; i < pts.length; i++) {
    const [a, b] = [pts[i - 1], pts[i]], n = Math.max(1, Math.ceil(Math.hypot(b[0] - a[0], b[1] - a[1])));
    for (let k = 0; k <= n; k++) {
      const x = a[0] + ((b[0] - a[0]) * k) / n, y = a[1] + ((b[1] - a[1]) * k) / n;
      for (let v = Math.floor(y - r); v <= y + r; v++) for (let u = Math.floor(x - r); u <= x + r; u++) if (u >= 0 && v >= 0 && u < grid.w && v < grid.h && Math.hypot(u + 0.5 - x, v + 0.5 - y) <= r) fill(v * grid.w + u);
    }
  }
}
/** The ground's cover, a byte a cell, from decoded tile features (core/mvt.js). */
export function makeCover(grid, features) {
  const cover = new Uint8Array(grid.w * grid.h), { w, h, heights, cell } = grid;
  // Rock and ice over bush where both are mapped.
  for (const kinds of [['forest', 'scrub'], ['scree', 'shingle'], ['ice']]) for (const f of features) if (f.layer === 'land' && f.type === 3 && kinds.includes(f.properties.kind)) paint(grid, f.paths, (i) => { cover[i] = KIND[f.properties.kind]; });
  for (let y = 1; y < h - 1; y++) for (let x = 1; x < w - 1; x++) { const i = y * w + x; if (Math.hypot(heights[i + 1] - heights[i - 1], heights[i + w] - heights[i - w]) / (2 * cell) > STEEP) cover[i] = BLUFF; }
  for (const f of features) if (f.layer === 'water_polygons' && f.type === 3 && f.properties.water === 'lake') paint(grid, f.paths, (i) => { cover[i] = LAKE; });
  // Wide enough that a finger drawing along a track stays on it.
  for (const f of features) if (f.layer === 'streets' && f.type === 2) for (const p of f.paths) stroke(grid, p, 38, (i) => { cover[i] = TRACK; });
  return cover;
}
export const coverAt = (grid, cover, p) => { const [x, y] = grid.at(p).map(Math.floor); return x < 0 || y < 0 || x >= grid.w || y >= grid.h ? OPEN : cover[y * grid.w + x]; };

/** Minutes for `run` metres that rise `rise`, over one kind of ground: Tobler's hiking
 * function, or zigzagging (about 600 m of height an hour) where that is quicker, as it is on
 * a steep face. Scree is a slog up and a quick run down. */
export function minutesOver(run, rise, kind) {
  const slope = rise / run, pace = kind === SCREE && slope < -0.2 ? 0.85 : PACE[kind];
  const tobler = run / (100 * Math.exp(-3.5 * Math.abs(slope + 0.05)) * pace);
  return Math.min(tobler, run / (84 * pace) + Math.abs(rise) / 10 / Math.max(0.35, pace));
}

/** A walk along `line`: [{ d, t (minutes), kind }], and its totals. */
export function walk(grid, cover, line, step = 20) {
  const L = length(line), steps = [{ d: 0, t: 0, kind: coverAt(grid, cover, line[0]) }], on = new Array(GROUND.length).fill(0), minutes = new Array(GROUND.length).fill(0);
  let last = grid.height(line[0]), t = 0, up = 0;
  for (let d = 0; d < L;) {
    const next = Math.min(L, d + step), h = grid.height(pointAlong(line, next)), kind = coverAt(grid, cover, pointAlong(line, (d + next) / 2)), run = next - d;
    const m = minutesOver(run, h - last, kind);
    t += m; up += Math.max(0, h - last); on[kind] += run; minutes[kind] += m;
    steps.push({ d: next, t, kind });
    last = h; d = next;
  }
  return { steps, length: L, minutes: t, up, on, by: minutes };
}
/** Where a walk is after `t` minutes, metres along. */
export function reached(w, t) {
  const s = w.steps;
  if (t >= w.minutes) return w.length;
  let lo = 0, hi = s.length - 1;
  while (hi - lo > 1) { const m = (lo + hi) >> 1; if (s[m].t <= t) lo = m; else hi = m; }
  return s[lo].d + (s[hi].d - s[lo].d) * Math.max(0, Math.min(1, (t - s[lo].t) / (s[hi].t - s[lo].t || 1)));
}

const MOVES = [];
for (let y = -2; y <= 2; y++) for (let x = -2; x <= 2; x++) if (Math.max(Math.abs(x), Math.abs(y)) === 1 || (Math.abs(x) + Math.abs(y) === 3)) MOVES.push([x, y, Math.hypot(x, y)]);
/** The fastest way from a to b over every `skip`th cell; `only` keeps it to one kind of
 * ground wherever there is any choice (the marked track). */
export function fastest(grid, cover, a, b, { skip = 2, only = null, within = null } = {}) {
  const w = Math.floor(grid.w / skip), h = Math.floor(grid.h / skip), best = new Float64Array(w * h).fill(Infinity), back = new Int32Array(w * h).fill(-1), heap = new Heap();
  const mid = skip >> 1, full = new Int32Array(w * h);
  for (let y = 0; y < h; y++) for (let x = 0; x < w; x++) full[y * w + x] = (y * skip + mid) * grid.w + x * skip + mid;
  const cellOf = (p) => { const [x, y] = grid.at(p); return Math.min(h - 1, Math.floor(y / skip)) * w + Math.min(w - 1, Math.floor(x / skip)); };
  const from = cellOf(a), to = cellOf(b);
  best[from] = 0; heap.push([0, from]);
  while (heap.a.length) {
    const [c, i] = heap.pop();
    if (i === to) break;
    if (c > best[i]) continue;
    const x = i % w, y = (i - x) / w, k0 = cover[full[i]], z = grid.heights[full[i]];
    for (const [dx, dy, far] of MOVES) {
      const u = x + dx, v = y + dy;
      if (u < 0 || v < 0 || u >= w || v >= h) continue;
      const j = v * w + u, run = far * grid.cell * skip, rise = grid.heights[full[j]] - z, k1 = cover[full[j]];
      if (within && !within[full[j]]) continue;
      // Half on each side's ground.
      let m = 0;
      for (const k of [k0, k1]) m += minutesOver(run / 2, rise / 2, k) * (only != null && k !== only ? 60 : 1);
      if (c + m < best[j]) { best[j] = c + m; back[j] = i; heap.push([c + m, j]); }
    }
  }
  const line = [b];
  for (let i = back[to]; i >= 0 && i !== from; i = back[i]) line.push(grid.point((i % w) * skip + mid + 0.5, Math.floor(i / w) * skip + mid + 0.5));
  line.push(a);
  return line.reverse();
}

/** The cells within `metres` of a line. */
export function corridor(grid, line, metres = 110) {
  const out = new Uint8Array(grid.w * grid.h), r = metres / grid.cell, n = Math.ceil(r), pts = line.map(grid.at);
  for (let s = 1; s < pts.length; s++) {
    const [a, b] = [pts[s - 1], pts[s]], steps = Math.max(1, Math.ceil(Math.hypot(b[0] - a[0], b[1] - a[1])));
    for (let i = 0; i <= steps; i++) {
      const x = Math.floor(a[0] + ((b[0] - a[0]) * i) / steps), y = Math.floor(a[1] + ((b[1] - a[1]) * i) / steps);
      for (let v = Math.max(0, y - n); v <= Math.min(grid.h - 1, y + n); v++) for (let u = Math.max(0, x - n); u <= Math.min(grid.w - 1, x + n); u++) if (Math.hypot(u - x, v - y) <= r) out[v * grid.w + u] = 1;
    }
  }
  return out;
}
/** A drawn line as it is walked: the best footing within about 100 m of it, round the tarns
 * and rocks no one draws. */
export const footing = (grid, cover, line) => {
  const way = fastest(grid, cover, line[0], line.at(-1), { skip: 1, within: corridor(grid, line) });
  return way.length > 2 && walk(grid, cover, way).minutes < walk(grid, cover, line).minutes ? way : line;
};
