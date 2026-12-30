// Wop Wops' rules (src/js/play/skyline-rules.js) and its views (data/skyline.json).
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import * as R from '../src/js/play/skyline-rules.js';
import { meters } from '../src/js/core/geo.js';

const views = JSON.parse(readFileSync(new URL('../data/skyline.json', import.meta.url)));

test('the views are whole, in New Zealand, and in both islands', () => {
  assert.ok(views.length > 400);
  for (const v of views) {
    assert.ok(v.n && v.p[0] > 166 && v.p[0] < 179 && v.p[1] > -47.5 && v.p[1] < -34, v.n);
    assert.ok(v.e > v.g && v.f >= 0 && v.f <= 360 && [1, 2, 3].includes(v.l) && v.t.length === 2, v.n);
    for (const [name, bearing, , km] of v.v) assert.ok(name && bearing >= 0 && bearing <= 360 && km <= 50, v.n);
  }
  const north = views.filter((v) => R.isNorth(v.p)).length;
  assert.ok(north > 150 && views.length - north > 150);
  assert.equal(R.island([174.78, -41.29]), 'the North Island'); assert.equal(R.island([173.96, -41.51]), 'the South Island');
  assert.equal(R.island([172.75, -40.5]), 'the South Island'); assert.equal(R.island([168.1, -46.9]), 'Stewart Island');
});
test('a day has five views, the same each time, apart, and new ones for months', () => {
  const seen = new Map();
  for (let day = 1; day <= 60; day++) {
    const d = R.daily(views, day);
    assert.equal(new Set(d.map((v) => v.p.join())).size, R.ROUNDS);
    assert.deepEqual(d, R.daily(views, day));
    assert.ok(d[0].l < 3, 'opens on a known one');
    for (const a of d) for (const b of d) if (a !== b) assert.ok(meters(a.p, b.p) > 80_000, `day ${day}: ${a.n}, ${b.n}`);
    for (const v of d) seen.set(v.p.join(), (seen.get(v.p.join()) || 0) + 1);
  }
  assert.ok(seen.size > 60 * R.ROUNDS * 0.8, `${seen.size} different in 60 days`);
});
test('a day set by hand is that day’s round, opening on the best known', () => {
  const free = views.map(({ o, ...v }) => v), set = free.slice(0, 5).map((v, i) => ({ ...v, o: 9, l: [3, 2, 1, 3, 2][i] })), pool = [...set, ...free.slice(5)];
  assert.deepEqual(new Set(R.daily(pool, 9).map((v) => v.n)), new Set(set.map((v) => v.n)));
  assert.equal(R.daily(pool, 9)[0].l, 1);
  assert.equal(R.daily(pool, 10).length, R.ROUNDS);
});
test('the views drawn so far make twelve days', () => {
  const drawn = views.filter((v) => v.d), seen = new Set();
  assert.ok(drawn.length >= 60, `${drawn.length} drawn`);
  for (let day = 1; day <= 12; day++) {
    const d = R.daily(drawn, day);
    assert.equal(new Set(d.map((v) => v.p.join())).size, R.ROUNDS, `day ${day}`);
    for (const a of d) for (const b of d) if (a !== b) assert.ok(meters(a.p, b.p) > 80_000, `day ${day}: ${a.n}, ${b.n}`);
    for (const v of d) seen.add(v.p.join());
  }
  assert.ok(seen.size > 12 * R.ROUNDS * 0.8, `${seen.size} different in 12 days`);
});
test('the days set are whole, drawn and one after another', () => {
  const set = Map.groupBy(views.filter((v) => v.o), (v) => v.o);
  for (let day = 1; day <= set.size; day++) {
    const d = set.get(day);
    assert.equal(d?.length, R.ROUNDS, `day ${day}`);
    assert.ok(d.every((v) => v.d), `day ${day} is drawn`);
    for (const a of d) for (const b of d) if (a !== b) assert.ok(meters(a.p, b.p) > 60_000, `day ${day}: ${a.n}, ${b.n}`);
  }
});
test('the day turns over at midnight in New Zealand', () => {
  assert.equal(R.dayNumber(new Date('2026-12-27T11:00:00Z')), 1); // 00:00 NZDT on the 28th
  assert.equal(R.dayNumber(new Date('2026-12-28T10:59:59Z')), 1);
  assert.equal(R.dayNumber(new Date('2026-12-28T11:00:00Z')), 2);
  assert.equal(R.untilNext(new Date('2026-12-23T10:59:59Z')), 1000);
  assert.equal(R.dayNumber(new Date('2027-07-01T12:00:00Z')) - R.dayNumber(new Date('2027-07-01T11:59:59Z')), 1); // NZST
});
test('points fall with distance and clues', () => {
  assert.equal(R.points(0), 5000); assert.equal(R.points(1999), 5000);
  assert.ok(R.points(20_000) > 4400 && R.points(150_000) > 2300 && R.points(150_000) < 2700 && R.points(1_000_000) < 60);
  assert.equal(R.points(0, 2), 3500); assert.equal(R.points(1_400_000, 2), 0);
});
test('the second clue’s circle always holds the place', () => {
  for (const v of views) { const d = meters(R.ringFor(v), v.p); assert.ok(d < R.RING * 0.85 && d > R.RING * 0.2, v.n); }
});
test('the record: streaks, once a day; and what is shared gives nothing away', () => {
  let r = R.record({}, 5, 10_000); r = R.record(r, 6, 20_000);
  assert.deepEqual([r.played, r.streak, r.best, r.sum], [2, 2, 20_000, 30_000]);
  assert.deepEqual(R.record(r, 6, 25_000), r);
  assert.equal(R.record(r, 9, 1000).streak, 1); assert.equal(R.record(r, 9, 1000).longest, 2);
  const text = R.share({ day: 6, rounds: [5000, 3000, 1500, 0, 4000].map((points) => ({ points })), total: 13_500, streak: 2, url: 'https://x/' });
  assert.equal(text, 'Wop Wops #6: 13,500 / 25,000\n🟩🟨🟧🟥🟩  2 days in a row\nhttps://x/');
});
