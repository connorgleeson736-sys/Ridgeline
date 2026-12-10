// Heights for the walk and hut pages (lib/seo-pages.mjs): each DOC walk's route (as the
// map draws it: core/docroute.js from DOC's line) sampled on LINZ's elevation, as the
// map's profile does (workers/data.js: at most 700 samples, the same tile zoom), and
// each hut's height. Writes data/walk-elevation.json.gz:
//   { fetched, walks: { guid: [metres, ascent, descent, high, low, profile] }, huts: { "lon,lat": height } }
// profile: 101 heights (m), every 1% of the route, for the climb to each hut.
// Refresh with the DOC data (tools/seo-data.mjs, tools/walk-pages.mjs):
//   LINZ_API_KEY=… NODE_USE_ENV_PROXY=1 node tools/walk-elevation.mjs
// ELEVATION_CACHE=<folder> keeps the downloaded tiles between runs.
import { readFileSync, writeFileSync, existsSync, mkdirSync } from 'node:fs';
import { gunzipSync, gzipSync, inflateSync } from 'node:zlib';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { route as docRoute, stated } from '../src/js/core/docroute.js';
import { length, pointAlong, lonToX, latToY, tilesFor, bounds } from '../src/js/core/geo.js';
import { stats } from '../src/js/map/chart.js';

const here = fileURLToPath(new URL('..', import.meta.url));
const key = (process.env.LINZ_API_KEY || '').trim();
if (!key) { console.error('Set LINZ_API_KEY'); process.exit(1); }
const cacheDir = process.env.ELEVATION_CACHE || '';
if (cacheDir) mkdirSync(cacheDir, { recursive: true });

// ---- PNG (8-bit RGB or RGBA, as LINZ's terrain-RGB tiles) ----
function decodePng(buf) {
  let p = 8, width = 0, height = 0, type = 0, palette = null;
  const idat = [];
  while (p < buf.length) {
    const len = buf.readUInt32BE(p), kind = buf.toString('latin1', p + 4, p + 8), data = buf.subarray(p + 8, p + 8 + len);
    if (kind === 'IHDR') { width = data.readUInt32BE(0); height = data.readUInt32BE(4); type = data[9]; if (data[8] !== 8 || data[12]) throw new Error('PNG: unsupported'); }
    else if (kind === 'PLTE') palette = data;
    else if (kind === 'IDAT') idat.push(data);
    else if (kind === 'IEND') break;
    p += 12 + len;
  }
  const bpp = { 2: 3, 6: 4, 3: 1, 0: 1, 4: 2 }[type];
  const raw = inflateSync(Buffer.concat(idat)), stride = width * bpp, out = Buffer.alloc(stride * height);
  for (let y = 0; y < height; y++) {
    const f = raw[y * (stride + 1)], src = y * (stride + 1) + 1, row = y * stride, prev = row - stride;
    for (let i = 0; i < stride; i++) {
      const a = i >= bpp ? out[row + i - bpp] : 0, b = y ? out[prev + i] : 0, c = y && i >= bpp ? out[prev + i - bpp] : 0;
      let v = raw[src + i];
      if (f === 1) v += a; else if (f === 2) v += b; else if (f === 3) v += (a + b) >> 1;
      else if (f === 4) { const pp = a + b - c, pa = Math.abs(pp - a), pb = Math.abs(pp - b), pc = Math.abs(pp - c); v += pa <= pb && pa <= pc ? a : pb <= pc ? b : c; }
      out[row + i] = v & 255;
    }
  }
  const h = new Float32Array(width * height);
  for (let i = 0; i < h.length; i++) {
    let r, g, b;
    if (type === 3) { const k = out[i] * 3; r = palette[k]; g = palette[k + 1]; b = palette[k + 2]; } else { r = out[i * bpp]; g = out[i * bpp + 1]; b = out[i * bpp + 2]; }
    h[i] = -10000 + (r * 65536 + g * 256 + b) * 0.1;
  }
  return { size: width, h };
}

