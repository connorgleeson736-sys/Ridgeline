import test from 'node:test';
import assert from 'node:assert/strict';
import { grades, runs, pieces, colour, LEVELS, FULL } from '../src/js/core/steepness.js';
import { length } from '../src/js/core/geo.js';

/** Samples every 20 m along legs of [metres, grade in per cent]. */
const climb = (...legs) => { const out = [{ d: 0, h: 500 }]; for (const [m, g] of legs) for (let i = 0; i < m / 20; i++) { const p = out[out.length - 1]; out.push({ d: p.d + 20, h: p.h + 0.2 * g }); } return out; };

const lv = (g) => Math.min(LEVELS - 1, Math.floor((g / FULL) * LEVELS));
const contiguous = (r) => { for (let i = 1; i < r.length; i++) assert.equal(r[i].from, r[i - 1].to); };

test('green at 0%, then yellow and orange, red from 30%, the same up and down', () => {
  assert.equal(colour(0), 'rgb(64,214,84)'); assert.equal(colour(10), 'rgb(255,220,50)'); assert.equal(colour(20), 'rgb(255,138,20)');
  assert.equal(colour(30), 'rgb(220,30,30)'); assert.equal(colour(80), colour(30)); assert.equal(colour(-12), colour(12));
});
test('a steady climb has one colour', () => {
  const r = runs(grades(climb([3000, 20.1])));
  assert.deepEqual(r, [{ from: 0, to: 3000, k: lv(20.1) }]);
});
test('from flat to steep the colour moves one shade at a time', () => {
  const r = runs(grades(climb([1000, 0.1], [1000, 40], [1000, -40])));
  assert.equal(r[0].from, 0); assert.equal(r.at(-1).to, 3000); contiguous(r);
  for (let i = 1; i < r.length; i++) assert.ok(Math.abs(r[i].k - r[i - 1].k) <= 1, `${r[i - 1].k} to ${r[i].k}`);
  assert.equal(r[0].k, 0); assert.equal(r.find((x) => x.from <= 1500 && x.to > 1500).k, LEVELS - 1);
});
test('a few metres of noise leaves a flat track green', () => {
  const s = climb([4000, 0]).map((x, i) => ({ ...x, h: x.h + (i % 3 - 1) * 4 }));
  assert.ok(Math.max(...grades(s).flat().slice(5, -5).map((x) => Math.abs(x.g))) < 3);
});
test('missing heights leave a gap', () => {
  const s = climb([2000, 0]); for (const x of s) if (x.d > 800 && x.d < 1200) x.h = null;
  assert.deepEqual(runs(grades(s)), [{ from: 0, to: 800, k: 0 }, { from: 1200, to: 2000, k: 0 }]);
  assert.deepEqual(grades([]), []); assert.deepEqual(grades([{ d: 0, h: null }]), []);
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
