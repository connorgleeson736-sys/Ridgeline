import test from 'node:test';
import assert from 'node:assert/strict';
import { nztm, topo50, nztmText, latLonText } from '../src/js/map/grid.js';

test('NZTM and Topo50 for Wellington, as the app gives them', () => {
  const p = [174.7762, -41.2865];
  const g = nztm(p);
  assert.ok(Math.abs(g.e - 1748735.6) < 1 && Math.abs(g.n - 5427916.5) < 1);
  assert.equal(topo50(p), 'BQ31 487 279');
  assert.equal(nztmText(p), '1748 735 E  5427 916 N');
  assert.equal(latLonText(p), '-41.28650, 174.77620');
});
test('Topo50 is null outside the series', () => assert.equal(topo50([150, -30]), null));
