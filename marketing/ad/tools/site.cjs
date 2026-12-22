// node tools/site.cjs <out dir>: drives the live website and keeps what it draws around Mt Aspiring: tracks, peaks, and the route it plans from
// four taps, joined to the site's own GPX (website/tools/promo-routes), with the figures it shows after each. Then: python3 tools/site.py <out dir> <data>/geo
const path = require('path'), fs = require('fs'), WEB = path.join(__dirname, '../../../website/tools'), L = require(path.join(WEB, 'ad/lib.cjs')), OUT = process.argv[2], save = (n, o) => fs.writeFileSync(path.join(OUT, `${n}.json`), JSON.stringify(o));
const TAPS = [[168.66013526916504, -44.47712520738314], [168.666315, -44.452056], [168.673289, -44.434209], [168.679597, -44.418088]]; // Aspiring Hut, then on the Upper West Matukituki Track
(async () => {
  const b = await L.launch(), { page } = await L.openMap(b, { vp: [430, 932], dsf: 1, settings: { threeD: false }, view: '12.6/-44.44/168.68/0/0' }), go = (c, zoom) => page.evaluate(([center, zoom]) => window.bushlineMap.jumpTo({ center, zoom, pitch: 0, bearing: 0 }), [c, zoom]);
  const tracks = [], peaks = {}; for (const lat of [-44.52, -44.47, -44.42, -44.37, -44.32]) for (const lng of [168.58, 168.68, 168.78, 168.86]) {
    await go([lng, lat], 12.7); await L.ready(page, 400, 40000);
    const r = await page.evaluate(() => { const m = window.bushlineMap, src = m.getStyle().layers.find((l) => l.source === 'ridgeline-tracks')['source-layer']; return { t: m.querySourceFeatures('ridgeline-tracks', { sourceLayer: src }).map((f) => ({ p: f.properties, g: f.geometry })), k: m.querySourceFeatures('ridgeline-topography', { sourceLayer: 'place_labels' }).filter((f) => f.properties.natural === 'peak').map((f) => [f.properties.label, +f.properties.admin_level || 13, f.geometry.coordinates]) }; });
    tracks.push(...r.t); for (const k of r.k) peaks[k[0]] = k; }
  save('tracks', tracks); save('peaks', Object.values(peaks)); console.log(tracks.length, 'tracks', Object.keys(peaks).length, 'peaks');
  const stats = () => page.evaluate(() => [...document.querySelectorAll('#sheet [data-stat]')].map((e) => e.textContent)), log = [];
  await page.evaluate(() => document.getElementById('launcher').click()); await page.waitForTimeout(900); await page.getByRole('button', { name: 'Plan a route' }).first().click(); await page.waitForTimeout(900);
  for (const p of TAPS) { await go([p[0], p[1] - 0.012], 12.6); const q = await page.evaluate((p) => { const v = window.bushlineMap.project(p); return [v.x, v.y]; }, p); await L.ready(page, 300, 15000); await page.touchscreen.tap(...q); await page.waitForTimeout(2600); log.push(await stats()); }
  const gpx = [...fs.readFileSync(path.join(WEB, 'promo-routes/mt-aspiring-via-bevan-col.gpx'), 'utf8').matchAll(/lat="([-\d.]+)" lon="([-\d.]+)"/g)].map((m) => [+m[2], +m[1]]), r = await page.evaluate(() => JSON.parse(localStorage.getItem('bushline.routes') || '[]')[0]), points = [...r.points, ...gpx];
  await page.evaluate((g) => window.bushlinePromo.route(g), `<?xml version="1.0"?><gpx version="1.1"><trk><name>Mt Aspiring – North West Ridge</name><trkseg>${points.map((p) => `<trkpt lat="${p[1]}" lon="${p[0]}"/>`).join('')}</trkseg></trk></gpx>`); await page.waitForTimeout(6000);
  const full = await stats(); save('route', { tapped: r.waypoints, n0: r.points.length, points, log, full }); console.log(JSON.stringify({ log, full })); await b.close();
})().catch((e) => { console.error(e); process.exit(1); });
