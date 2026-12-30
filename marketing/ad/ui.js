// The app's own bottom sheets, rebuilt from its source in the app's units (1 dp = 1 CSS px, then zoomed).
// Sizes, colours and wording: native-wgpu/android/.../{NativeUi,NativeSheet,PlannerUi,ElevationProfileView,FieldUi,TrackSheet,OfflineUi,Compare}.kt.
// tools/uicheck.cjs lays them over real captures of the app.
import { el, clamp } from './engine.js';

const paper = '#fafafa', ink = 'rgb(34,37,42)', muted = 'rgb(98,103,111)', line = 'rgb(216,219,224)', chip = 'rgb(236,238,241)', grip = 'rgb(141,145,152)', red = 'rgb(224,62,45)', link = 'rgb(194,51,31)', clay = 'rgb(186,99,53)';
export const DETAIL = ['#e0503a', '#ef8a2b', '#e8c22e', '#3fae5a'];
export const NAMES = ['Overview', 'Standard', 'Detailed', 'Maximum'], KIND = ['#2e7d46', '#2478d6', '#d8342b', '#8a49b8', '#e8831f'];
/** Android text: its own line height, with the font's padding above and below. */
const T = (s, size, o = '') => `<div class="t" style="font-size:${size}px;${o}">${s}</div>`;
const B = 'font-weight:700;', M = 'font-weight:500;', mute = `color:${muted};`;
export const style = `@font-face{font-family:Roboto;src:url(/fonts/roboto-400.ttf);font-weight:400}@font-face{font-family:Roboto;src:url(/fonts/roboto-500.ttf);font-weight:500}@font-face{font-family:Roboto;src:url(/fonts/roboto-700.ttf);font-weight:700}
.ui,.ui *{box-sizing:border-box}.ui{position:absolute;left:0;bottom:0;width:360px;background:${paper};color:${ink};border-radius:20px 20px 0 0;font-family:Roboto;box-shadow:0 -3px 14px rgb(0 0 0/.22);overflow:hidden;text-rendering:geometricPrecision}
.ui .t{line-height:1.172;padding:.128em 0 .027em;white-space:nowrap}.ui .row{display:flex}.ui .btn{display:flex;align-items:center;justify-content:center;border:1px solid ${line};border-radius:7px;background:#fff;font-weight:500;white-space:nowrap;flex:1 1 0;min-width:0}
.ui .btn.on{background:${ink};color:#fff;border-color:${line}}.ui .abs{position:absolute}.ui .rule{height:.67px;background:${line}}`;
const handle = (top) => `<div class="abs" style="left:calc(50% - 16px);top:${top}px;width:32px;height:4px;border-radius:2px;background:${grip}"></div>`;
const cross = (top, h = 28) => `<svg class="abs" style="right:18px;top:${top + h / 2 - 5}px" width="10" height="10" viewBox="0 0 10 10"><path d="M1.2 1.2l7.6 7.6M8.8 1.2L1.2 8.8" stroke="${ink}" stroke-width="1.9"/></svg>`;
const stat = (l, v, i) => `<div style="flex:1 1 0;margin-left:${i ? 8 : 0}px;min-height:40px;display:flex;flex-direction:column;justify-content:center;text-align:center"><div style="font-size:10.4px;line-height:1.172;padding-top:.128em;color:${muted}">${l}</div><div data-v style="font-size:16.25px;line-height:1.172;padding-bottom:.027em;white-space:nowrap">${v}</div></div>`;
const btn = (s, size, o = '', cls = '') => `<div class="btn ${cls}" style="font-size:${size}px;${o}">${s}</div>`;

