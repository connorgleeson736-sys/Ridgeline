// Kea Heist (/play/, a prototype): plan a kea's flight to a hut on the real 3D map, keeping
// ridges between it and the lookouts, then watch it flown. The rules are in sight.js, the
// bird in kea.js; the map, its imagery and the flight's line are the website's own.
import { Map as MapLibre, Marker, AttributionControl, setWorkerUrl, addProtocol, setMaxParallelImageRequests, config as maplibreConfig } from '/vendor/maplibre-gl-6.16.0-p2/maplibre-gl.mjs';
import { build, shown, COVER } from '../map/style.js';
import { install as installOverview, loadOverview, loadGapIndex } from '../map/overview.js';
import { install as installVector, attach as attachVector } from '../map/vector.js';
import { attach as attachLabels } from '../map/labels.js';
import { data as worker } from '../map/workers.js';
import { el, distance } from '../map/ui.js';
import { dataUrl } from '../map/data-url.js';
import { makePath, addRouteLayers, eagerTerrain, settled } from '../map/flyover.js';
import { cover, clamp, lerp, smooth } from '../core/light.js';
import { length, meters, pointAlong, simplify } from '../core/geo.js';
import { RULES, makeGrid, look, cost, fly, bestFlight } from './sight.js';
import { addKea } from './kea.js';
import { LEVEL } from './level.js';

const $ = (id) => document.getElementById(id);
const panel = $('panel'), hud = $('hud'), say = $('say'), danger = $('danger'), tilt = $('tilt');
const reducedMotion = matchMedia('(prefers-reduced-motion: reduce)').matches;
const settings = { base: 'aerial', natural: true, threeD: true, relief: 1, names: true, peaks: false, roads: false, tracks: true, huts: false, contours: true, hunting: false, teAraroa: false };
const empty = { type: 'FeatureCollection', features: [] };
const lineOf = (coordinates, properties = {}) => ({ type: 'Feature', properties, geometry: { type: 'LineString', coordinates } });
const wait = (ms) => new Promise((r) => setTimeout(r, ms));

setWorkerUrl('/vendor/maplibre-gl-6.16.0-p2/maplibre-gl-worker.mjs');
installOverview({ addProtocol });
installVector({ addProtocol });
loadOverview();
loadGapIndex();
// As the main map (map/main.js): more requests at once, terrain and coarse cover first.
try { setMaxParallelImageRequests(24); } catch { /* older engines */ }
maplibreConfig.MAX_PARALLEL_IMAGE_REQUESTS_PER_FRAME = 24;
maplibreConfig.IMAGE_REQUEST_PRIORITY = (request) => request.url.includes('pipeline=terrain-rgb') || request.url.endsWith(COVER);

let map, grid, seen = null, looking, kea, handle, handleMarker, spots = [];
let strokes = [], mode = 'intro', tries = 0, best = null;

const route = () => [LEVEL.start.p, ...strokes.flat()];
const fullRoute = () => [...route(), LEVEL.hut.p];

function note(text, ms = 2600) {
  say.textContent = text; say.hidden = !text;
  clearTimeout(note.timer);
  if (text && ms) note.timer = setTimeout(() => { say.hidden = true; }, ms);
}
function meter(kind, label) {
  const value = el('b', {}, ''), node = el('div', { class: `meter ${kind}` }, el('span', {}, label), el('i'), value);
  return { node, set(v, text, over = false) { node.style.setProperty('--v', clamp(v, 0, 1)); value.textContent = text; node.classList.toggle('over', over); } };
}
const percent = (v) => `${Math.round(v * 100)}%`;

