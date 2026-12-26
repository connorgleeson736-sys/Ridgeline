// Field tools, as the app's FieldUi: waypoints (placed with a tap on the map, kept in this
// browser) and a ruler with distances and bearings. Both show in the bottom sheet.
import { el, store, toast, distance, height as heightText, ago, confirmPopup, download } from './ui.js';
import * as gpx from '../core/gpx.js';
import { data as worker } from './workers.js';
import { meters, nearestOn } from '../core/geo.js';
import { topo50, nztmText, latLonText } from './grid.js';

/** The kinds of waypoint and their colours (the app's Waypoint.KINDS and COLOURS). */
export const KINDS = ['Camp', 'Water', 'Hazard', 'Photo', 'Flag'];
const COLOURS = ['#2e7d46', '#2478d6', '#d8342b', '#8a49b8', '#e8831f'];
const RECORD = '#e03e2d';
/** Waypoints show from the zoom where the major tracks appear (the app's FAR_TRACKS_ZOOM). */
const WAYPOINT_ZOOM = 9;
const RULER = '#2478d6';
const RAD = Math.PI / 180;

/** True bearing (degrees) from a to b. */
function bearing(a, b) {
  const y = Math.sin((b[0] - a[0]) * RAD) * Math.cos(b[1] * RAD);
  const x = Math.cos(a[1] * RAD) * Math.sin(b[1] * RAD) - Math.sin(a[1] * RAD) * Math.cos(b[1] * RAD) * Math.cos((b[0] - a[0]) * RAD);
  return ((Math.atan2(y, x) / RAD) + 360) % 360;
}
const degrees = (d) => `${String(Math.round(d) % 360).padStart(3, '0')}°`;
const latLon = (p) => `${Math.abs(p[1]).toFixed(5)}° ${p[1] < 0 ? 'S' : 'N'}, ${p[0].toFixed(5)}° E`;

/** A waypoint's symbol (the app's WaypointIcon): on a teardrop pin ([pin], 28×38) or in a
 * round badge, drawn into [g] in the box x, y, w, h. */
