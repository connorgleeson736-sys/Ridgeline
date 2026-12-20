// Compare: the elevation profiles of walks, tracks, Te Araroa sections and routes (or
// sections of them) on one distance and height scale, overlaid or stacked, with their
// figures side by side. What is being compared is kept in this browser.
import { el, distance, height, store, toast, menu } from './ui.js';
import { Chart, stats } from './chart.js';
import { data as worker } from './workers.js';
import { length } from '../core/geo.js';

const KEY = 'compare', MAX = 6, MIN_SECTION = 60;
const COLOURS = ['rgb(192,97,47)', 'rgb(47,111,209)', 'rgb(46,154,91)', 'rgb(138,79,200)', 'rgb(196,62,120)', 'rgb(40,150,160)'];
const items = () => store.get(KEY, []);
const keep = (list) => store.set(KEY, list.slice(0, MAX));
const listeners = new Set();
const changed = () => listeners.forEach((f) => f());

/** At most ~1500 points kept (a long Te Araroa section's line is many more). */
function thin(line) {
  const step = Math.max(1, Math.ceil(line.length / 1500));
  const out = line.filter((_, i) => i % step === 0).map((p) => [+p[0].toFixed(6), +p[1].toFixed(6)]);
  const last = line[line.length - 1];
  if (out[out.length - 1][0] !== +last[0].toFixed(6) || out[out.length - 1][1] !== +last[1].toFixed(6)) out.push([+last[0].toFixed(6), +last[1].toFixed(6)]);
  return out;
}
const uid = () => Math.random().toString(36).slice(2, 10);
const span = (it) => (it.a != null && it.b != null ? [it.a, it.b] : null);
const kmText = (m) => (m / 1000).toLocaleString('en-NZ', { minimumFractionDigits: 1, maximumFractionDigits: 1 });

/** Adds a line (or a section of it, a to b metres along) to the comparison. */
export function add(ctx, { name, kind, line, a = null, b = null }) {
  const list = items();
  const section = a != null && b != null && Math.abs(b - a) >= MIN_SECTION ? [Math.min(a, b), Math.max(a, b)] : null;
  const same = list.findIndex((x) => x.name === name && x.points.length === thin(line).length && (x.a ?? null) === (section?.[0] ?? null) && (x.b ?? null) === (section?.[1] ?? null));
  if (same >= 0) { toast(el('span', {}, 'Already in compare. ', el('a', { href: '#', onclick: (e) => { e.preventDefault(); openCompare(ctx); } }, 'Open'))); return; }
  if (list.length >= MAX) { toast(`Compare holds ${MAX} at a time. Remove one to add another.`, 4000); openCompare(ctx); return; }
  list.push({ id: uid(), name, kind: kind || 'Track', points: thin(line), a: section?.[0] ?? null, b: section?.[1] ?? null, added: Date.now() });
  keep(list); changed();
  toast(el('span', { class: 'compare-toast' }, `${section ? 'Section added' : 'Added'} to compare (${list.length}) `, el('a', { href: '#', onclick: (e) => { e.preventDefault(); openCompare(ctx); } }, 'Open')), 5000);
}

/** A sheet's Compare button: "Compare section" while an A–B section (or one of DOC's
 * legs) is chosen on its profile, and that part is what it adds. */
export function compareButton(ctx, name, line, { chart = null, kind = 'Track' } = {}) {
  const button = el('button', { class: 'btn', type: 'button', onclick: () => {
    const c = chart?.();
    const r = picked(c);
    add(ctx, { name, kind, line: typeof line === 'function' ? line() : line, a: r?.[0], b: r?.[1] });
  } }, 'Compare');
  const update = () => { button.textContent = picked(chart?.()) ? 'Compare section' : 'Compare'; };
  // Follows the profile: its section chosen or cleared, a leg picked or put back.
  const c = chart?.();
  if (c && !c.compareHooked) {
    c.compareHooked = true;
    const range = c.onRange, focus = c.focus.bind(c), all = c.showAll.bind(c), set = c.set.bind(c);
    c.onRange = (...v) => { range(...v); c.compareUpdate?.(); };
    c.focus = (s) => { focus(s); c.compareUpdate?.(); };
    c.showAll = () => { all(); c.compareUpdate?.(); };
    c.set = (...v) => { set(...v); c.compareUpdate?.(); };
  }
  if (c) c.compareUpdate = update;
  return button;
}
/** The part chosen on a profile: its A–B section, else a single leg it is focused on. */
function picked(c) {
  if (!c) return null;
  if (c.range) { const a = Math.min(...c.range), b = Math.max(...c.range); return b - a >= MIN_SECTION ? [a, b] : null; }
  if (c.bands?.length === 1) return c.bands[0];
  return null;
}

