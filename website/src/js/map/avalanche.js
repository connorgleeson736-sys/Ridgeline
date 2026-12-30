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
const issued = (f) => `Issued ${new Date(f.edited).toLocaleString('en-NZ', { day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit', hour12: false })}`;

/** Metres below a rated band that still count as close to it (the apps' AvalancheNotice.NEAR). */
export const NEAR = 150;
/** Today's danger where a line ([lon, lat] points) enters a rated region and climbs to
 * within NEAR metres of a rated band ([high]: its highest point); a valley walk under a
 * rated alpine band shows nothing. One folded row of the alerts box, as the apps; null
 * when none applies or the line's height is not known yet. */
export function notice(d, line, high) {
  if (!d || line.length < 2 || high == null) return null;
  const step = Math.max(1, Math.floor(line.length / 400));
  const hits = [];
  line.forEach((p, i) => { if (i % step && i !== line.length - 1) return; const r = regionAt(d, p); if (r && !hits.includes(r)) hits.push(r); });
  // Per region: the highest rating among the bands the line comes near (band 0 is the
  // highest; the line is near every band from the one at its top plus NEAR down).
  let best = null;
  for (const r of hits) {
    const f = d.forecasts.get(r.id);
    if (!current(f) || !(f.rating > 0)) continue;
    const from = bandAt(f, high + NEAR) ?? 0;
    let top = -1;
    f.bands.forEach((b, i) => { if (i >= from && b.rating > 0 && (top < 0 || b.rating > f.bands[top].rating)) top = i; });
    if (top >= 0 && (!best || f.bands[top].rating > best.f.bands[best.top].rating)) best = { r, f, top };
  }
  if (!best) return null;
  const { r: region, f, top } = best, rating = f.bands[top].rating;
  const at = bandAt(f, high), inside = at == null || at <= top;
  return el('details', { class: 'doc-alert av-alert', 'data-rating': String(rating) },
    el('summary', {}, `Avalanche danger: ${rating} ${name(rating)}`, el('span', { class: 'alert-meta' }, `${region.title} · ${bandLabel(f.bands[top], top)}`)),
    el('div', { class: 'doc-alert-body' },
      el('p', {}, `This route reaches ${height(high)}, ${inside ? 'in' : 'close to'} the rated band.`),
      f.dangers[0] ? el('p', {}, f.dangers[0].split('\n')[0]) : null,
      el('p', { class: 'muted' }, `NZ Avalanche Advisory. ${issued(f)}. `, el('a', { href: region.page, target: '_blank', rel: 'noopener' }, 'Full advisory ↗'))));
}
