// Compare: the elevation profiles of walks, tracks, Te Araroa sections and routes (or
// sections of them) overlaid on one distance and height scale, with their
// figures side by side. What is being compared is kept in this browser.
import { el, icon, distance, height, store, toast, menu, debounce } from './ui.js';
import { Chart, stats } from './chart.js';
import { data as worker, search as searchWorker } from './workers.js';
import { dataUrl } from './data-url.js';
import { guidOf } from '../core/walks.js';
import * as teAraroa from './te-araroa.js';
import { walkLineOf } from './details.js';
import { length } from '../core/geo.js';
import * as axis from '../core/axis.js';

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
  // A and B as dragged: B before A runs the section in reverse.
  const section = a != null && b != null && Math.abs(b - a) >= MIN_SECTION ? [a, b] : null;
  const same = list.findIndex((x) => x.name === name && x.points.length === thin(line).length && (x.a ?? null) === (section?.[0] ?? null) && (x.b ?? null) === (section?.[1] ?? null));
  if (same >= 0) { openCompare(ctx); return; }
  if (list.length >= MAX) { toast(`Compare holds ${MAX} at a time. Remove one to add another.`, 4000); openCompare(ctx); return; }
  list.push({ id: uid(), name, kind: kind || 'Track', points: thin(line), a: section?.[0] ?? null, b: section?.[1] ?? null, added: Date.now() });
  keep(list); changed();
  openCompare(ctx);
}

/** A sheet's Compare button: "Compare section" while an A–B section (or one of DOC's
 * legs) is chosen on its profile, and that part is what it adds. */
export function compareButton(ctx, name, line, { chart = null, kind = 'Track' } = {}) {
  const button = el('button', { class: 'btn', type: 'button', onclick: () => {
    const c = chart?.();
    const r = picked(c);
    add(ctx, { name, kind, line: typeof line === 'function' ? line() : line, a: r?.[0], b: r?.[1] });
  } }, 'Compare');
  // Its label, and how many are being compared already.
  const update = () => {
    const n = items().length;
    button.replaceChildren(picked(chart?.()) ? 'Compare section' : 'Compare', ...(n ? [el('span', { class: 'compare-count', 'aria-label': `, ${n} in compare` }, String(n))] : []));
  };
  update();
  let seen = false;
  const follow = () => { if (button.isConnected) seen = true; else if (seen) { listeners.delete(follow); return; } update(); };
  listeners.add(follow);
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
  if (c.range) { const [a, b] = c.range; return Math.abs(b - a) >= MIN_SECTION ? [a, b] : null; }
  if (c.bands?.length === 1) return c.bands[0];
  return null;
}

// ---- Profiles, fetched once per line ----
const profiles = new Map();
function profileOf(it) {
  const key = it.points.length + ':' + it.points[0] + ':' + it.points[it.points.length - 1];
  // One that failed (no signal for a moment) is not kept: asked for again the next time.
  if (!profiles.has(key)) profiles.set(key, worker.call({ type: 'profile', points: it.points, max: 700 }).catch(() => null)
    .then((s) => { if (s?.some((x) => x.h != null)) return s; profiles.delete(key); return null; }));
  return profiles.get(key);
}
/** The samples of an item's part, measured from A: with B before A, run in reverse. */
function part(samples, it) {
  const r = span(it);
  if (!r) return samples;
  const [from, to] = r, a = Math.min(from, to), b = Math.max(from, to), out = [];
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
  if (from > to) out.reverse();
  return out.map((s) => ({ ...s, d: Math.abs(s.d - from) }));
}

