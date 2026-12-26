// How finely the ground's pictures are drawn (map/drape.js).
import test from 'node:test';
import assert from 'node:assert/strict';
import { size } from '../src/js/map/drape.js';

test('as fine as the screen, a phone looking straight down', () => {
  assert.equal(size({ zoom: 15, ratio: 3, tiles: 4, budget: 180e6 }), 1536);
  assert.equal(size({ zoom: 15.4, ratio: 3, tiles: 4, budget: 180e6 }), 2048);
});
test('within its memory where a tilted view needs many pieces', () => {
  for (const tiles of [1, 4, 8, 13, 20]) {
    const s = size({ zoom: 15.9, ratio: 3, tiles, budget: 180e6 });
    assert.ok(s === 1024 || s * s * 4 * 4 / 3 * tiles <= 180e6, `${tiles}: ${s}`);
  }
  assert.equal(size({ zoom: 15.9, ratio: 3, tiles: 13, budget: 180e6 }), 1536);
});
test('never coarser than MapLibre draws it', () => {
  assert.equal(size({ zoom: 12, ratio: 1, tiles: 60, budget: 180e6 }), 1024);
});
