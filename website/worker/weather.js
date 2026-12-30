// The weather forecast for a point and height, from MET Norway's Locationforecast
// (api.met.no, CC BY 4.0: free, worldwide, adjusted to the height asked), for a walk's
// Weather section (src/js/map/weather.js). MET Norway asks for an identifying
// User-Agent and cached answers, which browsers cannot give, so the site relays it at
// /api/weather?lat=&lon=&alt=, rounded (about 100 m, 10 m of height) and cached at
// Cloudflare's edge for 30 minutes. Only the figures the panel uses are passed on:
// [time, temperature °C, wind m/s, wind from °, rain mm, hours the rain covers, symbol].
// Used by worker/site.js, worker/prod.js and functions/api/weather/index.js.
import { store } from './edge-cache.js';

const MAX_AGE = 1800;
const json = (body, status, maxAge = 0) => new Response(JSON.stringify(body), {
  status,
  headers: { 'Content-Type': 'application/json; charset=utf-8', 'Cache-Control': maxAge ? `public, max-age=${maxAge}` : 'no-store' },
});

/** MET Norway's compact forecast as rows: the next hour's rain and symbol where it gives
 * hourly steps, else the next six hours'. */
export function trim(forecast) {
  const out = [];
  for (const t of forecast?.properties?.timeseries || []) {
    const d = t?.data, now = d?.instant?.details;
    if (!now || typeof t.time !== 'string') continue;
    const one = d.next_1_hours, six = d.next_6_hours, next = one || six;
    out.push([t.time, now.air_temperature ?? null, now.wind_speed ?? null, now.wind_from_direction ?? null,
      next?.details?.precipitation_amount ?? null, one ? 1 : six ? 6 : 0, next?.summary?.symbol_code || '']);
  }
  return out;
}

export async function weather(params, ctx) {
  const lat = +params.get('lat'), lon = +params.get('lon'), alt = +params.get('alt');
  // New Zealand and its outlying islands only.
  if (!(lat > -53 && lat < -28 && lon > 165 && lon <= 180) || !(alt > -100 && alt < 4000)) return json({ error: 'Not a New Zealand point' }, 400);
  const q = `lat=${lat.toFixed(3)}&lon=${lon.toFixed(3)}&altitude=${Math.round(alt / 10) * 10}`;
  const cache = caches.default, key = new Request(`https://weather.internal/?${q}`);
  const hit = await cache.match(key);
  if (hit) return hit;
  let r;
  try {
    r = await fetch(`https://api.met.no/weatherapi/locationforecast/2.0/compact?${q}`, { headers: { Accept: 'application/json', 'User-Agent': 'RazorbackMaps/1.0 (+https://razorbackmaps.co.nz)' } });
  } catch {
    return json({ error: 'The forecast did not answer' }, 502);
  }
  if (!r.ok) return json({ error: `Forecast ${r.status}` }, 502);
  let body;
  try { body = await r.json(); } catch { return json({ error: 'Unreadable forecast' }, 502); }
  const response = json({ updated: body?.properties?.meta?.updated_at || '', rows: trim(body) }, 200, MAX_AGE);
  await store(cache, key, response, ctx);
  return response;
}