/** A waypoint's round badge (FieldUi.WaypointIcon) in a box [w] wide; as a map pin 28 x 38. */
export function badge(kind, w, pin = false) {
  const r = w * (pin ? 0.46 : 0.48), cx = w / 2, cy = pin ? r + 1 : w / 2, h = pin ? 38 * (w / 28) : w, s = r * 0.52, c = KIND[kind], f = (x) => x.toFixed(2);
  const sym = [
    `<path fill="#fff" d="M${f(cx)} ${f(cy - s)}L${f(cx + s * 1.05)} ${f(cy + s * 0.8)}H${f(cx - s * 1.05)}z"/><path fill="${c}" d="M${f(cx)} ${f(cy - s * 0.05)}L${f(cx + s * 0.35)} ${f(cy + s * 0.8)}H${f(cx - s * 0.35)}z"/>`,
    `<path fill="#fff" d="M${f(cx)} ${f(cy - s * 1.05)}C${f(cx + s * 0.4)} ${f(cy - s * 0.4)} ${f(cx + s * 0.85)} ${f(cy)} ${f(cx + s * 0.85)} ${f(cy + s * 0.3)}C${f(cx + s * 0.85)} ${f(cy + s * 0.8)} ${f(cx + s * 0.45)} ${f(cy + s * 1.05)} ${f(cx)} ${f(cy + s * 1.05)}C${f(cx - s * 0.45)} ${f(cy + s * 1.05)} ${f(cx - s * 0.85)} ${f(cy + s * 0.8)} ${f(cx - s * 0.85)} ${f(cy + s * 0.3)}C${f(cx - s * 0.85)} ${f(cy)} ${f(cx - s * 0.4)} ${f(cy - s * 0.4)} ${f(cx)} ${f(cy - s * 1.05)}z"/>`,
    `<rect fill="#fff" x="${f(cx - s * 0.17)}" y="${f(cy - s * 0.95)}" width="${f(s * 0.34)}" height="${f(s * 1.3)}" rx="${f(s * 0.12)}"/><circle fill="#fff" cx="${f(cx)}" cy="${f(cy + s * 0.75)}" r="${f(s * 0.19)}"/>`,
    `<rect fill="#fff" x="${f(cx - s)}" y="${f(cy - s * 0.55)}" width="${f(s * 2)}" height="${f(s * 1.35)}" rx="${f(s * 0.22)}"/><rect fill="#fff" x="${f(cx - s * 0.35)}" y="${f(cy - s * 0.8)}" width="${f(s * 0.7)}" height="${f(s * 0.3)}"/><circle fill="${c}" cx="${f(cx)}" cy="${f(cy + s * 0.12)}" r="${f(s * 0.38)}"/>`,
  ][kind];
  return `<svg width="${w}" height="${h}" viewBox="0 0 ${w} ${h}" style="display:block">${pin ? `<ellipse cx="${cx}" cy="${h - 2}" rx="${f(r * 0.45)}" ry="2" fill="rgb(0 0 0/.27)"/><path fill="${c}" d="M${cx} ${h - 2}L${f(cx - r * 0.62)} ${f(cy + r * 0.72)}H${f(cx + r * 0.62)}z"/>` : ''}<circle cx="${cx}" cy="${f(cy)}" r="${f(r)}" fill="${c}"/><circle cx="${cx}" cy="${f(cy)}" r="${f(r - 0.9)}" fill="none" stroke="#fff" stroke-width="1.8"/>${sym}</svg>`;
}

