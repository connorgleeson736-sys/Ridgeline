// node tools/compare.cjs <geo dir>: plans the two huts above Aspiring Hut on the live website, opens its Compare with both, and keeps the lines and
// what its graph reads at each point, whole and with only the climbs chosen: flight_compare.json [{name, figures, points, total, fork, whole: [[metres, height, grade], ...], climb, drag: [[metres, distance, ascent, descent, highest], ...]}]
const path = require('path'), fs = require('fs'), L = require(path.join(__dirname, '../../../website/tools/ad/lib.cjs')), OUT = process.argv[2];
const HUT = [168.66013526916504, -44.47712520738314], GO = { 'French Ridge Hut': [HUT, [168.673289, -44.434209], [168.69391, -44.428647]], 'Liverpool Hut': [HUT, [168.67183, -44.436139], [168.665285, -44.431206]] };
const num = (s) => +s.replace(/,/g, '').replace('−', '-').match(/-?[\d.]+/)[0], metres = (s) => num(s) * (/km/.test(s) ? 1000 : 1);
/** The readouts as profiles: a pixel of the graph (44 to 12 short of its width) is a distance, up to the longest line's. */
const tidy = (R, all, width, marks, after, fork) => all.map((name, i) => {
  const total = metres(R[name].figures[0]), prof = (M, len, longest) => { const o = []; for (const [x, r] of M) { const d = ((x - 44) / (width - 56)) * longest; if (x < 44 || d > len || !r[i + 1] || /ended/.test(r[i + 1])) continue; const [h, g] = r[i + 1].split(' m '); o.push([Math.round(d), num(h), g]); } if (o.at(-1)[0] < len) o.push([len, o.at(-1)[1], o.at(-1)[2]]); return o; }, longest = Math.max(...all.map((n) => metres(R[n].figures[0])));
  return { name, figures: R[name].figures, points: R[name].points, total, fork, whole: prof(marks, total, longest), climb: prof(after, total - fork, longest - fork), drag: [[fork, 0, 0, 0, prof(marks, total, longest).find((q) => q[0] >= fork)[1]], ...R[name].drag.filter((q, k, a) => !k || q[0] > a[k - 1][0]).map(([d, ...v]) => [d, ...v.map(metres)])] };
});
(async () => {
  const b = await L.launch(), open = () => L.openMap(b, { vp: [430, 932], dsf: 1, settings: { threeD: false }, view: '12.6/-44.44/168.68/0/0' }), R = {};
  await Promise.all(Object.entries(GO).map(async ([name, taps]) => {
    const { page } = await open(); await page.evaluate(() => document.getElementById('launcher').click()); await page.waitForTimeout(900); await page.getByRole('button', { name: 'Plan a route' }).first().click(); await page.waitForTimeout(900);
    for (const p of taps) { await page.evaluate((c) => window.bushlineMap.jumpTo({ center: c, zoom: 13.4, pitch: 0, bearing: 0 }), [p[0], p[1] - 0.007]); await L.ready(page, 300, 15000); const q = await page.evaluate((p) => { const v = window.bushlineMap.project(p); return [v.x, v.y]; }, p); await page.touchscreen.tap(...q); await page.waitForTimeout(2600); }
    R[name] = await page.evaluate(() => ({ figures: [...document.querySelectorAll('#sheet [data-stat]')].map((e) => e.textContent), points: JSON.parse(localStorage.getItem('bushline.routes'))[0].points })); await page.close();
  }));
  const { page } = await open(); await page.evaluate((o) => localStorage.setItem('bushline.compare', JSON.stringify(o)), Object.keys(GO).map((name, i) => ({ id: `c${i}`, name, kind: 'Route', points: R[name].points, a: null, b: null })));
  await page.reload(); await L.ready(page, 1500); await page.evaluate(() => document.getElementById('compare-button').click()); await page.waitForTimeout(4000); await page.locator('.compare-chart').scrollIntoViewIfNeeded();
  const q = await page.locator('.compare-chart').boundingBox(), marks = [], all = Object.keys(GO);
  for (let x = 0; x <= q.width; x++) { await page.mouse.move(q.x + x, q.y + q.height / 2); marks.push([x, await page.evaluate(() => new Promise((r) => requestAnimationFrame(() => r([...document.querySelectorAll('.compare-readout > span')].map((e) => e.textContent)))))]); }
  await page.mouse.move(q.x + q.width * 0.72, q.y + q.height / 2); await page.waitForTimeout(300); await page.screenshot({ path: path.join(OUT, 'flight_compare.png') });
  // Then what each card reads as its climb is chosen: a drag along its own graph from the junction in the valley to the hut.
  const FORK = 5650, cells = (i) => page.evaluate((i) => new Promise((r) => requestAnimationFrame(() => r([...document.querySelectorAll('.compare-row')[i].querySelectorAll('.compare-nums b')].map((e) => e.textContent)))), i);
  for (const [i, n] of all.entries()) {
    await page.locator('.compare-head').nth(i).click(); await page.waitForTimeout(700); const c = page.locator('.compare-edit canvas'); await c.scrollIntoViewIfNeeded(); await page.waitForTimeout(300);
    const e = await c.boundingBox(), total = parseFloat(R[n].figures[0]) * 1000, L0 = 38, R0 = e.width - 12, x0 = L0 + (FORK / total) * (R0 - L0), y = e.y + e.height * 0.6; R[n].drag = [];
    await page.mouse.move(e.x + x0, y); await page.mouse.down(); for (let x = x0 + 4; x < R0 + 8; x += 8) { await page.mouse.move(e.x + x, y); R[n].drag.push([Math.round((Math.min(1, (x - L0) / (R0 - L0))) * total), ...await cells(i)]); if (Math.abs(x - (x0 + R0) / 2) <= 4) await page.screenshot({ path: path.join(OUT, `flight_section_${i}.png`) }); } await page.mouse.up(); await page.waitForTimeout(300);
    await page.locator('.compare-edit button', { hasText: 'Done' }).click(); await page.waitForTimeout(500); }
  await page.locator('.compare-chart').scrollIntoViewIfNeeded(); const z = await page.locator('.compare-chart').boundingBox(), after = []; for (let x = 40; x <= z.width; x += 2) { await page.mouse.move(z.x + x, z.y + z.height / 2); after.push([x, await page.evaluate(() => new Promise((r) => requestAnimationFrame(() => r([...document.querySelectorAll('.compare-readout > span')].map((e) => e.textContent)))))]); }
  await page.mouse.move(z.x + z.width * 0.45, z.y + z.height / 2); await page.waitForTimeout(300); await page.screenshot({ path: path.join(OUT, 'flight_climbs.png') });
  fs.writeFileSync(path.join(OUT, 'flight_compare.json'), JSON.stringify(tidy(R, all, q.width, marks, after, FORK))); console.log(all.map((n) => `${n}: ${R[n].figures.join(', ')}; the climb ${JSON.stringify(R[n].drag.at(-1))} in ${R[n].drag.length} steps`).join('\n')); await b.close();
})().catch((e) => { console.error(e); process.exit(1); });
