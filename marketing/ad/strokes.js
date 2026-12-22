// How a finger paints along the route: the shapes it can draw, and the uneven speed a hand draws them at.
// A stroke is a list of [km along the route, km to one side of it], set down by eye and not by formula, so no two passes match.
const lerp = (a, b, t) => a + (b - a) * t;
const loops = (k0, k1, n, a) => Array.from({ length: n * 10 + 1 }, (_, i) => { const v = i / 10, w = v * Math.PI * 2 + a + 0.35 * Math.sin(v * 2.9 + a), r = 1 + 0.26 * Math.sin(v * 2.1 + a) + 0.14 * Math.sin(v * 4.7 + a * 3), x = -0.8 * r * Math.cos(w), y = 0.66 * r * Math.sin(w); return [lerp(k0, k1, (v + 0.12 * Math.sin(v * 1.7 + a)) / n) + x + 0.3 * y, y + 0.16 * Math.sin(v * 1.3 + a)]; });
// A wrist turns about a point, so each pass across is an arc and not a line: bowed forward one way, flatter on the way back.
const wrist = (l) => l.flatMap((p, i) => { const q = l[i + 1]; if (!q) return [p]; const d = Math.abs(q[1] - p[1]); return [p, [lerp(p[0], q[0], 0.5) + (q[1] > p[1] ? 0.2 : -0.07) * d, lerp(p[1], q[1], 0.5)]]; });
// A loose turn is a round one: each turning place [km, side, how round] opens into a small bend, lopsided as they are by hand.
const round = (l) => l.flatMap(([k, side, r = 0], i) => (r ? [[k - r, side * 0.86], [k + r * 0.15, side * 1.04], [k + r * 0.8, side * 0.8]] : [[k, side]]));
/** How far, in km, a style rounds off its corners. */
export const SOFT = { loose: 0.16, weave: 0.2 };
/** For each style, the strokes up the marked track, then those over the pass and up the ridge. */
export const STYLES = {
  // Back and forth across the route, leaning forward, each pass well along from the last.
  scrub: [[wrist([[0, 0.05], [0.2, -0.5], [1.2, 0.78], [1.55, -0.82], [3.25, 0.5], [3.45, -0.7], [5.25, 0.86], [5.5, -0.46], [6.8, 0.58], [7.25, -0.8], [8.3, 0.35]])],
    [wrist([[8.7, -0.25], [8.95, 0.6], [10.25, -0.74], [10.5, 0.8], [12.05, -0.5], [12.3, 0.72], [13.5, -0.5]]), wrist([[14.1, -0.45], [14.6, 0.5], [15.7, -0.62], [16, 0.55], [17.2, -0.5], [17.75, 0.25]])]],
  // The same, looser: long slanting passes that run on up the route, with round turns.
  loose: [[round([[0, 0.12], [0.6, -0.6, 0.25], [2.45, 0.85, 0.5], [3.45, -0.8, 0.3], [5.6, 0.72, 0.55], [6.35, -0.88, 0.25], [8, 0.5, 0.3], [8.4, 0.1]])],
    [round([[8.65, -0.2], [9.4, 0.72, 0.3], [11.2, -0.74, 0.5], [12.1, 0.8, 0.3], [13.9, -0.25]]), round([[13.7, 0.5], [14.7, -0.35, 0.3], [15.9, 0.55, 0.35], [16.8, -0.5, 0.3], [17.85, 0.15]])]],
  // Looser still: a lazy weave, two or three turns for each half.
  weave: [[round([[0, -0.15], [1.35, 0.7, 0.5], [3.7, -0.8, 0.7], [5.6, 0.75, 0.5], [7.5, -0.55, 0.5], [8.4, 0.2]])],
    [round([[8.65, -0.2], [9.9, 0.7, 0.45], [12.2, -0.62, 0.7], [13.6, 0.5, 0.3], [15.2, -0.2, 0.3], [16.5, 0.5, 0.4], [17.8, -0.1]])]],
  // One long scribble of loops, as you fill in a shape with a marker.
  loops: [[loops(0.75, 7.75, 5, 0.4)], [loops(9.2, 13.4, 3, 2.2), loops(14.3, 17.2, 2, 1.1)]],
  // Up one side of the route and back down the other, without lifting.
  upback: [[[[0, 0.36], [1.2, 0.6], [2.6, 0.4], [4.1, 0.62], [5.6, 0.36], [7, 0.58], [8, 0.42], [8.4, -0.05], [7.9, -0.52], [6.5, -0.4], [5, -0.64], [3.3, -0.38], [1.7, -0.6], [0.3, -0.42]]],
    [[[8.8, 0.45], [10.1, 0.6], [11.5, 0.38], [13, 0.55], [14.3, 0.42], [15.6, 0.5], [17.1, 0.4], [17.75, 0], [17.1, -0.45], [15.8, -0.4], [14.4, -0.5], [13, -0.36], [11.4, -0.6], [10, -0.42], [9, -0.52]]]],
  // Short strokes along the route, each with a flick back, the finger lifting between them.
  short: [[[[0, -0.25], [1.1, 0.1], [2.5, 0.5], [2.3, -0.3], [1.1, -0.62]], [[2.7, -0.45], [4, 0.12], [5.4, 0.52], [5.1, -0.35], [4, -0.6]], [[5.7, 0.42], [6.9, 0.05], [8.2, -0.4], [7.8, 0.42], [6.9, 0.66]]],
    [[[8.8, -0.4], [10.1, 0.1], [11.6, 0.48], [11.2, -0.38], [10.2, -0.62]], [[11.9, 0.4], [13, 0.05], [14.2, -0.35], [13.8, 0.4], [12.9, 0.6]], [[14.6, -0.38], [16.1, 0.08], [17.7, 0.3], [17.3, -0.4], [16.2, -0.55]]]],
};
/** [pts]: km, side. [at]: (km, side) → [x, z]. Gives 241 places evenly spaced in time: slower round the turns, as a hand is (the two-thirds power law), easing in and out. */
export function draw(pts, at, soft = 0, len = 0.02) {
  const P = pts.map((p) => at(...p)), d = [0], raw = []; for (let i = 1; i < P.length; i++) d.push(d[i - 1] + Math.max(1e-4, Math.hypot(P[i][0] - P[i - 1][0], P[i][1] - P[i - 1][1])) ** 0.6);
  for (let i = 0; i < P.length - 1; i++) { const a = P[Math.max(0, i - 1)], b = P[i], c = P[i + 1], e = P[Math.min(P.length - 1, i + 2)], h = d[i + 1] - d[i], h0 = i ? d[i] - d[i - 1] : h, h1 = i + 2 < d.length ? d[i + 2] - d[i + 1] : h, N = 60;
    const m = [0, 1].map((k) => [i ? (((b[k] - a[k]) / h0) * h + ((c[k] - b[k]) / h) * h0) / (h0 + h) * h : c[k] - b[k], i + 2 < d.length ? (((c[k] - b[k]) / h) * h1 + ((e[k] - c[k]) / h1) * h) / (h + h1) * h : c[k] - b[k]]);
    for (let j = i ? 1 : 0; j <= N; j++) { const s = j / N, s2 = s * s, s3 = s2 * s; raw.push([0, 1].map((k) => (2 * s3 - 3 * s2 + 1) * b[k] + (s3 - 2 * s2 + s) * m[k][0] + (3 * s2 - 2 * s3) * c[k] + (s3 - s2) * m[k][1])); } }
  // Evenly spaced along the ground, then a speed for each place from how sharply it bends there.
  const L = [0]; for (let i = 1; i < raw.length; i++) L.push(L[i - 1] + Math.hypot(raw[i][0] - raw[i - 1][0], raw[i][1] - raw[i - 1][1])); const all = L.at(-1), n = Math.round(all / len), E = []; for (let i = 0, j = 0; i <= n; i++) { const w = (all * i) / n; while (j < L.length - 2 && L[j + 1] < w) j++; const f = (w - L[j]) / (L[j + 1] - L[j] || 1); E.push([lerp(raw[j][0], raw[j + 1][0], f), lerp(raw[j][1], raw[j + 1][1], f)]); }
  if (soft) { const r = Math.round((soft * 3) / len), F = E.map((_, i) => { const w = Math.min(r, i, n - i); let x = 0, y = 0, q = 0; for (let j = -w; j <= w; j++) { const k = Math.exp(-0.5 * ((j * len) / soft) ** 2); x += E[i + j][0] * k; y += E[i + j][1] * k; q += k; } return [x / q, y / q]; }); E.splice(0, E.length, ...F); } // a loose hand cuts its corners
  const g = 5, bend = E.map((_, i) => { const a = E[Math.max(0, i - g)], b = E[i], c = E[Math.min(n, i + g)], t = Math.atan2(c[1] - b[1], c[0] - b[0]) - Math.atan2(b[1] - a[1], b[0] - a[0]); return i < g || i > n - g ? 0 : Math.abs(Math.atan2(Math.sin(t), Math.cos(t))) / (g * len); });
  const v0 = bend.map((k, i) => (k + 0.35) ** (-1 / 3) * Math.min(1, 0.3 + (i * len) / 0.5, 0.25 + ((n - i) * len) / 0.45) * (1 + 0.07 * Math.sin(i * 0.031 + 1) + 0.05 * Math.sin(i * 0.083))), v = v0.map((_, i) => { let a = 0, b = 0; for (let j = Math.max(0, i - 9); j <= Math.min(n, i + 9); j++) { a += v0[j]; b++; } return a / b; });
  const t = [0]; for (let i = 1; i <= n; i++) t.push(t[i - 1] + len / v[i]); const M = 240, o = []; for (let i = 0, j = 0; i <= M; i++) { const w = (t[n] * i) / M; while (j < n - 1 && t[j + 1] < w) j++; const f = (w - t[j]) / (t[j + 1] - t[j]); o.push([lerp(E[j][0], E[j + 1][0], f), lerp(E[j][1], E[j + 1][1], f)]); }
  return { o, time: t[n], length: all };
}