// ---- Profiles, fetched once per line ----
const profiles = new Map();
function profileOf(it) {
  const key = it.points.length + ':' + it.points[0] + ':' + it.points[it.points.length - 1];
  if (!profiles.has(key)) profiles.set(key, worker.call({ type: 'profile', points: it.points, max: 700 }).catch(() => null));
  return profiles.get(key);
}
/** The samples of an item's part, measured from its start. */
function part(samples, it) {
  const r = span(it);
  if (!r) return samples;
  const [a, b] = r, out = [];
  const at = (d) => {
    let i = samples.findIndex((s) => s.d >= d);
    if (i < 0) return samples[samples.length - 1];
    if (i === 0) return samples[0];
    const p = samples[i - 1], q = samples[i], t = (d - p.d) / Math.max(1e-9, q.d - p.d);
    return { d, h: p.h == null || q.h == null ? null : p.h + (q.h - p.h) * t, p: [p.p[0] + (q.p[0] - p.p[0]) * t, p.p[1] + (q.p[1] - p.p[1]) * t] };
  };
  out.push(at(a));
  for (const s of samples) if (s.d > a && s.d < b) out.push(s);
  out.push(at(b));
  return out.map((s) => ({ ...s, d: s.d - a }));
}

// ---- The chart: every profile on one scale ----
const niceStep = (range, n) => { const raw = range / n, p = 10 ** Math.floor(Math.log10(raw)), f = raw / p; return (f <= 1 ? 1 : f <= 2 ? 2 : f <= 2.5 ? 2.5 : f <= 5 ? 5 : 10) * p; };
const comma = (n) => (Math.round(n) || 0).toLocaleString('en-NZ');
function hAt(s, d) {
  if (!s.length || d < s[0].d || d > s[s.length - 1].d) return null;
  let lo = 0, hi = s.length - 1;
  while (hi - lo > 1) { const m = (lo + hi) >> 1; if (s[m].d <= d) lo = m; else hi = m; }
  const a = s[lo], b = s[hi];
  if (a.h == null || b.h == null) return null;
  return a.h + (b.h - a.h) * ((d - a.d) / Math.max(1e-9, b.d - a.d));
}
function gradeAt(s, d) {
  const end = s[s.length - 1].d, lo = Math.max(0, d - 25), hi = Math.min(end, d + 25);
  const a = hAt(s, lo), b = hAt(s, hi);
  return a == null || b == null || hi <= lo ? null : ((b - a) / (hi - lo)) * 100;
}

