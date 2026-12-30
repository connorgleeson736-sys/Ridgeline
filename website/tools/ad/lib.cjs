// Shared helpers: drive the live Razorback Maps web map (real UI, real LINZ data) in
// headless Chromium, one fully loaded frame at a time.
const { chromium } = require('playwright');

const SITE = process.env.SITE || 'https://razorbackmaps.co.nz';
const BASE_SETTINGS = { base: 'aerial', natural: true, threeD: true, relief: 1, names: true, peaks: true, roads: false, tracks: true, huts: true, contours: false, hunting: false, teAraroa: false };

async function launch() {
  return chromium.launch({ args: ['--use-angle=swiftshader', '--enable-unsafe-swiftshader', '--ignore-gpu-blocklist'] });
}

async function openMap(browser, { vp, dsf = 2, settings = {}, view, promo = true }) {
  const [w, h] = vp;
  const ctx = await browser.newContext({ viewport: { width: w, height: h }, deviceScaleFactor: dsf, isMobile: true, hasTouch: true, locale: 'en-NZ', timezoneId: 'Pacific/Auckland' });
  await ctx.addInitScript((s) => {
    if (sessionStorage.getItem('ad.init')) return; sessionStorage.setItem('ad.init', '1');
    localStorage.clear();
    localStorage.setItem('bushline.settings', JSON.stringify(s));
    // Tips already seen, so none covers the map.
    localStorage.setItem('bushline.tipPress', 'true');
  }, { ...BASE_SETTINGS, ...settings });
  const page = await ctx.newPage();
  const stats = { esri: 0 };
  // Rule 3 of the brief: no Esri imagery anywhere in the footage.
  await page.route(/arcgisonline\.com|World_Imagery/i, (r) => { stats.esri++; r.abort(); });
  page.on('pageerror', (e) => console.error('page error', String(e)));
  await page.goto(`${SITE}/${promo ? '?promo' : ''}#${view}`, { waitUntil: 'load' });
  await ready(page, 1500);
  return { ctx, page, stats };
}

async function ready(page, quiet = 0, limit = 180_000) {
  const start = Date.now(); let since = 0;
  while (Date.now() - start < limit) {
    const done = await page.evaluate(() => { const m = window.bushlineMap; return !!m && m.loaded() && m.areTilesLoaded() && !m.isMoving(); }).catch(() => false);
    if (done) { since ||= Date.now(); if (Date.now() - since >= quiet) return true; } else since = 0;
    await page.waitForTimeout(40);
  }
  return false;
}

// Camera: [lng, lat, zoom, bearing, pitch]; centred above an open sheet, as the app frames it.
async function camera(page, [lng, lat, zoom, bearing, pitch]) {
  await page.evaluate(([lng, lat, zoom, bearing, pitch]) => {
    const sheet = document.getElementById('sheet');
    const top = sheet && !sheet.hidden ? sheet.getBoundingClientRect().top : innerHeight;
    window.bushlineMap.jumpTo({ center: [lng, lat], zoom, bearing, pitch, padding: { top: 0, left: 0, right: 0, bottom: Math.max(0, Math.min(innerHeight * 0.7, innerHeight - top)) } });
  }, [lng, lat, zoom, bearing, pitch]);
}

// ---- Smooth paths: Catmull-Rom through evenly timed keyframes, eased start and finish.
function progress(u, ramp) {
  const t = Math.min(1, Math.max(0, u)); if (!ramp) return t;
  const v = 1 / (1 - ramp);
  if (t < ramp) return v * t * t / (2 * ramp);
  if (t > 1 - ramp) return 1 - v * (1 - t) * (1 - t) / (2 * ramp);
  return v * (t - ramp / 2);
}
const cr = (p0, p1, p2, p3, t) => 0.5 * (2 * p1 + (p2 - p0) * t + (2 * p0 - 5 * p1 + 4 * p2 - p3) * t * t + (3 * p1 - p0 - 3 * p2 + p3) * t * t * t);
const mx = (lng) => (lng + 180) / 360;
const my = (lat) => (1 - Math.asinh(Math.tan(lat * Math.PI / 180)) / Math.PI) / 2;
const lat = (y) => Math.atan(Math.sinh(Math.PI * (1 - 2 * y))) * 180 / Math.PI;
function path(keys, ramp = 0.25) {
  // Bearings unwrapped: each turn the short way.
  const b = [keys[0][3]];
  for (let i = 1; i < keys.length; i++) { const d = ((keys[i][3] - keys[i - 1][3]) % 360 + 540) % 360 - 180; b.push(b[i - 1] + d); }
  const cols = [keys.map((k) => mx(k[0])), keys.map((k) => my(k[1])), keys.map((k) => k[2]), b, keys.map((k) => k[4])];
  const n = keys.length;
  return (u) => {
    if (n === 1) return keys[0].slice();
    const s = progress(u, ramp) * (n - 1); const i = Math.min(n - 2, Math.floor(s)); const f = s - i;
    const v = cols.map((c) => { const p = (k) => (k < 0 ? 2 * c[0] - c[1] : k >= n ? 2 * c[n - 1] - c[n - 2] : c[k]); return cr(p(i - 1), p(i), p(i + 1), p(i + 2), f); });
    return [v[0] * 360 - 180, lat(v[1]), v[2], ((v[3] + 180) % 360 + 360) % 360 - 180, Math.min(85, Math.max(0, v[4]))];
  };
}

module.exports = { SITE, launch, openMap, ready, camera, path, progress };
