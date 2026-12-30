// A continuous flight: the camera flies its own smooth path through space (position and
// altitude in metres) and looks at a smooth target path. It is never pinned to the ground,
// so it cannot bob with the terrain. Optional sub-frames for real motion blur.
// node flight.cjs <name> <outRoot> [--check k] [--sub n] [--from i] [--to j]
const fs = require('fs');
const path = require('path');
const { launch, openMap, ready } = require('./lib.cjs');

const FPS = 30;
const SHOTS = {
  test: {
    seconds: 8, vp: [540, 960], ramp: 0.18,
    settings: { names: true, peaks: true, tracks: true, huts: true },
    // t (s), camera [lng, lat, alt m], bearing, pitch
    keys: [
      [0.0, [170.100, -43.728, 2000], 12, 82],
      [3.2, [170.110, -43.680, 2250], 14, 81],
      [5.6, [170.122, -43.640, 3400], 18, 76],
      [8.0, [170.160, -43.665, 8000], 0, 58],
    ],
  },
};

const mx = (lng) => (lng + 180) / 360;
const my = (lat) => (1 - Math.asinh(Math.tan(lat * Math.PI / 180)) / Math.PI) / 2;
const unx = (x) => x * 360 - 180;
const uny = (y) => Math.atan(Math.sinh(Math.PI * (1 - 2 * y))) * 180 / Math.PI;
const cr = (p0, p1, p2, p3, t) => 0.5 * (2 * p1 + (p2 - p0) * t + (2 * p0 - 5 * p1 + 4 * p2 - p3) * t * t + (3 * p1 - p0 - 3 * p2 + p3) * t * t * t);

// Ease the overall clock: gentle start and stop, constant in between.
function clock(u, ramp) {
  const t = Math.min(1, Math.max(0, u)); const v = 1 / (1 - ramp);
  if (t < ramp) return v * t * t / (2 * ramp);
  if (t > 1 - ramp) return 1 - v * (1 - t) * (1 - t) / (2 * ramp);
  return v * (t - ramp / 2);
}

// Catmull-Rom through keys at their own times (non-uniform: interpolate in key-time space).
function track(keys, pick) {
  const T = keys.map((k) => k[0]);
  const C = [0, 1, 2].map((j) => keys.map((k) => { const p = pick(k); return j === 0 ? mx(p[0]) : j === 1 ? my(p[1]) : p[2]; }));
  const n = keys.length;
  return (t) => {
    let i = 0; while (i < n - 2 && t > T[i + 1]) i++;
    const f = Math.min(1, Math.max(0, (t - T[i]) / (T[i + 1] - T[i])));
    const v = C.map((c) => { const p = (k) => (k < 0 ? 2 * c[0] - c[1] : k >= n ? 2 * c[n - 1] - c[n - 2] : c[k]); return cr(p(i - 1), p(i), p(i + 1), p(i + 2), f); });
    return [unx(v[0]), uny(v[1]), v[2]];
  };
}

async function main() {
  const [name, outRoot] = process.argv.slice(2);
  const arg = (k, d) => { const i = process.argv.indexOf(k); return i > 0 ? Number(process.argv[i + 1]) : d; };
  const check = arg('--check', 0), sub = arg('--sub', 1);
  const shot = SHOTS[name];
  const n = Math.round(shot.seconds * FPS);
  const from = arg('--from', 0), to = arg('--to', n - 1);
  const cam = track(shot.keys, (k) => k[1]);
  const T = shot.keys.map((k) => k[0]);
  // Bearing (unwrapped) and pitch through the same non-uniform Catmull-Rom.
  const B = [shot.keys[0][2]]; for (let k = 1; k < shot.keys.length; k++) { const d = ((shot.keys[k][2] - shot.keys[k - 1][2]) % 360 + 540) % 360 - 180; B.push(B[k - 1] + d); }
  const Pp = shot.keys.map((k) => k[3]);
  const spl = (vals) => (t) => { const n = vals.length; let i = 0; while (i < n - 2 && t > T[i + 1]) i++; const f = Math.min(1, Math.max(0, (t - T[i]) / (T[i + 1] - T[i]))); const p = (k) => (k < 0 ? 2 * vals[0] - vals[1] : k >= n ? 2 * vals[n - 1] - vals[n - 2] : vals[k]); return cr(p(i - 1), p(i), p(i + 1), p(i + 2), f); };
  const bear = spl(B), pit = spl(Pp);
  const tgt = (t) => [bear(t), pit(t)];
  const dur = shot.seconds;
  const at = (s) => clock(s / dur, shot.ramp) * dur; // eased time along the keys
  const dir = path.join(outRoot, 'frames', name); fs.mkdirSync(dir, { recursive: true });
  const b = await launch();
  const c0 = cam(0);
  const { page, stats } = await openMap(b, { vp: shot.vp, settings: shot.settings, view: `13/${c0[1]}/${c0[0]}/0/60` });
  await page.evaluate(() => window.bushlineMap.setCenterClampedToGround(false));
  const meta = { name, fps: FPS, sub, frames: {} };
  const t00 = Date.now();
  for (let i = from; i <= to; i++) {
    if (check && i % check) continue;
    const subs = check ? 1 : sub;
    for (let s = 0; s < subs; s++) {
      // 180 degree shutter: sub-frames spread over the first half of the frame interval.
      const time = at((i + (subs > 1 ? (s / subs) * 0.5 : 0)) / FPS);
      const c = cam(time), g = tgt(time);
      const info = await page.evaluate(([c, g]) => {
        const m = window.bushlineMap;
        const o = m.calculateCameraOptionsFromCameraLngLatAltRotation({ lng: c[0], lat: c[1] }, c[2], g[0], g[1]);
        m.jumpTo(o);
        const ground = m.queryTerrainElevation([c[0], c[1]]);
        return { ground, zoom: m.getZoom(), pitch: m.getPitch(), bearing: m.getBearing() };
      }, [c, g]);
      await ready(page, 0);
      const file = path.join(dir, subs > 1 ? `${String(i).padStart(4, '0')}_${s}.jpg` : `${String(i).padStart(4, '0')}.jpg`);
      await page.screenshot({ path: file, type: 'jpeg', quality: 95 });
      if (s === 0) meta.frames[i] = { cam: c, target: g, clearance: info.ground == null ? null : Math.round(c[2] - info.ground), ...info };
    }
    if (i % 10 === 0) console.log(name, i, `${((Date.now() - t00) / 1000).toFixed(0)}s`, 'clearance', meta.frames[i].clearance, 'pitch', meta.frames[i].pitch.toFixed(1), 'bearing', meta.frames[i].bearing.toFixed(1));
  }
  meta.esri = stats.esri;
  fs.writeFileSync(path.join(dir, check ? 'check.json' : `meta-${from}-${to}.json`), JSON.stringify(meta));
  console.log('done', name, 'esri blocked', stats.esri);
  await b.close();
}
main().catch((e) => { console.error(e); process.exit(1); });
