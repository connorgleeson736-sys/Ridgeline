import test from 'node:test';
import assert from 'node:assert/strict';
import { runs, pieces, classOf, shares, FROM, COLOURS, NAMES } from '../src/js/core/steepness.js';
import { length } from '../src/js/core/geo.js';

/** Samples every 20 m along legs of [metres, grade in per cent]. */
const climb = (...legs) => { const out = [{ d: 0, h: 500 }]; for (const [m, g] of legs) for (let i = 0; i < m / 20; i++) { const p = out[out.length - 1]; out.push({ d: p.d + 20, h: p.h + 0.2 * g }); } return out; };

test('grades class the same up and down', () => {
  assert.deepEqual([0, 9.9, 10, -10, 24.9, 25, -60].map(classOf), [0, 0, 1, 1, 1, 2, 2]);
  assert.equal(FROM.length, COLOURS.length); assert.equal(NAMES.length, 3);
});
test('a flat, a moderate and a steep leg, then steeply down', () => {
  const r = runs(climb([1000, 0], [1000, 15], [1000, 40], [1000, -40]));
  assert.deepEqual(r.map((x) => x.k).filter((k, i, a) => k !== a[i - 1]).slice(0, 3), [0, 1, 2]);
  assert.equal(r[0].from, 0); assert.equal(r[r.length - 1].to, 4000);
  for (let i = 1; i < r.length; i++) assert.equal(r[i].from, r[i - 1].to);
  assert.ok(Math.abs(r[0].to - 1000) <= 120); assert.ok(shares(r)[2] > 1750);
});
test('a few metres of noise leaves a flat track flat', () => {
  const s = climb([4000, 0]).map((x, i) => ({ ...x, h: x.h + (i % 3 - 1) * 4 }));
  assert.deepEqual(runs(s), [{ from: 0, to: 4000, k: 0 }]);
});
test('missing heights leave a gap', () => {
  const s = climb([2000, 0]); for (const x of s) if (x.d > 800 && x.d < 1200) x.h = null;
  assert.deepEqual(runs(s), [{ from: 0, to: 800, k: 0 }, { from: 1200, to: 2000, k: 0 }]);
  assert.deepEqual(runs([]), []); assert.deepEqual(runs([{ d: 0, h: null }]), []);
});
test('the pieces are the line itself, end to end, with its bends', () => {
  const line = [[170, -44], [170.01, -44], [170.01, -44.005], [170.03, -44.01]], total = length(line);
  const list = [{ from: 0, to: 300, k: 0 }, { from: 300, to: 1200, k: 2 }, { from: 1200, to: total, k: 1 }];
  const p = pieces(line, list);
  assert.deepEqual(p.map((x) => x.k), [0, 2, 1]);
  assert.ok(Math.abs(p.reduce((n, x) => n + length(x.line), 0) - total) < 0.5);
  for (let i = 1; i < p.length; i++) assert.deepEqual(p[i].line[0], p[i - 1].line.at(-1));
  assert.deepEqual(p[1].line[1], line[1]); assert.deepEqual(p.at(-1).line.at(-1), line.at(-1));
  const part = pieces(line, list, [200, 1300]);
  assert.ok(Math.abs(part.reduce((n, x) => n + length(x.line), 0) - 1100) < 0.5);
});
