// Fetches LINZ's aerial tiles as the website shows them (map/overview.js: LINZ's shading taken
// out), for panoramas.py. Reads "z/x/y" lines, a list
// at a time ended by "go", and answers "done"; each tile goes to CACHE_DIR/z-x-y.webp.
//   node tools/skyline/aerial.mjs CACHE_DIR    (after a build: it runs the site in dist/)
import { createServer } from 'node:http';
import { readFileSync, writeFileSync, existsSync, renameSync } from 'node:fs';
import { join, extname, normalize } from 'node:path';
import { createInterface } from 'node:readline';
import { fileURLToPath } from 'node:url';
import { createRequire } from 'node:module';

const { chromium } = createRequire(import.meta.url)('playwright');
const cache = process.argv[2], dist = fileURLToPath(new URL('../../dist', import.meta.url));
const TYPES = { '.html': 'text/html', '.js': 'text/javascript', '.mjs': 'text/javascript', '.json': 'application/json' };
const js = /\/js\/([0-9a-f]{10})\//.exec(readFileSync(join(dist, 'index.html'), 'utf8'))[1];
const server = createServer((q, r) => {
  const path = new URL(q.url, 'http://x').pathname;
  if (q.method === 'PUT') {
    const parts = []; q.on('data', (d) => parts.push(d)); q.on('end', () => { const f = join(cache, path.slice(1).replace(/[^\w.-]/g, '')); writeFileSync(`${f}.part`, Buffer.concat(parts)); renameSync(`${f}.part`, f); r.end(); });
    return;
  }
  // Nor the app's overview imagery, which has Esri's in 22 tiles: LINZ's at every zoom.
  if (/^\/data\/([^/]+\/)?overview\b/.test(path)) { r.statusCode = 404; r.end(); return; }
  if (path === '/tiles.html') { r.setHeader('Content-Type', 'text/html'); r.end('<!doctype html>'); return; }
  try { const f = join(dist, normalize(path)); r.setHeader('Content-Type', TYPES[extname(f)] || 'application/octet-stream'); r.end(readFileSync(f)); } catch { r.statusCode = 404; r.end(); }
}).listen(0);
await new Promise((r) => server.once('listening', r));
// A browser opens six connections to a host: a few contexts, each with its own.
const browser = await chromium.launch(), PAGES = 3;
const setup = async () => {
  const page = await (await browser.newContext()).newPage();
  await page.goto(`http://localhost:${server.address().port}/tiles.html`);
  await page.evaluate(async (v) => {
    // LINZ's photographs only: Esri's, which fill its gaps on the website, are for showing
    // live, not for keeping in a picture.
    (await import(`/js/${v}/map/config.js`)).default.esri = false;
    const o = await import(`/js/${v}/map/overview.js`);
    let tile; o.install({ addProtocol: (_, f) => { tile = f; } });
    await Promise.all([o.loadOverview(), o.loadGapIndex()]);
    const one = async (k) => {
      for (let go = 0; ; go++) {
        try {
          let { data } = await tile({ url: `bushline://aerial/${k}` }, new AbortController());
          if (data instanceof ImageBitmap) { const c = new OffscreenCanvas(256, 256); c.getContext('2d').drawImage(data, 0, 0); data.close(); data = await c.convertToBlob({ type: 'image/webp', quality: 0.95 }); }
          await fetch(`/${k.replaceAll('/', '-')}.webp`, { method: 'PUT', body: data }); return 0;
        } catch { if (go >= 4) return 1; await new Promise((r) => setTimeout(r, 400 * 2 ** go)); }
      }
    };
    window.get = async (list) => { let i = 0, bad = 0; await Promise.all(Array.from({ length: 8 }, async () => { while (i < list.length) bad += await one(list[i++]); })); return bad; };
  }, js);
  return page;
};
const pages = await Promise.all(Array.from({ length: PAGES }, setup));
let list = [];
for await (const line of createInterface({ input: process.stdin })) {
  if (line !== 'go') { if (!existsSync(join(cache, `${line.replaceAll('/', '-')}.webp`))) list.push(line); continue; }
  const bads = await Promise.all(pages.map((p, i) => p.evaluate((l) => window.get(l), list.filter((_, k) => k % PAGES === i))));
  console.log(`done ${list.length} ${bads.reduce((a, b) => a + b, 0)}`); list = [];
}
await browser.close(); server.close();
