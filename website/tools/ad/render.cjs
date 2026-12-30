// Renders one shot of the ad from the live web map, a fully loaded frame at a time.
//   node render.cjs <shot> <outRoot> [--check] [--dsf N] [--from i] [--to j]
// Writes <outRoot>/<shot>/NNNN.jpg and meta.json (per frame: sheet rect, touches, points).
const fs = require('fs');
const path = require('path');
const L = require('./lib.cjs');

const PHONE = [390, 844];
const TALL = [540, 960];
const WIDE = [960, 540];
const MUELLER_WALK = '7d8f8b98-f8a9-468e-bf9b-871859ce8828';

// Each shot: vp, settings, view (start hash), frames, cam(u) path, pad (fixed bottom
// padding, css px), events {frame: [actions]}, track (points projected every frame).
const hook = (vp) => ({
  vp, frames: 150, pad: 0,
  settings: { names: false, peaks: false, tracks: false, huts: false },
  cam: L.path([[170.1140, -43.6350, 13.55, 14, 74], [170.1180, -43.6290, 13.58, 16.5, 75], [170.1220, -43.6230, 13.62, 19, 75.5]], 0.0),
});
const teAraroa = (vp) => ({
  vp, frames: 110, pad: 0,
  settings: { teAraroa: true, tracks: false, huts: false, peaks: false, names: false },
  cam: L.path([[170.60, -43.55, 6.85, 208, 50], [170.30, -43.95, 6.95, 206, 51], [170.00, -44.35, 7.05, 204, 52]], 0.0),
  warm: 6000,
});
const SHOTS = {
  'hook': hook(TALL),
  'hook-wide': hook(WIDE),
  'te-araroa': teAraroa(TALL),
  'te-araroa-wide': teAraroa(WIDE),
  // Up the Mueller Hut Route; the walk's sheet opens part way (opened in a second pass: walk-b).
  'walk-a': { vp: PHONE, frames: 50, pad: 260, cam: L.path([[170.0790, -43.7200, 13.30, 284, 60], [170.0700, -43.7175, 13.55, 276, 63]], 0.0), span: [0, 160] },
  'walk-b': { vp: PHONE, frames: 160, pad: 260, cam: L.path([[170.0790, -43.7200, 13.30, 284, 60], [170.0700, -43.7175, 13.55, 276, 63]], 0.0), span: [0, 160],
    events: { 0: [['walk', MUELLER_WALK]] } },
  // Plan a route with taps: White Horse Hill to Mueller Hut, then Done (the profile).
  'route': { vp: PHONE, frames: 165, pad: 120,
    cam: L.path([[170.0795, -43.7177, 13.51, 261, 56.5]], 0.0),
    events: {
      0: [['plan']],
      14: [['tap', [170.0937, -43.7187]]],
      42: [['tap', [170.0835, -43.7110]]],
      70: [['tap', [170.07433, -43.71353]]],
      98: [['tap', [170.0646, -43.72111]]],
      124: [['button', 'Done']],
    } },
  // NZ Topo and aerial, the same slow flight (Topo is 2D on the web, so both are).
  'topo-aerial': { vp: PHONE, frames: 110, pad: 0, settings: { base: 'aerial', threeD: false },
    cam: L.path([[170.1050, -43.6950, 12.70, 10, 0], [170.0950, -43.7050, 12.95, 2, 0]], 0.0) },
  'topo-topo': { vp: PHONE, frames: 110, pad: 0, settings: { base: 'topo', threeD: false },
    cam: L.path([[170.1050, -43.6950, 12.70, 10, 0], [170.0950, -43.7050, 12.95, 2, 0]], 0.0) },
  // Press and hold Mt Ollivier: its grid reference and height; then a waypoint there.
  'hold': { vp: PHONE, frames: 150, pad: 0,
    cam: L.path([[170.0720, -43.7225, 13.70, 250, 58]], 0.0),
    track: [[170.06453, -43.72553]],
    events: {
      40: [['hold', [170.06453, -43.72553]]],
      84: [['button', 'Add waypoint'], ['fill', 'Name', 'Mt Ollivier']],
      112: [['button', 'Save']],
    } },
};

async function project(page, p) { return page.evaluate((p) => { const q = window.bushlineMap.project(p); return [q.x, q.y]; }, p); }
async function setCam(page, c, pad) {
  await page.evaluate(([c, pad]) => window.bushlineMap.jumpTo({ center: [c[0], c[1]], zoom: c[2], bearing: c[3], pitch: c[4], padding: { top: 0, left: 0, right: 0, bottom: pad } }), [c, pad]);
}

async function act(page, ctx, [kind, a, b], touches, f) {
  if (kind === 'walk') { await page.evaluate((g) => window.bushlinePromo.walk(g), a); await page.waitForTimeout(7000); }
  if (kind === 'plan') {
    await page.evaluate(() => document.getElementById('launcher').click()); await page.waitForTimeout(1200);
    await page.getByRole('button', { name: 'Plan a route' }).first().click(); await page.waitForTimeout(1500);
  }
  if (kind === 'tap') {
    const [x, y] = await project(page, a); touches.push({ frame: f, x, y, kind: 'tap' });
    await page.touchscreen.tap(x, y); await page.waitForTimeout(2500);
  }
  if (kind === 'hold') {
    const [x, y] = await project(page, a); touches.push({ frame: f, x, y, kind: 'hold' });
    const cdp = await ctx.newCDPSession(page);
    await cdp.send('Input.dispatchTouchEvent', { type: 'touchStart', touchPoints: [{ x, y }] });
    await page.waitForTimeout(1200);
    await cdp.send('Input.dispatchTouchEvent', { type: 'touchEnd', touchPoints: [] });
    await page.waitForTimeout(2500);
  }
  if (kind === 'button') {
    const btn = page.getByRole('button', { name: a, exact: true }).first();
    const box = await btn.boundingBox(); if (!box) throw new Error(`no button ${a}`);
    const vp = page.viewportSize();
    if (box.y < 0 || box.y + box.height > vp.height) {
      // Below the fold of a compact sheet: scrolled to and pressed, as a person would.
      await btn.click(); await page.waitForTimeout(2200);
    } else {
      touches.push({ frame: f, x: box.x + box.width / 2, y: box.y + box.height / 2, kind: 'tap', label: a });
      await page.touchscreen.tap(box.x + box.width / 2, box.y + box.height / 2); await page.waitForTimeout(2200);
    }
  }
  if (kind === 'fill') { await page.getByPlaceholder(a).first().fill(b); await page.waitForTimeout(300); }
}

