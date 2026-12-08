// The NZ Avalanche Advisory (avalanche.net.nz, © NZ Mountain Safety Council), as the
// app's Avalanche and AvalancheUi: the regions tinted by today's danger with a chip
// for the region at the map's centre, and on a track's or route's summary a warning
// where its line enters a rated region. The advisory's JSON is relayed by the site
// (/api/avalanche/…), as browsers cannot read it from another site.
import { el, height } from './ui.js';

export const NAMES = ['No rating', 'Low', 'Moderate', 'Considerable', 'High', 'Extreme'];
/** The international danger scale's colours: green, yellow, orange, red, black. */
export const COLOURS = ['#9aa0a8', '#50b848', '#fff200', '#f7941e', '#ed1c24', '#231f20'];
const SITE = 'https://www.avalanche.net.nz';
/** A forecast older than this is not today's: the region shows no rating. */
const CURRENT_MS = 36 * 3600e3;
const REFRESH_MS = 30 * 60e3;
const clamp = (r) => Math.max(0, Math.min(5, r | 0));
export const name = (r) => NAMES[clamp(r)];
export const colour = (r) => COLOURS[clamp(r)];

/** "2026-12-01 15:00:51" in New Zealand time, as a timestamp (0 when unreadable). */
export function nzTime(s) {
  const m = /^(\d{4})-(\d\d)-(\d\d)[ T](\d\d):(\d\d)(?::(\d\d))?/.exec(s || '');
  if (!m) return 0;
  const wall = Date.UTC(+m[1], +m[2] - 1, +m[3], +m[4], +m[5], +(m[6] || 0));
  let fmt;
  try { fmt = new Intl.DateTimeFormat('en-US', { timeZone: 'Pacific/Auckland', hourCycle: 'h23', year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit', second: '2-digit' }); } catch { return wall - 13 * 3600e3; }
  const offset = (t) => { const p = Object.fromEntries(fmt.formatToParts(new Date(t)).map((x) => [x.type, x.value])); return Date.UTC(+p.year, +p.month - 1, +p.day, +p.hour % 24, +p.minute, +p.second) - t; };
  const first = wall - offset(wall);
  return wall - offset(first);
}

/** The advisory's regions: id, title, slug, and their polygons ([lon, lat] rings). */
export function parseRegions(json) {
  const out = [];
  for (const r of json?.regions || []) {
    let geometry;
    try { geometry = typeof r.geometry === 'string' ? JSON.parse(r.geometry) : r.geometry; } catch { continue; }
    const polygons = [];
    for (const layer of geometry?.layers || []) {
      const g = layer?.geometry;
      if (g?.type === 'Polygon') polygons.push(g.coordinates);
      else if (g?.type === 'MultiPolygon') polygons.push(...g.coordinates);
    }
    if (!polygons.length) continue;
    out.push({ id: r.id, title: r.title || '', slug: r.urlSegment || '', polygons, page: `${SITE}/region/${r.urlSegment || ''}` });
  }
  return out;
}

const plain = (html) => String(html || '').replace(/<br\s*\/?>|<\/p>/gi, '\n').replace(/<[^>]+>/g, '')
  .replace(/&nbsp;/g, ' ').replace(/&amp;/g, '&').replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/&quot;/g, '"').replace(/&#39;/g, "'").replace(/&rsquo;/g, '’')
  .split('\n').map((l) => l.trim()).filter(Boolean).join('\n').trim();

/** The latest forecast for each region: its altitude bands (rating 1–5, 0 none), dangers. */
export function parseForecasts(json) {
  const out = new Map();
  for (const f of json?.forecasts || []) {
    const region = f.regionId;
    if (region == null) continue;
    const edited = nzTime(f.lastEdited);
    if ((out.get(region)?.edited ?? -1) >= edited) continue;
    const bands = (f.altitudeDanger || []).map((b) => ({ rating: b.rating >= 1 && b.rating <= 5 ? b.rating : 0, from: b.altitudeFrom ?? null, to: b.altitudeTo ?? null, description: b.description || '' }));
    const dangers = (f.avalancheDangers || []).map((d) => plain(d.description)).filter(Boolean);
    out.set(region, { region, edited, bands, dangers, rating: Math.max(0, ...bands.map((b) => b.rating)) });
  }
  return out;
}

export const current = (f, now = Date.now()) => !!f && f.edited > 0 && now - f.edited < CURRENT_MS;
/** "Above 2,000 m", "1,500–2,000 m", "Below 1,500 m". */
export function bandLabel(b, i) {
  const m = (v) => `${v.toLocaleString('en-NZ')} m`;
  if (i === 0 && b.from != null) return `Above ${m(b.from)}`;
  if (b.from != null && b.to != null) return `${b.from.toLocaleString('en-NZ')}–${m(b.to)}`;
  if (b.from != null) return `Below ${m(b.from)}`;
  return 'All heights';
}
/** The band a height falls in (0 top, 1 middle, 2 bottom). */
export function bandAt(f, h) {
  if (f.bands.length < 3) return null;
  const top = f.bands[0].from, bottom = f.bands[2].from;
  if (top == null || bottom == null) return null;
  return h >= top ? 0 : h >= bottom ? 1 : 2;
}

function inRing(ring, x, y) {
  let inside = false;
  for (let i = 0, j = ring.length - 1; i < ring.length; j = i++) {
    const [xi, yi] = ring[i], [xj, yj] = ring[j];
    if ((yi > y) !== (yj > y) && x < ((xj - xi) * (y - yi)) / (yj - yi) + xi) inside = !inside;
  }
  return inside;
}
/** Whether a region holds a point ([lon, lat]): in a polygon's outer ring and none of its holes. */
export const contains = (r, [x, y]) => r.polygons.some((p) => p.length && inRing(p[0], x, y) && !p.slice(1).some((h) => inRing(h, x, y)));

// ---- The feed: fetched when wanted, at most every 30 minutes ----
let data = null, loading = null;
const listeners = new Set();
export const listen = (f) => { listeners.add(f); return () => listeners.delete(f); };
export const feed = () => data;
export function want() {
  if (data && Date.now() - data.fetched < REFRESH_MS) return Promise.resolve(data);
  if (loading) return loading;
  const get = (what) => fetch(`/api/avalanche/${what}`).then((r) => { if (!r.ok) throw new Error(`HTTP ${r.status}`); return r.json(); });
  loading = Promise.all([get('region'), get('forecast')]).then(([regions, forecasts]) => {
    data = { regions: parseRegions(regions), forecasts: parseForecasts(forecasts), fetched: Date.now() };
    for (const f of listeners) f(data);
    return data;
  }).catch(() => data).finally(() => { loading = null; });
  return loading;
}
const regionAt = (d, p) => d.regions.find((r) => contains(r, p)) || null;
/** Today's rating for a region (0 when none is current). */
const rating = (d, r) => { const f = d.forecasts.get(r.id); return current(f) ? f.rating : 0; };
const issued = (f) => `Issued ${new Date(f.edited).toLocaleString('en-NZ', { day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit', hour12: false })}`;
const dot = (r) => el('span', { class: 'av-dot', style: `background:${colour(r)}` });

/** Today's danger where a line ([lon, lat] points) enters a rated region, and whether
 * it reaches the band rated ([high]: its highest point); null when none is rated. */
export function notice(d, line, high) {
  if (!d || line.length < 2) return null;
  const step = Math.max(1, Math.floor(line.length / 400));
  const hits = [];
  line.forEach((p, i) => { if (i % step && i !== line.length - 1) return; const r = regionAt(d, p); if (r && !hits.includes(r)) hits.push(r); });
  const rated = hits.map((r) => [r, d.forecasts.get(r.id)]).filter(([, f]) => current(f) && f.rating > 0).sort((a, b) => b[1].rating - a[1].rating)[0];
  if (!rated) return null;
  const [region, f] = rated;
  const top = f.bands.findIndex((b) => b.rating === f.rating);
  const where = top >= 0 ? bandLabel(f.bands[top], top) : null;
  const reach = high != null ? ` This route reaches ${height(high)}.` : '';
  const band = high != null ? bandAt(f, high) : null;
  const within = band != null && top >= 0 && band <= top ? ' It enters the rated band.' : '';
  const tint = colour(f.rating);
  return el('div', { class: 'av-notice', style: `--av:${tint}` },
    el('p', { class: 'av-head' }, dot(f.rating), el('b', {}, `Avalanche danger: ${f.rating} ${name(f.rating)}`)),
    el('p', {}, `${region.title}${where ? ` · ${where}` : ''}.${reach}${within}`),
    f.dangers[0] ? el('p', { class: 'av-danger' }, f.dangers[0].split('\n')[0]) : null,
    el('a', { href: region.page, target: '_blank', rel: 'noopener' }, `${issued(f)} · Full advisory ›`));
}

/** The diagonal hatching in a danger colour (the app's avalanche regions). */
function hatchIn(colour, pixelRatio = 2) {
  const size = Math.round(12 * pixelRatio);
  const c = typeof OffscreenCanvas === 'function' ? new OffscreenCanvas(size, size) : Object.assign(document.createElement('canvas'), { width: size, height: size });
  const g = c.getContext('2d');
  g.strokeStyle = colour; g.globalAlpha = 0.45; g.lineWidth = 1.6 * pixelRatio;
  g.beginPath();
  for (const o of [-size, 0, size]) { g.moveTo(o, size); g.lineTo(o + size, 0); }
  g.stroke();
  return { image: g.getImageData(0, 0, size, size), pixelRatio };
}
export function addImages(map) {
  COLOURS.forEach((c, i) => { const id = `av-hatch-${i}`; if (!map.hasImage(id)) { const h = hatchIn(c); map.addImage(id, h.image, { pixelRatio: h.pixelRatio }); } });
}
/** The layers (under the routes and names: before [beforeId]). */
export function layers() {
  return [
    { id: 'avalanche-fill', type: 'fill', source: 'avalanche', layout: { visibility: 'none' }, paint: { 'fill-pattern': ['concat', 'av-hatch-', ['to-string', ['get', 'rating']]] } },
    { id: 'avalanche-line', type: 'line', source: 'avalanche', layout: { visibility: 'none', 'line-join': 'round' }, paint: { 'line-color': ['get', 'colour'], 'line-width': ['interpolate', ['linear'], ['zoom'], 5, 1.2, 12, 2.6], 'line-opacity': 0.9 } },
  ];
}

/** The layer on the map and its chip: the region at the map's centre, its bands on a tap. */
export function attach(map, { enabled, host }) {
  const label = el('span', { class: 'av-label' });
  const chipDot = el('span', { class: 'av-dot' });
  const card = el('div', { class: 'av-card', hidden: true });
  const chip = el('button', { type: 'button', class: 'av-chip', hidden: true, onclick: () => { card.hidden = !card.hidden; if (!card.hidden) fill(); } }, chipDot, label);
  const box = el('div', { class: 'av-holder' }, chip, card);
  host.append(box);
  let region = null, shownKey = '';
  function fill() {
    const d = feed(), r = region;
    if (!d || !r) return;
    const f = d.forecasts.get(r.id);
    const rows = !current(f) ? [el('p', {}, 'No forecast is current for this region. Forecasts are issued in the snow season.')]
      : f.bands.map((b, i) => el('div', { class: 'av-band' }, el('span', {}, bandLabel(b, i)), b.rating > 0 ? dot(b.rating) : null, el('span', { class: b.rating ? '' : 'muted' }, b.rating > 0 ? `${b.rating} ${name(b.rating)}` : /snow/i.test(b.description) ? 'No snow' : 'No rating')));
    card.replaceChildren(el('p', { class: 'av-title' }, `Avalanche advisory · ${r.title}`), ...rows,
      current(f) && f.dangers[0] ? el('p', { class: 'av-danger' }, f.dangers[0].split('\n')[0]) : null,
      el('a', { href: r.page, target: '_blank', rel: 'noopener' }, `${f ? `${issued(f)} · ` : ''}avalanche.net.nz ›`));
  }
  function refresh() {
    const on = enabled();
    for (const id of ['avalanche-fill', 'avalanche-line']) if (map.getLayer(id)) map.setLayoutProperty(id, 'visibility', on ? 'visible' : 'none');
    if (on) want();
    const d = feed();
    const key = on && d ? d.regions.map((r) => `${r.id}:${rating(d, r)}`).join() : '';
    if (key !== shownKey && map.getSource('avalanche')) {
      shownKey = key;
      map.getSource('avalanche').setData({ type: 'FeatureCollection', features: key ? d.regions.map((r) => ({ type: 'Feature', properties: { id: r.id, rating: rating(d, r), colour: colour(rating(d, r)) }, geometry: { type: 'MultiPolygon', coordinates: r.polygons } })) : [] });
    }
    const c = map.getCenter();
    const r = on && d ? regionAt(d, [c.lng, c.lat]) : null;
    if (!r) { chip.hidden = true; card.hidden = true; region = null; return; }
    if (region?.id !== r.id) card.hidden = true;
    region = r;
    const n = rating(d, r);
    chipDot.style.background = colour(n);
    label.textContent = `${r.title} · ${n > 0 ? name(n) : 'No current forecast'}`;
    chip.setAttribute('aria-label', `Avalanche advisory: ${label.textContent}. Show altitude bands.`);
    chip.hidden = false;
    if (!card.hidden) fill();
  }
  listen(refresh);
  map.on('moveend', refresh);
  map.on('load', refresh);
  return { refresh };
}
