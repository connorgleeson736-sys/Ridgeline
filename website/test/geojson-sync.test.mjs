import test from 'node:test';
import assert from 'node:assert/strict';
import { syncer, sameFeature } from '../src/js/map/geojson-sync.js';

// A stand-in for a MapLibre GeoJSON source: applies setData and updateData
// (remove before add, as MapLibre does) to the features it holds.
function fakeSource() {
  const held = new Map(), calls = { setData: 0, updateData: 0, sent: 0 };
  return {
    held, calls,
    setData(d) { calls.setData++; calls.sent += d.features.length; held.clear(); for (const f of d.features) held.set(f.id, f); },
    updateData({ remove = [], add = [] }) { calls.updateData++; calls.sent += add.length; for (const id of remove) held.delete(id); for (const f of add) held.set(f.id, f); },
  };
}

test('incremental source updates always end equal to the latest features', () => {
  let source = fakeSource();
  const map = { getSource: () => source };
  const sync = syncer(map, 'x', sameFeature);
  const geometries = Array.from({ length: 40 }, (_, i) => ({ type: 'LineString', coordinates: [[i, 0], [i, 1]] }));
  let seed = 7;
  const random = () => ((seed = (seed * 1103515245 + 12345) % 2 ** 31) / 2 ** 31);
  for (let round = 0; round < 300; round++) {
    if (round === 150) source = fakeSource(); // a style reload: a new, empty source
    const features = [];
    for (let i = 0; i < 40; i++) {
      if (random() < 0.4) continue;
      features.push({ type: 'Feature', id: i % 3 ? `w${i}` : i, properties: { name: `n${i}`, large: random() < 0.1 }, geometry: random() < 0.1 ? { type: 'LineString', coordinates: [[i, 0], [i, 2]] } : geometries[i] });
    }
    sync(features);
    assert.deepEqual([...source.held.keys()].sort(), features.map((f) => f.id).sort());
    for (const f of features) assert.ok(sameFeature(source.held.get(f.id), f));
  }
  assert.equal(source.calls.setData, 1, 'one full send per source');
});

test('nothing is sent when nothing changed', () => {
  const source = fakeSource(), map = { getSource: () => source }, sync = syncer(map, 'x', sameFeature);
  const g = { type: 'Point', coordinates: [1, 2] };
  sync([{ type: 'Feature', id: 1, properties: { a: 1 }, geometry: g }]);
  sync([{ type: 'Feature', id: 1, properties: { a: 1 }, geometry: { type: 'Point', coordinates: [1, 2] } }]);
  assert.deepEqual(source.calls, { setData: 1, updateData: 0, sent: 1 });
});
