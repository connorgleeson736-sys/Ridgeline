// Builds the Razorback Maps website into dist/ for Cloudflare Pages (static).
//
//   LINZ_API_KEY=... node build.mjs        (required)
//
// The LINZ key goes only into the built config, never into the source. Scripts
// and styles are copied into a folder named by their content hash, so they can
// be cached for a year; pages are always revalidated.
import { createHash } from 'node:crypto';
import { cpSync, existsSync, mkdirSync, readFileSync, readdirSync, renameSync, rmSync, statSync, writeFileSync } from 'node:fs';
import { dirname, join, relative } from 'node:path';
import { buildSeoPages } from './lib/seo-pages.mjs';
import { encodePolyline } from './src/js/core/share.js';
import vm from 'node:vm';
import { gunzipSync } from 'node:zlib';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const repo = join(here, '..');
const src = join(here, 'src'), out = join(here, 'dist');
const appAssets = join(repo, 'native-wgpu/android/app/src/main/assets');

export const SITE = {
  name: 'Razorback Maps',
  // The legal business name for the footer and privacy policy (as on the NZBN / company register).
  legalName: process.env.SITE_LEGAL_NAME || 'Razorback Maps',
  domain: process.env.SITE_URL || 'https://razorbackmaps.co.nz',
  email: process.env.SITE_EMAIL || 'support@razorbackmaps.co.nz',
  // The live store listings: the About page shows a badge for each, and with the App Store id
  // Safari on iPhone shows the app banner.
  playUrl: process.env.PLAY_URL || 'https://play.google.com/store/apps/details?id=nz.co.razorbackmaps',
  appStoreUrl: process.env.APP_STORE_URL || 'https://apps.apple.com/nz/app/razorback-maps/id6846300937',
  appStoreId: process.env.APP_STORE_ID || '6846300937',
  // The closed test's opt-in page.
  betaUrl: process.env.BETA_URL || '',
  updated: '22 December 2026',
};

const defaults = JSON.parse(readFileSync(join(appAssets, 'map-defaults.json'), 'utf8'));
const linzKey = (process.env.LINZ_API_KEY || '').trim();
const overviewUrl = process.env.OVERVIEW_URL ?? defaults.overviewUrl ?? '';
// r2.dev is the bucket's uncached, rate-limited development address (0.3 s a tile
// against 0.05 s through the edge-cached Worker): never ship it by accident.
if (/\.r2\.dev\b/.test(overviewUrl)) console.warn(`warning: overview imagery from ${overviewUrl} (uncached r2.dev); set OVERVIEW_URL to an edge-cached address`);
if (!linzKey) throw new Error('No LINZ API key (set LINZ_API_KEY)');
// Esri World Imagery: the Satellite base and LINZ's few gaps (the overview imagery has
// Esri in 22 West Coast tiles too). On by default (an Esri licence is being arranged);
// ESRI_IMAGERY=0 builds the map without the Satellite base and gap filling.
const esri = process.env.ESRI_IMAGERY !== '0';
// An ArcGIS Location Platform key (basemap tiles privilege, restricted to the site's
// addresses): World Imagery from Esri's keyed tile service. Without it, the public
// services.arcgisonline.com tiles as before.
const esriKey = (process.env.ESRI_API_KEY || '').trim();
// The overview imagery with LINZ's shading already taken out (tools/correct-overview.py):
// hosted under /ctiles/, coarse tiles from imagery-corrected/. Off: the originals,
// corrected in the browser like LINZ's own tiles.
const overviewCorrected = process.env.OVERVIEW_CORRECTED !== '0' && existsSync(join(here, 'imagery-corrected'));
// Which hosted copy: quality 95 (tools/reencode-tiles.py: a third of the lossless
// size, ~43 dB), or OVERVIEW_TILES=ctiles for the lossless one.
const overviewTiles = overviewCorrected ? (process.env.OVERVIEW_TILES || 'ctiles-q95') : 'tiles';

rmSync(out, { recursive: true, force: true });
mkdirSync(out, { recursive: true });

