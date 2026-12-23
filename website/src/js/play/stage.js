// What the games at /play/ share: the website's own 3D map set up for a game, the ground's
// heights and cover as grids, the panel and notes, places on the map, and drawing a route.
import { Map as MapLibre, Marker, AttributionControl, setWorkerUrl, addProtocol, setMaxParallelImageRequests, config as maplibreConfig } from '/vendor/maplibre-gl-6.16.0-p2/maplibre-gl.mjs';
import { build, shown, COVER } from '../map/style.js';
import { install as installOverview, loadOverview, loadGapIndex } from '../map/overview.js';
import { install as installVector, attach as attachVector, bytes as vectorBytes } from '../map/vector.js';
import { attach as attachLabels } from '../map/labels.js';
import { data as worker } from '../map/workers.js';
import { el } from '../map/ui.js';
import { dataUrl } from '../map/data-url.js';
import { eagerTerrain } from '../map/flyover.js';
import { cover as tilesOver, clamp } from '../core/light.js';
import { meters, simplify, tilesFor } from '../core/geo.js';
import { decode } from '../core/mvt.js';
import { makeGrid } from './sight.js';
import { makeCover, LAYERS } from './walk.js';

export const $ = (id) => document.getElementById(id);
export const reducedMotion = matchMedia('(prefers-reduced-motion: reduce)').matches;
export const wait = (ms) => new Promise((r) => setTimeout(r, ms));
export const percent = (v) => `${Math.round(v * 100)}%`;
export const empty = { type: 'FeatureCollection', features: [] };
export const lineOf = (coordinates, properties = {}) => ({ type: 'Feature', properties, geometry: { type: 'LineString', coordinates } });
export const collection = (features) => ({ type: 'FeatureCollection', features });

// ---- Panel, notes, meters ----
const panel = $('panel'), say = $('say');
/** Fills the panel; `small` hides its hints on phones. */
export function show(small, ...children) { panel.hidden = false; panel.classList.toggle('small', small); panel.replaceChildren(...children.flat().filter(Boolean)); panel.scrollTop = 0; }
export const button = (label, onclick, primary = false) => el('button', { class: `btn${primary ? ' primary' : ''}`, type: 'button', onclick }, label);
export const row = (...children) => el('div', { class: 'row' }, ...children);
export function note(text, ms = 2600) {
  say.textContent = text; say.hidden = !text;
  clearTimeout(note.timer);
  if (text && ms) note.timer = setTimeout(() => { say.hidden = true; }, ms);
}
export function meter(kind, label) {
  const value = el('b', {}, ''), node = el('div', { class: `meter ${kind}` }, el('span', {}, label), el('i'), value);
  return { node, set(v, text, over = false) { node.style.setProperty('--v', clamp(v, 0, 1)); value.textContent = text; node.classList.toggle('over', over); } };
}
export const stars = (n) => el('div', { class: 'stars', role: 'img', 'aria-label': `${n} of 3 stars` }, '★'.repeat(n), el('span', {}, '★'.repeat(3 - n)));
/** Runs the game's start, with a way back if the map or its data does not load. */
export function begin(title, start) {
  start().catch((e) => {
    console.error(e);
    show(false, el('h1', {}, title), el('p', {}, 'The mountains didn’t load. Check your connection and try again.'), button('Try again', () => location.reload(), true));
  });
}

// ---- The map ----
setWorkerUrl('/vendor/maplibre-gl-6.16.0-p2/maplibre-gl-worker.mjs');
installOverview({ addProtocol });
installVector({ addProtocol });
loadOverview();
loadGapIndex();
// As the main map (map/main.js): more requests at once, terrain and coarse cover first.
try { setMaxParallelImageRequests(24); } catch { /* older engines */ }
maplibreConfig.MAX_PARALLEL_IMAGE_REQUESTS_PER_FRAME = 24;
maplibreConfig.IMAGE_REQUEST_PRIORITY = (request) => request.url.includes('pipeline=terrain-rgb') || request.url.includes('/topo-raster/') || request.url.endsWith(COVER);

/** The game's map, at the main map's sharpness. `layers`: the style's switches (names,
 * tracks, contours…); `options`: MapLibre's; `tune(style)` may change the style first. Resolves once its style is in. */
