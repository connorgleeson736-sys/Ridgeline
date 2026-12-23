// Name that Skyline's rules, apart from any drawing: the day's views, the score, the clues,
// and what is kept between days. The views are data/skyline.json (tools/skyline/views.py):
// { n: name, k: kind, p: [lon, lat], e: eye height, g: ground, f: facing, s: skyline's
//   height in degrees, a: park, t: [town, km], l: 1 well known … 3, d: drawn, o: the day it is set for, v: [[peak, bearing,
//   height in degrees, km]…] }.
import { meters } from '../core/geo.js';

export const ROUNDS = 5, MOST = 5000, CLUES = [500, 1000], RING = 90_000;
const FIRST = Date.UTC(2026, 11, 23); // day 1

/** Repeatable random numbers from a seed. */
export function random(seed) { let a = seed >>> 0; return () => { a = (a + 0x6d2b79f5) >>> 0; let t = Math.imul(a ^ (a >>> 15), 1 | a); t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t; return ((t ^ (t >>> 14)) >>> 0) / 4294967296; }; }
export function shuffled(list, next) { const b = [...list]; for (let i = b.length - 1; i > 0; i--) { const j = Math.floor(next() * (i + 1)); [b[i], b[j]] = [b[j], b[i]]; } return b; }

const nz = new Intl.DateTimeFormat('en-CA', { timeZone: 'Pacific/Auckland', year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit', second: '2-digit', hourCycle: 'h23' });
const clock = (now) => Object.fromEntries(nz.formatToParts(now).map((p) => [p.type, +p.value]));
/** The puzzle's number: one a day, new at midnight in New Zealand. */
export function dayNumber(now = new Date()) { const t = clock(now); return Math.round((Date.UTC(t.year, t.month - 1, t.day) - FIRST) / 864e5) + 1; }
/** Milliseconds to the next one (an hour out at most, on the two days the clocks change). */
export function untilNext(now = new Date()) { const t = clock(now); return 864e5 - ((t.hour * 60 + t.minute) * 60 + t.second) * 1000; }

export const isNorth = ([lon, lat]) => lat > -40.4 || (lon > 174.56 && lat > -41.65);
export const island = (p) => (isNorth(p) ? 'the North Island' : p[1] < -46.62 && p[0] < 168.35 ? 'Stewart Island' : 'the South Island');

/** `count` of `pool` for a day: all of it is used, in a mixed order, before any comes again. */
function take(pool, count, day, seed) {
  const days = Math.floor(pool.length / count), n = Math.max(0, day - 1), cycle = Math.floor(n / days);
  return shuffled(pool, random(seed + cycle * 7919)).slice((n % days) * count, ((n % days) + 1) * count);
}
/** The day's five: two with a known mountain or in a national park, one more from the North
 * Island and two from the south, opening on a known one. */
export function daily(views, day) {
  // A day set by hand (panoramas.py mark DAY), in the order an easy one opens it.
  const set = views.filter((v) => v.o === day);
  if (set.length === ROUNDS) return [...set].sort((a, b) => a.l - b.l);
  const known = views.filter((v) => v.l < 3), wild = views.filter((v) => v.l === 3);
  const [a, b] = take(known, 2, day, 11).sort((x, y) => x.l - y.l);
  const picks = [a, b, ...take(wild.filter((v) => isNorth(v.p)), 1, day, 23), ...take(wild.filter((v) => !isNorth(v.p)), 2, day, 37)];
  // Never two from the same part of the country: the later one gives way to another like it.
  const next = random(day * 104729), out = [];
  for (const v of picks) {
    const near = (q) => out.some((o) => meters(o.p, q.p) < 90_000);
    out.push(near(v) ? shuffled(views, next).find((q) => (q.l < 3) === (v.l < 3) && !near(q)) || v : v);
  }
  return [out[0], ...shuffled(out.slice(1), next)];
}
export const anyFive = (views, next = Math.random) => shuffled(views, next).slice(0, ROUNDS);

/** Points for a guess `m` metres out: all of them within 2 km, about half at 150 km. */
export const points = (m, clues = 0) => Math.max(0, Math.round(MOST * (m <= 2000 ? 1 : Math.exp(-(m - 2000) / 215_000))) - CLUES.slice(0, clues).reduce((a, c) => a + c, 0));
/** 3 good … 0 poor: the colour of a round. */
export const tier = (n) => (n >= 4000 ? 3 : n >= 2500 ? 2 : n >= 1000 ? 1 : 0);
export const away = (m) => (m < 10_000 ? `${(m / 1000).toFixed(1)} km` : `${Math.round(m / 1000).toLocaleString('en-NZ')} km`);
export const said = (m, clues) => { const n = points(m); return m <= 2000 ? 'Spot on' : n >= 4000 ? 'So close' : n >= 2500 ? 'Good eye' : n >= 1000 ? 'Right-ish' : clues ? 'Lost, even with help' : 'Way off the map'; };
export const title = (total) => (total >= 22_000 ? 'Mountain guide' : total >= 17_000 ? 'Seasoned tramper' : total >= 11_000 ? 'Weekend walker' : total >= 5000 ? 'Day tripper' : 'Lost in the mist');

const KIND = { peak: 'on a hilltop', pass: 'on a pass', hut: 'at a backcountry hut', coast: 'on a point above the water', ridge: 'on a ridge' };
export const kind = (v) => KIND[v.k] || 'in the hills';
export const firstClue = (v) => `You’re ${kind(v)} in ${island(v.p)}, ${v.g.toLocaleString('en-NZ')} m up.`;
/** The second clue's circle: the place is inside, but not at its middle. */
export function ringFor(v) {
  const next = random(Math.round(v.p[0] * 1e4) ^ Math.round(v.p[1] * -1e4)), turn = next() * Math.PI * 2, far = (0.25 + 0.55 * next()) * RING;
  return [v.p[0] + (Math.sin(turn) * far) / (111_320 * Math.cos((v.p[1] * Math.PI) / 180)), v.p[1] + (Math.cos(turn) * far) / 111_320];
}
export const where = (v) => (v.a ? v.a.replace(/ area$/, '') : v.t[1] < 8 ? `near ${v.t[0]}` : `${v.t[1]} km from ${v.t[0]}`);
export const distanceOf = (guess, v) => meters(guess, v.p);

export const share = ({ day, rounds, total, streak, url }) => [
  `Name that Skyline${day ? ` #${day}` : ''}: ${total.toLocaleString('en-NZ')} / ${(ROUNDS * MOST).toLocaleString('en-NZ')}`,
  rounds.map((r) => ['🟥', '🟧', '🟨', '🟩'][tier(r.points)]).join('') + (streak > 1 ? `  ${streak} days in a row` : ''),
  url].join('\n');

/** The record after a finished day: { played, best, streak, last, scores }. */
export function record(old, day, total) {
  const r = { played: 0, best: 0, streak: 0, longest: 0, last: 0, sum: 0, ...old };
  if (r.last === day) return r;
  const streak = r.last === day - 1 ? r.streak + 1 : 1;
  return { played: r.played + 1, best: Math.max(r.best, total), streak, longest: Math.max(r.longest, streak), last: day, sum: r.sum + total };
}
