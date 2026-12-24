// NZ Topo close in: LINZ's topographic data drawn in Topo50's colours (data/topo-map.json,
// tools/topo-map.py) instead of an enlarged picture, so its lines stay sharp and its names
// one size, with contours from LiDAR that get finer with every zoom (workers/topo-fine.js).
import { urls, FINE_TOPO } from './style.js';
import { dataUrl } from './data-url.js';
import { topoFine as worker } from './workers.js';
import { bytes } from './vector.js';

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
    // LINZ's tile of the land, which the map draws from too, to say where there is ice.
    const up = Math.max(0, z - 15), at = { z: z - up, x: x >> up, y: y >> up };
    const land = await bytes(at.z, at.x, at.y).then((b) => ({ ...at, bytes: b }), () => null);
    return { data: await worker.call({ type: 'draw', z, x, y, land, density, cover, urls: { elevation: urls.elevation } }, abort.signal) };
  });
}

const json = (path) => fetch(new URL(dataUrl(path), location.href)).then((r) => { if (!r.ok) throw new Error(`${path} ${r.status}`); return r.json(); });

/** Topo50's own marks that LINZ's symbols lack, three pixels to one of the screen's: a spot
 * height's dot, a pylon's ring, and the stippling of scree, sand and pine forest. */
function marks() {
  const draw = (size, f) => { const g = new OffscreenCanvas(size * 3, size * 3).getContext('2d'); g.scale(3, 3); f(g); return g.getImageData(0, 0, size * 3, size * 3); };
  const disc = (g, x, y, r) => { g.beginPath(); g.arc(x, y, r, 0, 7); g.fill(); };
  // Scattered evenly but not in rows, the same every time, and clear of the pattern's edges.
  const scatter = (n, size, f) => { let a = 7; const rnd = () => (a = (a * 16807) % 2147483647) / 2147483647, step = size / n; for (let i = 0; i < n; i++) for (let j = 0; j < n; j++) f((i + 0.2 + 0.6 * rnd()) * step, (j + 0.2 + 0.6 * rnd()) * step, rnd()); };
  const ink = (g, w = 1.2) => { g.strokeStyle = g.fillStyle = '#232220'; g.lineWidth = w; };
  return {
    'nzt-square': draw(9, (g) => { ink(g); g.strokeRect(1.5, 1.5, 6, 6); }),
    'nzt-fall': draw(12, (g) => { g.strokeStyle = '#0a86c2'; g.lineWidth = 1.5; g.moveTo(5, 1); g.lineTo(3, 11); g.moveTo(9, 1); g.lineTo(7, 11); g.stroke(); }),
    'nzt-flag': draw(22, (g) => { ink(g); g.beginPath(); g.moveTo(10, 18); g.lineTo(12, 3); g.stroke(); g.beginPath(); g.moveTo(12, 3); g.lineTo(6, 5); g.lineTo(11.4, 8); g.fill(); g.beginPath(); g.ellipse(10, 18, 5, 2, 0, 0, 7); g.stroke(); }),
    'nzt-reef': draw(24, (g) => { ink(g, 0.9); g.beginPath(); for (let i = 0; i < 6; i++) { const x = i * 4, h = [9, 6, 10, 7, 9, 5][i]; g.moveTo(x, 12); g.lineTo(x + 0.6, 12 - h); g.moveTo(x + 2.2, 13 - h); g.lineTo(x + 2.4, 12); g.moveTo(x, 12); g.lineTo(x + 4, 12); } g.stroke(); }),
    'nzt-dot': draw(6, (g) => { g.fillStyle = '#232220'; disc(g, 3, 3, 2.2); }),
    'nzt-ring': draw(12, (g) => { g.fillStyle = '#eceeeb'; disc(g, 6, 6, 4.4); g.strokeStyle = '#232220'; g.lineWidth = 1.2; g.stroke(); }),
    'nzt-scree': draw(72, (g) => { g.fillStyle = g.strokeStyle = '#232220'; g.lineWidth = 0.6; scatter(12, 72, (x, y, t) => { if (t < 0.88) disc(g, x, y, 0.75); else { g.beginPath(); g.moveTo(x - 1.6, y); g.lineTo(x, y - 1.6); g.lineTo(x + 1.6, y); g.lineTo(x, y + 1.6); g.closePath(); g.stroke(); } }); }),
    'nzt-sand': draw(60, (g) => { g.fillStyle = '#232220'; scatter(9, 60, (x, y) => disc(g, x, y, 0.65)); }),
    'nzt-pine': draw(44, (g) => {
      g.strokeStyle = '#a9c873'; g.lineWidth = 1;
      for (const [x, y] of [[11, 13], [33, 35]]) { g.beginPath(); g.moveTo(x, y - 8); g.lineTo(x, y + 8); for (const [d, w] of [[-3, 3.4], [1, 5], [5, 6.4]]) { g.moveTo(x - w, y + d); g.lineTo(x, y + d - w * 0.7); g.lineTo(x + w, y + d); } g.stroke(); }
    }),
  };
}

/** Its layers, over the Topo50 picture (which shows until they arrive), under everything of ours. */
async function add(map) {
  const [plan, names] = await Promise.all([json('/data/topo-map.json'), json('/data/topo-names.json')]);
  if (!map.isStyleLoaded()) await new Promise((done) => map.once('styledata', done));
  // MapLibre asks for name@2x; Cloudflare sends addresses with an @ round in circles, so ours have a dash.
  map.setTransformRequest((url) => (url.includes('/topo-sprite/') ? { url: url.replace('@2x', '-2x') } : undefined));
  map.addSprite('nzt', new URL(dataUrl('/data/topo-sprite/topographic'), location.href).href);
  for (const [id, image] of Object.entries(marks())) map.addImage(id, image, { pixelRatio: 3 });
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
