// NZ Topo's fine contours: the arithmetic (workers/topo-fine.js draws with it).
// Plain functions of arrays, so they run in Node's tests as in the browser.

/** The Topo50 contour ink, between its look on open ground and over bush. */
export const INK = '#dc8b28', ICE_INK = '#0a86c2';
/** Contour steps in metres by the finest wanted: each a multiple of the one before, so no line
 * ends where the ground steepens but the finer ones. 20 m is Topo50's own, 100 m its bold one. */
const STEPS = { 10: [10, 20], 5: [5, 10, 20], 1: [1, 2, 10, 20] };
const TOP = 20;
/** Lines are cut this far above their height: LINZ's heights come in steps of 0.1 m, and a
 * lake lying exactly on a level would otherwise be scribbled over. */
const CUT = 0.05;

/** Box blur of a w × h grid, `passes` times (about a Gaussian). Edges repeat. */
export function blur(src, w, h, r, passes = 2) {
  let a = Float32Array.from(src), b = new Float32Array(src.length);
  const k = 1 / (2 * r + 1);
  for (let p = 0; p < passes; p++) {
    for (let y = 0; y < h; y++) {
      const o = y * w;
      let s = a[o] * (r + 1);
      for (let i = 1; i <= r; i++) s += a[o + Math.min(i, w - 1)];
      for (let x = 0; x < w; x++) { b[o + x] = s * k; s += a[o + Math.min(x + r + 1, w - 1)] - a[o + Math.max(x - r, 0)]; }
    }
    for (let x = 0; x < w; x++) {
      let s = b[x] * (r + 1);
      for (let i = 1; i <= r; i++) s += b[Math.min(i, h - 1) * w + x];
      for (let y = 0; y < h; y++) { a[y * w + x] = s * k; s += b[Math.min(y + r + 1, h - 1) * w + x] - b[Math.max(y - r, 0) * w + x]; }
    }
  }
  return a;
}

/** Steepness: metres of height per sample. */
export function slope(g, w, h) {
  const out = new Float32Array(g.length);
  for (let y = 0; y < h; y++) for (let x = 0; x < w; x++) {
    const x0 = Math.max(x - 1, 0), x1 = Math.min(x + 1, w - 1), y0 = Math.max(y - 1, 0), y1 = Math.min(y + 1, h - 1);
    out[y * w + x] = Math.hypot((g[y * w + x1] - g[y * w + x0]) / (x1 - x0), (g[y1 * w + x] - g[y0 * w + x]) / (y1 - y0));
  }
  return out;
}

/** The survey's heights made fit to draw: lightly smoothed on slopes, more on flat ground,
 * where grass and the survey's own noise would scribble every metre line. */
export function settle(raw, w, h, metresPerSample) {
  const fine = blur(raw, w, h, 1, 2), soft = blur(raw, w, h, 4, 2);
  const steep = slope(soft, w, h);
  for (let i = 0; i < fine.length; i++) {
    const t = Math.min(1, Math.max(0, (steep[i] / metresPerSample - 0.04) / 0.14));
    fine[i] = soft[i] + (fine[i] - soft[i]) * t;
  }
  return fine;
}

/** The finest step that fits at each sample: lines of it at least `room` samples apart, and
 * no finer than `least`. */
export function finest(g, w, h, room, least = 1) {
  const steps = STEPS[least];
  const s = blur(slope(blur(g, w, h, 3, 1), w, h), w, h, 12, 2), out = new Uint8Array(g.length);
  for (let i = 0; i < s.length; i++) {
    const need = s[i] * room;
    out[i] = steps.find((v) => v >= need) || TOP;
  }
  return out;
}

/** Every contour of the grid as lines: [{ level, step, closed, points: Float32Array x,y… }].
 * `allow` (finest): the finest step wanted at each sample; a level is drawn where its own
 * step (100 m counts as 20) is no finer than that. */
