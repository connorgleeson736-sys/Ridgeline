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

/** The contour tiles in view (and `margin` tiles round it), nearest the middle first. */
function inView({ center: [lon, lat], zoom }, margin = 0) {
  const z = Math.round(zoom + Math.log2(density)), n = 2 ** z, x = lonToX(lon) * n, y = latToY(lat) * n;
  const k = n / (512 * 2 ** zoom) / 2, w = innerWidth * k + margin, h = innerHeight * k + margin, out = [];
  for (let v = Math.floor(y - h); v <= y + h; v++) for (let u = Math.floor(x - w); u <= x + w; u++) out.push({ z, x: u, y: v, dx: u + 0.5 - x, dy: v + 0.5 - y });
  return out.sort((a, b) => Math.hypot(a.dx, a.dy) - Math.hypot(b.dx, b.dy)).slice(0, 60);
}

/** `view` ({ center, zoom }), if the map opens on NZ Topo: its files, threads and the contours
 * in view then start now, while the map itself does. */
export function install({ addProtocol }, pixelRatio, view) {
  // Tiles at about one pixel per screen pixel; past 2.5 nobody sees the difference.
  density = Math.min(2.5, Math.max(1, pixelRatio));
  common = { density, cover: new URL(dataUrl('/data/lidar-cover.bin.gz'), location.href).href, drawn: new URL(dataUrl('/data/topo-drawn/index.json'), location.href).href, urls: { elevation: urls.elevation } };
  if (view?.zoom >= AHEAD - 0.6) { files().catch(() => {}); worker.post({ type: 'warm', ...common }); for (const k of around(view.center, view.zoom)) square(k); }
  if (view?.zoom >= AHEAD) for (const t of inView(view).slice(0, 40)) early(t);
  addProtocol('ridgeline-topo', async (params, abort) => {
    const m = /^ridgeline-topo:\/\/(\d+)\/(\d+)\/(\d+)/.exec(params.url);
    if (!m) throw new Error('Unknown tile');
    const [z, x, y] = m.slice(1).map(Number), k = `${z}/${x}/${y}`, ready = store.get(k);
    given.add(k);
    if (given.size > 300) given.delete(given.values().next().value);
    asked++;
    try {
      if (ready) { store.delete(k); const image = await ready.catch(() => null); if (image) return { data: image }; }
      return { data: await draw(z, x, y, abort.signal) };
    } finally { asked--; if (!asked) pump(); }
  });
}

/** The names on or near a contour tile, as boxes its heights keep clear of: [x, y] in tiles from
 * its corner, then left, top, right and bottom in screen pixels, and the turn. Sizes as in topo-map.json. */
const SIZES = [16, 18, 18, 16, 16, 20, 26, 17, 16], WIDE = [0.52, 0.42, 0.95, 0.52, 0.44, 0.46, 0.5, 0.44, 0.44];
async function namesBy(z, x, y) {
  const n = 2 ** z, by = 200 * density / OUT, squares = new Set(), out = [];
  for (const u of [x - by, x + 1 + by]) for (const v of [y - by, y + 1 + by]) squares.add(`${Math.floor(u / n * 256)}-${Math.floor(v / n * 256)}`);
  for (const rows of await Promise.all([...squares].map(square))) for (const [lon, lat, name, k, a, t] of rows || []) {
    if (k === 9) continue;
    const u = lonToX(lon) * n - x, v = latToY(lat) * n - y;
    if (u < -by || v < -by || u > 1 + by || v > 1 + by) continue;
    // Half as big again in the tile when the map is furthest out for it; one with no set place goes above or below.
    const lines = String(name).split('\n'), em = SIZES[k] * 1.2, w = Math.max(...lines.map((s) => s.length)) * WIDE[k] * em, h = lines.length * 1.08 * em;
    const left = /left/.test(a) ? 0 : /right/.test(a) ? -w : -w / 2, top = /top/.test(a) ? 0 : /bottom/.test(a) ? -h : -h / 2;
    out.push(a ? [u, v, left - 3, top, left + w + 3, top + h, (t || 0) * Math.PI / 180] : [u, v, -w / 2, -h - 8, w / 2, h + 8, 0]);
  }
  return out;
}