// ---- The chart: every profile on one scale ----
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
  constructor(canvas, onInspect, onReadout) {
    Object.assign(this, { canvas, onInspect, onReadout, series: [], align: false, cursor: null, v0: 0, v1: 0 });
    canvas.tabIndex = 0;
    canvas.setAttribute('aria-label', 'Elevation profiles on one scale. Touch or hover to read each height at the same distance; pinch or scroll to zoom, double-tap to show all.');
    const pointers = new Map();
    let pinch = null, lastTap = 0, lastTapX = 0, down = null;
    const local = (e) => e.clientX - canvas.getBoundingClientRect().left;
    const inspect = (d) => { this.cursor = d; this.draw(); this.onInspect?.(d); };
    const zoomTo = (span, d, f) => {
      const total = this.total;
      span = Math.min(total, Math.max(Math.min(total, MIN_SECTION), span));
      if (span >= total * 0.999) { this.v0 = this.v1 = 0; return; }
      this.v0 = Math.min(total - span, Math.max(0, d - f * span)); this.v1 = this.v0 + span;
    };
    canvas.addEventListener('pointerdown', (e) => {
      canvas.setPointerCapture(e.pointerId);
      pointers.set(e.pointerId, local(e));
      if (pointers.size === 2) {
        const [xa, xb] = [...pointers.values()];
        pinch = { a: this.dAt(xa), b: this.dAt(xb) };
        inspect(null);
        return;
      }
      // A finger reads once it moves sideways (up or down scrolls the page) or on a tap.
      down = { x: e.clientX, y: e.clientY, held: e.pointerType === 'mouse' };
      if (down.held) inspect(this.dAt(local(e)));
    });
    canvas.addEventListener('pointermove', (e) => {
      if (pointers.has(e.pointerId)) pointers.set(e.pointerId, local(e));
      if (pinch && pointers.size === 2) {
        const [xa, xb] = [...pointers.values()];
        if (Math.abs(xb - xa) < 8 || pinch.a === pinch.b) return;
        const b = this.box(), w = b.right - b.left;
        const span = ((pinch.b - pinch.a) * w) / (xb - xa);
        if (span > 0) { zoomTo(span, pinch.a, (xa - b.left) / w); this.draw(); }
        return;
      }
      if (pinch) return;
      if (pointers.has(e.pointerId) && down && !down.held) {
        const dx = Math.abs(e.clientX - down.x), dy = Math.abs(e.clientY - down.y);
        if (dx > 4 && dx > dy * 1.2) down.held = true; else return;
      }
      if (e.pointerType === 'mouse' || pointers.has(e.pointerId)) inspect(this.dAt(local(e)));
    });
    const up = (e) => {
      const was = pointers.has(e.pointerId);
      pointers.delete(e.pointerId);
      if (pinch) { if (!pointers.size) pinch = null; return; }
      if (!was || e.pointerType === 'mouse') return;
      if (down && !down.held) inspect(this.dAt(local(e)));
      down = null;
      const now = performance.now();
      if (this.zoomed && now - lastTap < 300 && Math.abs(local(e) - lastTapX) < 30) { lastTap = 0; this.v0 = this.v1 = 0; inspect(null); return; }
      lastTap = now; lastTapX = local(e);
    };
    canvas.addEventListener('pointerup', up);
    canvas.addEventListener('pointercancel', (e) => { pointers.delete(e.pointerId); pinch = null; down = null; });
    canvas.addEventListener('pointerleave', (e) => { if (e.pointerType === 'mouse') inspect(null); });
    canvas.addEventListener('dblclick', () => { this.v0 = this.v1 = 0; this.draw(); });
    canvas.addEventListener('wheel', (e) => {
      if (!this.series.length) return;
      e.preventDefault();
      const d = this.dAt(local(e)), lo = this.lo, hi = this.hi;
      zoomTo((hi - lo) * Math.exp(e.deltaY * 0.0015), d, (d - lo) / (hi - lo));
      this.cursor = d; this.draw();
    }, { passive: false });
    canvas.addEventListener('keydown', (e) => {
      if (e.key === 'Escape') { if (this.cursor != null) { e.stopPropagation(); inspect(null); } return; }
      if (e.key !== 'ArrowLeft' && e.key !== 'ArrowRight') return;
      e.preventDefault();
      const step = (this.hi - this.lo) / 100;
      inspect(Math.min(this.hi, Math.max(this.lo, (this.cursor ?? this.lo) + (e.key === 'ArrowRight' ? step : -step))));
    });
    new ResizeObserver(() => this.draw()).observe(canvas);
  }
  get total() { return Math.max(1, ...this.series.map((s) => s.samples[s.samples.length - 1]?.d || 0)); }
  get zoomed() { return this.v1 > this.v0; }
  get lo() { return this.zoomed ? this.v0 : 0; }
  get hi() { return this.zoomed ? this.v1 : this.total; }
  box() { const w = this.canvas.clientWidth, h = this.canvas.clientHeight; return { left: 44, right: Math.max(45, w - 12), top: 22, bottom: Math.max(23, h - 30), w, h }; }
  dAt(px) { const b = this.box(); return this.lo + Math.min(1, Math.max(0, (px - b.left) / (b.right - b.left))) * (this.hi - this.lo); }
  set(series, { align = this.align } = {}) {
    // A different total (one added or removed) shows all again.
    const total = Math.max(1, ...series.map((s) => s.samples[s.samples.length - 1]?.d || 0));
    if (this.zoomed && this.v1 > total) this.v0 = this.v1 = 0;
    Object.assign(this, { series, align }); this.draw();
  }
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
    const lo = this.lo, hi = this.hi, km = hi - lo >= 1000 || this.total >= 1000;
    g.textAlign = 'center';
    g.fillText(km ? 'Distance (km)' : 'Distance (m)', (b.left + b.right) / 2, b.h - 3);
    const shown = this.series.filter((s) => s.samples.some((x) => x.h != null));
    if (!shown.length) { g.font = font(12); g.fillText(this.series.length ? 'Getting the heights…' : 'Nothing to compare yet', b.w / 2, b.h / 2); return; }
    // One height scale for all, fitted to what is in view (as the other graphs).
    const base = (s) => (this.align ? (s.samples.find((x) => x.h != null)?.h ?? 0) : 0);
    let min = Infinity, max = -Infinity;
    for (const s of shown) { const o = base(s); for (const x of s.samples) if (x.h != null && x.d >= lo && x.d <= hi) { min = Math.min(min, x.h - o); max = Math.max(max, x.h - o); } }
    if (!isFinite(min)) { min = 0; max = 1; }
    const pad = Math.max(15, (max - min) * 0.06);
    const rh = b.bottom - b.top;
    const step = axis.step(max - min + 2 * pad, 5);
    const low = min - pad, high = max + pad;
    const X = (d) => b.left + ((d - lo) / (hi - lo)) * (b.right - b.left);
    const Y = (h) => b.bottom - ((h - low) / (high - low)) * rh;
    this.Y = Y;
    // Distance ticks.
    const dStep = axis.step(hi - lo, Math.max(2, Math.min(6, Math.floor((b.right - b.left) / 70))));
    g.fillStyle = muted; g.font = font(10); g.textAlign = 'center';
    for (let d = Math.ceil(lo / dStep) * dStep; d <= hi + 1e-6; d += dStep) g.fillText(km ? (d / 1000).toLocaleString('en-NZ', { maximumFractionDigits: dStep >= 1000 ? 0 : dStep % 100 === 0 ? 1 : 2 }) : `${Math.round(d)}`, X(d), b.bottom + 16);
    g.lineWidth = 0.7; g.strokeStyle = line; g.setLineDash([3, 4]); g.textAlign = 'right'; g.fillStyle = muted; g.font = font(10);
    for (let h = Math.ceil(low / step) * step; h <= high + 1e-6; h += step) { const y = Y(h); g.beginPath(); g.moveTo(b.left, y); g.lineTo(b.right, y); g.stroke(); g.fillText(`${this.align && h > 0 ? '+' : ''}${comma(h)}`, b.left - 6, y + 3.5); }
    g.setLineDash([]);
    g.strokeStyle = 'rgb(167,178,168)'; g.beginPath(); g.moveTo(b.left, b.top); g.lineTo(b.left, b.bottom); g.lineTo(b.right, b.bottom); g.stroke();
    g.save(); g.beginPath(); g.rect(b.left, b.top - 2, b.right - b.left + 2, rh + 4); g.clip();
    for (const s of shown) {
      const o = base(s), path = new Path2D(), fill = new Path2D();
      let pen = false, lastX = 0;
      for (const x of s.samples) {
        if (x.h == null) { if (pen) { fill.lineTo(lastX, b.bottom); fill.closePath(); } pen = false; continue; }
        const px = X(x.d), py = Y(x.h - o);
        if (pen) { path.lineTo(px, py); fill.lineTo(px, py); } else { path.moveTo(px, py); fill.moveTo(px, b.bottom); fill.lineTo(px, py); }
        lastX = px; pen = true;
      }
      if (pen) { fill.lineTo(lastX, b.bottom); fill.closePath(); }
      if (shown.length === 1) { g.globalAlpha = 0.15; g.fillStyle = s.colour; g.fill(fill); g.globalAlpha = 1; }
      g.strokeStyle = s.colour; g.lineWidth = 2; g.lineJoin = 'round'; g.stroke(path);
    }
    g.restore();
    // The readout: the line and a dot on each; the figures go to the strip under the graph.
    if (this.cursor == null || this.cursor < lo || this.cursor > hi) { this.onReadout?.(null); return; }
    const d = this.cursor, px = X(d);
    g.strokeStyle = ink; g.lineWidth = 1;
    g.beginPath(); g.moveTo(px, b.top); g.lineTo(px, b.bottom); g.stroke();
    const out = [];
    shown.forEach((s) => {
      const h = hAt(s.samples, d);
      if (h != null) { g.fillStyle = s.colour; g.beginPath(); g.arc(px, Y(h - base(s)), 4.5, 0, Math.PI * 2); g.fill(); g.strokeStyle = paper; g.lineWidth = 1.5; g.stroke(); }
      const gr = h == null ? null : gradeAt(s.samples, d);
      out.push({ colour: s.colour, name: s.short, height: h == null ? 'ended' : `${this.align ? `${h - base(s) >= 0 ? '+' : ''}${comma(h - base(s))}` : comma(h)} m`, grade: gr == null ? '' : `${gr > 0 ? '+' : gr < 0 ? '−' : ''}${Math.abs(Math.round(gr))}%` });
    });
    this.onReadout?.({ at: km ? `${(d / 1000).toFixed(1)} km` : `${Math.round(d)} m`, rows: out });
  }
}

