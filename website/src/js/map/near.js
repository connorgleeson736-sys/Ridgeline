// A walks-near page (/walks-near/<town>/, lib/seo-pages.mjs): its walks numbered on the
// map, their lines drawn, and its panel's list (the page's own text) tied to them.
// Numbers too close to tell apart join into one "N walks" bubble, which frames them.

const LINE = 'rgb(255,201,74)';

/** Shows the page's walks while its panel is open; returns the cleanup. */
export function showNear(ctx) {
  const { map } = ctx;
  // The page's text, kept: it is out of the document while another panel shows (Back
  // shows this one again before putting it back).
  const text = page ||= document.getElementById('place-text');
  const data = readData(text);
  if (!data.length) return () => {};
  let shown = new Set(data.map((w) => w.n)), hot = 0;

  // ---- Lines ----
  const features = () => ({ type: 'FeatureCollection', features: data.filter((w) => shown.has(w.n)).map((w) => ({ type: 'Feature', properties: { hot: w.n === hot }, geometry: { type: 'MultiLineString', coordinates: w.lines } })) });
  if (!map.getSource('near')) {
    map.addSource('near', { type: 'geojson', data: features() });
    const before = map.getLayer('selection-halo') ? 'selection-halo' : undefined;
    map.addLayer({ id: 'near-halo', type: 'line', source: 'near', layout: { 'line-join': 'round', 'line-cap': 'round' }, paint: { 'line-color': 'rgb(28,22,12)', 'line-opacity': 0.6, 'line-width': ['case', ['get', 'hot'], 9, 6] } }, before);
    map.addLayer({ id: 'near-line', type: 'line', source: 'near', layout: { 'line-join': 'round', 'line-cap': 'round' }, paint: { 'line-color': LINE, 'line-width': ['case', ['get', 'hot'], 5, 3] } }, before);
  } else map.getSource('near').setData(features());
  const redraw = () => map.getSource('near')?.setData(features());

  // ---- Numbers ----
  const box = document.createElement('div');
  box.className = 'near-marks';
  map.getContainer().appendChild(box);
  const pool = [];
  const rowOf = (n) => text.querySelector(`.near-row[data-n="${n}"]`);
  const place = () => {
    const pts = data.filter((w) => shown.has(w.n) && w.point).map((w) => ({ w, p: map.project(w.point) }));
    const groups = [];
    const mid = (g) => ({ x: g.items.reduce((s, q) => s + q.p.x, 0) / g.items.length, y: g.items.reduce((s, q) => s + q.p.y, 0) / g.items.length });
    for (const q of pts) { const g = groups.find((g) => { const c = mid(g); return Math.hypot(c.x - q.p.x, c.y - q.p.y) < 28; }); if (g) g.items.push(q); else groups.push({ items: [q] }); }
    // A bubble is wider than a number: it takes in those it would cover.
    for (let again = true; again;) {
      again = false;
      outer: for (let i = 0; i < groups.length; i++) for (let j = i + 1; j < groups.length; j++) {
        const a = mid(groups[i]), b = mid(groups[j]), r = groups[i].items.length > 1 || groups[j].items.length > 1 ? 44 : 28;
        if (Math.hypot(a.x - b.x, a.y - b.y) < r) { groups[i].items.push(...groups[j].items); groups.splice(j, 1); again = true; break outer; }
      }
    }
    while (pool.length < groups.length) {
      const b = document.createElement('button');
      b.type = 'button';
      b.addEventListener('click', () => pick(b));
      b.addEventListener('pointerenter', () => { if (b.ns.length === 1) highlight(b.ns[0]); });
      b.addEventListener('pointerleave', () => highlight(0));
      box.appendChild(b); pool.push(b);
    }
    const W = map.getContainer().clientWidth, H = map.getContainer().clientHeight;
    pool.forEach((b, i) => {
      const g = groups[i];
      if (!g) { b.hidden = true; return; }
      const c = mid(g), ns = g.items.map((q) => q.w.n);
      b.hidden = c.x < -30 || c.y < -30 || c.x > W + 30 || c.y > H + 30;
      b.ns = ns; b.items = g.items;
      const label = ns.length > 1 ? `${ns.length} walks` : String(ns[0]);
      if (b.textContent !== label) b.textContent = label;
      b.className = `near-mark${ns.length > 1 ? ' group' : ''}${ns.length === 1 && ns[0] === hot ? ' hot' : ''}`;
      b.setAttribute('aria-label', ns.length > 1 ? `${ns.length} walks: zoom in` : rowOf(ns[0])?.querySelector('b')?.textContent || label);
      b.style.transform = `translate(${Math.round(c.x)}px,${Math.round(c.y)}px) translate(-50%,-50%)`;
    });
  };
  // One walk: opened as its list row would (js/map/main.js follows its link); several: framed.
  const pick = (b) => {
    if (b.ns.length === 1) { rowOf(b.ns[0])?.click(); return; }
    const pts = b.items.flatMap((q) => q.w.lines.flat().concat([q.w.point]));
    ctx.fitBox(bounds(pts));
  };
  const highlight = (n) => {
    if (hot === n) return;
    hot = n;
    for (const r of text.querySelectorAll('.near-row.hot')) r.classList.remove('hot');
    if (n) rowOf(n)?.classList.add('hot');
    redraw(); place();
  };
  map.on('render', place);
  place();

  // ---- The list: hovering a walk lights it; Show picks a length ----
  const enter = (e) => { const r = e.target.closest?.('.near-row'); if (r) highlight(+r.dataset.n); };
  const leave = (e) => { if (e.target.closest?.('.near-row') && !e.relatedTarget?.closest?.('.near-row')) highlight(0); };
  text.addEventListener('pointerover', enter);
  text.addEventListener('pointerout', leave);
  const seg = text.querySelector('.near-seg');
  const choose = (e) => {
    const btn = e.target.closest?.('button[data-g]');
    if (!btn) return;
    const g = btn.dataset.g;
    for (const b of seg.querySelectorAll('button')) b.classList.toggle('on', b === btn);
    for (const s of text.querySelectorAll('.near-group')) s.hidden = g !== 'all' && s.dataset.g !== g;
    shown = new Set(data.filter((w) => g === 'all' || w.g === g).map((w) => w.n));
    redraw(); place();
    const pts = data.filter((w) => shown.has(w.n)).flatMap((w) => w.lines.flat().concat([w.point]));
    if (pts.length) ctx.fitBox(bounds(pts));
  };
  seg?.addEventListener('click', choose);

  return () => {
    map.off('render', place);
    box.remove();
    map.getSource('near')?.setData({ type: 'FeatureCollection', features: [] });
    text.removeEventListener('pointerover', enter);
    text.removeEventListener('pointerout', leave);
    seg?.removeEventListener('click', choose);
    for (const r of text.querySelectorAll('.near-row.hot')) r.classList.remove('hot');
  };
}

let page = null;

function readData(text) {
  try { return JSON.parse(text?.querySelector('#near-data')?.textContent || '[]'); } catch { return []; }
}

function bounds(pts) {
  let w = 180, s = 90, e = -180, n = -90;
  for (const p of pts) { if (!p) continue; w = Math.min(w, p[0]); e = Math.max(e, p[0]); s = Math.min(s, p[1]); n = Math.max(n, p[1]); }
  // At least ~1 km across (one walk's start alone would zoom right in).
  const pad = 0.006;
  if (e - w < pad) { w -= pad / 2; e += pad / 2; }
  if (n - s < pad) { s -= pad / 2; n += pad / 2; }
  return [w, s, e, n];
}
