// "One line": a single orange line, never cut, becomes the route, the climb, the phone, the night walk, every DOC track, and home.
import * as A from '../engine.js';
const { P, hold, el, show, words, lerp, clamp, W, H, C } = A;
export const seconds = 28; export let seek; const N = 520;
const even = (pts, n = N) => { const c = [0]; for (let i = 1; i < pts.length; i++) c.push(c[i - 1] + Math.hypot(pts[i][0] - pts[i - 1][0], pts[i][1] - pts[i - 1][1])); const L = c.at(-1), o = []; let j = 0; for (let i = 0; i < n; i++) { const d = (L * i) / (n - 1); while (j < pts.length - 2 && c[j + 1] < d) j++; const s = (d - c[j]) / Math.max(1e-6, c[j + 1] - c[j]); o.push([lerp(pts[j][0], pts[j + 1][0], s), lerp(pts[j][1], pts[j + 1][1], s)]); } return o; };
const mix = (a, b, k, swirl = 0) => a.map((p, i) => { const q = ease2(clamp(k * 1.35 - (i / a.length) * 0.35)); return [lerp(p[0], b[i][0], q), lerp(p[1], b[i][1], q) - Math.sin(q * Math.PI) * swirl * Math.sin((i / a.length) * 9)]; });
const ease2 = A.ease.io;
export const ready = (async () => {
  A.initWorld(); const R = await A.region('aspiring'); const get = async (n) => (await fetch(`/geo/${n}`)).json();
  const [gpx, doc, ta] = await Promise.all([get('route.json'), get('doclines.json'), null]); const T = A.trace(R, gpx, 0.05);
  const ads = await Promise.all(Array.from({ length: 197 }, (_, i) => A.image(`/shots/ad/${String(i).padStart(3, '0')}.jpg`)));
  const vig = el('<div class="vig"></div>'), veil = el('<div style="inset:0;background:#14161a"></div>');
  const cv = el(`<canvas width="1440" height="2560" style="left:0;top:0;width:720px;height:1280px"></canvas>`), g = cv.getContext('2d'); g.scale(2, 2); g.lineJoin = g.lineCap = 'round';
  const ph = el('<div style="width:420px;height:760px;left:150px;top:350px;border-radius:44px;overflow:hidden;background:#fff"><canvas width="840" height="1520" style="width:420px;height:760px"></canvas></div>'), pg = ph.firstElementChild.getContext('2d'); stage(ph);
  function stage(n) { A.stage.insertBefore(n, cv); }
  const F = 'font:640 78px/1.03 Inter;letter-spacing:-.05em', tx = (s, y = 118) => words(s, '', `top:${y}px;${F}`);
  const a1 = tx('Every trip starts|with a line.', 330), a2 = tx('Draw it.'), a3 = tx('Know the climb.'), a4 = tx('Paint it offline.'), a5 = tx('Walk it with|no signal.'), a6 = tx('Every DOC track|in the country.');
  const stat = (l, x) => { const e = el(`<div style="left:${x}px;top:222px"><div style="font:500 23px/1 Inter;opacity:.72">${l}</div><div class="v" style="font:620 44px/1.2 Inter;letter-spacing:-.03em;font-variant-numeric:tabular-nums"></div></div>`); e.v = e.querySelector('.v'); return e; };
  const s1 = stat('Distance', 48), s2 = stat('Climb', 270), s3 = stat('Highest', 480);
  const PINS = [['Camp', '#1f8a4c', 'M12 4 4 19h5l3-6 3 6h5z', 0.36], ['Water', '#2f7fd6', 'M12 3c4 5 6 8 6 11a6 6 0 0 1-12 0c0-3 2-6 6-11z', 0.52], ['Hazard', '#d6352b', 'M10.5 4h3v10h-3zM10.5 17h3v3h-3z', 0.75], ['Photo', '#8248b8', 'M8 6l1.5-2h5L16 6h4v13H4V6zM12 9a3.6 3.6 0 1 0 0 7.2A3.6 3.6 0 0 0 12 9z', 0.93]].map(([n, c, d, k]) => ({ k, e: el(`<div class="pin"><div style="position:absolute;left:-32px;top:-92px;width:64px;height:64px;border-radius:50%;background:${c};border:4px solid #fff;display:grid;place-items:center;box-shadow:0 10px 26px rgb(0 0 0/.45)"><svg width="36" height="36" viewBox="0 0 24 24"><path fill="#fff" fill-rule="evenodd" d="${d}"/></svg></div><div style="position:absolute;top:-128px;left:-80px;width:160px;text-align:center;font:600 22px/1 Inter">${n}</div></div>`) }));
  const end = A.endCard({ tag: 'Where will yours go?', y: -40 });
  // The shapes the line takes.
  const squig = even(Array.from({ length: 200 }, (_, i) => { const u = i / 199; return [-20 + 760 * u, 760 + Math.sin(u * 7.5) * 120 * (1 - u * 0.4) - u * 60 + Math.sin(u * 17 + 1) * 26]; }));
  const onLand = () => Array.from({ length: N }, (_, i) => { const p = A.project(T.pos(i / (N - 1), 0.02)); return [p.x, p.y]; });
  const lo = 380, hi = 3150, cx = (k) => 56 + 608 * k, cy = (h) => 1010 - ((h - lo) / (hi - lo)) * 560;
  const chart = Array.from({ length: N }, (_, i) => { const k = i / (N - 1), f = k * (T.n - 1), j = Math.min(T.n - 2, f | 0); return [cx(T.cum[j] / T.km), cy(lerp(T.h[j], T.h[j + 1], f - j))]; });
  const rr = (x, y, w, h, r) => { const o = [], arc = (a, b, s) => { for (let i = 0; i <= 12; i++) { const q = s + (i / 12) * Math.PI / 2; o.push([a + Math.cos(q) * r, b + Math.sin(q) * r]); } }; o.push([x + w / 2, y + h]); arc(x + r, y + h - r, Math.PI / 2); arc(x + r, y + r, Math.PI); arc(x + w - r, y + r, Math.PI * 1.5); arc(x + w - r, y + h - r, 0); o.push([x + w / 2, y + h]); return even(o); };
  const outline = rr(147, 347, 426, 766, 47), flat = even([[-20, 700], [740, 700]]);
  const ridge = (() => { const o = []; for (let i = 0; i <= 160; i++) { const u = i / 160, x = -20 + 760 * u; o.push([x, 1120 - 150 * Math.exp(-(((u - 0.62) / 0.13) ** 2)) - 92 * Math.exp(-(((u - 0.3) / 0.12) ** 2)) - 40 * Math.exp(-(((u - 0.87) / 0.07) ** 2)) - (A.rand(i) - 0.5) * 13 * (0.3 + Math.sin(u * Math.PI))]); } return even(o); })();
  // The whole country: every DOC walking line, each drawn from its own start.
  const mer = (la) => Math.asinh(Math.tan((la * Math.PI) / 180)), x0 = 166.2, x1 = 178.8, y0 = mer(-34.2), y1 = mer(-47.4), sc = Math.min(640 / (((x1 - x0) * Math.PI) / 180), 940 / (y0 - y1));
  const nz = (lo2, la) => [360 + ((lo2 - (x0 + x1) / 2) * Math.PI / 180) * sc, 735 - (mer(la) - (y0 + y1) / 2) * sc], asp = nz(168.7, -44.4);
  const net = doc.filter((l) => l[0][0] > 165 && l[0][0] < 179).map((l) => { const q = l.map((p) => nz(p[0], p[1])); return { q, d: Math.hypot(q[0][0] - asp[0], q[0][1] - asp[1]) }; });
  const here = even(gpx.map((p) => nz(p[0], p[1])));
  const stroke = (pts, a, b, col, w, halo) => { const i0 = Math.floor(clamp(a) * (pts.length - 1)), i1 = Math.ceil(clamp(b) * (pts.length - 1)); if (i1 <= i0) return; g.beginPath(); g.moveTo(...pts[i0]); for (let i = i0 + 1; i <= i1; i++) g.lineTo(...pts[i]); if (halo) { g.strokeStyle = halo; g.lineWidth = w * 1.8; g.stroke(); } g.strokeStyle = col; g.lineWidth = w; g.stroke(); return pts[i1]; };
  const tip = (p, r = 13) => { g.beginPath(); g.arc(p[0], p[1], r, 0, 7); g.fillStyle = '#fff'; g.fill(); g.lineWidth = 5; g.strokeStyle = C.orange; g.stroke(); };
  const mid = T.pos(0.5), cam = A.path([[2.2, mid.x + 0.2, mid.z, 0.9, 20.5, 0, 88, 38], [4.4, mid.x + 0.1, mid.z + 0.6, 0.9, 15.5, -4, 62, 38], [8.8, mid.x + 0.4, mid.z - 2.6, 1.5, 10.8, -22, 27, 40], [10.4, mid.x + 0.4, mid.z - 2.9, 1.5, 10.4, -25, 25, 40], [16.6, mid.x, mid.z + 3.2, 0.7, 7.0, 6, 34, 40], [20.8, mid.x + 0.2, mid.z - 0.6, 1.0, 7.6, 16, 30, 40], [22, mid.x, mid.z, 1, 14, 0, 88, 40]]);
  seek = (t) => {
    g.clearRect(0, 0, W, H); const land = (t > 2.2 && t < 10.6) || (t > 16.6 && t < 21.4), night = t > 13;
    document.getElementById('gl').style.visibility = land ? 'visible' : 'hidden';
    if (land) {
      R.u.uA.value = 2; R.u.uB.value = 0; const c = T.pos(0); R.u.uAt.value.set(c.x, c.z); R.u.uDir.value.set(9, 0); R.u.uSoft.value = 0.7; R.u.uContour.value = night ? 0.0 : 0.8 * (1 - P(t, 5.4, 7.6)) * P(t, 2.4, 3.2); R.u.uWipe.value = night ? 60 : lerp(-2, 24, P(t, 4.1, 8.4, 'lin')); R.u.uEdge.value = night ? 0 : 0.35 * hold(t, 4.2, 8.2, 0.4, 0.6);
      if (night) { A.light('night'); A.sun(60, 34); } else { A.light('gold'); A.sun(62, 27); } A.skyInk(night ? 0 : 1 - P(t, 6.2, 7.6), C.ink); A.look(R, cam(t), t); A.draw(t);
    }
    show(veil, land ? Math.max(1 - P(t, 2.3, 3.3), t < 12 ? P(t, 9.2, 10.4) : 1 - P(t, 16.7, 17.6), P(t, 20.7, 21.3)) : 1); show(vig, land ? 1 : 0);
    // The line.
    let L, a = 0, b = 1, w = 8, halo = null;
    if (t < 2.5) { L = squig; b = P(t, 0.25, 1.9, 'io'); w = 9; }
    else if (t < 9.1) { const land2 = onLand(), k = P(t, 2.5, 3.7, 'lin'); L = k < 1 ? mix(squig, land2, k) : land2; w = lerp(9, 7, k); halo = `rgb(255 244 230/${0.85 * P(t, 4.6, 5.6)})`; a = 0; b = t < 3.7 ? 1 : 1; if (t > 3.7) { stroke(L, 0, 1, 'rgb(238 122 63/.35)', 4); b = P(t, 3.9, 7.9, 'io'); if (t < 4.1) { stroke(L, 0, 1, `rgb(238 122 63/${1 - P(t, 3.7, 4.1)})`, w); } } }
    else if (t < 12.6) { L = mix(onLand0(t), chart, P(t, 9.1, 10.3, 'lin'), 30); w = 7; }
    else if (t < 16.9) { L = mix(chart, outline, P(t, 12.6, 13.5, 'lin'), 20); w = 9; }
    else if (t < 21) { const k = P(t, 16.9, 17.9, 'lin'), l2 = onLand(); L = k < 1 ? mix(outline, mix(flat, l2, P(t, 17.1, 18, 'lin')), k) : l2; w = 7; }
    else if (t < 24.6) { L = mix(landLast || here, here, P(t, 21, 21.7, 'lin')); w = lerp(7, 2.2, P(t, 21, 21.8)); }
    else { L = mix(here, ridge, P(t, 24.5, 25.5, 'lin'), 40); w = lerp(2.2, 9, P(t, 24.5, 25.4)); }
    if (t > 8 && t < 9.1) memo = onLand(); if (t > 20.4 && t < 21) landLast = L;
    // The climb's chart.
    const ch = P(t, 9.9, 10.7) * (1 - P(t, 12.4, 12.8)); if (ch > 0) { g.globalAlpha = ch; const gr = g.createLinearGradient(0, 430, 0, 1010); gr.addColorStop(0, 'rgb(238 122 63/.5)'); gr.addColorStop(1, 'rgb(238 122 63/.04)'); const n = Math.floor(N * P(t, 9.9, 11, 'out')); g.beginPath(); g.moveTo(chart[0][0], 1010); for (let i = 0; i < n; i++) g.lineTo(...chart[i]); g.lineTo(chart[Math.max(0, n - 1)][0], 1010); g.fillStyle = gr; g.fill(); g.font = '500 21px Inter'; g.fillStyle = 'rgb(255 255 255/.62)'; for (const h of [1000, 2000, 3000]) { g.fillRect(56, cy(h), 608, 1); g.fillText(`${h.toLocaleString('en')} m`, 56, cy(h) - 9); } g.fillText('0 km', 56, 1046); g.textAlign = 'right'; g.fillText('17.29 km', 664, 1046); g.textAlign = 'left'; g.globalAlpha = 1; }
    // Every DOC track, lit outward from here.
    const nk = P(t, 21.4, 24, 'lin') * 1150, na = 1 - P(t, 24.4, 25); if (t > 21.3 && na > 0) { g.globalAlpha = na; g.lineWidth = 1.7; for (const l of net) { const q = clamp((nk - l.d) / 60); if (q <= 0) continue; g.strokeStyle = q < 1 ? '#fff' : '#f6cd6b'; const n = Math.max(1, Math.ceil(q * (l.q.length - 1))); g.beginPath(); g.moveTo(...l.q[0]); for (let i = 1; i <= n; i++) g.lineTo(...l.q[i]); g.stroke(); if (l.q.length < 4) { g.fillStyle = g.strokeStyle; g.beginPath(); g.arc(...l.q[0], 1.3, 0, 7); g.fill(); } } g.globalAlpha = 1; }
    if (t > 18 && t < 21) { const k = lerp(0.04, 0.6, P(t, 18, 21, 'lin')); stroke(L, 0, 1, C.orange, 6); const e = stroke(L, 0, k, '#ff3d2e', 9, '#fff'); if (e) { g.beginPath(); g.arc(...e, 44 + 5 * Math.sin(t * 6), 0, 7); g.fillStyle = 'rgb(42 125 255/.3)'; g.fill(); g.beginPath(); g.arc(...e, 17, 0, 7); g.fillStyle = '#2a7dff'; g.fill(); g.lineWidth = 6; g.strokeStyle = '#fff'; g.stroke(); } }
    else { const e = stroke(L, a, b, C.orange, w, halo); if (e && (t < 2.6 || (t > 3.9 && t < 8.4))) tip(e); }
    // Inside the phone the line has drawn: the app's own screen, painting and downloading.
    const pk = P(t, 13.2, 13.7) * (1 - P(t, 16.7, 17)); show(ph, pk); if (pk > 0) { const f = t < 15 ? lerp(4, 96, P(t, 13.6, 15, 'lin')) : t < 15.35 ? lerp(118, 132, P(t, 15, 15.35, 'lin')) : t < 16.1 ? lerp(134, 176, P(t, 15.35, 16.1, 'lin')) : 185; pg.drawImage(ads[Math.round(f)], 0, 12, 540, 948, 0, 0, 840, 1520); }
    const kd = P(t, 3.9, 7.9, 'io'), sa = hold(t, 4.3, 12.3, 0.4, 0.3); [s1, s2, s3].forEach((s, i) => { show(s, sa); }); if (sa) { const j = Math.floor(kd * (T.n - 1)); s1.v.textContent = `${(17.29 * kd).toFixed(2)} km`; let up = 0; for (let i = 1; i <= j; i++) up += Math.max(0, T.h[i] - T.h[i - 1]); up *= 2841 / climb; s2.v.textContent = `${Math.round(kd >= 1 ? 2841 : up).toLocaleString('en')} m`; s3.v.textContent = `${Math.round(kd >= 1 ? 3012 : Math.max(...T.h.subarray ? T.h.subarray(0, j + 1) : T.h.slice(0, j + 1))).toLocaleString('en')} m`; }
    PINS.forEach((p, i) => { const k = P(t, 10.7 + i * 0.16, 11.2 + i * 0.16, 'back'), q = chart[Math.floor(p.k * (N - 1))]; show(p.e, clamp(k * 2) * (1 - P(t, 12.3, 12.6))); p.e.style.transform = `translate(${q[0]}px,${q[1]}px) scale(${k})`; });
    a1.at(t, 0.5, 2.7); a2.at(t, 4, 8.7); a3.at(t, 9.6, 12.5); a4.at(t, 13.2, 16.8); a5.at(t, 17.3, 20.8); a6.at(t, 21.5, 24.4); end.at(t, 25.1);
  };
  let memo = null, landLast = null; const climb = (() => { let u = 0; for (let i = 1; i < T.n; i++) u += Math.max(0, T.h[i] - T.h[i - 1]); return u; })();
  // The line where the camera left it, whichever frame is drawn first.
  function onLand0() { if (!memo) { A.look(R, cam(9.09), 9.09); memo = onLand(); } return memo; }
  const s0 = seek; seek = (t) => { if (t >= 21 && !landLast) { A.look(R, cam(20.99), 20.99); landLast = onLand(); } if (t >= 9.1 && t < 12.6) { memo = null; } s0(t); };
})();
