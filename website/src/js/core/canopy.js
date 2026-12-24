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

/** More trees where the canopy is still open: laser heights only show the tops, so the crowns
 * between them, lower and hidden, are missed. Any canopy over 4 m that no crown of `tops`
 * ([x, y, height, radius, …], in cells) covers gets a tree of its own at the measured height.
 * They stand `apart` crown radii from each other, so neighbouring crowns just overlap.
 * Returns [x, y, height, …] as treetops does. `random` is a function of nothing, 0 to 1. */
export function fill(c, w, h, cell, pad, tops, random, apart = 1.2) {
  const covered = new Uint8Array(w * h), out = [];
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
