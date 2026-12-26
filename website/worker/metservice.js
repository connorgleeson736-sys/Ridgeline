// MetService's current severe weather watches and warnings (its public CAP feed,
// alerts.metservice.com, CC BY 4.0), for the alerts on a walk's panel
// (src/js/map/weather.js). Browsers cannot read the feed from another site, so the
// site relays it at /api/metservice: each current alert's CAP document (XML, read in
// the browser), cached at Cloudflare's edge for 10 minutes. Used by worker/site.js,
// worker/prod.js and functions/api/metservice/index.js.
import { store } from './edge-cache.js';

const FEED = 'https://alerts.metservice.com/cap/atom';
const MAX_AGE = 600;
const UA = { 'User-Agent': 'RazorbackMaps/1.0 (+https://razorbackmaps.co.nz)' };
const json = (body, status, maxAge = 0) => new Response(JSON.stringify(body), {
  status,
  headers: { 'Content-Type': 'application/json; charset=utf-8', 'Cache-Control': maxAge ? `public, max-age=${maxAge}` : 'no-store' },
});

/** The CAP documents an Atom feed's entries link to (MetService's own addresses only). */
export function links(atom) {
  const out = [];
  for (const [entry] of String(atom).matchAll(/<entry\b[\s\S]*?<\/entry>/g)) {
    const hrefs = [...entry.matchAll(/<link\b[^>]*\bhref="([^"]+)"[^>]*>/g)].map((m) => [m[1].replace(/&amp;/g, '&'), m[0]]);
    const cap = hrefs.find(([, tag]) => /cap\+xml/.test(tag)) || hrefs.find(([h]) => /\/cap\//.test(h)) || hrefs[0];
    const id = /<id>\s*(https:[^<\s]+)\s*<\/id>/.exec(entry)?.[1]?.replace(/&amp;/g, '&');
    const href = cap?.[0] || id;
    if (href && /^https:\/\/alerts\.metservice\.com\//.test(href) && !out.includes(href)) out.push(href);
  }
  return out.slice(0, 40);
}

export async function metservice(ctx) {
  const cache = caches.default, key = new Request('https://metservice.internal/cap');
  const hit = await cache.match(key);
  if (hit) return hit;
  let atom;
  try {
    const r = await fetch(FEED, { headers: { Accept: 'application/atom+xml', ...UA } });
    if (!r.ok) return json({ error: `MetService ${r.status}` }, 502);
    atom = await r.text();
  } catch {
    return json({ error: 'MetService did not answer' }, 502);
  }
  const alerts = (await Promise.all(links(atom).map((href) => fetch(href, { headers: { Accept: 'application/cap+xml, application/xml', ...UA } })
    .then((r) => (r.ok ? r.text() : '')).catch(() => ''))))
    .filter((x) => /<alert\b/.test(x) && x.length < 2_000_000);
  const response = json({ alerts }, 200, MAX_AGE);
  await store(cache, key, response, ctx);
  return response;
}
