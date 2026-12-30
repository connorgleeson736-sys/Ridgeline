// Which tree grows where (core/species.js), at places whose forest is well known.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { use, mix, pick } from '../src/js/core/species.js';
use(JSON.parse(readFileSync(new URL('../src/img/trees/forest.json', import.meta.url))));
const random = (k = 1) => () => { k = (k * 16807) % 2147483647; return k / 2147483647; };
const stand = (lon, lat, altitude, more = {}) => { const r = random(), n = new Array(9).fill(0), m = mix(lon, lat); for (let i = 0; i < 8000; i++) n[pick(m, { height: 4 + r() * 24, altitude, slope: 0.4, point: r(), ratio: 0.12 + r() * 0.2, lat, random: r, ...more })]++; return n.map((v) => v / 8000); };
const beech = (n) => n[0] + n[1] + n[2] + n[7];
test('beech on the Kepler and at Arthur’s Pass, none in the West Coast gap or on Stewart Island', () => {
  assert.ok(beech(stand(167.655, -45.4085, 300)) > 0.8);
  assert.ok(stand(171.56, -42.93, 850)[2] > 0.6);
  for (const [lon, lat] of [[170.18, -43.42], [168.1, -46.9]]) { const n = stand(lon, lat, 150); assert.ok(beech(n) < 0.05 && n[3] > 0.1 && n[4] > 0.3, n.map((v) => v.toFixed(2)).join(' ')); }
});
test('pine only in plantations; ferns low down', () => {
  assert.equal(stand(176.5, -38.5, 500)[8], 1);
  assert.equal(stand(174.52, -36.95, 250)[8], 0);
  assert.equal(stand(174.52, -36.95, 250, { height: 25 })[5], 0);
  assert.ok(stand(174.52, -36.95, 250, { height: 6, gully: 1 })[5] > 0.15);
});
test('the photo tells dead trees, and leans the rest', () => {
  const at = (o) => stand(170.18, -43.42, 150, { height: 20, ...o });
  assert.equal(at({ pale: 1, bronze: 0, fresh: 0 })[7], 1);
  assert.equal(at({ pale: 0, bronze: 0, fresh: 0 })[7], 0);
  assert.ok(at({ pale: 0, bronze: 1, fresh: 0 })[3] > at({ pale: 0, bronze: 0, fresh: 1 })[3] * 2);
});