class CompareChart {
  constructor(canvas, onInspect) {
    Object.assign(this, { canvas, onInspect, series: [], mode: 'overlay', align: false, cursor: null });
    canvas.tabIndex = 0;
    canvas.setAttribute('aria-label', 'Elevation profiles on one scale. Touch or hover to read each height at the same distance.');
    const local = (e) => e.clientX - canvas.getBoundingClientRect().left;
    const move = (e) => { this.cursor = this.dAt(local(e)); this.draw(); this.onInspect?.(this.cursor); };
    canvas.addEventListener('pointerdown', (e) => { canvas.setPointerCapture(e.pointerId); move(e); });
    canvas.addEventListener('pointermove', (e) => { if (e.pointerType === 'mouse' || e.buttons) move(e); });
    canvas.addEventListener('pointerleave', (e) => { if (e.pointerType === 'mouse') { this.cursor = null; this.draw(); this.onInspect?.(null); } });
    canvas.addEventListener('keydown', (e) => {
      if (e.key === 'Escape') { this.cursor = null; this.draw(); this.onInspect?.(null); return; }
      if (e.key !== 'ArrowLeft' && e.key !== 'ArrowRight') return;
      e.preventDefault();
      const step = this.total / 100;
      this.cursor = Math.min(this.total, Math.max(0, (this.cursor ?? 0) + (e.key === 'ArrowRight' ? step : -step)));
      this.draw(); this.onInspect?.(this.cursor);
    });
    new ResizeObserver(() => this.draw()).observe(canvas);
  }
  get total() { return Math.max(1, ...this.series.map((s) => s.samples[s.samples.length - 1]?.d || 0)); }
  box() { const w = this.canvas.clientWidth, h = this.canvas.clientHeight; return { left: 44, right: Math.max(45, w - 12), top: 22, bottom: Math.max(23, h - 30), w, h }; }
  dAt(px) { const b = this.box(); return Math.min(1, Math.max(0, (px - b.left) / (b.right - b.left))) * this.total; }
  set(series, { mode = this.mode, align = this.align } = {}) { Object.assign(this, { series, mode, align }); this.draw(); }
  draw() {
    const c = this.canvas, dpr = Math.min(3, devicePixelRatio || 1), b = this.box();
    if (!b.w || !b.h) return;
    if (c.width !== Math.round(b.w * dpr) || c.height !== Math.round(b.h * dpr)) { c.width = Math.round(b.w * dpr); c.height = Math.round(b.h * dpr); }
    const g = c.getContext('2d');
    g.setTransform(dpr, 0, 0, dpr, 0, 0);
    const css = getComputedStyle(c), v = (n, f) => css.getPropertyValue(n).trim() || f;
    const paper = v('--paper', '#fafafa'), ink = v('--ink', '#22252a'), muted = v('--muted', '#62676f'), line = v('--line', '#d8dbe0'), surface = v('--surface', '#fff');
    const font = (size, bold) => `${bold ? '600 ' : ''}${size}px Roboto, system-ui, sans-serif`;
    g.fillStyle = paper; g.fillRect(0, 0, b.w, b.h);
    g.fillStyle = muted; g.font = font(10); g.textAlign = 'left'; g.textBaseline = 'alphabetic';
    g.fillText(this.align ? 'Height gained (m)' : 'Elevation (m)', b.left, 13);
    const total = this.total;
    g.textAlign = 'center';
    g.fillText(total >= 1000 ? 'Distance (km)' : 'Distance (m)', (b.left + b.right) / 2, b.h - 3);
    const shown = this.series.filter((s) => s.samples.some((x) => x.h != null));
    if (!shown.length) { g.font = font(12); g.fillText(this.series.length ? 'Getting the heights…' : 'Nothing to compare yet', b.w / 2, b.h / 2); return; }
    // One height scale for all: from the lowest to the highest of any (or of the height gained).
    const base = (s) => (this.align ? (s.samples.find((x) => x.h != null)?.h ?? 0) : 0);
    let min = Infinity, max = -Infinity;
    for (const s of shown) { const o = base(s); for (const x of s.samples) if (x.h != null) { min = Math.min(min, x.h - o); max = Math.max(max, x.h - o); } }
    const pad = Math.max(15, (max - min) * 0.06);
    const rows = this.mode === 'stacked' ? shown.length : 1, gap = rows > 1 ? 12 : 0;
    const rh = (b.bottom - b.top - gap * (rows - 1)) / rows;
    const step = niceStep(max - min + 2 * pad, rows > 1 ? Math.max(1, Math.min(3, Math.floor(rh / 34))) : 5);
    const low = min - pad, high = max + pad;
    const X = (d) => b.left + (d / total) * (b.right - b.left);
    // Distance ticks.
    const dStep = niceStep(total, Math.max(2, Math.min(6, Math.floor((b.right - b.left) / 70))));
    g.fillStyle = muted; g.font = font(10); g.textAlign = 'center';
    for (let d = 0; d <= total + 1e-6; d += dStep) g.fillText(total >= 1000 ? (d / 1000).toLocaleString('en-NZ', { maximumFractionDigits: dStep >= 1000 ? 0 : 1 }) : `${Math.round(d)}`, X(d), b.bottom + 16);
    this.rowsAt = [];
    for (let r = 0; r < rows; r++) {
      const y0 = b.top + r * (rh + gap), y1 = y0 + rh;
      const Y = (h) => y1 - ((h - low) / (high - low)) * rh;
      this.rowsAt.push({ y0, y1, Y });
      g.lineWidth = 0.7; g.strokeStyle = line; g.setLineDash([3, 4]); g.textAlign = 'right'; g.fillStyle = muted; g.font = font(10);
      for (let h = Math.ceil(low / step) * step; h <= high + 1e-6; h += step) { const y = Y(h); g.beginPath(); g.moveTo(b.left, y); g.lineTo(b.right, y); g.stroke(); g.fillText(`${this.align && h > 0 ? '+' : ''}${comma(h)}`, b.left - 6, y + 3.5); }
      g.setLineDash([]);
      g.strokeStyle = 'rgb(167,178,168)'; g.beginPath(); g.moveTo(b.left, y0); g.lineTo(b.left, y1); g.lineTo(b.right, y1); g.stroke();
      const list = rows > 1 ? [shown[r]] : shown;
      g.save(); g.beginPath(); g.rect(b.left, y0 - 2, b.right - b.left + 2, rh + 4); g.clip();
      for (const s of list) {
        const o = base(s), path = new Path2D(), fill = new Path2D();
        let pen = false, lastX = 0;
        for (const x of s.samples) {
          if (x.h == null) { if (pen) { fill.lineTo(lastX, y1); fill.closePath(); } pen = false; continue; }
          const px = X(x.d), py = Y(x.h - o);
          if (pen) { path.lineTo(px, py); fill.lineTo(px, py); } else { path.moveTo(px, py); fill.moveTo(px, y1); fill.lineTo(px, py); }
          lastX = px; pen = true;
        }
        if (pen) { fill.lineTo(lastX, y1); fill.closePath(); }
        if (rows > 1 || shown.length === 1) { g.globalAlpha = 0.15; g.fillStyle = s.colour; g.fill(fill); g.globalAlpha = 1; }
        g.strokeStyle = s.colour; g.lineWidth = 2; g.lineJoin = 'round'; g.stroke(path);
      }
      g.restore();
      if (rows > 1) { g.fillStyle = shown[r].colour; g.font = font(11, true); g.textAlign = 'left'; g.fillText(shown[r].name, b.left + 6, y0 + 12, b.right - b.left - 12); }
    }
    // The readout: each one's height (and grade) at the same distance.
    if (this.cursor == null) return;
    const d = this.cursor, px = X(d);
    g.strokeStyle = ink; g.lineWidth = 1;
    for (const row of this.rowsAt) { g.beginPath(); g.moveTo(px, row.y0); g.lineTo(px, row.y1); g.stroke(); }
    const lines = [[`${total >= 1000 ? `${(d / 1000).toFixed(2)} km` : `${Math.round(d)} m`} from start`, muted, null]];
    shown.forEach((s, i) => {
      const h = hAt(s.samples, d);
      const row = this.rowsAt[rows > 1 ? i : 0];
      if (h != null) { g.fillStyle = s.colour; g.beginPath(); g.arc(px, row.Y(h - base(s)), 4.5, 0, Math.PI * 2); g.fill(); g.strokeStyle = paper; g.lineWidth = 1.5; g.stroke(); }
      const gr = h == null ? null : gradeAt(s.samples, d);
      lines.push([h == null ? `${s.short}: ended` : `${s.short}: ${this.align ? `${h - base(s) >= 0 ? '+' : ''}${comma(h - base(s))}` : comma(h)} m${gr == null ? '' : ` · ${gr > 0 ? '+' : ''}${Math.round(gr)}%`}`, ink, s.colour]);
    });
    g.font = font(11); g.textAlign = 'left';
    const w = Math.max(...lines.map((l) => g.measureText(l[0]).width)) + 28, lh = 15, h = lines.length * lh + 8;
    const bx = Math.min(Math.max(b.left, b.right - w), Math.max(b.left, px + 12 + w <= b.right ? px + 12 : px - 12 - w)), by = b.top + 6;
    g.fillStyle = surface; roundRect(g, bx, by, w, h, 6); g.fill(); g.strokeStyle = line; g.lineWidth = 1; g.stroke();
    lines.forEach(([text, colour, dot], i) => {
      const y = by + lh * (i + 1);
      if (dot) { g.fillStyle = dot; g.beginPath(); g.arc(bx + 12, y - 4, 4, 0, Math.PI * 2); g.fill(); }
      g.fillStyle = colour; g.fillText(text, bx + (dot ? 22 : 8), y);
    });
  }
}
function roundRect(g, x, y, w, h, r) { g.beginPath(); g.moveTo(x + r, y); g.arcTo(x + w, y, x + w, y + h, r); g.arcTo(x + w, y + h, x, y + h, r); g.arcTo(x, y + h, x, y, r); g.arcTo(x, y, x + w, y, r); g.closePath(); }

