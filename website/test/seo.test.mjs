// The place pages (lib/seo-pages.mjs): each is the map with its place's text, readable
// without the 3D map, one heading, breadcrumbs, and links that lead to real pages and
// open in the map already running.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { buildSeoPages } from '../lib/seo-pages.mjs';

const here = fileURLToPath(new URL('..', import.meta.url));
const appAssets = fileURLToPath(new URL('../../native-wgpu/android/app/src/main/assets', import.meta.url));
const pages = buildSeoPages({ here, appAssets, domain: 'https://example.nz', mapHtml: readFileSync(new URL('../src/index.html', import.meta.url), 'utf8') });
const byPath = new Map(pages.map((p) => [`/${p.rel.replace(/index\.html$/, '')}`, p.html]));

test('pages for walks, huts, Te Araroa, the trail and regions', () => {
  const count = (prefix) => [...byPath.keys()].filter((k) => k.startsWith(prefix)).length;
  assert.ok(count('/walks/') > 1000 && count('/huts/') > 800 && count('/te-araroa/') > 50 && count('/regions/') >= 15);
  assert.ok(byPath.has('/te-araroa/') && byPath.has('/walks/routeburn-track/') && byPath.has('/regions/fiordland/'));
});

test('one visible heading per page, in its text with breadcrumbs, and a map to open', () => {
  for (const [path, html] of byPath) {
    const headings = html.match(/<h1\b[^>]*>/g) || [];
    assert.equal(headings.length, 1, `${path}: one h1`);
    assert.ok(!/<h1 class="visually-hidden"/.test(html), `${path}: heading not hidden`);
    const text = html.slice(html.indexOf('<article id="place-text"'), html.indexOf('</article>'));
    assert.ok(text.includes('<h1>') && text.includes('class="crumbs"') && text.includes('aria-current="page"'), `${path}: heading and breadcrumbs in the place's text`);
    assert.match(html, /<body class="map-page" data-open="[^"]+" data-view="[^"]*" data-panel="[^"]+"/, `${path}: opens on the map`);
  }
});

test('breadcrumbs match the structured data and lead to pages', () => {
  for (const [path, html] of byPath) {
    const nav = /<nav class="crumbs"[^>]*><ol>(.*?)<\/ol><\/nav>/.exec(html)[1];
    const visible = [...nav.matchAll(/<li[^>]*>(?:<a href="([^"]+)"[^>]*>)?([^<]+)/g)].map((m) => m[2]);
    const ld = JSON.parse(/<script type="application\/ld\+json">(.*?)<\/script>/.exec(html)[1]);
    const crumbs = ld['@graph'].find((g) => g['@type'] === 'BreadcrumbList').itemListElement;
    const decode = (s) => s.replace(/&amp;/g, '&').replace(/&#39;/g, "'").replace(/&quot;/g, '"').replace(/&lt;/g, '<').replace(/&gt;/g, '>');
    assert.deepEqual(visible.map(decode), crumbs.map((c) => c.name), `${path}: same breadcrumbs`);
    assert.equal(crumbs.at(-1).item, `https://example.nz${path}`, `${path}: last crumb is the page`);
    for (const c of crumbs.slice(1, -1)) assert.ok(byPath.has(c.item.replace('https://example.nz', '')), `${path}: crumb ${c.item} is a page`);
  }
});

test('links between places lead to pages, and open in the running map', () => {
  for (const [path, html] of byPath) {
    for (const m of html.matchAll(/<a href="(\/(?:walks|huts|te-araroa|regions)\/[^"]*)"([^>]*)>/g)) {
      assert.ok(byPath.has(m[1]), `${path}: ${m[1]} is a page`);
      // Walks, huts and Te Araroa open in place; a region (no panel in the map) loads its page.
      if (!m[1].startsWith('/regions/')) assert.match(m[2], /data-map="\/#(w=|h=|ta=)/, `${path}: ${m[1]} opens in the map`);
    }
  }
});

test('a page with its own picture names it as its main one, and large previews are allowed', () => {
  let shots = 0;
  for (const [path, html] of byPath) {
    assert.ok(html.includes('<meta name="robots" content="max-image-preview:large">'), `${path}: large previews`);
    const graph = JSON.parse(/<script type="application\/ld\+json">([\s\S]*?)<\/script>/.exec(html)[1])['@graph'];
    const main = graph.find((n) => n['@type'] === 'WebPage');
    const image = /<meta name="twitter:image" content="([^"]+)">/.exec(html)?.[1].replace(/&amp;/g, '&');
    assert.equal(main?.primaryImageOfPage.url, image, `${path}: main picture`);
    if (main) { assert.equal(main.url, `https://example.nz${path}`); shots++; }
  }
  assert.ok(shots > 1300);
});
