// Round numbers for a graph's axes: 1, 2, 2.5 or 5 times a power of ten apart (the apps' Axis).
export function step(range, n) {
  const raw = range / n, p = 10 ** Math.floor(Math.log10(Math.max(1e-9, raw))), f = raw / p;
  return (f <= 1 ? 1 : f <= 2 ? 2 : f <= 2.5 ? 2.5 : f <= 5 ? 5 : 10) * p;
}
/** The multiples of [s] within lo..hi. */
export function ticks(lo, hi, s) {
  const out = [];
  if (!(hi > lo) || !(s > 0)) return out;
  for (let i = Math.ceil(lo / s - 1e-9); i <= Math.floor(hi / s + 1e-9); i++) out.push(i * s || 0);
  return out;
}
/** A distance for ticks [s] metres apart: as many decimals as the step needs, no more. */
export const kilometres = (d, s) => (d / 1000).toFixed(s % 1000 === 0 ? 0 : s % 100 === 0 ? 1 : 2);
