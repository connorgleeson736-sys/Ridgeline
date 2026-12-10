// Static pages for search engines and sharing: one per DOC walk, hut and Te Araroa
// section, one per DOC region and one for the whole trail. Built from data already in the repository (DOC's
// open data in data/seo-data.json.gz, DOC's walk pages, the Te Araroa data) at
// build time, in our own words with DOC's and the Trust's text quoted and credited.
// Each page links into the 3D map (/#w=, /#h=, /#ta=).
//
// buildSeoPages({ here, write }) returns [{ rel, html }] (html uses the site's partials).

import { readFileSync, existsSync } from 'node:fs';
import { gunzipSync } from 'node:zlib';
import { join } from 'node:path';
import { hutName, named, namedOnly, pageText, HUT_METERS } from '../src/js/core/walks.js';
import { along, length as lineLength } from '../src/js/core/geo.js';
import { route as docRoute, stated } from '../src/js/core/docroute.js';
import { walkQuery, walkLineQuery } from '../src/js/core/docquery.js';

const esc = (s) => String(s ?? '').replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
const slugify = (s) => String(s).normalize('NFD').replace(/[̀-ͯ]/g, '').toLowerCase().replace(/&/g, ' and ').replace(/[^a-z0-9]+/g, '-').replace(/^-+|-+$/g, '') || 'place';
const strip = (html) => String(html || '').replace(/<br\s*\/?>/gi, ' ').replace(/<\/(p|li|h\d)>/gi, '\n').replace(/<[^>]+>/g, '').replace(/&nbsp;/g, ' ').replace(/&amp;/g, '&').replace(/&#39;|&rsquo;/g, '’').replace(/&quot;/g, '"').replace(/&[a-z]+;/g, ' ').replace(/[ \t]+/g, ' ').replace(/\n\s*\n+/g, '\n').trim();
const an = (w) => (/^[aeiou]/i.test(w) ? 'an' : 'a');
const list = (xs) => (xs.length <= 1 ? xs.join('') : `${xs.slice(0, -1).join(', ')} and ${xs[xs.length - 1]}`);
/** "the Routeburn Track" in a sentence; names like "Lake Waikaremoana Great Walk" too. */
const the = (name, cap = false) => (/^the\b/i.test(name) || !/(track|walk|circuit|route|trail|loop|way|walkway|crossing|pass)$/i.test(name) ? name : `${cap ? 'The' : 'the'} ${name}`);
const km = (m) => (m >= 10000 ? `${Math.round(m / 1000)} km` : `${(m / 1000).toFixed(1)} km`);
// Heights and climbs, rounded as a reader would say them: to 10 m (5 m when small).
const metresText = (m) => `${(Math.abs(m) < 100 ? Math.round(m / 5) * 5 : Math.round(m / 10) * 10).toLocaleString('en-NZ')} m`;
const kmIn = (m) => (m < 1000 ? `${Math.max(100, Math.round(m / 100) * 100)} m` : km(m));
/** Climbing between two points of a 101-height profile (every 1% of the route). */
function climbBetween(pct, a, b) {
  let up = 0;
  const [i, j] = a <= b ? [a, b] : [b, a];
  for (let k = i + 1; k <= j; k++) { const d = a <= b ? pct[k] - pct[k - 1] : pct[k - 1] - pct[k]; if (d > 0) up += d; }
  return up;
}
/** The route (as the map draws it) and its plain-English summary (from data/walk-elevation.json.gz). */
function routeText(w, e, route) {
  const [total, ascent, descent, high, , pct] = e;
  const dist = (w.distance || '').toLowerCase();
  const shape = w.shape === 'loop' || w.shape === 'circuit' || /\b(loop|circuit)\b/.test(dist) ? 'loop' : /\breturn\b/.test(dist) || w.shape === 'return' ? 'return' : 'one-way';
  const perKm = ascent / Math.max(total / 1000, 0.5);
  const feel = perKm < 15 ? 'is mostly flat' : perKm < 40 ? 'is gently up and down' : perKm < 80 ? 'has some solid climbs' : 'is steep';
  const start = pct[0], end = pct[100], peakAt = pct.indexOf(Math.max(...pct));
  // The ends named by their heights ("the 480 m end"), where they differ.
  const ends = metresText(start) !== metresText(end) ? [`the ${metresText(start)} end`, `the ${metresText(end)} end`] : ['one end', 'the other'];
  // DOC's distance is in the facts; the mapped length only where DOC gives none.
  const length = /\d\s*km/.test(dist) ? '' : shape === 'loop' ? `${km(total)} loop` : shape === 'return' ? `${km(total)} each way` : `${km(total)} one way`;
  const lines = [`${esc(the(w.name, true))}${length ? `, ${an(length)} ${length},` : ''} ${feel}.`];
  if (shape === 'loop') lines.push(`It starts and finishes at about ${metresText(start)} above sea level and climbs about ${metresText(ascent)} in all.`);
  else if (shape === 'return') lines.push(`It starts at about ${metresText(start)} above sea level and ends at ${metresText(end)}: about ${metresText(ascent)} of climbing on the way in and ${metresText(descent)} on the way back.`);
  else lines.push(`One end is at about ${metresText(start)} above sea level and the other at ${metresText(end)}. Walked from ${ends[0]} it climbs about ${metresText(ascent)} and descends ${metresText(descent)}.`);
  const highAt = (peakAt / 100) * total;
  if (high - Math.max(start, end) >= 30 && highAt > 300 && total - highAt > 300) lines.push(`The highest point, ${metresText(high)}, is ${kmIn(highAt)} from ${shape === 'one-way' ? ends[0] : 'the start'}.`);
  if (total >= 3000) {
    const w1 = Math.max(1, Math.round(100000 / total));
    let best = 0;
    for (let i = 0; i + w1 <= 100; i++) best = Math.max(best, Math.abs(pct[i + w1] - pct[i]));
    if (best >= 100) lines.push(`Its steepest kilometre gains or loses about ${metresText(best)}.`);
  }
  return { shape, text: lines.join(' '), route, pct, total, ends };
}

// ---- Geometry (lon/lat; metres on a local flat projection) ----
const R = 6371008.8, rad = Math.PI / 180;
function metres([ax, ay], [bx, by]) { const x = (bx - ax) * rad * Math.cos(((ay + by) / 2) * rad), y = (by - ay) * rad; return Math.hypot(x, y) * R; }
function toSegment(p, a, b) {
  const k = Math.cos(p[1] * rad) * rad * R, j = rad * R;
  const ax = (a[0] - p[0]) * k, ay = (a[1] - p[1]) * j, bx = (b[0] - p[0]) * k, by = (b[1] - p[1]) * j;
  const dx = bx - ax, dy = by - ay, l = dx * dx + dy * dy;
  const t = l ? Math.max(0, Math.min(1, -(ax * dx + ay * dy) / l)) : 0;
  return Math.hypot(ax + t * dx, ay + t * dy);
}
function toLines(p, lines) { let best = Infinity; for (const l of lines) for (let i = 1; i < l.length; i++) best = Math.min(best, toSegment(p, l[i - 1], l[i])); return best; }
function bbox(lines) { const b = [180, 90, -180, -90]; for (const l of lines) for (const [x, y] of l) { b[0] = Math.min(b[0], x); b[1] = Math.min(b[1], y); b[2] = Math.max(b[2], x); b[3] = Math.max(b[3], y); } return b; }
const length = (lines) => lines.reduce((s, l) => s + l.slice(1).reduce((t, p, i) => t + metres(l[i], p), 0), 0);
const mercY = (lat) => Math.log(Math.tan(Math.PI / 4 + (lat * rad) / 2));

function page({ path, title, description, h1, crumbs, body, jsonld }) {
  return `<!doctype html>
<html lang="en-NZ">
<head>
{{> head}}
<title>${esc(title)}</title>
<meta name="description" content="${esc(description)}">
<link rel="canonical" href="{{site.domain}}${path}">
<meta property="og:title" content="${esc(h1)}">
<meta property="og:description" content="${esc(description)}">
<meta property="og:url" content="{{site.domain}}${path}">
${jsonld ? `<script type="application/ld+json">${JSON.stringify(jsonld).replace(/</g, '\\u003c').replace(/\{\{/g, '{\\u007b')}</script>` : ''}
</head>
<body>
<a class="skip" href="#main">Skip to content</a>
{{> header}}
<main id="main" class="page place-page"><div class="narrow">
${crumbs ? `<nav class="crumbs" aria-label="Breadcrumb">${crumbs}</nav>` : ''}
<h1>${esc(h1)}</h1>
${body}
</div></main>
{{> footer}}
</body>
</html>
`;
}
/** Visible breadcrumbs: [[name, url]], the last the page itself (no link). */
const crumbsNav = (items) => `<nav class="crumbs" aria-label="Breadcrumb"><ol>${items.map(([name, url], i) => (i < items.length - 1 ? `<li><a href="${url}">${esc(name)}</a></li>` : `<li aria-current="page">${esc(name)}</li>`)).join('')}</ol></nav>`;
/** A place's page as the map itself (src/index.html): its own title, description and
 * structured data; the map starts on the place (data-view), opens it (data-open) and
 * keeps the page's text last in its panel (#place-text; js/map/sheet.js).
 * Until the map has loaded and opened the place, the text is shown on its own, as the
 * panel (heading, breadcrumbs and summary first), so it is read without the 3D map. */
let mapTemplate = '';
function mapPage({ path, title, description, h1, jsonld, open, view, panel, panelTitle = '', article, crumbs, sub = '', summary = '', image = '', fetches = [] }) {
  let html = mapTemplate;
  const swap = (from, to) => { if (!html.includes(from)) throw new Error(`map page template: ${from}`); html = html.replace(from, to); };
  swap(/<title>[^<]*<\/title>/.exec(html)?.[0] || '<title>', `<title>${esc(title)}</title>`);
  swap(/<meta name="description" content="[^"]*">/.exec(html)?.[0] || '<meta name="description"', `<meta name="description" content="${esc(description)}">`);
  swap('<link rel="canonical" href="{{site.domain}}/">', `<link rel="canonical" href="{{site.domain}}${path}">`);
  swap(/<meta property="og:title" content="[^"]*">/.exec(html)?.[0] || 'og:title', `<meta property="og:title" content="${esc(h1)}">`);
  swap(/<meta property="og:description" content="[^"]*">/.exec(html)?.[0] || 'og:description', `<meta property="og:description" content="${esc(description)}">`);
  swap('<meta property="og:url" content="{{site.domain}}/">', `<meta property="og:url" content="{{site.domain}}${path}">`);
  // The place's own photo (DOC's) as its preview in search results and shared links; the
  // site's promo image only where a place has none (it was every page's, so all looked alike).
  if (/^https:\/\//.test(image)) swap('<meta property="og:image" content="{{site.domain}}/img/promo/og.jpg">', `<meta property="og:image" content="${esc(image)}">\n<meta name="twitter:image" content="${esc(image)}">`);
  // What opening the place needs, asked for with the page (not once the map's scripts have
  // run): the map's own requests for the same URLs take these.
  if (fetches.length) swap('</head>', `${fetches.map((u) => `<link rel="preload" href="${esc(u)}" as="fetch" crossorigin>`).join('\n')}\n</head>`);
  swap('</head>', `<script type="application/ld+json">${JSON.stringify(jsonld).replace(/</g, '\\u003c').replace(/\{\{/g, '{\\u007b')}</script>\n</head>`);
  swap('<body class="map-page">', `<body class="map-page" data-open="${esc(open)}" data-view="${esc(view)}" data-panel="${esc(panel)}"${panelTitle ? ` data-panel-title="${esc(panelTitle)}"` : ''}>`);
  // The page's one heading is the place's own, in its panel.
  swap(/<h1 class="visually-hidden">[^<]*<\/h1>\n?/.exec(html)?.[0] || '<h1', '');
  const head = `<header class="place-head"><button class="place-close" type="button" aria-label="Close">×</button>${crumbsNav(crumbs)}<h1>${esc(h1)}</h1>${sub ? `<p class="place-sub">${esc(sub)}</p>` : ''}${summary}</header>`;
  swap('<aside id="sheet" class="sheet" hidden></aside>', `<aside id="sheet" class="sheet" hidden></aside>\n<article id="place-text" class="place-text">${head}${article}</article>`);
  return html;
}
/** The map's opening view (zoom/lat/lon/bearing/pitch) around lines or a point; the
 * map frames the place exactly once it opens. */
function viewOf(lines, point, zoom = 13.5) {
  if (!lines?.length) return point ? `${zoom}/${point[1]}/${point[0]}/0/50` : '';
  const b = bbox(lines), dx = (b[2] - b[0]) / 360, dy = (mercY(b[3]) - mercY(b[1])) / (2 * Math.PI);
  const z = Math.max(6, Math.min(15, Math.log2(Math.min(600 / Math.max(dx * 512, 1e-9), 450 / Math.max(dy * 512, 1e-9))) - 0.4));
  const lat = (Math.atan(Math.exp((mercY(b[1]) + mercY(b[3])) / 2)) * 2 - Math.PI / 2) / rad;
  return `${z.toFixed(2)}/${lat.toFixed(5)}/${((b[0] + b[2]) / 2).toFixed(5)}/0/50`;
}
const facts = (rows, extra = '') => `<dl class="facts${extra}">${rows.filter(([, v]) => v).map(([k, v]) => `<div><dt>${esc(k)}</dt><dd>${v}</dd></div>`).join('')}</dl>`;
const crumbList = (items) => ({ '@type': 'BreadcrumbList', itemListElement: items.map(([name, url], i) => ({ '@type': 'ListItem', position: i + 1, name, item: url })) });
const linkList = (items) => `<ul class="link-list">${items.join('')}</ul>`;

export function buildSeoPages({ here, appAssets, domain, mapHtml }) {
  mapTemplate = mapHtml;
  const seoFile = join(here, 'data/seo-data.json.gz');
  if (!existsSync(seoFile)) return [];
  const seo = JSON.parse(gunzipSync(readFileSync(seoFile)));
  const docPages = existsSync(join(here, 'data/walk-pages.json.gz')) ? JSON.parse(gunzipSync(readFileSync(join(here, 'data/walk-pages.json.gz')))) : {};
  const facts0 = existsSync(join(here, 'data/walk-facts.json')) ? JSON.parse(readFileSync(join(here, 'data/walk-facts.json'), 'utf8')) : {};
  const compiled = JSON.parse(readFileSync(join(appAssets, 'walks/walks.json'), 'utf8')).walks;
  const ta = existsSync(join(here, 'data/te-araroa.json')) ? JSON.parse(readFileSync(join(here, 'data/te-araroa.json'), 'utf8')) : null;
  const elevFile = join(here, 'data/walk-elevation.json.gz');
  const elev = existsSync(elevFile) ? JSON.parse(gunzipSync(readFileSync(elevFile))) : { walks: {}, huts: {} };
  const taNotes = existsSync(join(here, 'data/te-araroa-sections.json.gz')) ? JSON.parse(gunzipSync(readFileSync(join(here, 'data/te-araroa-sections.json.gz')))) : {};

  // ---- Huts ----
  // DOC lists some huts twice: one page per hut (same name within 300 m), keeping the
  // record with the most detail.
  const huts = [];
  for (const h of seo.huts.filter((x) => x.name && x.point).sort((a, b) => (b.place ? 1 : 0) + (b.region ? 1 : 0) + (b.link ? 1 : 0) - ((a.place ? 1 : 0) + (a.region ? 1 : 0) + (a.link ? 1 : 0)))) {
    if (huts.some((x) => x.name.toLowerCase() === h.name.toLowerCase() && metres(x.point, h.point) < 300)) continue;
    huts.push({ ...h, slug: slugify(h.name) });
  }
  const bySlug = new Map();
  for (const h of huts) (bySlug.get(h.slug) || bySlug.set(h.slug, []).get(h.slug)).push(h);
  for (const [s, group] of bySlug) if (group.length > 1) {
    const seen = new Set();
    for (const h of group) { let t = `${s}-${slugify(h.place || h.region || 'hut')}`; let n = 2; while (seen.has(t)) t = `${s}-${n++}`; seen.add(t); h.slug = t; }
  }
  const hutUrl = (h) => `/huts/${h.slug}/`;

  // ---- Walks ----
  const walks = [];
  for (const [guid, w] of Object.entries(seo.walks)) {
    const o = docPages[guid]?.o || {}, f = facts0[guid] || [];
    const name = o.title || w.name; if (!name) continue;
    const lines = w.lines.filter((l) => l.length > 1);
    const way = (compiled[guid]?.ways || []).find((x) => x.main) || (compiled[guid]?.ways || [])[0];
    walks.push({ guid, name, slug: slugify(name), lines, point: w.point || lines[0]?.[0] || null, level: o.level || f[2] || w.difficulty, time: o.time || f[1] || w.time, distance: o.distance || f[0] || way?.distance || '', shape: compiled[guid]?.kind || way?.shape || '', dogs: o.dogs || f[3] || '', intro: o.intro || '', target: stated(o.distance || f[0] || ''), pageLines: docPages[guid]?.l || [], image: (o.image && o.image !== 'https://www.doc.govt.nz') ? o.image : w.thumb });
  }
  const walkSeen = new Map();
  for (const w of walks.sort((a, b) => a.name.localeCompare(b.name))) { const n = walkSeen.get(w.slug) || 0; walkSeen.set(w.slug, n + 1); if (n) w.slug = `${w.slug}-${n + 1}`; }
  const walkUrl = (w) => `/walks/${w.slug}/`;

  // Huts along each walk, as the app and the map show them: a compiled walk's own
  // (exactly the huts DOC's page links as on it); otherwise those within HUT_METERS of
  // its line that its DOC page names. And the walks at each hut.
  for (const h of huts) h.walks = [];
  for (const w of walks) {
    w.huts = [];
    if (!w.lines.length) continue;
    const record = (compiled[w.guid]?.huts || []).filter((r) => Number.isFinite(r.lon) && Number.isFinite(r.lat));
    const b = bbox(w.lines), m = 0.005;
    const near = huts.filter((h) => { const [x, y] = h.point; return x >= b[0] - m && x <= b[2] + m && y >= b[1] - m && y <= b[3] + m && toLines(h.point, w.lines) <= HUT_METERS; }).map((hut) => ({ hut }));
    const text = pageText(docPages[w.guid]);
    let list;
    if (record.length) {
      list = record.map((r) => {
        const at = [r.lon, r.lat], key = r.name.toLowerCase();
        // The same name first ("Cedar Flat Hut", not "Historic Cedar Flat Hut" beside it), then the nearest within 150 m.
        const byDistance = (list) => list.sort((p, q) => metres(p.point, at) - metres(q.point, at))[0];
        return byDistance(huts.filter((h) => hutName(h.name).toLowerCase() === key && metres(h.point, at) < 3000)) || byDistance(huts.filter((h) => metres(h.point, at) < 150));
      }).filter(Boolean);
      // Every hut DOC's page names near the line, as well as its links.
      for (const s of namedOnly(near, text)) if (!list.some((h) => h === s.hut || metres(h.point, s.hut.point) < 150)) list.push(s.hut);
    } else list = named(near, text).map((s) => s.hut);
    const main = w.lines.reduce((p, q) => (q.length > p.length ? q : p));
    for (const h of [...new Set(list)].sort((p, q) => along(main, p.point) - along(main, q.point))) { w.huts.push(h); h.walks.push(w); }
    w.length = length(w.lines);
  }
  // The route (as the map and tools/walk-elevation.mjs draw it), its heights and summary;
  // each hut on it with its distance from either end and the climbing to reach it.
  for (const w of walks) {
    const e = elev.walks[w.guid];
    if (!e) continue;
    const paths = (w.lines.length ? w.lines : w.pageLines).filter((l) => Array.isArray(l) && l.length >= 2);
    const route = paths.length ? docRoute(paths, w.target) : [];
    if (route.length < 2 || Math.abs(lineLength(route) - e[0]) > Math.max(50, e[0] * 0.02)) continue; // not the route measured
    w.elev = routeText(w, e, route);
    w.climb = e[1]; w.high = e[3];
  }
  const hutHeight = (h) => elev.huts[`${h.point[0]},${h.point[1]}`];
  /** Where a hut is on a walk's route, in words. */
  const hutOnWalk = (h, w) => {
    const r = w.elev; if (!r) return '';
    const d = along(r.route, h.point), i = Math.max(0, Math.min(100, Math.round((d / r.total) * 100)));
    const [first, second] = r.ends;
    if (r.shape === 'loop' && Math.min(d, r.total - d) < 300) return 'at the start';
    if (r.shape === 'loop') return `${kmIn(d)} round the loop (or ${kmIn(r.total - d)} the other way)`;
    if (d < 300) return r.shape === 'return' ? 'at the start' : `at ${first}`;
    if (r.total - d < 300) return r.shape === 'return' ? `at the far end, ${kmIn(r.total)} in, with about ${metresText(climbBetween(r.pct, 0, 100))} of climbing` : `at ${second}, ${kmIn(r.total)} from ${first} with about ${metresText(climbBetween(r.pct, 0, 100))} of climbing`;
    return r.shape === 'return' ? `${kmIn(d)} in, with about ${metresText(climbBetween(r.pct, 0, i))} of climbing` : `${kmIn(d)} from ${first} (about ${metresText(climbBetween(r.pct, 0, i))} of climbing) and ${kmIn(r.total - d)} from ${second} (about ${metresText(climbBetween(r.pct, 100, i))})`;
  };
  // Regions: DOC's region of the nearest hut (huts carry it; walks do not).
  const regionAt = (p) => { let best = null, d = 60000; if (!p) return ''; for (const h of huts) { if (!h.region) continue; const e = metres(p, h.point); if (e < d) { d = e; best = h.region; } } return best || ''; };
  for (const w of walks) w.region = w.huts.find((h) => h.region)?.region || regionAt(w.point);
  // DOC's regions: a page each, with their walks and huts.
  const regions = new Map();
  const regionOf = (name) => { if (!name) return null; if (!regions.has(name)) regions.set(name, { name, slug: slugify(name), walks: [], huts: [] }); return regions.get(name); };
  for (const h of huts) regionOf(h.region)?.huts.push(h);
  for (const w of walks) regionOf(w.region)?.walks.push(w);
  const regionUrl = (r) => `/regions/${r.slug}/`;
  const regionCrumb = (name) => { const r = name && regions.get(name); return r ? [[r.name, regionUrl(r)]] : []; };

  // ---- Te Araroa ----
  const sections = ta?.sections || [];
  const sectionBySlug = new Map(sections.map((s) => [s.slug, s]));
  const taUrl = (s) => `/te-araroa/${s.slug}/`;
  const TA_URL = '/te-araroa/';
  const taLines = new Map();
  const walkSections = new Map();
  const walkByName = new Map(walks.map((w) => [w.name.toLowerCase(), w]));
  for (const p of ta?.pieces || []) {
    const [name, , , , slug, c] = p;
    if (Array.isArray(c) && c.length >= 4) {
      const line = []; let x = 0, y = 0;
      for (let i = 0; i < c.length; i += 2) { x += c[i]; y += c[i + 1]; line.push([x / 1e5, y / 1e5]); }
      (taLines.get(slug) || taLines.set(slug, []).get(slug)).push(line);
    }
    const w = walkByName.get(String(name).toLowerCase());
    if (w && sectionBySlug.has(slug)) (walkSections.get(w.guid) || walkSections.set(w.guid, new Set()).get(w.guid)).add(slug);
  }
  const hutPlaces = new Map();
  for (const pl of ta?.places || []) if (/hut/i.test(pl.type || '') && pl.point) hutPlaces.set(`${pl.name.toLowerCase()}|${pl.point[0].toFixed(2)}|${pl.point[1].toFixed(2)}`, pl);
  for (const h of huts) {
    const pl = hutPlaces.get(`${h.name.toLowerCase()}|${h.point[0].toFixed(2)}|${h.point[1].toFixed(2)}`);
    if (pl && sectionBySlug.has(pl.section)) h.ta = { section: sectionBySlug.get(pl.section), km: pl.km };
  }

  // Each walk's extent grown by ~10 km: places beyond it are not near (a quick test
  // before measuring from the line).
  const GROW = 0.13;
  const inBox = ([x, y], b) => x >= b[0] && x <= b[2] && y >= b[1] && y <= b[3];
  for (const w of walks) {
    const b = w.lines.length ? bbox(w.lines) : w.point ? [w.point[0], w.point[1], w.point[0], w.point[1]] : null;
    w.box = b && [b[0] - GROW / Math.cos(b[1] * rad), b[1] - GROW * 0.75, b[2] + GROW / Math.cos(b[1] * rad), b[3] + GROW * 0.75];
  }
  const out = [];
  const D = domain;

  // ---- Walk pages ----
  for (const w of walks) {
    const near = walks.filter((v) => v !== w && v.point && w.point).map((v) => [v, metres(w.point, v.point)]).filter(([, d]) => d < 25000).sort((a, b) => a[1] - b[1]).slice(0, 6);
    // Huts near the walk that are not on it (by distance from its line, or its start).
    const hutsNear = w.box ? huts.filter((h) => !w.huts.includes(h) && inBox(h.point, w.box)).map((h) => [h, w.lines.length ? toLines(h.point, w.lines) : metres(w.point, h.point)]).filter(([, d]) => d < 10000).sort((a, b) => a[1] - b[1]).slice(0, 6) : [];
    const secs = [...(walkSections.get(w.guid) || [])].map((s) => sectionBySlug.get(s));
    const shapeText = { loop: 'loop', circuit: 'circuit', return: 'return trip', 'one-way': 'one-way walk', oneway: 'one-way walk', 'out-and-back': 'return trip' }[w.shape] || '';
    const level = (w.level || '').replace(/^(Easiest|Easy|Intermediate|Advanced|Expert):\s*/i, '');
    let about = `${esc(the(w.name, true))} is ${level ? `${an(level)} ${esc(level.toLowerCase())}` : 'a DOC walk'}${w.region ? ` in ${esc(w.region)}` : ''}.`;
    const parts = [w.distance && esc(w.distance), shapeText && `${an(shapeText)} ${shapeText}`].filter(Boolean);
    if (parts.length || w.time) about += parts.length ? ` It is ${parts.join(', ')}${w.time ? ` and takes about ${esc(w.time)}` : ''}.` : ` It takes about ${esc(w.time)}.`;
    // (Named here; linked in the list of huts below.)
    if (w.huts.length) about += ` Huts along the way: ${list(w.huts.map((h) => esc(h.name)))}.`;
    if (secs.length) about += ` It is part of Te Araroa (${list(secs.map((s) => `<a href="${taUrl(s)}">${esc(s.name)}</a>`))}).`;
    const desc = `${w.name}: ${[w.distance, w.time, w.elev && `${metresText(w.climb)} climb`, level].filter(Boolean).join(', ')}${w.region ? `, ${w.region}` : ''}. Map in 3D, huts along the way and the elevation profile.`;
    const doc = `https://www.doc.govt.nz/link/${w.guid.replace(/-/g, '')}.aspx`;
    const hutLines = w.elev ? w.huts.map((h) => { const where = hutOnWalk(h, w), ht = hutHeight(h); return where ? `<li><a href="${hutUrl(h)}">${esc(h.name)}</a>: ${where}${ht != null ? `; the hut is at ${metresText(ht)}` : ''}.</li>` : ''; }).filter(Boolean) : [];
    const article = `<h3>About ${esc(the(w.name))}</h3><p>${about}</p>
${w.elev ? `<h3>The route</h3><p>${w.elev.text}</p>${hutLines.length ? `<ul class="route-huts">${hutLines.join('')}</ul>` : ''}<p class="fine">Distances and heights measured along the track as mapped, on LINZ's elevation model.</p>` : ''}
${w.huts.length ? `<h3>Huts on ${esc(the(w.name))}</h3>${linkList(w.huts.map((h) => `<li><a href="${hutUrl(h)}">${esc(h.name)}</a>${h.bookable ? ' <span class="muted">bookable</span>' : ''}</li>`))}` : ''}
${secs.length ? `<h3>On Te Araroa</h3>${linkList(secs.map((s) => `<li><a href="${taUrl(s)}">Section ${s.n}: ${esc(s.name)}</a></li>`))}` : ''}
${near.length ? `<h3>Walks nearby</h3>${linkList(near.map(([v, d]) => `<li><a href="${walkUrl(v)}">${esc(v.name)}</a> <span class="muted">${km(d)} away</span></li>`))}` : ''}
${hutsNear.length ? `<h3>Huts nearby</h3>${linkList(hutsNear.map(([h, d]) => `<li><a href="${hutUrl(h)}">${esc(h.name)}</a> <span class="muted">${km(d)} away</span></li>`))}` : ''}
<p class="fine">Walk details from DOC (CC BY 4.0). <a href="${doc}" rel="noopener">DOC's page for this walk ↗</a></p>`;
    out.push({ rel: `walks/${w.slug}/index.html`, html: mapPage({
      path: walkUrl(w), title: `${w.name} – 3D map and elevation profile`, description: desc, h1: w.name, image: w.image,
      open: `w=${w.guid}`, view: viewOf(w.lines, w.point, 12.5), panel: 'walk', article,
      fetches: [`/data/{{dataVersion}}/walks/${w.guid}.json`, '/data/{{dataVersion}}/walks.json', walkQuery(w.guid), walkLineQuery(w.guid)],
      crumbs: [['Razorback Maps', '/'], ...regionCrumb(w.region), [w.name, walkUrl(w)]],
      sub: ['DOC walk', w.region].filter(Boolean).join(' · '),
      summary: facts([['Distance', esc(w.distance)], ['Time', esc(w.time)], ['Grade', esc(level)], ['Climb', w.elev ? metresText(w.climb) : ''], ['Highest point', w.elev ? metresText(w.high) : ''], ['Huts', w.huts.length ? String(w.huts.length) : ''], ['Dogs', esc(w.dogs)]], ' place-summary'),
      jsonld: { '@context': 'https://schema.org', '@graph': [
        { '@type': 'TouristAttraction', name: w.name, url: `${D}${walkUrl(w)}`, description: strip(about), ...(w.point ? { geo: { '@type': 'GeoCoordinates', latitude: w.point[1], longitude: w.point[0] } } : {}), ...(w.image ? { image: w.image } : {}), isAccessibleForFree: true, touristType: 'Trampers' },
        crumbList([['Razorback Maps', `${D}/`], ...regionCrumb(w.region).map(([n, u]) => [n, `${D}${u}`]), [w.name, `${D}${walkUrl(w)}`]])] } }) });
  }

  // ---- Hut pages ----
  for (const h of huts) {
    const near = huts.filter((v) => v !== h).map((v) => [v, metres(h.point, v.point)]).filter(([, d]) => d < 20000).sort((a, b) => a[1] - b[1]).slice(0, 6);
    // Walks near the hut that do not go to it (by distance from their line, or their start).
    const walksNear = walks.filter((w) => !h.walks.includes(w) && w.box && inBox(h.point, w.box)).map((w) => [w, w.lines.length ? toLines(h.point, w.lines) : metres(h.point, w.point)]).filter(([, d]) => d < 10000).sort((a, b) => a[1] - b[1]).slice(0, 6);
    const where = [h.place, h.region].filter(Boolean).filter((v, i, a) => a.indexOf(v) === i).join(', ');
    let about = `${esc(h.name)} is a DOC hut${where ? ` in ${esc(where)}` : ''}${h.bookable ? ' and must be booked' : ''}.`;
    if (h.walks.length) about += ` It is on ${list(h.walks.map((w) => `<a href="${walkUrl(w)}">${esc(the(w.name))}</a>`))}.`;
    const height = hutHeight(h);
    if (height != null) about += ` It sits at about ${metresText(height)} above sea level.`;
    if (h.ta) about += ` Te Araroa passes it at km ${Math.round(h.ta.km)}, in <a href="${taUrl(h.ta.section)}">${esc(h.ta.section.name)}</a>.`;
    const desc = `${h.name}${where ? `, ${where}` : ''}: ${h.bookable ? 'bookable DOC hut' : 'DOC hut'}${h.walks.length ? ` on ${the(h.walks[0].name)}` : ''}. Location, facilities, walks to it and huts nearby, in 3D.`;
    const article = `<h3>About ${esc(h.name)}</h3><p>${about}</p>
${facts([['Booking', h.bookable ? 'Bookable – book with DOC' : 'Not bookable (first come, first served)'], ['Facilities', esc(h.facilities)], ['Height', height != null ? `${metresText(height)} above sea level` : ''], ['Location', `${h.point[1].toFixed(5)}, ${h.point[0].toFixed(5)}`]])}
${h.walks.length ? `<h3>Walks to the hut</h3>${linkList(h.walks.map((w) => { const where = hutOnWalk(h, w); return `<li><a href="${walkUrl(w)}">${esc(w.name)}</a>${where ? `: the hut is ${where}.` : ''}${w.time ? ` <span class="muted">${esc(w.time)}</span>` : ''}</li>`; }))}` : ''}
${near.length ? `<h3>Huts nearby</h3>${linkList(near.map(([v, d]) => `<li><a href="${hutUrl(v)}">${esc(v.name)}</a> <span class="muted">${km(d)} away</span></li>`))}` : ''}
${walksNear.length ? `<h3>Walks nearby</h3>${linkList(walksNear.map(([w, d]) => `<li><a href="${walkUrl(w)}">${esc(w.name)}</a> <span class="muted">${km(d)} away</span></li>`))}` : ''}
<p class="fine">Hut details from DOC (CC BY 4.0).${h.link ? ` <a href="${esc(h.link)}" rel="noopener">DOC's page for this hut, with bookings and alerts ↗</a> ·` : ''}</p>`;
    out.push({ rel: `huts/${h.slug}/index.html`, html: mapPage({
      path: hutUrl(h), title: `${h.name}${h.region ? `, ${h.region}` : ''} – hut, map and walks | Razorback Maps`, description: desc, h1: h.name, image: (h.thumb || '').replace('/thumbs/large/', '/thumbs/hero/'), // 1066×600, not 220×140
      open: `h=${h.point[1]},${h.point[0]},${encodeURIComponent(h.name)}`, view: viewOf(null, h.point, 13.5), panel: 'hut', article,
      crumbs: [['Razorback Maps', '/'], ...regionCrumb(h.region), [h.name, hutUrl(h)]],
      sub: [h.bookable ? 'Bookable DOC hut' : 'DOC hut', where].filter(Boolean).join(' · '),
      jsonld: { '@context': 'https://schema.org', '@graph': [
        { '@type': 'Place', name: h.name, url: `${D}${hutUrl(h)}`, description: strip(about), geo: { '@type': 'GeoCoordinates', latitude: h.point[1], longitude: h.point[0] }, ...(h.thumb ? { image: h.thumb } : {}) },
        crumbList([['Razorback Maps', `${D}/`], ...regionCrumb(h.region).map(([n, u]) => [n, `${D}${u}`]), [h.name, `${D}${hutUrl(h)}`]])] } }) });
  }

  // ---- Te Araroa section pages ----
  const main = sections.filter((s) => !s.alternative).sort((a, b) => a.from - b.from);
  for (const s of sections) {
    const notes = taNotes[s.slug] || {};
    const i = main.indexOf(s), prev = i > 0 ? main[i - 1] : null, next = i >= 0 && i < main.length - 1 ? main[i + 1] : null;
    const places = (ta.places || []).filter((p) => p.section === s.slug).sort((a, b) => a.km - b.km);
    const stops = (ta.resupply || []).filter((r) => r.km >= s.from - 0.5 && r.km <= s.to + 0.5 && !s.alternative);
    const dws = walks.filter((w) => walkSections.get(w.guid)?.has(s.slug));
    const intro = strip(notes.intro).replace(/^Te Araroa section:\s*/i, '');
    const island = s.island === 'NI' ? 'North Island' : s.island === 'SI' ? 'South Island' : '';
    let about = `${s.alternative ? 'An alternative to the main trail: ' : `Section ${s.n} of Te Araroa, `}${esc(s.name)} is ${s.length ? `${s.length} km` : 'a stretch'} in ${esc(s.region || island)}${s.time ? `, taking ${esc(s.time)}` : ''}.`;
    if (!s.alternative && s.from != null) about += ` Southbound it runs from km ${Math.round(s.from)} to km ${Math.round(s.to)} of the ${Math.round(ta.total)} km trail.`;
    const hutLink = (p) => { const h = huts.find((x) => x.name.toLowerCase() === p.name.toLowerCase() && metres(x.point, p.point) < 1000); return h ? `<a href="${hutUrl(h)}">${esc(p.name)}</a>` : esc(p.name); };
    const desc = `Te Araroa ${s.alternative ? 'alternative' : `section ${s.n}`}: ${s.name}, ${s.length} km${s.region ? `, ${s.region}` : ''}. Map in 3D, huts and campsites with trail km, food stops and the elevation profile.`;
    const lines = taLines.get(s.slug) || [];
    const article = `<h3>About this section</h3><p>${about}</p>
${places.length ? `<h3>Huts and places to stay</h3>${linkList(places.map((p) => { const type = p.type && !p.name.toLowerCase().includes(p.type.toLowerCase()) ? p.type : ''; return `<li>${hutLink(p)} <span class="muted">${[esc(type), p.km != null ? `km ${Math.round(p.km)}` : ''].filter(Boolean).join(' · ')}</span></li>`; }))}` : ''}
${dws.length ? `<h3>DOC walks on this section</h3>${linkList(dws.map((w) => `<li><a href="${walkUrl(w)}">${esc(w.name)}</a></li>`))}` : ''}
${prev || next ? `<nav class="prev-next">${prev ? `<a href="${taUrl(prev)}">← ${esc(prev.name)}</a>` : '<span></span>'}${next ? `<a href="${taUrl(next)}">${esc(next.name)} →</a>` : ''}</nav>` : ''}
<p class="fine">Section notes from the Te Araroa Trust (CC BY 4.0).</p>`;
    out.push({ rel: `te-araroa/${s.slug}/index.html`, html: mapPage({
      path: taUrl(s), title: `Te Araroa: ${s.name} – 3D map and elevation profile`, description: desc, h1: `Te Araroa: ${s.name}`,
      open: `ta=${s.slug}`, view: viewOf(lines, null), panel: 'te-araroa', panelTitle: s.name, article,
      crumbs: [['Razorback Maps', '/'], ['Te Araroa', TA_URL], [s.name, taUrl(s)]],
      sub: s.alternative ? `Te Araroa alternative · ${s.region || island}` : `Te Araroa section ${s.n} · ${s.region || island}`,
      summary: facts([['Distance', s.length ? `${s.length} km` : ''], ['Time', esc(s.time)], ['Trail km', !s.alternative && s.from != null ? `${Math.round(s.from)}–${Math.round(s.to)}` : '']], ' place-summary'),
      jsonld: { '@context': 'https://schema.org', '@graph': [
        { '@type': 'TouristAttraction', name: `Te Araroa: ${s.name}`, url: `${D}${taUrl(s)}`, description: strip(about), isAccessibleForFree: true, touristType: 'Trampers' },
        crumbList([['Razorback Maps', `${D}/`], ['Te Araroa', `${D}${TA_URL}`], [s.name, `${D}${taUrl(s)}`]])] } }) });
  }

  // ---- Te Araroa: the whole trail ----
  if (ta && main.length) {
    const alternatives = sections.filter((s) => s.alternative).sort((a, b) => a.name.localeCompare(b.name));
    const sectionItem = (s) => `<li><a href="${taUrl(s)}">${s.alternative ? '' : `${s.n}. `}${esc(s.name)}</a> <span class="muted">${[s.length ? `${s.length} km` : '', esc(s.region)].filter(Boolean).join(' · ')}</span></li>`;
    const about = `Te Araroa is New Zealand’s ${Math.round(ta.total)} km long trail from Cape Reinga to Bluff, in ${main.length} sections. Each section opens on the 3D map with its huts and campsites by trail km, food stops and the elevation profile.`;
    const all = [];
    for (const s of main) for (const l of taLines.get(s.slug) || []) all.push(l);
    const north = main.filter((s) => s.island === 'NI'), south = main.filter((s) => s.island === 'SI'), other = main.filter((s) => s.island !== 'NI' && s.island !== 'SI');
    const article = `<h3>About the trail</h3><p>${esc(about)}</p>
${north.length ? `<h3>North Island</h3>${linkList(north.map(sectionItem))}` : ''}
${south.length ? `<h3>South Island</h3>${linkList(south.map(sectionItem))}` : ''}
${other.length ? `<h3>Sections</h3>${linkList(other.map(sectionItem))}` : ''}
${alternatives.length ? `<h3>Alternatives</h3>${linkList(alternatives.map(sectionItem))}` : ''}
<p class="fine">Trail data from the Te Araroa Trust (CC BY 4.0).</p>`;
    out.push({ rel: 'te-araroa/index.html', html: mapPage({
      path: TA_URL, title: 'Te Araroa map – every section in 3D, with huts and food | Razorback Maps',
      description: `Te Araroa on a 3D topo map: all ${main.length} sections of the ${Math.round(ta.total)} km trail from Cape Reinga to Bluff, with huts, campsites, food stops and elevation profiles.`,
      h1: 'Te Araroa', open: 'ta=trail', view: viewOf(all.length ? all : null, [173, -41], 5), panel: 'te-araroa', panelTitle: 'Te Araroa', article,
      crumbs: [['Razorback Maps', '/'], ['Te Araroa', TA_URL]],
      sub: 'Cape Reinga to Bluff',
      summary: facts([['Length', `${Math.round(ta.total)} km`], ['Sections', String(main.length)]], ' place-summary'),
      jsonld: { '@context': 'https://schema.org', '@graph': [
        { '@type': 'TouristAttraction', name: 'Te Araroa', url: `${D}${TA_URL}`, description: about, isAccessibleForFree: true, touristType: 'Trampers' },
        crumbList([['Razorback Maps', `${D}/`], ['Te Araroa', `${D}${TA_URL}`]])] } }) });
  }

  // ---- Regions ----
  for (const r of [...regions.values()].sort((a, b) => a.name.localeCompare(b.name))) {
    const rw = [...r.walks].sort((a, b) => a.name.localeCompare(b.name)), rh = [...r.huts].sort((a, b) => a.name.localeCompare(b.name));
    const counted = (n, one, many) => `${n} ${n === 1 ? one : many}`;
    const about = `${r.name} on the 3D topo map: ${[rw.length ? counted(rw.length, 'DOC walk', 'DOC walks') : '', rh.length ? counted(rh.length, 'DOC hut', 'DOC huts') : ''].filter(Boolean).join(' and ')}. Each opens on the map with its distance, climb, elevation profile and the huts along the way.`;
    const pts = [...rh.map((h) => h.point), ...rw.map((w) => w.point).filter(Boolean)];
    const article = `<h3>About ${esc(r.name)}</h3><p>${esc(about)}</p>
${rw.length ? `<h3>Walks in ${esc(r.name)}</h3>${linkList(rw.map((w) => `<li><a href="${walkUrl(w)}">${esc(w.name)}</a>${[w.distance, w.time].filter(Boolean).length ? ` <span class="muted">${esc([w.distance, w.time].filter(Boolean).join(' · '))}</span>` : ''}</li>`))}` : ''}
${rh.length ? `<h3>Huts in ${esc(r.name)}</h3>${linkList(rh.map((h) => `<li><a href="${hutUrl(h)}">${esc(h.name)}</a>${h.bookable ? ' <span class="muted">bookable</span>' : ''}</li>`))}` : ''}
<p class="fine">Walk and hut details from DOC (CC BY 4.0).</p>`;
    out.push({ rel: `regions/${r.slug}/index.html`, html: mapPage({
      path: regionUrl(r), title: `${r.name} – tramping tracks and huts map | Razorback Maps`,
      description: `${r.name}: ${[rw.length ? counted(rw.length, 'DOC walk', 'DOC walks') : '', rh.length ? counted(rh.length, 'hut', 'huts') : ''].filter(Boolean).join(' and ')} on a 3D topo map, with distances, elevation profiles and the huts along each track.`,
      // The map frames the region beside its panel once open (its box in the link).
      h1: r.name, open: `rg=${r.slug}${pts.length ? `/${bbox([pts]).map((v) => v.toFixed(3)).join(',')}` : ''}`, view: viewOf(pts.length ? [pts] : null, pts[0] || [173, -41], 8), panel: 'region', panelTitle: r.name, article,
      crumbs: [['Razorback Maps', '/'], [r.name, regionUrl(r)]],
      sub: 'DOC region',
      summary: facts([['Walks', rw.length ? String(rw.length) : ''], ['Huts', rh.length ? String(rh.length) : '']], ' place-summary'),
      jsonld: { '@context': 'https://schema.org', '@graph': [
        { '@type': 'Place', name: r.name, url: `${D}${regionUrl(r)}`, description: about, containedInPlace: { '@type': 'Country', name: 'New Zealand' } },
        crumbList([['Razorback Maps', `${D}/`], [r.name, `${D}${regionUrl(r)}`]])] } }) });
  }

  // Links to other places in a place's text open them in the map already running
  // (js/map/main.js follows data-map); the href is the place's own page.
  const mapOf = new Map();
  for (const w of walks) mapOf.set(walkUrl(w), `/#w=${w.guid}`);
  for (const h of huts) mapOf.set(hutUrl(h), `/#h=${h.point[1]},${h.point[0]},${encodeURIComponent(h.name)}`);
  for (const s of sections) mapOf.set(taUrl(s), `/#ta=${s.slug}`);
  mapOf.set(TA_URL, '/#ta=trail');
  // (A region's page has no panel of its own in the map: its links load its page.)
  for (const o of out) o.html = o.html.replace(/<a href="(\/(?:walks|huts|te-araroa)\/(?:[^"\/]+\/)?)"/g, (m, url) => (mapOf.has(url) ? `<a href="${url}" data-map="${esc(mapOf.get(url))}"` : m))
;
  return out;
}
