// The production site (razorbackmaps.co.nz). Pages, scripts, data and pictures are
// Workers static assets: served by Cloudflare without running this Worker (free,
// with _headers and _redirects applied). The Worker runs only for the paths in
// tools/deploy-prod.mjs's RUN_WORKER_FIRST: the live API routes, and the overview
// imagery, shading corrections and overview ZIPs for clients still asking this host
// (the site and apps use tiles.razorbackmaps.co.nz, R2 directly). www goes to the
// domain by a zone redirect rule, as files never reach this Worker. Deployed by
// tools/deploy-prod.mjs (from GitHub Actions: .github/workflows/website.yml).
import { docAlerts } from './doc-alerts.js';
import { teAraroa } from './te-araroa.js';
import { avalanche } from './avalanche.js';
import { weather } from './weather.js';
import { metservice } from './metservice.js';
import { notify } from './notify.js';
import { store } from './edge-cache.js';

const TILE = /^\/(tiles\/[0-9a-f]{64}\/\d+|ctiles(-q95)?\/[0-9a-f]{64}\/\d+|shade\/v1\/\d{1,2}\/\d{1,5}\/\d{1,5})\.webp$/;

export default {
  async fetch(request, env, ctx) {
    const url = new URL(request.url);
    // One address: www and the workers.dev name go to the domain.
    if (url.hostname.startsWith('www.')) return Response.redirect(`https://${url.hostname.slice(4)}${url.pathname}${url.search}`, 301);
    if (url.pathname === '/api/notify') return request.method === 'POST' ? notify(request, env) : new Response('Method not allowed', { status: 405 });
    if (request.method !== 'GET' && request.method !== 'HEAD') return new Response('Method not allowed', { status: 405 });
    // A malformed %-escape (a deliberately broken address) is a bad request, not a crash.
    let path;
    try { path = decodeURIComponent(url.pathname); } catch { return new Response('Bad request', { status: 400 }); }
    const alerts = /^\/api\/doc-alerts\/([^/]+)$/.exec(path);
    if (alerts) return docAlerts(alerts[1], ctx);
    // The NZ Avalanche Advisory's regions and forecasts (as functions/api/avalanche on Pages).
    const av = /^\/api\/avalanche\/(region|forecast)$/.exec(path);
    if (av && request.method === 'GET') return avalanche(av[1], ctx);
    // The forecast at a point and height, and MetService's watches and warnings (as functions/api on Pages).
    if (path === '/api/weather' && request.method === 'GET') return weather(url.searchParams, ctx);
    if (path === '/api/metservice' && request.method === 'GET') return metservice(ctx);
    const ta = /^\/api\/te-araroa\/(.+)$/.exec(path);
    if (ta) return teAraroa(ta[1], ctx);
    const tile = TILE.exec(path);
    if (tile && env.OVERVIEWS) {
      const cache = caches.default, hit = request.method === 'GET' ? await cache.match(request) : null;
      if (hit) return hit;
      const object = await env.OVERVIEWS.get(tile[0].slice(1));
      if (!object) return new Response('Not found', { status: 404 });
      const response = new Response(object.body, { headers: { 'Content-Type': 'image/webp', 'Cache-Control': 'public, max-age=31536000, immutable', 'Access-Control-Allow-Origin': '*', ETag: object.httpEtag } });
      if (request.method === 'GET') await store(cache, request, response, ctx);
      return request.method === 'HEAD' ? new Response(null, { headers: response.headers }) : response;
    }
    // The original overview ZIPs, for keeping all of them offline in the app (older
    // builds ask this host): resumable, one byte range at a time.
    if (env.OVERVIEWS && /^\/packs\/Ridgeline-Overviews-(NI-)?[0-9.]+-[0-9]+-of-[0-9]+\.zip$/.test(path)) return pack(request, env, path.slice(1));
    return env.ASSETS.fetch(request);
  },
};

// One byte range ("bytes=a-b", "bytes=a-" or "bytes=-n"), answered 206, as the app resumes with.
async function pack(request, env, key) {
  const m = /^bytes=(\d*)-(\d*)$/.exec(request.headers.get('Range') || '');
  const head = m ? await env.OVERVIEWS.head(key) : null;
  if (m && !head) return new Response('Not found', { status: 404 });
  let range = null;
  if (m && head) {
    const size = head.size, a = m[1] === '' ? null : +m[1], b = m[2] === '' ? null : +m[2];
    const start = a == null ? Math.max(0, size - (b ?? 0)) : a, end = a == null ? size - 1 : Math.min(size - 1, b ?? size - 1);
    if (start >= size || end < start) return new Response(null, { status: 416, headers: { 'Content-Range': `bytes */${size}` } });
    range = { offset: start, length: end - start + 1 };
  }
  const object = await env.OVERVIEWS.get(key, range ? { range } : {});
  if (!object) return new Response('Not found', { status: 404 });
  const headers = new Headers({ 'Content-Type': 'application/zip', 'Accept-Ranges': 'bytes', 'Cache-Control': 'public, max-age=86400', 'Access-Control-Allow-Origin': '*', ETag: object.httpEtag });
  if (range) headers.set('Content-Range', `bytes ${range.offset}-${range.offset + range.length - 1}/${object.size}`);
  headers.set('Content-Length', String(range ? range.length : object.size));
  return new Response(request.method === 'HEAD' ? null : object.body, { status: range ? 206 : 200, headers });
}