// ---- The map ----
async function start() {
  const topography = await fetch(dataUrl('/data/topography-style.json')).then((r) => r.json());
  // The main map's sharpness: its imagery sizes and drawing budget.
  const dpr = devicePixelRatio || 1, area = innerWidth * innerHeight, phone = dpr >= 2 && area <= 600_000;
  const ratio = Math.max(1, phone ? Math.min(dpr, 2.5, Math.sqrt(6_000_000 / area)) : Math.min(dpr, 2, Math.sqrt(8_000_000 / area)));
  const style = build({ topography, settings, dark: false, fine: phone, imageSize: !phone && dpr >= 1.75 ? 128 : undefined });
  map = new MapLibre({
    container: 'map', style, center: LEVEL.hut.p, zoom: 11.5, pitch: 0, minZoom: 10.5, maxZoom: 17, maxPitch: 80,
    pixelRatio: ratio, maxTileCacheSize: 1600, fadeDuration: 150, renderWorldCopies: false, refreshExpiredTiles: false,
    cancelPendingTileRequestsWhileZooming: false, attributionControl: false, bearingSnap: 0,
    canvasContextAttributes: { antialias: true, alpha: false }, dragRotate: { around: 'center', movement: 'linear' },
  });
  window.keaHeist = { map, level: LEVEL, get kea() { return kea; } }; // for checks by hand
  map.addControl(new AttributionControl({ compact: true, customAttribution: '<a href="/about/#credits">Data credits</a>' }), 'bottom-right');
  // Nothing here needs the main map's drawn images (hunting hatching, food stops).
  map.on('styleimagemissing', (e) => { if (!map.hasImage(e.id)) map.addImage(e.id, { width: 1, height: 1, data: new Uint8Array(4) }); });
  eagerTerrain(map);
  frameAll(0);
  await Promise.all([new Promise((r) => (map.isStyleLoaded() ? r() : map.once('style.load', r))), loadGround()]);
  try { map.setSourceTileLodParams(8, 3.5, 'terrain'); map.setSourceTileLodParams(6, 3.5, 'aerial'); } catch { /* older engines */ }
  attachVector(map, () => shown('nz-tracks', settings));
  attachLabels(map, style.metadata.labels);
  addLayers();
  addSpots();
  document.querySelector('.maplibregl-ctrl-attrib')?.classList.remove('maplibregl-compact-show');
  map.on('click', (e) => { if (mode === 'plan') addPoint([e.lngLat.lng, e.lngLat.lat]); });
  tilt.addEventListener('click', () => map.easeTo({ pitch: map.getPitch() > 20 ? 0 : 55, duration: reducedMotion ? 0 : 500 }));
  map.on('pitchend', labelTilt); map.on('moveend', labelTilt);
  addEventListener('resize', () => map.resize());
  looking = lookAround();
  looking.catch((e) => { console.warn(e); });
  intro();
}
function labelTilt() { const flat = map.getPitch() <= 20; tilt.textContent = flat ? '3D' : '2D'; tilt.setAttribute('aria-label', flat ? 'Tilt the map' : 'Look straight down'); }

async function loadGround() {
  const m = LEVEL.reach / 111_320, [lon, lat] = LEVEL.hut.p, k = Math.cos((lat * Math.PI) / 180);
  const tiles = cover([[lon - m / k, lat - m], [lon + m / k, lat + m]], 0, lat, 25, 13);
  const got = await worker.call({ type: 'relief', exact: true, ...tiles });
  if (got.heights.some((v) => v < -9000)) throw new Error('Some of the ground did not load');
  grid = makeGrid({ ...tiles, ...got }, LEVEL.hut.p, LEVEL.reach);
}
/** What the lookouts see, worked out a little at a time so the map stays smooth. */
async function lookAround() {
  const work = look(grid, LEVEL.lookouts);
  for (;;) {
    const until = performance.now() + 10;
    let step;
    do { step = work.next(); } while (!step.done && performance.now() < until);
    if (step.done) { seen = step.value; break; }
    await wait(0);
  }
  // As a picture laid over the ground: amber where any lookout sees.
  const canvas = el('canvas', { width: grid.w, height: grid.h }), g = canvas.getContext('2d'), image = g.createImageData(grid.w, grid.h);
  for (let i = 0; i < seen.length; i++) if (seen[i]) image.data.set([255, 150, 30, 255], i * 4);
  g.putImageData(image, 0, 0);
  const { w, h } = grid;
  map.addSource('sight', { type: 'canvas', canvas, animate: false, coordinates: [grid.point(0, 0), grid.point(w, 0), grid.point(w, h), grid.point(0, h)] });
  map.addLayer({ id: 'sight', type: 'raster', source: 'sight', paint: { 'raster-opacity': 0, 'raster-opacity-transition': { duration: 900 }, 'raster-fade-duration': 0 } }, 'plan-casing');
}
const showSight = (on) => map.getLayer('sight') && map.setPaintProperty('sight', 'raster-opacity', on ? 0.42 : 0);

