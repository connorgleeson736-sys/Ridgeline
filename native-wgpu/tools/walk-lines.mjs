// Every DOC walk's line, bundled with the app (assets/walks/lines.json.gz) for when
// DOC's live line service has none: it has dropped some walks' lines (the Routeburn
// Track among them), and their summaries then had no line, profile or huts.
// From the website's download of DOC's open data (website/tools/seo-data.mjs; CC BY 4.0):
// { "<guid>": ["<piece>", …] }, each piece in WalkRecords.encode's scheme
// (latitude then longitude, 1e-6 degrees, delta zigzag base-64).
//   node native-wgpu/tools/walk-lines.mjs
import { readFileSync, writeFileSync } from 'node:fs';
import { gzipSync, gunzipSync } from 'node:zlib';
import { fileURLToPath } from 'node:url';

const seo = fileURLToPath(new URL('../../website/data/seo-data.json.gz', import.meta.url));
const out = fileURLToPath(new URL('../android/app/src/main/assets/walks/lines.json.gz', import.meta.url));
const walks = JSON.parse(gunzipSync(readFileSync(seo))).walks;

function encode(line) {
  let s = '', lx = 0, ly = 0;
  const put = (v) => {
    let z = v < 0 ? ~(v * 2) : v * 2;
    while (z >= 0x20) { s += String.fromCharCode((0x20 | (z & 0x1f)) + 63); z = Math.floor(z / 32); }
    s += String.fromCharCode(z + 63);
  };
  for (const [lon, lat] of line) { const x = Math.round(lon * 1e6), y = Math.round(lat * 1e6); put(y - ly); put(x - lx); lx = x; ly = y; }
  return s;
}
function decode(s) {
  const out = []; let i = 0, x = 0, y = 0;
  const next = () => { let r = 0, shift = 0, c; do { c = s.charCodeAt(i++) - 63; r += (c & 0x1f) * 2 ** shift; shift += 5; } while (c >= 0x20); return r % 2 ? -(r + 1) / 2 : r / 2; };
  while (i < s.length) { y += next(); x += next(); out.push([x / 1e6, y / 1e6]); }
  return out;
}

const lines = {};
for (const [guid, w] of Object.entries(walks)) {
  if (!/^[0-9a-f-]{36}$/.test(guid)) continue;
  const pieces = (w.lines || []).filter((p) => p.length >= 2);
  if (pieces.length) lines[guid] = pieces.map(encode);
}
// Round trip: every point back within a millionth of a degree.
for (const [guid, pieces] of Object.entries(lines)) pieces.forEach((p, k) => {
  const back = decode(p), want = walks[guid].lines.filter((q) => q.length >= 2)[k];
  if (back.length !== want.length || back.some(([x, y], j) => Math.abs(x - want[j][0]) > 1.5e-6 || Math.abs(y - want[j][1]) > 1.5e-6)) throw new Error(`round trip ${guid}`);
});
const json = JSON.stringify(lines);
writeFileSync(out, gzipSync(json, { level: 9 }));
console.log(JSON.stringify({ walks: Object.keys(lines).length, json: json.length, gz: gzipSync(json, { level: 9 }).length }));
