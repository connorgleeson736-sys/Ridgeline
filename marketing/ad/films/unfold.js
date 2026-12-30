// "The map stands up": a paper Topo50 sheet rises into the real mountain, dawn to night to dawn.
import * as A from '../engine.js';
const { P, hold, el, css, show, words, lerp, env } = A;
export const seconds = 28.5; export let seek; let R, sheet;
export const ready = (async () => {
  A.initWorld(); R = await A.region('aoraki', { topo: true });
  const get = async (n) => (await fetch(`/geo/${n}`)).json();
  const [hooker, all] = await Promise.all([get('hooker_paths.json'), get('aoraki_tracks.json')]);
  const lines = all.map((p) => { const T = A.trace(R, p, 0.05); return { T, L: A.ribbon(T, { color: '#ffd768', halo: '#3b2c08', w: 3.4, ghost: 0.12 }) }; });
  const walk = A.trace(R, hooker[0]), rec = A.ribbon(walk, { color: '#ff4a36', halo: '#ffe9e4', w: 5 });
  const cloud = A.clouds(R, 1.18), peak = R.at(170.1418, -43.595, 60), hut = R.at(170.0644, -43.7209, 20), village = R.at(170.0966, -43.7345, 20);
  const vig = el('<div class="vig"></div>');
  const big = 'font:800 98px/0.98 Archivo;letter-spacing:-.045em';
  const t1 = words('You know|the map.', '', `top:112px;${big};color:#1b1c1e`), t2 = words('Now meet|the mountain.', '', `top:112px;${big.replace('98', '84')}`), t3 = words('Every ridge.|Every valley.', '', `top:112px;${big.replace('98', '90')}`), t4 = words('Every DOC|track and hut.', '', `top:112px;${big.replace('98', '84')}`);
  const t5 = words('Plan it.', '', `top:112px;${big}`), t6 = words('Paint it offline.', '', `top:112px;${big.replace('98', '80')}`), t7 = words('No signal.|Still found.', '', `top:112px;${big}`);
  const label = (n, sub, c = '#fff') => { const e = el(`<div class="pin" style="font:650 23px/1.15 Inter;color:${c};text-shadow:0 1px 3px #000,0 0 14px rgb(0 0 0/.7);white-space:nowrap"><div style="position:absolute;transform:translate(-50%,-100%);text-align:center;padding-bottom:16px"><b>${n}</b><br><span style="font-weight:500;font-size:19px;opacity:.85">${sub}</span></div><div style="position:absolute;left:-6px;top:-6px;width:12px;height:12px;border-radius:50%;background:#fff;border:3px solid #14161a"></div></div>`); e.to = (p, a) => { const q = A.project(p); show(e, q.front ? a : 0); e.style.transform = `translate(${q.x}px,${q.y}px)`; }; return e; };
  const lp = label('Aoraki/Mount Cook', '3,724 m'), lh = label('Mueller Hut', '28 bunks · 1,811 m');
  const dot = el('<div class="pin"><div style="position:absolute;left:-46px;top:-46px;width:92px;height:92px;border-radius:50%;background:rgb(42 125 255/.28)" class="hl"></div><div style="position:absolute;left:-15px;top:-15px;width:30px;height:30px;border-radius:50%;background:#2a7dff;border:5px solid #fff;box-shadow:0 2px 12px rgb(0 0 0/.5)"></div></div>'), halo = dot.querySelector('.hl');
  const chip = el('<div style="left:48px;top:340px;font:650 27px/1 Inter;background:#fff;color:#14161a;border-radius:99px;padding:18px 26px;display:flex;gap:14px;align-items:center;box-shadow:0 8px 30px rgb(0 0 0/.35)"><span style="width:18px;height:18px;border-radius:5px;background:#e03e2d"></span><span class="v"></span></div>'), chipV = chip.querySelector('.v');
  const ph1 = A.phone('/shots/route.jpg', { w: 400 }), ph2 = A.phone('/shots/offline.jpg', { w: 400 }), veil = el('<div style="inset:0;background:#0c1017"></div>'); A.stage.insertBefore(veil, t1);
  const end = A.endCard({ tag: 'See the hill before you climb it.' });
  // time, x, z, height, distance, bearing, pitch, fov
  const cam = A.path([[0, 1.2, -1.2, 0, 7.2, -14, 60, 38], [3.6, 1.7, -3.6, 0.2, 9.5, -6, 46, 38], [7.2, 2.3, -5.2, 2.6, 12.5, 8, 16, 40], [11.8, 2.4, -5.4, 3.3, 10.8, 66, 10, 40], [13.4, 0.4, 1.2, 1.4, 11.5, 28, 22, 42], [16.6, -1.6, 7.0, 1.0, 9.2, -8, 30, 42], [20.6, -0.8, 6.6, 0.9, 8.6, -16, 27, 42], [24.2, -0.4, 5.2, 1.0, 9.4, 2, 24, 42], [28.5, 1.8, -4.6, 2.3, 15.5, 12, 7, 40]]);
  seek = (t) => {
    const rise = P(t, 3.1, 6.6), u = R.u; R.rise = Math.max(0.0001, rise); u.uRise.value = R.rise;
    u.uA.value = 0; u.uB.value = 1; u.uAt.value.set(2.56, -5.56); u.uDir.value.set(9, 0); u.uSoft.value = 0.5;
    // The printed sheet gives way to the land from the summit outward (mask 1 = B inside the front: so A and B swap).
    u.uA.value = 1; u.uB.value = 0; u.uWipe.value = lerp(-2.5, 24, P(t, 3.7, 7.6, 'io')); u.uEdge.value = 0.9 * hold(t, 3.6, 7.6, 0.5, 0.8); if (t > 8) { u.uA.value = 0; u.uWipe.value = -5; }
    u.uContour.value = 0.85 * P(t, 4.4, 6) * (1 - P(t, 8.2, 10)); R.far.visible = t > 5.2; u.uReveal.value = 1;
    if (t < 3.2) { A.light('gold'); A.sun(95, 38); } else if (t < 12) { A.light('gold', 'dawn', 0.35 * P(t, 7, 9) ); A.sun(lerp(95, 74, P(t, 3, 11)), lerp(38, 13, P(t, 3.2, 8))); }
    else if (t < 20.2) { A.light('gold'); A.sun(lerp(74, 60, P(t, 12, 16)), lerp(13, 24, P(t, 12, 14))); } else { A.light(t < 24.3 ? 'night' : 'night', 'dawn', P(t, 23.7, 26)); A.sun(82, lerp(18, 7, P(t, 24, 27))); }
    A.look(R, cam(t), t);
    A.skyInk(t < 6 ? 1 - P(t, 4.6, 5.8) : 0, '#e9e2d0'); if (t < 5.2) env.fog = 0;
    cloud.visible = t > 6.4; cloud.a.value = (P(t, 6.6, 9) * (1 - P(t, 12, 13.6)) + P(t, 24.6, 26.4)) * 0.96; cloud.cov.value = 0.46;
    const trk = P(t, 12.6, 15.4, 'out') * (1 - P(t, 20.4, 20.9)); lines.forEach(({ L }, i) => L.set(P(t, 12.6 + (i % 7) * 0.12, 14.6 + (i % 7) * 0.16), trk > 0 ? 1 - P(t, 20.4, 20.9) : 0));
    A.draw(t);
    show(vig, P(t, 4, 7)); lp.to(peak, hold(t, 7.9, 11.4, 0.5, 0.4)); lh.to(hut, hold(t, 14.3, 16.7, 0.4, 0.3) * (1 - P(t, 16.4, 16.7)));
    t1.at(t, 0.35, 3.15); t2.at(t, 4.5, 7.4); t3.at(t, 8.2, 11.5); t4.at(t, 12.7, 16.4);
    const v = P(t, 16.4, 17) * (1 - P(t, 20.4, 21)); show(veil, v * 0.66);
    const a = P(t, 16.5, 17.4, 'expo'), b = P(t, 18.4, 19.2, 'expo'), c = P(t, 20.4, 20.9, 'in');
    ph1.place(360 - b * 660, 770 + (1 - a) * 1000 + c * 900, 1, 6 - a * 4, lerp(-26, -7, a) - b * 24, 0, t > 16.4 && t < 19.6 ? 1 : 0); ph2.place(360 + (1 - b) * 700, 770 + c * 1100, 1, 2, lerp(30, 8, b), 0, t > 18.3 && t < 21 ? 1 : 0);
    t5.at(t, 16.8, 18.5); t6.at(t, 18.7, 20.6);
    const night = hold(t, 20.9, 24.5, 0.4, 0.4), k = lerp(0.12, 0.92, P(t, 21, 24.6, 'lin')); rec.set(k, night); const q = A.project(walk.pos(k)); show(dot, q.front ? night : 0); dot.style.transform = `translate(${q.x}px,${q.y}px)`; halo.style.transform = `scale(${1 + 0.18 * Math.sin(t * 5)})`;
    show(chip, night); chipV.textContent = `Recording · ${(walk.km * k).toFixed(2)} km`; t7.at(t, 21.2, 24.4);
    end.at(t, 25);
  };
})();
