// Uploads dist/ to an R2 bucket and serves it with worker/site.js on the
// account's workers.dev address: a test copy before Cloudflare Pages.
//   NOINDEX=1 SITE_URL=https://<name>.<subdomain>.workers.dev OVERVIEW_URL=$SITE_URL node build.mjs
// (the Worker also serves the app's overview tiles from their bucket, edge-cached)
//   CLOUDFLARE_ACCOUNT_ID=… CLOUDFLARE_API_TOKEN=… node tools/deploy-test.mjs
import { readFileSync, readdirSync, statSync } from 'node:fs';
import { join, relative, extname } from 'node:path';
import { createHash } from 'node:crypto';
import { fileURLToPath } from 'node:url';

const here = fileURLToPath(new URL('..', import.meta.url));
const dist = join(here, 'dist');
const account = process.env.CLOUDFLARE_ACCOUNT_ID, token = process.env.CLOUDFLARE_API_TOKEN;
const bucket = process.env.SITE_BUCKET || 'bushline-site', script = process.env.SITE_WORKER || 'bushline-maps';
const api = `https://api.cloudflare.com/client/v4/accounts/${account}`;
const auth = { Authorization: `Bearer ${token}` };
const TYPES = { '.html': 'text/html; charset=utf-8', '.css': 'text/css; charset=utf-8', '.js': 'text/javascript; charset=utf-8', '.mjs': 'text/javascript; charset=utf-8', '.json': 'application/json', '.tsv': 'text/tab-separated-values; charset=utf-8', '.png': 'image/png', '.jpg': 'image/jpeg', '.webp': 'image/webp', '.svg': 'image/svg+xml', '.xml': 'application/xml', '.txt': 'text/plain; charset=utf-8', '.webmanifest': 'application/manifest+json', '.ttf': 'font/ttf' };
async function call(method, url, body, headers = {}) {
  for (let attempt = 0; ; attempt++) {
    let r;
    try { r = await fetch(url, { method, body, headers: { ...auth, ...headers } });
    } catch (e) { if (attempt >= 5) throw e; await new Promise((s) => setTimeout(s, 1500 * 2 ** attempt)); continue; } // dropped connection: retry
    if (r.ok) return r;
    // Retry server errors and rate limits (429), backing off.
    if (attempt >= 5 || (r.status < 500 && r.status !== 429)) throw new Error(`${method} ${url.replace(api, '')}: ${r.status} ${(await r.text()).slice(0, 300)}`);
    // Over Cloudflare's limit it stays refused for a while: wait as long as it says.
    await new Promise((s) => setTimeout(s, r.status === 429 ? 1000 * Math.min(300, +r.headers.get('retry-after') || 60) : 1500 * 2 ** attempt));
  }
}

const buckets = await (await call('GET', `${api}/r2/buckets`)).json();
// The site's files, and the "Get notified" sign-ups (private: the Worker never serves it).
const signups = process.env.SIGNUP_BUCKET || `${bucket}-signups`;
for (const name of [bucket, signups]) if (!buckets.result.buckets.some((b) => b.name === name)) await call('POST', `${api}/r2/buckets`, JSON.stringify({ name }), { 'Content-Type': 'application/json' });