// ---- The panel ----
/** The comparison, as a panel (Back returns to what was open). */
export function openCompare(ctx) {
  // Already showing (a route added from its own menu): it updates itself.
  if (ctx.sheet.current?.kind === 'compare' && ctx.sheet.isOpen) return;
  ctx.sheet.open({
    kind: 'compare', title: 'Compare',
    render(body, alive) {
      let align = store.get('compareAlign', false), editing = null, full = [], list = [], series = [];
      const canvas = el('canvas', { class: 'chart compare-chart' });
      const wrap = el('div', { class: 'chart-wrap compare-wrap' }, canvas);
      const chart = new CompareChart(canvas, (d) => {
        // On the map: a dot on every line that reaches that distance, in its colour.
        const dots = d == null ? [] : series.filter((x) => hAt(x.samples, d) != null).map((x) => ({ p: pointAt(x.samples, d), colour: x.colour }));
        ctx.marker(dots.length ? dots : null);
      }, (r) => readout(r));
      // Under the graph: the distance, then each one's height and grade there.
      const strip = el('div', { class: 'compare-readout', 'aria-live': 'polite' });
      const readout = (r) => {
        if (!r) { strip.replaceChildren(el('span', { class: 'compare-readout-hint' }, 'Touch the graph to read each height')); return; }
        strip.replaceChildren(el('span', { class: 'compare-readout-at' }, r.at), ...r.rows.map((x) => el('span', { title: x.name, 'aria-label': `${x.name}: ${x.height}${x.grade ? `, ${x.grade}` : ''}` },
          el('i', { class: 'compare-readout-dot', style: `background:${x.colour}` }), el('b', {}, x.height), x.grade ? ` ${x.grade}` : '')));
      };
      readout(null);
      const alignBox = el('input', { type: 'checkbox', role: 'switch', checked: align, onchange: () => { align = alignBox.checked; store.set('compareAlign', align); chart.set(series, { align }); } });
      const toggle = el('label', { class: 'switch' }, alignBox, el('i', { 'aria-hidden': 'true' }), 'Line up starts');
      ctx.sheet.setAside(toggle);
      const rows = el('div', { class: 'compare-rows' });
      const addButton = el('button', { class: 'btn', type: 'button', onclick: () => addMenu(ctx, addButton) }, '+ Add track or route');
      const clearButton = el('button', { class: 'btn', type: 'button', onclick: () => { keep([]); changed(); } }, 'Clear');
      const empty = el('p', { class: 'compare-empty' }, 'Open a walk, track, Te Araroa section or route and tap Compare to add it here. To compare part of one, drag across its elevation graph first: the button becomes Compare section.');
      const finder = searchBox(ctx);
      // Search above the cards; while typing on a touch screen it moves to the top, its results under it.
      const layout = el('div', { class: 'compare-layout' }, wrap, strip, empty, finder.node, rows, el('div', { class: 'sheet-actions' }, addButton, clearButton));
      // Only on touch screens (phones, tablets), where the on-screen keyboard covers the lower
      // half: with a mouse and keyboard the box stays where it is.
      finder.onTyping = (on) => {
        if (on && !matchMedia('(pointer: coarse)').matches) return;
        layout.classList.toggle('typing', on);
        if (on) { if (!matchMedia('(min-width: 800px)').matches) ctx.sheet.size('full'); body.scrollTop = 0; }
      };
      body.append(layout);
      const showMap = () => {
        const lines = list.map((it) => it.points);
        if (lines.length) ctx.select(lines); else ctx.select(null);
        return lines;
      };
      // One line's section, chosen in its row: the graph and its figures follow as it is dragged.
      const preview = (i, a, b) => {
        if (!full[i]) return;
        const it = { ...list[i], a, b };
        series[i].samples = part(full[i], it);
        const s = series[i].samples;
        rows.children[i]?.fill(s.length ? { distance: s[s.length - 1].d, ...stats(s) } : null);
        chart.set(series, { align });
      };
      const save = (id, a, b) => {
        const all = items(), k = all.findIndex((x) => x.id === id);
        if (k >= 0) { all[k] = { ...all[k], a: a != null ? Math.round(a) : null, b: b != null ? Math.round(b) : null }; keep(all); }
        editing = null; changed();
      };
      const toggleEdit = (id) => {
        if (editing === id) { const r = rows.querySelector('.compare-row.open'); r?.commit?.(); return; }
        rows.querySelector('.compare-row.open')?.commit?.(true);
        editing = id; render();
      };
      let again = 0, tries = 0;
      const render = async () => {
        list = items();
        empty.hidden = list.length > 0;
        wrap.hidden = strip.hidden = clearButton.hidden = toggle.hidden = !list.length;
        const lines = showMap();
        if (lines.length && !editing) ctx.fit(lines.flat());
        series = list.map((it, i) => ({ id: it.id, name: it.name, short: shortName(it.name), colour: COLOURS[i % COLOURS.length], samples: [] }));
        rows.replaceChildren(...list.map((it, i) => row(ctx, it, i, {
          open: editing === it.id, onToggle: () => toggleEdit(it.id),
          onPreview: (a, b) => preview(i, a, b), onSave: (a, b) => save(it.id, a, b),
          onClose: () => { ctx.range(null); showMap(); },
        })));
        chart.set(series, { align });
        full = await Promise.all(list.map((it) => profileOf(it)));
        if (!alive()) return;
        list.forEach((it, i) => {
          const samples = full[i] ? part(full[i], it) : [];
          series[i].samples = samples;
          rows.children[i]?.fill(samples.length ? { distance: samples[samples.length - 1].d, ...stats(samples) } : null, full[i]);
        });
        chart.set(series, { align });
        // A line whose heights did not come: tried again, a little later each time.
        clearTimeout(again);
        if (full.every(Boolean)) tries = 0;
        else if (tries < 5) again = setTimeout(() => { if (alive() && !editing) render(); }, 4000 * 2 ** tries++);
      };
      const online = () => { tries = 0; if (alive() && !editing && !full.every(Boolean)) render(); };
      addEventListener('online', online);
      listeners.add(render);
      listeners.add(finder.show);
      render();
      return () => { clearTimeout(again); removeEventListener('online', online); listeners.delete(render); listeners.delete(finder.show); ctx.select(null); ctx.marker(null); ctx.range(null); };
    },
  }, { push: true });
}
const shortName = (name) => (name.length > 22 ? `${name.replace(/^Te Araroa: /, 'TA: ').replace(/ (Track|Route|Walk|Tramping Track|Great Walk)$/i, '').slice(0, 22).trimEnd()}${name.length > 22 ? '…' : ''}` : name);