export async function makeMap(center, { layers = {}, options = {}, tune = null, credits = 'bottom-right' } = {}) {
  const settings = { base: 'aerial', natural: true, threeD: true, relief: 1, names: true, peaks: false, roads: false, tracks: true, huts: false, contours: true, hunting: false, teAraroa: false, ...layers };
  const topography = await fetch(dataUrl('/data/topography-style.json')).then((r) => r.json());
  const dpr = devicePixelRatio || 1, area = innerWidth * innerHeight, phone = dpr >= 2 && area <= 600_000;
  const ratio = Math.max(1, phone ? Math.min(dpr, 2.5, Math.sqrt(6_000_000 / area)) : Math.min(dpr, 2, Math.sqrt(8_000_000 / area)));
  const style = build({ topography, settings, dark: false, fine: phone, imageSize: !phone && dpr >= 1.75 ? 128 : undefined });
  tune?.(style);
  const map = new MapLibre({
    container: 'map', style, center, zoom: 11.5, pitch: 0, minZoom: 10.5, maxZoom: 17, maxPitch: 80,
    pixelRatio: ratio, maxTileCacheSize: 1600, fadeDuration: 150, renderWorldCopies: false, refreshExpiredTiles: false,
    cancelPendingTileRequestsWhileZooming: false, attributionControl: false, bearingSnap: 0,
    canvasContextAttributes: { antialias: true, alpha: false }, dragRotate: { around: 'center', movement: 'linear' }, ...options,
  });
  map.addControl(new AttributionControl({ compact: true, customAttribution: '<a href="/about/#credits">Data credits</a>' }), credits);
  // No game needs the main map's drawn images (hunting hatching, food stops).
  map.on('styleimagemissing', (e) => { if (!map.hasImage(e.id)) map.addImage(e.id, { width: 1, height: 1, data: new Uint8Array(4) }); });
  eagerTerrain(map);
  addEventListener('resize', () => map.resize());
  await new Promise((r) => (map.isStyleLoaded() ? r() : map.once('style.load', r)));
  try { map.setSourceTileLodParams(8, 3.5, 'terrain'); map.setSourceTileLodParams(6, 3.5, 'aerial'); } catch { /* older engines */ }
  attachVector(map, () => shown('nz-tracks', settings));
  attachLabels(map, style.metadata.labels);
  map.getContainer().querySelector('.maplibregl-ctrl-attrib')?.classList.remove('maplibregl-compact-show');
  const tilt = $('tilt');
  if (!tilt) return map;
  const label = () => { const flat = map.getPitch() <= 20; tilt.textContent = flat ? '3D' : '2D'; tilt.setAttribute('aria-label', flat ? 'Tilt the map' : 'Look straight down'); };
  tilt.addEventListener('click', () => map.easeTo({ pitch: map.getPitch() > 20 ? 0 : 55, duration: reducedMotion ? 0 : 500 }));
  map.on('pitchend', label); map.on('moveend', label);
  return map;
}
const HANDLERS = ['dragPan', 'scrollZoom', 'dragRotate', 'touchZoomRotate', 'touchPitch', 'doubleClickZoom', 'keyboard', 'boxZoom'];
/** Whether the player may move the map. */
export function movable(map, on) { for (const k of HANDLERS) map[k][on ? 'enable' : 'disable'](); }
/** All of `points` in view, seen from straight above, beside or above the panel. */
export function frame(map, points, duration = 700) {
  const lons = points.map((p) => p[0]), lats = points.map((p) => p[1]);
  const pad = innerWidth >= 800 ? { top: 90, bottom: 70, left: 420, right: 110 } : { top: 90, bottom: Math.round(Math.min(panel.offsetHeight, innerHeight * 0.5)) + 40, left: 50, right: 50 };
  const cam = map.cameraForBounds([[Math.min(...lons), Math.min(...lats)], [Math.max(...lons), Math.max(...lats)]], { padding: pad, bearing: 0, pitch: 0 });
  if (cam) map.easeTo({ center: cam.center, zoom: cam.zoom, bearing: 0, pitch: 0, duration: reducedMotion ? 0 : duration });
}

