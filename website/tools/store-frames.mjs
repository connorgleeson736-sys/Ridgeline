#!/usr/bin/env node
// Both stores' phone screenshots, labelled: each plain picture in a phone under its headline.
//   node tools/store-frames.mjs
// App Store: docs/store/app-store/plain -> docs/store/app-store, 1290 x 2796.
// Google Play: docs/store/google-play -> docs/store/google-play/framed, 1080 x 2160.
import { createRequire } from 'node:module';
import { mkdirSync, readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
const { chromium } = createRequire(import.meta.url)('playwright');
const at = (p) => fileURLToPath(new URL(`../../${p}`, import.meta.url));
const uri = (f, t) => `data:${t};base64,${readFileSync(f).toString('base64')}`;
const SHOTS = [['1-offline', 'Offline maps<br>you paint'], ['2-topo', 'Sharp NZ<br>Topo maps'], ['3-recording', 'Follow and<br>record tracks'], ['4-waypoints-earnslaw', 'Waypoints<br>on the way'],
  ['5-route-aspiring', 'Plan your<br>own routes'], ['6-walk-gillespie', 'Every DOC<br>walk and hut'], ['7-region', 'Download or print<br>any area'], ['8-paywall', 'Everything in<br>one subscription']];
// Sizes in CSS pixels: the page, the headline, the phone (its screen is the page's shape).
const STORES = [
  { from: 'docs/store/google-play', to: 'docs/store/google-play/framed', w: 540, h: 1080, scale: 2, top: 44, font: 54, left: 62, y: 204, width: 398, height: 796, edge: 9, round: 46 },
  { from: 'docs/store/app-store/plain', to: 'docs/store/app-store', w: 430, h: 932, scale: 3, top: 46, font: 43, left: 44, y: 166, width: 326, height: 706, edge: 8, round: 38 },
];
const css = (s) => `@font-face{font-family:R;font-weight:700;src:url(${uri(at('native-wgpu/ios/Razorback/Fonts/Roboto-Bold.ttf'), 'font/ttf')})}
*{box-sizing:content-box;margin:0}body{position:relative;width:${s.w}px;height:${s.h}px;overflow:hidden;background:#1d2b26}
h1{position:absolute;left:0;right:0;top:${s.top}px;text-align:center;font:700 ${s.font}px/1.08 R;letter-spacing:-.01em;color:#fff}
.phone{position:absolute;left:${s.left}px;top:${s.y}px;width:${s.width}px;height:${s.height}px;border:${s.edge}px solid #111214;border-radius:${s.round}px;overflow:hidden;box-shadow:0 0 0 1.5px #4a4e55,0 18px 40px rgb(0 0 0/.45)}
img{width:100%;height:100%;display:block}`;
const browser = await chromium.launch();
for (const s of STORES) {
  mkdirSync(at(s.to), { recursive: true });
  const page = await browser.newPage({ viewport: { width: s.w, height: s.h }, deviceScaleFactor: s.scale });
  // Named on the command line: only those.
  for (const [name, title] of SHOTS) {
    if (process.argv.length > 2 && !process.argv.includes(name)) continue;
    await page.setContent(`<style>${css(s)}</style><h1>${title}</h1><div class="phone"><img src="${uri(at(`${s.from}/screenshot-${name}.jpg`), 'image/jpeg')}"></div>`, { waitUntil: 'load' });
    await page.evaluate(() => document.fonts.ready);
    await page.screenshot({ path: at(`${s.to}/screenshot-${name}.jpg`), type: 'jpeg', quality: 94 });
  }
}
await browser.close();
