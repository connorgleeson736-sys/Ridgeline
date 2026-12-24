import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { gunzipSync } from 'node:zlib';
import { blur, stepAt, settle, shading, trace, Cover, corners } from '../src/js/core/contours.js';

const N = 80;
const grid = (f) => Float32Array.from({ length: N * N }, (_, i) => f(i % N, Math.floor(i / N)));

test('a slope is cut at every level, where its height is that level', () => {
  const lines = trace(grid((x) => 100.3 + x), N, N, 10);
  assert.deepEqual(lines.map((l) => l.level).sort((a, b) => a - b), [110, 120, 130, 140, 150, 160, 170]);
  for (const l of lines) for (let i = 0; i < l.points.length; i += 2) assert.ok(Math.abs(100.3 + l.points[i] - l.level) < 0.06);
  assert.equal(lines.find((l) => l.level === 120).step, 20);
  assert.equal(lines.find((l) => l.level === 110).step, 10);
});

test('a hill gives one closed ring a level', () => {
  const lines = trace(grid((x, y) => 90 - Math.hypot(x - 40, y - 40) * 2), N, N, 20).filter((l) => l.level >= 40);
  assert.deepEqual(lines.map((l) => [l.level, l.closed]).sort((a, b) => a[0] - b[0]), [[40, true], [60, true], [80, true]]);
});

test('a lake lying exactly on a level is not scribbled over, nor is the sea contoured', () => {
  assert.equal(trace(grid(() => 100), N, N, 1).length, 0);
  assert.equal(trace(grid((x) => (x < 40 ? 0 : -3)), N, N, 1).length, 0);
});

test('neighbouring tiles cut the same line where they share ground', () => {
  const f = (x, y) => 200 + 30 * Math.sin(x / 9) + 20 * Math.cos(y / 11), cross = (g, col) => {
    const at = [];
    for (const l of trace(g, N, N, 5)) for (let i = 0; i < l.points.length; i += 2) if (l.points[i] === col) at.push(`${l.level}:${l.points[i + 1].toFixed(3)}`);
    return at.sort();
  };
  const left = cross(grid(f), 60), right = cross(grid((x, y) => f(x + 50, y)), 10);
  assert.ok(left.length > 3);
  assert.deepEqual(left, right);
});

test('no line stops on the way: each closes, or runs to the edge', () => {
  const hill = grid((x, y) => 300 + 60 * Math.sin(x / 9) * Math.cos(y / 11) + (x > 40 ? (x - 40) * 6 : 0));
  assert.deepEqual([14, 15, 16, 17, 18].map(stepAt), [20, 10, 5, 2, 1]);
  for (const zoom of [14, 15, 16, 17]) for (const l of trace(hill, N, N, stepAt(zoom))) {
    const p = l.points, edge = (i) => [0, N - 1].includes(p[i]) || [0, N - 1].includes(p[i + 1]);
    assert.ok(l.closed || edge(0) && edge(p.length - 2));
  }
});

test('smoothing keeps an even slope, and takes noise off flat ground', () => {
  const s = settle(grid((x) => 50 + x * 0.5), N, N, 1);
  assert.ok(Math.abs(s[40 * N + 40] - 70) < 0.01);
  const flat = settle(grid((x, y) => 50 + ((x * 7 + y * 13) % 5) * 0.1), N, N, 1);
  assert.ok(Math.abs(flat[40 * N + 40] - blur(flat, N, N, 6)[40 * N + 40]) < 0.03);
});

test('shading: lit from the north-west, flat ground and sea clear', () => {
  const px = (f) => shading(grid(f), N, N, 1, 1).slice((40 * N + 40) * 4, (40 * N + 40) * 4 + 4);
  assert.equal(px(() => 50)[3], 0);
  assert.equal(px(() => 0)[3], 0);
  const lit = px((x, y) => 50 + (x + y) * 0.3), dark = px((x, y) => 150 - (x + y) * 0.3);
  assert.ok(lit[0] === 255 && lit[3] > 0 && dark[0] < 100 && dark[3] > 0);
});

