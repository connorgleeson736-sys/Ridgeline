// Finding trees in a height map (core/canopy.js): the sums behind the export's 3D trees.
import test from 'node:test';
import assert from 'node:assert/strict';
import { treetops, crowns as outline, fill, crown, corridor } from '../src/js/core/canopy.js';
import { mercX, mercY } from '../src/js/core/light.js';

const W = 60, PAD = 5, CELL = 1.7;
const crowns = (list) => { const c = new Float32Array(W * W); for (let y = 0; y < W; y++) for (let x = 0; x < W; x++) for (const [cx, cy, h, r] of list) { const d = Math.hypot(x - cx, y - cy); if (d < r) c[y * W + x] = Math.max(c[y * W + x], h * (1 - 0.5 * (d / r) ** 2)); } return c; };
test('one tree for each crown, where it stands and as tall', () => {
  const list = [[15, 15, 20, 5], [32, 18, 12, 4], [40, 42, 28, 6]], found = treetops(crowns(list), W, W, CELL, PAD);
  assert.equal(found.length, 9);
  for (const [cx, cy, h] of list) assert.ok([0, 3, 6].some((i) => Math.hypot(found[i] + PAD - 0.5 - cx, found[i + 1] + PAD - 0.5 - cy) < 0.8 && Math.abs(found[i + 2] - h) < 0.5), `${cx},${cy}`);
});
test('no trees on open ground, and none counted twice in the border', () => {
  assert.deepEqual(treetops(new Float32Array(W * W), W, W, CELL, PAD), []);
  assert.deepEqual(treetops(crowns([[2, 30, 20, 2]]), W, W, CELL, PAD), []);
});
test('an even canopy is filled, open ground is not', () => {
  const c = new Float32Array(W * W); for (let y = 0; y < W; y++) for (let x = 0; x < 30; x++) c[y * W + x] = 18;
  let k = 1; const random = () => { k = (k * 16807) % 2147483647; return k / 2147483647; };
  const found = fill(c, W, W, CELL, PAD, [], random), r = (crown(18) / CELL) * 1.2 + 1;
  let bare = 0;
  for (let y = 5; y < 45; y++) for (let x = 5; x < 20; x++) { let near = false; for (let i = 0; i < found.length; i += 3) if (Math.hypot(found[i] - x, found[i + 1] - y) < r) near = true; if (!near) bare++; }
  assert.equal(bare, 0);
  const each = (30 - PAD) * 50 * CELL ** 2 / (found.length / 3);
  assert.ok(each > 25 && each < 65, `one tree to ${each.toFixed()} m²`);
  for (let i = 0; i < found.length; i += 3) assert.ok(found[i] <= 26, `tree on open ground at ${found[i]}`);
  // A crown already there needs none of its own.
  assert.ok(fill(c, W, W, CELL, PAD, [12, 25, 18, 200], random).length === 0);
});
test('tiles along a route: nearest first, none beyond the reach', () => {
  const tiles = corridor([[167.66, -45.40], [167.70, -45.42]], 1.5, 15, mercX, mercY);
  assert.ok(tiles.length > 20 && tiles.length < 90, String(tiles.length));
  for (let i = 1; i < tiles.length; i++) assert.ok(tiles[i].d >= tiles[i - 1].d);
});
test('each crown is outlined: its width, its stretch and where it meets the next', () => {
  // One round tree, one twice as long as wide lying 30 degrees off east, and two touching.
  const c = new Float32Array(W * W), dome = (cx, cy, h, a, b, t) => { for (let y = 0; y < W; y++) for (let x = 0; x < W; x++) { const u = Math.cos(t) * (x - cx) + Math.sin(t) * (y - cy), v = -Math.sin(t) * (x - cx) + Math.cos(t) * (y - cy), d = (u / a) ** 2 + (v / b) ** 2; if (d < 1) c[y * W + x] = Math.max(c[y * W + x], h * (1 - 0.3 * d)); } };
  dome(14, 14, 24, 3, 3, 0); dome(38, 14, 30, 4.4, 2.8, Math.PI / 6); dome(20, 40, 24, 3, 3, 0); dome(24, 40, 24, 3, 3, 0);
  const tops = [14, 14, 24, 38, 14, 30, 20, 40, 24, 24, 40, 24].map((v, i) => (i % 3 === 2 ? v : v - PAD + 0.5)), { each, taken } = outline(c, W, W, CELL, PAD, tops);
  assert.ok(Math.abs(each[2] - 3) < 0.4 && Math.abs(each[3] - 3) < 0.4, `round: ${each[2]} ${each[3]}`);
  assert.ok(each[9] / each[10] > 1.3 && Math.abs(each[11] - Math.PI / 6) < 0.15, `long: ${each[9]} ${each[10]} turned ${each[11]}`);
  assert.ok(each[21] - each[14] > tops[9] - tops[6], 'touching crowns stand further apart than their tops');
  assert.equal(taken[0], 0); assert.equal(taken[14 * W + 14], 1);
});
