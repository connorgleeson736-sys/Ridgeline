import test from 'node:test';
import assert from 'node:assert/strict';

// The site's Worker (worker/site.js, production via R2) answers a malformed address with
// 400 instead of throwing, and still serves pages.
globalThis.caches ??= { default: { match: async () => undefined, put: async () => {} } };
// Filled in by tools/deploy-test.mjs from dist/_headers and dist/_redirects.
globalThis.__HEADERS__ = '/*\n  X-Content-Type-Options: nosniff\n';
globalThis.__REDIRECTS__ = '';
const { default: site } = await import('../worker/site.js');
const page = (body) => ({ body, httpEtag: '"e"', writeHttpMetadata: (h) => h.set('Content-Type', 'text/html') });
const env = { SITE: { get: async (key) => (key === 'index.html' ? page('home') : null), head: async () => null } };

test('a malformed %-escape is a bad request, not an error', async () => {
  const r = await site.fetch(new Request('https://razorbackmaps.co.nz/%E0%A4%A'), env);
  assert.equal(r.status, 400);
});
test('pages are still served', async () => {
  const r = await site.fetch(new Request('https://razorbackmaps.co.nz/'), env);
  assert.equal(r.status, 200);
  assert.equal(await r.text(), 'home');
});
test('Name that Skyline’s pictures are kept for good; a missing one is not found', async () => {
  const has = { SITE: { get: async (key) => (key === 'sky/v1/1750000-390000/3-1.webp' ? page('picture') : null), head: async () => null } };
  const r = await site.fetch(new Request('https://razorbackmaps.co.nz/sky/v1/1750000-390000/3-1.webp'), has);
  assert.equal(r.status, 200); assert.equal(r.headers.get('Content-Type'), 'image/webp'); assert.match(r.headers.get('Cache-Control'), /immutable/);
  assert.equal((await site.fetch(new Request('https://razorbackmaps.co.nz/sky/v1/1-1/3-1.webp'), has)).status, 404);
});
