// Lost Tramper's rules, apart from any drawing: someone lost at a made-up spot on real
// ground, true clues about it, and how much of the map each clue leaves.
import { FOREST, SCRUB, SCREE, ICE, OPEN, LAKE, BLUFF, TRACK } from './walk.js';
import { meters } from '../core/geo.js';

export const RULES = { ring: 600, searches: 3, given: 3, extra: 100, miss: 200 };
export const COMPASS = ['north', 'north-east', 'east', 'south-east', 'south', 'south-west', 'west', 'north-west'];
/** The nearest of eight directions to a bearing. */
export const compass = (bearing) => COMPASS[Math.round((((bearing % 360) + 360) % 360) / 45) % 8];
const COVER = {
  [FOREST]: 'I’m in the bush. Trees all around me.', [SCRUB]: 'I’m stuck in scrub, up to my neck.', [SCREE]: 'I’m sitting on loose rock.',
  [ICE]: 'I’m on snow or ice.', [OPEN]: 'I’m out in the open, above the bush. Tussock and rock.',
};

/** Repeatable random numbers from a seed. */
export function random(seed) { let a = seed >>> 0; return () => { a = (a + 0x6d2b79f5) >>> 0; let t = Math.imul(a ^ (a >>> 15), 1 | a); t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t; return ((t ^ (t >>> 14)) >>> 0) / 4294967296; }; }

/** Bearing downhill and slope at a cell, over about 60 m either side. */
export function fall(grid, i) {
  const r = Math.max(1, Math.round(60 / grid.cell)), x = i % grid.w, y = (i - x) / grid.w, h = (u, v) => grid.heights[Math.min(grid.h - 1, Math.max(0, v)) * grid.w + Math.min(grid.w - 1, Math.max(0, u))];
  const e = (h(x - r, y) - h(x + r, y)) / (2 * r * grid.cell), n = (h(x, y + r) - h(x, y - r)) / (2 * r * grid.cell);
  return { slope: Math.hypot(e, n), bearing: ((Math.atan2(e, n) * 180) / Math.PI + 360) % 360 };
}
const apart = (a, b) => Math.abs(((a - b + 540) % 360) - 180);
export const cellAt = (grid, p) => { const [x, y] = grid.at(p).map(Math.floor); return y * grid.w + x; };
export const pointOf = (grid, i) => grid.point((i % grid.w) + 0.5, Math.floor(i / grid.w) + 0.5);
/** The highest ground within `reach` metres of a point. */
export function summit(grid, p, reach = 180) {
  let top = cellAt(grid, p);
  for (let i = 0; i < grid.heights.length; i++) if (grid.heights[i] > grid.heights[top] && meters(pointOf(grid, i), p) <= reach) top = i;
  return pointOf(grid, top);
}
const bearing = (a, b) => ((Math.atan2((b[0] - a[0]) * Math.cos((a[1] * Math.PI) / 180), b[1] - a[1]) * 180) / Math.PI + 360) % 360;

/** Every true clue the tramper at cell `i` could give: { text, test(cell) }. `landmarks`:
 * [{ name, p }], `seen`: a bit a landmark for the cells it can be seen from. */
export function clues(grid, cover, landmarks, seen, i) {
  const out = [], at = pointOf(grid, i), h = Math.round(grid.heights[i] / 50) * 50, { slope, bearing: down } = fall(grid, i);
  out.push({ kind: 'height', text: `My watch says about ${h.toLocaleString('en-NZ')} m.`, test: (j) => Math.abs(grid.heights[j] - h) <= 50 });
  const kind = cover[i] === BLUFF || cover[i] === TRACK ? OPEN : cover[i];
  // Bluffs count as open ground: nobody lost can tell where the map draws the line.
  if (COVER[kind]) out.push({ kind: 'cover', text: COVER[kind], test: (j) => cover[j] === kind || (kind === OPEN && cover[j] === BLUFF) });
  if (slope > 0.2) { const c = Math.round(down / 45) % 8; out.push({ kind: 'fall', text: `The ground drops away to the ${COMPASS[c]}.`, test: (j) => { const f = fall(grid, j); return f.slope > 0.12 && apart(f.bearing, c * 45) <= 40; } }); }
  landmarks.forEach((l, k) => {
    const bit = 1 << k, sees = !!(seen[i] & bit);
    // Among trees nobody can say what is or isn't in view.
    if (kind !== FOREST) out.push({ kind: sees ? 'sees' : 'hidden', text: sees ? `I can see ${l.name}.` : `I can’t see ${l.name} from here.`, test: (j) => !!(seen[j] & bit) === sees });
    if (l.hut) { const d = meters(at, l.p), said = Math.max(500, Math.round(d / 500) * 500); if (d > 600) out.push({ kind: 'walked', text: `I’m about ${said / 1000} km from ${l.name} in a straight line.`, test: (j) => Math.abs(meters(pointOf(grid, j), l.p) - said) <= 350 }); }
  });
  return out;
}