function addLayers() {
  for (const id of ['plan', 'best']) map.addSource(id, { type: 'geojson', data: empty });
  const layout = { 'line-cap': 'round', 'line-join': 'round' }, not = ['!=', ['get', 'kind'], 'last'];
  map.addLayer({ id: 'plan-casing', type: 'line', source: 'plan', layout, paint: { 'line-color': '#0a0e10', 'line-opacity': 0.6, 'line-width': 8 } });
  map.addLayer({ id: 'best', type: 'line', source: 'best', layout, paint: { 'line-color': '#38b6ff', 'line-width': 4.5 } });
  map.addLayer({ id: 'plan-line', type: 'line', source: 'plan', filter: not, layout, paint: { 'line-color': ['match', ['get', 'kind'], 'seen', '#ff3b28', 'hidden', '#ffffff', '#ffc94a'], 'line-width': 4.5 } });
  map.addLayer({ id: 'plan-last', type: 'line', source: 'plan', filter: ['==', ['get', 'kind'], 'last'], paint: { 'line-color': '#ffc94a', 'line-width': 3.5, 'line-dasharray': [1.6, 1.6] } });
  kea = addKea(map);
}
const SVG = {
  eye: '<path d="M2 12s3.5-6 10-6 10 6 10 6-3.5 6-10 6S2 12 2 12Z"/><circle cx="12" cy="12" r="2.6"/>',
  hut: '<path d="M3 11 12 4l9 7"/><path d="M5 10v10h14V10"/>',
  shiny: '<path d="M12 3l2.4 6.2L21 12l-6.6 2.8L12 21l-2.4-6.2L3 12l6.6-2.8Z"/>',
};
function addSpots() {
  const spot = (kind, name, p, art) => {
    const node = el('div', { class: `spot ${kind}` }, el('span', { class: 'badge', html: art ? `<svg viewBox="0 0 24 24" width="18" height="18" aria-hidden="true">${art}</svg>` : '' }), el('span', {}, name));
    new Marker({ element: node, anchor: kind === 'lookout' ? 'bottom' : 'top', offset: [0, kind === 'lookout' ? 16 : kind === 'start' ? -7 : -16], opacityWhenCovered: '0.8' }).setLngLat(p).addTo(map);
    return node;
  };
  spots = LEVEL.lookouts.map((l) => spot('lookout', l.name, l.p, SVG.eye));
  spot('hut', LEVEL.hut.name, LEVEL.hut.p, SVG.hut);
  spot('shiny', LEVEL.shiny.name, LEVEL.shiny.p, SVG.shiny);
  spot('start', LEVEL.start.name, LEVEL.start.p, '');
  // The kea at the end of the line: dragged, it draws.
  handle = el('div', { class: 'handle', role: 'img', 'aria-label': 'The kea: drag to draw its flight' });
  handleMarker = new Marker({ element: handle, opacityWhenCovered: '1' }).setLngLat(LEVEL.start.p).addTo(map);
  for (const type of ['mousedown', 'touchstart', 'click', 'dblclick']) handle.addEventListener(type, (e) => e.stopPropagation());
  handle.addEventListener('pointerdown', (e) => {
    if (mode !== 'plan' || !e.isPrimary) return;
    e.preventDefault(); handle.setPointerCapture(e.pointerId);
    const stroke = [], from = route().at(-1), box = map.getContainer().getBoundingClientRect();
    const middle = handle.getBoundingClientRect(), dx = e.clientX - middle.left - middle.width / 2, dy = e.clientY - middle.top - middle.height / 2;
    strokes.push(stroke);
    // At most once a frame: finding the ground under the finger reads it back from the screen.
    let next = null, frame = 0;
    const move = (ev) => { if (ev.pointerId === e.pointerId) { next = ev; frame ||= requestAnimationFrame(add); } };
    const add = () => {
      const ev = next;
      frame = 0;
      const at = map.unproject([ev.clientX - dx - box.left, ev.clientY - dy - box.top]), p = [at.lng, at.lat];
      if (!grid.inside(p) || meters(stroke.at(-1) || from, p) < 40) return;
      stroke.push(p); draw();
    };
    const up = (ev) => {
      if (ev.pointerId !== e.pointerId) return;
      if (frame) { cancelAnimationFrame(frame); add(); }
      handle.removeEventListener('pointermove', move); handle.removeEventListener('pointerup', up); handle.removeEventListener('pointercancel', up);
      if (stroke.length > 2) stroke.splice(0, stroke.length, ...simplify(stroke, 12));
      if (!stroke.length) strokes = strokes.filter((s) => s !== stroke);
      draw();
    };
    handle.addEventListener('pointermove', move); handle.addEventListener('pointerup', up); handle.addEventListener('pointercancel', up);
  });
}
/** Everything in view, beside or above the panel. */
function frameAll(duration = 700) {
  const all = [LEVEL.hut.p, LEVEL.start.p, LEVEL.shiny.p, ...LEVEL.lookouts.map((l) => l.p)], lons = all.map((p) => p[0]), lats = all.map((p) => p[1]);
  const wide = innerWidth >= 800, box = [[Math.min(...lons), Math.min(...lats)], [Math.max(...lons), Math.max(...lats)]];
  const pad = wide ? { top: 90, bottom: 70, left: 420, right: 110 } : { top: 90, bottom: Math.round(Math.min(panel.offsetHeight, innerHeight * 0.5)) + 40, left: 50, right: 50 };
  const cam = map.cameraForBounds(box, { padding: pad, bearing: 0, pitch: 0 });
  // Level with the middle of the ground, so a tilted view stays centred on it.
  if (cam) map.easeTo({ center: cam.center, zoom: cam.zoom, bearing: 0, pitch: 0, duration: reducedMotion ? 0 : duration });
}

