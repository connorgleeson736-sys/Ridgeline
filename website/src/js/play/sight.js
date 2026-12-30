// Kea Heist's rules, apart from any drawing: what the lookouts can see over the real
// ground, what a flight costs, how it goes and what it scores.
import { lonToX, latToY, xToLon, yToLat, length, meters, pointAlong } from '../core/geo.js';

export const RULES = {
  eye: 3, //          a lookout's eyes above the ground, m
  hug: 12, //         the kea above the ground, m
  range: 4000, //     how far the binoculars reach, m
  climb: 3, //        a metre up costs as much as this many along
  alarm: 450, //      metres in view that raise the alarm
  calm: 0.35, //      how fast it settles out of view, against how fast it rises
  grab: 180, //       close enough to pick something up, m
  step: 15, //        metres between looks
};

/** The ground as a grid. `source`: { z, x, y, w, h, heights } (workers/data.js relief, exact)
 * cut to `reach` metres around `centre`. */
export function makeGrid(source, centre, reach) {
  const n = 2 ** source.z * 256, lat = centre[1], cell = (40_075_016.686 * Math.cos((lat * Math.PI) / 180)) / n;
  const cx = lonToX(centre[0]) * n - source.x * 256, cy = latToY(centre[1]) * n - source.y * 256, r = Math.round(reach / cell);
  const x0 = Math.max(0, Math.round(cx) - r), y0 = Math.max(0, Math.round(cy) - r), x1 = Math.min(source.w, Math.round(cx) + r), y1 = Math.min(source.h, Math.round(cy) + r);
  const w = x1 - x0, h = y1 - y0, heights = new Float32Array(w * h);
  for (let y = 0; y < h; y++) heights.set(source.heights.subarray((y + y0) * source.w + x0, (y + y0) * source.w + x1), y * w);
  const ox = source.x * 256 + x0, oy = source.y * 256 + y0;
  return {
    w, h, heights, cell,
    /** [lon, lat] → [column, row], in fractions of a cell, a cell's middle at .5 */
    at: ([lon, lat_]) => [lonToX(lon) * n - ox, latToY(lat_) * n - oy],
    point: (x, y) => [xToLon((x + ox) / n), yToLat((y + oy) / n)],
    inside: (p) => { const x = lonToX(p[0]) * n - ox, y = latToY(p[1]) * n - oy; return x >= 1 && y >= 1 && x < w - 1 && y < h - 1; },
    height(p) {
      const x = Math.min(w - 1.001, Math.max(0, lonToX(p[0]) * n - ox - 0.5)), y = Math.min(h - 1.001, Math.max(0, latToY(p[1]) * n - oy - 0.5));
      const i = Math.floor(x), j = Math.floor(y), u = x - i, v = y - j, k = j * w + i;
      return (heights[k] * (1 - u) + heights[k + 1] * u) * (1 - v) + (heights[k + w] * (1 - u) + heights[k + w + 1] * u) * v;
    },
  };
}

/** Which lookouts see each cell: a byte a cell, one bit a lookout. A generator, a row at a
 * time, so the page can draw while it works. */
export function* look(grid, lookouts, rules = RULES) {
  const { w, h, heights, cell } = grid, seen = new Uint8Array(w * h), skip = 40 / cell, far = rules.range / cell;
  for (let k = 0; k < lookouts.length; k++) {
    const [ex, ey] = grid.at(lookouts[k].p).map(Math.floor), eye = heights[ey * w + ex] + rules.eye, bit = 1 << k;
    for (let y = Math.max(0, Math.ceil(ey - far)); y < Math.min(h, ey + far); y++) {
      for (let x = Math.max(0, Math.ceil(ex - far)); x < Math.min(w, ex + far); x++) {
        const dx = x - ex, dy = y - ey, d = Math.hypot(dx, dy);
        if (d > far) continue;
        // Along the line from the eye: the ground must stay below it all the way.
        const n = Math.max(Math.abs(dx), Math.abs(dy)), rise = heights[y * w + x] + rules.hug - eye;
        let clear = true;
        for (let i = 1; i < n; i++) {
          const t = i / n;
          if (t * d < skip || (1 - t) * d < skip) continue;
          if (heights[Math.round(ey + dy * t) * w + Math.round(ex + dx * t)] > eye + rise * t) { clear = false; break; }
        }
        if (clear) seen[y * w + x] |= bit;
      }
      yield y;
    }
  }
  return seen;
}
export function lookNow(grid, lookouts, rules) { const g = look(grid, lookouts, rules); for (;;) { const r = g.next(); if (r.done) return r.value; } }

export function seenAt(grid, seen, p) {
  const [x, y] = grid.at(p).map(Math.floor);
  return x < 0 || y < 0 || x >= grid.w || y >= grid.h ? 0 : seen[y * grid.w + x];
}

/** What a line costs in energy (flat metres), without saying what is seen. */
export function cost(grid, line, rules = RULES) {
  const L = length(line);
  let sum = L, last = null;
  for (let d = 0; d <= L + rules.step; d += rules.step) {
    const h = grid.height(pointAlong(line, Math.min(d, L)));
    if (last != null) sum += Math.max(0, h - last) * rules.climb;
    last = h;
  }
  return sum;
}

/** A flight along `line`: how it goes, look by look, and how it ends
 * ('home', 'spotted' or 'tired'). */
