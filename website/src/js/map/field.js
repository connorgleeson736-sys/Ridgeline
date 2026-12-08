// Field tools, as the app's FieldUi: waypoints (placed with a tap on the map, kept in this
// browser) and a ruler with distances and bearings. Both show in the bottom sheet.
import { el, store, toast, distance, ago, confirmPopup } from './ui.js';
import { meters } from '../core/geo.js';

/** The kinds of waypoint and their colours (the app's Waypoint.KINDS and COLOURS). */
export const KINDS = ['Camp', 'Water', 'Hazard', 'Photo', 'Other'];
const COLOURS = ['#2e7d46', '#1f78c8', '#d8342b', '#8a4fc2', '#d0782c'];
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

/** A waypoint's teardrop pin (the app's WaypointIcon), drawn at 2x for the map. */
function pinImage(kind) {
  const s = 2, w = 28 * s, h = 38 * s, c = document.createElement('canvas');
  c.width = w; c.height = h;
  const g = c.getContext('2d'), r = w * 0.46, cx = w / 2, cy = r + s;
  g.fillStyle = 'rgba(0,0,0,.27)'; g.beginPath(); g.ellipse(cx, h - 2 * s, r * 0.45, 2 * s, 0, 0, 2 * Math.PI); g.fill();
  g.fillStyle = COLOURS[kind];
  g.beginPath(); g.moveTo(cx, h - 2 * s); g.lineTo(cx - r * 0.62, cy + r * 0.72); g.lineTo(cx + r * 0.62, cy + r * 0.72); g.closePath(); g.fill();
  g.beginPath(); g.arc(cx, cy, r, 0, 2 * Math.PI); g.fill();
  g.strokeStyle = '#fff'; g.lineWidth = 1.8 * s; g.beginPath(); g.arc(cx, cy, r - 0.9 * s, 0, 2 * Math.PI); g.stroke();
  // The kind's letter in the middle (the app draws a small symbol).
  g.fillStyle = '#fff'; g.font = `700 ${Math.round(r * 0.95)}px "Open Sans", sans-serif`; g.textAlign = 'center'; g.textBaseline = 'middle';
  g.fillText(KINDS[kind][0], cx, cy + s * 0.5);
  return { width: w, height: h, data: new Uint8Array(g.getImageData(0, 0, w, h).data.buffer) };
}

