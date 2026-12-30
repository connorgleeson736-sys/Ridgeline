import test from 'node:test';
import assert from 'node:assert/strict';
import { parse, nameAt } from '../src/js/core/printed-names.js';

const W = 2 ** 23, names = parse('1000\t2000\t100\t20\t0\t1070\t2000\tMueller Hut\n1000\t2100\t100\t20\t-45\t1020\t2120\nbroken\n');
const at = (x, y, zoom = 14) => nameAt(names, [(x / W) * 360 - 180, (Math.atan(Math.sinh(Math.PI * (1 - (2 * y) / W))) * 180) / Math.PI], zoom);

test('a printed name is tapped on its box, and opens what it names', () => {
  assert.equal(at(1045, 2008).hut, 'Mueller Hut'); assert.equal(at(1055, 2000).hut, 'Mueller Hut');
  assert.equal(at(1060, 2000), null); assert.equal(at(1000, 2030), null);
  assert.ok(Math.abs(at(1000, 2000).at[0] - ((1070 / W) * 360 - 180)) < 1e-9);
});
test('a sloping word follows its slope; a track has no hut', () => {
  assert.equal(at(1032, 2068).hut, null); assert.equal(at(1032, 2132), null);
});
test('a finger reaches further on the ground from further out', () => {
  assert.equal(at(1070, 2000), null); assert.ok(at(1070, 2000, 12));
});
