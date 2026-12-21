// GPX files out and in, and the graphs' round numbers.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import * as gpx from '../src/js/core/gpx.js';
import * as axis from '../src/js/core/axis.js';

test('a route is written with its name safe and every point', () => {
  const x = gpx.route('Hut & <back>', [[170.123456789, -43.5], [170.2, -43.6]]);
  assert.match(x, /<trk><name>Hut &amp; &lt;back&gt;<\/name>/);
  assert.equal(x.match(/<trkpt /g).length, 2);
  assert.match(x, /lat="-43\.5" lon="170\.1234568"/);
  assert.match(gpx.route('', [[170, -43], [170, -44]]), /<name>Mountain route</);
});
test('waypoints keep their note and kind', () => {
  assert.match(gpx.waypoints([{ point: [170, -43], name: 'Ford', note: 'Deep\u0007', type: 'Hazard' }]), /<wpt lat="-43" lon="170"><name>Ford<\/name><desc>Deep<\/desc><type>Hazard<\/type><\/wpt>/);
});
test('file names', () => {
  assert.equal(gpx.fileName('Mueller Hut (return)'), 'Mueller-Hut-return.gpx');
  assert.equal(gpx.fileName('Tāwharanui'), 'Tāwharanui.gpx');
  assert.equal(gpx.fileName(' / '), 'route.gpx');
});
test('only places on the map are read', () => {
  assert.deepEqual(gpx.place('-43.5', '170.12345678'), [170.123457, -43.5]);
  assert.equal(gpx.place('51.5', '-0.1'), null); assert.equal(gpx.place(null, '170'), null);
});
test('thinning keeps the ends', () => {
  const p = Array.from({ length: 50001 }, (_, i) => [i, 0]), t = gpx.thin(p, 20000);
  assert.equal(t.length, 20000); assert.equal(t[0], p[0]); assert.equal(t.at(-1), p.at(-1));
});
test('axis numbers are round', () => {
  assert.deepEqual(axis.ticks(0, 3940, axis.step(3940, 4)), [0, 1000, 2000, 3000]);
  assert.equal(axis.kilometres(1500, 500), '1.5'); assert.equal(axis.kilometres(2000, 1000), '2'); assert.equal(axis.kilometres(250, 250), '0.25');
  assert.deepEqual(axis.ticks(5, 5, 1), []);
});