// ---- The ground ----
/** Heights `reach` metres around a point (sight.js makeGrid), from tiles of zoom `top` or less. */
export async function loadGround(centre, reach, top = 13) {
  const m = reach / 111_320, [lon, lat] = centre, k = Math.cos((lat * Math.PI) / 180);
  const tiles = tilesOver([[lon - m / k, lat - m], [lon + m / k, lat + m]], 0, lat, 25, top);
  const got = await worker.call({ type: 'relief', exact: true, ...tiles });
  if (got.heights.some((v) => v < -9000)) throw new Error('Some of the ground did not load');
  return makeGrid({ ...tiles, ...got }, centre, reach);
}
/** What covers that ground (walk.js makeCover), from LINZ's topographic tiles. */
export async function loadCover(grid) {
  const [w, n] = grid.point(0, 0), [e, s] = grid.point(grid.w, grid.h);
  const parts = await Promise.all(tilesFor([w, s, e, n], 13).map(async ([z, x, y]) => decode(new Uint8Array(await vectorBytes(z, x, y)), z, x, y, LAYERS)));
  return makeCover(grid, parts.flat());
}
/** Runs a generator a little at a time, so the map stays smooth; its return value. */
export async function gently(work) {
  for (;;) {
    const until = performance.now() + 10;
    let step;
    do { step = work.next(); } while (!step.done && performance.now() < until);
    if (step.done) return step.value;
    await wait(0);
  }
}
/** A colour laid over the grid's cells where `on(cell)`, as a layer under `before`. */
export function wash(map, id, grid, on, color, before) {
  const canvas = el('canvas', { width: grid.w, height: grid.h }), g = canvas.getContext('2d'), image = g.createImageData(grid.w, grid.h), { w, h } = grid;
  for (let i = 0; i < w * h; i++) if (on(i)) image.data.set([...color, 255], i * 4);
  g.putImageData(image, 0, 0);
  if (map.getLayer(id)) { map.removeLayer(id); map.removeSource(id); }
  map.addSource(id, { type: 'canvas', canvas, animate: false, coordinates: [grid.point(0, 0), grid.point(w, 0), grid.point(w, h), grid.point(0, h)] });
  map.addLayer({ id, type: 'raster', source: id, paint: { 'raster-opacity': 0, 'raster-opacity-transition': { duration: 900 }, 'raster-fade-duration': 0 } }, before);
}

// ---- Places and routes ----
export const ART = {
  eye: '<path d="M2 12s3.5-6 10-6 10 6 10 6-3.5 6-10 6S2 12 2 12Z"/><circle cx="12" cy="12" r="2.6"/>',
  hut: '<path d="M3 11 12 4l9 7"/><path d="M5 10v10h14V10"/>',
  shiny: '<path d="M12 3l2.4 6.2L21 12l-6.6 2.8L12 21l-2.4-6.2L3 12l6.6-2.8Z"/>',
  peak: '<path d="m2 20 7-13 4 7 3-5 6 11Z"/>',
  lake: '<path d="M3 9c3-2 6 2 9 0s6-2 9 0M3 15c3-2 6 2 9 0s6-2 9 0"/>',
  pass: '<path d="M2 7c4 0 5 9 10 9s6-9 10-9"/>',
  boot: '<path d="M7 3v9l-1 3v4h14v-3c-2-2-6-2-7-5V3Z"/><path d="M6 19h14"/>',
  person: '<circle cx="12" cy="6" r="3"/><path d="M12 9v6M7 10l5 2 5-6M12 15l-3 6M12 15l3 6"/>',
  chopper: '<path d="M3 5h16M11 5v3M5 12c0-3 3-4 6-4s7 1 7 5c0 2-2 3-4 3H9c-2 0-4-1-4-4ZM5 12H1M7 20h11"/>',
};
const picture = (art, size = 18) => `<svg viewBox="0 0 24 24" width="${size}" height="${size}" aria-hidden="true">${ART[art] || ''}</svg>`;
/** A named badge on the map; its name above it with `above`. */
export function spot(map, kind, name, p, art = '', { above = false } = {}) {
  const small = !art, node = el('div', { class: `spot ${kind}${above ? ' above' : ''}` }, el('span', { class: 'badge', html: art ? picture(art) : '' }), name && el('span', {}, name));
  const marker = new Marker({ element: node, anchor: above ? 'bottom' : 'top', offset: [0, (above ? 1 : -1) * (small ? 7 : 16)], opacityWhenCovered: '0.8' }).setLngLat(p).addTo(map);
  return { node, move: (q) => marker.setLngLat(q), remove: () => marker.remove() };
}
/** A route drawn from `start`: drag the handle to draw freehand, tap the map to add a point.
 * `end` is joined by a dashed last leg. `onChange()` after every change. */