// ---- The panel ----
/** The comparison, as a panel (Back returns to what was open). */
export function openCompare(ctx) {
  ctx.sheet.open({
    kind: 'compare', title: 'Compare', subtitle: subtitle(items().length),
    render(body, alive) {
      let mode = store.get('compareMode', 'overlay'), align = store.get('compareAlign', false);
      const canvas = el('canvas', { class: 'chart compare-chart' });
      const wrap = el('div', { class: 'chart-wrap compare-wrap' }, canvas);
      const chart = new CompareChart(canvas, (d) => {
        // The point on the map: of the first one (the one listed first) at that distance.
        const s = series.find((x) => hAt(x.samples, d ?? -1) != null);
        if (d == null || !s) { ctx.marker(null); return; }
        let lo = 0, hi = s.samples.length - 1;
        while (hi - lo > 1) { const m = (lo + hi) >> 1; if (s.samples[m].d <= d) lo = m; else hi = m; }
        ctx.marker(s.samples[lo].p);
      });
      const seg = el('div', { class: 'seg', role: 'group', 'aria-label': 'Chart layout' },
        ...[['overlay', 'Overlay'], ['stacked', 'Stacked']].map(([k, label]) => el('button', { type: 'button', 'aria-pressed': String(mode === k), onclick: () => { mode = k; store.set('compareMode', k); seg.querySelectorAll('button').forEach((x) => x.setAttribute('aria-pressed', String(x.textContent === label))); draw(); } }, label)));
      const alignBox = el('input', { type: 'checkbox', role: 'switch', checked: align, onchange: () => { align = alignBox.checked; store.set('compareAlign', align); draw(); } });
      const controls = el('div', { class: 'compare-controls' }, seg, el('label', { class: 'switch' }, alignBox, el('i', { 'aria-hidden': 'true' }), 'Line up starts'));
      const rows = el('div', { class: 'compare-rows' });
      const addButton = el('button', { class: 'btn', type: 'button', onclick: () => addMenu(ctx, addButton) }, '+ Add track or route');
      const clearButton = el('button', { class: 'btn', type: 'button', onclick: () => { keep([]); changed(); } }, 'Clear');
      const empty = el('p', { class: 'compare-empty' }, 'Open a walk, track, Te Araroa section or route and tap Compare to add it here. To compare part of one, drag across its elevation graph first: the button becomes Compare section.');
      body.append(controls, wrap, empty, rows, el('div', { class: 'sheet-actions' }, addButton, clearButton));
      let series = [];
      const draw = () => {
        const n = series.length;
        wrap.style.height = mode === 'stacked' && n > 1 ? `${Math.max(220, 52 + n * 118)}px` : '';
        chart.set(series, { mode, align });
      };
      const render = async () => {
        const list = items();
        ctx.sheet.setTitle(null, subtitle(list.length));
        empty.hidden = list.length > 0;
        controls.hidden = wrap.hidden = clearButton.hidden = !list.length;
        // The lines on the map, and the view on them.
        const lines = list.map((it) => it.points);
        if (lines.length) { ctx.select(lines); ctx.fit(lines.flat()); } else ctx.select(null);
        rows.replaceChildren(...list.map((it, i) => row(ctx, it, i)));
        series = list.map((it, i) => ({ id: it.id, name: it.name, short: shortName(it.name), colour: COLOURS[i % COLOURS.length], samples: [] }));
        draw();
        const all = await Promise.all(list.map((it) => profileOf(it)));
        if (!alive()) return;
        list.forEach((it, i) => {
          const samples = all[i] ? part(all[i], it) : [];
          series[i].samples = samples;
          const s = samples.length ? stats(samples) : null;
          rows.children[i]?.fill(s && { distance: samples[samples.length - 1].d, ...s });
        });
        draw();
      };
      listeners.add(render);
      render();
      return () => { listeners.delete(render); ctx.select(null); ctx.marker(null); };
    },
  }, { push: true });
}
const subtitle = (n) => (n ? `${n} ${n === 1 ? 'track' : 'tracks'} · same scale` : 'Elevation side by side');
const shortName = (name) => (name.length > 22 ? `${name.replace(/^Te Araroa: /, 'TA: ').replace(/ (Track|Route|Walk|Tramping Track|Great Walk)$/i, '').slice(0, 22).trimEnd()}${name.length > 22 ? '…' : ''}` : name);