/** A compared line: its colour, name and figures. Tapped, it opens to choose its section:
 * drag A to B on its own graph (pinch or scroll to zoom). */
function row(ctx, it, i, { open, onToggle, onPreview, onSave, onClose }) {
  const r = span(it);
  const nums = el('div', { class: 'compare-nums' }, ...['Distance', 'Ascent', 'Descent', 'Highest'].map((l) => el('span', {}, l)), ...[0, 1, 2, 3].map(() => el('b', {}, '…')));
  const remove = el('button', { class: 'compare-remove', type: 'button', 'aria-label': `Remove ${it.name}`, onclick: (e) => { e.stopPropagation(); keep(items().filter((x) => x.id !== it.id)); changed(); } }, '✕');
  const head = el('div', { class: 'compare-head', role: 'button', tabindex: 0, 'aria-expanded': String(open), 'aria-label': `${it.name}${r ? `, ${kmText(r[0])} to ${kmText(r[1])} km` : ''}: choose the section to compare`,
    onclick: onToggle, onkeydown: (e) => { if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); onToggle(); } } },
    el('i', { class: 'compare-dot', style: `background:${COLOURS[i % COLOURS.length]}` }),
    el('div', { class: 'compare-name' }, it.name),
    el('span', { class: 'compare-more', 'aria-hidden': 'true' }, icon('chevron', 24)), remove, nums);
  const node = el('div', { class: `compare-row${open ? ' open' : ''}` }, head);
  node.fill = (s, samples) => {
    const v = s ? [distance(s.distance), height(s.ascent), height(s.descent), height(s.high)] : ['–', '–', '–', '–'];
    [...nums.querySelectorAll('b')].forEach((b, k) => { b.textContent = v[k]; });
    if (samples && node.load) node.load(samples);
  };
  if (!open) return node;
  // The section chooser, in the row.
  let a = it.a, b = it.b, total = length(it.points);
  const canvas = el('canvas', { class: 'chart' });
  const chart = new Chart(canvas, {
    onInspect: (s) => ctx.marker(s?.p || null),
    onRange: (sec, pa, pb, rr) => { if (!sec || !rr) { a = b = null; } else { [a, b] = rr; } sync(); },
  });
  const sync = () => {
    if (!chart.samples.length) return;
    onPreview(a, b);
    if (a != null) { const lo = Math.min(a, b), hi = Math.max(a, b); ctx.range({ a: pointAt(chart.samples, a), b: pointAt(chart.samples, b), part: chart.samples.filter((x) => x.d >= lo && x.d <= hi).map((x) => x.p) }); }
    else ctx.range(null);
  };
  node.commit = (quiet) => { onClose(); if (quiet) { const all = items(), k = all.findIndex((x) => x.id === it.id); if (k >= 0) { all[k] = { ...all[k], a: a != null ? Math.round(a) : null, b: b != null ? Math.round(b) : null }; keep(all); } return; } onSave(a, b); };
  node.load = (samples) => { if (chart.samples.length) return; chart.set(samples); total = samples[samples.length - 1].d; if (a != null) chart.select(a, b); else sync(); };
  node.append(el('div', { class: 'compare-edit' },
    el('div', { class: 'chart-wrap' }, canvas),
    el('div', { class: 'compare-edit-actions' },
        el('button', { class: 'btn', type: 'button', onclick: () => { a = b = null; chart.clear(); sync(); } }, 'Whole track'),
        el('button', { class: 'btn primary', type: 'button', onclick: () => node.commit() }, 'Done'))));
  ctx.fit(it.points);
  sync();
  return node;
}