export function drawWaypoint(g, x0, y0, w, h, kind, pin) {
  const colour = COLOURS[kind];
  const r = pin ? w * 0.46 : Math.min(w, h) * 0.48;
  const cx = x0 + w / 2, cy = pin ? y0 + r + 1 : y0 + h / 2, bottom = y0 + h;
  if (pin) {
    g.fillStyle = 'rgba(0,0,0,.27)'; g.beginPath(); g.ellipse(cx, bottom - 2, r * 0.45, 2, 0, 0, 2 * Math.PI); g.fill();
    g.fillStyle = colour; g.beginPath(); g.moveTo(cx, bottom - 2); g.lineTo(cx - r * 0.62, cy + r * 0.72); g.lineTo(cx + r * 0.62, cy + r * 0.72); g.closePath(); g.fill();
  }
  g.fillStyle = colour; g.beginPath(); g.arc(cx, cy, r, 0, 2 * Math.PI); g.fill();
  g.strokeStyle = '#fff'; g.lineWidth = 1.8; g.beginPath(); g.arc(cx, cy, r - 0.9, 0, 2 * Math.PI); g.stroke();
  const x = cx, y = cy, s = r * 0.52;
  const tri = (pts) => { g.beginPath(); g.moveTo(pts[0][0], pts[0][1]); for (const p of pts.slice(1)) g.lineTo(p[0], p[1]); g.closePath(); g.fill(); };
  const round = (l, t, rr, b, c) => { g.beginPath(); g.roundRect(l, t, rr - l, b - t, c); g.fill(); };
  g.fillStyle = '#fff';
  switch (kind) {
    case 0: // Camp: a tent with its door
      tri([[x, y - s], [x + s * 1.05, y + s * 0.8], [x - s * 1.05, y + s * 0.8]]);
      g.fillStyle = colour; tri([[x, y - s * 0.05], [x + s * 0.35, y + s * 0.8], [x - s * 0.35, y + s * 0.8]]); break;
    case 1: // Water: a drop
      g.beginPath(); g.moveTo(x, y - s * 1.05);
      g.bezierCurveTo(x + s * 0.4, y - s * 0.4, x + s * 0.85, y, x + s * 0.85, y + s * 0.3);
      g.bezierCurveTo(x + s * 0.85, y + s * 0.8, x + s * 0.45, y + s * 1.05, x, y + s * 1.05);
      g.bezierCurveTo(x - s * 0.45, y + s * 1.05, x - s * 0.85, y + s * 0.8, x - s * 0.85, y + s * 0.3);
      g.bezierCurveTo(x - s * 0.85, y, x - s * 0.4, y - s * 0.4, x, y - s * 1.05); g.closePath(); g.fill(); break;
    case 2: // Hazard: an exclamation mark
      round(x - s * 0.17, y - s * 0.95, x + s * 0.17, y + s * 0.35, s * 0.12);
      g.beginPath(); g.arc(x, y + s * 0.75, s * 0.19, 0, 2 * Math.PI); g.fill(); break;
    case 3: // Photo: a camera
      round(x - s, y - s * 0.55, x + s, y + s * 0.8, s * 0.22);
      g.fillRect(x - s * 0.35, y - s * 0.8, s * 0.7, s * 0.3);
      g.fillStyle = colour; g.beginPath(); g.arc(x, y + s * 0.12, s * 0.38, 0, 2 * Math.PI); g.fill(); break;
    default: // Flag
      g.fillRect(x - s * 0.7, y - s * 0.95, s * 0.22, s * 1.95);
      tri([[x - s * 0.5, y - s * 0.95], [x + s * 0.9, y - s * 0.55], [x - s * 0.5, y - s * 0.1]]);
  }
}
/** A canvas [w]×[h] CSS px, sharp on this screen, with [draw](g) in CSS px. */
function canvas(w, h, draw, scale = devicePixelRatio || 1) {
  const c = document.createElement('canvas');
  c.width = Math.round(w * scale); c.height = Math.round(h * scale);
  c.style.width = `${w}px`; c.style.height = `${h}px`;
  const g = c.getContext('2d'); g.scale(scale, scale); draw(g);
  return c;
}
/** A place's coordinates as labelled rows: Topo50 (inside the series), NZTM, lat/long. */
function coordRows(p) {
  const rows = [['Topo50', topo50(p)], ['NZTM', nztmText(p)], ['Lat, long', latLonText(p)]].filter(([, v]) => v);
  return el('dl', { class: 'coord-rows' }, ...rows.flatMap(([k, v]) => [el('dt', {}, k), el('dd', {}, v)]));
}
/** A waypoint's round badge (lists, the kind picker, the Create new menu). */
export const badge = (kind, size = 20) => { const c = canvas(size, size, (g) => drawWaypoint(g, 0, 0, size, size, kind, false)); c.className = 'field-badge'; c.setAttribute('aria-hidden', 'true'); return c; };
/** A waypoint's pin for the map, at 2x. */
function pinImage(kind) {
  const c = canvas(28, 38, (g) => drawWaypoint(g, 0, 0, 28, 38, kind, true), 2);
  return { width: c.width, height: c.height, data: new Uint8Array(c.getContext('2d').getImageData(0, 0, c.width, c.height).data.buffer) };
}
/** The Create new menu's icons, as the app draws them (24-unit paths). */
const SVG = {
  route: `<path d="M4 18C7 12 10 20 13 14C16 8 18 8 20 6" fill="none" stroke="${RECORD}" stroke-width="2.4" stroke-linecap="round"/><circle cx="4" cy="18" r="2.4" fill="#2e7d46"/><circle cx="20" cy="6" r="2.4" fill="#d8342b"/>`,
  import: '<g fill="none" stroke="currentColor" stroke-width="1.9" stroke-linecap="round" stroke-linejoin="round"><path d="M6 3h8l4 4v14H6Z"/><path d="M12 10v7M9 14l3 3 3-3"/></g>',
  measure: `<g fill="none" stroke="${RULER}" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" transform="rotate(-45 12 12)"><rect x="2.5" y="8.5" width="19" height="7" rx="1.5"/>${[1, 2, 3, 4, 5].map((i) => { const x = 2.5 + i * 19 / 6; return `<path d="M${x.toFixed(2)} 8.5v${i % 2 === 0 ? 3.5 : 2.2}"/>`; }).join('')}</g>`,
};
export function menuIcon(name) {
  if (name === 'waypoint') { const b = badge(0, 22); b.classList.add('menu-icon'); return b; }
  const span = document.createElement('span');
  span.className = 'ic menu-icon';
  span.innerHTML = `<svg viewBox="0 0 24 24" width="22" height="22" aria-hidden="true">${SVG[name] || ''}</svg>`;
  return span;
}

