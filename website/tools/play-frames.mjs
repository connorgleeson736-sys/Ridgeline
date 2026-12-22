#!/usr/bin/env node
// Google Play's phone screenshots, labelled: each picture of docs/store/google-play in a phone
// under its headline, 1080 x 2160, in the App Store's order.
//   node tools/play-frames.mjs      writes docs/store/google-play/framed/
import { createRequire } from 'node:module';
import { mkdirSync, readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
const { chromium } = createRequire(import.meta.url)('playwright');
const at = (p) => fileURLToPath(new URL(`../../${p}`, import.meta.url));
const uri = (f, t) => `data:${t};base64,${readFileSync(f).toString('base64')}`;
const DIR = at('docs/store/google-play');
const SHOTS = [['1-offline', 'Offline maps<br>you paint'], ['2-waypoints-earnslaw', 'Waypoints<br>on the way'], ['3-route-aspiring', 'Plan your<br>own routes'],
  ['4-topo', 'Sharp NZ<br>Topo maps'], ['5-walk-gillespie', 'Every DOC<br>walk and hut'], ['6-region', 'Download or print<br>any area'], ['7-paywall', 'Everything in<br>one subscription']];
const css = `@font-face{font-family:R;font-weight:700;src:url(${uri(at('native-wgpu/ios/Razorback/Fonts/Roboto-Bold.ttf'), 'font/ttf')})}
*{box-sizing:border-box;margin:0}body{position:relative;width:540px;height:1080px;overflow:hidden;background:#1d2b26}
h1{position:absolute;left:0;right:0;top:44px;text-align:center;font:700 54px/1.08 R;letter-spacing:-.01em;color:#fff}
.phone{position:absolute;left:62px;top:204px;width:416px;height:814px;border:9px solid #111214;border-radius:46px;overflow:hidden;box-shadow:0 0 0 1.5px #4a4e55,0 18px 40px rgb(0 0 0/.45)}
img{width:398px;height:796px;display:block}`;
mkdirSync(`${DIR}/framed`, { recursive: true });
const browser = await chromium.launch();
const page = await browser.newPage({ viewport: { width: 540, height: 1080 }, deviceScaleFactor: 2 });
for (const [name, title] of SHOTS) {
  await page.setContent(`<style>${css}</style><h1>${title}</h1><div class="phone"><img src="${uri(`${DIR}/screenshot-${name}.jpg`, 'image/jpeg')}"></div>`, { waitUntil: 'load' });
  await page.evaluate(() => document.fonts.ready);
  await page.screenshot({ path: `${DIR}/framed/screenshot-${name}.jpg`, type: 'jpeg', quality: 94 });
}
await browser.close();