/** A compared line: its colour, name, which part, its figures; tap to choose its section. */
function row(ctx, it, i) {
  const r = span(it);
  const nums = el('div', { class: 'compare-nums' }, ...['Distance', 'Ascent', 'Descent', 'Highest'].map((l) => el('span', {}, l)), ...[0, 1, 2, 3].map(() => el('b', {}, '…')));
  const remove = el('button', { class: 'compare-remove', type: 'button', 'aria-label': `Remove ${it.name}`, onclick: (e) => { e.stopPropagation(); keep(items().filter((x) => x.id !== it.id)); changed(); } }, '✕');
  const node = el('div', { class: 'compare-row', role: 'button', tabindex: 0, 'aria-label': `${it.name}: choose the section to compare`, onclick: () => editSection(ctx, it.id), onkeydown: (e) => { if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); editSection(ctx, it.id); } } },
    el('i', { class: 'compare-dot', style: `background:${COLOURS[i % COLOURS.length]}` }),
    el('div', { class: 'compare-name' }, it.name, el('small', {}, r ? `Section ${kmText(r[0])}–${kmText(r[1])} km · ${it.kind}` : `Whole ${it.kind.toLowerCase()}`)),
    nums, remove);
  node.fill = (s) => {
    const v = s ? [distance(s.distance), height(s.ascent), height(s.descent), height(s.high)] : ['–', '–', '–', '–'];
    [...nums.querySelectorAll('b')].forEach((b, k) => { b.textContent = v[k]; });
  };
  return node;
}

