// A walk's weather: MetService's watches and warnings where its line runs (in its
// alerts box, red), and a day-by-day forecast at its heights (a folded "Weather"
// section). Both are relayed by the site (/api/metservice, /api/weather: worker/), as
// browsers cannot read them from another site.
import { el, height } from './ui.js';

// ---- MetService's watches and warnings (CAP, read without a DOM so tests can too) ----
const decode = (s) => String(s || '').replace(/<!\[CDATA\[([\s\S]*?)\]\]>/g, '$1')
  .replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/&quot;/g, '"').replace(/&apos;|&#39;/g, "'").replace(/&#(\d+);/g, (_, n) => String.fromCodePoint(+n)).replace(/&amp;/g, '&').trim();
const tag = (xml, name) => decode(new RegExp(`<(?:[\\w-]+:)?${name}\\b[^>]*>([\\s\\S]*?)</(?:[\\w-]+:)?${name}>`).exec(xml)?.[1]);
const tags = (xml, name) => [...String(xml).matchAll(new RegExp(`<(?:[\\w-]+:)?${name}\\b[^>]*>([\\s\\S]*?)</(?:[\\w-]+:)?${name}>`, 'g'))].map((m) => m[1]);

/** A CAP alert as {event, headline, severity, colour, onset, expires, description,
 * instruction, web, areas, polygons ([lon, lat] rings)}; null when it is not current
 * (cancelled, a test, or no area). */
export function parseCap(xml) {
  if (!/<(?:[\w-]+:)?alert\b/.test(xml || '')) return null;
  if (/^(Test|Exercise|Draft)$/i.test(tag(xml, 'status')) || /^Cancel$/i.test(tag(xml, 'msgType'))) return null;
  const infos = tags(xml, 'info');
  const info = infos.find((i) => /^en/i.test(tag(i, 'language') || 'en')) || infos[0];
  if (!info) return null;
  const params = Object.fromEntries(tags(info, 'parameter').map((p) => [tag(p, 'valueName'), tag(p, 'value')]));
  const polygons = [], areas = [];
  for (const a of tags(info, 'area')) {
    const desc = tag(a, 'areaDesc');
    if (desc) areas.push(desc);
    for (const poly of tags(a, 'polygon')) {
      const ring = decode(poly).split(/\s+/).map((pair) => pair.split(',').map(Number)).filter((p) => p.length === 2 && p.every(Number.isFinite)).map(([lat, lon]) => [lon, lat]);
      if (ring.length >= 3) polygons.push(ring);
    }
  }
  if (!polygons.length) return null;
  const colour = params.ColourCode || params.colourCode || params.Colour || '';
  return {
    event: tag(info, 'event'), headline: tag(info, 'headline'), severity: tag(info, 'severity'), colour,
    onset: Date.parse(tag(info, 'onset') || tag(info, 'effective') || '') || 0, expires: Date.parse(tag(info, 'expires') || '') || 0,
    description: tag(info, 'description'), instruction: tag(info, 'instruction'), web: tag(info, 'web'), areas, polygons,
  };
}

function inRing(ring, [x, y]) {
  let inside = false;
  for (let i = 0, j = ring.length - 1; i < ring.length; j = i++) {
    const [xi, yi] = ring[i], [xj, yj] = ring[j];
    if ((yi > y) !== (yj > y) && x < ((xj - xi) * (y - yi)) / (yj - yi) + xi) inside = !inside;
  }
  return inside;
}
/** The current alerts whose areas a line ([lon, lat] points) enters, soonest first. */
export function alertsOn(alerts, line, now = Date.now()) {
  const step = Math.max(1, Math.floor(line.length / 300));
  const pts = line.filter((_, i) => !(i % step) || i === line.length - 1);
  return alerts.filter((a) => (!a.expires || a.expires > now) && a.polygons.some((r) => pts.some((p) => inRing(r, p))))
    .sort((a, b) => a.onset - b.onset);
}

let feed = null;
/** MetService's current alerts (read at most every 10 minutes); null when unreadable. */
export function warnings() {
  if (feed && Date.now() - feed.at < 10 * 60e3) return feed.promise;
  const promise = fetch('/api/metservice').then((r) => (r.ok ? r.json() : null))
    .then((j) => (Array.isArray(j?.alerts) ? j.alerts.map(parseCap).filter(Boolean) : null)).catch(() => null);
  feed = { at: Date.now(), promise };
  promise.then((v) => { if (v == null) feed = null; });
  return promise;
}

const when = (t) => new Date(t).toLocaleString('en-NZ', { timeZone: 'Pacific/Auckland', weekday: 'short', hour: 'numeric', minute: '2-digit', hour12: true }).replace(':00', '').replace(/\s?([ap])\.?m\.?/i, (_, x) => ` ${x.toLowerCase()}m`);
/** An alert as an item of the alerts box (red: as the box's other major alerts). */
export function warningItem(a) {
  const span = a.onset && a.expires ? `${when(a.onset)} – ${when(a.expires)}` : a.expires ? `Until ${when(a.expires)}` : '';
  const title = a.event ? a.event.charAt(0).toUpperCase() + a.event.slice(1).toLowerCase() : 'Weather warning';
  return el('details', { class: 'doc-alert major' },
    el('summary', {}, title, span ? el('small', { class: 'alert-meta' }, span) : null),
    el('div', { class: 'doc-alert-body' },
      a.headline && a.headline !== a.event ? el('p', {}, a.headline) : null,
      a.description ? el('p', {}, a.description) : null,
      a.instruction ? el('p', {}, a.instruction) : null,
      el('p', { class: 'muted' }, 'MetService (CC BY 4.0). ', el('a', { href: /^https:\/\//.test(a.web) ? a.web : 'https://www.metservice.com/warnings/home', target: '_blank', rel: 'noopener' }, 'Full warning ↗'))));
}

// ---- The forecast ----
const DAY = new Intl.DateTimeFormat('en-NZ', { timeZone: 'Pacific/Auckland', year: 'numeric', month: '2-digit', day: '2-digit' });
const HOUR = new Intl.DateTimeFormat('en-NZ', { timeZone: 'Pacific/Auckland', hour: 'numeric', hourCycle: 'h23' });
const COMPASS = ['N', 'NE', 'E', 'SE', 'S', 'SW', 'W', 'NW'];

/** The relayed forecast rows (worker/weather.js) as days in New Zealand time: low and
 * high °C, rain mm, the strongest wind (km/h, from), and what the day looks like
 * (sun, part, cloud, rain, snow, storm). Days with under 3 figures are left out. */
export function days(rows, now = Date.now()) {
  const out = new Map();
  for (const [time, temp, wind, from, rain, , symbol] of rows || []) {
    const t = Date.parse(time);
    if (!Number.isFinite(t) || t < now - 3600e3) continue;
    const key = DAY.format(t);
    let d = out.get(key);
    if (!d) out.set(key, d = { t, lo: Infinity, hi: -Infinity, rain: 0, wind: 0, from: null, symbols: [], n: 0 });
    d.n++;
    if (temp != null) { d.lo = Math.min(d.lo, temp); d.hi = Math.max(d.hi, temp); }
    if (rain != null) d.rain += rain;
    if (wind != null && wind * 3.6 >= d.wind) { d.wind = wind * 3.6; d.from = from; }
    const h = +HOUR.format(t);
    if (symbol && h >= 6 && h <= 18) d.symbols.push(symbol);
    else if (symbol && !d.symbols.length) d.night = symbol;
  }
  return [...out.values()].filter((d) => d.n >= 3 && Number.isFinite(d.hi)).map((d) => {
    const all = d.symbols.length ? d.symbols : [d.night || ''];
    const has = (re) => all.some((s) => re.test(s));
    const look = has(/thunder/) ? 'storm' : d.rain >= 1 && has(/snow|sleet/) ? 'snow' : d.rain >= 1 ? 'rain'
      : all.filter((s) => /cloudy|fog/.test(s) && !/partly/.test(s)).length > all.length / 2 ? 'cloud'
        : has(/partly|cloudy|fog/) ? 'part' : 'sun';
    return { t: d.t, lo: Math.round(d.lo), hi: Math.round(d.hi), rain: Math.round(d.rain), wind: Math.round(d.wind / 5) * 5, from: d.from == null ? '' : COMPASS[Math.round(d.from / 45) % 8], look };
  });
}

const forecasts = new Map();
/** The forecast at a point ([lon, lat]) and height (m), as days; null when unreadable. */
export function forecast([lon, lat], alt) {
  const key = `${lat.toFixed(3)},${lon.toFixed(3)},${Math.round(alt / 10) * 10}`;
  const hit = forecasts.get(key);
  if (hit && Date.now() - hit.at < 30 * 60e3) return hit.promise;
  const promise = fetch(`/api/weather?lat=${lat.toFixed(3)}&lon=${lon.toFixed(3)}&alt=${Math.round(alt)}`).then((r) => (r.ok ? r.json() : null))
    .then((j) => (Array.isArray(j?.rows) ? { days: days(j.rows), updated: Date.parse(j.updated) || 0 } : null)).catch(() => null);
  forecasts.set(key, { at: Date.now(), promise });
  promise.then((v) => { if (v == null) forecasts.delete(key); });
  return promise;
}

/** The heights to offer for a profile's samples ({d, h, p}): its highest point, and its
 * lowest (and a middle) when the walk climbs far enough for the weather to differ. */
export function heights(samples) {
  const known = (samples || []).filter((s) => s.h != null && s.p);
  if (!known.length) return [];
  const hi = known.reduce((a, s) => (s.h > a.h ? s : a)), lo = known.reduce((a, s) => (s.h < a.h ? s : a));
  if (hi.h - lo.h < 400) return [{ name: 'Highest', h: hi.h, p: hi.p }];
  const out = [{ name: 'Low', h: lo.h, p: lo.p }];
  if (hi.h - lo.h >= 900) {
    const mid = (hi.h + lo.h) / 2, m = known.reduce((a, s) => (Math.abs(s.h - mid) < Math.abs(a.h - mid) ? s : a));
    out.push({ name: 'Middle', h: m.h, p: m.p });
  }
  out.push({ name: 'High', h: hi.h, p: hi.p });
  return out;
}

const ICONS = {
  sun: '<circle cx="12" cy="12" r="4.6" fill="#f2b43c"/><g stroke="#f2b43c" stroke-width="1.8" stroke-linecap="round"><path d="M12 3.5v1.6M12 18.9v1.6M3.5 12h1.6M18.9 12h1.6M6 6l1.1 1.1M16.9 16.9 18 18M6 18l1.1-1.1M16.9 7.1 18 6"/></g>',
  part: '<circle cx="9.5" cy="9.5" r="3.6" fill="#f2b43c"/><path d="M8.5 18.5h9a3.6 3.6 0 0 0 0-7.2 4.6 4.6 0 0 0-8.8 1.3 3 3 0 0 0-.2 5.9z" fill="#b8bec7"/>',
  cloud: '<path d="M7 17h10a3.8 3.8 0 0 0 0-7.6 5.2 5.2 0 0 0-10 1.5A3 3 0 0 0 7 17z" fill="#9aa1ab"/>',
  rain: '<path d="M7 14h10a3.6 3.6 0 0 0 0-7.2 5 5 0 0 0-9.6 1.4A2.9 2.9 0 0 0 7 14z" fill="#8f97a3"/><g stroke="#3d7fd6" stroke-width="1.8" stroke-linecap="round"><path d="m9 16.5-.9 2.6M12.5 16.5l-.9 2.6M16 16.5l-.9 2.6"/></g>',
  snow: '<path d="M7 14h10a3.6 3.6 0 0 0 0-7.2 5 5 0 0 0-9.6 1.4A2.9 2.9 0 0 0 7 14z" fill="#8f97a3"/><g fill="#6ea8e6"><circle cx="9" cy="17.5" r="1.2"/><circle cx="12.5" cy="19.2" r="1.2"/><circle cx="16" cy="17.5" r="1.2"/></g>',
  storm: '<path d="M7 13h10a3.6 3.6 0 0 0 0-7.2 5 5 0 0 0-9.6 1.4A2.9 2.9 0 0 0 7 13z" fill="#7d8591"/><path d="m12.6 13.5-2.4 4h2.2l-1 3.8 3.6-5h-2.3l1.3-2.8z" fill="#f2b43c"/>',
};
function weatherIcon(look) {
  const s = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
  s.setAttribute('viewBox', '0 0 24 24'); s.setAttribute('class', 'wx-icon'); s.setAttribute('aria-hidden', 'true');
  s.innerHTML = `<circle cx="12" cy="12" r="12" fill="var(--chip)"/>${ICONS[look] || ICONS.cloud}`;
  return s;
}
const LOOK = { sun: 'Sunny', part: 'Partly cloudy', cloud: 'Cloudy', rain: 'Rain', snow: 'Snow', storm: 'Thunderstorms' };
const dayName = (t, i) => (i === 0 && DAY.format(t) === DAY.format(Date.now()) ? 'Today' : new Date(t).toLocaleDateString('en-NZ', { timeZone: 'Pacific/Auckland', weekday: 'long' }));

/** The folded Weather section for a profile's samples: closed, read when first opened;
 * a height to pick where the walk climbs far. null when the walk has no heights. */
export function weatherSection(samples) {
  const at = heights(samples);
  if (!at.length) return null;
  let pick = at.length - 1;
  const list = el('ul', { class: 'hut-list wx-days' });
  const note = el('p', { class: 'wx-src' });
  const tabs = at.length > 1 ? el('div', { class: 'ta-dir wx-tabs', role: 'group', 'aria-label': 'Height' }) : null;
  const show = () => {
    const h = at[pick];
    tabs?.replaceChildren(...at.map((x, i) => el('button', { type: 'button', 'aria-pressed': String(i === pick), onclick: () => { if (pick !== i) { pick = i; show(); } } }, `${x.name} · ${height(x.h)}`)));
    list.replaceChildren(el('li', { class: 'loading' }, 'Loading…'));
    note.textContent = '';
    forecast(h.p, h.h).then((f) => {
      if (at[pick] !== h) return;
      if (!f || !f.days.length) { list.replaceChildren(el('li', { class: 'notice' }, 'The forecast could not be loaded.')); return; }
      list.replaceChildren(...f.days.slice(0, 7).map((d, i) => el('li', { class: 'wx-row' }, el('div', {},
        weatherIcon(d.look),
        el('span', { class: 'hut-name' }, dayName(d.t, i), el('small', {}, LOOK[d.look])),
        el('span', { class: 'hut-km' }, `${d.hi}° / ${d.lo}°`, el('small', {}, `${d.rain} mm · ${d.from} ${d.wind}`))))));
      note.textContent = `At ${height(h.h)}${at.length === 1 ? ', the highest point' : ''} · wind km/h · MET Norway (CC BY 4.0)`;
    });
  };
  const body = el('div', { class: 'doc-section-body' }, tabs, list, note);
  let read = false;
  const item = el('details', { class: 'doc-section wx-section', ontoggle: () => { if (item.open && !read) { read = true; show(); } } }, el('summary', {}, 'Weather'), body);
  return item;
}
