// Razorback Maps on the web: the app's map in a browser.
//
// Speed, from the app and the old website's measurements:
// - MapLibre's terrain and imagery tile LOD as the old website tuned it, the
//   drawing buffer sized to a pixel budget (sharper when close), never resized
//   at the start of a gesture, and no antialiasing or alpha.
// - Overview imagery for zooms 5–12 from immutable, cached files; tiles that
//   leave the view are cancelled, not left holding download slots.
// - Data overlays fetched nearest-centre first and drawn once per batch;
//   routing, elevation and search on worker threads.
// - Camera saved in an idle callback, not on every move.
import config from './config.js';
import { Map as MapLibre, setWorkerUrl, addProtocol, getVersion, setMaxParallelImageRequests, ScaleControl, AttributionControl, config as maplibreConfig } from '/vendor/maplibre-gl-6.16.0-p2/maplibre-gl.mjs';
import { sharpGround } from './drape.js';
import { build, GROUPS, sky, hatch, shown, grade, NZ_BOUNDS, COVER, aerialTiles } from './style.js';
import { START as A_COLOUR, END as B_COLOUR } from './chart.js';
import { install as installOverview, loadOverview, loadGapIndex } from './overview.js';
import { attach as attachOverlays } from './overlays.js';
import { install as installVector, attach as attachVector, bytes as vectorBytes } from './vector.js';
import { data as dataWorker } from './workers.js';
import { attach as attachLabels } from './labels.js';
import { attach as attachPlanner } from './planner.js';
import { attach as attachSearch } from './search.js';
import { attach as attachTrackpad } from './trackpad.js';
import { Sheet } from './sheet.js';
import { showNear } from './near.js';
import { SidePanel } from './side.js';
import { walkLineOf } from './details.js';
import { chain } from '../core/geo.js';
import { parse as parseNames, nameAt, MIN_ZOOM as NAMES_ZOOM } from '../core/printed-names.js';
import { openWalk, openTrack, openHut, openHunting, openTeAraroa, openTeAraroaPlace, openTeAraroaStop, openTeAraroaShop, pickOnTeAraroa } from './details.js';
import * as teAraroa from './te-araroa.js';
import { attach as attachField } from './field.js';
import { addFoodImages } from './food.js';
import { attach as attachSteep, steepKey, steepToggle } from './steep.js';
import { addHutImages, addHutRing, nameOffset, HUT_ICONS, hutKeys } from './huts.js';
import { walkFor } from '../core/walks.js';
import { el, icon, store, toast } from './ui.js';
import { dataUrl } from './data-url.js';

// A walk, hut or Te Araroa page's text: folded in one small closed row at its panel's foot
// (a region's or walks-near page's text is its whole panel). css/map.css keeps it off the map while the map loads.
{
  const b = document.body.dataset, text = document.getElementById('place-text');
  if (text && b.panel && b.panel !== 'region' && b.panel !== 'near') {
    const fold = document.createElement('details'), more = document.createElement('summary');
    fold.className = 'place-more';
    more.textContent = `More about this ${b.panel === 'te-araroa' ? 'section' : b.panel}`;
    fold.append(more, ...text.childNodes);
    text.append(fold);
  }
}

setWorkerUrl('/vendor/maplibre-gl-6.16.0-p2/maplibre-gl-worker.mjs');
installOverview({ addProtocol });
installVector({ addProtocol });
// Route following reads the map's own vector tiles (one download each).
dataWorker.serve('vector', ({ z, x, y }) => vectorBytes(z, x, y));
loadOverview();
loadGapIndex();
// Imagery, terrain and the app's overview tiles all come over HTTP/2: more requests
// in flight than MapLibre's default 16 shortens the first full view.
try { setMaxParallelImageRequests(24); } catch { /* older engines */ }
// While the map moves (every pan, zoom and fly), MapLibre allows only 8 image
// requests in flight, which is when new tiles are wanted most: at about 0.4 s for
// a tile LINZ has not served lately, that is some 20 tiles a second against the
// 100-150 of a tilted view. The same 24 as a still map.
maplibreConfig.MAX_PARALLEL_IMAGE_REQUESTS_PER_FRAME = 24;
// Ahead of the detailed imagery: 3D terrain (the ground's heights decide which
// imagery tiles a tilted view needs) and the coarse cover layers' few tiles (style.js
// COVER: blurred imagery at once in a place not yet seen, where MapLibre has no
// coarser tile of its own to stretch). MapLibre's queue is otherwise first come,
// first served, leaving both behind a whole view of imagery (patched, PATCHES.md).
maplibreConfig.IMAGE_REQUEST_PRIORITY = (request) => request.url.includes('pipeline=terrain-rgb') || request.url.endsWith(COVER);

const $ = (id) => document.getElementById(id);
const dark = matchMedia('(prefers-color-scheme: dark)');
/** A finger (touch) or a mouse: tap targets are sized for it. */
const coarse = matchMedia('(pointer: coarse)').matches;
const reducedMotion = matchMedia('(prefers-reduced-motion: reduce)').matches;
const DEFAULTS = { base: 'aerial', natural: true, trees: false, threeD: true, relief: 1, names: true, peaks: true, roads: true, tracks: true, huts: true, contours: false, hunting: false, teAraroa: false, waypoints: true };
const settings = { ...DEFAULTS, ...store.get('settings', {}) };
// Te Araroa was on by default (saved with the rest of the settings): off, once, for everyone.
if (!store.get('taDefaultOff')) { settings.teAraroa = false; store.set('taDefaultOff', 1); if (store.get('settings')) store.set('settings', settings); }
// The Satellite map (Esri's World Imagery as the whole map) is no longer offered: a saved
// choice of it opens as LINZ aerial, whose gaps Esri still fills (build ESRI_IMAGERY=1).
if (settings.base === 'satellite') settings.base = 'aerial';
// The aerial map has its terrain (3D) and NZ Topo is flat, as in the apps: no switch between them.
settings.threeD = settings.base !== 'topo';
const saveSettings = () => store.set('settings', settings);
/** Where NZ Topo changes from Topo250 to Topo50: the chosen map zoom, or LINZ's own. */
let autoTopoSwitch = 11.5;
const topoSwitch = () => (Number.isFinite(settings.topoSwitch) ? settings.topoSwitch : autoTopoSwitch);

// ---- Pixel budget (the old website's RidgePerformance.pixelRatio) ----
const memory = navigator.deviceMemory || 8, saveData = !!navigator.connection?.saveData;
const lowPower = memory <= 2 || saveData;
// ?promo: pictures for the website (tools/promo-shots.mjs): no controls, drawn at the
// screen's full density with imagery tiles to match, no fades.
const promo = /[?&]promo\b/.test(location.search);
if (promo) document.body.classList.add('promo');
let sharp = false;
// A phone: a small, dense screen. Its drawing buffer is small enough to draw at up to
// 3× at every zoom, and its imagery is asked for a zoom finer (below).
const phone = !lowPower && (devicePixelRatio || 1) >= 2 && innerWidth * innerHeight <= 600_000;
// A computer with a wide screen and the memory for it: NZ Topo, a printed map of fine lines, is
// drawn at up to twice the pixels and shrunk to fit, from tiles never stretched past their own size.
const wideTopo = !lowPower && !phone && memory > 4 && Math.max(screen.width, innerWidth) >= 1200;
// Not where that made the map slow to move in the last week (see `watch`, below).
let topoSlow = Date.now() - store.get('topoSlow', 0) < 7 * 86_400_000;
function pixelRatio(zoom) {
  if (promo) return Math.min(devicePixelRatio || 1, 4);
  if (zoom >= 15.3) sharp = true; else if (zoom < 14.7) sharp = false;
  const dpr = devicePixelRatio || 1, w = innerWidth, h = innerHeight;
  if (lowPower) return 1;
  if (settings.base === 'topo' && wideTopo) {
    // Up to 20 million pixels (a 3440×1440 screen gets 2×); where that leaves little over the screen's own, just those.
    const most = Math.sqrt(20_000_000 / (w * h)), want = Math.min(Math.max(2, dpr), 3, most);
    return want >= dpr * 1.25 && !topoSlow ? want : Math.max(1, Math.min(dpr, most));
  }
  if (settings.base === 'topo') return Math.max(1, Math.min(dpr, 3, Math.sqrt(8_000_000 / (w * h))));
  if (phone) return Math.max(1, Math.min(dpr, 3, Math.sqrt(6_000_000 / (w * h))));
  // A computer: the screen's density up to 2×, within a budget of drawn pixels (a
  // 1440×900 screen gets 2× at every zoom; a 2560×1440 one 1.5× zoomed out, 1.9× close in).
  return Math.max(1, Math.min(dpr, 2, Math.sqrt((sharp ? 14_000_000 : 8_000_000) / (w * h))));
}