export function trace(g, w, h, allow) {
  const cuts = new Map(); // level → its pieces, as pairs of the grid edges they join
  const stepOf = (level) => (level % 20 === 0 ? 20 : level % 10 === 0 ? 10 : level % 5 === 0 ? 5 : level % 2 === 0 ? 2 : 1);
  for (let y = 0; y < h - 1; y++) for (let x = 0; x < w - 1; x++) {
    const i = y * w + x, a = g[i], b = g[i + 1], c = g[i + w + 1], d = g[i + w];
    const lo = Math.min(a, b, c, d), hi = Math.max(a, b, c, d);
    if (!(hi > 0)) continue;
    const step = allow[i];
    for (let level = Math.max(step, Math.ceil((lo - CUT) / step) * step); level + CUT < hi; level += step) {
      // Corners at or above the level; an edge is crossed where its ends differ.
      const v = level + CUT, A = a > v, B = b > v, C = c > v, D = d > v;
      const n = 2 * i, top = n, left = n + 1, right = n + 3, bottom = 2 * (i + w);
      const T = A !== B, R = B !== C, M = C !== D, L = D !== A;
      if (!T && !R && !M && !L) continue;
      let net = cuts.get(level);
      if (!net) cuts.set(level, net = []);
      if (T && R && M && L) { if (((a + b + c + d) / 4 > v) === A) net.push(top, right, bottom, left); else net.push(top, left, right, bottom); }
      else if (T) net.push(top, R ? right : M ? bottom : left);
      else if (R) net.push(right, M ? bottom : left);
      else net.push(bottom, left);
    }
  }
  const out = [];
  // The one or two edges each edge is joined to on the level in hand (0: none; edges count from 1 here).
  const one = new Int32Array(2 * w * h), two = new Int32Array(2 * w * h), seen = new Uint8Array(2 * w * h);
  for (const [level, net] of cuts) {
    for (let k = 0; k < net.length; k += 2) {
      const p = net[k], q = net[k + 1];
      if (one[p]) two[p] = q + 1; else one[p] = q + 1;
      if (one[q]) two[q] = p + 1; else one[q] = p + 1;
    }
    const at = (e, to) => {
      const i = e >> 1, x = i % w, y = (i - x) / w, p = g[i], q = e & 1 ? g[i + w] : g[i + 1], t = q === p ? 0.5 : (level + CUT - p) / (q - p);
      to.push(e & 1 ? x : x + t, e & 1 ? y + t : y);
    };
    const walk = (from) => {
      const points = [];
      let e = from, closed = false;
      for (;;) {
        seen[e] = 1; at(e, points);
        if (one[e] && !seen[one[e] - 1]) e = one[e] - 1;
        else if (two[e] && !seen[two[e] - 1]) e = two[e] - 1;
        else { closed = points.length > 4 && two[from] > 0 && (one[e] === from + 1 || two[e] === from + 1); break; }
      }
      if (points.length > 2) out.push({ level, step: stepOf(level), closed, points: Float32Array.from(points) });
    };
    for (const e of net) if (!two[e] && !seen[e]) walk(e);
    for (const e of net) if (!seen[e]) walk(e);
    for (const e of net) one[e] = two[e] = seen[e] = 0;
  }
  return out;
}

/** A line as Topo50 draws them: straight pieces with corners, never more than `far` from the
 * true one. It keeps a corner where it crosses the lines x or y = `from` and `to` (a tile's
 * edges), so the pieces drawn by two tiles meet. */