export function fly(grid, seen, level, line, rules = RULES) {
  const L = length(line), steps = [], by = new Array(level.lookouts.length).fill(0);
  let alarm = 0, used = 0, unseen = 0, shinyAt = null, last = null, end = 'home', d = 0, was = 0;
  for (;;) {
    const p = pointAlong(line, d), h = grid.height(p), who = seenAt(grid, seen, p), run = d - was;
    if (last != null) used += run + Math.max(0, h - last) * rules.climb;
    last = h;
    alarm = who ? alarm + run / rules.alarm : Math.max(0, alarm - (run / rules.alarm) * rules.calm);
    if (!who) unseen += run;
    by.forEach((_, i) => { if (who & (1 << i)) by[i] += run; });
    if (shinyAt == null && level.shiny && meters(p, level.shiny.p) <= rules.grab) shinyAt = d;
    steps.push({ d, who, alarm: Math.min(1, alarm), energy: Math.max(0, 1 - used / level.energy) });
    if (alarm >= 1) { end = 'spotted'; break; }
    if (used > level.energy) { end = 'tired'; break; }
    if (d >= L) break;
    was = d;
    d = Math.min(L, d + rules.step);
  }
  const hidden = d ? unseen / d : 1, energy = Math.max(0, 1 - used / level.energy);
  const result = { end, steps, length: L, flown: d, hidden, seen: d - unseen, by, energy, shinyAt, peak: Math.max(...steps.map((s) => s.alarm)) };
  return { ...result, ...score(result) };
}

/** Out of 1,000: 600 for staying hidden, 250 for energy left, 150 for the shiny. */
export function score({ end, hidden, energy, shinyAt }) {
  if (end !== 'home') return { score: 0, parts: [0, 0, 0], stars: 0 };
  // About 40% of the energy left is as good as it gets on real ground.
  const parts = [Math.round(600 * Math.max(0, (hidden - 0.5) / 0.5)), Math.round(250 * Math.min(1, energy / 0.4)), shinyAt == null ? 0 : 150];
  const total = parts[0] + parts[1] + parts[2];
  return { score: total, parts, stars: total >= 750 ? 3 : total >= 550 ? 2 : 1 };
}

/** A binary heap of [cost, cell]. */
export class Heap {
  constructor() { this.a = []; }
  push(v) { const a = this.a; let i = a.push(v) - 1; while (i) { const p = (i - 1) >> 1; if (a[p][0] <= v[0]) break; a[i] = a[p]; i = p; } a[i] = v; }
  pop() {
    const a = this.a, top = a[0], v = a.pop();
    if (!a.length) return top;
    let i = 0;
    for (;;) { let c = 2 * i + 1; if (c >= a.length) break; if (c + 1 < a.length && a[c + 1][0] < a[c][0]) c++; if (a[c][0] >= v[0]) break; a[i] = a[c]; i = c; }
    a[i] = v;
    return top;
  }
}
/** The cheapest way between two points when a metre in view costs `shy` metres more, over
 * every `skip`th cell. */
function sneak(grid, seen, from, to, shy, skip, rules) {
  const w = Math.floor(grid.w / skip), h = Math.floor(grid.h / skip), best = new Float64Array(w * h).fill(Infinity), back = new Int32Array(w * h).fill(-1);
  const cellOf = (p) => { const [x, y] = grid.at(p); return Math.min(h - 1, Math.floor(y / skip)) * w + Math.min(w - 1, Math.floor(x / skip)); };
  const full = (i) => (Math.floor(i / w) * skip + (skip >> 1)) * grid.w + (i % w) * skip + (skip >> 1);
  const a = cellOf(from), b = cellOf(to), heap = new Heap();
  best[a] = 0; heap.push([0, a]);
  while (heap.a.length) {
    const [c, i] = heap.pop();
    if (i === b) break;
    if (c > best[i]) continue;
    const x = i % w, y = (i - x) / w, hi = grid.heights[full(i)];
    for (let dy = -1; dy <= 1; dy++) for (let dx = -1; dx <= 1; dx++) {
      if ((!dx && !dy) || x + dx < 0 || y + dy < 0 || x + dx >= w || y + dy >= h) continue;
      const j = i + dy * w + dx, f = full(j), run = Math.hypot(dx, dy) * grid.cell * skip;
      const next = c + run * (seen[f] ? 1 + shy : 1) + Math.max(0, grid.heights[f] - hi) * rules.climb;
      if (next < best[j]) { best[j] = next; back[j] = i; heap.push([next, j]); }
    }
  }
  const line = [to];
  for (let i = back[b]; i >= 0 && i !== a; i = back[i]) line.push(grid.point((i % w) * skip + skip / 2, Math.floor(i / w) * skip + skip / 2));
  line.push(from);
  return line.reverse();
}
/** The best flight we can find: a few degrees of shyness, with and without the shiny,
 * each flown by the same rules as the player's. */
export function bestFlight(grid, seen, level, rules = RULES) {
  let best = null;
  for (const shy of [2, 6, 20]) {
    const go = (a, b) => sneak(grid, seen, a, b, shy, 2, rules), lines = [go(level.start.p, level.hut.p)];
    if (level.shiny) lines.push([...go(level.start.p, level.shiny.p), ...go(level.shiny.p, level.hut.p).slice(1)]);
    for (const line of lines) { const flight = fly(grid, seen, level, line, rules); if (!best || flight.score > best.flight.score) best = { line, flight }; }
  }
  return best;
}