// ---- The elevation profile (ElevationProfileView.rebuild, Axis) ----
const step = (range, n) => { const raw = range / n, p = 10 ** Math.floor(Math.log10(Math.max(1e-9, raw))), f = raw / p; return (f <= 1 ? 1 : f <= 2 ? 2 : f <= 2.5 ? 2.5 : f <= 5 ? 5 : 10) * p; };
/** samples: [metres along, height]; axes may be given ({lo, hi, total}) so they glide as a route grows. */
export function axes(samples) {
  const hs = samples.map((s) => s[1]), a = Math.min(...hs), b = Math.max(...hs), pad = Math.max(15, (b - a) * 0.08), st = step(b - a + 2 * pad, 3); let lo = Math.floor((a - pad) / st) * st, hi = Math.ceil((b + pad) / st) * st; if (hi <= lo) hi = lo + 30;
  return { lo, hi, total: Math.max(1, samples.at(-1)[0]), st };
}
export function chart(c, w, h, px, samples, { ax, marks = [], alpha = 1, part } = {}) {
  const g = c.getContext('2d'); g.setTransform(px, 0, 0, px, 0, 0); g.fillStyle = paper; g.fillRect(0, 0, w, h);
  const L = 38, R = w - 12, top = 22, bot = h - 30, txt = (s, x, y, al, size = 10) => { g.font = `400 ${size}px Roboto`; g.textAlign = al; g.fillStyle = muted; g.fillText(s, x, y); };
  txt('Elevation (m)', L, 13, 'left'); const A = ax || (samples.length > 1 ? axes(samples) : null); txt(!A || A.total >= 1000 ? 'Distance (km)' : 'Distance (m)', (L + R) / 2, h - 3, 'center');
  if (!A) { txt('Elevation will appear here', w / 2, h / 2, 'center', 12); return; }
  const X = (d) => L + (d / A.total) * (R - L), Y = (v) => bot - ((v - A.lo) / (A.hi - A.lo)) * (bot - top);
  g.lineWidth = 0.7; g.setLineDash([3, 4]); for (let v = Math.ceil(A.lo / A.st - 1e-9) * A.st; v <= A.hi + 1e-6; v += A.st) { const y = Y(v); if (y < top - 1) break; g.strokeStyle = line; g.beginPath(); g.moveTo(L, y); g.lineTo(R, y); g.stroke(); txt((Math.round(v) || 0).toLocaleString('en'), L - 6, y + 3.5, 'right'); } g.setLineDash([]);
  const ds = step(A.total, Math.max(2, Math.min(5, Math.floor((R - L) / 70)))); for (let d = 0; d <= A.total + 1e-6; d += ds) txt(A.total < 1000 ? `${Math.round(d)}` : (d / 1000).toFixed(ds % 1000 === 0 ? 0 : ds % 100 === 0 ? 1 : 2), X(d), bot + 16, 'center');
  g.strokeStyle = 'rgb(167,178,168)'; g.beginPath(); g.moveTo(L, top); g.lineTo(L, bot); g.lineTo(R, bot); g.stroke(); if (samples.length < 2) return;
  g.globalAlpha = alpha; g.beginPath(); samples.forEach((s, i) => g[i ? 'lineTo' : 'moveTo'](X(s[0]), Y(s[1]))); const e = samples.at(-1); g.save(); g.lineWidth = 2; g.lineJoin = 'round'; g.strokeStyle = clay;
  const p = new Path2D(); samples.forEach((s, i) => p[i ? 'lineTo' : 'moveTo'](X(s[0]), Y(s[1]))); const f = new Path2D(p); f.lineTo(X(e[0]), bot); f.lineTo(X(samples[0][0]), bot); f.closePath(); g.fillStyle = 'rgb(232 121 68/.133)'; g.fill(f); g.stroke(p); g.restore();
  // A chosen section: A where the drag began, B where it is now, and its figures beside B.
  if (part) { const xa = X(part.a), xb = X(part.b), tip = part.lines; g.save(); g.beginPath(); g.rect(xa, 0, xb - xa, bot); g.clip(); g.fillStyle = 'rgb(88 125 98/.32)'; g.fill(f); g.restore();
    [[xa, 'A', AB[0]], [xb, 'B', AB[1]]].forEach(([q, s, k]) => { g.strokeStyle = g.fillStyle = k; g.lineWidth = 1.5; g.beginPath(); g.moveTo(q, top); g.lineTo(q, bot); g.stroke(); g.beginPath(); g.arc(q, top, 8, 0, 7); g.fill(); g.font = '700 10px Roboto'; g.textAlign = 'center'; g.fillStyle = '#fff'; g.fillText(s, q, top + 3.5); });
    g.font = '400 11px Roboto'; const bw = Math.max(...tip.map((s) => g.measureText(s).width)) + 16, bh = tip.length * 15 + 8, bx = xb + 12 + bw <= R ? xb + 12 : Math.max(L, xa - 12 - bw), by = top + 12; g.beginPath(); g.roundRect(bx, by, bw, bh, 6); g.fillStyle = chip; g.fill(); g.lineWidth = 1; g.strokeStyle = 'rgb(128,161,138)'; g.stroke(); g.textAlign = 'left'; tip.forEach((s, i) => { g.fillStyle = [ink, 'rgb(60,120,83)', AB[1]][i]; g.fillText(s, bx + 8, by + 15 * (i + 1)); }); }
  const at = (d) => { let i = samples.findIndex((s) => s[0] >= d); if (i < 1) i = 1; const a = samples[i - 1], b = samples[i]; return a[1] + ((b[1] - a[1]) * (d - a[0])) / Math.max(1e-6, b[0] - a[0]); };
  for (const m of marks) { if (m.d > e[0] + 1) continue; const x = X(m.d), k = m.k ?? 1, y = Y(at(Math.min(m.d, e[0]))) - (m.img ? 10 : 7), r = 4.5 * k; g.globalAlpha = clamp(k); if (m.img) { g.drawImage(m.img, x - 7 * k, y - 7 * k, 14 * k, 14 * k); continue; }
    g.beginPath(); g.moveTo(x - r, y); g.lineTo(x, y - r); g.lineTo(x + r, y); g.lineTo(x + r * 0.75, y); g.lineTo(x + r * 0.75, y + r); g.lineTo(x - r * 0.75, y + r); g.lineTo(x - r * 0.75, y); g.closePath(); g.fillStyle = ink; g.fill(); g.lineWidth = 1; g.strokeStyle = paper; g.stroke(); }
  g.globalAlpha = 1;
}
export const AB = ['rgb(72,115,88)', 'rgb(186,99,53)'], PAIR = ['rgb(192,97,47)', 'rgb(47,111,209)'];
/** Several profiles on one scale (CompareChartView). series: [{colour, samples}]; grow: how much is drawn, 0 to 1; cursor: metres along, or null. */
export function compareChart(c, w, h, px, series, { grow = 1, cursor = null } = {}) {
  const g = c.getContext('2d'); g.setTransform(px, 0, 0, px, 0, 0); g.fillStyle = paper; g.fillRect(0, 0, w, h);
  const L = 44, R = w - 12, top = 22, bot = h - 30, total = Math.max(...series.map((s) => s.samples.at(-1)[0])), hs = series.flatMap((s) => s.samples.map((q) => q[1])), a = Math.min(...hs), b = Math.max(...hs), pad = Math.max(15, (b - a) * 0.06), lo = a - pad, hi = b + pad, st = step(hi - lo, 4), X = (d) => L + (d / total) * (R - L), Y = (v) => bot - ((v - lo) / (hi - lo)) * (bot - top);
  const txt = (s, x, y, al) => { g.font = '400 10px Roboto'; g.textAlign = al; g.fillStyle = muted; g.fillText(s, x, y); }; txt('Elevation (m)', L, 13, 'left'); txt('Distance (km)', (L + R) / 2, h - 3, 'center');
  g.lineWidth = 0.7; g.setLineDash([3, 4]); for (let v = Math.ceil(lo / st) * st; v <= hi + 1e-6; v += st) { g.strokeStyle = line; g.beginPath(); g.moveTo(L, Y(v)); g.lineTo(R, Y(v)); g.stroke(); txt(Math.round(v).toLocaleString('en'), L - 6, Y(v) + 3.5, 'right'); } g.setLineDash([]);
  const ds = step(total, Math.max(2, Math.min(5, Math.floor((R - L) / 70)))); for (let d = 0; d <= total + 1e-6; d += ds) txt((d / 1000).toFixed(ds % 1000 === 0 ? 0 : ds % 100 === 0 ? 1 : 2), X(d), bot + 16, 'center');
  g.strokeStyle = 'rgb(167,178,168)'; g.beginPath(); g.moveTo(L, top); g.lineTo(L, bot); g.lineTo(R, bot); g.stroke();
  g.save(); g.beginPath(); g.rect(L, top - 2, (R - L) * grow + 2, bot - top + 2); g.clip(); g.lineWidth = 2; g.lineJoin = 'round'; for (const s of series) { g.strokeStyle = s.colour; g.beginPath(); s.samples.forEach((q, i) => g[i ? 'lineTo' : 'moveTo'](X(q[0]), Y(q[1]))); g.stroke(); } g.restore();
  if (cursor === null) return; g.lineWidth = 1; g.strokeStyle = ink; g.beginPath(); g.moveTo(X(cursor), top); g.lineTo(X(cursor), bot); g.stroke(); for (const s of series) { const v = heightAt(s.samples, cursor); if (v === null) continue; g.beginPath(); g.arc(X(cursor), Y(v), 4.5, 0, 7); g.fillStyle = s.colour; g.fill(); g.lineWidth = 1.5; g.strokeStyle = paper; g.stroke(); }
}
/** The height [d] metres along, or null past the end. */
export const heightAt = (s, d) => { if (d > s.at(-1)[0]) return null; let i = 1; while (i < s.length - 1 && s[i][0] < d) i++; const a = s[i - 1], b = s[i]; return a[1] + ((b[1] - a[1]) * clamp((d - a[0]) / Math.max(1e-6, b[0] - a[0]))); };
export const badgeImage = (kind) => { const i = new Image(); i.src = `data:image/svg+xml,${encodeURIComponent(badge(kind, 28).replace('<svg ', '<svg xmlns="http://www.w3.org/2000/svg" '))}`; return i; };