/** Search in the compare bar (above the cards; at the top while typing): DOC walks, Te Araroa sections and saved routes,
 * each with + Add (Adding… while its line is read, ✓ Added once in). */
function searchBox(ctx) {
  const url = dataUrl('/data/places.tsv');
  const input = el('input', { type: 'search', placeholder: 'Search walks, tracks and routes', 'aria-label': 'Search walks, tracks and routes to compare', autocomplete: 'off', enterkeyhint: 'search' });
  const results = el('div', { class: 'compare-results', hidden: true });
  const node = el('form', { class: 'compare-search', role: 'search', onsubmit: (e) => { e.preventDefault(); input.blur(); } }, input, results);
  let hits = [], token = 0, wasTyping = false, away = false;
  document.addEventListener('pointerdown', (e) => { if (node.isConnected && input.value.trim() && !away && !node.contains(e.target)) { away = true; show(); } }, true);
  // The results keep to the room above the keyboard (the visual viewport's foot).
  const fit = () => requestAnimationFrame(() => {
    if (results.hidden) return;
    const vv = window.visualViewport, foot = vv ? vv.offsetTop + vv.height : innerHeight;
    results.style.maxHeight = `${Math.max(120, foot - results.getBoundingClientRect().top - 8)}px`;
  });
  window.visualViewport?.addEventListener('resize', fit);
  const adding = new Set();
  const plain = (t) => t.normalize('NFD').replace(/[\u0300-\u036f]/g, '').toLowerCase();
  const words = (t) => plain(t).split(/[^a-z0-9]+/).filter(Boolean);
  const matches = (q, name) => { const have = words(name); return q.length > 0 && q.every((w) => have.some((h) => h.startsWith(w))); };
  async function run() {
    const q = input.value.trim(), t = ++token;
    if (!q) { hits = []; show(); return; }
    const w = words(q), out = [];
    for (const r of store.get('routes', []).filter((r) => r.points?.length >= 2).sort((a, b) => (b.updated || 0) - (a.updated || 0))) {
      const name = r.name || 'Untitled route';
      if (matches(w, name)) out.push({ name, detail: `Saved route · ${distance(length(r.points))}`, kind: 'Route', line: async () => r.points });
    }
    try {
      const c = ctx.map.getCenter();
      const found = await searchWorker.call({ type: 'search', url, query: q, near: [c.lng, c.lat], limit: 30 });
      if (t !== token) return;
      for (const r of found || []) {
        const guid = r.kind === 'walk' ? guidOf(r.link) : null;
        if (guid) out.push({ name: r.name, detail: ['Walk', r.detail].filter(Boolean).join(' · '), kind: 'Walk', line: () => walkLineOf(guid), open: () => ctx.openWalk(guid) });
      }
    } catch { /* the names could not load: saved routes and Te Araroa only */ }
    const d = teAraroa.loaded();
    if (d && q.length >= 3) {
      let n = 0;
      for (const sec of d.sections) {
        if (n >= 5) break;
        if (!matches(w, sec.name) && !matches(w, `Te Araroa ${sec.name}`)) continue;
        n++;
        out.push({ name: `Te Araroa: ${sec.name}`, detail: `Te Araroa · ${sec.region || `Section ${sec.n}`}`, kind: 'Section', line: async () => teAraroa.sectionLine(d, sec), open: () => ctx.openTeAraroa(sec.slug) });
      }
    }
    if (t !== token) return;
    hits = out.slice(0, 8); show();
  }
  // The results float over the bar (the graph stays put). Closing the keyboard keeps the text and
  // the results (to scroll and pick from); a tap elsewhere puts them away, the text kept.
  function show() {
    const q = input.value.trim();
    const typing = document.activeElement === input || (!!q && !away);
    if (typing !== wasTyping) { wasTyping = typing; api.onTyping(typing); }
    results.hidden = !q || away;
    fit();
    if (!q) { results.replaceChildren(); return; }
    if (!hits.length) { results.replaceChildren(el('p', { class: 'compare-hint' }, 'No walks, Te Araroa sections or saved routes match')); return; }
    const list = items();
    results.replaceChildren(el('div', { class: 'compare-hits' }, ...hits.map((h) => {
      const inList = list.some((x) => x.name === h.name), busy = adding.has(h.name);
      return el('div', { class: 'compare-hit' },
        el('div', { class: 'compare-hit-text' }, el('b', {}, h.name), h.detail ? el('small', {}, h.detail) : null),
        el('button', { class: `btn${inList ? ' primary' : ''}`, type: 'button', onmousedown: (e) => e.preventDefault(), disabled: inList || busy, 'aria-label': inList ? `${h.name} added` : `Add ${h.name}`, onclick: () => addHit(h) }, inList ? '✓ Added' : busy ? 'Adding…' : '+ Add'));
    })));
  }
  async function addHit(h) {
    adding.add(h.name); show();
    let line = [];
    try { line = (await h.line()) || []; } catch { line = []; }
    adding.delete(h.name);
    if (line.length < 2) { show(); if (h.open) { toast(`Opening ${h.name}: tap Compare once its line shows.`); h.open(); } return; }
    // In: the box clears and the results close, the new line on the graph.
    input.value = ''; hits = []; input.blur();
    add(ctx, { name: h.name, kind: h.kind, line });
    show();
  }
  input.addEventListener('input', debounce(run, 150));
  input.addEventListener('focus', () => { away = false; show(); });
  input.addEventListener('input', () => { away = false; });
  input.addEventListener('blur', () => setTimeout(show, 0));
  input.addEventListener('keydown', (e) => { if (e.key === 'Escape') { e.stopPropagation(); input.value = ''; hits = []; input.blur(); show(); } });
  // The box's own × (a search field's clear): the results go with the text.
  input.addEventListener('search', () => { if (!input.value) { hits = []; show(); } });
  const api = { node, show, onTyping: () => {} };
  return api;
}

