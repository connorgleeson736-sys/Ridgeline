// "No bars. No worries.": the four signal bars are windows onto the walk. One goes dark at each stage, then the map takes the whole screen.
import * as A from '../engine.js';
const { P, hold, el, show, words, lerp, clamp, W, H } = A;
export const seconds = 27.5; export let seek;
export const ready = (async () => {
  A.initWorld(); const R = await A.region('gillespie'); const get = async (n) => (await fetch(`/geo/${n}`)).json();
  const [walk, tracks] = await Promise.all([get('gillespie_paths.json'), get('gillespie_tracks.json')]);
  const T = A.trace(R, walk[0].slice(40), 0.05), passI = T.h.indexOf(Math.max(...T.h)), kPass = passI / (T.n - 1), hutXZ = R.xz(169.0616607, -44.2048229);
  const kHut = T.xz.reduce((b, p, i) => { const d = Math.hypot(p[0] - hutXZ[0], p[1] - hutXZ[1]); return d < b[0] ? [d, i] : b; }, [9, 0])[1] / (T.n - 1);
  const others = tracks.map((p) => { const L = A.ribbon(A.trace(R, p, 0.08), { color: '#ffd768', halo: '#33270a', w: 2.6, ghost: 0.08 }); return L; });
  const line = A.ribbon(T, { color: '#ffd768', halo: '#33270a', w: 5 }), done = A.ribbon(T, { color: '#ff4a36', halo: '#ffffff', w: 5.5 });
  const gl = document.getElementById('gl'), ads = await Promise.all(Array.from({ length: 197 }, (_, i) => A.image(`/shots/ad/${String(i).padStart(3, '0')}.jpg`)));
  const vig = el('<div class="vig"></div>'), veil = el('<div style="inset:0;background:#0d0f12"></div>'), flash = el('<div style="inset:0;background:#fff"></div>');
  const G = [230, 420, 610, 800], BX = (i) => 48 + i * 160, outs = G.map((h, i) => el(`<div style="left:${BX(i)}px;top:${1136 - h}px;width:144px;height:${h}px;border-radius:20px;border:4px solid #3b4048"></div>`)), hits = G.map((h, i) => el(`<div style="left:${BX(i)}px;top:${1136 - h}px;width:144px;height:${h}px;border-radius:20px;background:#fff"></div>`));
  const F = (s) => `font:800 ${s}px/.88 Barlow;letter-spacing:-.025em`, big = (s, y = 96, z = 142) => words(s, '', `top:${y}px;${F(z)}`);
  const sub = (s) => words(s, '', `top:84px;font:600 44px/1 Barlow;letter-spacing:-.005em;color:#aeb4bd`);
  const q1 = sub('Four_bars'), q2 = sub('Three_bars'), q3 = sub('Two_bars'), q4 = sub('One_bar'), b1 = big('Car park.', 128), b2 = big('Swing|bridge.', 128), b3 = big('Bush|line.', 128), b4 = big('The|pass.', 128), b5 = words('No service', '', `top:560px;text-align:center;font:600 64px/1 Barlow;color:#ff5a47`);
  const c0 = big('No worries.', 150, 150), c1 = big("You're still|on the map.", 92, 134), c2 = big("The hut's still|7 km away.", 92, 126), c3 = big("The climb's still|2,181 m. Sorry.", 80, 110), c4 = big('Still|recording.', 92, 134), c5 = big('Just paint it|before you go.', 80, 120);
  const pill = (h, st = '') => el(`<div class="pin" style="font:650 24px/1.2 Inter;white-space:nowrap"><div style="position:absolute;transform:translate(-50%,-100%);margin-top:-34px;background:#fff;color:#14161a;border-radius:18px;padding:15px 22px;box-shadow:0 12px 34px rgb(0 0 0/.4);text-align:center;${st}">${h}</div></div>`);
  const grid = pill('Gillespie Pass · 1,609 m<br><span style="font-weight:500;font-size:20px;color:#5b616a">NZTM 1286 388 E 5102 451 N</span>'), hut = pill('Siberia Hut'), hutDot = el('<div class="pin"><div style="position:absolute;left:-22px;top:-22px;width:44px;height:44px;border-radius:50%;background:#1f8a4c;border:4px solid #fff;display:grid;place-items:center"><svg width="22" height="22" viewBox="0 0 24 24"><path fill="#fff" d="M12 3 3 11v10h6v-6h6v6h6V11z"/></svg></div></div>');
  const dot = el('<div class="pin"><div class="hl" style="position:absolute;left:-52px;top:-52px;width:104px;height:104px;border-radius:50%;background:rgb(42 125 255/.3)"></div><div style="position:absolute;left:-17px;top:-17px;width:34px;height:34px;border-radius:50%;background:#2a7dff;border:6px solid #fff;box-shadow:0 3px 14px rgb(0 0 0/.5)"></div></div>'), halo = dot.querySelector('.hl');
  const chip = el('<div style="left:48px;top:372px;font:650 27px/1 Inter;background:#fff;color:#14161a;border-radius:99px;padding:18px 26px;display:flex;gap:14px;align-items:center;box-shadow:0 8px 30px rgb(0 0 0/.35)"><span style="width:18px;height:18px;border-radius:5px;background:#e03e2d"></span><span class="v"></span></div>'), chipV = chip.querySelector('.v');
  // The phone's own status bar, all through the second half: still nothing.
  const stat = el('<div style="right:44px;top:36px;display:flex;gap:12px;align-items:center;font:600 26px/1 Inter"><span>No service</span><span style="display:flex;gap:4px;align-items:flex-end">' + [9, 14, 19, 24].map((h) => `<i style="width:6px;height:${h}px;border-radius:2px;background:rgb(255 255 255/.35)"></i>`).join('') + '</span></div>');
  const ph = A.phone('/shots/walk.jpg', { w: 420 }), pa = A.phone('', { w: 424, ratio: 1080 / 1920 * 0.985, android: true }), pc = document.createElement('canvas'); pc.width = 864; pc.height = 1540; pc.style.cssText = 'width:100%;height:100%;display:block'; pa.scr.append(pc); const pg = pc.getContext('2d');
  const end = A.endCard({ tag: 'No bars. No worries.' }), bar4 = el('<div style="left:0;top:262px;width:720px;display:flex;gap:12px;justify-content:center;align-items:flex-end;height:120px">' + [34, 62, 90, 118].map((h) => `<i style="width:28px;height:${h}px;border-radius:7px;border:4px solid rgb(255 255 255/.75)"></i>`).join('') + '</div>');
  const D = [6.1, 4.6, 3.1, 1.65], cut = 8.1; // when each bar goes (the tallest first), and when the map takes over
  const at = (k) => { const p = T.pos(k, 0); return [p.x, p.z, p.y]; };
  const KS = (t) => lerp(0.05, kPass, P(t, 0, 7, 'lin'));
  const camA = (t) => { const k = KS(t), a = at(clamp(k)), b = at(clamp(k + 0.05)); const h = 0.5 * (a[2] + b[2]); return [t, (a[0] + b[0]) / 2, (a[1] + b[1]) / 2, h + 0.5, 8.2 - t * 0.35, 262 + Math.sin(t * 0.5) * 12, 27, 42]; };
  const pp = at(kPass), hp = at(kHut), mid = [(pp[0] + hp[0]) / 2, (pp[1] + hp[1]) / 2];
  const camB = A.path([[7.6, pp[0], pp[1], 1.0, 3.2, 246, 20, 44], [8.6, pp[0], pp[1] + 0.3, 1.1, 8.2, 236, 17, 44], [10.8, pp[0], pp[1] + 0.2, 1.35, 7.4, 214, 20, 42], [13.2, pp[0], pp[1] + 0.2, 1.5, 4.8, 200, 26, 40], [15.0, mid[0], mid[1], 1.75, 8.6, 184, 30, 40], [16.4, mid[0], mid[1] + 0.2, 1.7, 9.4, 176, 31, 40], [19.2, mid[0], mid[1], 1.4, 10.4, 160, 26, 40], [22, mid[0] - 0.4, mid[1] - 0.6, 1.0, 8.6, 140, 24, 40], [27.5, mid[0], mid[1], 1.7, 13, 118, 13, 42]]);
  const rr = (x, y, w, h, r) => `M${x + r} ${y}h${w - 2 * r}a${r} ${r} 0 0 1 ${r} ${r}v${h - 2 * r}a${r} ${r} 0 0 1 ${-r} ${r}h${-(w - 2 * r)}a${r} ${r} 0 0 1 ${-r} ${-r}v${-(h - 2 * r)}a${r} ${r} 0 0 1 ${r} ${-r}z`;
  seek = (t) => {
    const second = t >= cut, open = P(t, cut, cut + 0.5, 'expo');
    if (!second) { A.light('gold'); A.sun(lerp(60, 40, t / 7), 30); A.look(R, camA(t), t, 1.6); } else { const d = P(t, 18.8, 20.6) * (1 - P(t, 23.4, 24.6)); A.light(t < 23.4 ? 'gold' : 'dawn', 'night', d * (t < 23.4 ? 0.86 : 0.86)); if (t > 23.4) A.light('night', 'dawn', 1 - d); A.sun(lerp(52, 100, P(t, 12, 22)), lerp(27, 11, P(t, 18, 24))); A.look(R, camB(t), t); }
    const live = D.map((d) => t < d); const fa = 1 - P(t, 23.7, 24.3); R.u.uSat.value = 0.78; line.set(1, fa); done.set(second ? lerp(kPass, kHut * 0.9 + kPass * 0.1, P(t, 13.2, 22.4, 'lin')) : KS(t) * 0.99, fa); others.forEach((o) => o.set(1, second ? fa : 0));
    if (t < 6.2 || second) A.draw(t);
    if (second) { gl.style.visibility = 'visible'; const g = open >= 0.995 ? 'none' : `path('${G.map((h, i) => { const y0 = 1136 - h; return rr(lerp(BX(i), i * 180 - 24, open), lerp(1136, -30, open), lerp(144, 230, open), lerp(40, 1340, open), 20); }).join('')}')`; gl.style.clipPath = g; }
    else { const on = G.map((h, i) => (live[i] ? rr(BX(i), lerp(1136 - 30, 1136 - h, P(t, 0.05 + i * 0.07, 0.5 + i * 0.07, 'expo')), 144, lerp(30, h, P(t, 0.05 + i * 0.07, 0.5 + i * 0.07, 'expo')), 20) : '')).join(''); gl.style.visibility = on ? 'visible' : 'hidden'; gl.style.clipPath = on ? `path('${on}')` : 'none'; }
    outs.forEach((o, i) => { const k = P(t, D[i], D[i] + 0.12, 'lin'), sh = t > D[i] ? Math.exp(-(t - D[i]) * 9) * Math.sin((t - D[i]) * 60) * 9 : 0; show(o, second ? 0 : k * (1 - 0.35 * P(t, 6.6, 7.2))); o.style.transform = `translateX(${sh}px)`; show(hits[i], second ? 0 : t > D[i] ? Math.exp(-(t - D[i]) * 11) : 0); });
    show(veil, 0); show(vig, second ? 1 : 0); show(flash, second ? 0.85 * Math.exp(-(t - cut) * 7) : 0);
    q1.at(t, 0.25, 1.62); b1.at(t, 0.3, 1.65); q2.at(t, 1.72, 3.07); b2.at(t, 1.76, 3.1); q3.at(t, 3.17, 4.57); b3.at(t, 3.21, 4.6); q4.at(t, 4.67, 6.07); b4.at(t, 4.71, 6.1); b5.at(t, 6.55, cut + 0.02, { o: 0.05 });
    c0.at(t, cut + 0.12, 10.5); c1.at(t, 10.7, 13.1); c2.at(t, 13.3, 15.9); c3.at(t, 16.1, 18.9); c4.at(t, 19.1, 21); c5.at(t, 21.2, 24);
    show(stat, hold(t, cut + 0.5, 24, 0.3, 0.3));
    const kDot = second ? lerp(kPass, kHut * 0.9 + kPass * 0.1, P(t, 13.2, 22.4, 'lin')) : 0, dp = T.pos(kDot), dq = A.project(dp), da = second ? hold(t, 8.6, 21.2, 0.4, 0.3) * (1 - hold(t, 16, 18.9)) : 0; show(dot, dq.front ? da : 0); dot.style.transform = `translate(${dq.x}px,${dq.y}px)`; halo.style.transform = `scale(${1 + 0.16 * Math.sin(t * 5)})`;
    show(grid, hold(t, 11, 13.1, 0.3, 0.25)); grid.style.transform = `translate(${clamp(dq.x, 210, 510)}px,${dq.y}px)`;
    const hq = A.project(R.at(169.0616607, -44.2048229, 15)), ha = hold(t, 13.5, 15.9, 0.3, 0.25); show(hut, ha); show(hutDot, ha); hut.style.transform = hutDot.style.transform = `translate(${hq.x}px,${hq.y}px)`;
    const a = P(t, 16.1, 16.9, 'expo') - P(t, 18.6, 19.1, 'in'); ph.place(360, 810 + (1 - a) * 1000, 1, 3, lerp(20, -6, a), 0, t > 16 && t < 19.2 ? 1 : 0);
    show(chip, hold(t, 19.3, 21.1, 0.3, 0.25)); chipV.textContent = `Recording · ${((kDot - kPass) * T.km + 26.42).toFixed(2)} km`;
    const e = P(t, 21.2, 22, 'expo') - P(t, 23.7, 24.2, 'in'); pa.place(360, 800 + (1 - e) * 1000, 1, 3, lerp(-20, 6, e), 0, t > 21.1 && t < 24.3 ? 1 : 0); if (t > 21 && t < 24.4) { const f = t < 23 ? lerp(4, 96, P(t, 21.7, 23, 'lin')) : lerp(134, 180, P(t, 23, 23.8, 'lin')); pg.drawImage(ads[Math.round(f)], 0, 0, 540, 960, 0, 0, 864, 1540); }
    show(bar4, 0); end.at(t, 24.3);
  };
})();