// ---- The sheets ----
const make = (z, w, html, h) => { const n = el(`<div class="ui" style="zoom:${z};width:${w}px;${h ? `height:${h}px` : ''}">${html}</div>`); return n; };
/** The route bar: name, saved, stats, chart, and the tools along the bottom, as on the website (both apps lift them to the top while drawing). */
export function route({ z = 2, w = 360, h = 350, name }) {
  const n = make(z, w, `${handle(12)}${cross(16)}<div class="abs" style="left:16px;top:16px;height:28px;display:flex;align-items:center">${T(name, 16, B)}</div><div data-saved class="abs" style="right:46px;top:16px;height:28px;display:flex;align-items:center;color:rgb(46,139,78)">${T('✓ Saved', 11, B)}</div>
   <div class="abs" data-tools style="left:16px;right:16px;height:30px;display:flex;gap:6px"></div><div class="abs row" data-stats style="left:16px;right:16px;height:40px">${['Distance', 'Ascent', 'Descent', 'Highest'].map((l, i) => stat(l, '—', i)).join('')}</div><canvas class="abs" style="left:16px"></canvas>`, h);
  const q = (s) => n.querySelector(s), c = q('canvas'), vs = [...n.querySelectorAll('[data-v]')], cw = w - 32; let was;
  /** v: the four figures; samples and chart options; drawing: Done, Undo ...; or Edit, Compare .... size: the sheet's height now. */
  n.set = ({ drawing, v, samples, opts, size = h, saved = true }) => {
    if (was !== drawing) { was = drawing; q('[data-tools]').innerHTML = drawing ? btn('Done', 11, '', 'on') + btn('Undo', 11) + btn('Export GPX', 11) + btn('Delete point', 11, 'color:rgb(186 99 53/.43)') : btn('Edit', 11) + btn('Compare', 11) + btn('+ Waypoint', 11) + btn('Export GPX', 11); }
    n.style.height = `${size}px`; q('[data-saved]').style.opacity = saved ? 1 : 0; const top = 44, tools = size - 38; q('[data-tools]').style.top = `${tools}px`; q('[data-stats]').style.top = `${top}px`; v.forEach((x, i) => { if (vs[i].textContent !== x) vs[i].textContent = x; });
    const y = top + 44, ch = size - 44 - y; c.style.display = ch > 60 ? 'block' : 'none'; c.style.opacity = Math.min(1, Math.max(0, (ch - 90) / 50)); if (ch > 60) { c.style.top = `${y}px`; c.style.width = `${cw}px`; c.style.height = `${ch}px`; const W = Math.round(cw * z), H = Math.round(ch * z); if (c.width !== W || c.height !== H) { c.width = W; c.height = H; } chart(c, cw, ch, z, samples, opts); }
  };
  return n;
}
const coords = (rows) => `<div class="rule"></div><div style="padding:6px 0;display:grid;grid-template-columns:auto 1fr;column-gap:14px">${rows.map(([k, v]) => `<div style="margin:2px 0;${mute}">${T(k, 13)}</div><div style="margin:2px 0">${T(v.replaceAll('  ', '&nbsp; '), 13, B)}</div>`).join('')}</div><div class="rule"></div>`;
/** A waypoint's card. */
export const waypoint = ({ z = 2, w = 360, kind, name, height, rows, note }) => make(z, w, `${handle(12)}${cross(0)}<div style="height:28px"></div><div style="padding:0 16px 12px"><div style="display:flex;align-items:center;margin-top:-8px"><div style="margin-right:8px">${badge(kind, 22)}</div>${T(name, 17, B)}</div>${T(height, 12, `${mute}margin-top:3px`)}<div style="margin-top:8px">${coords(rows)}</div>${note ? T(note, 13.5, 'margin-top:8px') : ''}<div class="row" style="gap:8px;margin-top:10px">${btn('Edit', 12, 'height:40px')}${btn('Measure', 12, 'height:40px')}${btn('Delete', 12, `height:40px;color:${link}`)}</div></div>`);
/** A hut's sheet at its first stop: photograph, name, figures. */
export const hut = ({ z = 2, w = 360, name, sub, photo, stats }) => make(z, w, `${handle(12)}${cross(0)}<div style="height:28px"></div><div style="padding:0 16px 10px;display:flex;align-items:center"><div style="width:56px;height:56px;border-radius:12px;margin-right:12px;background:${line} url(${photo}) center/cover;flex:none"></div><div>${T(name, 17, B)}<div style="margin-top:2px;font-size:12.5px;line-height:1.172;padding:.128em 0 .027em;${mute}">${sub}</div></div></div><div class="row" style="padding:0 16px 10px">${stats.map(([l, v], i) => stat(l, v, i)).join('')}</div>`);
const undoIcon = `<svg width="18" height="18" viewBox="0 0 20 20" style="margin-right:6px"><path d="M7.5 3.5L3.5 7.5L7.5 11.5M3.8 7.5H12A4.5 4.5 0 0 1 12 16.5H8.5" fill="none" stroke="${ink}" stroke-width="2.1" stroke-linecap="round" stroke-linejoin="round"/></svg>`, info = `<svg width="15" height="15" viewBox="0 0 15 15" style="vertical-align:-2px;margin-left:5px"><circle cx="7.5" cy="7.5" r="6.1" fill="none" stroke="${muted}" stroke-width="1.4"/><text x="7.5" y="10.8" text-anchor="middle" font-family="Georgia,serif" font-weight="700" font-style="italic" font-size="9.3" fill="${muted}">i</text></svg>`;
/** The Offline maps page, Paint tab. */
export function paint({ z = 2, w = 360, name, detail = 2 }) {
  const n = make(z, w, `${handle(12)}${cross(0)}<div style="height:28px"></div><div style="padding:0 16px 12px"><div style="display:flex;padding:3px;border-radius:11px;background:${chip}">${['Paint', 'Region', 'Te Araroa'].map((s, i) => `<div style="flex:1 1 0;height:34px;display:grid;place-items:center;border-radius:8px;font-size:13px;${i ? '' : `background:${ink};color:#fff;font-weight:700`}">${s}</div>`).join('')}</div>
   <div style="padding:5px 0 5px 2px;margin-top:4px">${T('BRUSH DETAIL', 11.5, `${B}${mute}letter-spacing:.03em`)}</div><div class="row" style="gap:6px">${NAMES.map((s, i) => `<div data-d style="flex:1 1 0;border-radius:11px;background:#fff;box-shadow:inset 0 0 0 ${i === detail ? `2px ${ink}` : `1px ${line}`};padding:9px 2px 8px;display:flex;flex-direction:column;align-items:center"><div style="width:16px;height:16px;border-radius:50%;background:${DETAIL[i]}"></div><div style="margin-top:4px">${T(s, 11.5, i === detail ? B : '')}</div></div>`).join('')}</div>
   <div class="row" style="gap:6px;margin-top:6px"><div data-undo class="btn" style="font-size:13px;height:40px">${undoIcon}Undo</div>${btn('Erase', 13, 'height:40px')}${btn('Clear', 13, 'height:40px')}${btn('Route…', 13, 'height:40px')}</div>
   <div style="margin-top:2px;padding:11px 4px 10px;position:relative">${T(name, 14)}<div class="abs" style="left:4px;right:4px;bottom:8px;height:1.4px;background:rgb(0,128,119)"></div></div>
   <div style="margin-top:2px;height:46px;display:flex;align-items:center"><div style="flex:1 1 0;position:relative;height:46px;display:flex;align-items:center"><div data-info style="font-size:12.5px;line-height:1.172"></div><div data-prog style="position:absolute;inset:0;display:flex;flex-direction:column;justify-content:center">${T(name, 13, B)}<div style="margin:5px 0 4px;height:3px;background:${chip};position:relative;top:0"><div data-bar style="height:3px;background:${red};width:0"></div></div><div data-count></div></div></div>${btn('Save draft', 13, 'flex:none;width:96px;height:46px;margin-left:8px')}<div data-go class="btn on" style="flex:none;width:104px;height:46px;margin-left:8px;font-size:14px;font-weight:700">Download</div></div></div>`);
  const q = (s) => n.querySelector(s), cards = [...n.querySelectorAll('[data-d]')];
  /** painted: something is chosen; size: [MB, files] once a stroke has ended; done: 0 to 1 while it downloads; pick: the brush's detail; press: how far the Download button is down. */
  n.set = ({ painted, size, done, pick = detail, press = 0 }) => { cards.forEach((c, i) => { c.style.boxShadow = `inset 0 0 0 ${i === pick ? `2px ${ink}` : `1px ${line}`}`; c.querySelector('.t').style.fontWeight = i === pick ? 700 : 400; }); { const g = q('[data-go]'), r = press * 130; g.style.transform = `scale(${1 - 0.06 * press})`; g.style.backgroundImage = press > 0 ? `radial-gradient(circle at 50% 50%,rgb(255 255 255/.34) ${r}%,transparent ${r + 2}%)` : 'none'; } q('[data-undo]').style.opacity = painted ? 1 : 0.45; const busy = done !== undefined; q('[data-info]').style.display = busy ? 'none' : 'block'; q('[data-prog]').style.display = busy ? 'flex' : 'none'; q('[data-go]').textContent = busy ? 'Stop' : 'Download'; q('[data-go]').style.opacity = busy || size ? 1 : 0.45;
    if (busy) { q('[data-bar]').style.width = `${done * 100}%`; q('[data-count]').innerHTML = T(done <= 0 ? 'Preparing…' : `${Math.floor(done * 100)}%`, 11.5, mute); } else q('[data-info]').innerHTML = size ? `<b style="font-size:14.75px">About ${size[0]} MB</b>${info}<br>${size[1]} files` : `<span style="${mute}">Hold, then drag to paint</span>${info}`; };
  return n;
}
/** A saved region's page. */
export const saved = ({ z = 2, w = 360, name, sub, stats }) => make(z, w, `${handle(12)}${cross(0)}<div style="height:28px"></div><div style="margin:-14px 46px 6px 16px">${T(name, 18, B)}</div><div style="padding:0 16px 12px">${T(sub, 12.5, mute)}<div class="rule" style="margin-top:12px"></div><div class="row" style="padding:8px 0">${stats.map(([l, v]) => `<div style="flex:1 1 0">${T(l, 11.5, mute)}${T(v, 15, B)}</div>`).join('')}</div><div class="rule"></div><div class="row" style="gap:6px;margin-top:12px">${btn('Edit area', 12, 'height:40px', 'on')}${btn('Rename', 12, 'height:40px')}${btn('Delete', 12, `height:40px;color:${link}`)}</div></div>`);

