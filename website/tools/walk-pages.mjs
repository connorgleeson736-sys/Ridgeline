// Compiles every DOC walk's page (browsers cannot read doc.govt.nz: no CORS)
// into data/walk-pages.json.gz: summary, introduction and sections, keyed by
// the walk's line id. Also writes data/walk-facts.json (distance, time,
// difficulty, dogs). DOC content is CC BY 4.0; the site credits DOC.
// Run now and then: node tools/walk-pages.mjs   (FRESH=1 to refetch all)
import { writeFileSync, readFileSync, existsSync } from 'node:fs';
import { gzipSync, gunzipSync } from 'node:zlib';
import { overview, parse } from '../src/js/core/docpages.js';
const LIST = 'https://services1.arcgis.com/3JjYDyG3oajxU6HO/ArcGIS/rest/services/DOC_Walking_Experiences/FeatureServer/0/query?where=1%3D1&outFields=name%2CwalkingAndTrampingWebPage&returnGeometry=false&f=json';
// DOC's walk lines: some (the Great Walks among them: the Milford, Kepler, Routeburn…)
// have a page but no entry in the walks list above, so their names come from their pages.
const LINES = 'https://services1.arcgis.com/3JjYDyG3oajxU6HO/ArcGIS/rest/services/DOC_WebsiteWalkingandTrampingLns_DTO/FeatureServer/0/query?where=1%3D1&outFields=EPISERVERGUID&returnGeometry=false&f=json&resultRecordCount=2000&resultOffset=';
const pagesFile = new URL('../data/walk-pages.json.gz', import.meta.url), factsFile = new URL('../data/walk-facts.json', import.meta.url);
const guidOf = (link) => { const h = /\/link\/([0-9a-fA-F]{32})\./.exec(link || '')?.[1]?.toLowerCase(); return h && `${h.slice(0, 8)}-${h.slice(8, 12)}-${h.slice(12, 16)}-${h.slice(16, 20)}-${h.slice(20)}`; };
const pages = !process.env.FRESH && existsSync(pagesFile) ? JSON.parse(gunzipSync(readFileSync(pagesFile))) : {};
const list = (await (await fetch(LIST)).json()).features.map((f) => f.attributes);
const listed = new Set(list.map((a) => guidOf(a.walkingAndTrampingWebPage)).filter(Boolean));
const lineGuids = new Set();
for (let offset = 0; ; ) {
  const j = await (await fetch(LINES + offset)).json(), rows = j.features || [];
  for (const f of rows) { const g = String(f.attributes.EPISERVERGUID || '').toLowerCase(); if (/^[0-9a-f-]{36}$/.test(g)) lineGuids.add(g); }
  if (!j.exceededTransferLimit && rows.length < 2000) break;
  offset += rows.length;
}
const unlisted = [...lineGuids].filter((g) => !listed.has(g)).map((g) => ({ walkingAndTrampingWebPage: `https://www.doc.govt.nz/link/${g.replace(/-/g, '')}.aspx` }));
const todo = [...list, ...unlisted].filter((a) => guidOf(a.walkingAndTrampingWebPage) && !pages[guidOf(a.walkingAndTrampingWebPage)]);
const save = () => {
  writeFileSync(pagesFile, gzipSync(JSON.stringify(pages), { level: 9 }));
  // [distance, time, level, dogs, name]: the name only for walks DOC's walks list lacks.
  writeFileSync(factsFile, JSON.stringify(Object.fromEntries(Object.entries(pages).map(([g, p]) => [g, listed.has(g) ? [p.o.distance, p.o.time, p.o.level, p.o.dogs] : [p.o.distance, p.o.time, p.o.level, p.o.dogs, p.o.title || '']]))));
};
let done = 0, failed = 0;
const queue = todo.slice();
await Promise.all(Array.from({ length: 4 }, async () => {
  while (queue.length) {
    const a = queue.shift(), guid = guidOf(a.walkingAndTrampingWebPage);
    let ok = false;
    for (let attempt = 0; attempt < 3 && !ok; attempt++) {
      try {
        const r = await fetch(a.walkingAndTrampingWebPage, { headers: { 'User-Agent': 'RazorbackMapsBuild/1.0' } });
        if (!r.ok) throw new Error(r.status);
        const html = await r.text();
        pages[guid] = { o: overview(html), s: parse(html) };
        ok = true;
      } catch { await new Promise((s) => setTimeout(s, 1500 * (attempt + 1))); }
    }
    if (!ok) failed++;
    if (++done % 100 === 0) { console.log(done, '/', todo.length); save(); }
  }
}));
save();
console.log(JSON.stringify({ walks: list.length, unlisted: unlisted.length, pages: Object.keys(pages).length, failed }));