// ---- Panels ----
function show(small, ...children) { panel.classList.toggle('small', small); panel.replaceChildren(...children.filter(Boolean)); panel.scrollTop = 0; }
const button = (label, onclick, primary = false) => el('button', { class: `btn${primary ? ' primary' : ''}`, type: 'button', onclick }, label);

function intro() {
  mode = 'intro';
  show(false,
    el('h1', {}, 'Kea Heist'),
    el('p', {}, `You are a cheeky kea. There’s ${LEVEL.prize} drying on the deck at ${LEVEL.hut.name}, and three lookouts who know your sort.`),
    el('ul', {},
      el('li', {}, 'Draw a flight from ', el('b', {}, LEVEL.start.name), ' to the hut.'),
      el('li', {}, 'Lookouts see up to 4 km, but not through mountains. Keep a ridge between you and them.'),
      el('li', {}, 'Time in view raises the alarm. Climbing burns energy.'),
      el('li', {}, `Bonus: grab the ${LEVEL.shiny.name.toLowerCase()} by ${LEVEL.shiny.where}.`)),
    button('Plan the heist', plan, true));
  panel.querySelector('.btn').classList.add('block');
  frameAll(0);
}
let energyMeter, figures, undo, clear;
function plan() {
  mode = 'plan';
  stopFlight();
  showSight(false); kea.set(null);
  map.getSource('best').setData(empty);
  handle.style.display = '';
  energyMeter = meter('energy', 'Energy'); figures = el('p', { class: 'muted' });
  undo = button('Undo', () => { strokes.pop(); draw(); });
  clear = button('Clear', () => { strokes = []; draw(); });
  show(true,
    el('h2', {}, 'Plan the flight'),
    el('p', { class: 'hint' }, 'Drag the kea to draw, or tap the map to add points. The dashed leg to the hut is flown for you. Read the contours: what can each lookout see?'),
    energyMeter.node, figures,
    el('div', { class: 'row' }, undo, clear, button('Fly', () => launch(), true)));
  draw();
  if (!strokes.length) { frameAll(); if (innerWidth < 800) note('Drag the kea to draw, or tap the map', 5000); }
}
function addPoint(p) {
  if (!grid.inside(p)) { note('That’s outside today’s patch'); return; }
  strokes.push([p]); draw();
}
function draw() {
  const line = route(), features = [lineOf([line.at(-1), LEVEL.hut.p], { kind: 'last' })];
  if (line.length > 1) features.push(lineOf(line, { kind: 'drawn' }));
  map.getSource('plan').setData({ type: 'FeatureCollection', features });
  handleMarker.setLngLat(line.at(-1));
  if (mode !== 'plan') return;
  const used = cost(grid, fullRoute()) / LEVEL.energy;
  energyMeter.set(1 - used, used > 1 ? 'None' : percent(1 - used), used > 1);
  figures.textContent = used > 1 ? 'Too much flying: this kea won’t make the hut.' : `${distance(length(fullRoute()))} · energy left at the hut`;
  undo.disabled = clear.disabled = !strokes.length;
}

