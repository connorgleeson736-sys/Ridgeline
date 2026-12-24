// Finding single trees in a height map: LINZ's laser surface (treetops) less its ground.
// The sums only, so they can be tested; workers/trees.js fetches the tiles.

/** The treetops in a canopy `c` (metres above the ground, `w` x `h` cells of `cell` metres):
 * a cell higher than all around it, further around for taller trees, whose crowns are wider.
 * Only those inside the `pad` cells of border, which are there for their neighbours.
 * Returns [x, y, height, …], x and y in cells from the inner corner. */
export function treetops(c, w, h, cell, pad) {
  // Smoothed a little, so one crown's own lumps don't count as several trees.
  const s = new Float32Array(w * h);
  for (let y = 1; y < h - 1; y++) for (let x = 1; x < w - 1; x++) {
    const i = y * w + x;
    if (c[i] < 1.5) continue;
    s[i] = (c[i] * 4 + (c[i - 1] + c[i + 1] + c[i - w] + c[i + w]) * 2 + c[i - w - 1] + c[i - w + 1] + c[i + w - 1] + c[i + w + 1]) / 16;
  }
  const out = [];
  for (let y = pad; y < h - pad; y++) for (let x = pad; x < w - pad; x++) {
    const i = y * w + x, v = s[i];
    if (v < 2.2) continue;
    const reach = (v < 6 ? 1.2 : v < 14 ? 2 : v < 22 ? 2.6 : 3.3) / cell, n = Math.max(1, Math.min(pad - 1, Math.round(reach)));
    let top = true;
    for (let b = -n; b <= n && top; b++) for (let a = -n; a <= n; a++) {
      if ((!a && !b) || a * a + b * b > n * n + 1.01) continue;
      const o = s[i + b * w + a];
      // Level tops: the first of them.
      if (o > v || (o === v && (b < 0 || (!b && a < 0)))) { top = false; break; }
    }
    if (!top) continue;
    // Between the cells, where the crown's own curve puts its top.
    const bend = (l, m, r) => { const d = l - 2 * m + r; return d < -1e-3 ? Math.max(-0.5, Math.min(0.5, (l - r) / (2 * d))) : 0; };
    out.push(x - pad + 0.5 + bend(s[i - 1], v, s[i + 1]), y - pad + 0.5 + bend(s[i - w], v, s[i + w]), Math.max(v, c[i]));
  }
  return out;
}

/** A usual crown's radius for a tree this tall, metres. */
export const crown = (height) => 1.5 + height * 0.18;

/** Each tree's own crown, outlined in the canopy: from every top the crown spreads downhill over
 * the cells about it until it meets a neighbour's, a gap, or grows too wide for its height
 * (and to just past the border, which is the next tile's).
 * `tops` is [x, y, height, …] from treetops, in the same cells. Returns `each`, for every top
 * [x, y, long, short, turn, depth, point]: the crown's middle and half-widths in cells, which way it is
 * longest (radians, clockwise from east on the map), how far its edge hangs below its top (0 to 1)
 * and how pointed it is (0 flat, 1 a cone); and `taken`, 1 for every cell some crown covers. */
