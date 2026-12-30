#!/usr/bin/env node
// The banner with words (Google Play's feature graphic, 1024 x 500, and a 3x copy): the Routeburn
// view, the app's walk panel in a phone, the headline on the right. The middle is kept clear:
// with a video on the listing, Google Play puts its play button there.
//   DSF=3 node tools/promo-shots.mjs <dir> rb-hero rb-phone
//   node tools/banner.mjs <dir> <out-dir>
import { createRequire } from 'node:module';
import { readFileSync } from 'node:fs';
const { chromium } = createRequire(import.meta.url)('playwright');
const [dir, out] = process.argv.slice(2);
const uri = (f, t = 'image/png') => `data:${t};base64,${readFileSync(f).toString('base64')}`;
const TITLE = 'New Zealand<br>in 3D', LINE = 'Topo maps, tracks and huts,<br>even without signal';
const html = `<style>*{box-sizing:border-box;margin:0}body{width:1024px;height:500px;overflow:hidden;position:relative;background:url(${uri(`${dir}/rb-hero.png`)}) 0 0/1024px 500px;font-family:Inter,sans-serif;color:#fff}
.shade{position:absolute;inset:0;background:linear-gradient(90deg,rgb(8 11 14/0) 34%,rgb(8 11 14/.6) 54%,rgb(8 11 14/.62) 78%,rgb(8 11 14/.3) 100%)}
.phone{position:absolute;left:120px;top:40px;width:270px;height:520px;border:10px solid #17181b;border-radius:44px;box-shadow:0 0 0 1.5px #44474d,0 14px 44px 6px rgb(0 0 0/.55);overflow:hidden;background:url(${uri(`${dir}/rb-hero.png`)}) -130px -50px/1024px 500px}
.cam{position:absolute;left:50%;top:9px;width:13px;height:13px;margin-left:-6.5px;border-radius:50%;background:#0c0d0f}
.panel{position:absolute;left:0;top:246px;width:250px;height:290px;border-radius:12px 12px 0 0;background:url(${uri(`${dir}/rb-phone.png`)}) 0 -243.6px/250px auto}
.words{position:absolute;left:588px;top:50%;transform:translateY(-50%);text-shadow:0 2px 18px rgb(0 0 0/.55)}
h1{margin-left:-3px;font-size:63px;line-height:1.02;font-weight:800;letter-spacing:-.035em}p{margin-top:18px;font-size:24px;line-height:1.32;font-weight:500}</style>
<div class="shade"></div><div class="phone"><div class="cam"></div><div class="panel"></div></div><div class="words"><h1>${TITLE}</h1><p>${LINE}</p></div>`;
const browser = await chromium.launch();
for (const [scale, name] of [[1, 'banner-1024x500'], [3, 'banner-3072x1500']]) {
  const page = await browser.newPage({ viewport: { width: 1024, height: 500 }, deviceScaleFactor: scale });
  await page.setContent(html, { waitUntil: 'load' }); await page.evaluate(() => document.fonts.ready);
  await page.screenshot({ path: `${out}/${name}.png` });
}
await browser.close();