// ---- The flight ----
let raf = 0, cleanUp = null;
function stopFlight() { cancelAnimationFrame(raf); raf = 0; cleanUp?.(); cleanUp = null; }

async function launch() {
  if (mode !== 'plan') return;
  mode = 'fly'; tries++;
  const line = fullRoute();
  show(true, el('p', { class: 'muted' }, 'The lookouts are settling in…'));
  try { await looking; } catch { mode = 'plan'; note('Something went wrong. Reload the page to try again.', 0); return; }
  const flight = fly(grid, seen, LEVEL, line);
  const count = Math.max(200, Math.min(900, Math.round(flight.length / 12)));
  const samples = Array.from({ length: count + 1 }, (_, i) => { const d = (i / count) * flight.length, p = pointAlong(line, d); return { d, p, h: grid.height(p) }; });
  const path = makePath(samples, line);
  panel.hidden = true; handle.style.display = 'none'; tilt.hidden = true;
  map.getSource('plan').setData(empty);
  const progress = addRouteLayers(map, path);
  map.moveLayer('kea');
  for (const id of ['fly-dot', 'fly-glow']) map.setLayoutProperty(id, 'visibility', 'none');
  const handlers = ['dragPan', 'scrollZoom', 'dragRotate', 'touchZoomRotate', 'touchPitch', 'doubleClickZoom', 'keyboard', 'boxZoom'];
  for (const k of handlers) map[k].disable();
  map.setCenterClampedToGround(false);
  const alarm = meter('alarm', 'Alarm'), energy = meter('energy', 'Energy');
  let skip = false;
  hud.replaceChildren(alarm.node, energy.node, el('button', { class: 'btn', type: 'button', onclick: () => { skip = true; } }, 'Skip to the end'));
  hud.hidden = false;
  cleanUp = () => {
    for (const id of ['fly-route', 'fly-glow', 'fly-dot']) if (map.getLayer(id)) map.removeLayer(id);
    if (map.getSource('fly-dot')) map.removeSource('fly-dot');
    for (const k of handlers) map[k].enable();
    map.setCenterClampedToGround(true);
    hud.hidden = true; panel.hidden = false; tilt.hidden = false; danger.style.opacity = 0;
    spots.forEach((s) => s.classList.remove('sees'));
  };
  // The bird over the ground: smoothed, so it glides across gullies instead of dropping in.
  const altitude = (x) => { let s = 0; for (let k = -4; k <= 4; k++) s += path.at(x + k * 30).h; return Math.max(s / 9, path.at(x).h) + RULES.hug; };
  // The flight's own zoom: closer on a wide screen, where the same view takes in more.
  const zoom = innerWidth > innerHeight ? 14.5 : 14.1, overview = { ...cameraNow() };
  // Tilted as far as 60° while the camera keeps clear of the hills behind the kea, easing
  // over to look from higher up where they would stand in the way.
  const pitches = clearPitches(path, zoom);
  const follower = (x) => { const u = clamp(x / path.L, 0, 1) * (pitches.length - 1), i = Math.min(pitches.length - 2, Math.floor(u)); return { center: path.centreAt(x), zoom, pitch: lerp(pitches[i], pitches[i + 1], u - i), bearing: path.bearing(x), elevation: path.lift(x) }; };
  const place = (x, t, extra = {}) => {
    const p = path.dotAt(x), a = path.dotAt(Math.max(0, x - 60)), b = path.dotAt(Math.min(path.L, x + 60)), kx = Math.cos(path.lat0 * Math.PI / 180);
    const heading = (Math.atan2((b[0] - a[0]) * kx, b[1] - a[1]) * 180) / Math.PI, turn = ((((path.bearing(Math.min(path.L, x + 150)) - path.bearing(Math.max(0, x - 150))) % 360) + 540) % 360) - 180;
    const rise = altitude(x + 60) - altitude(x - 60);
    // Drawn far larger than life, so lifted to keep its wings out of the slope.
    const size = 46 * (40_075_016.686 * kx) / (512 * 2 ** map.getZoom());
    kea.set({ p, alt: altitude(x) + size * 0.55, heading, bank: clamp(turn / 60, -0.7, 0.7), climb: clamp(Math.atan2(rise, 120) * 0.7, -0.6, 0.6), flap: t * (rise > 0 ? 13 : 8), ...extra });
  };
  kea.set(null); place(0, 0);
  if (!reducedMotion) { map.jumpTo(follower(0)); await settled(map, 5000); if (mode !== 'fly') return; }
  showSight(true);
  const E = path.E, seconds = clamp(12 + (path.L / 1000) * 2.4, 16, 34), last = flight.steps.length - 1;
  let clock = -1.2, then = performance.now(), told = 0, shiny = false;
  await new Promise((done) => {
    const tick = (now) => {
      if (mode !== 'fly') return;
      clock += Math.min(0.1, (now - then) / 1000); then = now;
      const u = clamp(clock / seconds, 0, 1), x = Math.min(flight.flown, path.xAt(E * lerp(u, smooth(u), 0.25)));
      const step = flight.steps[Math.min(last, Math.round(x / RULES.step))], who = step.who;
      if (!reducedMotion) map.jumpTo(follower(x));
      const rays = LEVEL.lookouts.filter((_, i) => who & (1 << i)).map((l) => [l.p, grid.height(l.p) + RULES.eye + 20]);
      place(x, clock, { rays }); progress(x);
      alarm.set(step.alarm, percent(step.alarm)); energy.set(step.energy, percent(step.energy));
      danger.style.opacity = who ? 0.35 + 0.65 * step.alarm : 0;
      spots.forEach((s, i) => s.classList.toggle('sees', !!(who & (1 << i))));
      if (who & ~told) { const i = LEVEL.lookouts.findIndex((_, k) => (who & ~told) & (1 << k)); told |= 1 << i; note(`${LEVEL.lookouts[i].name}: “Is that a kea?”`); }
      if (!shiny && flight.shinyAt != null && x >= flight.shinyAt) { shiny = true; note(`${LEVEL.shiny.name} pinched!`); }
      if (skip || x >= flight.flown - 0.5) { done(); return; }
      raf = requestAnimationFrame(tick);
    };
    raf = requestAnimationFrame(tick);
  });
  if (mode !== 'fly') return;
  if (!skip) {
    // Home: once around the hut with the boot. Caught or worn out: a moment to take it in.
    const home = flight.end === 'home', from = performance.now(), base = grid.height(LEVEL.hut.p);
    note(home ? 'Got the boot!' : flight.end === 'spotted' ? 'Busted!' : 'Out of puff!');
    await new Promise((done) => {
      const tick = (now) => {
        const t = (now - from) / 1000, k = Math.min(1, t / 0.8);
        if (home) {
          const turn = t * 1.7, r = 130 * k, lat = LEVEL.hut.p[1];
          kea.set({ p: [LEVEL.hut.p[0] + (Math.sin(turn) * r) / (111_320 * Math.cos((lat * Math.PI) / 180)), lat + (Math.cos(turn) * r) / 111_320], alt: base + 210, heading: (turn * 180) / Math.PI + 90, bank: 0.15, flap: t * 11, boot: true });
        } else place(flight.flown, 0, { flap: 0.5 });
        if (t > (home ? 3.6 : 1.8) || skip || mode !== 'fly') { done(); return; }
        raf = requestAnimationFrame(tick);
      };
      raf = requestAnimationFrame(tick);
    });
  }
  if (mode !== 'fly') return;
  stopFlight();
  result(flight, line, overview);
}
/** The steepest clear look along the flight, at even steps, smoothed. */
function clearPitches(path, zoom) {
  const n = 120, lat = (path.lat0 * Math.PI) / 180, away = (1.5 * map.getContainer().clientHeight * 40_075_016.686 * Math.cos(lat)) / (512 * 2 ** zoom);
  const clear = (x, pitch) => {
    const c = path.centreAt(x), b = (path.bearing(x) * Math.PI) / 180, tilted = (pitch * Math.PI) / 180, base = path.lift(x);
    for (let t = 0.12; t <= 1.001; t += 0.08) {
      const back = away * t * Math.sin(tilted), p = [c[0] - (Math.sin(b) * back) / (111_320 * Math.cos(lat)), c[1] - (Math.cos(b) * back) / 111_320];
      if (grid.height(p) + 90 * t > Math.max(base, path.at(x).h) + away * t * Math.cos(tilted)) return false;
    }
    return true;
  };
  const raw = Array.from({ length: n + 1 }, (_, i) => { let pitch = 60; while (pitch > 20 && !clear((i / n) * path.L, pitch)) pitch -= 4; return pitch; });
  const low = raw.map((_, i) => Math.min(...raw.slice(Math.max(0, i - 6), i + 7)));
  return low.map((_, i) => { let s = 0, w = 0; for (let k = -6; k <= 6; k++) { const g = Math.exp(-(k * k) / 18); s += low[clamp(i + k, 0, n)] * g; w += g; } return s / w; });
}
const cameraNow = () => ({ center: map.getCenter(), zoom: map.getZoom(), bearing: map.getBearing(), pitch: map.getPitch() });

