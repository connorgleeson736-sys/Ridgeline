const { launch, openMap, ready } = require('./lib.cjs');
(async () => {
  const b = await launch();
  const { page } = await openMap(b, { vp: [900, 900], dsf: 1, view: '11.3/-43.65/170.11/0/0', settings: { names: false, peaks: false } });
  await ready(page, 500);
  const g = await page.evaluate(() => {
    const m = window.bushlineMap; const rows = [];
    for (let lat = -43.56; lat >= -43.76; lat -= 0.01) { const r = []; for (let lng = 170.00; lng <= 170.24; lng += 0.01) r.push(Math.round(m.queryTerrainElevation([lng, lat]) || -1)); rows.push([lat.toFixed(2), r]); }
    return rows;
  });
  let hdr = '        '; for (let lng = 170.00; lng <= 170.2401; lng += 0.01) hdr += lng.toFixed(2).slice(4).padStart(5); console.log(hdr);
  for (const [lat, r] of g) console.log(lat.padStart(7), r.map((v) => String(Math.round(v / 100)).padStart(5)).join(''));
  await b.close();
})();
