// NZ Topo close in: LINZ's topographic data drawn in Topo50's colours (data/topo-map.json,
// tools/topo-map.py) instead of an enlarged picture, so its lines stay sharp and its names
// one size, with contours from LiDAR that get finer with every zoom (workers/topo-fine.js).
import { urls, FINE_TOPO } from './style.js';
import { dataUrl } from './data-url.js';
import { topoFine as worker } from './workers.js';

/** Browsers that can draw it (Safari from 16.4). */
export const supported = typeof OffscreenCanvas === 'function' && typeof DecompressionStream === 'function';

const OUT = 512; // the contour tiles' pixels
let density = 2, ids = [], loading = null, from = FINE_TOPO;

export function install({ addProtocol }, pixelRatio) {
  // Tiles at about one pixel per screen pixel; past 2.5 nobody sees the difference.
  density = Math.min(2.5, Math.max(1, pixelRatio));
  const cover = new URL(dataUrl('/data/lidar-cover.bin.gz'), location.href).href;
  addProtocol('ridgeline-topo', async (params, abort) => {
    const m = /^ridgeline-topo:\/\/(\d+)\/(\d+)\/(\d+)/.exec(params.url);
    if (!m) throw new Error('Unknown tile');
    const [z, x, y] = m.slice(1).map(Number);
    return { data: await worker.call({ type: 'draw', z, x, y, density, cover, urls: { elevation: urls.elevation } }, abort.signal) };
  });
}

const json = (path) => fetch(new URL(dataUrl(path), location.href)).then((r) => { if (!r.ok) throw new Error(`${path} ${r.status}`); return r.json(); });

/** Its layers, over the Topo50 picture (which shows until they arrive), under everything of ours. */
async function add(map) {
  const [plan, names] = await Promise.all([json('/data/topo-map.json'), json('/data/topo-names.json')]);
  if (!map.isStyleLoaded()) await new Promise((done) => map.once('styledata', done));
  map.addSprite('nzt', new URL(dataUrl('/data/topo-sprite/topographic'), location.href).href);
  const dot = new Uint8Array(16 * 16 * 4);
  for (let y = 0; y < 16; y++) for (let x = 0; x < 16; x++) dot.set([35, 34, 32, 255 * Math.min(1, Math.max(0, 5.5 - Math.hypot(x - 7.5, y - 7.5)))], (y * 16 + x) * 4);
  map.addImage('nzt-dot', { width: 16, height: 16, data: dot }, { pixelRatio: 3 });
  map.addSource('topo-map', { type: 'vector', tiles: ['bushline-vt://{z}/{x}/{y}'], minzoom: 13, maxzoom: 15, bounds: [165, -48, 179, -34] });
  map.addSource('topo-contours', { type: 'raster', tiles: ['ridgeline-topo://{z}/{x}/{y}'], tileSize: Math.round(OUT / density), minzoom: FINE_TOPO, maxzoom: 20, bounds: [165, -48, 179, -34], attribution: 'Fine contours: LINZ LiDAR' });
  map.addSource('topo-names', { type: 'geojson', maxzoom: 14, data: { type: 'FeatureCollection', features: names.map(([lon, lat, n, r, w]) => ({ type: 'Feature', properties: { n, r, w }, geometry: { type: 'Point', coordinates: [lon, lat] } })) } });
  const before = map.getStyle().layers.find((l, i, all) => i > all.findIndex((o) => o.id === 'topo50'))?.id;
  const layers = plan.layers.map((l) => (l.type === 'background' ? l : { source: 'topo-map', ...l }));
  layers.splice(plan.under, 0, { id: 'nzt-contours', type: 'raster', source: 'topo-contours', minzoom: FINE_TOPO, paint: { 'raster-fade-duration': 150 } });
  for (const l of layers) map.addLayer({ ...l, ...range(l.minzoom, l.maxzoom ?? 24) }, before);
  ids = layers.map((l) => [l.id, l.minzoom, l.maxzoom ?? 24]);
}

/** Shows or hides it. Its files (about 400 KB) are fetched the first time it is wanted. */
export async function show(map, on) {
  if (on && !loading) loading = add(map).catch((e) => { loading = null; console.warn('Fine topo:', e); });
  wanted = on;
  await loading;
  for (const [id] of ids) map.setLayoutProperty(id, 'visibility', wanted ? 'visible' : 'none');
}
let wanted = false;

/** A layer's zooms, moved along when Topo50 starts later than FINE_TOPO. */
const range = (min, max) => ({ minzoom: Math.max(min, min < FINE_TOPO ? from - 0.6 : from), maxzoom: max === FINE_TOPO ? from : max });

/** The zoom Topo50 starts at (Advanced): this never starts before it. */
export function startAt(map, zoom) {
  from = Math.max(FINE_TOPO, zoom);
  for (const [id, min, max] of ids) { const r = range(min, max); map.setLayerZoomRange(id, r.minzoom, r.maxzoom); }
}
