// Deploys dist/ to the production site: Workers static assets plus worker/prod.js,
// on the custom domains, with the overview imagery's bucket on its own domain.
//   NODE_ENV=production SITE_URL=https://razorbackmaps.co.nz OVERVIEW_URL=https://tiles.razorbackmaps.co.nz node build.mjs
//   CLOUDFLARE_ACCOUNT_ID=… CLOUDFLARE_API_TOKEN=… node tools/deploy-prod.mjs
// The test copy (tools/deploy-test.mjs, workers.dev) is separate and unaffected.
// SKIP_DOMAINS=1 with another SITE_WORKER: a preview on that Worker's workers.dev
// address, attaching no domains (the workflow checks it before the real deploy).
// Runs from GitHub Actions (.github/workflows/website.yml): the upload's one-time key
// is refused through a proxy that injects the account token.
import { readFileSync, readdirSync, statSync } from 'node:fs';
import { join, relative, extname } from 'node:path';
import { createHash } from 'node:crypto';
import { fileURLToPath } from 'node:url';

const here = fileURLToPath(new URL('..', import.meta.url));
const dist = join(here, 'dist');
const account = process.env.CLOUDFLARE_ACCOUNT_ID, token = process.env.CLOUDFLARE_API_TOKEN;
if (!account || !token) throw new Error('Set CLOUDFLARE_ACCOUNT_ID and CLOUDFLARE_API_TOKEN');
const script = process.env.SITE_WORKER || 'razorback-maps';
const domain = process.env.SITE_DOMAIN || 'razorbackmaps.co.nz';
const tilesDomain = process.env.TILES_DOMAIN || `tiles.${domain}`;
const overviewBucket = process.env.OVERVIEW_BUCKET || 'ridgeline-overviews';
const signups = process.env.SIGNUP_BUCKET || 'razorback-signups';
const api = `https://api.cloudflare.com/client/v4/accounts/${account}`;
const auth = { Authorization: `Bearer ${token}` };

async function call(method, url, body, headers = {}, bearer = auth) {
  for (let attempt = 0; ; attempt++) {
    let r;
    try { r = await fetch(url, { method, body, headers: { ...bearer, ...headers } });
    } catch (e) { if (attempt >= 5) throw e; await new Promise((s) => setTimeout(s, 1500 * 2 ** attempt)); continue; } // dropped connection: retry
    if (r.ok) return r;
    if (attempt >= 5 || (r.status < 500 && r.status !== 429)) throw new Error(`${method} ${url.replace(api, '')}: ${r.status} ${(await r.text()).slice(0, 400)}`);
    await new Promise((s) => setTimeout(s, 1500 * 2 ** attempt));
  }
}
const json = async (r) => (await r.json()).result;
// Each file's type travels with its upload (Cloudflare serves it from that).
const TYPES = { '.html': 'text/html; charset=utf-8', '.css': 'text/css; charset=utf-8', '.js': 'text/javascript; charset=utf-8', '.mjs': 'text/javascript; charset=utf-8', '.json': 'application/json', '.tsv': 'text/tab-separated-values; charset=utf-8', '.png': 'image/png', '.jpg': 'image/jpeg', '.webp': 'image/webp', '.svg': 'image/svg+xml', '.xml': 'application/xml', '.txt': 'text/plain; charset=utf-8', '.webmanifest': 'application/manifest+json', '.ttf': 'font/ttf', '.woff2': 'font/woff2', '.ico': 'image/x-icon', '.gz': 'application/gzip', '.md': 'text/markdown; charset=utf-8' };
const typeOf = (f) => TYPES[extname(f).toLowerCase()] || 'application/octet-stream';
// The only paths that run the Worker (each counts as a Worker request); every other
// request is a static asset, served by Cloudflare without it.
const RUN_WORKER_FIRST = ['/api/*', '/tiles/*', '/ctiles/*', '/ctiles-q95/*', '/shade/*', '/packs/*'];
const skipDomains = process.env.SKIP_DOMAINS === '1';
if (skipDomains && script === 'razorback-maps') throw new Error('SKIP_DOMAINS is for a preview Worker: set SITE_WORKER');

// Guard: a production build (its own address, indexable).
const robots = readFileSync(join(dist, 'robots.txt'), 'utf8');
if (!robots.includes(`${domain}/sitemap.xml`)) throw new Error(`dist/ is not a production build for ${domain} (robots.txt)`);