/** A callout: where they are, and their clues in the order they give them, each with the
 * share of the map still possible after it. Tried until the clues pin the place down. */
export function callout(grid, cover, landmarks, seen, seed) {
  const next = random(seed), cells = grid.w * grid.h, km2 = (grid.cell * grid.cell) / 1e6;
  let best = null;
  for (let go = 0; go < 14; go++) {
    let i;
    // Not in the lake, nor on a track or a bluff, nor at the edge.
    // Mostly above the bush, where there is something to see.
    do { const x = Math.floor((0.1 + 0.8 * next()) * grid.w), y = Math.floor((0.1 + 0.8 * next()) * grid.h); i = y * grid.w + x; } while ([LAKE, BLUFF, TRACK].includes(cover[i]) || (cover[i] === FOREST && next() < 0.7) || landmarks.some((l) => meters(l.p, pointOf(grid, i)) < 500));
    let pool = clues(grid, cover, landmarks, seen, i), left = [];
    for (let j = 0; j < cells; j++) if (cover[j] !== LAKE) left.push(j);
    // The ground first, then whatever they can see; each next clue the one that helps most,
    // but only so much at once.
    const order = [];
    while (order.length < 7 && pool.length) {
      const opening = order.length < 2, options = opening ? pool.filter((c) => c.kind === ['cover', 'height'][order.length]) : pool;
      const sample = left.length > 3000 ? left.filter((_, k) => k % Math.ceil(left.length / 3000) === 0) : left;
      let pick = null, score = -1;
      for (const c of options.length ? options : pool) { const share = sample.reduce((s, j) => s + (c.test(j) ? 1 : 0), 0) / (sample.length || 1), s = 1 - Math.max(share, 0.25) + (c.kind === 'hidden' ? -0.12 : c.kind === 'sees' ? 0.4 : 0) - (order.some((o) => o.kind === c.kind) ? 0.05 : 0); if (s > score) { score = s; pick = c; } }
      pool = pool.filter((c) => c !== pick); left = left.filter(pick.test);
      order.push({ ...pick, left: left.length * km2 });
    }
    // How much of what is left one search at the right place would cover.
    const at = pointOf(grid, i), near = left.filter((j) => meters(pointOf(grid, j), at) <= RULES.ring).length / left.length;
    const found = { cell: i, p: at, clues: order, area: left.length * km2, near };
    if (!best || near > best.near) best = found;
    if (near > 0.6) break;
  }
  return best;
}

/** What the tramper hears of a search at `p` that missed. */
export function heard(at, p) {
  const d = meters(at, p), way = compass(bearing(at, p)), loud = d < 1500 ? 'Loud, really close' : d < 3000 ? 'I can hear it clearly' : 'Only faintly';
  return { text: `${loud}, to the ${way} of me.`, test: (q) => { const e = meters(q, p); return apart(bearing(q, p), COMPASS.indexOf(way) * 45) <= 22.5 && (d < 1500 ? e < 1500 : d < 3000 ? e >= 1500 && e < 3000 : e >= 3000); } };
}
export function score(extra, misses, found) { return found ? Math.max(100, 1000 - extra * RULES.extra - misses * RULES.miss) : 0; }
