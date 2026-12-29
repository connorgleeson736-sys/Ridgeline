// Planning a route, as in the app: tap to add points; a tap near a track is
// reached along the tracks (and walkable roads, fording rivers within reason),
// anywhere else the route goes straight. Points lock onto huts, slide along the
// tracks when dragged, and come off when pulled away. Routes are saved in this
// browser and shared as links.
import { el, icon, distance, height, store, toast, metresPerPixel, ago, ask, confirmPopup, showText, menu, download } from './ui.js';
import { Chart, stats } from './chart.js';
import { chartEvents } from './details.js';
import { steepSwitch } from './steep.js';
import { compareButton } from './compare.js';
import { meters, length, nearestOn, bounds } from '../core/geo.js';
import { encodeRoute, decodeRoute } from '../core/share.js';
import * as gpx from '../core/gpx.js';
import { data as worker, search } from './workers.js';
import { dataUrl } from './data-url.js';

// Taps reach this far: a finger's width on touch screens (the app's 22 and 24 dp),
// less with a mouse, which points precisely.
const coarse = matchMedia('(pointer: coarse)').matches;
const TAP_PX = coarse ? 22 : 14, HUT_PX = coarse ? 24 : 12;
const MAX_ROUTES = 500; // the apps'
const reachAt = (map, p) => Math.min(150, Math.max(10, TAP_PX * metresPerPixel(p[1], map.getZoom())));
const uid = () => Math.random().toString(36).slice(2, 10) + Date.now().toString(36);

/** A route's legs → its points and which of them were tapped. */
function flatten(legs) {
  const points = [], waypoints = [];
  legs.forEach((leg, i) => {
    if (i === 0) { points.push(leg.p); waypoints.push(0); return; }
    for (const q of leg.path) points.push(q);
    waypoints.push(points.length - 1);
  });
  return { points, waypoints };
}
function unflatten(points, waypoints) {
  const legs = [{ p: points[0], path: [] }];
  for (let k = 1; k < waypoints.length; k++) legs.push({ p: points[waypoints[k]], path: points.slice(waypoints[k - 1] + 1, waypoints[k] + 1) });
  return legs;
}

