// Each DOC walk drawn in 3D from the map itself (?promo), its line highlighted: the
// picture its page gives search engines and shared links (og:image, its JSON-LD image
// and the picture at the top of its page). Small JPEGs (search results show them a few
// dozen pixels across), named by the walk's GUID, uploaded to the tiles bucket:
//   node build.mjs && NODE_PATH=$(npm root -g) node tools/walk-shots.mjs [out-dir] [guid ...]
//   CLOUDFLARE_ACCOUNT_ID=… CLOUDFLARE_API_TOKEN=… node tools/upload-r2.mjs <out-dir> walk-shots
// Serves dist/ itself; SHARD=k/n draws every nth walk (run n at once). Resumable: walks already drawn are skipped (FRESH=1 redraws).
// Needs Playwright with Chromium; without a GPU, about half a minute a walk.
import { createRequire } from 'node:module';
import { createServer } from 'node:http';
import { existsSync, mkdirSync, readFileSync, readdirSync, writeFileSync, statSync } from 'node:fs';
import { gunzipSync } from 'node:zlib';
import { join, extname, normalize } from 'node:path';

const require = createRequire(import.meta.url);
const { chromium } = require('playwright');
const here = new URL('..', import.meta.url).pathname;
const out = process.argv[2] || join(here, 'walk-shots');
const only = new Set(process.argv.slice(3));
// Square: search results show a square thumbnail, and a wide picture was cropped by
// Google wherever it chose (the track then sat off to one side). SIZE=WxH to change.
export const SIZE = (process.env.SIZE || '1000x1000').split('x').map(Number);
const QUALITY = 72;

// ---- dist/, served ----
const dist = join(here, 'dist');
const TYPES = { '.html': 'text/html', '.js': 'text/javascript', '.mjs': 'text/javascript', '.css': 'text/css', '.json': 'application/json', '.png': 'image/png', '.webp': 'image/webp', '.jpg': 'image/jpeg', '.svg': 'image/svg+xml', '.tsv': 'text/tab-separated-values', '.pbf': 'application/x-protobuf', '.woff2': 'font/woff2' };
const server = createServer((req, res) => {
  let p = normalize(decodeURIComponent(new URL(req.url, 'http://x').pathname)).replace(/^(\.\.[/\\])+/, '');
  let f = join(dist, p);
  if (existsSync(f) && statSync(f).isDirectory()) f = join(f, 'index.html');
  if (!existsSync(f)) { res.writeHead(404); res.end(); return; }
  res.writeHead(200, { 'Content-Type': TYPES[extname(f)] || 'application/octet-stream' });
  res.end(readFileSync(f));
});
await new Promise((r) => server.listen(0, '127.0.0.1', r));
const SITE = `http://127.0.0.1:${server.address().port}`;

// ---- The walks (as the walk pages have them) ----
const seo = JSON.parse(gunzipSync(readFileSync(join(here, 'data/seo-data.json.gz'))));
const walks = Object.entries(seo.walks).map(([guid, w]) => ({ guid, name: w.name, lines: (w.lines || []).filter((l) => l.length > 1) }))
  // Not the Chatham Islands: the map has no imagery or terrain there.
  .filter((w) => w.lines.length && w.lines.flat().every(([x]) => x > 165 && x < 179) && (!only.size || only.has(w.guid)));
mkdirSync(out, { recursive: true });
// SHARD=k/n: every nth walk from the kth, for drawing in several processes at once.
const [shard, shards] = (process.env.SHARD || '0/1').split('/').map(Number);
const todo = walks.filter((w, i) => i % shards === shard && (process.env.FRESH || !existsSync(join(out, `${w.guid}.jpg`))));
console.log(`${todo.length} to draw, ${walks.length - todo.length} already drawn`);

/** The camera's bearings to try: across the walk's long axis (it then fills the picture's
 * width), from either side. */
function across(lines) {
  const pts = lines.flat(), lat0 = pts.reduce((s, p) => s + p[1], 0) / pts.length, k = Math.cos(lat0 * Math.PI / 180);
  const mx = pts.reduce((s, p) => s + p[0], 0) / pts.length, my = lat0;
  let sxx = 0, syy = 0, sxy = 0;
  for (const [x, y] of pts) { const dx = (x - mx) * k, dy = y - my; sxx += dx * dx; syy += dy * dy; sxy += dx * dy; }
  const axis = 0.5 * Math.atan2(2 * sxy, sxx - syy); // radians from east, anticlockwise
  const axisBearing = 90 - axis * 180 / Math.PI; // compass
  return [axisBearing + 90, axisBearing - 90].map((b) => ((b % 360) + 540) % 360 - 180);
}

