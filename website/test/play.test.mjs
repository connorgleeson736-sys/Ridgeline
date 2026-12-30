// Kea Heist's rules (src/js/play/sight.js), on made-up ground: a plain with one long wall.
import test from 'node:test';
import assert from 'node:assert/strict';
import { makeGrid, lookNow, seenAt, fly, cost, bestFlight, RULES } from '../src/js/play/sight.js';
import { LEVEL } from '../src/js/play/level.js';
import { meters } from '../src/js/core/geo.js';

const z = 13, x = 7955, y = 5140, w = 512, h = 512, centreOf = (g) => g.point(256, 256);
/** Ground 100 m up, with a 400 m wall down column 256 from the top to row `foot`. */
function ground(foot) {
  const heights = new Float32Array(w * h).fill(100);
  for (let r = 0; r < foot; r++) for (let c = 254; c < 259; c++) heights[r * w + c] = 400;
  const n = 2 ** z, lon = ((x + 1) / n) * 360 - 180, lat = (Math.atan(Math.sinh(Math.PI * (1 - (2 * (y + 1)) / n))) * 180) / Math.PI;
  return makeGrid({ z, x, y, w, h, heights }, [lon, lat], 3400);
}
test('a ridge hides what is behind it, and range is limited', () => {
  const g = ground(512), eye = { p: g.point(150.5, g.h / 2) }, seen = lookNow(g, [eye]);
  const wall = Math.round(g.at(centreOf(g))[0]);
  assert.ok(seenAt(g, seen, g.point(180.5, g.h / 2)), 'open ground on its own side');
  const p = g.point(g.w - 10, g.h / 2);
  assert.equal(seenAt(g, seen, p), 0, `behind the wall at ${wall}`);
  const near = lookNow(g, [eye], { ...RULES, range: 300 });
  assert.equal(seenAt(g, near, g.point(180.5 + 20, g.h / 2)), 0, 'out of range');
  assert.equal(seenAt(g, seen, [170, -40]), 0, 'off the grid');
});
test('time in view raises the alarm; hidden flights get home and score', () => {
  const g = ground(512), k = g.h / 2, level = { lookouts: [{ p: g.point(150.5, k) }], energy: 20000, start: { p: g.point(100, k) }, hut: { p: g.point(100, k + 150) } };
  const seen = lookNow(g, level.lookouts), open = fly(g, seen, level, [level.start.p, level.hut.p]);
  assert.equal(open.end, 'spotted'); assert.equal(open.score, 0);
  assert.ok(Math.abs(open.flown - RULES.alarm) <= RULES.step * 2, 'caught after the alarm distance');
  const right = g.w - 30, hidden = fly(g, seen, level, [g.point(right, 60), g.point(right, 200)]);
  assert.equal(hidden.end, 'home'); assert.equal(hidden.hidden, 1); assert.equal(hidden.parts[0], 600);
});
test('climbing costs energy, and the plan’s figure matches the flight’s', () => {
  const g = ground(512), k = g.h / 2, over = [g.point(150, k), g.point(g.w - 60, k)], run = meters(...over);
  assert.ok(cost(g, over) >= run + 290 * RULES.climb);
  const level = { lookouts: [], energy: 50000 }, f = fly(g, new Uint8Array(g.w * g.h), level, over);
  assert.ok(Math.abs((1 - f.energy) * level.energy - cost(g, over)) < 30);
  assert.equal(fly(g, new Uint8Array(g.w * g.h), { ...level, energy: 500 }, over).end, 'tired');
});
test('the shiny counts when passed closely, and the best route beats the straight one', () => {
  const g = ground(330), a = g.point(120, 60), b = g.point(120, 420), level = { lookouts: [{ p: g.point(150.5, 240) }], energy: 40000, start: { p: a }, hut: { p: b }, shiny: { p: g.point(330, 200) } };
  const none = new Uint8Array(g.w * g.h);
  assert.equal(fly(g, none, level, [a, b]).shinyAt, null);
  assert.equal(fly(g, none, level, [a, level.shiny.p, b]).parts[2], 150);
  const seen = lookNow(g, level.lookouts), best = bestFlight(g, seen, level);
  assert.ok(best.flight.score >= fly(g, seen, level, [a, b]).score);
  assert.ok(meters(best.line[0], a) < 1 && meters(best.line.at(-1), b) < 1);
});
test('the level is within its own patch, inside the lookouts’ reach', () => {
  for (const p of [LEVEL.start.p, LEVEL.shiny.p, ...LEVEL.lookouts.map((l) => l.p)]) assert.ok(meters(p, LEVEL.hut.p) < LEVEL.reach);
});