/** The Compare page: its graph, the readout, the search box and a card for each line; a card opens to choose its section on its own graph. [h]: the sheet's height. */
export function compare({ z = 2, w = 360, h = 318, names }) {
  const LAB = ['Distance', 'Ascent', 'Descent', 'Highest'], CARD = 80, EDIT = 241, cw = w - 32, pw = cw - 22, chev = `<svg width="20" height="20" viewBox="0 0 20 20" style="flex:none;margin:0 6px"><path d="M4 6.5L10 13.5L16 6.5" fill="none" stroke="${muted}" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/></svg>`;
  const n = make(z, w, `${handle(12)}${cross(0)}<div class="abs" style="left:16px;top:16px;height:28px;display:flex;align-items:center">${T('Compare', 16, B)}</div><div class="abs" style="right:52px;top:16px;height:28px;display:flex;align-items:center">${T('Line up starts', 13)}<div style="margin-left:8px;width:38px;height:20px;position:relative"><div class="abs" style="left:2px;top:3px;width:34px;height:14px;border-radius:7px;background:rgb(0 0 0/.26)"></div><div class="abs" style="left:0;top:0;width:20px;height:20px;border-radius:50%;background:#fafafa;box-shadow:0 1px 3px rgb(0 0 0/.4)"></div></div></div>
   <div class="abs" style="left:0;right:0;top:44px;bottom:0;overflow:hidden"><div data-body class="abs" style="left:16px;right:16px;top:0"><canvas class="abs" data-main style="left:0;top:8px;width:${cw}px;height:220px"></canvas><div class="abs t" data-strip style="left:0;top:234px;font-size:12.5px"></div>
   <div class="abs" style="left:0;right:0;top:261px;height:40px;border-radius:10px;background:${chip};border:1px solid ${line};padding:0 12px;display:flex;align-items:center;color:${muted}">${T('Search walks, tracks and routes', 14)}</div>
   ${names.map((s, i) => `<div data-card class="abs" style="left:0;right:0;border:1px solid ${line};border-radius:10px;overflow:hidden;background:${paper}"><div style="height:${CARD - 2}px;padding:3px 3px 5px 9px"><div style="height:36px;display:flex;align-items:center"><i style="width:12px;height:12px;border-radius:50%;background:${PAIR[i]};margin-right:8px"></i><div style="flex:1 1 0">${T(s, 14, B)}</div><span data-chev style="display:flex">${chev}</span><div style="width:36px;text-align:center;color:${muted}">${T('✕', 15)}</div></div><div class="row" style="height:34px">${LAB.map((l) => `<div style="flex:1 1 0;text-align:center"><div style="font-size:10.4px;line-height:1.172;padding-top:.128em;color:${muted}">${l}</div><div data-v style="font-size:14.3px;line-height:1.172;white-space:nowrap">–</div></div>`).join('')}</div></div>
    <div style="height:${EDIT}px;padding:0 10px"><div style="height:1px;background:${line};margin-bottom:4px"></div><canvas data-own style="display:block;width:${pw}px;height:180px"></canvas><div class="row" style="justify-content:flex-end;gap:8px;margin-top:6px">${btn('Whole track', 12, 'flex:none;height:40px;padding:0 14px')}${btn('Done', 12, 'flex:none;height:40px;padding:0 18px', 'on')}</div></div></div>`).join('')}</div></div>`, h);
  const q = (s) => n.querySelector(s), cards = [...n.querySelectorAll('[data-card]')], owns = [...n.querySelectorAll('[data-own]')], main = q('[data-main]'), body = q('[data-body]'), strip = q('[data-strip]'), vs = cards.map((c) => [...c.querySelectorAll('[data-v]')]); main.width = cw * z; main.height = 220 * z; for (const c of owns) { c.width = pw * z; c.height = 180 * z; }
  /** Where the page is scrolled for the graph (0) or card [i]; the graph's own area, and a card's, for a finger: [left, right, middle], in the sheet's units. */
  n.stop = (i) => 305 + i * (CARD + 6); n.main = [16 + 44, 16 + cw - 12, 44 + 8 + 110]; n.own = [16 + 11 + 38, 16 + 11 + pw - 12, 44 + 4 + CARD + 5 + 110];
  /** scroll; open: how far each card is open; figures: four for each; readout: [distance, [height, grade] ...] or null; main: compareChart's arguments; own: chart's, for the open card. */
  n.set = ({ scroll, open, figures, readout, main: m, own }) => {
    body.style.transform = `translateY(${-scroll}px)`; let y = 309; cards.forEach((c, i) => { const ch = CARD + EDIT * open[i]; c.style.top = `${y}px`; c.style.height = `${ch}px`; c.style.borderColor = open[i] > 0.5 ? muted : line; c.querySelector('[data-chev]').style.transform = `rotate(${180 * open[i]}deg)`; y += ch + 6; figures[i].forEach((s, k) => { if (vs[i][k].textContent !== s) vs[i][k].textContent = s; }); });
    if (scroll < 250) compareChart(main, cw, 220, z, ...m); own.forEach((o, i) => { if (o && open[i] > 0) chart(owns[i], pw, 180, z, ...o); });
    const s = readout ? `<span style="color:${ink}">${readout[0]}</span>${readout.slice(1).map(([v, gr], i) => `&nbsp;&nbsp; <span style="color:${PAIR[i]};font-size:17px;line-height:0;vertical-align:-1px">●</span> <b style="color:${ink}">${v}</b>${gr ? ` ${gr}` : ''}`).join('')}` : 'Touch the graph to read each height'; if (strip.innerHTML !== s) { strip.innerHTML = s; strip.style.color = muted; }
  };
  return n;
}
export { muted };