export function corners(p, far, from, to) {
  const q = [], fixed = [];
  const n = p.length / 2;
  for (let i = 0; i < n; i++) {
    const x = p[2 * i], y = p[2 * i + 1];
    if (i) {
      const u = p[2 * i - 2], v = p[2 * i - 1], cuts = [];
      for (const e of [from, to]) {
        if ((u < e) !== (x < e)) cuts.push((e - u) / (x - u));
        if ((v < e) !== (y < e)) cuts.push((e - v) / (y - v));
      }
      for (const t of cuts.sort((a, b) => a - b)) { fixed.push(q.length / 2); q.push(u + (x - u) * t, v + (y - v) * t); }
    }
    q.push(x, y);
  }
  const m = q.length / 2, keep = new Uint8Array(m);
  keep[0] = keep[m - 1] = 1;
  for (const i of fixed) keep[i] = 1;
  // A closed line has no ends of its own: its farthest point from the first is one too.
  if (!fixed.length && Math.hypot(q[2 * m - 2] - q[0], q[2 * m - 1] - q[1]) < 3) {
    let best = 0, b = m >> 1;
    for (let i = 1; i < m - 1; i++) { const d = Math.hypot(q[2 * i] - q[0], q[2 * i + 1] - q[1]); if (d > best) { best = d; b = i; } }
    keep[b] = 1;
  }
  const spans = [];
  for (let i = 1, a = 0; i < m; i++) if (keep[i]) { spans.push([a, i]); a = i; }
  while (spans.length) {
    const [a, b] = spans.pop(), ax = q[2 * a], ay = q[2 * a + 1], dx = q[2 * b] - ax, dy = q[2 * b + 1] - ay, len = Math.hypot(dx, dy) || 1;
    let worst = far, at = -1;
    for (let i = a + 1; i < b; i++) { const d = Math.abs(dx * (q[2 * i + 1] - ay) - dy * (q[2 * i] - ax)) / len; if (d > worst) { worst = d; at = i; } }
    if (at > 0) { keep[at] = 1; spans.push([a, at], [at, b]); }
  }
  const out = [];
  for (let i = 0; i < m; i++) if (keep[i]) out.push(q[2 * i], q[2 * i + 1]);
  return Float32Array.from(out);
}

export function lengthOf(p) {
  let s = 0;
  for (let i = 2; i < p.length; i += 2) s += Math.hypot(p[i] - p[i - 2], p[i + 1] - p[i - 1]);
  return s;
}

/** Hill shading as Topo50 prints it, soft and lit from the north-west, as RGBA pixels to lay
 * over the map's colours. `soft`: how many samples the ground is smoothed by first. */
export function shading(g, w, h, metresPerSample, soft) {
  const s = blur(g, w, h, soft, 2), out = new Uint8ClampedArray(w * h * 4), k = 1 / (2 * metresPerSample);
  for (let y = 1; y < h - 1; y++) for (let x = 1; x < w - 1; x++) {
    const i = y * w + x, u = (s[i + 1] - s[i - 1]) * k, v = (s[i + w] - s[i - w]) * k;
    const lit = (0.5 * u + 0.5 * v + Math.SQRT1_2) / Math.hypot(u, v, 1) - Math.SQRT1_2, j = i * 4;
    if (s[i] < 0.5) continue; // the sea
    if (lit > 0) { out[j] = out[j + 1] = out[j + 2] = 255; out[j + 3] = Math.min(0.55, lit * 2) * 255; }
    else { out[j] = 70; out[j + 1] = 92; out[j + 2] = 58; out[j + 3] = Math.min(0.19, -lit * 0.27) * 255; }
  }
  return out;
}

/** LINZ's survey cover (tools/lidar-cover.py): is a zoom-17 tile all surveyed? */
export class Cover {
  constructor(buffer) {
    const v = new DataView(buffer);
    [this.x, this.y, this.w, this.h] = [0, 4, 8, 12].map((o) => v.getUint32(o, true));
    this.stride = (this.w + 7) >> 3; this.bits = new Uint8Array(buffer, 16);
  }
  has(x, y) {
    x -= this.x; y -= this.y;
    return x >= 0 && y >= 0 && x < this.w && y < this.h && (this.bits[y * this.stride + (x >> 3)] & (128 >> (x & 7))) !== 0;
  }
  /** The surveyed zoom-17 tiles in (or holding) a tile: [column, row] within it; and how many across it is. */
  within(z, x, y) {
    if (z >= 17) { const k = 2 ** (z - 17); return { across: 1, cells: this.has(Math.floor(x / k), Math.floor(y / k)) ? [[0, 0]] : [] }; }
    const across = 2 ** (17 - z), cells = [];
    for (let r = 0; r < across; r++) for (let c = 0; c < across; c++) if (this.has(x * across + c, y * across + r)) cells.push([c, r]);
    return { across, cells };
  }
}
