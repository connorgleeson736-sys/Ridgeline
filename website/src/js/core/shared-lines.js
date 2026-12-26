// Walks that share a path, drawn once along it. DOC keeps a line per walk, so a Great
// Walk, its sections and the circuits through it lie over one another (about 28% of all
// of them); drawn dashed, each filled the others' gaps and the track looked solid.
import { lonToX, latToY } from './geo.js';

const WORLD = 40075016.686;
/** Metres: within NEAR of a line already drawn is the same path, until LEAVE from it. */
const NEAR = 30, LEAVE = 45, STEP = 25;
/** A shorter shared stretch (a crossing) stays; a shorter stretch between two shared ones goes. */
const MIN_CUT = 150, MIN_KEEP = 60;

/** The stretches of `lines` ([{guid, meters, paths}]) to draw: a Map of guid to its paths,
 * each path itself when no part of it is shared. The longest walk keeps a shared path.
 * `grid` and `out` carry on from an earlier call (see drawer): what is drawn stays. */
export function drawnOnce(lines, grid = new Map(), out = new Map()) {
  const cell = (x, y) => x * 4194304 + y;
  for (const line of lines.filter((l) => !out.has(l.guid)).sort((a, b) => b.meters - a.meters || (a.guid < b.guid ? -1 : 1))) {
    const kept = [];
    for (const path of line.paths) {
      const s = sample(path);
      if (!s) continue;
      const r = LEAVE / s.scale, size = 1 / 2 ** 19; // about 55 m in New Zealand
      let on = false;
      for (const p of s.points) {
        let best = Infinity;
        const cx = Math.floor(p.x / size), cy = Math.floor(p.y / size), n = Math.ceil(r / size);
        for (let i = cx - n; i <= cx + n; i++) for (let j = cy - n; j <= cy + n; j++) {
          const g = grid.get(cell(i, j));
          if (g) for (let k = 0; k < g.length; k += 2) best = Math.min(best, Math.hypot(g[k] - p.x, g[k + 1] - p.y));
        }
        on = best * s.scale <= (on ? LEAVE : NEAR);
        p.shared = on;
      }
      kept.push(...cut(path, s.points));
      for (const p of s.points) if (!p.shared) {
        const k = cell(Math.floor(p.x / size), Math.floor(p.y / size)), g = grid.get(k);
        if (g) g.push(p.x, p.y); else grid.set(k, [p.x, p.y]);
      }
    }
    out.set(line.guid, kept);
  }
  return out;
}

/** drawnOnce for walks that arrive a few at a time: only new ones are worked out, and those
 * drawn stay as they are; it starts again when one has gone (its shared paths are needed back). */
export function drawer() {
  let grid = new Map(), out = new Map();
  return (lines) => {
    const now = new Set(lines.map((l) => l.guid));
    for (const guid of out.keys()) if (!now.has(guid)) { grid = new Map(); out = new Map(); break; }
    return drawnOnce(lines, grid, out);
  };
}

/** Points every STEP metres or less along a path: {x, y (0..1), d (metres along), i (vertex before), at}. */
function sample(path) {
  if (path.length < 2) return null;
  const scale = WORLD * Math.cos((path[0][1] * Math.PI) / 180), points = [];
  let d = 0;
  for (let i = 0; i < path.length; i++) {
    const x = lonToX(path[i][0]), y = latToY(path[i][1]);
    if (i) {
      const a = points[points.length - 1], m = Math.hypot(x - a.x, y - a.y) * scale, n = Math.ceil(m / STEP), p = path[i - 1], q = path[i];
      for (let k = 1; k < n; k++) { const t = k / n; points.push({ x: a.x + (x - a.x) * t, y: a.y + (y - a.y) * t, d: d + m * t, i: i - 1, at: [p[0] + (q[0] - p[0]) * t, p[1] + (q[1] - p[1]) * t], shared: false }); }
      d += m;
    }
    points.push({ x, y, d, i, at: path[i], shared: false });
  }
  return { scale, points };
}

/** The path without its shared stretches; `points` are marked as drawn or not. */
function cut(path, points) {
  const runs = () => { const r = []; for (let i = 0; i < points.length; i++) { const l = r[r.length - 1]; if (l && l.shared === points[i].shared) l.to = i; else r.push({ from: i, to: i, shared: points[i].shared }); } return r; };
  const set = (r, v) => { for (let i = r.from; i <= r.to; i++) points[i].shared = v; };
  const long = (r) => points[r.to].d - points[r.from].d;
  let all = runs();
  if (all.length > 1) for (const r of all) if (r.shared && long(r) < MIN_CUT) set(r, false);
  all = runs();
  if (all.length > 1) for (const r of all) if (!r.shared && long(r) < MIN_KEEP) set(r, true);
  all = runs();
  if (all.length === 1) return all[0].shared ? [] : [path];
  const paths = [];
  for (const r of all) {
    if (r.shared) continue;
    // One point into the shared stretch on each side, so the lines meet.
    const from = Math.max(0, r.from - 1), to = Math.min(points.length - 1, r.to + 1), p = [];
    for (let i = from; i <= to; i++) if (i === from || i === to || points[i].at === path[points[i].i]) p.push(points[i].at);
    if (p.length > 1) paths.push(p);
  }
  return paths;
}