/** Adding from here: the routes saved in this browser. */
function addMenu(ctx, anchor) {
  const routes = store.get('routes', []).filter((r) => r.points?.length >= 2).sort((a, b) => (b.opened || b.updated || 0) - (a.opened || a.updated || 0)).slice(0, 8);
  const entries = routes.map((r) => ({ label: r.name || 'Untitled route', icon: 'route', action: () => add(ctx, { name: r.name || 'Untitled route', kind: 'Route', line: r.points }) }));
  entries.push({ label: 'A walk or track: open it, then tap Compare', divider: entries.length > 0, action: () => ctx.sheet.close() });
  menu(anchor, entries, { alignStart: true });
}
function pointAt(samples, d) {
  let lo = 0, hi = samples.length - 1;
  while (hi - lo > 1) { const m = (lo + hi) >> 1; if (samples[m].d <= d) lo = m; else hi = m; }
  const p = samples[lo], q = samples[hi], t = Math.min(1, Math.max(0, (d - p.d) / Math.max(1e-9, q.d - p.d)));
  return [p.p[0] + (q.p[0] - p.p[0]) * t, p.p[1] + (q.p[1] - p.p[1]) * t];
}

/** How many are being compared (for a badge). */
export const count = () => items().length;

const ICON = '<svg viewBox="0 0 24 24" width="20" height="20" aria-hidden="true" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"><path d="M3 19 9 9l4 5 3-4 5 9"/><path d="m3 14 5-6 5 3 8-7" opacity=".45"/></svg>';
/** The map's Compare button, under Layers: shown while anything is being compared, with how many. */
export function mapButton(ctx) {
  const badge = el('b', { class: 'compare-badge' });
  const button = el('button', { id: 'compare-button', class: 'tile compare-tile', type: 'button', title: 'Compare elevation', onclick: () => { ctx.closeDrawer?.(); openCompare(ctx); } });
  button.innerHTML = ICON;
  button.append(badge);
  const update = () => {
    const n = items().length;
    button.hidden = !n;
    badge.textContent = String(n);
    button.setAttribute('aria-label', `Compare elevation: ${n} ${n === 1 ? 'track' : 'tracks'}`);
  };
  update();
  listeners.add(update);
  addEventListener('storage', (e) => { if (e.key?.endsWith(KEY)) update(); });
  document.body.append(button);
  return button;
}
export const onChange = (f) => { listeners.add(f); return () => listeners.delete(f); };
