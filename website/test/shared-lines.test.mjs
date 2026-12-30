import test from 'node:test';
import assert from 'node:assert/strict';
import { drawnOnce, drawer } from '../src/js/core/shared-lines.js';
import { length } from '../src/js/core/geo.js';

// A path east at 44° S: n points 100 m apart, [m] metres north of it.
const east = (from, to, m = 0) => Array.from({ length: to - from + 1 }, (_, i) => [170 + (from + i) * 0.001249, -44 + m / 111195]);
const walk = (guid, ...paths) => ({ guid, meters: paths.reduce((s, p) => s + length(p), 0), paths });
const total = (paths) => paths.reduce((s, p) => s + length(p), 0);

test('a section of a longer walk is drawn once', () => {
  const out = drawnOnce([walk('section', east(20, 50, 8)), walk('great', east(0, 100))]);
  assert.equal(out.get('section').length, 0);
  assert.equal(out.get('great')[0].length, 101);
});
test('a walk leaving a shared path keeps its own part, joined to it', () => {
  const branch = [...east(0, 30, 5), ...Array.from({ length: 30 }, (_, i) => [170 + 30 * 0.001249, -44 + ((i + 1) * 100) / 111195])];
  const out = drawnOnce([walk('long', east(0, 100)), walk('branch', branch)]);
  const own = total(out.get('branch'));
  assert.equal(out.get('branch').length, 1);
  assert.ok(own > 2900 && own < 3060, `${own} m`);
  assert.ok(Math.abs(out.get('branch')[0][0][1] + 44) * 111195 < 60, 'starts beside the shared path');
});
test('crossing walks and separate ones are untouched', () => {
  const across = [[170.05, -44.02], [170.05, -43.98]], away = east(0, 40, 300);
  const out = drawnOnce([walk('a', east(0, 100)), walk('b', across), walk('c', away)]);
  assert.equal(out.get('b')[0], across);
  assert.equal(out.get('c')[0], away);
});
test('two paths of one walk over each other are drawn once', () => {
  const out = drawnOnce([walk('a', east(0, 50), east(10, 40, 6))]);
  assert.equal(out.get('a').length, 1);
});
test('walks arriving later leave those drawn alone; one that goes gives its path back', () => {
  const draw = drawer(), section = walk('section', east(20, 50)), great = walk('great', east(0, 100));
  const first = draw([section]).get('section');
  const both = draw([section, great]);
  assert.equal(both.get('section'), first);
  assert.equal(both.get('great').length, 2);
  assert.equal(draw([great]).get('great')[0].length, 101);
});