export function attach(ctx) {
  const { map, sheet } = ctx;
  const all = () => store.get('waypoints', []);
  const save = (list) => { if (!store.set('waypoints', list)) toast('This browser would not save the waypoint.'); render(); };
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
    map.addLayer({ id: 'field-ruler-line', type: 'line', source: 'field-ruler', filter: ['==', ['geometry-type'], 'LineString'], layout: { 'line-join': 'round', 'line-cap': 'round' }, paint: { 'line-color': RULER, 'line-width': 3, 'line-dasharray': [2, 1.2] } });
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
  function showHint() {
    hideHint();
    hint = el('button', { type: 'button', class: 'toast place-hint', onclick: () => sheet.close() }, el('b', {}, 'Tap the map to place a waypoint'), el('span', {}, 'Cancel'));
    document.getElementById('notes')?.prepend(hint);
  }
  function hideHint() { hint?.remove(); hint = null; }

  // ---- Waypoints ----
  function show(w) {
    sheet.open({
      kind: 'waypoint', title: w.name || KINDS[w.kind], subtitle: KINDS[w.kind], size: 'compact',
      render(body) {
        body.append(
          el('p', { class: 'fine' }, latLon(w.point), w.created ? ` · added ${ago(w.created)}` : ''),
          w.note ? el('p', {}, w.note) : null,
          el('div', { class: 'button-row field-actions' },
            el('button', { class: 'btn', type: 'button', onclick: () => edit(w) }, 'Edit'),
            el('button', { class: 'btn', type: 'button', onclick: () => measure(w.point) }, 'Measure'),
            el('button', { class: 'btn', type: 'button', onclick: async () => {
              if (!(await confirmPopup(`Delete “${w.name || KINDS[w.kind]}”?`, 'Delete', { danger: true }))) return;
              save(all().filter((x) => x.id !== w.id)); sheet.close();
            } }, 'Delete')));
      },
    });
  }
  /** A waypoint's sheet: name, kind and note; a new one ([w] null) waits for a tap on the map. */
  function edit(w, at = null) {
    let point = w?.point || at, kind = w?.kind ?? 0;
    sheet.open({
      kind: 'waypoint-edit', title: w ? 'Edit waypoint' : 'New waypoint', size: 'expanded',
      render(body) {
        const name = el('input', { type: 'text', class: 'field-input', placeholder: 'Name', maxlength: 80, value: w?.name || '', 'aria-label': 'Waypoint name' });
        const note = el('textarea', { class: 'field-input', placeholder: 'Note (optional)', maxlength: 500, rows: 2, 'aria-label': 'Waypoint note' }, w?.note || '');
        const where = el('p', { class: 'fine field-where' });
        const describe = () => { where.textContent = point ? latLon(point) : 'Tap the map to place it'; };
        const kinds = el('div', { class: 'field-kinds', role: 'radiogroup', 'aria-label': 'Kind' });
        const drawKinds = () => kinds.replaceChildren(...KINDS.map((k, i) => el('button', { type: 'button', role: 'radio', 'aria-checked': String(i === kind), class: i === kind ? 'on' : '', onclick: () => { kind = i; drawKinds(); } },
          el('span', { class: 'field-dot', style: `background:${COLOURS[i]}` }), k)));
        drawKinds(); describe();
        body.append(name, kinds, where, note,
          el('div', { class: 'button-row field-actions' },
            el('button', { class: 'btn', type: 'button', onclick: () => (w ? show(w) : sheet.close()) }, 'Cancel'),
            el('button', { class: 'btn primary', type: 'button', onclick: () => {
              if (!point) { toast('Tap the map to place the waypoint first.'); return; }
              const saved = { id: w?.id || Math.random().toString(36).slice(2, 12), name: name.value.trim(), kind, note: note.value.trim(), point, created: w?.created || Date.now() };
              const list = all().filter((x) => x.id !== saved.id);
              save([saved, ...list]);
              toast('Waypoint saved.');
              held = null; onPlace = null; hideHint();
              // The card replaces the form (no Back to it).
              sheet.stack = [];
              show(saved);
            } }, 'Save')));
        if (!w) onPlace = (p) => { point = p; held = p; hideHint(); describe(); render(); };
        return () => { onPlace = null; held = null; hideHint(); render(); };
      },
    });
  }
  function newWaypoint() {
    ctx.closeDrawer();
    held = null;
    edit(null);
    showHint();
  }

  // ---- Ruler ----
  function measure(from = null) {
    ruler = from ? [from] : [];
    measuring = true;
    ctx.closeDrawer();
    sheet.open({
      kind: 'measure', title: 'Measure', subtitle: 'Tap the map to add points', size: 'compact',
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
        el('span', { class: 'field-dot', style: `background:${COLOURS[w.kind]}` }),
        el('span', { class: 'text' }, el('b', {}, w.name || KINDS[w.kind]), el('small', {}, `${KINDS[w.kind]}${w.created ? ` · ${ago(w.created)}` : ''}`)))));
  }
  function exportGpx() {
    const x = (s) => String(s).replace(/[&<>"]/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' })[c]);
    const body = all().map((w) => `  <wpt lat="${w.point[1].toFixed(6)}" lon="${w.point[0].toFixed(6)}"><name>${x(w.name || KINDS[w.kind])}</name>${w.note ? `<desc>${x(w.note)}</desc>` : ''}<type>${KINDS[w.kind]}</type></wpt>`).join('\n');
    const gpx = `<?xml version="1.0" encoding="UTF-8"?>\n<gpx version="1.1" creator="Razorback Maps" xmlns="http://www.topografix.com/GPX/1/1">\n${body}\n</gpx>\n`;
    const a = el('a', { href: URL.createObjectURL(new Blob([gpx], { type: 'application/gpx+xml' })), download: 'waypoints.gpx' });
    document.body.append(a); a.click(); a.remove();
  }

  return { tap, newWaypoint, measure, list, render, get busy() { return !!onPlace || measuring; } };
}