// ---- Where to start: a link, else where you were, else Aoraki ----
function parseView(hash) {
  const m = /(?:^#|&)(?:map=)?(\d+(?:\.\d+)?)\/(-?\d+(?:\.\d+)?)\/(-?\d+(?:\.\d+)?)(?:\/(-?\d+(?:\.\d+)?))?(?:\/(\d+(?:\.\d+)?))?/.exec(hash);
  if (!m) return null;
  const [zoom, lat, lng, bearing = 0, pitch = 0] = m.slice(1).map((v) => (v == null ? undefined : +v));
  if (!(lat < -28 && lat > -53 && lng > 160 && lng < 185)) return null;
  return { zoom, center: [lng, lat], bearing: bearing || 0, pitch: pitch || 0 };
}
const START = { center: [170.105, -43.7], zoom: 11.7, bearing: -18, pitch: 62 };
// A walk, hut or Te Araroa page (lib/seo-pages.mjs) starts on its place.
const pageView = parseView(`#${document.body.dataset.view || ''}`);
const view = parseView(location.hash) || pageView || store.get('view', null) || START;

async function main() {
  if (!webglSupported()) { $('map-status').hidden = false; $('map-status').textContent = 'Your browser can’t show the 3D map (WebGL is turned off or unsupported). Try an up-to-date Chrome, Edge, Firefox or Safari.'; return; }
  const topography = await fetch(dataUrl('/data/topography-style.json')).then((r) => r.json());
  // NZ Topo at about one map pixel per screen pixel: a full zoom finer on 2-3x
  // screens (128), half a zoom on 1.5x ones (180); about 4x and 2x the tiles.
  const dpr = devicePixelRatio || 1;
  const topoSize = lowPower ? 256 : dpr >= 1.75 ? 128 : dpr >= 1.3 ? 180 : 256;
  // LINZ's own switch from Topo250 to Topo50 (its zoom-13 tiles) at this tile size: the
  // default for "Topo50 from zoom" (a raster source asks for round(zoom + log2(512 / size))).
  autoTopoSwitch = Math.round((12.5 - Math.log2(512 / topoSize)) * 10) / 10;
  const promoSize = promo ? Math.max(64, Math.round(256 / Math.min(dpr, 4))) : undefined;
  // Aerial imagery to match the screen too: a 2–3× screen, a phone's or a computer's, asks for
  // tiles a zoom finer than a 1× one (as NZ Topo does).
  const imageSize = promoSize || (topoSize < 256 ? topoSize : undefined);
  // On a wide screen, half a zoom finer again (after the lines above: the aerial imagery and the switch stay as they are).
  const fineSize = !wideTopo ? topoSize : dpr >= 1.3 ? 128 : 180;
  const style = build({ topography, settings, dark: dark.matches, topoSize: promoSize || fineSize, topoSwitch: topoSwitch(), imageSize });
  const map = new MapLibre({
    container: 'map',
    style,
    // Checked in ?promo, which our own tools use, not on every visit: it takes a third of a second.
    validateStyle: promo,
    center: view.center, zoom: view.zoom, bearing: view.bearing,
    pitch: settings.threeD ? (view.pitch ?? 0) : 0,
    minZoom: 4.5, maxZoom: 19, maxPitch: settings.threeD ? 85 : 0, maxBounds: NZ_BOUNDS,
    // No snapping to north when a turn ends close to it (MapLibre's 7° default).
    bearingSnap: 0,
    pixelRatio: pixelRatio(view.zoom),
    // MapLibre stops at 4096 by default, too few for a 5K or ultrawide screen; pixelRatio() keeps the budget.
    maxCanvasSize: [8192, 8192],
    // Tiles kept after they leave the view, per source, by the device's memory
    // (the app's RAM budget): panning back shows them at once.
    maxTileCacheSize: promo ? 4000 : saveData ? 120 : memory <= 2 ? 160 : memory <= 4 ? 360 : imageSize && !phone ? 1600 : 640,
    maxTileCacheZoomLevels: 8,
    cancelPendingTileRequestsWhileZooming: false,
    centerClampedToGround: true,
    refreshExpiredTiles: false,
    renderWorldCopies: false,
    fadeDuration: promo ? 0 : 150,
    anisotropicFilterPitch: 35,
    attributionControl: false,
    canvasContextAttributes: { antialias: false, alpha: false, preserveDrawingBuffer: false, powerPreference: 'default' },
    // A right-drag (or Ctrl-drag) turns with left and right and tilts with up and down,
    // around the screen's middle, at the same speed wherever the pointer is. MapLibre's
    // default turned the map like a steering wheel around the middle, so a drag that
    // crossed it turned the other way.
    dragRotate: { around: 'center', movement: 'linear' }, pitchWithRotate: true, touchPitch: true,
    locale: { 'NavigationControl.ZoomIn': 'Zoom in', 'NavigationControl.ZoomOut': 'Zoom out' },
  });
  window.bushlineMap = map;
  // Offline: a cover over the map pointing to the app (offline.js).
  import('./offline.js').then((m) => m.watch(map));
  // Drawn images (hunting hatching), added as soon as the style
  // is in, before any tile asks for them; and again if one is ever missing.
  const images = () => {
    if (!map.hasImage('hatch')) { const h = hatch(2); map.addImage('hatch', h.image, { pixelRatio: h.pixelRatio }); }
    addFoodImages(map);
    addHutImages(map);
    addHutRing(map);
  };
  map.on('style.load', images);
  map.on('styleimagemissing', (e) => { if (e.id === 'hatch' || HUT_ICONS.includes(e.id) || e.id === 'hut-ring' || e.id.startsWith('food-')) images(); });
  map.addControl(new ScaleControl({ maxWidth: 100, unit: 'metric' }), 'bottom-left');
  map.addControl(new AttributionControl({ compact: true, customAttribution: '<a href="/about/#credits">Data credits</a>' }), 'bottom-right');

  // ---- Shared context for panels ----
  const sheet = new Sheet($('sheet'), { onClose: () => { side.close(); if (planner.active) planner.close(); select(null); marker(null); } });
  // Beside the side panel on computers: what is picked in a list opens there.
  const side = new SidePanel(sheet);
  const sheetPadding = () => {
    const wide = matchMedia('(min-width: 800px)').matches, s = $('sheet');
    const pad = { top: 70, bottom: 50, left: 70, right: 60 };
    if (!s.hidden) {
      if (wide) {
        // Beside the card, wherever it has been moved to.
        const r = s.getBoundingClientRect();
        if (r.left + r.width / 2 < innerWidth / 2) pad.left = Math.max(pad.left, r.right + 20); else pad.right = Math.max(pad.right, innerWidth - r.left + 20);
      } else pad.bottom += Math.min(s.offsetHeight, innerHeight * 0.6);
    }
    // And beside the panel next to it (a picked Te Araroa section).
    const sp = document.querySelector('.side-panel');
    if (wide && sp && !sp.hidden) {
      const r = sp.getBoundingClientRect();
      if (r.left + r.width / 2 < innerWidth / 2) pad.left = Math.max(pad.left, r.right + 20); else pad.right = Math.max(pad.right, innerWidth - r.left + 20);
    }
    return pad;
  };
  /** The padding a framing still needs beyond the map's own (the panel's cover, below). */
  const extraPadding = () => {
    const pad = sheetPadding(), own = map.getPadding();
    return { top: Math.max(0, pad.top - own.top), bottom: Math.max(0, pad.bottom - own.bottom), left: Math.max(0, pad.left - own.left), right: Math.max(0, pad.right - own.right) };
  };
  // On phones, as the apps' view shift: the map's centre drawn in the middle of the part
  // the panel leaves uncovered (at most 70% covered), following the panel as it moves,
  // so a framed track rises with it. On computers the panel is a card beside the map.
  const covered = () => {
    const s = $('sheet');
    if (s.hidden || matchMedia('(min-width: 800px)').matches) return 0;
    return Math.max(0, innerHeight - s.getBoundingClientRect().top);
  };
  const coverOf = () => Math.round(Math.min(covered(), innerHeight * 0.7));
  // The scale bar rides on the panel's top edge, as in the apps; with the panel up
  // to its full stop (over 70% of the map) it is hidden.
  const scaleBox = document.querySelector('.maplibregl-ctrl-bottom-left');
  // The gradient colours' key, across from it, rides with it.
  const gradientKey = steepKey();
  scaleBox?.after(gradientKey);
  let flying = false, flight = 0;
  const follow = () => {
    if (document.body.classList.contains('promo')) return;
    const raw = covered(), h = coverOf(), own = map.getPadding();
    // Setting the padding would stop a flight part way (a hut left off centre): once it lands, gently.
    if (Math.abs(h - own.bottom) >= 1 && !(flying && map.isMoving())) {
      if (flying) { flying = false; map.easeTo({ padding: { ...own, bottom: h }, duration: 200 }); return; }
      map.setPadding({ ...own, bottom: h });
    } else if (!map.isMoving()) flying = false;
    if (scaleBox) {
      scaleBox.style.transform = raw ? `translateY(${-Math.round(raw)}px)` : '';
      scaleBox.classList.toggle('scale-hidden', raw > innerHeight * 0.7);
      gradientKey.style.transform = scaleBox.style.transform;
      gradientKey.classList.toggle('scale-hidden', raw > innerHeight * 0.7);
    }
  };
  // Each frame while it slides in or out (a transform: no resize to observe).
  sheet.onMove = follow;
  new ResizeObserver(follow).observe($('sheet'));
  new MutationObserver(follow).observe($('sheet'), { attributes: true, attributeFilter: ['hidden'] });
  addEventListener('resize', follow);
  // A camera move keeps the padding it started with: the panel's, again, once it ends.
  map.on('moveend', follow);
  const geo = (type, data) => map.getSource(type)?.setData(data);
  let selected = null, part = null;
  function drawSelection() {
    const features = (selected || []).map((l) => ({ type: 'Feature', properties: { dim: !!part }, geometry: { type: 'LineString', coordinates: l } }));
    if (part) features.push({ type: 'Feature', properties: { dim: false }, geometry: { type: 'LineString', coordinates: part } });
    geo('selection', { type: 'FeatureCollection', features });
  }
  const steep = attachSteep(map, gradientKey);
  function select(lines) { selected = lines; part = null; steep.set(null); drawSelection(); range(null); }
  /** A section measured on the profile: A and B on the map, the rest of the line dimmed. */
  function range(r) {
    part = r?.part?.length > 1 ? r.part : null;
    steep.span(part ? r.span : null);
    drawSelection();
    geo('range', { type: 'FeatureCollection', features: r ? [['A', A_COLOUR, r.a], ['B', B_COLOUR, r.b]].map(([label, color, p]) => ({ type: 'Feature', properties: { label, color }, geometry: { type: 'Point', coordinates: p } })) : [] });
  }
  // The ring round the hut whose page is open: on the hut as the map has it, within 150 m of the
  // page's place (LINZ's and search's differ), once its tiles are in; its name moves clear of it.
  let ringed = null;
  function ring(point, name = '') {
    ringed = point;
    drawRing();
    if (map.getLayer('nz-huts-label')) map.setLayoutProperty('nz-huts-label', 'text-offset', nameOffset(point ? name : ''));
  }
  function drawRing() {
    let at = ringed;
    if (at) {
      const k = Math.cos((at[1] * Math.PI) / 180), away = (c) => Math.hypot((c[0] - at[0]) * k, c[1] - at[1]) * 111320;
      const near = map.querySourceFeatures('ridgeline-tracks', { sourceLayer: 'pois', filter: ['any', ['==', ['get', 'building'], 'hut'], ['==', ['get', 'amenity'], 'bivouac']] })
        .filter((f) => f.geometry.type === 'Point').map((f) => f.geometry.coordinates).sort((a, b) => away(a) - away(b))[0];
      if (near && away(near) <= 150) at = near;
    }
    const key = String(at);
    if (key !== drawRing.at) { drawRing.at = key; geo('hut-ring', { type: 'FeatureCollection', features: at ? [{ type: 'Feature', properties: {}, geometry: { type: 'Point', coordinates: at } }] : [] }); }
  }
  map.on('idle', () => { if (ringed) drawRing(); });
  // One point ([lon, lat]), or several as [{ p, colour }] (Compare's cursor on each line).
  function marker(p) { const list = !p ? [] : typeof p[0] === 'number' ? [{ p }] : p; geo('marker', { type: 'FeatureCollection', features: list.map(({ p, colour }) => ({ type: 'Feature', properties: colour ? { colour } : {}, geometry: { type: 'Point', coordinates: p } })) }); }
  /** Frames a box beside the panel: worked out flat, then tilted (a pitched fit
   * around a half-screen sheet would zoom far out). */
  let fitting = 0;
  function fitBox(b) {
    clearTimeout(flight);
    // While the panel slides in, the map's centre moves with it, which would stop this move
    // part way (a route opened on a phone was left half framed): framed once it is up.
    clearTimeout(fitting);
    if (sheet.motion) { fitting = setTimeout(() => fitBox(b), 60); return; }
    // What the panel's cover leaves to frame in (the map's own padding counts already).
    follow();
    const padding = extraPadding(), pitch = settings.threeD ? Math.min(map.getPitch() || 50, 55) : 0;
    const cam = map.cameraForBounds([[b[0], b[1]], [b[2], b[3]]], { padding, maxZoom: 15, bearing: map.getBearing(), pitch: 0 });
    if (!cam) return;
    // The box's middle at the middle of the map beside the panel, after the tilt (a flat
    // fit's centre, tilted, sinks towards the panel). No padding on the move itself:
    // MapLibre keeps it, and the next fit would count it twice; an offset does not.
    const merc = (lat) => Math.log(Math.tan(Math.PI / 4 + (lat * Math.PI) / 360));
    const midLat = (Math.atan(Math.exp((merc(b[1]) + merc(b[3])) / 2)) - Math.PI / 4) * 360 / Math.PI;
    const offset = [(padding.left - padding.right) / 2, (padding.top - padding.bottom) / 2];
    map.easeTo({ center: [(b[0] + b[2]) / 2, midLat], offset, zoom: Math.max(5, cam.zoom - (pitch ? 0.35 : 0)), bearing: map.getBearing(), pitch, duration: reducedMotion ? 0 : 900 });
  }
  function fit(line) { let w = 180, s = 0, e = 0, n = -90; for (const [x, y] of line) { w = Math.min(w, x); e = Math.max(e, x); s = Math.min(s, y); n = Math.max(n, y); } fitBox([w, s, e, n]); }
  /** The offset that puts [p] itself at [offset] from the middle. Beside a panel the map's centre is
   * other ground: a hut on a ridge would sit above its place by how much higher it stands. */
  function onItsGround(p, [x, y]) {
    const pitch = map.getPitch() * Math.PI / 180, turn = map.getBearing() * Math.PI / 180, height = (q) => map.queryTerrainElevation(q) ?? NaN;
    const world = 512 * 2 ** map.getZoom(), lat = p[1] * Math.PI / 180, perMetre = world / 40030228.88 / Math.cos(lat), here = height(p);
    let down = y;
    for (let i = 0; i < 4; i++) {
      const dx = -x, dy = -down / Math.cos(pitch), east = dx * Math.cos(turn) - dy * Math.sin(turn), south = dx * Math.sin(turn) + dy * Math.cos(turn);
      const up = here - height([p[0] + east / world * 360, p[1] - south / world * 360 * Math.cos(lat)]);
      if (!Number.isFinite(up)) return [x, y];
      down = y + up * perMetre * Math.sin(pitch);
    }
    return [x, down];
  }
  const ctx = {
    side,
    map, sheet, select, fit, fitBox,
    marker: (p, fly) => marker(p),
    range, steep,
    waypointsShown: () => settings.waypoints,
    ring,
    hutsShown: () => settings.base !== 'aerial' || settings.huts,
    /** A leg of a walk: brighter, the rest dimmed (no A and B). */
    part: (pts, span = null) => { part = pts?.length > 1 ? pts : null; steep.span(part ? span : null); drawSelection(); geo('range', { type: 'FeatureCollection', features: [] }); },
    flyTo: function fly(p, zoom, wait = true) {
      // The panel it is for opens first and slides up (as fitBox, below).
      clearTimeout(flight);
      if (wait || sheet.motion) { flight = setTimeout(() => fly(p, zoom, false), wait ? 0 : 60); return; }
      follow();
      const pad = extraPadding();
      map.flyTo({ center: p, zoom, pitch: settings.threeD ? Math.max(map.getPitch(), 45) : 0, offset: [(pad.left - pad.right) / 2, (pad.top - pad.bottom) / 2], duration: reducedMotion ? 0 : 1600, essential: true });
      flying = map.isMoving();
    },
    /** A tapped hut, slid to the middle of the map its page leaves uncovered: the same zoom, tilt and
     * bearing. Left alone when it is there already, or the map is moved before the page is up. */
    centre: function centre(p, wait = true) {
      clearTimeout(flight);
      if (wait || sheet.motion) { flight = setTimeout(() => centre(p, false), wait ? 0 : 60); return; }
      if (!sheet.isOpen || map.isMoving()) return;
      follow();
      const pad = extraPadding(), offset = [(pad.left - pad.right) / 2, (pad.top - pad.bottom) / 2], c = map.project(map.getCenter()), q = map.project(p);
      if (Math.hypot(q.x - c.x - offset[0], q.y - c.y - offset[1]) < 12) return;
      map.easeTo({ center: p, offset: onItsGround(p, offset), duration: reducedMotion ? 0 : 650 });
      flying = map.isMoving();
    },
    openWalk: (guid) => openWalk(ctx, guid),
    openHut: (name, p) => openHut(ctx, name, p),
    openTeAraroa: (slug = null, options) => openTeAraroa(ctx, slug, options),
    closeDetails: () => { if (!planner.active) sheet.close(); },
    note: (text) => { const n = $('drawing-note'); n.textContent = text || ''; n.hidden = !text; },
    openDrawer: () => openDrawer(),
    closeDrawer: () => closeDrawer(),
  };
  /** Links from the walk, hut and Te Araroa pages: #w=<walk guid>, #h=<lat>,<lon>,<name>,
   * #ta=<section slug>. */
  function openLinked(hash) {
    let m;
    if ((m = /[#&]w=([0-9a-f-]{36})\b/.exec(hash))) openWalk(ctx, m[1]);
    // "trail": the whole trail (its page, /te-araroa/).
    else if ((m = /[#&]ta=([a-z0-9-]+)/.exec(hash))) openTeAraroa(ctx, m[1] === 'trail' ? null : m[1]);
    // A region's page: its own text is the panel (the map starts on the region).
    else if ((m = /[#&]rg=([a-z0-9-]+)(?:\/(-?[\d.]+),(-?[\d.]+),(-?[\d.]+),(-?[\d.]+))?/.exec(hash)) && document.body.dataset.panel === 'region') {
      sheet.open({ kind: 'region', title: document.body.dataset.panelTitle || 'Region', subtitle: 'DOC region', render: () => {} });
      // Its walks and huts framed beside the panel, as a walk's line is.
      if (m[2]) requestAnimationFrame(() => fitBox([+m[2], +m[3], +m[4], +m[5]]));
    }
    // A walks-near page: its walks numbered on the map beside its list (js/map/near.js).
    else if ((m = /[#&]nr=([a-z0-9-]+)(?:\/(-?[\d.]+),(-?[\d.]+),(-?[\d.]+),(-?[\d.]+))?/.exec(hash)) && document.body.dataset.panel === 'near') {
      const box = m[2] ? [+m[2], +m[3], +m[4], +m[5]] : null;
      const subtitle = document.querySelector('#place-text .place-sub')?.textContent || '';
      sheet.open({ kind: 'near', title: document.body.dataset.panelTitle || 'Walks', subtitle, render: (body, alive, { restored } = {}) => {
        // Framed again once the panel has slid up (on phones it covers the lower half).
        let again = 0;
        if (box && !restored) { requestAnimationFrame(() => fitBox(box)); again = setTimeout(() => { if (alive() && !map.isMoving()) fitBox(box); }, 700); }
        const done = showNear(ctx);
        return () => { clearTimeout(again); done(); };
      } });
    }
    else if ((m = /[#&]h=(-?\d+(?:\.\d+)?),(-?\d+(?:\.\d+)?),([^&]*)/.exec(hash))) {
      const p = [+m[2], +m[1]];
      let name = m[3]; try { name = decodeURIComponent(name); } catch { /* as written */ }
      ctx.flyTo(p, 14);
      openHut(ctx, name, p);
    } else return false;
    return true;
  }
  /** A walk, hut or Te Araroa page: its place opened, the page's text last in its panel,
   * and links to other places opened here rather than reloading the map. */
  function openPage() {
    const b = document.body.dataset, text = document.getElementById('place-text');
    // The panel's title is now the page's heading (one per page; js/map/sheet.js).
    text?.querySelector('.place-head h1')?.remove();
    if (text) sheet.attachExtra(text, (p) => p?.kind === b.panel && (!b.panelTitle || p.title === b.panelTitle));
    openLinked(`#${b.open}`);
  }
  // Until the map opens the place, its text stands on its own over the map; × hides it.
  document.querySelector('#place-text .place-close')?.addEventListener('click', () => document.getElementById('place-text')?.classList.add('dismissed'));
  document.addEventListener('click', (e) => {
    const a = e.target.closest?.('#place-text a[data-map]');
    if (!a || e.button !== 0 || e.metaKey || e.ctrlKey || e.shiftKey || e.altKey) return;
    e.preventDefault();
    at = a.dataset.map.replace(/^\//, '');
    history.pushState({ place: at }, '', a.getAttribute('href'));
    openLinked(at);
  });
  // The browser's Back and Forward: the place that address is for, as it was opened.
  const first = document.body.dataset.open ? `#${document.body.dataset.open}` : '';
  let at = first;
  addEventListener('popstate', (e) => {
    const place = e.state?.place || first;
    if (!place || place === at) return;
    at = place;
    if (place === first) sheet.extraPanel = null; // its page's text goes with it again
    openLinked(place);
  });
  if (promo) window.bushlinePromo = {
    walk: (guid) => openWalk(ctx, guid), teAraroa: (slug = null) => openTeAraroa(ctx, slug), sheet, map,
    route: (gpx) => planner.promoGpx(gpx),
    // Saved waypoints redrawn (the pictures put them in this browser's store first), one's card, a hut's page, a ruler.
    waypoints: () => field.render(), waypoint: (id) => field.promo.show(id),
    hut: (name, p) => openHut(ctx, name, p), ruler: (points) => field.promo.ruler(points),
    // The hunting areas at a point (as a tap there opens them); false when none are loaded there yet.
    hunting: (lng, lat) => { const areas = overlays.huntingAt({ lng, lat }); if (areas.length) openHunting(ctx, areas); return areas.length > 0; },
    // A view as in the address (zoom/lat/lng/bearing/pitch), set after a panel has framed its line.
    // Its centre in the middle of the map above an open panel, as the app frames it.
    view: (v) => {
      const [zoom, lat, lng, bearing = 0, pitch = 0] = v.split('/').map(Number);
      const panel = document.querySelector('[data-promo-panel]') || ($('sheet').hidden ? null : $('sheet'));
      const top = panel ? panel.getBoundingClientRect().top : innerHeight;
      map.jumpTo({ zoom, center: [lng, lat], bearing, pitch, padding: { top: 0, left: 0, right: 0, bottom: Math.max(0, innerHeight - top) } });
    },
  };
  const overlays = attachOverlays(map, () => settings);
  // Te Araroa: its line and kilometres, loaded the first time its layer is on.
  let teAraroaLoaded = false;
  const syncTeAraroa = () => {
    if (teAraroaLoaded || !shown('te-araroa', settings)) return;
    teAraroaLoaded = true;
    teAraroa.load().then((d) => {
      const f = teAraroa.features(d);
      const put = () => { map.getSource('te-araroa')?.setData(f.lines); map.getSource('te-araroa-places')?.setData(f.places); map.getSource('te-araroa-food')?.setData(f.stops); map.getSource('te-araroa-names')?.setData(f.names); map.getSource('te-araroa-shops')?.setData(f.shops); };
      if (map.getSource('te-araroa')) put(); else map.once('load', put);
    }).catch(() => { teAraroaLoaded = false; });
  };
  const refreshOverlays = overlays.refresh;
  overlays.refresh = () => { refreshOverlays(); syncTeAraroa(); };
  attachVector(map, () => shown('nz-tracks', settings) || settings.base === 'topo');
  const labels = attachLabels(map, style.metadata.labels);
  ctx.overlays = overlays;
  const planner = attachPlanner(ctx);
  ctx.planner = planner;
  const field = attachField(ctx);
  ctx.field = field;

  // ---- The kea: search and saved routes (the app's drawer) ----
  const cover = $('drawer-cover'), drawerBody = $('drawer-body'), launcher = $('launcher');
  const routesBox = document.createElement('div'), resultsBox = document.createElement('ul');
  resultsBox.className = 'results'; resultsBox.hidden = true;
  drawerBody.append(resultsBox, routesBox);
  const search = attachSearch(ctx, { form: $('search'), results: resultsBox, routes: routesBox });
  function openDrawer() {
    layersPanel.close();
    planner.list(routesBox);
    cover.hidden = false;
    launcher.setAttribute('aria-expanded', 'true');
    search.warm();
    if (matchMedia('(pointer: fine)').matches) search.focus();
  }
  function closeDrawer() { cover.hidden = true; launcher.setAttribute('aria-expanded', 'false'); }
  launcher.addEventListener('click', () => (cover.hidden ? openDrawer() : closeDrawer()));
  $('drawer-close').addEventListener('click', closeDrawer);
  // The map stays usable with the drawer open (pan, zoom); a tap on the map closes it.


  // The map shows once its first tiles are in (MapLibre's load). One request that never
  // ends (a phone's connection stalling) held that back for good, with "Bringing the
  // mountains into view…" over a map that was ready: 12 s after its style, it shows anyway.
  let started = false;
  const start = () => {
    if (started) return;
    started = true;
    $('map-status').hidden = true;
    // Credits collapsed behind the (i), as in the app.
    document.querySelector('.maplibregl-ctrl-attrib')?.classList.remove('maplibregl-compact-show');
    for (const [id, levels, ratio] of [['terrain', lowPower ? 9 : 8, lowPower ? 3 : 3.5], ['aerial', lowPower ? 7 : 6, lowPower ? 3 : 3.5], ['topo', 1, 1], ['topo50', 1, 1]]) {
      try { map.setSourceTileLodParams(levels, ratio, id); } catch { /* older engines */ }
    }
    overlays.refresh();
    openAddress();
    // NZ Topo was drawn on the device for a while (December 2026): what it kept there, up to 80 MB, goes.
    if (typeof caches !== 'undefined') caches.keys().then((all) => all.filter((k) => /^ridgeline-(topo-\d|vector)/.test(k)).forEach((k) => caches.delete(k))).catch(() => {});
    // Tiles just past the edges, loaded ahead (prefetch.js), once the first view is in.
    if (!promo) import('./prefetch.js').then((m) => m.prefetch(map)).catch(() => {});
  };
  map.on('load', start);
  const late = () => setTimeout(() => { if (!started) { console.warn('Map: first tiles still loading after 12 s; shown anyway'); start(); } }, 12_000);
  if (map.isStyleLoaded()) late(); else map.once('style.load', late);
  // The place in the address (a walk, hut or Te Araroa page, or a shared route) opens as
  // soon as the map's style is ready: its data does not wait for the map's first tiles
  // (the map's load event does, many seconds on a phone).
  let addressOpened = false;
  function openAddress() {
    if (addressOpened) return;
    addressOpened = true;
    if (/[#&]r=/.test(location.hash)) planner.openLink(location.hash);
    else if (!openLinked(location.hash) && document.body.dataset.open) openPage();
  }
  if (map.isStyleLoaded()) openAddress(); else map.once('style.load', () => requestAnimationFrame(openAddress));
  map.on('error', (e) => { if (/WebGL|context/i.test(String(e?.error?.message))) toast('The map stopped drawing. Reload the page to continue.', 6000); });
  let loadingTimer = 0;
  map.on('dataloading', () => { clearTimeout(loadingTimer); loadingTimer = setTimeout(() => document.body.classList.add('loading'), 400); });
  map.on('idle', () => { clearTimeout(loadingTimer); document.body.classList.remove('loading'); });

  // The ground's own pictures as sharp as the screen (drape.js), in up to 180 MB on a phone.
  if (!lowPower && !promo) sharpGround(map, phone || memory <= 4 ? 180e6 : 300e6);

  // ---- Drawing buffer: sized at the end of a gesture, never at its start ----
  let ratio = map.getPixelRatio();
  const resize = () => { const next = pixelRatio(map.getZoom()); if (Math.abs(next - ratio) >= 0.08) { ratio = next; map.setPixelRatio(next); } };
  map.on('moveend', resize);
  // NZ Topo at twice the pixels: back to the screen's own when half the frames of a good stretch of moving take over 24 ms.
  if (wideTopo && !topoSlow && !promo) {
    let last = 0, times = [], spent = 0;
    map.on('movestart', () => { last = 0; });
    const watch = () => {
      const now = performance.now(), took = last && now - last;
      last = map.isMoving() && settings.base === 'topo' ? now : 0;
      if (!took || !last) return;
      times.push(took); spent += took;
      if (times.length < 60 && spent < 3000) return; // very slow: fewer will do
      const middle = times.sort((a, b) => a - b)[times.length >> 1];
      times = []; spent = 0;
      if (middle > 24) { topoSlow = true; store.set('topoSlow', Date.now()); map.off('render', watch); }
    };
    map.on('render', watch);
  }
  addEventListener('resize', resize);

  // ---- Camera: saved when the browser is idle ----
  let saveHandle = 0;
  const idle = window.requestIdleCallback || ((f) => setTimeout(f, 250));
  map.on('moveend', () => {
    if (saveHandle) return;
    saveHandle = idle(() => {
      saveHandle = 0;
      const c = map.getCenter(), v = { center: [+c.lng.toFixed(5), +c.lat.toFixed(5)], zoom: +map.getZoom().toFixed(2), bearing: +map.getBearing().toFixed(1), pitch: +map.getPitch().toFixed(1) };
      store.set('view', v);
      if (!/[#&]r=/.test(location.hash)) history.replaceState(history.state, '', `#${v.zoom}/${v.center[1]}/${v.center[0]}/${v.bearing}/${v.pitch}`);
    }, { timeout: 1000 });
  });
  // ---- Coming back to the page ----
  // Phones take the WebGL context from a page left in the background. MapLibre's own
  // restore leaves the imagery dark and garbled, so once the context is lost the page
  // reloads as soon as it is in view again: the view is kept (saved here, and in the
  // address), as are routes. A page restored from the back-forward cache is checked too.
  let contextLost = false;
  const canvas = map.getCanvas();
  canvas.addEventListener('webglcontextlost', () => { contextLost = true; });
  const reloadIfLost = () => {
    if (document.visibilityState !== 'visible') return;
    const gl = canvas.getContext('webgl2') || canvas.getContext('webgl');
    if (!contextLost && !gl?.isContextLost?.()) return;
    contextLost = false;
    const c = map.getCenter(), v = { center: [+c.lng.toFixed(5), +c.lat.toFixed(5)], zoom: +map.getZoom().toFixed(2), bearing: +map.getBearing().toFixed(1), pitch: +map.getPitch().toFixed(1) };
    store.set('view', v);
    if (!/[#&]r=/.test(location.hash)) history.replaceState(history.state, '', `#${v.zoom}/${v.center[1]}/${v.center[0]}/${v.bearing}/${v.pitch}`);
    location.reload();
  };
  canvas.addEventListener('webglcontextrestored', reloadIfLost);
  document.addEventListener('visibilitychange', reloadIfLost);
  addEventListener('pageshow', (e) => { if (e.persisted) reloadIfLost(); });
  addEventListener('hashchange', () => {
    if (/[#&]r=/.test(location.hash)) { planner.openLink(location.hash); return; }
    if (openLinked(location.hash)) return;
    const v = parseView(location.hash);
    if (v) map.jumpTo(v);
  });

  // ---- Taps: route points while drawing; else huts, tracks, hunting areas ----
  // ---- Press and hold (right-click on a computer): the place's card, as the apps' ----
  // Held 0.8 s without moving, as the apps; a pinch, a pan or lifting sooner cancels it.
  const HOLD_MS = 800;
  let hold = null, held = false;
  const canHold = () => cover.hidden && !planner.drawing && !field.busy;
  const pressAt = (x, y) => { const r = map.getCanvas().getBoundingClientRect(); return map.unproject([x - r.left, y - r.top]); };
  const holdEnd = () => { if (hold) { clearTimeout(hold.timer); hold = null; } };
  const container = map.getCanvasContainer();
  container.addEventListener('pointerdown', (e) => {
    holdEnd(); held = false;
    if (e.pointerType === 'mouse' || !e.isPrimary || !canHold()) return;
    hold = { x: e.clientX, y: e.clientY, id: e.pointerId, timer: setTimeout(() => {
      const at = pressAt(hold.x, hold.y); hold = null; held = true;
      navigator.vibrate?.(15);
      field.point([at.lng, at.lat]);
    }, HOLD_MS) };
  });
  container.addEventListener('pointermove', (e) => { if (hold && (e.pointerId !== hold.id || Math.hypot(e.clientX - hold.x, e.clientY - hold.y) > 10)) holdEnd(); });
  for (const t of ['pointerup', 'pointercancel']) container.addEventListener(t, holdEnd);
  map.on('touchstart', (e) => { if (e.originalEvent.touches.length > 1) holdEnd(); });
  map.on('movestart', (e) => { if (e.originalEvent) holdEnd(); });
  // A right-click; a phone's own long-touch menu (Chrome sends it as contextmenu at about
  // 0.5 s) is not shown over the map, and the 0.8 s hold above opens the card instead.
  const touchMenu = (e) => (e.pointerType && e.pointerType !== 'mouse') || hold != null || e.sourceCapabilities?.firesTouchEvents;
  // On a computer, a double-click opens the place's card too (instead of zooming in; the
  // wheel, a pinch on the trackpad and + still zoom).
  map.on('dblclick', (e) => {
    if (!canHold()) return;
    e.preventDefault();
    field.point([e.lngLat.lng, e.lngLat.lat]);
  });
  map.on('contextmenu', (e) => {
    e.preventDefault(); e.originalEvent.preventDefault();
    if (touchMenu(e.originalEvent) || !canHold()) return;
    field.point([e.lngLat.lng, e.lngLat.lat]);
  });

  // Once, after the map has been opened on three different days (as the apps): how to hold it.
  // ?tip=press shows it at once.
  {
    const today = new Date().toISOString().slice(0, 10);
    const days = [...new Set([...store.get('tipDays', []), today])].slice(-3);
    store.set('tipDays', days);
    const forced = new URLSearchParams(location.search).get('tip') === 'press';
    if (forced || (!store.get('tipPress', false) && days.length >= 3)) setTimeout(() => {
      if (!forced && (store.get('tipPress', false) || !canHold() || sheet.isOpen)) return;
      store.set('tipPress', true);
      const touch = matchMedia('(pointer: coarse)').matches;
      toast(el('span', { class: 'tip' }, el('b', {}, touch ? 'Press and hold the map' : 'Double-click the map'), el('br'), 'for a grid reference and height.'), 8000);
    }, forced ? 2500 : 8000);
  }

  map.on('click', (e) => {
    // The touch that held the map open on a place is not also a tap.
    if (held) { held = false; return; }
    if (!cover.hidden) { closeDrawer(); return; }
    // Placing a waypoint or measuring takes the tap.
    if (field.busy && field.tap(e)) return;
    if (planner.drawing) {
      const p = e.point, near = map.queryRenderedFeatures([[p.x - 8, p.y - 8], [p.x + 8, p.y + 8]], { layers: ['waypoints', 'route-line'] });
      if (near.some((f) => f.layer.id === 'waypoints')) return;
      const r = coarse ? 24 : 12, onHut = map.queryRenderedFeatures([[p.x - r, p.y - r], [p.x + r, p.y + r]], { layers: ['nz-huts-dot', 'nz-huts-label'].filter((l) => map.getLayer(l)) }).length > 0;
      if (!onHut && near.some((f) => f.layer.id === 'route-line') && planner.lineTap(e.lngLat)) return;
      planner.tap(e.lngLat);
      return;
    }
    if (field.tap(e)) return;
    // Another open route (blue): it becomes the route shown, the map left where it is.
    const other = planner.otherAt(e);
    if (other) { planner.switchTo(other); return; }
    identify(e);
  });
  function nearestFeature(point, layers, px) {
    const hits = map.queryRenderedFeatures([[point.x - px, point.y - px], [point.x + px, point.y + px]], { layers: layers.filter((l) => map.getLayer(l)) });
    let best = null, bestD = Infinity;
    for (const f of hits) {
      const d = pixelDistance(map, f.geometry, point);
      if (d < bestD) { bestD = d; best = f; }
    }
    return best;
  }
  // The names in NZ Topo's picture, read the first time it is shown.
  let printedNames = null;
  function readNames() {
    if (printedNames || settings.base !== 'topo') return;
    printedNames = [];
    fetch(dataUrl('/data/printed-names.txt')).then((r) => (r.ok ? r.text() : Promise.reject(r.status))).then((t) => { printedNames = parseNames(t); }).catch(() => { printedNames = null; });
  }
  map.on('idle', readNames);
  const printedAt = (l) => (settings.base === 'topo' && printedNames?.length && map.getZoom() >= Math.max(NAMES_ZOOM, topoSwitch()) ? nameAt(printedNames, l, map.getZoom()) : null);
  function identify(e) {
    let point = e.point, lngLat = [e.lngLat.lng, e.lngLat.lat];
    // On the compare page, a track, walk or Te Araroa section tapped on the map joins the
    // comparison (the page stays); anything else opens as usual.
    const comparing = sheet.isOpen && sheet.current?.kind === 'compare';
    const join = async (name, kind, line) => {
      toast(`Adding ${name} to Compare…`);
      let l = [];
      try { l = (await line()) || []; } catch { l = []; }
      if (l.length >= 2) (await import('./compare.js')).add(ctx, { name, kind, line: l }); else toast(`Couldn't find that line. Open ${name} and tap Compare.`, 4000);
    };
    // Tapped while on Te Araroa: Back returns to it (and leaves the map where it is).
    const push = /^te-araroa/.test(sheet.current?.kind || '');
    // On NZ Topo, the tracks and huts of its picture (style.js topoTaps).
    const onTopo = settings.base === 'topo';
    if (onTopo || shown('nz-huts-dot', settings)) {
      const hut = nearestFeature(point, onTopo ? ['topo-huts'] : ['nz-huts-dot', 'nz-huts-label'], onTopo ? 14 : 24);
      if (hut) { const at = hut.geometry.type === 'Point' ? hut.geometry.coordinates : lngLat; openHut(ctx, hut.properties.name || '', at, { push }); ctx.centre(at); return; }
    }
    // A printed name opens its hut, or the track beside it.
    const printed = printedAt(lngLat);
    if (printed?.hut) { openHut(ctx, printed.hut, printed.at, { push }); ctx.centre(printed.at); return; }
    if (printed) { lngLat = printed.at; point = map.project(lngLat); }
    if (shown('te-araroa', settings) && teAraroa.loaded()) {
      const d = teAraroa.loaded();
      // The "Te Araroa" label: its page.
      if (nearestFeature(point, ['te-araroa-name'], 6)) { if (!sheet.current?.overview) openTeAraroa(ctx, null, { push }); return; }
      const shop = nearestFeature(point, ['te-araroa-shops', 'te-araroa-shops-label'], 12);
      if (shop) { const i = shop.properties.i; pickOnTeAraroa(ctx, 'shop', i).then((done) => { if (!done) openTeAraroaShop(ctx, i, { push }); }); return; }
      const food = nearestFeature(point, ['te-araroa-food', 'te-araroa-food-label'], 14);
      if (food) { const i = food.properties.i; pickOnTeAraroa(ctx, 'stop', i).then((done) => { if (!done) openTeAraroaStop(ctx, i, { push }); }); return; }
      const place = nearestFeature(point, ['te-araroa-places'], 12);
      if (place) { const i = place.properties.i; pickOnTeAraroa(ctx, 'place', i).then((done) => { if (!done) openTeAraroaPlace(ctx, i, { push }); }); return; }
      const ta = nearestFeature(point, ['te-araroa', 'te-araroa-option'], 16);
      const other = ta && (onTopo || shown('nz-tracks', settings)) ? nearestFeature(point, onTopo ? ['topo-tracks', 'topo-walks'] : ['nz-tracks', 'doc-walks'], 18) : null;
      // Te Araroa when its line is nearest (it is drawn over the tracks it follows).
      if (ta && (!other || pixelDistance(map, ta.geometry, point) <= pixelDistance(map, other.geometry, point) + 4)) {
        const piece = ta.properties.kind === 'main' ? d.pieces[ta.properties.i] : null;
        const slug = piece ? piece.section : ta.properties.section;
        const sec = comparing ? d.sections.find((x) => x.slug === slug) : null;
        if (sec) { join(`Te Araroa: ${sec.name}`, 'Section', async () => teAraroa.sectionLine(d, sec)); return; }
        const found = piece ? walkFor(longest(ta.geometry), piece.name, overlays.walkLines(), overlays.infos()) : null;
        const at = piece ? teAraroa.kmOn(piece, lngLat) : null, walk = found?.line.guid || null;
        // On the Te Araroa page: beside the list. On a section opened from the map: in its place.
        const onSection = sheet.current?.kind === 'te-araroa' && !sheet.current.overview;
        pickOnTeAraroa(ctx, 'section', slug, { at, walk }).then((done) => { if (!done) openTeAraroa(ctx, slug, { push: push && !onSection, at, walk }); });
        return;
      }
    }
    if (onTopo || shown('nz-tracks', settings)) {
      const track = nearestFeature(point, onTopo ? ['topo-tracks', 'topo-walks'] : ['nz-tracks', 'nz-tracks-label', 'doc-walks', 'doc-walk-names'], 18);
      if (track) {
        const walkName = (guid) => overlays.infos()[guid]?.name || 'Walk';
        if (track.source === 'doc-walks' || track.layer.id === 'doc-walk-names') {
          const guid = track.properties.guid;
          if (comparing) join(walkName(guid), 'Walk', () => walkLineOf(guid)); else openWalk(ctx, guid, { push });
          return;
        }
        const name = (track.properties.name || '').trim();
        let geom = longest(track.geometry);
        // A name is a point (labels.js): the track is the named piece through it.
        if (track.geometry.type === 'Point' && name) {
          const at = track.geometry.coordinates, d = (l) => Math.min(...l.map((p) => (p[0] - at[0]) ** 2 + (p[1] - at[1]) ** 2));
          geom = map.querySourceFeatures('ridgeline-tracks', { sourceLayer: 'streets', filter: ['==', ['get', 'name'], name] }).flatMap((f) => lines(f.geometry)).sort((a, b) => d(a) - d(b))[0] || [at];
        }
        const found = walkFor(geom, name, overlays.walkLines(), overlays.infos());
        // A track on a DOC walk opens the walk; close in (zoom 15), a named section
        // of a large walk opens as itself (the app's DocWalks.CHILD_NAMES).
        const section = found?.named && name && map.getZoom() >= 15 && !sameAsWalk(name, overlays.infos()[found.line.guid]?.name);
        if (found && !section) {
          const guid = found.line.guid;
          if (comparing) join(walkName(guid), 'Walk', () => walkLineOf(guid)); else openWalk(ctx, guid, { push });
          return;
        }
        const pieces = name ? map.querySourceFeatures('ridgeline-tracks', { sourceLayer: 'streets', filter: ['==', ['get', 'name'], name] }).flatMap((f) => lines(f.geometry)) : [geom];
        if (comparing) { join(name || 'Track', 'Track', async () => chain(pieces.length ? pieces : [geom], lngLat)); return; }
        openTrack(ctx, name || 'Track', lngLat, pieces.length ? pieces : [geom], { push, walk: found?.line.guid || null });
        return;
      }
    }
    if (settings.hunting && map.getZoom() >= 7) {
      const areas = overlays.huntingAt(e.lngLat);
      if (areas.length) { openHunting(ctx, areas); return; }
    }
    if (sheet.isOpen && !planner.active) sheet.close();
  }
  const sameAsWalk = (a, b) => !!b && a.toLowerCase() === b.toLowerCase();
  // Pointer cursor over what can be tapped.
  const tappable = ['nz-huts-dot', 'nz-huts-label', 'te-araroa', 'te-araroa-name', 'te-araroa-option', 'te-araroa-places', 'te-araroa-food', 'te-araroa-shops', 'nz-tracks', 'nz-tracks-label', 'doc-walks', 'doc-walk-names', ...GROUPS.topoTaps, 'field-waypoints', 'routes-open-line'];
  for (const l of tappable) {
    map.on('mouseenter', l, () => { if (!planner.drawing) map.getCanvas().style.cursor = 'pointer'; });
    map.on('mouseleave', l, () => { if (!planner.drawing) map.getCanvas().style.cursor = ''; });
  }

  // ---- Map chrome, as the app's ----
  const compass = $('compass'), needle = compass.querySelector('svg');
  const turn = () => { needle.style.transform = `rotate(${-map.getBearing()}deg)`; };
  map.on('rotate', turn); turn();
  // North up; already north, straight down; already that, tilted again (as the apps' compass).
  compass.addEventListener('click', () => {
    const to = Math.abs(map.getBearing()) > 1 ? {} : { pitch: map.getPitch() > 1 || !settings.threeD ? 0 : 58 };
    map.easeTo({ bearing: 0, ...to, duration: reducedMotion ? 0 : 500 });
  });
  function compassSays() {
    compass.title = settings.threeD ? 'Click to face north, again to look straight down, and again to tilt. Drag to tilt and turn the map.' : 'Click to face north. Drag to turn the map.';
    compass.setAttribute('aria-label', settings.threeD ? 'Compass: face north, then look straight down, then tilt' : 'Compass: face north');
  }
  compassSays();
  attachTrackpad(map, { compass, toast, store, tilts: () => settings.threeD });
  // NZ Topo is a flat map, the aerial one has its terrain.
  function setThreeD(on) {
    if (on === settings.threeD) return;
    settings.threeD = on;
    saveSettings();
    map.setTerrain(on ? { source: 'terrain', exaggeration: settings.relief } : null);
    if (on) map.setMaxPitch(85);
    // Flat first, then held there: no way of moving the map tilts NZ Topo.
    else map.once('moveend', () => { if (!settings.threeD) map.setMaxPitch(0); });
    map.easeTo({ pitch: on ? 58 : 0, duration: reducedMotion ? 0 : 600 });
    layersPanel.sync();
    compassSays();
  }
  let watching = null, you = null;
  const inNz = (p) => p[0] > 165 && p[0] < 179.5 && p[1] < -33 && p[1] > -48;
  function stopLocating() {
    navigator.geolocation.clearWatch(watching); watching = null; you = null;
    locate.classList.remove('on'); locate.setAttribute('aria-label', 'Show my location'); geo('you', { type: 'FeatureCollection', features: [] });
  }
  const locate = $('locate');
  locate.addEventListener('click', () => {
    if (watching != null) {
      // Moved away from it: back to it. Already there (or not found yet): off.
      if (you && inNz(you)) { const q = map.project(you), c = map.project(map.getCenter()); if (Math.hypot(q.x - c.x, q.y - c.y) > 60) { map.flyTo({ center: you, zoom: Math.max(map.getZoom(), 13), duration: reducedMotion ? 0 : 800 }); return; } }
      stopLocating(); return;
    }
    if (!navigator.geolocation) { toast('This browser can’t share its location.'); return; }
    let first = true, told = false;
    you = null;
    locate.classList.add('on');
    watching = navigator.geolocation.watchPosition((pos) => {
      const p = you = [pos.coords.longitude, pos.coords.latitude];
      geo('you', { type: 'FeatureCollection', features: [{ type: 'Feature', properties: { accuracy: pos.coords.accuracy }, geometry: { type: 'Point', coordinates: p } }] });
      locate.setAttribute('aria-label', `My location · accuracy about ${Math.round(pos.coords.accuracy)} m`);
      if (first) { first = false; if (inNz(p)) map.flyTo({ center: p, zoom: Math.max(map.getZoom(), 13), duration: reducedMotion ? 0 : 1500 }); else toast('You’re outside New Zealand.'); }
    }, (e) => {
      if (e.code === 1) { toast('Location isn’t allowed for this site. Allow it in the browser’s site settings.', 5000); stopLocating(); return; }
      // Slow to find (indoors, a laptop): it keeps looking.
      if (first && !told) { told = true; toast('Still looking for your location. It is quicker outside, with location services on.', 5000); }
    }, { enableHighAccuracy: true, timeout: 20000, maximumAge: 10000 });
  });
  const layersPanel = layers(map, $('layers-panel'), $('layers-button'), { setThreeD, overlays, labels, resize, closeDrawer, gradient: steepToggle(ctx), redrawWaypoints: () => ctx.field?.render() });
  import('./compare.js').then((m) => m.mapButton(ctx));

  dark.addEventListener('change', () => { map.setSky(sky(dark.matches)); map.setPaintProperty('background', 'background-color', dark.matches ? '#16211d' : '#dfe7e1'); });
  document.addEventListener('keydown', (e) => {
    // The flyover, over all of it, has its own keys.
    if (document.body.matches('.fly-open, .fly-live-open')) return;
    if (e.key === 'Escape') {
      // One thing at a time, the nearest first: what is being typed in, then what is on top.
      const box = e.target.closest?.('input, textarea, select');
      if (box && !cover.contains(box) && box.type !== 'checkbox' && box.type !== 'range') box.blur();
      else if (!cover.hidden) closeDrawer();
      else if (!$('layers-panel').hidden) layersPanel.close();
      else if (planner.drawing && sheet.current?.kind === 'route') planner.finish();
      else if (side.isOpen && side.root.contains(document.activeElement)) side.back();
      else sheet.close();
      return;
    }
    const typing = e.target.matches('input:not([type=checkbox]):not([type=range]), textarea, select');
    if (typing) return;
    if ((e.ctrlKey || e.metaKey) && e.key === 'z') { e.preventDefault(); planner.undo(); }
    else if ((e.key === 'Delete' || e.key === 'Backspace') && planner.drawing) { e.preventDefault(); planner.deleteSelected(); }
    else if (e.key === '/') { e.preventDefault(); openDrawer(); search.focus(); }
  });
}

/** The layers card, with the app's wording; only the settings that matter. */
function layers(map, panel, button, { setThreeD, overlays, labels, resize, closeDrawer, gradient, redrawWaypoints }) {
  const toggles = [['roads', 'Roads & road names'], ['names', 'Place & water names'], ['tracks', 'Mapped walking tracks', 'tracks'], ['huts', 'Huts & bivouacs', 'huts'], ['contours', 'Contour lines & heights'], ['hunting', 'Hunting permit areas', 'hunting'], ['teAraroa', 'Te Araroa trail', 'te-araroa'], ['waypoints', 'My waypoints', 'waypoint'], ['peaks', 'Peak labels']];
  const base = (id, label) => el('button', { class: 'base', type: 'button', 'data-base': id, onclick: () => setBase(id) }, el('span', { class: `swatch swatch-${id}` }), el('span', { class: 'name' }, label));
  const reliefValue = el('output', {}, `${(+settings.relief).toFixed(1)}×`);
  const relief = el('input', { type: 'range', min: 1, max: 2, step: 0.1, value: settings.relief, 'aria-label': 'Terrain relief', oninput: (e) => { settings.relief = +e.target.value; reliefValue.textContent = `${settings.relief.toFixed(1)}×`; if (settings.threeD) map.setTerrain({ source: 'terrain', exaggeration: settings.relief }); saveSettings(); } });
  const topoNote = el('p', { class: 'note', hidden: true }, 'NZ Topo shows its own tracks, huts and names.');
  // Where NZ Topo changes from the 1:250,000 map (Topo250) to the detailed 1:50,000 one (Topo50).
  const switchValue = el('output', {});
  const switchInput = el('input', { type: 'range', min: 8, max: 15, step: 0.5, 'aria-label': 'Zoom where Topo50 replaces Topo250', oninput: (e) => setTopoSwitch(+e.target.value) });
  const switchReset = el('button', { class: 'link', type: 'button', onclick: () => setTopoSwitch(null) }, 'Reset');
  const switchNow = el('span', { class: 'hint' });
  const switchBox = el('div', { class: 'topo-switch', hidden: true },
    el('label', { class: 'relief' }, el('span', {}, 'Topo50 from zoom'), switchValue, switchInput),
    el('p', { class: 'note' }, switchNow, ' ', switchReset));
  function showTopoSwitch() {
    const v = topoSwitch(), auto = !Number.isFinite(settings.topoSwitch);
    switchInput.value = v; switchValue.textContent = `${v}${auto ? ' (LINZ)' : ''}`; switchReset.hidden = auto;
    switchNow.textContent = `The map is at zoom ${map.getZoom().toFixed(1)}.`;
  }
  function setTopoSwitch(v) {
    settings.topoSwitch = v == null ? null : v; saveSettings();
    const z = topoSwitch();
    map.setLayerZoomRange('topo', 0, z); map.setLayerZoomRange('topo50', z, 24);
    showTopoSwitch();
  }
  map.on('zoomend', () => { if (!switchBox.hidden && !panel.hidden) showTopoSwitch(); });
  // The app's "Natural imagery colour": its overview imagery and colour grade, on by default.
  const naturalInput = el('input', { type: 'checkbox', checked: settings.natural, onchange: (e) => setNatural(e.target.checked) });
  // 3D trees (forest.js), on the aerial map only: a prototype, offered only at ?trees, with a count of frames a second.
  let wood = null;
  const testing = /[?&]trees\b/.test(location.search);
  const treesInput = el('input', { type: 'checkbox', checked: testing, onchange: (e) => { settings.trees = e.target.checked; saveSettings(); showTrees(); } });
  const treesBox = el('label', { class: 'check' }, el('span', {}, '3D trees (zoom in and tilt)'), treesInput);
  async function showTrees() {
    const want = () => treesInput.checked && settings.base === 'aerial' && settings.threeD;
    if (!wood && !want()) return;
    if (!wood) {
      const { forest, counter } = await import('./forest.js');
      if (!wood) { const order = map.getStyle().layers.map((l) => l.id); wood = forest(map, { before: order[order.indexOf('topo50') + 1] }); if (testing) counter(map, wood); }
    }
    wood.set(want());
  }
  if (treesInput.checked) { if (map.style?._loaded) showTrees(); else map.once('style.load', showTrees); }
  const naturalBox = el('label', { class: 'check' }, el('span', {}, 'Natural imagery colour'), naturalInput);
  function setNatural(on) {
    settings.natural = on; saveSettings();
    for (const id of ['aerial', 'satellite']) for (const l of [id, `${id}-cover`]) for (const [k, v] of Object.entries(grade(id, on))) map.setPaintProperty(l, k, v);
    map.getSource('aerial')?.setTiles([aerialTiles(on)]);
    map.getSource('aerial-cover')?.setTiles([aerialTiles(on, true)]);
  }
  panel.append(
    el('div', { class: 'heading' }, el('h2', {}, 'Map layers'), el('button', { class: 'icon-button', type: 'button', 'aria-label': 'Close layers', onclick: () => close() }, '✕')),
    el('div', { class: 'bases' }, base('aerial', 'LINZ aerial'), base('topo', 'NZ Topo · 2D')),
    naturalBox,
    ...(testing ? [treesBox] : []),
    el('h3', {}, 'Topographic overlays'),
    topoNote,
    ...toggles.flatMap(([key, label, keyClass]) => [el('label', { class: 'check' }, el('span', {}, ...(keyClass === 'huts' ? hutKeys() : [keyClass ? el('i', { class: `key ${keyClass}`, 'aria-hidden': 'true' }) : null]), label), el('input', { type: 'checkbox', 'data-toggle': key, checked: settings[key], onchange: (e) => setGroup(key, e.target.checked) })), key === 'tracks' ? gradient : null].filter(Boolean)),
    // The detail sliders, folded away under Advanced as in the app.
    el('details', { class: 'advanced' }, el('summary', {}, 'Advanced'),
      el('label', { class: 'relief' }, el('span', {}, 'Terrain relief'), reliefValue, relief),
      switchBox),
    el('a', { class: 'doc-link', href: 'https://www.doc.govt.nz/parks-and-recreation/know-before-you-go/alerts/', target: '_blank', rel: 'noopener' }, 'Check DOC alerts ↗'));
  const applyAll = () => { for (const ids of Object.values(GROUPS)) for (const id of ids) if (map.getLayer(id)) map.setLayoutProperty(id, 'visibility', shown(id, settings) ? 'visible' : 'none'); labels.refresh(); };
  function setBase(id) {
    settings.base = id; saveSettings();
    for (const layer of ['aerial', 'satellite', 'topo']) for (const l of [layer, `${layer}-cover`]) map.setLayoutProperty(l, 'visibility', id === layer ? 'visible' : 'none');
    map.setLayoutProperty('topo50', 'visibility', id === 'topo' ? 'visible' : 'none');
    applyAll(); overlays.refresh(); sync(); resize();
    setThreeD(id !== 'topo');
    showTrees();
  }
  function setGroup(key, on) {
    settings[key] = on; saveSettings();
    applyAll();
    overlays.refresh();
    if (key === 'waypoints') redrawWaypoints();
    if (key === 'hunting' && on && map.getZoom() < 7) toast('Hunting areas show from closer in. Zoom in to see them.');
  }
  function sync() {
    for (const b of panel.querySelectorAll('[data-base]')) b.setAttribute('aria-pressed', String(b.dataset.base === settings.base));
    relief.disabled = !settings.threeD;
    const topo = settings.base === 'topo';
    naturalInput.disabled = topo; naturalBox.classList.toggle('disabled', topo);
    const bare = settings.base !== 'aerial'; treesInput.disabled = bare; treesBox.classList.toggle('disabled', bare);
    for (const input of panel.querySelectorAll('[data-toggle]')) { const off = topo && !['hunting', 'teAraroa', 'waypoints'].includes(input.dataset.toggle); input.disabled = off; input.closest('label').classList.toggle('disabled', off); }
    topoNote.hidden = !topo;
    switchBox.hidden = !topo;
    if (topo) showTopoSwitch();
  }
  function open() { closeDrawer(); panel.hidden = false; button.setAttribute('aria-expanded', 'true'); if (settings.base === 'topo') showTopoSwitch(); }
  function close() { panel.hidden = true; button.setAttribute('aria-expanded', 'false'); }
  button.addEventListener('click', () => (panel.hidden ? open() : close()));
  document.addEventListener('pointerdown', (e) => { if (!panel.hidden && !panel.contains(e.target) && !button.contains(e.target)) close(); });
  sync();
  return { sync, close, setBase };
}

function lines(g) { return g.type === 'LineString' ? [g.coordinates] : g.type === 'MultiLineString' ? g.coordinates : []; }
function longest(g) { return lines(g).sort((a, b) => b.length - a.length)[0] || []; }
function pixelDistance(map, g, p) {
  const pts = g.type === 'Point' ? [[g.coordinates]] : lines(g);
  let best = Infinity;
  for (const line of pts) {
    const q = line.map((c) => map.project(c));
    if (q.length === 1) best = Math.min(best, Math.hypot(q[0].x - p.x, q[0].y - p.y));
    for (let i = 1; i < q.length; i++) {
      const a = q[i - 1], b = q[i], dx = b.x - a.x, dy = b.y - a.y, l = dx * dx + dy * dy;
      const t = l ? Math.max(0, Math.min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / l)) : 0;
      best = Math.min(best, Math.hypot(a.x + t * dx - p.x, a.y + t * dy - p.y));
    }
  }
  return best;
}
function webglSupported() {
  try { const c = document.createElement('canvas'); return !!(c.getContext('webgl2') || c.getContext('webgl')); } catch { return false; }
}

main().catch((e) => { console.error(e); const s = $('map-status'); s.hidden = false; s.textContent = 'The map could not start. Check your connection and reload the page.'; });
export { getVersion };
