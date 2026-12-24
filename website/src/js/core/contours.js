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
  const ends = new Map(); // level → Map(edge → [other edge, other edge])
  const stepOf = (level) => (level % 20 === 0 ? 20 : level % 10 === 0 ? 10 : level % 5 === 0 ? 5 : level % 2 === 0 ? 2 : 1);
  const link = (net, a, b) => {
    const p = net.get(a); if (p) p.push(b); else net.set(a, [b]);
    const q = net.get(b); if (q) q.push(a); else net.set(b, [a]);
  };
  for (let y = 0; y < h - 1; y++) for (let x = 0; x < w - 1; x++) {
    const i = y * w + x, a = g[i], b = g[i + 1], c = g[i + w + 1], d = g[i + w];
    const lo = Math.min(a, b, c, d), hi = Math.max(a, b, c, d);
    if (!(hi > 0)) continue;
    const step = allow[i];
    for (let level = Math.max(step, Math.ceil((lo - CUT) / step) * step); level + CUT < hi; level += step) {
      // Corners at or above the level; an edge is crossed where its ends differ.
      const v = level + CUT, A = a > v, B = b > v, C = c > v, D = d > v;
      const n = 2 * i, top = n, left = n + 1, right = n + 3, bottom = 2 * (i + w);
      const cut = [];
      if (A !== B) cut.push(top);
      if (B !== C) cut.push(right);
      if (C !== D) cut.push(bottom);
      if (D !== A) cut.push(left);
      if (cut.length < 2) continue;
      let net = ends.get(level);
      if (!net) ends.set(level, net = new Map());
      if (cut.length === 2) link(net, cut[0], cut[1]);
      else if (((a + b + c + d) / 4 > v) === A) { link(net, top, right); link(net, bottom, left); } else { link(net, top, left); link(net, right, bottom); }
    }
  }
  const out = [];
  for (const [level, net] of ends) {
    const at = (e, to) => {
      const i = e >> 1, x = i % w, y = (i - x) / w, p = g[i], q = e & 1 ? g[i + w] : g[i + 1], t = q === p ? 0.5 : (level + CUT - p) / (q - p);
      to.push(e & 1 ? x : x + t, e & 1 ? y + t : y);
    };
    const seen = new Set();
    const walk = (from) => {
      const points = [];
      let e = from, closed = false;
      for (;;) {
        seen.add(e); at(e, points);
        const next = net.get(e).find((v) => !seen.has(v));
        if (next === undefined) { closed = points.length > 4 && net.get(from).length === 2 && net.get(e).includes(from); break; }
        e = next;
      }
      if (points.length > 2) out.push({ level, step: stepOf(level), closed, points: Float32Array.from(points) });
    };
    for (const [e, to] of net) if (to.length === 1 && !seen.has(e)) walk(e);
    for (const e of net.keys()) if (!seen.has(e)) walk(e);
  }
  return out;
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