export function drawing(map, { start, end, inside, handleClass = '', art = '', label, onChange }) {
  const layout = { 'line-cap': 'round', 'line-join': 'round' };
  map.addSource('plan', { type: 'geojson', data: empty });
  map.addLayer({ id: 'plan-casing', type: 'line', source: 'plan', layout, paint: { 'line-color': '#0a0e10', 'line-opacity': 0.6, 'line-width': 8 } });
  map.addLayer({ id: 'plan-line', type: 'line', source: 'plan', filter: ['!=', ['get', 'kind'], 'last'], layout, paint: { 'line-color': ['coalesce', ['get', 'color'], '#ffc94a'], 'line-width': 4.5 } });
  map.addLayer({ id: 'plan-last', type: 'line', source: 'plan', filter: ['==', ['get', 'kind'], 'last'], paint: { 'line-color': '#ffc94a', 'line-width': 3.5, 'line-dasharray': [1.6, 1.6] } });
  let strokes = [], active = false;
  const route = () => [start, ...strokes.flat()];
  const draw = () => {
    const line = route(), features = [lineOf([line.at(-1), end], { kind: 'last' })];
    if (line.length > 1) features.push(lineOf(line, { kind: 'drawn' }));
    map.getSource('plan').setData(collection(features));
    marker.setLngLat(line.at(-1));
    if (active) onChange();
  };
  const handle = el('div', { class: `handle ${handleClass}`, role: 'img', 'aria-label': label, html: art ? picture(art, 28) : '' });
  const marker = new Marker({ element: handle, opacityWhenCovered: '1' }).setLngLat(start).addTo(map);
  for (const type of ['mousedown', 'touchstart', 'click', 'dblclick']) handle.addEventListener(type, (e) => e.stopPropagation());
  handle.addEventListener('pointerdown', (e) => {
    if (!active || !e.isPrimary) return;
    e.preventDefault(); handle.setPointerCapture(e.pointerId);
    const stroke = [], from = route().at(-1), box = map.getContainer().getBoundingClientRect();
    const middle = handle.getBoundingClientRect(), dx = e.clientX - middle.left - middle.width / 2, dy = e.clientY - middle.top - middle.height / 2;
    strokes.push(stroke);
    // At most once a frame: finding the ground under the finger reads it back from the screen.
    let next = null, pending = 0;
    const move = (ev) => { if (ev.pointerId === e.pointerId) { next = ev; pending ||= requestAnimationFrame(add); } };
    const add = () => {
      pending = 0;
      const at = map.unproject([next.clientX - dx - box.left, next.clientY - dy - box.top]), p = [at.lng, at.lat];
      if (!inside(p) || meters(stroke.at(-1) || from, p) < 40) return;
      stroke.push(p); draw();
    };
    const up = (ev) => {
      if (ev.pointerId !== e.pointerId) return;
      if (pending) { cancelAnimationFrame(pending); add(); }
      handle.removeEventListener('pointermove', move); handle.removeEventListener('pointerup', up); handle.removeEventListener('pointercancel', up);
      if (stroke.length > 2) stroke.splice(0, stroke.length, ...simplify(stroke, 12));
      if (!stroke.length) strokes = strokes.filter((s) => s !== stroke);
      draw();
    };
    handle.addEventListener('pointermove', move); handle.addEventListener('pointerup', up); handle.addEventListener('pointercancel', up);
  });
  map.on('click', (e) => {
    if (!active) return;
    const p = [e.lngLat.lng, e.lngLat.lat];
    if (!inside(p)) { note('That’s outside this patch'); return; }
    strokes.push([p]); draw();
  });
  return {
    get drawn() { return strokes.length > 0; },
    full: () => [...route(), end],
    start() { active = true; handle.style.display = ''; draw(); },
    /** Stops the drawing and shows `data` (or nothing) in the route's place. */
    stop(data = empty) { active = false; handle.style.display = 'none'; map.getSource('plan').setData(data); },
    undo() { strokes.pop(); draw(); },
    clear() { strokes = []; draw(); },
  };
}