const cover = new Cover(new Uint8Array(gunzipSync(readFileSync(new URL('../data/lidar-cover.bin.gz', import.meta.url)))).buffer);
const tile = (lat, lon, z = 17) => [Math.floor((lon + 180) / 360 * 2 ** z), Math.floor((1 - Math.asinh(Math.tan(lat * Math.PI / 180)) / Math.PI) / 2 * 2 ** z)];
test("LiDAR cover: Red Crater and Mueller Hut have it, Roys Peak and the sea do not", () => {
  assert.ok(cover.has(...tile(-39.1345, 175.6523)));
  assert.ok(cover.has(...tile(-43.721, 170.064)));
  assert.ok(!cover.has(...tile(-44.6897, 169.0447)));
  assert.ok(!cover.has(...tile(-40, 172)));
  const [x, y] = tile(-39.1345, 175.6523, 15);
  assert.equal(cover.within(15, x, y).cells.length, 16);
  const deep = tile(-39.1345, 175.6523, 19);
  assert.deepEqual(cover.within(19, ...deep), { across: 1, cells: [[0, 0]] });
});

test('the drawn map: its parts are there and in order', () => {
  const map = JSON.parse(readFileSync(new URL('../data/topo-map.json', import.meta.url))), sprite = JSON.parse(readFileSync(new URL('../data/topo-sprite/topographic.json', import.meta.url)));
  const ids = map.layers.map((l) => l.id);
  assert.equal(new Set(ids).size, ids.length);
  assert.ok(ids.indexOf('nzt-Coastline2') < map.under && ids.indexOf('nzt-Vegetation-Native') < map.under);
  for (const id of ['nzt-Transport-FootTracks', 'nzt-Water-Lake', 'nzt-Poi-Hut-Label', 'nzt-heights', 'nzt-names-hills-placed']) assert.ok(ids.indexOf(id) >= map.under, id);
  for (const l of map.layers) for (const v of [l.layout?.['icon-image'], l.paint?.['fill-pattern'], l.paint?.['line-pattern']]) {
    if (typeof v === 'string' && v.startsWith('nzt:') && !v.includes('{')) assert.ok(sprite[v.slice(4)], `${l.id}: ${v}`);
  }
  const names = JSON.parse(readFileSync(new URL('../data/topo-names.json', import.meta.url)));
  for (const n of ['Red Crater', 'South Crater', 'Mt Ollivier']) assert.ok(names.some((r) => r[2].replace('\n', ' ') === n), n);
  // Where the print has it: by the tarns, not over them.
  assert.ok(names.some((r) => r[2] === 'Sealy\nTarns' && r[4] === 'right'));
});

test('corners: straight pieces, close to the line, meeting at a tile edge', () => {
  const p = []; for (let i = 0; i <= 200; i++) p.push(i, 50 + 20 * Math.sin(i / 12));
  const left = corners(Float32Array.from(p.slice(0, 260)), 1, -50, 100), right = corners(Float32Array.from(p.slice(140)), 1, 100, 250);
  assert.ok(left.length < 60 && left.length > 8);
  const at = (q) => { for (let i = 0; i < q.length; i += 2) if (q[i] === 100) return q[i + 1]; return NaN; };
  assert.ok(Math.abs(at(left) - at(right)) < 1e-4);
  for (let i = 0; i < p.length; i += 2) {
    if (p[i] > 100) break;
    let near = 99;
    for (let k = 2; k < left.length; k += 2) { const [a, b, c, d] = left.slice(k - 2, k + 2), t = Math.max(0, Math.min(1, ((p[i] - a) * (c - a) + (p[i + 1] - b) * (d - b)) / ((c - a) ** 2 + (d - b) ** 2))); near = Math.min(near, Math.hypot(a + t * (c - a) - p[i], b + t * (d - b) - p[i + 1])); }
    assert.ok(near <= 1.001);
  }
});