export function attach(ctx) {
  const { map, sheet } = ctx;
  const all = () => store.get('waypoints', []);
  const save = (list) => { if (!store.set('waypoints', list)) toast('This browser would not save the waypoint.'); render(); };
  /** Waypoints from a GPX file, those already saved left out: how many went in, or null when
   * this browser would not keep them. */
  function add(list) {
    const have = all(), same = (a, b) => (a.name || '') === (b.name || '') && meters(a.point, b.point) < 2;
    const fresh = [];
    for (const w of list) {
      const kind = KINDS.findIndex((k) => (w.type || '').toLowerCase().includes(k.toLowerCase()));
      const next = { id: Math.random().toString(36).slice(2, 12), name: (w.name || '').slice(0, 80), kind: kind < 0 ? KINDS.length - 1 : kind, note: (w.note || '').slice(0, 500), point: w.point, created: Date.now() };
      if (![...have, ...fresh].some((x) => same(x, next))) fresh.push(next);
    }
    if (!fresh.length) return 0;
    const kept = store.set('waypoints', [...fresh, ...have]);
    render();
    return kept ? fresh.length : null;
  }
  let ruler = [];
  let measuring = false;
  /** While a new waypoint waits for its place: where a map tap puts it. */
  let onPlace = null;
  let held = null;

  // ---- On the map ----
  function setup() {
    if (map.getSource('field-waypoints')) return;
    KINDS.forEach((_, i) => { if (!map.hasImage(`waypoint-${i}`)) map.addImage(`waypoint-${i}`, pinImage(i), { pixelRatio: 2 }); });
    map.addSource('field-waypoints', { type: 'geojson', data: { type: 'FeatureCollection', features: [] } });
    map.addSource('field-ruler', { type: 'geojson', data: { type: 'FeatureCollection', features: [] } });
    // Under the names: a line over them would have the ground drawn a second time, for it alone.
    const order = map.getLayersOrder(), names = order[order.indexOf('route-line') + 1];
    map.addLayer({ id: 'field-ruler-line', type: 'line', source: 'field-ruler', filter: ['==', ['geometry-type'], 'LineString'], layout: { 'line-join': 'round', 'line-cap': 'round' }, paint: { 'line-color': RULER, 'line-width': 3, 'line-dasharray': [2, 1.2] } }, names);
    map.addLayer({ id: 'field-ruler-points', type: 'circle', source: 'field-ruler', filter: ['all', ['==', ['geometry-type'], 'Point'], ['!', ['has', 'label']]], paint: { 'circle-radius': 6, 'circle-color': ['get', 'fill'], 'circle-stroke-width': 2, 'circle-stroke-color': ['get', 'ring'], 'circle-pitch-alignment': 'viewport' } });
    map.addLayer({ id: 'field-ruler-labels', type: 'symbol', source: 'field-ruler', filter: ['has', 'label'], layout: { 'text-field': ['get', 'label'], 'text-font': ['Open Sans Bold'], 'text-size': 11.5, 'text-allow-overlap': true, 'text-ignore-placement': true, 'text-pitch-alignment': 'viewport' }, paint: { 'text-color': '#13202a', 'text-halo-color': 'rgba(255,255,255,.92)', 'text-halo-width': 2 } });
    map.addLayer({ id: 'field-waypoints', type: 'symbol', source: 'field-waypoints', minzoom: WAYPOINT_ZOOM, layout: { 'icon-image': ['concat', 'waypoint-', ['to-string', ['get', 'kind']]], 'icon-anchor': 'bottom', 'icon-allow-overlap': true, 'icon-ignore-placement': true, 'icon-pitch-alignment': 'viewport', 'symbol-sort-key': ['get', 'order'] } });
    render();
  }
  if (map.loaded()) setup(); else map.once('load', setup);

  function render() {
    const wp = (ctx.waypointsShown?.() ?? true) ? all() : [];
    const features = wp.map((w, i) => ({ type: 'Feature', properties: { id: w.id, kind: w.kind, order: i }, geometry: { type: 'Point', coordinates: w.point } }));
    if (held) features.push({ type: 'Feature', properties: { id: '', kind: 0, order: -1, held: true }, geometry: { type: 'Point', coordinates: held } });
    map.getSource('field-waypoints')?.setData({ type: 'FeatureCollection', features: features.filter((f) => !f.properties.held) });
    const r = [];
    if (ruler.length >= 2) r.push({ type: 'Feature', properties: {}, geometry: { type: 'LineString', coordinates: ruler } });
    ruler.forEach((p, i) => r.push({ type: 'Feature', properties: { fill: i === 0 ? '#2e7d46' : i === ruler.length - 1 ? '#d8342b' : '#ffffff', ring: i === 0 || i === ruler.length - 1 ? '#ffffff' : RULER }, geometry: { type: 'Point', coordinates: p } }));
    for (let i = 1; i < ruler.length; i++) {
      const a = ruler[i - 1], b = ruler[i];
      r.push({ type: 'Feature', properties: { label: `${distance(meters(a, b))} · ${degrees(bearing(a, b))}` }, geometry: { type: 'Point', coordinates: [(a[0] + b[0]) / 2, (a[1] + b[1]) / 2] } });
    }
    // A new waypoint's place before it is saved: a ring on the map.
    if (held) r.push({ type: 'Feature', properties: { fill: '#d8342b', ring: '#ffffff' }, geometry: { type: 'Point', coordinates: held } });
    map.getSource('field-ruler')?.setData({ type: 'FeatureCollection', features: r });
  }

  // ---- The note at the top ----
  let hint = null;
  function showHint(text = 'Tap the map to place a waypoint', cancel = () => sheet.close()) {
    hideHint();
    hint = el('button', { type: 'button', class: 'toast place-hint', onclick: cancel }, el('b', {}, text), el('span', {}, 'Cancel'));
    document.getElementById('notes')?.prepend(hint);
  }
  function hideHint() { hint?.remove(); hint = null; }

  // ---- Waypoints ----
  /** A waypoint's card; [fresh]: in place of the panel there (no Back to it). */
  function show(w, fresh = false) {
    const panel = {
      kind: 'waypoint', title: w.name || KINDS[w.kind], size: 'fit', icon: () => badge(w.kind, 22),
      render(body) {
        body.append(
          ...(w.created ? [el('p', { class: 'fine' }, `Added ${ago(w.created)}`)] : []),
          coordRows(w.point),
          ...(w.note ? [el('p', {}, w.note)] : []),
          el('div', { class: 'button-row field-actions' },
            el('button', { class: 'btn', type: 'button', onclick: () => edit(w) }, 'Edit'),
            el('button', { class: 'btn', type: 'button', onclick: () => measure(w.point) }, 'Measure'),
            el('button', { class: 'btn', type: 'button', onclick: async () => {
              if (!(await confirmPopup(`Delete “${w.name || KINDS[w.kind]}”?`, 'Delete', { danger: true }))) return;
              save(all().filter((x) => x.id !== w.id)); sheet.close();
            } }, 'Delete')));
      },
    };
    // Fresh: in place of the form, Back (or ×) still to an open route under it.
    if (fresh) { sheet.stack = sheet.stack.filter((p) => p.keep?.()); sheet.show(panel); } else sheet.open(panel);
  }
  /** A waypoint's sheet: name, kind and note; a new one ([w] null) waits for a tap on the map. */
  function edit(w, at = null, { along = false } = {}) {
    let point = w?.point || at, kind = w?.kind ?? 0;
    if (along) held = at;
    sheet.open({
      kind: 'waypoint-edit', title: w ? 'Edit waypoint' : 'New waypoint', size: 'fit',
      render(body) {
        const name = el('input', { type: 'text', class: 'field-input', placeholder: 'Name', maxlength: 80, value: w?.name || '', 'aria-label': 'Waypoint name' });
        const note = el('textarea', { class: 'field-input', placeholder: 'Note (optional)', maxlength: 500, rows: 2, 'aria-label': 'Waypoint note' }, w?.note || '');
        const where = el('p', { class: 'fine field-where' });
        const describe = () => { where.textContent = point ? latLon(point) : 'Tap the map to place it'; };
        const kinds = el('div', { class: 'field-kinds', role: 'radiogroup', 'aria-label': 'Kind' });
        const drawKinds = () => kinds.replaceChildren(...KINDS.map((k, i) => el('button', { type: 'button', role: 'radio', 'aria-checked': String(i === kind), class: i === kind ? 'on' : '', onclick: () => { kind = i; drawKinds(); } },
          badge(i, 20), k)));
        drawKinds(); describe();
        body.append(name, kinds, where, note,
          el('div', { class: 'button-row field-actions' },
            el('button', { class: 'btn', type: 'button', onclick: () => (w ? show(w) : along ? sheet.pop() : sheet.close()) }, 'Cancel'),
            el('button', { class: 'btn primary', type: 'button', onclick: () => {
              if (!point) { toast('Tap the map to place the waypoint first.'); return; }
              const saved = { id: w?.id || Math.random().toString(36).slice(2, 12), name: name.value.trim(), kind, note: note.value.trim(), point, created: w?.created || Date.now() };
              const list = all().filter((x) => x.id !== saved.id);
              save([saved, ...list]);
              toast('Waypoint saved.');
              held = null; onPlace = null; hideHint();
              // From a track: back to it, the new waypoint on its profile. Otherwise the
              // card replaces the form (no Back to it).
              if (along) sheet.pop(); else show(saved, true);
            } }, 'Save')));
        if (!w && !along) onPlace = (p) => { point = p; held = p; hideHint(); describe(); render(); };
        render();
        return () => { onPlace = null; held = null; hideHint(); render(); };
      },
    }, { push: along });
  }
  /** A new waypoint at a point on a track: Save or Cancel returns to the track. */
  function addAt(p) { hideHint(); onPlace = null; edit(null, p, { along: true }); }
  /** A new waypoint on [line]: the next map tap, moved onto the line. */
  function placeOn(line) {
    const stop = () => { onPlace = null; hideHint(); };
    onPlace = (p) => { stop(); addAt(nearestOn(line, p).at); };
    showHint('Tap the track to place a waypoint', stop);
  }
  /** A new waypoint from a route: the next map tap, anywhere; Save or Cancel returns to the route. */
  function placeAnywhere() {
    const stop = () => { onPlace = null; hideHint(); };
    onPlace = (p) => { stop(); addAt(p); };
    showHint(undefined, stop);
  }
  /** Saved waypoints within [max] metres of [line]: [along, name, kind] for its profile. */
  function near(line, max = 50) {
    if (!line || line.length < 2) return [];
    return all().map((w) => { const n = nearestOn(line, w.point); return n.d <= max ? [n.along, w.name || KINDS[w.kind], w.kind] : null; }).filter(Boolean);
  }
  function newWaypoint() {
    ctx.closeDrawer();
    held = null;
    edit(null);
    showHint();
  }

  // ---- Press and hold: a place's card, as the apps' ----
  /** The ground's height at [p] (LINZ terrain), or null. */
  async function heightAt(p) {
    const s = await worker.call({ type: 'profile', points: [p, [p[0] + 0.00002, p[1]]], max: 2 }).catch(() => null);
    return s?.[0]?.h ?? null;
  }
  /** A place held on the map: its Topo50 reference, NZTM and lat/long, its height; Add
   * waypoint, Measure from it, or Copy the grid reference. */
  function point(p) {
    ctx.closeDrawer?.();
    held = p; render();
    const topo = topo50(p);
    let h = null;
    const right = el('span', { class: 'fine point-height' });
    sheet.open({
      kind: 'point', title: topo || 'Outside Topo50', subtitle: `NZTM ${nztmText(p)}\n${latLonText(p)}`, size: 'fit',
      render(body, alive) {
        sheet.setAside(right);
        heightAt(p).then((v) => { if (v != null && (!alive || alive())) { h = v; right.textContent = heightText(v); } });
        const copy = async () => {
          const text = [topo, `NZTM ${nztmText(p)}`, latLonText(p), h != null ? heightText(h) : null].filter(Boolean).join(' · ');
          try { await navigator.clipboard.writeText(text); toast(`Copied ${text}`); } catch { toast(text, 6000); }
        };
        body.append(el('div', { class: 'button-row field-actions' },
          el('button', { class: 'btn primary', type: 'button', onclick: () => { held = null; edit(null, p); } }, 'Add waypoint'),
          el('button', { class: 'btn', type: 'button', onclick: () => { held = null; measure(p); } }, 'Measure'),
          el('button', { class: 'btn', type: 'button', onclick: copy }, 'Copy')));
        return () => { if (held === p) { held = null; render(); } };
      },
    });
    store.set('tipPress', true);
  }

  // ---- Ruler ----
  function measure(from = null) {
    ruler = from ? [from] : [];
    measuring = true;
    ctx.closeDrawer();
    sheet.open({
      kind: 'measure', title: 'Measure', subtitle: 'Tap the map to add points', size: 'fit',
      render(body) {
        const fill = () => {
          let total = 0;
          for (let i = 1; i < ruler.length; i++) total += meters(ruler[i - 1], ruler[i]);
          const last = ruler.length >= 2 ? degrees(bearing(ruler[ruler.length - 2], ruler[ruler.length - 1])) : '–';
          body.replaceChildren(
            el('div', { class: 'field-stats' },
              el('div', {}, el('small', {}, 'Distance'), el('b', {}, ruler.length >= 2 ? distance(total) : '–')),
              el('div', {}, el('small', {}, 'Bearing (true)'), el('b', {}, last)),
              el('div', {}, el('small', {}, 'Points'), el('b', {}, String(ruler.length)))),
            el('div', { class: 'button-row field-actions' },
              el('button', { class: 'btn', type: 'button', disabled: !ruler.length, onclick: () => { ruler.pop(); render(); fill(); } }, 'Undo'),
              el('button', { class: 'btn', type: 'button', disabled: !ruler.length, onclick: () => { ruler = []; render(); fill(); } }, 'Clear')));
        };
        refill = fill; fill(); render();
        return () => { measuring = false; ruler = []; refill = null; render(); };
      },
    });
  }
  let refill = null;

  /** A map tap: placing a waypoint or measuring takes it; a waypoint's pin opens it. */
  function tap(e) {
    const p = [e.lngLat.lng, e.lngLat.lat];
    if (onPlace) { onPlace(p); return true; }
    if (measuring) { ruler.push(p); render(); refill?.(); return true; }
    if (map.getLayer('field-waypoints')) {
      const q = e.point, hit = map.queryRenderedFeatures([[q.x - 14, q.y - 38], [q.x + 14, q.y + 4]], { layers: ['field-waypoints'] })[0];
      const w = hit && all().find((x) => x.id === hit.properties.id);
      if (w) { show(w); return true; }
    }
    return false;
  }

  /** The Routes tab: saved waypoints under the routes, newest first, with Export GPX. */
  function list() {
    const wp = all().slice().sort((a, b) => (b.created || 0) - (a.created || 0));
    if (!wp.length) return null;
    return el('div', { class: 'field-list' },
      el('div', { class: 'field-list-head' }, el('b', {}, 'Waypoints'), el('button', { type: 'button', class: 'link', onclick: exportGpx }, 'Export GPX')),
      ...wp.map((w) => el('button', { type: 'button', class: 'field-row', onclick: () => { ctx.closeDrawer(); ctx.flyTo(w.point, 13.5); show(w); } },
        badge(w.kind, 22),
        el('span', { class: 'text' }, el('b', {}, w.name || KINDS[w.kind]), el('small', {}, `${KINDS[w.kind]}${w.created ? ` · ${ago(w.created)}` : ''}`)))));
  }
  function exportGpx() {
    download('waypoints.gpx', gpx.waypoints(all().map((w) => ({ point: w.point, name: w.name || KINDS[w.kind], note: w.note, type: KINDS[w.kind] }))), 'application/gpx+xml');
  }

  // The website's pictures (?promo): a saved waypoint's card, and a ruler laid out as if tapped.
  const promo = {
    show: (id) => { const w = all().find((x) => x.id === id); if (w) show(w, true); },
    ruler: (points) => { measure(points[0]); for (const p of points.slice(1)) tap({ lngLat: { lng: p[0], lat: p[1] } }); },
  };
  return { tap, add, point, newWaypoint, addAt, placeOn, placeAnywhere, near, measure, list, render, promo, icon: menuIcon, get busy() { return !!onPlace || measuring; } };
}
