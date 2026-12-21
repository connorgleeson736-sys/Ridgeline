// "Kea steal everything": the kea from the app's icon takes the full stop, the view, the route line and finally the signal.
import * as A from '../engine.js';
const { P, hold, el, show, words, lerp, clamp, W, H, C } = A;
export const seconds = 28; export let seek;
export const ready = (async () => {
  A.initWorld(); const R = await A.region('aoraki'); const get = async (n) => (await fetch(`/geo/${n}`)).json();
  const [hooker, mueller] = await Promise.all([get('hooker_paths.json'), get('mueller_paths.json')]);
  const T = A.trace(R, hooker[0], 0.03), route = A.ribbon(T, { color: C.orange, w: 6 }), cloud = A.clouds(R, 1.2), peak = R.at(170.1418, -43.595, 60);
  const vig = el('<div class="vig"></div>'), skyb = el('<div style="inset:0;background:linear-gradient(#74b4ff,#8cc4ff 45%,#b5ddff)"></div>'), dark = el('<div style="inset:0;background:#14161a"></div>');
  const box = el('<div style="left:0;top:0;border-radius:92px;overflow:hidden;background:linear-gradient(#74b4ff,#8cc4ff 45%,#b5ddff)"></div>');
  const F = (z) => `font:780 ${z}px/.98 Fraunces;letter-spacing:-.035em;font-variation-settings:"SOFT" 60,"WONK" 1,"opsz" 144`, tx = (s, z = 100, y = 104, c = '#fff') => words(s, '', `top:${y}px;${F(z)};color:${c}`);
  const t1 = tx('Kea steal|everything', 112, 170), t2 = tx('So we stole|their view.', 108), t3 = tx('Every peak,|in 3D.', 104), t4 = tx('Pull a line,|plan a route.', 98), t5 = tx('Drop pins on|the good bits.', 98), t6 = tx('Paint your|maps offline.', 100), t7 = tx('Then it took|the signal.', 104), t8 = tx("You won't|miss it.", 112);
  const stop = el(`<div style="width:26px;height:26px;border-radius:50%;background:#fff;left:0;top:0"></div>`);
  const bars = el('<div style="left:0;top:0;width:240px;height:190px;display:flex;gap:18px;align-items:flex-end">' + [58, 102, 146, 190].map((h) => `<i style="width:46px;height:${h}px;border-radius:12px;background:#fff;box-shadow:0 10px 30px rgb(0 0 0/.3)"></i>`).join('') + '</div>');
  const label = el('<div class="pin" style="font:650 24px/1.15 Inter;text-shadow:0 1px 3px #000,0 0 14px rgb(0 0 0/.7);white-space:nowrap"><div style="position:absolute;transform:translate(-50%,-100%);text-align:center;padding-bottom:16px"><b>Aoraki/Mount Cook</b><br><span style="font-weight:500;font-size:20px;opacity:.85">3,724 m</span></div><div style="position:absolute;left:-6px;top:-6px;width:12px;height:12px;border-radius:50%;background:#fff;border:3px solid #14161a"></div></div>');
  const PINS = [['#2f7fd6', 'M12 3c4 5 6 8 6 11a6 6 0 0 1-12 0c0-3 2-6 6-11z', 0.2], ['#1f8a4c', 'M12 4 4 19h5l3-6 3 6h5z', 0.5], ['#8248b8', 'M8 6l1.5-2h5L16 6h4v13H4V6zM12 9a3.6 3.6 0 1 0 0 7.2A3.6 3.6 0 0 0 12 9z', 0.8], ['#d6352b', 'M10.5 4h3v10h-3zM10.5 17h3v3h-3z', 0.98]].map(([c, d, k]) => ({ k, e: el(`<div class="pin"><div style="position:absolute;left:-6px;top:-30px;width:12px;height:32px;clip-path:polygon(0 0,100% 0,50% 100%);background:#fff"></div><div style="position:absolute;left:-38px;top:-100px;width:76px;height:76px;border-radius:50%;background:${c};border:5px solid #fff;display:grid;place-items:center;box-shadow:0 12px 30px rgb(0 0 0/.45)"><svg width="42" height="42" viewBox="0 0 24 24"><path fill="#fff" fill-rule="evenodd" d="${d}"/></svg></div></div>`) }));
  const dot = el('<div class="pin"><div class="hl" style="position:absolute;left:-52px;top:-52px;width:104px;height:104px;border-radius:50%;background:rgb(42 125 255/.32)"></div><div style="position:absolute;left:-17px;top:-17px;width:34px;height:34px;border-radius:50%;background:#2a7dff;border:6px solid #fff"></div></div>'), halo = dot.querySelector('.hl');
  const end = A.endCard({ tag: "New Zealand, from a kea's-eye view." });
  // The kea: the icon's own artwork, its wing hinged at the shoulder.
  const kea = el('<div style="left:0;top:0;width:732px;height:710px;transform-origin:0 0"><img class="far" src="/shots/kea-wing.png" style="position:absolute;left:14px;top:-4px;filter:brightness(.62)"><img src="/shots/kea-body.png" style="position:absolute;left:0;top:0"><img class="near" src="/shots/kea-wing.png" style="position:absolute;left:0;top:0"></div>'), nearW = kea.querySelector('.near'), farW = kea.querySelector('.far'); nearW.style.transformOrigin = farW.style.transformOrigin = '492px 442px';
  const flap = (n, f) => { n.style.transform = `rotate(${lerp(34, 0, f)}deg) scaleY(${lerp(-0.62, 1, f)}) skewX(${lerp(-10, 0, f)}deg)`; };
  /** The kea's middle at x,y; s its width against the artwork; dir 1 faces right; f the wing (1 up, 0 down). */
  const bird = (x, y, s, rot = 0, dir = 1, f = 1, a = 1, still = false) => { show(kea, a); kea.style.transform = `translate(${x}px,${y}px) rotate(${rot}deg) scale(${s * dir},${s}) translate(-380px,-400px)`; flap(nearW, f); flap(farW, clamp(f * 0.9 + 0.06)); show(farW, still ? 0 : a); };
  const wing = (t, hz = 2.6) => { const p = (t * hz) % 1; return p < 0.42 ? 1 - A.ease.io(p / 0.42) : A.ease.io((p - 0.42) / 0.58); };
  // The painted maps: the app's yellow cells, along the kea's sweep.
  const pc = R.paint.getContext('2d'), sweep = (k) => [lerp(-2.6, 3.2, k) + Math.sin(k * 6.2) * 1.3, lerp(8.6, 2.6, k)], cell = R.km / 128;
  const paint = (k) => { pc.fillStyle = '#000'; pc.fillRect(0, 0, 128, 128); pc.fillStyle = '#fff'; for (let q = 0; q <= k; q += 0.004) { const [x, z] = sweep(q), r = 1.15; for (let i = Math.floor((x - r) / cell); i <= (x + r) / cell; i++) for (let j = Math.floor((z - r) / cell); j <= (z + r) / cell; j++) if (Math.hypot((i + 0.5) * cell - x, (j + 0.5) * cell - z) < r) pc.fillRect(i + 64, j + 64, 1, 1); } R.paintTex.needsUpdate = true; };
  const ground = (x, z, up = 0.02) => new A.THREE.Vector3(x, R.ground(x, z) / 1000 + up, z);
  const cam = A.path([[2.4, 2.4, -3.8, 2.6, 15, 24, 8, 44], [5, 2.4, -4.6, 2.9, 11.5, 14, 11, 42], [8.6, 1.6, -4.4, 2.8, 9.2, -24, 13, 42], [9.8, -0.3, 5.0, 1.1, 8.6, -4, 34, 40], [15.4, -0.7, 6.6, 0.9, 6.8, 14, 37, 40], [16.6, 0.4, 4.8, 0.9, 14.2, 6, 48, 40], [19.4, 0.6, 4.4, 0.9, 13.4, -4, 44, 40], [20.4, -0.5, 6.0, 1.0, 8.6, -8, 26, 42], [24, -0.4, 5.6, 1.1, 8.0, 4, 23, 42], [28, 1.8, -3.6, 2.7, 15, 14, 8, 42]]);
  const IC = { x: 170, y: 560, s: 380 }, inIcon = [360 + 6, 750 + 2, 380 / 512 * 0.487 * 1.02];
  const fly = A.path([[2.35, 366, 752, 0.37, 0], [3.0, 470, 560, 0.62, -16], [3.8, 330, 760, 0.95, -4], [5.4, 300, 860, 0.66, -9], [7.4, 420, 800, 0.52, -13], [8.7, 900, 480, 0.3, -20]]);
  await document.fonts.load('780 112px Fraunces'); const everyW = t1.querySelectorAll('i')[2].getBoundingClientRect().width;
  seek = (t) => {
    const world = t > 2.3; document.getElementById('gl').style.visibility = world ? 'visible' : 'hidden';
    const night = P(t, 20.4, 22) * (1 - P(t, 24.3, 26));
    if (world) {
      if (t < 20.4) A.light('gold'); else if (t < 24.2) A.light('gold', 'night', night * 0.94); else A.light('dawn', 'night', night * 0.94);
      A.sun(t < 9 ? lerp(84, 70, P(t, 2, 9)) : t < 24.2 ? 62 : 80, t < 9 ? 22 : t < 24.2 ? 34 : 14);
      paintK: { const k = P(t, 16.3, 18.9); if (t > 16 && t < 20.6) paint(k); R.u.uPaintK.value = t > 16.2 && t < 20.6 ? 0.62 * (1 - P(t, 20, 20.5)) : 0; }
      cloud.visible = t < 9.4 || t > 24; cloud.a.value = t < 9.4 ? 0.95 * (1 - P(t, 8.4, 9.3)) : 0.95 * P(t, 24.4, 26); cloud.cov.value = 0.45;
      const rk = P(t, 9.3, 12.2); route.set(rk, t > 9.2 && t < 24.2 ? 1 - P(t, 23.8, 24.2) : 0); A.look(R, cam(t), t); A.draw(t);
    }
    show(vig, world ? 0.95 : 0); show(dark, t < 3 ? 1 - P(t, 2.35, 2.9, 'lin') : 0); show(skyb, 0);
    // The icon, its sky growing until it is the sky.
    const g = P(t, 2.3, 3.0, 'in'), z = lerp(1, 6, g), pop = P(t, 0, 0.5, 'back'); show(box, t < 3.05 ? 1 - P(t, 2.75, 3.05) : 0); const s = IC.s * (0.7 + 0.3 * pop) * z; box.style.width = box.style.height = `${s}px`; box.style.borderRadius = `${s * 0.23}px`; box.style.transform = `translate(${360 - s / 2}px,${750 - s / 2}px)`;
    // The full stop it takes.
    const sx = 48 + everyW + 6, sy = 361; let kx, ky;
    if (t < 2.35) {
      const go = P(t, 1.0, 1.42, 'io'), back = P(t, 1.62, 2.15, 'io'); const q = go * (1 - back); kx = lerp(inIcon[0], sx - 118, q); ky = lerp(inIcon[1], sy + 74, q); const sc = lerp(inIcon[2], 0.42, q) * (0.7 + 0.3 * pop); const mv = t > 0.92 && t < 2.2;
      bird(kx, ky, sc, lerp(0, -14, q) + (t < 0.95 ? Math.sin(t * 9) * 1.5 : 0), 1, mv ? wing(t - 0.92, 4.4) : 1, clamp(pop * 1.6), !mv);
      const took = t > 1.46; show(stop, P(t, 0.55, 0.7)); const bx = took ? kx + 370 * sc * 0.93 : sx, by = took ? ky - 10 * sc : sy; stop.style.transform = `translate(${bx}px,${by}px)`;
    } else {
      show(stop, 0);
      if (t < 8.7) { const [, x, y, s2, r] = fly(t); kx = x; ky = y; bird(x, y, s2, r, 1, t > 5.2 && t < 6.3 ? lerp(wing(5.2), 0.86, P(t, 5.2, 5.5)) : t >= 6.3 ? lerp(0.86, wing(t), P(t, 6.3, 6.6)) : wing(t), 1); }
      else if (t < 12.7) { const k = P(t, 9.3, 12.2), a = A.project(T.pos(k, 0.03)), b = A.project(T.pos(clamp(k + 0.03), 0.03)), dir = P(t, 9.3, 12.2) < 0.02 ? 1 : 1, off = 1 - P(t, 8.9, 9.4, 'out'), away = P(t, 12.2, 12.7, 'in'); bird(a.x - 78 + off * -500 + away * 600, a.y - 64 - off * 260 - away * 300, 0.36, -10 + clamp((b.y - a.y) * 0.4, -14, 14), dir, wing(t, 3.2), 1); }
      else if (t < 15.6) { const k = P(t, 12.8, 15.3, 'lin'), a = A.project(T.pos(clamp(lerp(-0.05, 1.1, k)), 0.03)); bird(lerp(-240, 960, k), Math.max(470, a.y - 190) - Math.sin(k * 9) * 26, 0.42, -6 + Math.cos(k * 9) * 8, 1, wing(t, 2.8), 1); }
      else if (t < 19.6) { const k = P(t, 16.3, 18.9), [x, z] = sweep(k), a = A.project(ground(x, z, 0.3)), off = 1 - P(t, 15.8, 16.3, 'out'), away = P(t, 18.9, 19.5, 'in'); bird(a.x - off * 600 + away * 500, Math.max(455, a.y - 40) - away * 700, 0.4, -16, 1, lerp(0.75, wing(t, 2), 0.35), 1); }
      else if (t < 22.2) { const go = P(t, 20.2, 20.75, 'io'), off = P(t, 20.95, 21.8, 'in'); kx = lerp(-260, 250, go) + off * 900; ky = lerp(420, 640, go) - off * 420; bird(kx, ky, 0.62, lerp(12, -10, go) - off * 12, 1, wing(t, 3.4), 1); }
      else if (t > 24.35) { const k = P(t, 24.35, 25.4, 'io'); bird(lerp(-220, 360, k), lerp(980, 490, k), lerp(0.7, 0.174, k), lerp(-24, 0, k), 1, k < 0.98 ? wing(t, 3) : 1, 1 - P(t, 25.4, 25.5, 'lin')); }
      else show(kea, 0);
    }
    // The signal it takes.
    const up = P(t, 19.7, 20.15, 'back'), off = P(t, 20.95, 21.8, 'in'), tk = t > 20.95; show(bars, t > 19.6 && t < 22 ? clamp(up * 2) : 0); bars.style.transform = tk ? `translate(${kx + 200}px,${ky - 80}px) rotate(${off * 24}deg)` : `translate(${450}px,${560 + (1 - up) * 60}px) scale(${0.8 + 0.2 * up})`;
    PINS.forEach((p, i) => { const h = 13.05 + i * 0.5, k = P(t, h, h + 0.42, 'back'), q = A.project(T.pos(p.k, 0.02)), a = t > h && t < 16 ? 1 - P(t, 15.4, 15.8) : 0; show(p.e, a); p.e.style.transform = `translate(${q.x}px,${q.y - (1 - k) * 260}px)`; });
    const lq = A.project(peak); show(label, lq.front ? hold(t, 5.4, 8.3, 0.4, 0.3) : 0); label.style.transform = `translate(${lq.x}px,${lq.y}px)`;
    const dk = lerp(0.3, 0.62, P(t, 21, 24.4, 'lin')), dq = A.project(T.pos(dk, 0.02)); show(dot, hold(t, 21.9, 24.4, 0.4, 0.3)); dot.style.transform = `translate(${dq.x}px,${dq.y}px)`; halo.style.transform = `scale(${1 + 0.16 * Math.sin(t * 5)})`;
    t1.at(t, 0.15, 2.4, { gap: 0.09 }); t2.at(t, 3.0, 5.2); t3.at(t, 5.5, 8.4); t4.at(t, 9.3, 12.5); t5.at(t, 12.9, 15.6); t6.at(t, 16.2, 19.4); t7.at(t, 19.7, 21.9); t8.at(t, 22.1, 24.4);
    end.at(t, 25.2); if (t < 25.4) show(end.querySelector('.icon'), 0); else { show(end.querySelector('.icon'), 1); end.querySelector('.icon').style.transform = `scale(${1 + 0.08 * Math.exp(-(t - 25.4) * 6)})`; }
  };
})();