const files = [];
const walk = (d) => { for (const f of readdirSync(d)) { const p = join(d, f); if (statSync(p).isDirectory()) walk(p); else files.push(relative(dist, p).split('\\').join('/')); } };
walk(dist);
// Only files that changed since the last deploy (a manifest of hashes in the bucket).
const objectUrl = (key) => `${api}/r2/buckets/${bucket}/objects/${key.split('/').map(encodeURIComponent).join('/')}`;
let previous = {};
try { const r = await fetch(objectUrl('_deploy-manifest.json'), { headers: auth }); if (r.ok) previous = await r.json(); } catch { previous = {}; }
const manifest = Object.fromEntries(files.map((key) => [key, createHash('sha256').update(readFileSync(join(dist, key))).digest('hex')]));
const changed = files.filter((key) => previous[key] !== manifest[key]);
// Pages last: they name the new scripts, styles and data, so a page put up before those
// would open half loaded until the rest arrived.
const page = (key) => key.endsWith('.html');
// Cloudflare takes 1,200 API calls in five minutes: a larger deploy keeps under that, one
// upload each 270 ms, and notes what is up as it goes, so one cut short carries on from there.
const pace = changed.length > 1000 ? 270 : 0;
let turn = Date.now();
const wait = async () => { if (!pace) return; turn = Math.max(turn + pace, Date.now()); await new Promise((s) => setTimeout(s, turn - Date.now())); };
const up = { ...previous };
const note = () => call('PUT', objectUrl('_deploy-manifest.json'), JSON.stringify(up), { 'Content-Type': 'application/json' });
let done = 0;
for (const batch of [changed.filter((k) => !page(k)), changed.filter(page)]) {
  let next = 0;
  await Promise.all(Array.from({ length: 16 }, async () => {
    while (next < batch.length) {
      const key = batch[next++];
      const type = TYPES[extname(key)] || 'application/octet-stream';
      await wait();
      await call('PUT', objectUrl(key), readFileSync(join(dist, key)), { 'Content-Type': type });
      up[key] = manifest[key];
      if (++done % 200 === 0) { console.log(`${done} of ${changed.length}`); await note(); }
    }
  }));
}
await call('PUT', objectUrl('_deploy-manifest.json'), JSON.stringify(manifest), { 'Content-Type': 'application/json' });

const source = readFileSync(join(here, 'worker/site.js'), 'utf8')
  .replace('__HEADERS__', JSON.stringify(readFileSync(join(dist, '_headers'), 'utf8')))
  .replace('__REDIRECTS__', JSON.stringify(readFileSync(join(dist, '_redirects'), 'utf8')));
const form = new FormData();
form.append('metadata', new Blob([JSON.stringify({ main_module: 'site.js', compatibility_date: '2026-10-01', bindings: [{ type: 'r2_bucket', name: 'SITE', bucket_name: bucket }, { type: 'r2_bucket', name: 'OVERVIEWS', bucket_name: process.env.OVERVIEW_BUCKET || 'ridgeline-overviews' }, { type: 'r2_bucket', name: 'SIGNUPS', bucket_name: signups }] })], { type: 'application/json' }));
form.append('site.js', new Blob([source], { type: 'application/javascript+module' }), 'site.js');
form.append('doc-alerts.js', new Blob([readFileSync(join(here, 'worker/doc-alerts.js'), 'utf8')], { type: 'application/javascript+module' }), 'doc-alerts.js');
form.append('te-araroa.js', new Blob([readFileSync(join(here, 'worker/te-araroa.js'), 'utf8')], { type: 'application/javascript+module' }), 'te-araroa.js');
form.append('avalanche.js', new Blob([readFileSync(join(here, 'worker/avalanche.js'), 'utf8')], { type: 'application/javascript+module' }), 'avalanche.js');
for (const m of ['weather.js', 'metservice.js']) form.append(m, new Blob([readFileSync(join(here, 'worker', m), 'utf8')], { type: 'application/javascript+module' }), m);
form.append('notify.js', new Blob([readFileSync(join(here, 'worker/notify.js'), 'utf8')], { type: 'application/javascript+module' }), 'notify.js');
form.append('edge-cache.js', new Blob([readFileSync(join(here, 'worker/edge-cache.js'), 'utf8')], { type: 'application/javascript+module' }), 'edge-cache.js');
await call('PUT', `${api}/workers/scripts/${script}`, form);
await call('POST', `${api}/workers/scripts/${script}/subdomain`, JSON.stringify({ enabled: true, previews_enabled: false }), { 'Content-Type': 'application/json' });
const sub = (await (await call('GET', `${api}/workers/subdomain`)).json()).result.subdomain;
console.log(JSON.stringify({ files: files.length, uploaded: changed.length, url: `https://${script}.${sub}.workers.dev/` }));