(async () => {
  const [name, outRoot] = process.argv.slice(2);
  const arg = (k, d) => { const i = process.argv.indexOf(k); return i > 0 ? process.argv[i + 1] : d; };
  const check = process.argv.includes('--check');
  const shot = SHOTS[name]; if (!shot) throw new Error(`no shot ${name}`);
  const dsf = +arg('--dsf', 2);
  const out = path.join(outRoot, name); fs.mkdirSync(out, { recursive: true });
  const N = shot.frames; const from = +arg('--from', 0); const to = +arg('--to', N - 1);
  const span = shot.span || [0, N];
  const camAt = (f) => shot.cam((f - span[0]) / (span[1] - 1 - span[0]));
  const browser = await L.launch();
  const c0 = camAt(0);
  const { ctx, page, stats } = await L.openMap(browser, { vp: shot.vp, dsf: check ? 1 : dsf, settings: shot.settings || {}, view: `${c0[2]}/${c0[1]}/${c0[0]}/${c0[3]}/${c0[4]}` });
  await page.addStyleTag({ content: '*{caret-color:transparent !important} .toast,#toast{display:none !important}' });
  if (shot.warm) await page.waitForTimeout(shot.warm);
  if (check) {
    // Screen speed of the ground at the view's centre and lower third (px per frame at 1080 wide).
    let prev = null; const scale = 1080 / shot.vp[0]; let max = 0, sum = 0;
    for (let f = 0; f < N; f++) {
      await setCam(page, camAt(f), shot.pad || 0);
      const pts = await page.evaluate(([w, h]) => { const m = window.bushlineMap; return [[w / 2, h * 0.5], [w / 2, h * 0.75]].map((p) => m.unproject(p)).map((l) => [l.lng, l.lat]); }, shot.vp);
      if (prev) { const now = await Promise.all(prev.map((p) => project(page, p))); const ref = [[shot.vp[0] / 2, shot.vp[1] * 0.5], [shot.vp[0] / 2, shot.vp[1] * 0.75]];
        const d = Math.max(...now.map((q, i) => Math.hypot(q[0] - ref[i][0], q[1] - ref[i][1]))) * scale; max = Math.max(max, d); sum += d; }
      prev = pts;
    }
    console.log(`${name}: ground speed mean ${(sum / (N - 1)).toFixed(2)} px/frame, max ${max.toFixed(2)} (at 1080 px wide)`);
    await browser.close(); return;
  }
  const metaFile = path.join(out, 'meta.json');
  const meta = fs.existsSync(metaFile) ? JSON.parse(fs.readFileSync(metaFile, 'utf8')) : { vp: shot.vp, dsf, frames: {}, touches: [] };
  const touches = [];
  // Events before the first frame rendered still have to happen (state), in order.
  for (let f = 0; f <= to; f++) {
    const cam = camAt(f);
    await setCam(page, cam, shot.pad || 0);
    for (const a of (shot.events || {})[f] || []) { await act(page, ctx, a, touches, f); await setCam(page, cam, shot.pad || 0); }
    if (f < from) continue;
    const ok = await L.ready(page, 0);
    const info = await page.evaluate((track) => {
      const s = document.getElementById('sheet'); const r = s && !s.hidden && getComputedStyle(s).display !== 'none' && getComputedStyle(s).visibility !== 'hidden' ? s.getBoundingClientRect() : null;
      const chart = document.querySelector('#sheet canvas, #sheet svg.chart, #sheet .chart');
      const cr = chart ? chart.getBoundingClientRect() : null;
      return { sheet: r && r.height > 0 && r.top < innerHeight ? [r.left, r.top, r.width, r.height] : null, chart: cr && cr.height > 20 ? [cr.left, cr.top, cr.width, cr.height] : null,
        points: track.map((p) => { const q = window.bushlineMap.project(p); return [q.x, q.y]; }) };
    }, shot.track || []);
    await page.screenshot({ path: path.join(out, `${String(f).padStart(4, '0')}.jpg`), type: 'jpeg', quality: 95 });
    meta.frames[f] = { ...info, ok, cam };
    if (f % 10 === 0) { meta.touches = [...meta.touches.filter((t) => t.frame < from || t.frame > to), ...touches.filter((t) => t.frame >= from && t.frame <= to)]; fs.writeFileSync(metaFile, JSON.stringify(meta)); console.log(`${name} ${f}/${N - 1}${ok ? '' : ' (not all tiles)'} esri-blocked ${stats.esri}`); }
  }
  meta.touches = [...meta.touches.filter((t) => t.frame < from || t.frame > to), ...touches.filter((t) => t.frame >= from && t.frame <= to)];
  fs.writeFileSync(metaFile, JSON.stringify(meta));
  console.log(`${name} done`);
  await browser.close();
})().catch((e) => { console.error(e); process.exit(1); });
