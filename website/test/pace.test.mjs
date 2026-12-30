// The 3D trees' choice of detail (core/pace.js), against made-up devices.
import test from 'node:test';
import assert from 'node:assert/strict';
import { pacer } from '../src/js/core/pace.js';

// `cost(level)` ms a frame, shown at the screen's next refresh.
function run(cost, { start = 2, seconds = 60, refresh = 1000 / 60, least = 0 } = {}) {
  const p = pacer({ levels: 5, start }), seen = [];
  for (let now = 1000; now < 1000 + seconds * 1000;) { p.frame(now); seen.push(p.level); now += Math.max(least, Math.ceil(cost(p.level) / refresh - 1e-6) * refresh); }
  return { level: p.level, seen, changes: seen.filter((v, i) => i && v !== seen[i - 1]).length };
}
test('a fast phone climbs to full detail', () => assert.equal(run((l) => 5 + l * 2).level, 4));
test('a middling phone settles where it keeps up, and stays there', () => {
  const r = run((l) => 6 + l * 4.5);
  assert.equal(r.level, 2);
  assert.ok(r.changes <= 2, `${r.changes} changes`);
});
test('a slow phone goes to the lightest', () => assert.equal(run((l) => 15 + l * 12).level, 0));
test('a phone held to 30 frames a second keeps its detail', () => {
  const r = run(() => 8, { least: 1000 / 30 });
  assert.ok(r.seen.filter((l) => l === 2).length > r.seen.length * 0.9);
});
test('pauses are not slow frames', () => {
  const p = pacer({ levels: 5, start: 2 });
  let now = 0;
  for (let i = 0; i < 400; i++) { now += i % 5 ? 16.7 : 400; p.frame(now); }
  assert.ok(p.level >= 2);
});
test('held at a level until let go', () => {
  const p = pacer({ levels: 5, start: 2 }); p.hold(4);
  for (let now = 1000; now < 9000; now += 50) p.frame(now);
  assert.equal(p.level, 4);
});
