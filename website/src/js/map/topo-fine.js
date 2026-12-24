// NZ Topo close in: LINZ's topographic data drawn in Topo50's colours (data/topo-map.json,
// tools/topo-map.py) instead of an enlarged picture, so its lines stay sharp and its names
// one size, with contours from LiDAR that get finer with every zoom (workers/topo-fine.js).
import { urls, FINE_TOPO } from './style.js';
import { dataUrl } from './data-url.js';
import { topoFine as worker } from './workers.js';
import { held } from './vector.js';
import { marks } from './topo-marks.js';
import { lonToX, latToY } from '../core/geo.js';

/** Browsers that can draw it (Safari from 16.4). */
export const supported = typeof OffscreenCanvas === 'function' && typeof DecompressionStream === 'function';

const OUT = 512; // the contour tiles' pixels
const AHEAD = FINE_TOPO - 0.4; // the contours are drawn, unseen, from here, to be there at the change
const shownFrom = () => ['step', ['zoom'], 0, from, 1];
let density = 2, ids = [], loading = null, from = FINE_TOPO, common = null;

/** The contour tiles in view, nearest the middle first. */
function inView({ center: [lon, lat], zoom }) {
  const z = Math.round(zoom + Math.log2(density)), n = 2 ** z, x = lonToX(lon) * n, y = latToY(lat) * n;
  const k = n / (512 * 2 ** zoom) / 2, w = innerWidth * k, h = innerHeight * k, out = [];
  for (let v = Math.floor(y - h); v <= y + h; v++) for (let u = Math.floor(x - w); u <= x + w; u++) out.push({ z, x: u, y: v, d: Math.hypot(u + 0.5 - x, v + 0.5 - y) });
  return out.sort((a, b) => a.d - b.d).slice(0, 40);
}

/** `view` ({ center, zoom }), if the map opens on NZ Topo: its files, threads and the contours
 * in view then start now, while the map itself does, and its contours are drawn (`early`). */
export function install({ addProtocol }, pixelRatio, view) {
  // Tiles at about one pixel per screen pixel; past 2.5 nobody sees the difference.
  density = Math.min(2.5, Math.max(1, pixelRatio));
  common = { density, cover: new URL(dataUrl('/data/lidar-cover.bin.gz'), location.href).href, urls: { elevation: urls.elevation } };
  if (view?.zoom >= AHEAD - 0.6) { files().catch(() => {}); worker.post({ type: 'warm', ...common }); }
  if (view?.zoom >= AHEAD) {
    const all = inView(view);
    for (const { z, x, y } of all) heights(z, x, y);
    for (const { z, x, y } of all) { const p = draw(z, x, y); p.catch(() => {}); early.set(`${z}/${x}/${y}`, p); }
    // Any the map never asks for (it opened elsewhere).
    setTimeout(() => { for (const p of early.values()) p.then((image) => image?.close(), () => {}); early.clear(); }, 15_000);
  }
  addProtocol('ridgeline-topo', async (params, abort) => {
    const m = /^ridgeline-topo:\/\/(\d+)\/(\d+)\/(\d+)/.exec(params.url);
    if (!m) throw new Error('Unknown tile');
    const [z, x, y] = m.slice(1).map(Number);
    const k = `${z}/${x}/${y}`, ready = early.get(k);
    if (ready) { early.delete(k); const image = await ready.catch(() => null); if (image) return { data: image }; }
    // Its heights first: they are the slow part, and need not wait for the land.
    heights(z, x, y, abort.signal);
    return { data: await draw(z, x, y, abort.signal) };
  });
}

const heights = (z, x, y, signal) => worker.call({ type: 'heights', z, x, y, ...common }, signal).catch(() => {});
const early = new Map();
/** One contour tile, with LINZ's tile of the land, which the map draws from too, to say where there is ice. */
async function draw(z, x, y, signal) {
  const up = z - Math.min(15, Math.max(14, Math.floor(z - Math.log2(density) + 0.01))), at = { z: z - up, x: x >> up, y: y >> up };
  const land = await held(at.z, at.x, at.y).then((b) => ({ ...at, bytes: b }), () => null);
  return worker.call({ type: 'draw', z, x, y, land, ...common }, signal);
}
const json = (path) => fetch(new URL(dataUrl(path), location.href)).then((r) => { if (!r.ok) throw new Error(`${path} ${r.status}`); return r.json(); });

