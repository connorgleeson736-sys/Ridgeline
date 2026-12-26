// The NZ Avalanche Advisory's regions and forecasts (avalanche.net.nz, © NZ Mountain
// Safety Council: the JSON its own website reads), for the map's avalanche layer and
// the warning on a track's summary (src/js/map/avalanche.js). Browsers cannot read it
// from another site, so the site relays it at /api/avalanche/region and
// /api/avalanche/forecast, cached at Cloudflare's edge (regions a day, forecasts 30
// minutes, as the app fetches them). Used by worker/site.js, worker/prod.js and
// functions/api/avalanche/[what].js (Cloudflare Pages).
import { store } from './edge-cache.js';

const KEEP = { region: 86400, forecast: 1800 };

export async function avalanche(what, ctx) {
  const maxAge = KEEP[what];
  if (!maxAge) return new Response('Not found', { status: 404 });
  const cache = caches.default, key = new Request(`https://avalanche.internal/${what}`);
  const hit = await cache.match(key);
  if (hit) return hit;
  let r;
  try {
    r = await fetch(`https://www.avalanche.net.nz/api/${what}`, { headers: { Accept: 'application/json', 'User-Agent': 'RazorbackMaps/1.0 (+https://razorbackmaps.co.nz)' } });
  } catch {
    return new Response(JSON.stringify({ error: 'The advisory did not answer' }), { status: 502, headers: { 'Content-Type': 'application/json' } });
  }
  if (!r.ok || !/json/i.test(r.headers.get('Content-Type') || '')) return new Response(JSON.stringify({ error: `Advisory ${r.status}` }), { status: 502, headers: { 'Content-Type': 'application/json' } });
  const body = await r.text();
  if (body.length > 4 * 1024 * 1024) return new Response(JSON.stringify({ error: 'Too large' }), { status: 502, headers: { 'Content-Type': 'application/json' } });
  const response = new Response(body, { headers: { 'Content-Type': 'application/json; charset=utf-8', 'Cache-Control': `public, max-age=${maxAge}` } });
  await store(cache, key, response, ctx);
  return response;
}