const browser = await chromium.launch({ args: ['--use-angle=swiftshader', '--enable-unsafe-swiftshader', '--ignore-gpu-blocklist'] });
const ctx = await browser.newContext({ viewport: { width: SIZE[0], height: SIZE[1] }, deviceScaleFactor: 1 });
await ctx.addInitScript(() => {
  localStorage.setItem('bushline.settings', JSON.stringify({ base: 'aerial', natural: true, threeD: true, relief: 1.3, names: false, peaks: false, roads: false, tracks: false, huts: false, contours: false, hunting: false, teAraroa: false }));
  localStorage.removeItem('bushline.view');
});
const page = await ctx.newPage();
await page.route(/\/api\//, (r) => r.fulfill({ contentType: 'application/json', body: '{"alerts":[]}' }));
page.on('pageerror', (e) => console.error('page error', String(e)));
await page.goto(`${SITE}/?promo#8/-41.3/172.6/0/50`, { waitUntil: 'load' });
await page.addStyleTag({ content: '#sheet,#drawer-cover{display:none!important}' });

async function ready(quiet = 2500, limit = 180_000) {
  const start = Date.now(); let since = 0;
  while (Date.now() - start < limit) {
    const done = await page.evaluate(() => { const m = window.bushlineMap; return !!m && m.loaded() && m.areTilesLoaded() && !m.isMoving(); }).catch(() => false);
    if (done) { since ||= Date.now(); if (Date.now() - since >= quiet) return true; } else since = 0;
    await page.waitForTimeout(300);
  }
  return false;
}
await ready();
// The highlight much bolder than on the map, these are seen small: a bright line in a dark
// outline reads on snow, tussock and bush alike (the map's white halo vanished on snow).
await page.evaluate(() => {
  const m = window.bushlineMap;
  m.setPaintProperty('selection-halo', 'line-color', 'rgb(28,22,12)');
  m.setPaintProperty('selection-halo', 'line-opacity', 0.78);
  m.setPaintProperty('selection-halo', 'line-width', 16);
  m.setPaintProperty('selection-line', 'line-color', 'rgb(255,206,58)');
  m.setPaintProperty('selection-line', 'line-width', 9);
  // The sea: the photography is white past the coast (every coastal picture had a white
  // sea). Ground at sea level, from the terrain's own heights, drawn sea blue over the
  // photos; snow and lakes up in the hills keep theirs.
  const sea = 'rgb(36,72,92)', layers = m.getStyle().layers.map((l) => l.id);
  m.setPaintProperty('background', 'background-color', sea);
  m.addLayer({ id: 'shot-sea', type: 'color-relief', source: 'terrain', paint: { 'color-relief-color': ['interpolate', ['linear'], ['elevation'], -1, sea, 0.3, sea, 1.2, 'rgba(36,72,92,0)'] } }, layers[layers.indexOf('topo50') + 1]);
});

/** After the camera tilts, the track as drawn: zoomed and moved until it fills [fill] of the
 * picture's width or [fillY] of its height and its middle is the picture's middle (fitting
 * the flat outline and then tilting left it small and low). */
async function frameTrack(lines, fill = 0.7, fillY = 0.6) {
  return page.evaluate(([lines, fill, fillY]) => {
    const m = window.bushlineMap, W = m.getCanvas().clientWidth, H = m.getCanvas().clientHeight;
    const all = lines.flat(), step = Math.max(1, Math.floor(all.length / 600)), pts = all.filter((_, i) => i % step === 0 || i === all.length - 1);
    let off = 0;
    for (let i = 0; i < 6; i++) {
      let x0 = Infinity, y0 = Infinity, x1 = -Infinity, y1 = -Infinity;
      for (const p of pts) { const q = m.project(p); x0 = Math.min(x0, q.x); y0 = Math.min(y0, q.y); x1 = Math.max(x1, q.x); y1 = Math.max(y1, q.y); }
      const cx = (x0 + x1) / 2, cy = (y0 + y1) / 2, scale = Math.min(W * fill / Math.max(1, x1 - x0), H * fillY / Math.max(1, y1 - y0));
      off = Math.max(Math.abs(cx - W / 2) / W, Math.abs(cy - H / 2) / H, Math.abs(Math.log2(scale)) / 4);
      if (off < 0.01) break;
      const centre = m.unproject([cx, cy]);
      m.jumpTo({ center: centre, zoom: Math.min(17, m.getZoom() + Math.log2(scale)) });
    }
    return off;
  }, [lines, fill, fillY]);
}

let n = 0;
for (const w of todo) {
  const t0 = Date.now();
  const bearings = across(w.lines);
  const res = await page.evaluate(([lines, bearings]) => {
    const m = window.bushlineMap;
    m.getSource('selection').setData({ type: 'FeatureCollection', features: [{ type: 'Feature', properties: {}, geometry: { type: 'MultiLineString', coordinates: lines } }] });
    let w = 180, s = 90, e = -180, n = -90;
    for (const l of lines) for (const [x, y] of l) { w = Math.min(w, x); e = Math.max(e, x); s = Math.min(s, y); n = Math.max(n, y); }
    // A first framing from above (frameTrack then fits the track as drawn).
    const pad = { top: 110, bottom: 110, left: 150, right: 150 };
    // Looking south where it can (the sunlit, north-facing slopes toward the camera).
    const order = bearings.slice().sort((a, b) => Math.abs(Math.abs(a) - 180) - Math.abs(Math.abs(b) - 180));
    m.fitBounds([[w, s], [e, n]], { padding: pad, pitch: 52, bearing: order[0], duration: 0, maxZoom: 17 });
    return { bounds: [[w, s], [e, n]], order, pad, lines };
  }, [w.lines, bearings]);
  await ready();
  // From the other side when the ground between the camera and the walk is higher on
  // this one (a ridge in front hides the line).
  const swap = await page.evaluate(({ bounds, order, lines }) => {
    const m = window.bushlineMap, [[w, s], [e, n]] = bounds, c = [(w + e) / 2, (s + n) / 2];
    const span = Math.max((e - w) * Math.cos(c[1] * Math.PI / 180), n - s) * 0.6 + 0.004;
    const side = (b) => { // mean ground height between the walk and the camera's side
      const r = (b + 180) * Math.PI / 180; let sum = 0, k = 0;
      for (const f of [0.35, 0.6, 0.85]) for (const o of [-0.4, 0, 0.4]) {
        const p = [c[0] + Math.sin(r) * span * f / Math.cos(c[1] * Math.PI / 180) + Math.cos(r) * span * o, c[1] + Math.cos(r) * span * f - Math.sin(r) * span * o];
        const h = m.queryTerrainElevation(p); if (Number.isFinite(h)) { sum += h; k++; }
      }
      return k ? sum / k : 0;
    };
    let line = 0, k = 0; // the walk's own height
    for (const l of lines) for (let i = 0; i < l.length; i += Math.max(1, l.length >> 4)) { const h = m.queryTerrainElevation(l[i]); if (Number.isFinite(h)) { line += h; k++; } }
    line = k ? line / k : 0;
    return side(order[0]) - line > 150 && side(order[1]) < side(order[0]) - 100;
  }, res);
  if (swap) {
    await page.evaluate(({ bounds, order, pad }) => window.bushlineMap.fitBounds(bounds, { padding: pad, pitch: 52, bearing: order[1], duration: 0, maxZoom: 17 }), res);
    await ready();
  }
  // Framed on the track as drawn; again once the nearer terrain has loaded (its heights move it).
  for (let pass = 0; pass < 3; pass++) {
    const off = await frameTrack(w.lines);
    await ready();
    if (off < 0.02) break;
  }
  const jpg = await page.screenshot({ type: 'jpeg', quality: QUALITY, timeout: 120_000 });
  writeFileSync(join(out, `${w.guid}.jpg`), jpg);
  n++;
  console.log(`${n}/${todo.length} ${w.name}: ${Math.round(jpg.length / 1024)} kB${swap ? ', other side' : ''} in ${((Date.now() - t0) / 1000).toFixed(0)} s`);
}
await browser.close();
server.close();
// The walks drawn so far, for the build (lib/seo-pages.mjs). Commit it once they are
// uploaded; bump v when pictures are redrawn (the bucket's copies are cached a year).
const manifest = join(here, 'data/walk-shots.json');
const v = existsSync(manifest) ? JSON.parse(readFileSync(manifest, 'utf8')).v : 1;
const drawn = readdirSync(out).filter((f) => /^[0-9a-f-]{36}\.jpg$/.test(f)).map((f) => f.slice(0, 36)).sort();
writeFileSync(manifest, JSON.stringify({ v: process.env.FRESH ? v + 1 : v, walks: drawn }) + '\n');
console.log(`data/walk-shots.json: ${drawn.length} walks`);
