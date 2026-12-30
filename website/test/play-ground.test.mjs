// Beat the Track's and Lost Tramper's rules (src/js/play/walk.js, callout.js), on made-up ground.
import test from 'node:test';
import assert from 'node:assert/strict';
import { makeGrid, lookNow } from '../src/js/play/sight.js';
import { FOREST, LAKE, OPEN, TRACK, BLUFF, fastest, footing, minutesOver, reached, walk } from '../src/js/play/walk.js';
import { RULES, callout, clues, compass, heard, score, summit } from '../src/js/play/callout.js';
import { meters } from '../src/js/core/geo.js';

const z = 12, x = 3977, y = 2570, w = 512, h = 512, n = 2 ** z;
const middle = [((x + 1) / n) * 360 - 180, (Math.atan(Math.sinh(Math.PI * (1 - (2 * (y + 1)) / n))) * 180) / Math.PI];
/** Hills of about 1,000 m, bush below 900 m. */
function hills() {
  const heights = new Float32Array(w * h);
  for (let i = 0; i < w * h; i++) heights[i] = 1000 + 300 * Math.sin((i % w) / 37) * Math.cos(Math.floor(i / w) / 29) + (i % w);
  const g = makeGrid({ z, x, y, w, h, heights }, middle, 4000);
  return { g, cover: Uint8Array.from(g.heights, (v) => (v < 1150 ? FOREST : OPEN)) };
}
function flat() {
  const g = makeGrid({ z, x, y, w, h, heights: new Float32Array(w * h).fill(500) }, middle, 3000);
  return { g, cover: new Uint8Array(g.w * g.h).fill(OPEN) };
}

test('slower ground takes longer, and steep climbs take their time', () => {
  const t = (k, rise = 0) => minutesOver(1000, rise, k);
  assert.ok(t(TRACK) > 10 && t(TRACK) < 14, 'about 5 km/h on a flat track');
  assert.ok(t(TRACK) < t(OPEN) && t(OPEN) < t(FOREST) && t(FOREST) < t(BLUFF) && t(BLUFF) < t(LAKE));
  assert.ok(t(OPEN, 400) > t(OPEN) + 30);
});
test('the fastest way goes round a lake, and a drawn line is walked round a tarn', () => {
  const { g, cover } = flat(), c = g.w >> 1, r = Math.round(60 / g.cell);
  for (let v = c - r; v <= c + r; v++) for (let u = c - r; u <= c + r; u++) cover[v * g.w + u] = LAKE;
  const line = [g.point(c - 60.5, c), g.point(c + 60.5, c)], best = fastest(g, cover, line[0], line[1]);
  assert.ok(walk(g, cover, line).on[LAKE] > 80);
  assert.ok(walk(g, cover, best).on[LAKE] < 20);
  const way = footing(g, cover, line);
  assert.ok(walk(g, cover, way).on[LAKE] <= 20, 'at most one 20 m step clips a corner');
  // Never far from what was drawn: a wide lake still has to be avoided by the player.
  cover.fill(OPEN);
  for (let v = 0; v < g.h; v++) if (Math.abs(v - c) * g.cell < 900) for (let u = c - 3; u <= c + 3; u++) cover[v * g.w + u] = LAKE;
  assert.ok(walk(g, cover, footing(g, cover, line)).on[LAKE] > 50);
});
test('a walk is timed from start to end', () => {
  const { g, cover } = flat(), line = [g.point(40, 40), g.point(100, 40)], a = walk(g, cover, line);
  assert.equal(reached(a, 0), 0);
  assert.ok(Math.abs(reached(a, a.minutes) - a.length) < 1);
  assert.ok(Math.abs(reached(a, a.minutes / 2) - a.length / 2) < 30);
});
test('every clue is true, and a callout can be solved', () => {
  const { g, cover } = hills(), marks = [{ name: 'A Hut', p: g.point(90, 90), hut: true }, { name: 'B Peak', p: summit(g, g.point(200, 200)) }];
  const seen = lookNow(g, marks, { eye: 4, hug: 2, range: 15000 });
  for (const seed of [1, 2, 3, 4, 5, 6]) {
    const job = callout(g, cover, marks, seen, seed);
    assert.ok(job.clues.length >= RULES.given);
    for (const c of [...job.clues, ...clues(g, cover, marks, seen, job.cell)]) assert.ok(c.test(job.cell), c.text);
    assert.ok(job.near > 0.25, `the clues leave ${job.near} near them`);
    assert.deepEqual(callout(g, cover, marks, seen, seed).cell, job.cell, 'the same seed, the same callout');
    if (cover[job.cell] === FOREST) assert.ok(!job.clues.some((c) => c.kind === 'sees' || c.kind === 'hidden'));
    const miss = g.point(20, 20);
    assert.ok(heard(job.p, miss).test(job.p));
  }
});
test('directions, summits and scores', () => {
  assert.equal(compass(350), 'north'); assert.equal(compass(-90), 'west'); assert.equal(compass(46), 'north-east');
  const { g } = hills(), p = g.point(150, 150), top = summit(g, p);
  assert.ok(g.height(top) >= g.height(p) && meters(top, p) <= 200);
  assert.equal(score(0, 0, true), 1000); assert.equal(score(1, 1, true), 700); assert.equal(score(0, 3, false), 0);
});