/** Adding from here: the routes saved in this browser. */
function addMenu(ctx, anchor) {
  const routes = store.get('routes', []).filter((r) => r.points?.length >= 2).sort((a, b) => (b.opened || b.updated || 0) - (a.opened || a.updated || 0)).slice(0, 8);
  const entries = routes.map((r) => ({ label: r.name || 'Untitled route', icon: 'route', action: () => add(ctx, { name: r.name || 'Untitled route', kind: 'Route', line: r.points }) }));
  entries.push({ label: 'A walk or track: open it, then tap Compare', divider: entries.length > 0, action: () => ctx.sheet.close() });
  menu(anchor, entries, { alignStart: true });
}

/** Choosing the part of one line that is compared: drag on its profile (A to B, then
 * move either end; pinch or scroll to zoom in), or type the distances. */
function editSection(ctx, id) {
  const it = items().find((x) => x.id === id);
  if (!it) return;
  ctx.sheet.open({
    kind: 'compare-section', title: it.name, subtitle: 'Choose the section to compare', backLabel: 'Compare',
    render(body, alive) {
      let a = it.a, b = it.b, total = length(it.points);
      const statsRow = el('div', { class: 'stats' });
      const canvas = el('canvas', { class: 'chart' });
      const chart = new Chart(canvas, {
        onInspect: (s) => ctx.marker(s?.p || null),
        onRange: (sec, pa, pb, rr) => {
          if (!sec || !rr) { a = b = null; } else { a = Math.min(...rr); b = Math.max(...rr); }
          sync(false);
        },
      });
      const box = (label) => el('input', { type: 'number', inputmode: 'decimal', min: 0, step: 0.1, 'aria-label': label, enterkeyhint: 'done' });
      const from = box('Start, km from the start'), to = box('End, km from the start');
      const typed = () => {
        const x = parseFloat(from.value) * 1000, y = parseFloat(to.value) * 1000;
        if (!isFinite(x) || !isFinite(y)) return;
        const lo = Math.max(0, Math.min(x, y)), hi = Math.min(total, Math.max(x, y));
        if (hi - lo < MIN_SECTION) return;
        a = lo; b = hi; chart.select(a, b); sync(true);
      };
      for (const f of [from, to]) { f.addEventListener('change', typed); f.addEventListener('keydown', (e) => { if (e.key === 'Enter') { f.blur(); typed(); } e.stopPropagation(); }); }
      const sync = (fromBoxes) => {
        const s = a != null ? chart.spanStats(a, b) : null, whole = stats(chart.samples);
        const v = a != null ? [b - a, s?.ascent, s?.descent, s?.high] : [total, whole.ascent, whole.descent, whole.high];
        statsRow.replaceChildren(...[['Distance', distance(v[0])], ['Ascent', height(v[1])], ['Descent', height(v[2])], ['Highest', height(v[3])]].map(([l, x]) => el('div', { class: 'stat' }, el('span', {}, l), el('b', {}, x))));
        if (!fromBoxes) { from.value = a != null ? (a / 1000).toFixed(2) : ''; to.value = a != null ? (b / 1000).toFixed(2) : ''; }
        if (a != null) ctx.range({ a: chart.samples.length ? pointAt(chart.samples, a) : it.points[0], b: chart.samples.length ? pointAt(chart.samples, b) : it.points[it.points.length - 1], part: chart.samples.filter((x) => x.d >= a && x.d <= b).map((x) => x.p) });
        else ctx.range(null);
      };
      const done = () => {
        const list = items(), k = list.findIndex((x) => x.id === id);
        if (k >= 0) { list[k] = { ...list[k], a: a != null ? Math.round(a) : null, b: b != null ? Math.round(b) : null }; keep(list); changed(); }
        ctx.sheet.pop();
      };
      body.append(statsRow, el('div', { class: 'chart-wrap grow' }, canvas),
        el('p', { class: 'compare-hint' }, 'Drag across the graph from where the section starts to where it ends, then drag A or B to move that end. Pinch or scroll to zoom in.'),
        el('div', { class: 'compare-range' }, el('label', {}, 'From', from, 'km'), el('label', {}, 'to', to, 'km')),
        el('div', { class: 'sheet-actions' }, el('button', { class: 'btn primary', type: 'button', onclick: done }, 'Done'), el('button', { class: 'btn', type: 'button', onclick: () => { a = b = null; chart.clear(); sync(false); } }, 'Whole track')));
      ctx.select([it.points]); ctx.fit(it.points);
      profileOf(it).then((samples) => {
        if (!alive() || !samples) return;
        chart.set(samples);
        total = samples[samples.length - 1].d;
        if (a != null) chart.select(a, b);
        sync(false);
      });
      sync(false);
      return () => { ctx.select(null); ctx.marker(null); ctx.range(null); };
    },
  }, { push: true });
}
function pointAt(samples, d) {
  let lo = 0, hi = samples.length - 1;
  while (hi - lo > 1) { const m = (lo + hi) >> 1; if (samples[m].d <= d) lo = m; else hi = m; }
  const p = samples[lo], q = samples[hi], t = Math.min(1, Math.max(0, (d - p.d) / Math.max(1e-9, q.d - p.d)));
  return [p.p[0] + (q.p[0] - p.p[0]) * t, p.p[1] + (q.p[1] - p.p[1]) * t];
}

/** How many are being compared (for a badge). */
export const count = () => items().length;
export const onChange = (f) => { listeners.add(f); return () => listeners.delete(f); };