// SITE_FROM=r2: the site is already deployed as the test copy is (tools/deploy-test.mjs
// with SITE_BUCKET/SITE_WORKER/SIGNUP_BUCKET: pages through the Worker, from R2); only
// the domains are attached here, and the Worker's workers.dev address is turned off.
// (Static assets need Cloudflare's one-time upload key, which a proxy that injects
// the account token replaces.)
const fromR2 = process.env.SITE_FROM === 'r2';
let fileCount = 'from R2';
if (!fromR2) {
// ---- Static assets: a manifest of hashes; only files Cloudflare lacks are sent ----
const files = [];
const walk = (d) => { for (const f of readdirSync(d)) { const p = join(d, f); if (statSync(p).isDirectory()) walk(p); else files.push(relative(dist, p).split('\\').join('/')); } };
walk(dist);
// _headers and _redirects are rules, not files: they go in the assets config.
const rules = new Set(['_headers', '_redirects']);
fileCount = files.length - files.filter((f) => rules.has(f)).length;
const manifest = {}, byHash = new Map();
for (const f of files) {
  if (rules.has(f)) continue;
  const bytes = readFileSync(join(dist, f));
  // The type is part of the hash: a file first stored with another type is sent again.
  const hash = createHash('sha256').update(bytes).update(extname(f)).update(typeOf(f)).digest('hex').slice(0, 32);
  manifest[`/${f}`] = { hash, size: bytes.length };
  byHash.set(hash, f);
}
const session = await json(await call('POST', `${api}/workers/scripts/${script}/assets-upload-session`, JSON.stringify({ manifest }), { 'Content-Type': 'application/json' }));
let completion = session.jwt, uploaded = 0;
for (const bucket of session.buckets || []) {
  const form = new FormData();
  for (const hash of bucket) {
    const f = byHash.get(hash);
    form.append(hash, new Blob([readFileSync(join(dist, f)).toString('base64')], { type: typeOf(f) }), hash);
    uploaded++;
  }
  const r = await call('POST', `${api}/workers/assets/upload?base64=true`, form, {}, { Authorization: `Bearer ${session.jwt}` });
  const body = await r.json();
  if (body.result?.jwt) completion = body.result.jwt;
}

// ---- The Worker ----
const buckets = (await json(await call('GET', `${api}/r2/buckets`))).buckets;
if (!buckets.some((b) => b.name === signups)) await call('POST', `${api}/r2/buckets`, JSON.stringify({ name: signups }), { 'Content-Type': 'application/json' });
const form = new FormData();
form.append('metadata', new Blob([JSON.stringify({
  main_module: 'prod.js', compatibility_date: '2026-10-01',
  assets: { jwt: completion, config: {
    html_handling: 'auto-trailing-slash', not_found_handling: '404-page', run_worker_first: RUN_WORKER_FIRST,
    _headers: readFileSync(join(dist, '_headers'), 'utf8'), _redirects: readFileSync(join(dist, '_redirects'), 'utf8'),
  } },
  bindings: [{ type: 'assets', name: 'ASSETS' }, { type: 'r2_bucket', name: 'OVERVIEWS', bucket_name: overviewBucket }, { type: 'r2_bucket', name: 'SIGNUPS', bucket_name: signups }],
})], { type: 'application/json' }));
for (const m of ['prod.js', 'doc-alerts.js', 'te-araroa.js', 'avalanche.js', 'weather.js', 'metservice.js', 'notify.js', 'edge-cache.js']) form.append(m, new Blob([readFileSync(join(here, 'worker', m), 'utf8')], { type: 'application/javascript+module' }), m);
await call('PUT', `${api}/workers/scripts/${script}`, form);
} else await call('POST', `${api}/workers/scripts/${script}/subdomain`, JSON.stringify({ enabled: false, previews_enabled: false }), { 'Content-Type': 'application/json' });

if (skipDomains) {
  await call('POST', `${api}/workers/scripts/${script}/subdomain`, JSON.stringify({ enabled: true, previews_enabled: false }), { 'Content-Type': 'application/json' });
  const sub = (await json(await call('GET', `${api}/workers/subdomain`))).subdomain;
  console.log(JSON.stringify({ files: fileCount, preview: `https://${script}.${sub}.workers.dev/` }));
  process.exit(0);
}

// ---- Domains ----
const zone = (await json(await call('GET', `https://api.cloudflare.com/client/v4/zones?name=${domain}`)))[0];
if (!zone) throw new Error(`${domain} is not on this Cloudflare account`);
const attached = await json(await call('GET', `${api}/workers/domains`));
for (const hostname of [domain, `www.${domain}`]) {
  if (attached.some((d) => d.hostname === hostname && d.service === script)) continue;
  await call('PUT', `${api}/workers/domains`, JSON.stringify({ environment: 'production', hostname, service: script, zone_id: zone.id }), { 'Content-Type': 'application/json' });
}
// www → the domain: files never run the Worker, so a zone redirect rule does it.
// Best effort: a token without the zone's rules permission only warns.
try {
  const phase = `https://api.cloudflare.com/client/v4/zones/${zone.id}/rulesets/phases/http_request_dynamic_redirect/entrypoint`;
  const current = await fetch(phase, { headers: auth }).then((r) => (r.ok ? r.json() : null)).then((b) => b?.result?.rules || []).catch(() => []);
  const ref = 'www-to-domain';
  if (!current.some((r) => r.ref === ref)) {
    const rule = { ref, description: `www.${domain} to ${domain}`, expression: `(http.host eq "www.${domain}")`, action: 'redirect',
      action_parameters: { from_value: { status_code: 301, preserve_query_string: true, target_url: { expression: `concat("https://${domain}", http.request.uri.path)` } } } };
    const keep = current.map(({ id, version, last_updated, ...r }) => r);
    await call('PUT', phase, JSON.stringify({ rules: [...keep, rule] }), { 'Content-Type': 'application/json' });
  }
} catch (e) { console.warn(`warning: www redirect rule not set (${e.message})`); }
const r2domains = (await json(await call('GET', `${api}/r2/buckets/${overviewBucket}/domains/custom`))).domains || [];
if (!r2domains.some((d) => d.domain === tilesDomain)) await call('POST', `${api}/r2/buckets/${overviewBucket}/domains/custom`, JSON.stringify({ domain: tilesDomain, zoneId: zone.id, enabled: true, minTLS: '1.2' }), { 'Content-Type': 'application/json' });
console.log(JSON.stringify({ files: fileCount, site: `https://${domain}/`, tiles: `https://${tilesDomain}/` }));