// ---- How it went ----
/** The flown line in pieces, by whether anyone saw it. */
function pieces(line, flight) {
  const out = [];
  let from = 0;
  for (let i = 1; i < flight.steps.length; i++) {
    const kind = flight.steps[i].who ? 'seen' : 'hidden', next = flight.steps[i + 1];
    if (next && (next.who ? 'seen' : 'hidden') === kind) continue;
    const a = flight.steps[from].d, b = flight.steps[i].d, pts = [];
    for (let d = a; d < b; d += 30) pts.push(pointAlong(line, d));
    out.push(lineOf([...pts, pointAlong(line, b)], { kind }));
    from = i;
  }
  return { type: 'FeatureCollection', features: out };
}
function result(flight, line, camera) {
  mode = 'result';
  note(''); kea.set(null); showSight(true);
  map.getSource('plan').setData(pieces(line, flight));
  map.jumpTo(camera);
  const home = flight.end === 'home', worst = flight.by.indexOf(Math.max(...flight.by));
  const title = home ? ['', 'Got away with it', 'Slick work', 'Legendary heist'][flight.stars] : flight.end === 'spotted' ? 'Busted!' : 'Out of puff';
  const story = home ? `You made off with ${LEVEL.prize}${flight.shinyAt != null ? ` and the ${LEVEL.shiny.name.toLowerCase()}` : ''}.`
    : flight.end === 'spotted' ? `${LEVEL.lookouts[worst].name} had you in view for ${distance(flight.by[worst])} and raised the alarm.`
      : `The kea ran out of energy ${distance(flight.length - flight.flown)} short of the hut.`;
  const rows = [['Out of sight', percent(flight.hidden), flight.parts[0]], ['Energy left', percent(flight.energy), flight.parts[1]], [LEVEL.shiny.name, flight.shinyAt != null ? 'grabbed' : 'left behind', flight.parts[2]]];
  const bestNote = el('p', { class: 'muted', hidden: true });
  const bestButton = button('Best route', () => {
    bestButton.disabled = true; bestButton.textContent = 'Looking…';
    setTimeout(() => {
      best ||= bestFlight(grid, seen, LEVEL);
      if (mode !== 'result') return;
      map.getSource('best').setData(lineOf(best.line));
      bestNote.textContent = flight.score > best.flight.score ? `You beat our best route (${best.flight.score}, in blue).` : `Our best route, in blue, scores ${best.flight.score}.`;
      bestNote.hidden = false; bestButton.textContent = 'Best route';
    }, 30);
  });
  show(false,
    el('h2', {}, title),
    home && el('div', { class: 'stars', role: 'img', 'aria-label': `${flight.stars} of 3 stars` }, '★'.repeat(flight.stars), el('span', {}, '★'.repeat(3 - flight.stars))),
    el('p', {}, story),
    home && el('table', { class: 'score' }, el('tbody', {}, rows.map(([a, b, c]) => el('tr', {}, el('td', {}, `${a}: ${b}`), el('td', {}, c))), el('tr', {}, el('td', {}, `Try ${tries}`), el('td', {}, `${flight.score} / 1,000`)))),
    el('p', { class: 'muted' }, 'Amber: ground the lookouts can see. Red: where they saw you.'),
    bestNote,
    el('div', { class: 'row' }, button('Change route', plan, true), bestButton),
    el('div', { class: 'row' }, el('a', { class: 'btn', href: `/#map=13.5/${LEVEL.hut.p[1]}/${LEVEL.hut.p[0]}/0/55` }, `Explore ${LEVEL.hut.name}`)),
    home && el('p', { class: 'muted', style: 'margin:12px 0 0' }, 'Real kea are endangered: enjoy them, but never feed them, and keep your boots inside.'));
  frameAll();
}

start().catch((e) => {
  console.error(e);
  show(false, el('h1', {}, 'Kea Heist'), el('p', {}, 'The mountains didn’t load. Check your connection and try again.'), button('Try again', () => location.reload(), true));
});
