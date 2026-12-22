// The flyover's Cinematic light: where the sun is, and which heights are fetched for it.
import test from 'node:test';
import assert from 'node:assert/strict';
import { cover, half, lightAt } from '../src/js/core/light.js';

const bearing = ([x, , z]) => (Math.atan2(x, -z) * 180) / Math.PI, height = ([, y]) => (Math.asin(y) * 180) / Math.PI;
test('by day the sun goes from east by way of north to west, highest half way', () => {
  const [a, b, c] = [0, 0.5, 1].map((u) => lightAt(u).dir);
  assert.ok(bearing(a) > 60 && Math.abs(bearing(b)) < 1 && bearing(c) < -60);
  assert.ok(height(b) > height(a) + 15 && Math.abs(height(a) - height(c)) < 0.01);
});
test('at sunset the sun stays in the west and only goes down', () => {
  let last = 90;
  for (let u = 0; u <= 1; u += 0.1) { const d = lightAt(u, 'sunset').dir; assert.ok(bearing(d) < -45); assert.ok(height(d) < last && height(d) > 5); last = height(d); }
});
test('heights cover the route and its surroundings within the limit', () => {
  for (const box of [[[168.67, -44.42], [168.73, -44.38]], [[167.5, -45.5], [170.5, -43.2]], [[172.6, -46.6], [178.5, -34.4]]]) {
    const c = cover(box, 7, -44, 64, 14), n = 2 ** c.z, x = (lon) => ((lon + 180) / 360) * n;
    assert.ok(c.nx * c.ny <= 64 && c.nx <= 16 && c.ny <= 16);
    assert.ok(x(box[0][0]) > c.x && x(box[1][0]) < c.x + c.nx);
  }
});
test('heights as half floats', () => {
  assert.equal(half(0), 0); assert.equal(half(-3), 0); assert.equal(half(1), 0x3c00); assert.equal(half(2048), 0x6800); assert.equal(half(3000), 0x69dc);
});
