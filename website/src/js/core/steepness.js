// How steep a line is along its way, as one colour that runs from green (flat) through
// yellow and orange to red (steep), up or down alike. From the profile's samples [{ d, h }]: the grade
// over WINDOW metres about each, then evened over SMOOTH, so a height that is a little off (a
// track drawn a few metres from where it runs on a steep hillside) does not show as a pinch.
import { meters } from './geo.js';

/** Green at 0%, yellow at 10%, orange at 20%, red from 30%. The green is far brighter than bush, and the line has a dark edge. */
export const STOPS = [[0, [64, 214, 84]], [10, [255, 220, 50]], [20, [255, 138, 20]], [30, [220, 30, 30]]];
export const FULL = STOPS[STOPS.length - 1][0];
/** Colours the map draws between the two ends: too close together to tell apart. */
export const LEVELS = 48;
const WINDOW = 200, SMOOTH = 100;

export function colour(grade) {
  const g = Math.min(FULL, Math.abs(grade));
  const i = Math.max(1, STOPS.findIndex(([at]) => at >= g)), [a, from] = STOPS[i - 1], [b, to] = STOPS[i];
  return `rgb(${from.map((c, n) => Math.round(c + ((to[n] - c) * (g - a)) / (b - a))).join(',')})`;
}
export const levelColour = (k) => colour(((k + 0.5) / LEVELS) * FULL);

/** The samples in stretches without a missing height: [[{ d, g }]], g the grade in per cent (up +, down -). */
export function grades(samples) {
  const stretches = [];
  let s = [];
  for (const x of [...samples, { h: null }]) if (x.h != null) s.push(x); else { if (s.length > 1) stretches.push(s); s = []; }
  return stretches.map((s) => {
    const first = s[0].d, last = s[s.length - 1].d;
    // The value at d between the points about it; asked for ever larger d.
    const reader = (key) => { let i = 1; return (d) => { while (i < s.length - 1 && s[i].d < d) i++; const a = s[i - 1], b = s[i], t = Math.min(1, Math.max(0, (d - a.d) / Math.max(1e-9, b.d - a.d))); return a[key] + (b[key] - a[key]) * t; }; };
    const behind = reader('h'), ahead = reader('h');
    const raw = s.map(({ d }) => { const lo = Math.max(first, d - WINDOW / 2), hi = Math.min(last, d + WINDOW / 2); return ((ahead(hi) - behind(lo)) / Math.max(1e-9, hi - lo)) * 100; });
    let a = 0, b = 0, sum = 0;
    return s.map(({ d }) => {
      while (b < s.length && s[b].d <= d + SMOOTH / 2) sum += raw[b++];
      while (s[a].d < d - SMOOTH / 2) sum -= raw[a++];
      return { d, g: sum / (b - a) };
    });
  });
}

/** [{ from, to, k }] in metres along the line, k its colour (of LEVELS): cut where the colour changes, also between samples. */
export function runs(list) {
  const out = [], level = (g) => Math.min(LEVELS - 1, Math.floor((Math.abs(g) / FULL) * LEVELS));
  const add = (from, to, k) => { const p = out[out.length - 1]; if (to <= from) return; if (p && p.k === k && p.to === from) p.to = to; else out.push({ from, to, k }); };
  for (const s of list) for (let i = 1; i < s.length; i++) {
    const a = s[i - 1], b = s[i], cuts = [0, 1];
    if (a.g !== b.g) {
      const lo = Math.max(-FULL, Math.min(a.g, b.g)), hi = Math.min(FULL, Math.max(a.g, b.g)), step = FULL / LEVELS;
      for (let n = Math.ceil(lo / step); n * step <= hi; n++) { const t = (n * step - a.g) / (b.g - a.g); if (t > 0 && t < 1) cuts.push(t); }
      cuts.sort((x, y) => x - y);
    }
    const d = (t) => (t === 1 ? b.d : a.d + (b.d - a.d) * t);
    for (let c = 1; c < cuts.length; c++) add(d(cuts[c - 1]), d(cuts[c]), level(a.g + (b.g - a.g) * (cuts[c - 1] + cuts[c]) / 2));
  }
  return out;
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
