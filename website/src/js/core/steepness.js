// How steep a line is along its way, in three classes: gentle, moderate and steep, up or
// down alike. From the profile's samples [{ d, h }]: the grade over WINDOW metres about each
// piece, so a height that is a little off (a track drawn a few metres from where it runs on
// a steep hillside) does not make a flat piece look steep. Runs shorter than SHORTEST join
// the one before.
import { meters } from './geo.js';

/** From this grade (per cent) up: gentle, moderate, steep. */
export const FROM = [0, 10, 25];
export const NAMES = ['Gentle', 'Moderate', 'Steep'];
/** Yellow, orange, red: no green, which the bush would hide. Each darker than the last, so they differ without colour too. */
export const COLOURS = ['#ffdc32', '#ff8a14', '#dc1e1e'];
const WINDOW = 200, SHORTEST = 100;

export const classOf = (grade) => { const g = Math.abs(grade); return g >= FROM[2] ? 2 : g >= FROM[1] ? 1 : 0; };

/** [{ from, to, k }] in metres along the line, k the class; gaps where no height is known. */
export function runs(samples) {
  const s = samples.filter((x) => x.h != null);
  const out = [];
  if (s.length < 2) return out;
  // The height at d, between the samples about it (a and b move forward only).
  const reader = () => { let i = 1; return (d) => { while (i < s.length - 1 && s[i].d < d) i++; const a = s[i - 1], b = s[i], t = Math.min(1, Math.max(0, (d - a.d) / Math.max(1e-9, b.d - a.d))); return a.h + (b.h - a.h) * t; }; };
  const behind = reader(), ahead = reader(), first = s[0].d, last = s[s.length - 1].d;
  // Heights missing between two samples: more than one step apart.
  let j = 0;
  const next = new Map(samples.map((x, i) => [x, samples[i + 1]]));
  for (let i = 1; i < s.length; i++) {
    const a = s[i - 1], b = s[i], mid = (a.d + b.d) / 2;
    const lo = Math.max(first, mid - WINDOW / 2), hi = Math.min(last, mid + WINDOW / 2);
    const k = hi > lo ? classOf(((ahead(hi) - behind(lo)) / (hi - lo)) * 100) : 0;
    if (next.get(a) !== b) { j = out.length; continue; }
    const run = out[out.length - 1];
    if (run && out.length > j && run.k === k) run.to = b.d; else out.push({ from: a.d, to: b.d, k });
  }
  // Short runs join the one before (the first, the one after).
  const tidy = [];
  for (const r of out) {
    const p = tidy[tidy.length - 1], joins = p && p.to === r.from;
    if (joins && (r.k === p.k || r.to - r.from < SHORTEST)) p.to = r.to;
    else if (joins && p.to - p.from < SHORTEST && (tidy.length === 1 || tidy[tidy.length - 2].to !== p.from)) { p.to = r.to; p.k = r.k; } else tidy.push({ ...r });
  }
  return tidy;
}

/** The line itself cut at the runs' ends, every bend kept: [{ k, line }]. [span]: only that part of it. */
export function pieces(line, list, span = null) {
  const cuts = span ? list.map((r) => ({ ...r, from: Math.max(r.from, span[0]), to: Math.min(r.to, span[1]) })).filter((r) => r.to > r.from) : list;
  const out = [];
  let at = 0, r = 0, now = null;
  for (let i = 1; i < line.length && r < cuts.length; i++) {
    const a = line[i - 1], b = line[i], len = meters(a, b);
    if (!len) continue;
    const point = (d) => { const t = (d - at) / len; return t <= 0 ? a : t >= 1 ? b : [a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t]; };
    const last = i === line.length - 1;
    while (r < cuts.length && cuts[r].from <= at + len) {
      if (!now) now = [point(cuts[r].from)];
      if (cuts[r].to > at + len && !last) { now.push(b); break; }
      now.push(point(cuts[r].to)); out.push({ k: cuts[r].k, line: now }); now = null; r++;
    }
    at += len;
  }
  return out;
}
/** Metres of each class. */
export const shares = (list) => list.reduce((t, r) => { t[r.k] += r.to - r.from; return t; }, [0, 0, 0]);
