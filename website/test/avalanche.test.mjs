import { test } from 'node:test';
import assert from 'node:assert/strict';
import { nzTime, parseRegions, parseForecasts, contains, bandLabel, bandAt, current } from '../src/js/map/avalanche.js';

test('advisory times are New Zealand time', () => {
  assert.equal(new Date(nzTime('2026-12-01 15:00:51')).toISOString(), '2026-12-01T02:00:51.000Z'); // NZDT +13
  assert.equal(new Date(nzTime('2026-07-01 09:00:00')).toISOString(), '2026-06-30T21:00:00.000Z'); // NZST +12
  assert.equal(nzTime('nonsense'), 0);
});

test('regions, forecasts, bands', () => {
  const square = [[[170, -44], [171, -44], [171, -43], [170, -43], [170, -44]]];
  const regions = parseRegions({ regions: [{ id: 3, title: 'Aoraki', urlSegment: 'aoraki', geometry: JSON.stringify({ layers: [{ geometry: { type: 'Polygon', coordinates: square } }] }) }, { id: 4, title: 'None', geometry: null }] });
  assert.equal(regions.length, 1);
  assert.ok(contains(regions[0], [170.5, -43.5]));
  assert.ok(!contains(regions[0], [172, -43.5]));
  const now = new Date();
  const stamp = new Intl.DateTimeFormat('sv-SE', { timeZone: 'Pacific/Auckland', dateStyle: 'short', timeStyle: 'medium' }).format(now);
  const f = parseForecasts({ forecasts: [{ regionId: 3, lastEdited: stamp, altitudeDanger: [{ rating: 3, altitudeFrom: 2000 }, { rating: 2, altitudeFrom: 1500, altitudeTo: 2000 }, { rating: -3, altitudeFrom: 1500 }], avalancheDangers: [{ description: '<p>Wind slab&nbsp;on lee slopes</p>' }] }] }).get(3);
  assert.equal(f.rating, 3);
  assert.ok(current(f));
  assert.equal(f.bands[2].rating, 0);
  assert.equal(f.dangers[0], 'Wind slab on lee slopes');
  assert.deepEqual(f.bands.map(bandLabel), ['Above 2,000 m', '1,500–2,000 m', 'Below 1,500 m']);
  assert.equal(bandAt(f, 2100), 0); assert.equal(bandAt(f, 1600), 1); assert.equal(bandAt(f, 900), 2);
});