export function attach(ctx) {
  const { map, sheet } = ctx;
  let route = null;            // {id, name, legs, saved}
  // Routes open on the map (the app's): the one shown, and the others drawn blue; a tap on
  // a blue one makes it the one shown.
  let opened = [];
  let drawing = false, selected = -1;
  let history = [];
  let queue = Promise.resolve(), pendingLine = null;
  // Taps still being worked out (their track looked up), in order; Undo takes the last off.
  let waiting = [];
  let drag = null; // the route point being dragged
  let profileTimer = 0, chart = null, steep = null, statsBox = null, profileToken = 0;

  const saved = () => store.get('routes', []);
  let full = false;
  const persist = () => {
    if (!route || route.legs.length < 2) return;
    const { points, waypoints } = flatten(route.legs);
    const list = saved().filter((r) => r.id !== route.id);
    if (list.length >= MAX_ROUTES) { if (!full) toast(`This browser holds ${MAX_ROUTES} routes. Delete one to save this.`, 5000); full = true; return; }
    full = false;
    const was = saved().find((r) => r.id === route.id);
    list.unshift({ id: route.id, name: route.name, points, waypoints, updated: Date.now(), opened: was?.opened || Date.now() });
    if (!opened.includes(route.id)) opened.push(route.id);
    if (!store.set('routes', list)) toast('This browser would not save the route. Share it as a link instead.');
    else if (!route.saved && !store.get('appNudged', false)) {
      // The first route saved in this browser: once, a pointer to taking it offline.
      store.set('appNudged', true);
      toast(el('span', {}, 'Route saved. ', el('a', { href: '/about/#app' }, 'Take it offline in the app ›')), 6000);
      route.saved = true;
      return true;
    }
    route.saved = true;
    return false;
  };
  const snapshot = () => { history.push(JSON.stringify(route.legs)); if (history.length > 60) history.shift(); };

  // ---- Drawing on the map ----
  function render() {
    const legs = route?.legs || [];
    const { points } = flatten(legs.length ? legs : [{ p: [0, 0], path: [] }]);
    const lines = [];
    if (legs.length >= 2) lines.push({ type: 'Feature', properties: {}, geometry: { type: 'LineString', coordinates: points } });
    if (pendingLine) lines.push({ type: 'Feature', properties: { pending: true }, geometry: { type: 'LineString', coordinates: pendingLine } });
    // The line has moved on from the one coloured: plain until its new heights are in.
    if (route && !ctx.steep.is(points)) ctx.steep.set(null);
    map.getSource('route')?.setData({ type: 'FeatureCollection', features: lines });
    // Not while a point is dragged: the other routes stay as they are, and reading every saved one back at each move is slow.
    const rows = drag ? null : saved();
    if (rows) map.getSource('routes-open')?.setData({ type: 'FeatureCollection', features: opened.filter((id) => id !== route?.id).map((id) => rows.find((r) => r.id === id)).filter((r) => r?.points?.length >= 2)
      .map((r) => ({ type: 'Feature', properties: { id: r.id }, geometry: { type: 'LineString', coordinates: r.points } })) });
    const show = drawing || legs.length < 2;
    map.getSource('waypoints')?.setData({ type: 'FeatureCollection', features: legs.map((l, i) => ({ type: 'Feature', id: i, properties: { i, end: i === 0 || i === legs.length - 1, selected: i === selected }, geometry: { type: 'Point', coordinates: l.p } })).filter((f) => show || f.properties.end) });
  }
  /** While drawing, the route sheet's tools follow the route (Undo, Share, Delete point). */
  function updateTools() {
    const tools = drawing && sheet.current?.kind === 'route' ? sheet.body.querySelectorAll('.route-tools .btn') : [];
    if (tools.length !== 4) return;
    tools[1].disabled = !history.length && !waiting.length;
    tools[2].disabled = !route || route.legs.length < 2;
    tools[3].disabled = selected < 0;
  }
  function changed({ save = true } = {}) {
    render();
    updateTools();
    updateStats();
    clearTimeout(profileTimer);
    profileTimer = setTimeout(updateProfile, 350);
    if (save) persist();
  }

  /** The hut under a tap: its dot within a finger's reach, or its name (the app's hutAt). */
  async function hutAt(point) {
    const p = map.project(point);
    const layers = ['nz-huts-dot', 'nz-huts-label'].filter((l) => map.getLayer(l) && map.getLayoutProperty(l, 'visibility') !== 'none');
    if (!layers.length) return null;
    const named = map.queryRenderedFeatures(p, { layers: ['nz-huts-label'].filter((l) => layers.includes(l)) })[0];
    if (named) return { point: named.geometry.coordinates, name: named.properties.name || 'hut' };
    const hits = map.queryRenderedFeatures([[p.x - HUT_PX, p.y - HUT_PX], [p.x + HUT_PX, p.y + HUT_PX]], { layers: ['nz-huts-dot'].filter((l) => layers.includes(l)) });
    // Within HUT_PX of the dot itself (a circle, not the box's corners).
    let best = null, bestD = HUT_PX;
    for (const f of hits) { const c = f.geometry.coordinates, q = map.project(c), d = Math.hypot(q.x - p.x, q.y - p.y); if (d <= bestD) { bestD = d; best = { point: c, name: f.properties.name || 'hut' }; } }
    return best;
  }

  /** A tap while drawing: queued, so fast taps keep their order. */
  function tap(lngLat) {
    let p = [lngLat.lng, lngLat.lat];
    if (!route) start();
    const mine = route, id = {};
    // Undone, or the route closed or changed for another, while it waited.
    const gone = () => route !== mine || !waiting.includes(id);
    waiting.push(id);
    updateTools();
    queue = queue.then(async () => {
      if (gone()) return;
      const found = await hutAt(p);
      if (gone()) return;
      const hut = found?.point || null;
      if (found) { p = hut; toast(`Locked onto ${found.name}`, 1600); }
      if (!route.legs.length) { snapshot(); route.legs.push({ p, path: [] }); changed(); return; }
      const from = route.legs[route.legs.length - 1].p;
      pendingLine = [from, p];
      render();
      let path = null;
      try {
        path = await Promise.race([worker.call({ type: 'follow', from, to: p, reach: reachAt(map, p) }), new Promise((r) => setTimeout(() => r(null), 20000))]);
      } catch { path = null; }
      pendingLine = null;
      if (gone()) return;
      snapshot();
      const legs = route.legs;
      if (path && path.length >= 2) {
        // Ends on the track beside the tap (or at the hut it locked onto).
        const end = hut && meters(path[path.length - 1], hut) < 60 ? hut : path[path.length - 1];
        legs.push({ p: end, path: [...path.slice(1, -1), end], follow: true });
      } else legs.push({ p, path: [p] });
      selected = -1;
      changed();
    }).catch((e) => console.warn('That point could not be added', e)) // the next taps still count
      .finally(() => { waiting = waiting.filter((x) => x !== id); pendingLine = null; render(); updateTools(); });
  }

  function undo() {
    // The last tap, if it is still being worked out.
    if (waiting.length) { waiting.pop(); pendingLine = null; render(); updateTools(); return; }
    if (!history.length) return;
    route.legs = JSON.parse(history.pop());
    selected = -1;
    changed();
  }
  function deletePoint(i) {
    const legs = route.legs;
    if (i < 0 || i >= legs.length) return;
    snapshot();
    if (i === 0) { legs.shift(); if (legs[0]) legs[0].path = []; }
    else if (i === legs.length - 1) legs.pop();
    else {
      // The line stays as it is; then, unless it is as good as the way along the tracks between
      // the points either side (the point only marked a place on it), it takes that way.
      const [gone] = legs.splice(i, 1), leg = legs[i], before = legs[i - 1], mine = route;
      const straight = gone.path.length <= 1 && leg.path.length <= 1;
      const joined = straight ? [leg.p] : [...gone.path, ...leg.path];
      leg.path = joined;
      queue = queue.then(async () => {
        const way = await Promise.race([worker.call({ type: 'follow', from: before.p, to: leg.p, reach: reachAt(map, leg.p) }), new Promise((r) => setTimeout(() => r(null), 20000))]).catch(() => null);
        const k = route === mine ? route.legs.indexOf(leg) : -1;
        // Moved on meanwhile: left alone.
        if (k < 1 || route.legs[k - 1] !== before || leg.path !== joined || !(way?.length >= 2)) return;
        if (!straight && length([before.p, ...joined]) <= length(way) * 1.02) return;
        leg.path = [...way.slice(1, -1), leg.p];
        changed();
      }).catch(() => {});
    }
    selected = -1;
    changed();
  }
  /** A tap on the route's line while editing: a new point there. */
  function insertAt(lngLat) {
    const p = [lngLat.lng, lngLat.lat];
    const legs = route.legs;
    let best = -1, bestD = Infinity, at = null, cut = 0;
    for (let i = 1; i < legs.length; i++) {
      const line = [legs[i - 1].p, ...legs[i].path];
      const n = nearestOn(line, p);
      if (n.d < bestD) { bestD = n.d; best = i; at = n.at; cut = n.along; }
    }
    if (best < 0) return false;
    snapshot();
    const leg = legs[best], line = [legs[best - 1].p, ...leg.path];
    const before = [], after = [];
    let walked = 0;
    for (let k = 1; k < line.length; k++) { walked += meters(line[k - 1], line[k]); (walked < cut ? before : after).push(line[k]); }
    legs.splice(best, 0, { p: at, path: [...before, at] });
    leg.path = after.length ? after : [leg.p];
    selected = best;
    changed();
    return true;
  }

  // ---- Dragging a point: slides along the tracks, comes off when pulled away ----
  function dragStart(e, i) {
    if (!drawing) return;
    e.preventDefault();
    const legs = route.legs;
    snapshot();
    const token = Math.random();
    const around = legs[i].p, near = [legs[i - 1]?.p, around, legs[i + 1]?.p].filter(Boolean);
    drag = { i, token, ready: false, moved: false };
    worker.call({ type: 'dragStart', points: near, around, token }).then((ok) => { if (drag?.token === token) drag.ready = !!ok; }).catch(() => {});
    map.getCanvas().style.cursor = 'grabbing';
  }
  async function dragMove(e) {
    if (!drag) return;
    drag.moved = true;
    const { i } = drag, legs = route.legs, p = [e.lngLat.lng, e.lngLat.lat];
    const prev = legs[i - 1]?.p || null, next = legs[i + 1]?.p || null;
    // Straight until the tracks are to hand.
    const straight = () => { legs[i].p = p; legs[i].path = prev ? [p] : []; if (next) legs[i + 1].path = [next]; render(); };
    if (!drag.ready) { straight(); return; }
    const token = drag.token;
    const r = await worker.call({ type: 'drag', prev, p, next, reach: reachAt(map, p), token }).catch(() => null);
    if (!drag || drag.token !== token || r === undefined) return;
    if (!r) { straight(); return; }
    legs[i].p = r.point;
    legs[i].path = prev ? r.before : [];
    if (next) legs[i + 1].path = [...r.after, next];
    render();
  }
  function dragEnd() {
    if (!drag) return;
    const moved = drag.moved, i = drag.i;
    drag = null;
    worker.post({ type: 'dragEnd' });
    map.getCanvas().style.cursor = '';
    if (!moved) { history.pop(); selected = selected === i ? -1 : i; render(); updateTools(); return; }
    changed();
  }
  for (const type of ['mousedown', 'touchstart']) map.on(type, 'waypoints', (e) => {
    if (!drawing || (e.originalEvent.touches && e.originalEvent.touches.length > 1)) return;
    const f = e.features?.[0];
    if (f) dragStart(e, f.properties.i);
  });
  map.on('mousemove', dragMove);
  map.on('touchmove', dragMove);
  map.on('mouseup', dragEnd);
  map.on('touchend', dragEnd);
  map.on('mouseenter', 'waypoints', () => { if (drawing) map.getCanvas().style.cursor = 'grab'; });
  map.on('mouseleave', 'waypoints', () => { if (!drag) map.getCanvas().style.cursor = ''; });

  // ---- The route panel ----
  function updateStats() {
    if (!statsBox || !route) return;
    const { points } = flatten(route.legs.length ? route.legs : [{ p: [0, 0], path: [] }]);
    statsBox.querySelector('[data-stat=distance]').textContent = distance(route.legs.length > 1 ? length(points) : 0);
  }
  async function updateProfile() {
    if (!chart || !route) return;
    const token = ++profileToken;
    if (route.legs.length < 2) { chart.set([]); steep?.load(null); return; }
    const { points } = flatten(route.legs);
    const samples = await worker.call({ type: 'profile', points, max: 700 }).catch(() => null);
    if (token !== profileToken || !samples || !chart) return;
    chart.set(samples);
    steep?.load(points, samples);
    // Saved waypoints within 50 m of the route, on the profile as their badges.
    chart.setPins(ctx.field?.near(points) || []);
    // Huts on the route (at its start or end, or passed on the way): marked on the profile.
    const line = samples.filter((s) => s.p);
    search.call({ type: 'huts', url: dataUrl('/data/places.tsv'), points: line.map((s) => s.p), along: line.map((s) => s.d), reach: 200 }).then((marks) => {
      if (token === profileToken && chart && marks?.length) chart.setMarkers(marks);
    }).catch(() => {});
    const s = stats(samples);
    statsBox.querySelector('[data-stat=ascent]').textContent = height(s.ascent);
    statsBox.querySelector('[data-stat=descent]').textContent = height(s.descent);
    statsBox.querySelector('[data-stat=high]').textContent = height(s.high);
  }
  const stat = (label, key, value = '—') => el('div', { class: 'stat' }, el('span', {}, label), el('b', key ? { 'data-stat': key } : {}, value));
  function renderPanel({ size } = {}) {
    if (!route) return;
    const was = sheet.current?.kind === 'route' ? sheet.root.dataset.size : null;
    sheet.open({
      kind: 'route', size: size || was || 'expanded', backLabel: route.name || 'Route',
      // A track, hut or waypoint opened over it: its × (or Back) brings the route back.
      keep: ((id) => () => route?.id === id)(route.id),
      render(body) {
        // As the app's route sheet: name, stats, chart, then Edit / Undo / Share / Delete point.
        // The name, at every stop (as the app's route sheet): a tap renames it in a popup.
        const name = el('button', { class: 'route-name', type: 'button', 'aria-label': `Rename ${route.name || 'route'}`, onclick: async () => {
          const next = await ask('Rename route', route.name);
          if (!next || !route) return;
          route.name = next.slice(0, 80); persist();
          name.textContent = route.name; name.setAttribute('aria-label', `Rename ${route.name}`);
        } }, route.name || 'Untitled route');
        // The stats drag the sheet too (as the app's route sheet: grip, name and stats).
        statsBox = el('div', { class: 'stats', 'data-drag': '' }, stat('Distance', 'distance'), stat('Ascent', 'ascent'), stat('Descent', 'descent'), stat('Highest', 'high'));
        const canvas = el('canvas', { class: 'chart', role: 'img', 'aria-label': 'Elevation profile' });
        const view = new Chart(canvas, chartEvents(ctx, () => view));
        chart = view; steep = steepSwitch(ctx, view);
        // Drawing: Done (black), Undo, Share, Delete point. Looking at the route: Edit, Compare,
        // + Waypoint (the next map tap, anywhere, as the app's; Save or Cancel comes back to the
        // route), Share and Flyover.
        const many = route.legs.length >= 2;
        const tools = drawing
          ? el('div', { class: 'route-tools' },
            el('button', { class: 'btn primary', type: 'button', onclick: finish }, 'Done'),
            el('button', { class: 'btn', type: 'button', onclick: undo, disabled: !history.length && !waiting.length }, 'Undo'),
            el('button', { class: 'btn', type: 'button', onclick: share, disabled: !many }, 'Share'),
            el('button', { class: 'btn danger', type: 'button', onclick: () => deletePoint(selected), disabled: selected < 0 }, 'Delete point'))
          : el('div', { class: 'route-tools' },
            el('button', { class: 'btn', type: 'button', onclick: () => setDrawing(true) }, 'Edit'),
            many ? compareButton(ctx, route.name || 'Route', () => flatten(route.legs).points, { chart: () => view, kind: 'Route' }) : null,
            ctx.field ? el('button', { class: 'btn', type: 'button', 'aria-label': 'Add waypoint', disabled: !many, onclick: () => { renderPanel({ size: 'compact' }); ctx.field.placeAnywhere(); } }, el('span', { class: 'wide-only' }, '+'), 'Waypoint') : null,
            el('button', { class: 'btn', type: 'button', onclick: share, disabled: !many }, 'Share'),
            el('button', { class: 'btn', type: 'button', 'aria-label': 'Export GPX', title: 'Export GPX', disabled: !many, onclick: () => exportGpx(route.name, flatten(route.legs).points) }, el('span', { class: 'wide-only' }, 'Export'), 'GPX'),
            el('button', { class: 'btn', type: 'button', disabled: !many, onclick: () => { if (route?.legs.length >= 2) import('./flyover.js').then((m) => m.openFlyover(ctx, { name: route.name || 'Route', line: flatten(route.legs).points })); } }, 'Flyover'));
        body.append(name, statsBox, el('div', { class: 'chart-wrap grow' }, canvas), steep, tools);
        if (!drawing) body.append(el('div', { class: 'app-cta route-extra' }, el('p', {}, 'Take your routes offline with the Razorback Maps app.'), el('a', { class: 'btn', href: '/about/#app' }, 'Get the app')));
        updateStats();
        updateProfile();
        return () => { chart = null; steep = null; statsBox = null; ctx.steep.set(null); ctx.marker(null); ctx.range(null); };
      },
    });
  }

  function start(name = 'Untitled route') {
    route = { id: uid(), name, legs: [], saved: false };
    history = [];
    selected = -1;
  }
  function setDrawing(on) {
    drawing = on;
    document.body.classList.toggle('drawing', on);
    if (!on) { selected = -1; ctx.note(null); if (route && route.legs.length < 2) { route = null; render(); sheet.close(); return; } }
    render();
    renderPanel({ size: on ? 'compact' : 'expanded' });
    ctx.note(on ? 'Tap to add points · near a track, the route follows it' : null);
  }
  /** Done: once the points just tapped are in. */
  async function finish() {
    const mine = route;
    if (waiting.length) { ctx.note('Adding the last point…'); await queue; }
    if (drawing && route === mine) setDrawing(false);
  }
  function exportGpx(name, points) { download(gpx.fileName(name), gpx.route(name, points), 'application/gpx+xml'); }
  function share() {
    if (!route || route.legs.length < 2) return;
    const { points, waypoints } = flatten(route.legs);
    const link = `${location.origin}/#${encodeRoute({ name: route.name, points, waypoints })}`;
    const done = () => toast('Link copied. Open it on your phone to take the route with you.');
    if (navigator.share && matchMedia('(pointer: coarse)').matches) navigator.share({ title: route.name, text: `${route.name} – Razorback Maps`, url: link }).catch(() => {});
    else navigator.clipboard?.writeText(link).then(done, () => showText('Copy this link', link));
  }
  function reverse() {
    const { points, waypoints } = flatten(route.legs);
    const n = points.length - 1;
    route.legs = unflatten(points.slice().reverse(), waypoints.map((i) => n - i).reverse());
    changed();
  }
  function remove() {
    if (!route) return;
    store.set('routes', saved().filter((r) => r.id !== route.id));
    clear();
    sheet.close();
  }
  function clear() { if (route) opened = opened.filter((id) => id !== route.id); route = null; drawing = false; document.body.classList.remove('drawing'); pendingLine = null; waiting = []; ctx.note(null); render(); }
  function fit() {
    if (!route || route.legs.length < 2) return;
    // The routes open with it in view too (the app's).
    const rows = saved(), others = opened.filter((id) => id !== route.id).flatMap((id) => rows.find((r) => r.id === id)?.points || []);
    const b = bounds([...flatten(route.legs).points, ...others], 0);
    ctx.fitBox(b);
  }
  function load(r, { fitTo = true, edit = false } = {}) {
    if (drawing) setDrawing(false);
    // The route that was shown stays open (blue) unless it was never saved.
    if (route && !route.saved) opened = opened.filter((id) => id !== route.id);
    if (r.id) {
      if (!opened.includes(r.id)) opened.push(r.id);
      // Opened just now: the list is newest first by this ("opened 5 min ago").
      store.set('routes', saved().map((x) => (x.id === r.id ? { ...x, opened: Date.now() } : x)));
    }
    // The route panels before it are not gone back to (Back leads past them).
    sheet.stack = sheet.stack.filter((p) => p.kind !== 'route');
    route = { id: r.id || uid(), name: r.name || 'Untitled route', legs: unflatten(r.points, r.waypoints?.length ? r.waypoints : [0, r.points.length - 1]), saved: !!r.id };
    history = []; selected = -1; drawing = edit;
    document.body.classList.toggle('drawing', edit);
    render();
    renderPanel();
    if (fitTo) fit();
  }
  /** The open (blue) route under a map tap, other than the one shown. */
  function otherAt(e) {
    if (drawing || !opened.some((id) => id !== route?.id) || !map.getLayer('routes-open-line')) return null;
    const q = e.point, r = TAP_PX;
    const hit = map.queryRenderedFeatures([[q.x - r, q.y - r], [q.x + r, q.y + r]], { layers: ['routes-open-line'] })[0];
    return hit ? saved().find((x) => x.id === hit.properties.id) || null : null;
  }
  /** Makes an open (blue) route the one shown, the map left where it is. */
  function switchTo(r) { load(r, { fitTo: false }); }
  /** Closes a route that is open (shown or blue). */
  function closeRoute(id) {
    if (route?.id === id) { clear(); sheet.close(); return; }
    opened = opened.filter((x) => x !== id);
    render();
  }

  // ---- Saved routes, in the drawer (as the app's cards) ----
  function thumbnail(points) {
    const c = el('canvas', { width: 100, height: 84, 'aria-hidden': 'true' });
    const g = c.getContext('2d');
    let w = Infinity, so = Infinity, e = -Infinity, n = -Infinity;
    for (const [x, y] of points) { w = Math.min(w, x); e = Math.max(e, x); so = Math.min(so, y); n = Math.max(n, y); }
    const k = Math.cos(((so + n) / 2) * Math.PI / 180), sx = (e - w) * k || 1e-9, sy = n - so || 1e-9, scale = Math.min(80 / sx, 64 / sy);
    g.lineWidth = 3; g.lineJoin = 'round'; g.lineCap = 'round'; g.strokeStyle = '#e03e2d';
    g.beginPath();
    points.forEach(([x, y], i) => { const px = 50 + ((x - (w + e) / 2) * k) * scale, py = 42 - (y - (so + n) / 2) * scale; if (i) g.lineTo(px, py); else g.moveTo(px, py); });
    g.stroke();
    return c;
  }
  /** An empty tab, as the apps': a grey drawing, a title, a line on what goes here and a button. */
  function emptyState(kind, title, body, button) {
    const drawing = kind === 'route'
      ? '<circle cx="12" cy="40" r="5"/><circle cx="44" cy="14" r="5"/><path d="M16.5 37.5C26 33 16 24 26 21s12-3 13.5-5" stroke-dasharray="4 4"/>'
      : '<path d="M6 14l14-6 16 6 14-6v34l-14 6-16-6-14 6z"/><path d="M20 8v34M36 14v34"/>';
    const art = el('span', { class: 'empty-art', 'aria-hidden': 'true' });
    art.innerHTML = `<svg viewBox="0 0 56 56" width="56" height="56" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" stroke-linejoin="round">${drawing}</svg>`;
    return el('div', { class: 'empty-state' }, art, el('b', {}, title), el('p', {}, body), button);
  }
  /** The app's sidebar: Routes | Offline maps tabs. Routes: Import GPX and Create new, then a
   * card per route, newest first, with when it was edited and a ⋯ menu. */
  function list(container) {
    // Newest first by when each was opened (or made), as the app's list.
    const when = (r) => r.opened || r.updated || 0;
    const routes = saved().slice().sort((a, b) => when(b) - when(a));
    const tab = store.get('drawerTab', 'routes');
    const choose = (t) => { store.set('drawerTab', t); list(container); };
    const tabs = el('div', { class: 'tabs', role: 'tablist' },
      ...[['routes', 'Routes'], ['offline', 'Offline maps']].map(([t, label]) => el('button', { type: 'button', role: 'tab', 'aria-selected': String(t === tab), class: t === tab ? 'on' : '', onclick: () => choose(t) }, label)));
    if (tab === 'offline') {
      container.replaceChildren(tabs,
        emptyState('map', 'No offline maps yet', 'Download areas in the Razorback Maps app to use them with no signal.',
          el('a', { class: 'btn primary', href: '/about/#app' }, 'Get the app')));
      return;
    }
    const file = el('input', { type: 'file', accept: '.gpx,application/gpx+xml', hidden: true, onchange: (e) => { const f = e.target.files[0]; if (f) importGpx(f).then(() => list(container)); e.target.value = ''; } });
    const rename = async (r) => {
      const name = await ask('Rename route', r.name);
      if (!name) return;
      r.name = name.slice(0, 80);
      store.set('routes', saved().map((x) => (x.id === r.id ? { ...x, name: r.name } : x)));
      if (route?.id === r.id) route.name = r.name;
      list(container);
    };
    const remove = async (r) => {
      if (!(await confirmPopup(`Delete “${r.name}”?`, 'Delete', { danger: true }))) return;
      store.set('routes', saved().filter((x) => x.id !== r.id));
      if (route?.id === r.id) { clear(); sheet.close(); } else closeRoute(r.id);
      list(container);
    };
    const open = (r) => { ctx.closeDrawer(); load(r); };
    // Create new, above the tabs: a small menu of what can be made (the app's).
    const create = el('button', { class: 'btn block create-new', type: 'button', 'aria-haspopup': 'menu' }, '＋  Create new');
    create.addEventListener('click', () => menu(create, [
      { label: 'Route', icon: ctx.field?.icon('route'), action: () => { ctx.closeDrawer(); newRoute(); } },
      { label: 'Waypoint', icon: ctx.field?.icon('waypoint'), action: () => ctx.field?.newWaypoint() },
      { label: 'Import GPX', icon: ctx.field?.icon('import'), action: () => file.click() },
      { label: 'Measure', icon: ctx.field?.icon('measure'), divider: true, action: () => ctx.field?.measure() },
    ], { alignStart: true }));
    container.replaceChildren(...[
      create, file,
      tabs,
      routes.length ? null : emptyState('route', 'No saved routes yet', 'Tap points on the map to plan one, or import a GPX file.',
        el('button', { class: 'btn primary', type: 'button', onclick: () => { ctx.closeDrawer(); newRoute(); } }, 'Plan a route')),
      ...routes.map((r) => {
        const more = el('button', { class: 'more', type: 'button', 'aria-label': `More for ${r.name}`, 'aria-haspopup': 'menu' }, icon('more', 20));
        more.addEventListener('click', (e) => {
          e.stopPropagation();
          menu(more, [
            opened.includes(r.id) ? { label: 'Close', action: () => { closeRoute(r.id); list(container); } } : { label: 'Open', action: () => open(r) },
            { label: 'Rename', action: () => rename(r) },
            { label: 'Share', action: () => shareRoute(r) },
            { label: 'Export GPX', action: () => exportGpx(r.name, r.points) },
            { label: 'Delete', danger: true, action: () => remove(r) },
          ]);
        });
        return el('div', { class: 'route-card' },
          el('div', { class: 'head', role: 'button', tabindex: 0, onclick: () => open(r), onkeydown: (e) => { if (e.key === 'Enter') open(r); } },
            thumbnail(r.points),
            el('div', { class: 'text' }, el('b', {}, r.name), el('small', {}, [distance(length(r.points)), r.opened ? `opened ${ago(r.opened)}` : r.updated ? `added ${ago(r.updated)}` : ''].filter(Boolean).join(' · '))),
            opened.includes(r.id) ? el('span', { class: 'pill' }, 'Open') : null,
            more));
      }),
      ctx.field?.list(),
    ].filter(Boolean));
  }
  /** A GPX file's track (or route) as a saved route, opened on the map, and its waypoints
   * among the saved ones. */
  async function importGpx(fileObj) {
    let doc;
    try {
      if (fileObj.size > 25e6) { toast('That GPX file is too big (25 MB at most).', 5000); return; }
      doc = new DOMParser().parseFromString(await fileObj.text(), 'application/xml');
    } catch { doc = null; }
    if (!doc?.getElementsByTagName('gpx').length || doc.getElementsByTagName('parsererror').length) { toast('That file could not be read as GPX.', 5000); return; }
    const all = (tag) => [...doc.getElementsByTagName(tag)];
    const spot = (n) => gpx.place(n.getAttribute('lat'), n.getAttribute('lon'));
    const inside = (n, tag) => [...n.children].find((c) => c.localName === tag)?.textContent.trim() || '';
    let points = all('trkpt').map(spot).filter(Boolean), marks = null;
    if (points.length < 2) { points = all('rtept').map(spot).filter(Boolean); if (points.length <= 200) marks = points.map((_, i) => i); }
    const pins = all('wpt').map((n) => ({ point: spot(n), name: inside(n, 'name'), note: inside(n, 'desc') || inside(n, 'cmt'), type: inside(n, 'type') || inside(n, 'sym') })).filter((w) => w.point);
    const added = pins.length ? ctx.field?.add(pins) : 0;
    const also = added ? `${added} waypoint${added === 1 ? '' : 's'}` : '';
    if (points.length < 2) {
      if (also) toast(`Imported ${also}.`);
      else toast(pins.length ? (added === 0 ? 'Those waypoints are already saved.' : 'This browser would not save the waypoints. Its storage may be full.') : all('trkpt').length + all('rtept').length + all('wpt').length > 1 ? 'That GPX file has nothing in New Zealand.' : 'That GPX file has no track or route.', 5000);
      return;
    }
    points = gpx.thin(points, 20000);
    const name = (['trk', 'rte', 'metadata'].map((t) => all(t)[0]).map((n) => n && inside(n, 'name')).find(Boolean) || fileObj.name.replace(/\.gpx$/i, '')).trim().slice(0, 80) || 'Imported route';
    const r = { id: uid(), name, points, waypoints: marks || [0, points.length - 1], updated: Date.now(), opened: Date.now() };
    const rows = saved(), room = rows.length < MAX_ROUTES;
    const kept = room && store.set('routes', [r, ...rows]);
    ctx.closeDrawer?.();
    load(kept ? r : { ...r, id: null });
    if (kept) toast(`Imported “${name}”${also ? ` and ${also}` : ''}.`);
    else toast(room ? `“${name}” is open, but this browser would not save it: its storage may be full. Delete a route you no longer need, then import it again.` : `“${name}” is open but not saved: this browser holds ${MAX_ROUTES} routes. Delete one, then import it again.`, 8000);
  }
  function shareRoute(r) {
    const link = `${location.origin}/#${encodeRoute({ name: r.name, points: r.points, waypoints: r.waypoints })}`;
    if (navigator.share && matchMedia('(pointer: coarse)').matches) navigator.share({ title: r.name, url: link }).catch(() => {});
    else navigator.clipboard?.writeText(link).then(() => toast('Link copied.'), () => showText('Copy this link', link));
  }
  function newRoute() {
    ctx.closeDetails?.();
    start();
    setDrawing(true);
  }

  // ---- From a walk or a hut ----
  function fromLine(name, line) {
    start(name);
    route.legs = unflatten(line, [0, line.length - 1]);
    const nudged = persist();
    drawing = false;
    render();
    renderPanel();
    if (!nudged) toast('Saved to your routes. Edit it to change it.');
  }
  function startAt(point, name) {
    start(`From ${name}`);
    route.legs.push({ p: point, path: [] });
    setDrawing(true);
  }

  // A shared link.
  function openLink(hash) {
    const r = decodeRoute(hash);
    if (!r) return false;
    load({ ...r, id: null });
    route.saved = false;
    toast('Shared route opened.');
    return true;
  }

  return {
    get drawing() { return drawing; },
    get active() { return !!route; },
    tap,
    lineTap: (lngLat) => (drawing && route && route.legs.length > 1 ? insertAt(lngLat) : false),
    newRoute, list, fromLine, startAt, openLink, setDrawing, finish, clear, otherAt, switchTo,
    undo: () => drawing && undo(),
    deleteSelected: () => drawing && selected >= 0 && deletePoint(selected),
    close() { if (drawing) setDrawing(false); clear(); },
    /** ?promo: a GPX file's text imported and opened (the website's pictures). */
    promoGpx: (text) => importGpx(new File([text], 'route.gpx')),
  };
}