/** One contour tile: kept from another visit, or drawn, with LINZ's tile of the land, which
 * the map draws from too, to say where there is ice. */
async function draw(z, x, y, signal) {
  const up = z - Math.min(15, Math.max(14, Math.floor(z - Math.log2(density) + 0.01))), at = { z: z - up, x: x >> up, y: y >> up };
  const land = held(at.z, at.x, at.y).then((b) => ({ ...at, bytes: b }), () => null), names = namesBy(z, x, y).catch(() => []);
  const kept = await worker.call({ type: 'begin', z, x, y, ...common }, signal);
  return kept || worker.call({ type: 'draw', z, x, y, land: await land, names: await names, ...common }, signal);
}

// Tiles drawn before the map asks for them: what is just past the screen's edges, first the
// way the map is going, and the middle of the next zoom, while the map rests.
const MOST = innerWidth * innerHeight <= 600_000 || (navigator.deviceMemory || 8) <= 4 ? 30 : 56; // a megabyte each
const store = new Map(), given = new Set();
let queue = [], asked = 0, drawing = 0, last = null;
function early({ z, x, y }) {
  const k = `${z}/${x}/${y}`, p = draw(z, x, y);
  p.catch(() => { if (store.get(k) === p) store.delete(k); });
  store.set(k, p);
  while (store.size > MOST) { const [old, q] = store.entries().next().value; store.delete(old); q.then((image) => image?.close(), () => {}); }
  return p;
}
function pump() {
  while (queue.length && drawing < 2 && !asked) {
    drawing++;
    early(queue.shift()).catch(() => {}).finally(() => { drawing--; pump(); });
  }
}
/** The browser's data saver, or a phone on mobile data (where the browser says so): nothing ahead. */
const saving = () => { const n = navigator.connection; return !!n && (n.saveData || n.type === 'cellular' || /2g|3g/.test(n.effectiveType || '')); };
function lookAhead(map) {
  queue = [];
  const zoom = map.getZoom(), { lng, lat } = map.getCenter(), center = [lng, lat];
  if (!wanted || document.hidden || saving() || zoom < from - 1.2) return;
  const now = [lonToX(lng), latToY(lat)], gone = last ? [now[0] - last[0], now[1] - last[1]] : [0, 0], far = Math.hypot(...gone) || 1;
  last = now;
  const way = (t) => Math.hypot(t.dx, t.dy) - 1.5 * (t.dx * gone[0] + t.dy * gone[1]) / far;
  const want = zoom < from - 0.4 ? inView({ center, zoom: from }) : [...inView({ center, zoom }, 1).sort((a, b) => way(a) - way(b)), ...(zoom < 17 ? inView({ center, zoom: zoom + 1 }).slice(0, 6) : [])];
  queue = want.filter(({ z, x, y }) => { const k = `${z}/${x}/${y}`; return !given.has(k) && !store.has(k); }).slice(0, MOST - 6);
  pump();
}
const json = (path) => fetch(new URL(dataUrl(path), location.href)).then((r) => { if (!r.ok) throw new Error(`${path} ${r.status}`); return r.json(); });

let fetched = null;
const files = () => (fetched ||= json('/data/topo-map.json').catch((e) => { fetched = null; throw e; }));

