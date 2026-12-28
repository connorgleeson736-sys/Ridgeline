// What the live map draws in Safari on a simulated iPhone (.github/workflows/site-iphone.yml),
// through safaridriver on :4444. node tools/iphone-check.mjs <out-dir>
import { execFileSync } from 'node:child_process';
import { writeFileSync } from 'node:fs';
const site = process.env.SITE || 'https://razorbackmaps.co.nz';
const out = process.argv[2], D = 'http://localhost:4444', id = process.env.ID;
const wait = (ms) => new Promise((r) => setTimeout(r, ms));
async function call(method, path, body) {
  const r = await fetch(D + path, { method, body: body && JSON.stringify(body), headers: { 'content-type': 'application/json' } });
  const j = await r.json(); if (!r.ok) throw new Error(`${path}: ${JSON.stringify(j).slice(0, 400)}`); return j.value;
}
let s; // the simulator can be slow to answer the first time
for (let i = 0; !s; i++) try { s = await call('POST', '/session', { capabilities: { alwaysMatch: { browserName: 'safari', platformName: 'iOS', 'safari:useSimulator': true, 'safari:deviceUDID': id } } }); } catch (e) { console.log(e.message); if (i >= 4) throw e; await wait(15_000); }
const S = `/session/${s.sessionId}`;
const run = (script) => call('POST', `${S}/execute/sync`, { script, args: [] });
const STATE = `const c=document.querySelector('.maplibregl-canvas'),z={};
for(const r of performance.getEntriesByType('resource')){const m=/(aerial|topo[^/]*)\\/WebMercatorQuad\\/(\\d+)\\//.exec(r.name);if(m){const k=m[1]+' z'+m[2];z[k]=(z[k]||0)+1}}
return {ua:navigator.userAgent,dpr:devicePixelRatio,inner:[innerWidth,innerHeight],screen:[screen.width,screen.height],canvas:c&&[c.width,c.height],css:c&&[c.clientWidth,c.clientHeight],ratio:c&&c.width/c.clientWidth,loading:document.body.classList.contains('loading'),memory:navigator.deviceMemory,tiles:z,offscreen:typeof OffscreenCanvas}`;
const report = {};
const VIEWS = { aerial: '#15.6/-44.7245/168.1735/0/0', tilted: '#14.2/-44.7245/168.1735/20/60', topo: '#14.6/-44.7245/168.1735/0/0' };
await call('POST', `${S}/url`, { url: `${site}/` }); await wait(6000);
for (const [name, hash] of Object.entries(VIEWS)) {
  await run(`const k='bushline.settings';const v=JSON.parse(localStorage.getItem(k)||'{}');v.base=${JSON.stringify(name === 'topo' ? 'topo' : 'aerial')};localStorage.setItem(k,JSON.stringify(v))`);
  await call('POST', `${S}/url`, { url: `${site}/?v=${name}${hash}` });
  for (const at of [5, 25]) {
    await wait(at === 5 ? 5000 : 20000);
    report[`${name} ${at}s`] = await run(STATE);
    execFileSync('xcrun', ['simctl', 'io', id, 'screenshot', `${out}/${name}-${at}.png`]);
  }
}
writeFileSync(`${out}/report.json`, JSON.stringify(report, null, 1)); console.log(JSON.stringify(report, null, 1));
await call('DELETE', S);
