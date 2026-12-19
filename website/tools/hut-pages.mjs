// Compiles every DOC hut page's summary (its lead paragraph: DOC's hut data has no
// introduction, and browsers cannot read doc.govt.nz) into data/hut-pages.json,
// keyed by the hut's DOC link id (the 32 hex digits of its staticLink). Uses the
// huts in data/seo-data.json.gz (tools/seo-data.mjs). DOC content is CC BY 4.0.
// Run now and then, after tools/seo-data.mjs:
//   NODE_USE_ENV_PROXY=1 node tools/hut-pages.mjs   (FRESH=1 to refetch all)
import { writeFileSync, readFileSync, existsSync } from 'node:fs';
import { gunzipSync } from 'node:zlib';
import { overview } from '../src/js/core/docpages.js';

const seoFile = new URL('../data/seo-data.json.gz', import.meta.url), outFile = new URL('../data/hut-pages.json', import.meta.url);
const linkId = (link) => /\/link\/([0-9a-fA-F]{32})\./.exec(link || '')?.[1]?.toLowerCase();
const huts = JSON.parse(gunzipSync(readFileSync(seoFile))).huts;
const pages = !process.env.FRESH && existsSync(outFile) ? JSON.parse(readFileSync(outFile, 'utf8')) : {};
const links = [...new Map(huts.map((h) => [linkId(h.link), h.link]).filter(([id]) => id)).entries()];
const todo = links.filter(([id]) => !(id in pages));
const save = () => writeFileSync(outFile, JSON.stringify(Object.fromEntries(Object.entries(pages).sort(([a], [b]) => a.localeCompare(b)))) + '\n');
let done = 0, failed = 0;
const queue = todo.slice();
await Promise.all(Array.from({ length: 4 }, async () => {
  while (queue.length) {
    const [id, link] = queue.shift();
    let ok = false;
    for (let attempt = 0; attempt < 3 && !ok; attempt++) {
      try {
        const r = await fetch(link, { headers: { 'User-Agent': 'RazorbackMapsBuild/1.0' } });
        if (r.status === 404) { ok = true; break; }
        if (!r.ok) throw new Error(r.status);
        const o = overview(await r.text());
        // og:description repeats the page title or a site blurb when a page has no lead.
        pages[id] = o.intro && o.intro !== o.title ? o.intro : '';
        ok = true;
      } catch { await new Promise((s) => setTimeout(s, 1500 * (attempt + 1))); }
    }
    if (!ok) failed++;
    if (++done % 100 === 0) { console.log(done, '/', todo.length); save(); }
  }
}));
save();
console.log(JSON.stringify({ huts: links.length, pages: Object.keys(pages).length, withSummary: Object.values(pages).filter(Boolean).length, failed }));