// ---- Tiles, as workers/data.js ----
const tiles = new Map();
async function heightTile(z, x, y) {
  const id = `${z}/${x}/${y}`;
  if (tiles.has(id)) return tiles.get(id);
  const p = (async () => {
    const file = cacheDir && join(cacheDir, `${z}-${x}-${y}.png`);
    let buf = file && existsSync(file) ? readFileSync(file) : null;
    for (let a = 0; !buf; a++) {
      try {
        const r = await fetch(`https://basemaps.linz.govt.nz/v1/tiles/elevation/WebMercatorQuad/${z}/${x}/${y}.png?pipeline=terrain-rgb&api=${encodeURIComponent(key)}`);
        if (r.status === 404) return null;
        if (r.ok) { buf = Buffer.from(await r.arrayBuffer()); if (file) writeFileSync(file, buf); break; }
      } catch {}
      if (a >= 4) return null;
      await new Promise((s) => setTimeout(s, 1000 * 2 ** a));
    }
    return decodePng(buf);
  })();
  tiles.set(id, p);
  return p;
}
function sample(tile, fx, fy) {
  const s = tile.size, x = Math.min(s - 1.001, Math.max(0, fx * s - 0.5)), y = Math.min(s - 1.001, Math.max(0, fy * s - 0.5));
  const x0 = Math.floor(x), y0 = Math.floor(y), tx = x - x0, ty = y - y0, h = tile.h;
  const a = h[y0 * s + x0], b = h[y0 * s + x0 + 1], c = h[(y0 + 1) * s + x0], d = h[(y0 + 1) * s + x0 + 1];
  return (a * (1 - tx) + b * tx) * (1 - ty) + (c * (1 - tx) + d * tx) * ty;
}
async function heightsAt(pts, z) {
  const n = 2 ** z;
  return Promise.all(pts.map(async (p) => {
    const fx = lonToX(p[0]) * n, fy = latToY(p[1]) * n, tile = await heightTile(z, Math.floor(fx), Math.floor(fy));
    return tile ? Math.round(sample(tile, fx - Math.floor(fx), fy - Math.floor(fy)) * 10) / 10 : null;
  }));
}
async function profile(points, max = 700) {
  const total = length(points);
  if (!(total > 0)) return null;
  const step = Math.max(10, total / max);
  let z = 14;
  const box = bounds(points, 0);
  while (z > 9 && tilesFor(box, z).length > 60) z--;
  const ds = [];
  for (let d = 0; d < total; d += step) ds.push(d);
  ds.push(total);
  const hs = await heightsAt(ds.map((d) => pointAlong(points, d)), z);
  const samples = ds.map((d, i) => ({ d, h: hs[i] }));
  // Every 1% of the route, for the climb to a hut on it.
  const pct = await heightsAt(Array.from({ length: 101 }, (_, i) => pointAlong(points, (total * i) / 100)), z);
  return { total, samples, pct };
}

const seo = JSON.parse(gunzipSync(readFileSync(join(here, 'data/seo-data.json.gz'))));
const pages = JSON.parse(gunzipSync(readFileSync(join(here, 'data/walk-pages.json.gz'))));
const facts = JSON.parse(readFileSync(join(here, 'data/walk-facts.json'), 'utf8'));
const walks = {}, huts = {};
const entries = Object.entries(seo.walks);
let done = 0, next = 0;
await Promise.all(Array.from({ length: 6 }, async () => {
  while (next < entries.length) {
    const [guid, w] = entries[next++];
    const page = pages[guid], o = page?.o || {};
    const paths = (w.lines?.length ? w.lines : page?.l || []).filter((l) => Array.isArray(l) && l.length >= 2);
    const line = paths.length ? docRoute(paths, stated(o.distance || facts[guid]?.[0] || '')) : [];
    if (line.length >= 2) {
      const p = await profile(line);
      if (p) {
        const s = stats(p.samples);
        if (s.high != null && p.pct.every((h) => h != null)) walks[guid] = [Math.round(p.total), Math.round(s.ascent), Math.round(s.descent), Math.round(s.high), Math.round(s.low), p.pct.map(Math.round)];
      }
    }
    if (++done % 100 === 0) console.error(`${done}/${entries.length} walks`);
  }
}));
const hutPoints = seo.huts.filter((h) => h.point).map((h) => h.point);
const hutHeights = await heightsAt(hutPoints, 14);
hutPoints.forEach((p, i) => { if (hutHeights[i] != null) huts[`${p[0]},${p[1]}`] = Math.round(hutHeights[i]); });
writeFileSync(join(here, 'data/walk-elevation.json.gz'), gzipSync(JSON.stringify({ fetched: new Date().toISOString().slice(0, 10), walks, huts })));
console.log(JSON.stringify({ walks: Object.keys(walks).length, of: entries.length, huts: Object.keys(huts).length, tiles: tiles.size }));