export function crowns(c, w, h, cell, pad, tops, widest = 1.1) {
  const n = tops.length / 3, own = new Int32Array(w * h).fill(-1), px = new Float32Array(n), py = new Float32Array(n), far = new Float32Array(n);
  // Highest first: the lists of cells waiting, one for each 20 cm of height.
  const levels = Array.from({ length: 320 }, () => []), level = (v) => Math.max(0, Math.min(319, (v * 5) | 0));
  for (let t = 0; t < n; t++) {
    px[t] = tops[t * 3] + pad - 0.5; py[t] = tops[t * 3 + 1] + pad - 0.5;
    far[t] = ((crown(tops[t * 3 + 2]) * widest) / cell) ** 2;
    const i = Math.round(py[t]) * w + Math.round(px[t]);
    if (own[i] < 0) { own[i] = t; levels[level(tops[t * 3 + 2])].push(i); }
  }
  for (let l = 319; l >= 0; l--) for (let k = 0; k < levels[l].length; k++) {
    const i = levels[l][k], t = own[i], x = i % w, y = (i / w) | 0, top = tops[t * 3 + 2];
    for (const [a, b] of [[-1, 0], [1, 0], [0, -1], [0, 1]]) {
      const u = x + a, v = y + b, o = v * w + u;
      if (u < pad - 2 || v < pad - 2 || u >= w - pad + 2 || v >= h - pad + 2 || own[o] >= 0 || c[o] < top * 0.5 || c[o] < 1.5) continue;
      if ((u - px[t]) ** 2 + (v - py[t]) ** 2 > far[t]) continue;
      own[o] = t; levels[Math.min(l, level(c[o]))].push(o);
    }
  }
  const sum = new Float64Array(n * 8), each = new Float32Array(n * 7), taken = new Uint8Array(w * h);
  for (let i = 0; i < own.length; i++) {
    const t = own[i];
    if (t < 0) continue;
    taken[i] = 1;
    const x = i % w, y = (i / w) | 0, u = x - px[t], v = y - py[t], o = t * 8;
    sum[o]++; sum[o + 1] += u; sum[o + 2] += v; sum[o + 3] += u * u; sum[o + 4] += v * v; sum[o + 5] += u * v;
    if (!x || !y || x === w - 1 || y === h - 1 || own[i - 1] !== t || own[i + 1] !== t || own[i - w] !== t || own[i + w] !== t) { sum[o + 6]++; sum[o + 7] += c[i]; }
  }
  for (let t = 0; t < n; t++) {
    const o = t * 8, m = sum[o] || 1, x = sum[o + 1] / m, y = sum[o + 2] / m, top = tops[t * 3 + 2];
    const xx = sum[o + 3] / m - x * x + 1 / 12, yy = sum[o + 4] / m - y * y + 1 / 12, xy = sum[o + 5] / m - x * y;
    // An ellipse of the crown's own area, as long for its width as the crown is (to a limit).
    const mean = (xx + yy) / 2, gap = Math.hypot((xx - yy) / 2, xy), ratio = Math.min(1.7, Math.sqrt((mean + gap) / Math.max(1e-6, mean - gap))), r = Math.sqrt(m / Math.PI);
    const drop = Math.max(0, Math.min(1, 1 - (sum[o + 7] / (sum[o + 6] || 1)) / top));
    // A crown lopsided about its top stands under its middle, not its top.
    each.set([tops[t * 3] + x * 0.8, tops[t * 3 + 1] + y * 0.8, r * Math.sqrt(ratio), r / Math.sqrt(ratio), 0.5 * Math.atan2(2 * xy, xx - yy), drop, Math.min(1, (drop * top) / Math.max(0.5, r * cell * 1.4))], t * 7);
  }
  return { each, taken };
}

/** More trees where the canopy is still open: laser heights only show the tops, so the crowns
 * between them, lower and hidden, are missed. Any canopy over 4 m that no crown covers (not `taken`,
 * and outside every crown of `tops`, [x, y, height, radius, …] in cells) gets a tree of its own at
 * the measured height.
 * They stand `apart` crown radii from each other, so neighbouring crowns just overlap.
 * Returns [x, y, height, …] as treetops does. `random` is a function of nothing, 0 to 1. */
export function fill(c, w, h, cell, pad, tops, random, apart = 1.2, taken = null) {
  const covered = taken ? taken.slice() : new Uint8Array(w * h), out = [];
  const cover = (x, y, r) => {
    const cx = x + pad - 0.5, cy = y + pad - 0.5, n = r * r;
    for (let b = Math.max(0, Math.ceil(cy - r)); b <= Math.min(h - 1, cy + r); b++) for (let a = Math.max(0, Math.ceil(cx - r)); a <= Math.min(w - 1, cx + r); a++) if ((a - cx) ** 2 + (b - cy) ** 2 <= n) covered[b * w + a] = 1;
  };
  for (let i = 0; i < tops.length; i += 4) cover(tops[i], tops[i + 1], tops[i + 3] * apart);
  // In a scattered order, so the added trees don't line up in rows.
  const inner = w - pad * 2, all = inner * (h - pad * 2), step = 7919 % all || 1;
  for (let k = 0, i = Math.floor(random() * all); k < all; k++, i = (i + step) % all) {
    const x = i % inner, y = (i / inner) | 0, at = (y + pad) * w + x + pad, v = c[at];
    if (v < 4 || covered[at]) continue;
    const fx = x + random(), fy = y + random();
    out.push(fx, fy, v);
    cover(fx, fy, (crown(v) / cell) * apart);
  }
  return out;
}

/** Tiles at zoom `z` within `km` of a line of [lon, lat] points; mx, my are its Mercator functions. */
export function corridor(points, km, z, mx, my) {
  const n = 2 ** z, tiles = new Map(), lat = points[0][1] * Math.PI / 180;
  const r = (km / (40_075.016686 * Math.cos(lat))) * n; // the reach, in tiles
  const line = points.map((p) => [mx(p[0]) * n, my(p[1]) * n]);
  let last = null;
  for (const q of line) {
    if (last && Math.hypot(q[0] - last[0], q[1] - last[1]) < 0.4) continue;
    last = q;
    for (let y = Math.floor(q[1] - r); y <= q[1] + r; y++) for (let x = Math.floor(q[0] - r); x <= q[0] + r; x++) {
      const dx = Math.max(x - q[0], 0, q[0] - x - 1), dy = Math.max(y - q[1], 0, q[1] - y - 1), d = Math.hypot(dx, dy);
      if (d <= r) { const id = `${x}/${y}`, t = tiles.get(id); if (!t || d < t.d) tiles.set(id, { x, y, d }); }
    }
  }
  return [...tiles.values()].sort((a, b) => a.d - b.d);
}