let fetched = null;
const files = () => (fetched ||= Promise.all([json('/data/topo-map.json'), json('/data/topo-names.json')]).catch((e) => { fetched = null; throw e; }));

/** Its layers, under the Topo50 picture (`uncover`) and everything of ours. The map's style is loaded. */
async function add(map) {
  worker.post({ type: 'warm', ...common });
  const [plan, names] = await files();
  // MapLibre asks for name@2x; Cloudflare sends addresses with an @ round in circles, so ours have a dash.
  map.setTransformRequest((url) => (url.includes('/topo-sprite/') ? { url: url.replace('@2x', '-2x') } : undefined));
  map.addSprite('nzt', new URL(dataUrl('/data/topo-sprite/topographic'), location.href).href);
  for (const [id, image] of Object.entries(marks())) map.addImage(id, image, { pixelRatio: 3 });
  map.addSource('topo-map', { type: 'vector', tiles: ['bushline-vt://{z}/{x}/{y}'], minzoom: 13, maxzoom: 15, bounds: [165, -48, 179, -34] });
  map.addSource('topo-contours', { type: 'raster', tiles: ['ridgeline-topo://{z}/{x}/{y}'], tileSize: Math.round(OUT / density), minzoom: FINE_TOPO, maxzoom: 20, bounds: [165, -48, 179, -34], attribution: 'Fine contours: LINZ LiDAR' });
  map.addSource('topo-names', { type: 'geojson', maxzoom: 14, data: { type: 'FeatureCollection', features: names.map(([lon, lat, n, r, w]) => ({ type: 'Feature', properties: { n, r, w }, geometry: { type: 'Point', coordinates: [lon, lat] } })) } });
  const layers = plan.layers.map((l) => (l.type === 'background' ? l : { source: 'topo-map', ...l }));
  layers.splice(plan.under, 0, { id: 'nzt-contours', type: 'raster', source: 'topo-contours', minzoom: AHEAD, paint: { 'raster-fade-duration': 150, 'raster-opacity': shownFrom() } });
  for (const l of layers) map.addLayer({ ...l, ...range(l.minzoom, l.maxzoom ?? 24) }, 'topo50');
  ids = layers.map((l) => [l.id, l.minzoom, l.maxzoom ?? 24]);
  map.on('zoom', () => { if (map.getZoom() < from) cover(map); });
  map.on('sourcedata', (e) => { if (e.tile && (e.sourceId === 'topo-contours' || e.sourceId === 'topo-map') && ['topo-contours', 'topo-map'].every((s) => map.isSourceLoaded(s))) uncover(map); });
  map.on('idle', () => uncover(map));
}

// The Topo50 picture lies over it until all of it in view is there, then goes (and is not
// downloaded): never a half-drawn map. Back again each time it is come to from further out.
let covered = true;
function cover(map) {
  if (covered || !wanted) return;
  covered = true;
  map.setPaintProperty('topo50', 'raster-opacity', 1);
  map.setLayoutProperty('topo50', 'visibility', 'visible');
}
function uncover(map) {
  if (!covered || !wanted || map.getZoom() < from) return;
  covered = false;
  map.setPaintProperty('topo50', 'raster-opacity', 0); // over 0.3 s, MapLibre's own
  setTimeout(() => { if (!covered && wanted) map.setLayoutProperty('topo50', 'visibility', 'none'); }, 350);
}

/** Shows or hides it. Its files (about 400 KB) are fetched the first time it is wanted. */
export async function show(map, on) {
  if (on && !loading) loading = add(map).catch((e) => { loading = null; console.warn('Fine topo:', e); });
  wanted = on;
  await loading;
  for (const [id] of ids) map.setLayoutProperty(id, 'visibility', wanted ? 'visible' : 'none');
  if (ids.length) { covered = false; cover(map); }
}
let wanted = false;

/** A layer's zooms, moved along when Topo50 starts later than FINE_TOPO. */
const range = (min, max) => ({ minzoom: Math.max(min, from + Math.min(0, min - FINE_TOPO)), maxzoom: max === FINE_TOPO ? from : max });

/** The zoom Topo50 starts at (Advanced): this never starts before it. */
export function startAt(map, zoom) {
  from = Math.max(FINE_TOPO, zoom);
  for (const [id, min, max] of ids) { const r = range(min, max); map.setLayerZoomRange(id, r.minzoom, r.maxzoom); }
  if (ids.length) map.setPaintProperty('nzt-contours', 'raster-opacity', shownFrom());
}
