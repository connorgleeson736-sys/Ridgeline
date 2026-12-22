// Lays ui.js's sheets beside real captures of the app holding the same data: node tools/uicheck.cjs <AD_DATA> <AD_NM> <out.png> <captures dir>
// captures: route.png, hut.png, waypoint.png (402 dp wide at 3x), paint.jpg, saved.jpg (360 dp wide at 3x).
const { chromium } = require('playwright'), fs = require('fs'), path = require('path');
(async () => {
  const [, , data, nm, out, dir] = process.argv, { serve } = await import('../serve.mjs'), s = await serve(data, nm), b = await chromium.launch(), page = await b.newPage({ viewport: { width: 2450, height: 1900 } });
  page.on('pageerror', (e) => console.error(String(e))); await page.goto(`http://127.0.0.1:${s.port}/tools/blank.html`);
  const img = (f) => `data:image/${/png$/.test(f) ? 'png' : 'jpeg'};base64,${fs.readFileSync(path.join(dir, f)).toString('base64')}`;
  await page.evaluate(async (I) => {
    const U = await import('/ui.js'); document.head.append(Object.assign(document.createElement('style'), { textContent: U.style })); for (const w of [400, 500, 700]) await document.fonts.load(`${w} 12px Roboto`);
    const st = document.getElementById('stage'); st.style.cssText = 'width:2450px;height:1900px;position:relative;background:#557';
    const S = [[0, 2635], [30, 2660], [60, 2650], [110, 2690], [200, 2712], [380, 2735], [560, 2812], [700, 2870], [790, 2985], [860, 3230], [960, 3340], [1000, 3400], [1080, 3440], [1150, 3580], [1220, 3668], [1330, 3630], [1400, 3520], [1500, 3390], [1620, 3230], [1700, 3140], [1800, 3060], [1900, 2965], [1970, 2915]];
    const mk = async (n, w, z, f, x, y, h) => { n.style.cssText += `;left:${x / z}px;bottom:auto;top:${y / z}px`; const i = new Image(); i.src = I[f]; await i.decode(); const c = document.createElement('div'); c.style.cssText = `position:absolute;left:${x + w * z + 12}px;top:${y}px;width:${w * z}px;height:${h}px;background:url(${I[f]}) 0 ${h - i.naturalHeight * ((w * z) / i.naturalWidth)}px/${w * z}px auto`; st.append(c); };
    const r = U.route({ z: 1.5, w: 402, h: 543, name: 'Untitled route' }); r.set({ drawing: true, v: ['1.97 km', '1,014 m', '723 m', '3,668 m'], samples: S }); await mk(r, 402, 1.5, 'route.png', 0, 0, 814);
    await mk(U.hut({ z: 1.5, w: 402, name: 'Mueller Hut', sub: 'Serviced alpine hut · Aoraki/Mount Cook National Park', photo: '', stats: [['Bunks', '28'], ['Elevation', '1,811 m'], ['Bookings', 'Required']] }), 402, 1.5, 'hut.png', 1220, 0, 230);
    await mk(U.waypoint({ z: 1.5, w: 402, kind: 1, name: 'Camp spot', height: '1,790 m', rows: [['Topo50', 'BX15 635 550'], ['NZTM', '1363 547 E  5155 057 N'], ['Lat, long', '-43.71982, 170.06460']] }), 402, 1.5, 'waypoint.png', 1220, 260, 330);
    const p = U.paint({ z: 1.5, name: 'Mt Aspiring' }); p.set({ painted: true, done: 0.65 }); await mk(p, 360, 1.5, 'paint.jpg', 1220, 620, 526);
    await mk(U.saved({ z: 1.5, name: 'Mt Aspiring', sub: 'Aerial + NZ Topo · saved 1 min ago', stats: [['Size', '30 MB'], ['Area', '20 km²'], ['Best detail', 'Zoom 15'], ['Status', 'Ready']] }), 360, 1.5, 'saved.jpg', 0, 840, 326);
    await new Promise((k) => setTimeout(k, 300));
  }, Object.fromEntries(['route.png', 'hut.png', 'waypoint.png', 'paint.jpg', 'saved.jpg'].map((f) => [f, img(f)])));
  await page.screenshot({ path: out, clip: { x: 0, y: 0, width: 2450, height: 1180 } }); await b.close(); s.close();
})();
