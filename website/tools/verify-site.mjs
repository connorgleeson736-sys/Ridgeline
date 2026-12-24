// Checks a deployed copy of the site: pages, headers, redirects, the 404 page, the
// rule files kept private, and the Worker's API routes.
//   node tools/verify-site.mjs https://razorbackmaps.co.nz/ [--www]
// Exits 1 on the first run of failures (all listed). --www also checks that
// www.<host> redirects to the domain.
import { existsSync, readFileSync, readdirSync, statSync } from 'node:fs';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = fileURLToPath(new URL('..', import.meta.url));
if (!/^https:\/\//.test(process.argv[2] || '')) { console.error('usage: verify-site.mjs https://<host>/ [--www]'); process.exit(2); }
const base = new URL(process.argv[2]);
const www = process.argv.includes('--www');
const failures = [];
const check = (ok, what) => { console.log(`${ok ? 'ok  ' : 'FAIL'} ${what}`); if (!ok) failures.push(what); };
const get = async (path, init = {}) => {
  for (let attempt = 0; ; attempt++) {
    try { return await fetch(new URL(path, base), { redirect: 'manual', ...init }); }
    catch (e) { if (attempt >= 3) throw e; await new Promise((s) => setTimeout(s, 2000 * (attempt + 1))); }
  }
};

// The built JS folder: its name is the content hash the pages ask for.
const jsHash = readdirSync(join(here, 'dist/js')).find((d) => /^[0-9a-f]{10}$/.test(d));
const robots = readFileSync(join(here, 'dist/robots.txt'), 'utf8');

let r = await get('/');
const home = await r.text();
check(r.status === 200 && home.includes('Razorback Maps'), `/ is the home page (${r.status})`);
check((r.headers.get('content-type') || '').startsWith('text/html'), `/ is HTML (${r.headers.get('content-type')})`);
check((r.headers.get('content-security-policy') || '').includes("default-src 'self'"), '/ has the Content-Security-Policy from _headers');
check(r.headers.get('x-content-type-options') === 'nosniff', '/ has X-Content-Type-Options');
check(!!r.headers.get('strict-transport-security'), '/ has Strict-Transport-Security');

r = await get(`/js/${jsHash}/map/main.js`);
check(r.status === 200, `/js/${jsHash}/map/main.js (${r.status})`);
check((r.headers.get('content-type') || '').includes('javascript'), `main.js is JavaScript (${r.headers.get('content-type')})`);
check((r.headers.get('cache-control') || '').includes('immutable'), `main.js is cached for a year (${r.headers.get('cache-control')})`);

// One of the data files (some of the hashes hold a folder instead).
const dataDir = readdirSync(join(here, 'dist/data')).find((d) => /^[0-9a-f]{10}$/.test(d) && statSync(join(here, 'dist/data', d, readdirSync(join(here, 'dist/data', d))[0])).isFile());
if (dataDir) {
  const file = readdirSync(join(here, 'dist/data', dataDir))[0];
  r = await get(`/data/${dataDir}/${file}`);
  check(r.status === 200 && (r.headers.get('cache-control') || '').includes('immutable'), `/data/${dataDir}/${file} is served and cached for a year (${r.status})`);
  if (file.endsWith('.json')) check((r.headers.get('content-type') || '').includes('json'), `${file} is JSON (${r.headers.get('content-type')})`);
}

// NZ Topo's symbols, by the names the map asks for (one with an @ was redirected, and never arrived).
const sprite = readdirSync(join(here, 'dist/data')).find((d) => existsSync(join(here, 'dist/data', d, 'topo-sprite')));
for (const file of readdirSync(join(here, 'dist/data', sprite, 'topo-sprite'))) {
  r = await get(`/data/${sprite}/topo-sprite/${file}`);
  check(r.status === 200, `/data/${sprite}/topo-sprite/${file} (${r.status})`);
}
r = await get('/about/');
check(r.status === 200 && (await r.text()).includes('Privacy policy'), `/about/ (${r.status})`);
r = await get('/about');
check([301, 307, 308].includes(r.status) && (r.headers.get('location') || '').endsWith('/about/'), `/about → /about/ (${r.status} ${r.headers.get('location')})`);
r = await get('/map');
check(r.status === 301 && new URL(r.headers.get('location') || '', base).pathname === '/', `/map → / from _redirects (${r.status} ${r.headers.get('location')})`);
r = await get('/privacy');
check(r.status === 301 && (r.headers.get('location') || '').includes('/about/#privacy'), `/privacy → /about/#privacy (${r.status})`);

const cssFile = readdirSync(join(here, 'dist/css')).find((d) => /^[0-9a-f]{10}$/.test(d));
if (cssFile) {
  const name = readdirSync(join(here, 'dist/css', cssFile)).find((f) => f.endsWith('.css'));
  if (name) { r = await get(`/css/${cssFile}/${name}`); check(r.status === 200 && (r.headers.get('content-type') || '').startsWith('text/css'), `/css/${cssFile}/${name} is CSS (${r.status} ${r.headers.get('content-type')})`); }
}
r = await get('/img/kea-192.png');
check(r.status === 200 && r.headers.get('content-type') === 'image/png', `/img/kea-192.png is PNG (${r.status} ${r.headers.get('content-type')})`);

r = await get('/robots.txt');
check(r.status === 200 && (await r.text()) === robots, '/robots.txt matches this build');
r = await get('/no-such-page-here');
const notFound = await r.text();
check(r.status === 404 && notFound.includes('Off track'), `an unknown page is the 404 page (${r.status})`);
for (const rule of ['/_headers', '/_redirects']) {
  r = await get(rule);
  check(r.status === 404, `${rule} is not served (${r.status})`);
}

r = await get('/api/metservice');
check(r.status === 200 && (r.headers.get('content-type') || '').includes('json'), `/api/metservice runs the Worker (${r.status})`);
r = await get('/api/notify');
check(r.status === 405, `/api/notify refuses a GET (${r.status})`);

if (www) {
  const w = new URL(base); w.hostname = `www.${w.hostname}`;
  r = await fetch(new URL('/about/?x=1', w), { redirect: 'manual' }).catch(() => null);
  check(r && r.status === 301 && r.headers.get('location') === `${base.origin}/about/?x=1`, `www → the domain (${r?.status} ${r?.headers.get('location')})`);
}

console.log(failures.length ? `${failures.length} failed` : 'all passed');
process.exit(failures.length ? 1 : 0);