// A folder's content hash (paths and bytes).
const hashOf = (dir) => {
  const h = createHash('sha256');
  const walk = (d) => { for (const f of readdirSync(d).sort()) { const p = join(d, f); if (statSync(p).isDirectory()) walk(p); else { h.update(relative(dir, p)); h.update(readFileSync(p)); } } };
  walk(dir);
  return h.digest('hex').slice(0, 10);
};
// ---- Map data ----
// Written here first, then each file (or folder, for the per-walk and per-section
// files) moves under its own content hash: /data/<hash>/<name>, cached for good.
// A change to one file gives only that file a new URL; the rest stay cached.
const staging = join(out, 'data', '_staging');
const data = staging;
mkdirSync(data, { recursive: true });
// The app's topographic style (LINZ topographic-v2), with the app's own changes:
// river names later, other tracks named from zoom 13 (MapLayers / TopographyStyle).
const style = JSON.parse(readFileSync(join(appAssets, 'topography-style.json'), 'utf8'));
const later = { 'nz-rivers': 15.5, 'nz-river-polygons': 14.5 };
for (const layer of style) {
  if (later[layer.id]) layer.minzoom = later[layer.id];
  if (layer.id === 'nz-tracks-label') {
    const fix = (f) => { if (!Array.isArray(f)) return; if (f[0] === '>=' && Array.isArray(f[1]) && f[1][0] === 'zoom' && Array.isArray(f[2]) && f[2][0] === 'case') { f[2][f[2].length - 1] = 13; return; } f.forEach(fix); };
    fix(layer.filter);
  }
}
// Names along lines (tracks, roads, rivers, contours) as the app draws them: one flat
// label at the middle of each line, not text bent along it. MapLibre's bent labels
// give up on curvy tracks and are re-placed at every zoom, so names came and went.
for (const layer of style) {
  if (layer.type !== 'symbol' || layer.layout?.['symbol-placement'] !== 'line') continue;
  layer.layout['symbol-placement'] = 'line-center';
  layer.layout['text-rotation-alignment'] = 'viewport';
  layer.layout['text-max-angle'] = 180;
  delete layer.layout['symbol-spacing'];
}
writeFileSync(join(data, 'topography-style.json'), JSON.stringify(style));
// Place search (LINZ Gazetteer, DOC huts, campsites and walks), as the app searches.
// DOC page links shortened to their id (the search adds DOC's address back).
writeFileSync(join(data, 'places.tsv'), readFileSync(join(appAssets, 'search/places.tsv'), 'utf8').replace(/https:\/\/www\.doc\.govt\.nz\/link\/([0-9a-f]{32})\.aspx/g, '$1'));
// DOC's stated distance and time per walk (from the walks' DOC pages, compiled for the app).
// From DOC's pages (tools/walk-facts.mjs: distance, time, difficulty, dogs), with
// the app's compiled walks' shape (loop, one way…) where it has one.
const walks = JSON.parse(readFileSync(join(appAssets, 'walks/walks.json'), 'utf8')).walks;
const factsFile = join(here, 'data/walk-facts.json');
const facts = existsSync(factsFile) ? JSON.parse(readFileSync(factsFile, 'utf8')) : {};
const meta = {};
// A name (f[4]) only for walks DOC's walks list lacks (the Great Walks among them).
for (const [guid, f] of Object.entries(facts)) meta[guid] = f[4] ? [f[0] || '', f[1] || '', '', f[3] || '', f[4]] : [f[0] || '', f[1] || '', '', f[3] || ''];
for (const [guid, w] of Object.entries(walks)) {
  const way = (w.ways || []).find((x) => x.main) || (w.ways || [])[0];
  const m = meta[guid] || (meta[guid] = ['', '', '', '']);
  if (way) { m[0] ||= way.distance || ''; m[1] ||= way.time || ''; }
  m[2] = w.kind || way?.shape || '';
}
writeFileSync(join(data, 'walks.json'), JSON.stringify(meta));
// DOC hut pages' summaries (tools/hut-pages.mjs), by the hut's DOC link id: the hut
// panel shows them (browsers cannot read DOC's pages).
const hutPagesFile = join(here, 'data/hut-pages.json');
if (existsSync(hutPagesFile)) writeFileSync(join(data, 'hut-pages.json'), JSON.stringify(Object.fromEntries(Object.entries(JSON.parse(readFileSync(hutPagesFile, 'utf8'))).filter(([, v]) => v))));
// Te Araroa (tools/te-araroa.mjs): the index, loaded by the map when its layer is on,
// and each section's notes and line, one file per section, loaded when it is opened.
if (existsSync(join(here, 'data/te-araroa.json'))) writeFileSync(join(data, 'te-araroa.json'), readFileSync(join(here, 'data/te-araroa.json')));
const taSections = join(here, 'data/te-araroa-sections.json.gz');
if (existsSync(taSections)) {
  mkdirSync(join(data, 'te-araroa'), { recursive: true });
  for (const [slug, notes] of Object.entries(JSON.parse(gunzipSync(readFileSync(taSections))))) if (/^[a-z0-9-]+$/.test(slug)) writeFileSync(join(data, 'te-araroa', `${slug}.json`), JSON.stringify(notes));
}
// Each walk's DOC page (tools/walk-pages.mjs): summary and sections, one file per
// walk, loaded only when its summary is opened.
const pagesFile = join(here, 'data/walk-pages.json.gz');
if (existsSync(pagesFile)) {
  const pages = JSON.parse(gunzipSync(readFileSync(pagesFile)));
  mkdirSync(join(data, 'walks'), { recursive: true });
  // A compiled walk's huts (exactly those DOC's page links as on it, as the app lists
  // them) go with its page: h = [[name, lon, lat], …].
  const compiledHuts = (guid) => (walks[guid]?.huts || []).filter((h) => Number.isFinite(h.lon) && Number.isFinite(h.lat)).map((h) => [h.name, h.lon, h.lat]);
  // Each walk's line, for when DOC's live line service has none (it has dropped some,
  // the Routeburn Track among them): l = [[[lon, lat], …], …]. DOC's own pieces as
  // last downloaded (tools/seo-data.mjs), else the app's compiled main way.
  const seoFile = join(here, 'data/seo-data.json.gz');
  const seoWalks = existsSync(seoFile) ? JSON.parse(gunzipSync(readFileSync(seoFile))).walks : {};
  const appLine = (guid) => {
    const way = (walks[guid]?.ways || []).find((w) => w.main) || (walks[guid]?.ways || [])[0];
    if (!way?.line) return [];
    // The app's encoding (WalkRecords.kt): latitude then longitude, 1e-6 degrees.
    const s = way.line, out = []; let i = 0, x = 0, y = 0;
    const next = () => { let r = 0, shift = 0, c; do { c = s.charCodeAt(i++) - 63; r |= (c & 0x1f) << shift; shift += 5; } while (c >= 0x20 && i <= s.length); return r & 1 ? ~(r >>> 1) : r >>> 1; };
    while (i < s.length) { y += next(); x += next(); out.push([Math.round(x / 10) / 1e5, Math.round(y / 10) / 1e5]); }
    return out.length >= 2 ? [out] : [];
  };
  const lineOf = (guid) => { const l = (seoWalks[guid]?.lines || []).filter((p) => p.length >= 2); return l.length ? l : appLine(guid); };
  for (const guid of new Set([...Object.keys(pages), ...Object.keys(walks), ...Object.keys(seoWalks)])) {
    if (!/^[0-9a-f-]{36}$/.test(guid)) continue;
    const h = compiledHuts(guid), l = lineOf(guid);
    if (!pages[guid] && !h.length && !l.length) continue;
    writeFileSync(join(data, 'walks', `${guid}.json`), JSON.stringify({ ...(pages[guid] || {}), ...(h.length ? { h } : {}), ...(l.length ? { l } : {}) }));
  }
  // The same lines for the map's DOC walks (js/map/overlays.js): a walk DOC's line
  // service no longer has is still drawn and tappable there (else a tap on the Kepler
  // Track found only its shorter section walks). { guid: [[w, s, e, n], piece, …] },
  // each piece an encoded polyline (precision 5).
  const allLines = {};
  for (const guid of new Set([...Object.keys(walks), ...Object.keys(seoWalks)])) {
    if (!/^[0-9a-f-]{36}$/.test(guid)) continue;
    const l = lineOf(guid);
    if (!l.length) continue;
    const box = [180, 90, -180, -90];
    for (const p of l) for (const [x, y] of p) { box[0] = Math.min(box[0], x); box[1] = Math.min(box[1], y); box[2] = Math.max(box[2], x); box[3] = Math.max(box[3], y); }
    allLines[guid] = [box.map((v) => Math.round(v * 1e5) / 1e5), ...l.map(encodePolyline)];
  }
  writeFileSync(join(data, 'walk-lines.json'), JSON.stringify(allLines));
}
// Overview imagery (zooms 0-12, averaged from LINZ's zoom-13 aerial photography):
// the same tiles as the app, served from the overview host, coarse ones with the site.
const overview = { files: [], tiles: {}, coarse: {} };
const fileIndex = new Map();
const fileOf = (sha) => { if (!fileIndex.has(sha)) { fileIndex.set(sha, overview.files.length); overview.files.push(sha); } return fileIndex.get(sha); };
const catalog = JSON.parse(readFileSync(join(repo, 'capacitor/overview-catalog.json'), 'utf8'));
const north = JSON.parse(readFileSync(join(repo, 'native-wgpu/assets/overviews/north-island.json'), 'utf8'));
// Both colourings, as the app: "natural" (the default) and LINZ's own ("raw").
const variant = (e, v) => e[v] || e;
for (const [k, e] of Object.entries({ ...catalog.tiles, ...north.tiles })) {
  const n = variant(e, 'natural'), r = variant(e, 'raw');
  overview.tiles[k] = [fileOf(n.file), n.offset, fileOf(r.file), r.offset];
}
const southText = readFileSync(join(repo, 'public/south-overviews.js'), 'utf8');
const ctx = {}; vm.runInNewContext(southText, ctx);
const south = ctx.RidgeSouthOverviews;
mkdirSync(join(out, 'imagery'), { recursive: true });
// (Corrected ones under their own path: /imagery/ is cached as immutable.)
const coarseFile = (from, name) => {
  if (overviewCorrected) { from = join(here, 'imagery-corrected', name); if (!existsSync(from)) throw new Error(`imagery-corrected/${name} missing: run tools/correct-overview.py`); name = `c/${name}`; }
  const to = join(out, 'imagery', name);
  if (!existsSync(to)) { mkdirSync(dirname(to), { recursive: true }); cpSync(from, to); }
  return `/imagery/${name}`;
};
for (const [k, e] of Object.entries(south.tiles)) {
  if (+k.split('/')[0] > 8 || north.coarse[k]) continue;
  const urls = ['natural', 'raw'].map((v) => variant(e, v).url?.replace(/^\//, ''));
  if (urls.every(Boolean)) overview.coarse[k] = urls.map((url) => coarseFile(join(repo, 'public', url), url.split('/').pop()));
}
for (const [k, e] of Object.entries(north.coarse)) {
  overview.coarse[k] = ['natural', 'raw'].map((v) => { const name = e[v].replace(/^assets\/nz-overviews-v1\//, ''); return coarseFile(join(repo, 'native-wgpu/assets/overviews/nz-overviews-v1', name), name); });
}
// Compact index: per zoom, rows of [x step, y, natural file, offset, raw file, offset], sorted by x then y.
const zooms = {};
for (const [k, v] of Object.entries(overview.tiles).map(([k, v]) => [k.split('/').map(Number), v]).sort((a, b) => a[0][0] - b[0][0] || a[0][1] - b[0][1] || a[0][2] - b[0][2])) {
  const [z, x, y] = k;
  const rows = (zooms[z] ||= { x: 0, rows: [] });
  rows.rows.push(x - rows.x, y, ...v);
  rows.x = x;
}
writeFileSync(join(data, 'overview.json'), JSON.stringify({ files: overview.files, zooms: Object.fromEntries(Object.entries(zooms).map(([z, v]) => [z, v.rows])), coarse: overview.coarse }));

// Where LINZ's photography has gaps (the app's gap atlas, from LINZ's capture
// areas): Esri World Imagery is drawn inside these outlines, LINZ outside.
const gapContext = {}; if (esri) vm.runInNewContext(readFileSync(join(repo, 'public/gap-imagery-atlas.js'), 'utf8'), gapContext);
const atlas = gapContext.RidgeGapAtlas || { z: 13, entries: {}, coarse: {} };
const round = (rings) => (rings || []).map((ring) => ring.map(([x, y]) => [Math.round(x * 10) / 10, Math.round(y * 10) / 10]));
const gaps = { z: atlas.z, entries: {}, coarse: {} };
for (const [k, e] of Object.entries(atlas.entries)) gaps.entries[k] = [round(e.outer), round(e.seamRings), e.vector ? 1 : 0, round(e.inner)];
mkdirSync(join(out, 'imagery/gap'), { recursive: true });
for (const [k, e] of Object.entries(atlas.coarse || {})) {
  const from = join(repo, 'public', e.url.replace(/^\//, '')), name = e.url.split('/').pop();
  cpSync(from, join(out, 'imagery/gap', name));
  gaps.coarse[k] = [`/imagery/gap/${name}`, e.full ? 1 : 0];
}
writeFileSync(join(data, 'gaps.json'), JSON.stringify(gaps.entries));
// The small part the first tiles need: which zoom-13 tiles have gaps, and the coarse images.
writeFileSync(join(data, 'gaps-index.json'), JSON.stringify({ z: gaps.z, keys: Object.keys(gaps.entries), coarse: gaps.coarse }));
// The aerial imagery's shading corrections (tools/shade-corrections.py): which blocks exist.
// Where LINZ's LiDAR has heights, for NZ Topo's fine contours (tools/lidar-cover.py).
cpSync(join(here, 'data/lidar-cover.bin.gz'), join(data, 'lidar-cover.bin.gz'));
// The rest of NZ Topo close in: its layers, symbols and names (tools/topo-map.py).
// The names go in squares of about 110 km, of which the map fetches those in view.
const names = {};
for (const row of JSON.parse(readFileSync(join(here, 'data/topo-names.json'), 'utf8'))) {
  const y = (1 - Math.asinh(Math.tan(row[1] * Math.PI / 180)) / Math.PI) / 2;
  (names[`${Math.floor((row[0] + 180) / 360 * 256)}-${Math.floor(y * 256)}`] ||= []).push(row);
}
mkdirSync(join(data, 'topo-names'));
writeFileSync(join(data, 'topo-names/index.json'), JSON.stringify(Object.keys(names)));
for (const [k, rows] of Object.entries(names)) writeFileSync(join(data, 'topo-names', `${k}.json`), JSON.stringify(rows));
for (const f of ['topo-map.json', 'topo-sprite', 'topo-drawn']) cpSync(join(here, 'data', f), join(data, f), { recursive: true });
writeFileSync(join(data, 'skyline.json'), readFileSync(join(here, 'data/skyline.json'))); // Wop Wops' viewpoints
if (existsSync(join(here, 'data/shade-index.json'))) writeFileSync(join(data, 'shade.json'), readFileSync(join(here, 'data/shade-index.json')));
const dataFiles = {};
for (const name of readdirSync(staging).sort()) {
  const from = join(staging, name);
  const hash = statSync(from).isDirectory() ? hashOf(from) : createHash('sha256').update(readFileSync(from)).digest('hex').slice(0, 10);
  dataFiles[name] = hash;
  mkdirSync(join(out, 'data', hash), { recursive: true });
  renameSync(from, join(out, 'data', hash, name));
}
rmSync(staging, { recursive: true });

// ---- Scripts and styles, versioned by content ----
const config = `export default ${JSON.stringify({ linzKey, esriKey: esri ? esriKey : '', overviewUrl, playUrl: SITE.playUrl, betaUrl: SITE.betaUrl, version: SITE.updated, dataFiles, esri, overviewCorrected, overviewTiles })};\n`;
const jsVersion = createHash('sha256').update(hashOf(join(src, 'js'))).update(config).digest('hex').slice(0, 10);
const cssVersion = hashOf(join(src, 'css'));
const jsOut = join(out, 'js', jsVersion), cssOut = join(out, 'css', cssVersion);
cpSync(join(src, 'js'), jsOut, { recursive: true });
writeFileSync(join(jsOut, 'map/config.js'), config);
cpSync(join(src, 'css'), cssOut, { recursive: true });
cpSync(join(src, 'img'), join(out, 'img'), { recursive: true });
cpSync(join(src, 'fonts'), join(out, 'fonts'), { recursive: true });
cpSync(join(src, 'site.webmanifest'), join(out, 'site.webmanifest'));
// MapLibre, by version (its own path never changes content).
const maplibre = 'maplibre-gl-6.16.0-p2'; // patched: vendor/maplibre-gl-6.16.0-p2/PATCHES.md
mkdirSync(join(out, 'vendor', maplibre), { recursive: true });
for (const f of readdirSync(join(here, 'vendor', maplibre))) {
  let body = readFileSync(join(here, 'vendor', maplibre, f));
  if (f.endsWith('.mjs')) body = body.toString().replace(/\n\/\/# sourceMappingURL=.*\s*$/, '\n');
  writeFileSync(join(out, 'vendor', maplibre, f), body);
}

// Every module a page loads at start (the map's main.js, or a game's), found by
// following its static imports: preloaded together, instead of discovered one level at a time.
const startModules = (entry) => {
  const seen = new Set();
  const visit = (file) => {
    if (seen.has(file)) return;
    seen.add(file);
    const code = readFileSync(join(jsOut, file), 'utf8');
    for (const m of code.matchAll(/^\s*(?:import|export)\s[^;]*?\bfrom\s*['"](\.{1,2}\/[^'"]+)['"]|^\s*import\s*['"](\.{1,2}\/[^'"]+)['"]/gm)) {
      visit(relative(jsOut, join(jsOut, dirname(file), m[1] || m[2])).split('\\').join('/'));
    }
  };
  visit(entry);
  return [...seen].slice(1).map((f) => `js/${f}`);
};

// ---- Pages: shared header and footer, site values, versioned asset paths ----
const partials = Object.fromEntries(readdirSync(join(src, '_partials')).map((f) => [f.replace('.html', ''), readFileSync(join(src, '_partials', f), 'utf8')]));
// Store links: a badge for each live store; the email sign-up until both apps are out.
const badges = [
  SITE.appStoreUrl && `<a class="store-badge" href="${SITE.appStoreUrl}"><img src="/img/badges/app-store.svg" alt="Download on the App Store" width="144" height="48"></a>`,
  SITE.playUrl && `<a class="store-badge" href="${SITE.playUrl}"><img src="/img/badges/google-play.png" alt="Get it on Google Play" width="161" height="48"></a>`,
].filter(Boolean).join('\n');
const bothLive = Boolean(SITE.appStoreUrl && SITE.playUrl);
const render = (html) => html
  .replace(/\{\{>\s*(\w+)\s*\}\}/g, (_, name) => partials[name] ?? '')
  .replace(/\{\{appBanner\}\}\n?/g, SITE.appStoreId ? `<meta name="apple-itunes-app" content="app-id=${SITE.appStoreId}">\n` : '')
  .replace(/\{\{storeBadges\}\}/g, badges ? `<div class="store-badges">${badges}</div>` : '')
  .replace(/<!-- until-live -->([\s\S]*?)<!-- \/until-live -->/g, (_, inner) => (bothLive ? '' : inner))
  .replace(/\{\{site\.(\w+)\}\}/g, (_, key) => SITE[key] ?? '')
  .replace(/\{\{year\}\}/g, '2026')
  .replace(/\/data\/\{\{dataVersion\}\}\/([\w.-]+)/g, (_, name) => (dataFiles[name] ? `/data/${dataFiles[name]}/${name}` : `/data/${name}`))
  .replace(/\{\{maplibre\}\}/g, `/vendor/${maplibre}`)
  .replace(/<link rel="preconnect" href="\{\{overviewOrigin\}\}"[^>]*>\n?/g, overviewUrl ? `<link rel="preconnect" href="${new URL(overviewUrl).origin}" crossorigin>\n` : '')
  .replace(/<link rel="modulepreload" href="\/js\/((?:map|play)\/[\w-]+\.js)">\n/, (line, entry) => line + startModules(entry).map((m) => `<link rel="modulepreload" href="/${m}">\n`).join(''))
  .replace(/(["'(])\/js\//g, `$1/js/${jsVersion}/`)
  .replace(/(["'(])\/css\//g, `$1/css/${cssVersion}/`)
  // Promo images keep their names, so a version from their content makes browsers fetch a changed one at once.
  .replace(/\/img\/promo\/([\w.-]+\.(?:jpg|webp|png))(?=[\s"',)])/g, (m, f) => existsSync(join(src, 'img/promo', f)) ? `${m}?v=${createHash('sha256').update(readFileSync(join(src, 'img/promo', f))).digest('hex').slice(0, 8)}` : m);
const pages = [];
const walkPages = (d) => {
  for (const f of readdirSync(d)) {
    const p = join(d, f);
    if (f.startsWith('_') || ['js', 'css', 'img', 'fonts'].includes(f) && d === src) continue;
    if (statSync(p).isDirectory()) walkPages(p);
    else if (f.endsWith('.html')) {
      const rel = relative(src, p);
      mkdirSync(dirname(join(out, rel)), { recursive: true });
      writeFileSync(join(out, rel), render(readFileSync(p, 'utf8')));
      pages.push(rel);
    }
  }
};
walkPages(src);
// Walk, hut and Te Araroa section pages (lib/seo-pages.mjs), for search and sharing.
for (const { rel, html } of buildSeoPages({ here, appAssets, domain: SITE.domain, mapHtml: readFileSync(join(src, 'index.html'), 'utf8'), tilesUrl: overviewUrl })) {
  mkdirSync(dirname(join(out, rel)), { recursive: true });
  writeFileSync(join(out, rel), render(html));
  pages.push(rel);
}

// ---- Hosting: headers, sitemap, robots ----
const connect = ["'self'", 'https://basemaps.linz.govt.nz', 'https://services1.arcgis.com', ...(esri ? [esriKey ? 'https://ibasemaps-api.arcgis.com' : 'https://services.arcgisonline.com'] : [])];
if (overviewUrl) connect.push(new URL(overviewUrl).origin);
// Cloudflare Web Analytics: Cloudflare adds its beacon script to each page and it
// reports page views to cloudflareinsights.com (no cookies).
const csp = [
  "default-src 'self'",
  "script-src 'self' https://static.cloudflareinsights.com",
  "worker-src 'self' blob:",
  "style-src 'self' 'unsafe-inline'",
  `img-src 'self' data: blob: https://www.doc.govt.nz ${connect.slice(1).join(' ')}`,
  `connect-src ${connect.join(' ')} https://cloudflareinsights.com`,
  "font-src 'self'",
  "frame-ancestors 'none'",
  "base-uri 'self'",
  "form-action 'self'",
].join('; ');
writeFileSync(join(out, '_headers'), `/*
  Content-Security-Policy: ${csp}
  X-Content-Type-Options: nosniff${process.env.NOINDEX ? '\n  X-Robots-Tag: noindex, nofollow' : ''}
  Referrer-Policy: strict-origin-when-cross-origin
  Permissions-Policy: geolocation=(self), camera=(), microphone=(), payment=()
  Strict-Transport-Security: max-age=31536000; includeSubDomains
/js/*
  Cache-Control: public, max-age=31536000, immutable
/css/*
  Cache-Control: public, max-age=31536000, immutable
/vendor/*
  Cache-Control: public, max-age=31536000, immutable
/imagery/*
  Cache-Control: public, max-age=31536000, immutable
/img/*
  Cache-Control: public, max-age=604800
/fonts/*
  Cache-Control: public, max-age=2592000
/site.webmanifest
  Content-Type: application/manifest+json
/data/*
  Cache-Control: public, max-age=31536000, immutable
`);
// One page (/about/): the old pages lead to its sections; the walk and hut lists to
// the map (each place's own page still opens it). /te-araroa/ is the trail's page.
const moved = [['/map', '/'], ['/play/skyline', '/play/wopwops/'], ['/planner', '/'], ['/app', '/about/#app'], ['/support', '/about/#support'], ['/privacy', '/about/#privacy'], ['/credits', '/about/#credits'], ['/walks', '/'], ['/huts', '/']];
writeFileSync(join(out, '_redirects'), moved.flatMap(([from, to]) => [`${from} ${to} 301`, `${from}/ ${to} 301`]).join('\n') + '\n');
// The sitemap: each page, when its content last changed (data/page-dates.json, kept by
// production builds: a page's text hashed without the build's asset versions), and its
// own picture (a walk's 3D picture on the tiles host), so search engines find new ones.
const datesFile = join(here, 'data/page-dates.json');
const keepDates = SITE.domain === 'https://razorbackmaps.co.nz';
const dates = existsSync(datesFile) ? JSON.parse(readFileSync(datesFile, 'utf8')) : null;
const nextDates = {}, today = new Date().toISOString().slice(0, 10);
const xml = (t) => t.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
const entries = pages.filter((p) => !p.startsWith('404')).map((p) => {
  const html = readFileSync(join(out, p), 'utf8');
  if (html.includes('<meta name="robots" content="noindex')) return null;
  // Its own content only (title, description, picture, text): not the site's scripts and styles.
  const own = [/<title>[\s\S]*?<\/title>/, /<meta name="description"[^>]*>/, /<meta property="og:image"[^>]*>/, /<script type="application\/ld\+json">[\s\S]*?<\/script>/, /<article id="place-text"[\s\S]*<\/article>/]
    .map((re) => re.exec(html)?.[0] || '').join('\n').replace(/\/(js|css|data)\/[0-9a-f]{10}\//g, '/$1/');
  const hash = createHash('sha256').update(own || html).digest('hex').slice(0, 16);
  const was = dates?.[p];
  // REHASH_DATES=1: the hash itself changed (once), the dates are kept.
  if (was && process.env.REHASH_DATES) was[0] = hash;
  // First run: no history, so only the pages known to have just changed (a new picture) are dated.
  const date = was ? (was[0] === hash ? was[1] : today) : (dates || html.includes('/walk-shots/') ? today : null);
  nextDates[p] = [hash, date];
  const image = overviewUrl && /<meta property="og:image" content="([^"]+)">/.exec(html)?.[1];
  const ownImage = image && image.startsWith(`${overviewUrl}/`) ? image.replace(/&amp;/g, '&') : null;
  return `  <url><loc>${xml(SITE.domain + '/' + p.replace(/index\.html$/, ''))}</loc>${keepDates && date ? `<lastmod>${date}</lastmod>` : ''}${ownImage ? `<image:image><image:loc>${xml(ownImage)}</image:loc></image:image>` : ''}</url>`;
});
if (keepDates) writeFileSync(datesFile, JSON.stringify(nextDates, null, 0).replace(/\],"/g, '],\n"') + '\n');
writeFileSync(join(out, 'sitemap.xml'), `<?xml version="1.0" encoding="UTF-8"?>\n<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9" xmlns:image="http://www.google.com/schemas/sitemap-image/1.1">\n${entries.filter(Boolean).join('\n')}\n</urlset>\n`);
// NOINDEX=1: a test copy (pages.dev) that search engines leave alone.
writeFileSync(join(out, 'robots.txt'), process.env.NOINDEX ? 'User-agent: *\nDisallow: /\n' : `User-agent: *\nAllow: /\nSitemap: ${SITE.domain}/sitemap.xml\n`);
console.log(JSON.stringify({ pages: pages.length, js: jsVersion, css: cssVersion, walks: Object.keys(meta).length, overviewTiles: Object.keys(overview.tiles).length, coarse: Object.keys(overview.coarse).length, esri, overviewCorrected, esriKeyed: esri && !!esriKey, tilesPath: overviewTiles }));