// The names, in squares of 1/256 of the world (build.mjs): those round the view.
let squares = null;
const named = new Map();
const square = (k) => {
  if (!named.has(k)) named.set(k, (squares ||= json('/data/topo-names/index.json').catch((e) => { squares = null; throw e; })).then((all) => (all.includes(k) ? json(`/data/topo-names/${k}.json`) : [])).catch(() => { named.delete(k); return null; }));
  return named.get(k);
};
function around([lon, lat], zoom, margin = 0.06) {
  const k = 256 / (512 * 2 ** zoom) / 2, x = lonToX(lon) * 256, y = latToY(lat) * 256, w = innerWidth * k + margin, h = innerHeight * k + margin, out = [];
  for (let v = Math.floor(y - h); v <= y + h; v++) for (let u = Math.floor(x - w); u <= x + w; u++) out.push(`${u}-${v}`);
  return out;
}
let shownSquares = '';
async function nameView(map) {
  if (map.getZoom() < AHEAD - 0.6) return;
  const { lng, lat } = map.getCenter(), keys = around([lng, lat], map.getZoom()), id = keys.join();
  if (id === shownSquares) return;
  shownSquares = id;
  const rows = await Promise.all(keys.map(square));
  if (id !== shownSquares) return;
  if (rows.includes(null)) shownSquares = ''; // one failed: again at the next move
  map.getSource('topo-names')?.setData({ type: 'FeatureCollection', features: rows.flatMap((r) => r || []).map(([lon, lat2, n, k, a, t, g]) => ({ type: 'Feature', properties: { n, k, ...(a && { a }), ...(t && { t }), ...(g && { g }) }, geometry: { type: 'Point', coordinates: [lon, lat2] } })) });
}

/** Its layers, under the Topo50 picture (`uncover`) and everything of ours. The map's style is loaded. */
async function add(map) {
  worker.post({ type: 'warm', ...common });
  const plan = await files();
  // MapLibre asks for name@2x; Cloudflare sends addresses with an @ round in circles, so ours have a dash.
  map.setTransformRequest((url) => (url.includes('/topo-sprite/') ? { url: url.replace('@2x', '-2x') } : undefined));
  map.addSprite('nzt', new URL(dataUrl('/data/topo-sprite/topographic'), location.href).href);
  const ratio = Math.min(3, Math.max(1, Math.ceil(devicePixelRatio - 0.25)));
  for (const [id, image] of Object.entries(marks(ratio))) map.addImage(id, image, { pixelRatio: ratio });
  map.addSource('topo-map', { type: 'vector', tiles: ['bushline-vt://{z}/{x}/{y}'], minzoom: 13, maxzoom: 15, bounds: [165, -48, 179, -34] });
  map.addSource('topo-contours', { type: 'raster', tiles: ['ridgeline-topo://{z}/{x}/{y}'], tileSize: Math.round(OUT / density), minzoom: FINE_TOPO, maxzoom: 20, bounds: [165, -48, 179, -34], attribution: 'Fine contours: LINZ LiDAR' });
  map.addSource('topo-names', { type: 'geojson', maxzoom: 14, data: { type: 'FeatureCollection', features: [] } });
  nameView(map);
  map.on('moveend', () => { if (wanted) nameView(map); });
  const layers = plan.layers.map((l) => (l.type === 'background' ? l : { source: 'topo-map', ...l }));
  layers.splice(plan.under, 0, { id: 'nzt-contours', type: 'raster', source: 'topo-contours', minzoom: AHEAD, paint: { 'raster-fade-duration': 150, 'raster-opacity': shownFrom() } });
  // Straight to the style, unchecked (as main.js has it): map.addLayer checks every one, a freeze of
  // a third of a second for some 230 layers. The last goes through the map, which then redraws.
  const ready = layers.map((l) => ({ ...l, ...range(l.minzoom, l.maxzoom ?? 24) })), last = ready.pop();
  for (const l of ready) map.style.addLayer(l, 'topo50', { validate: /[?&]promo\b/.test(location.search) });
  map.addLayer(last, 'topo50');
  ids = layers.map((l) => [l.id, l.minzoom, l.maxzoom ?? 24]);
  map.on('zoom', () => { if (map.getZoom() < from) cover(map); });
  map.on('sourcedata', (e) => { if (e.tile && (e.sourceId === 'topo-contours' || e.sourceId === 'topo-map') && ['topo-contours', 'topo-map'].every((s) => map.isSourceLoaded(s))) uncover(map); });
  map.on('idle', () => { uncover(map); lookAhead(map); });
  map.on('movestart', () => { queue = []; });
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
  if (on) nameView(map);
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
