// Te Araroa's food stops and shops as round badges with a white symbol, like the waypoints
// (the app's FoodIcons): supermarket (a trolley), store (a bag), café (a cup), a box to send
// (a parcel).

export const FOOD_KINDS = ['supermarket', 'store', 'cafe', 'box'];
export const FOOD_COLOURS = { supermarket: '#22a35a', store: '#2b8c7e', cafe: '#c4742f', box: '#ef3b5d' };
/** A stop's or shop's kind ('full'/'limited' levels as the app reads them). */
export const foodKind = (x) => {
  const k = x?.kind || ({ full: 'supermarket', box: 'box' })[x?.level] || 'store';
  return FOOD_KINDS.includes(k) ? k : 'store';
};

/** The badge centred on (x, y), radius r (px). */
export function drawFood(g, x, y, radius, kind) {
  const fill = FOOD_COLOURS[kind] || FOOD_COLOURS.store;
  g.fillStyle = 'rgba(0,0,0,.24)'; g.beginPath(); g.arc(x, y + 0.5, radius - 0.2, 0, Math.PI * 2); g.fill();
  const r = radius - 0.6;
  g.fillStyle = fill; g.beginPath(); g.arc(x, y, r, 0, Math.PI * 2); g.fill();
  g.strokeStyle = '#fff'; g.lineWidth = 1.4; g.beginPath(); g.arc(x, y, r - 0.7, 0, Math.PI * 2); g.stroke();
  const s = r * 0.5;
  const P = (dx, dy) => [x + s * dx, y + s * dy];
  const path = (pts) => { g.beginPath(); pts.forEach(([a, b], i) => (i ? g.lineTo(a, b) : g.moveTo(a, b))); };
  const round = (l, t, rr, b, rad) => { g.beginPath(); g.roundRect(x + s * l, y + s * t, s * (rr - l), s * (b - t), s * rad); g.fill(); };
  g.fillStyle = '#fff'; g.strokeStyle = '#fff'; g.lineCap = 'round'; g.lineJoin = 'round';
  if (kind === 'supermarket') {
    path([P(-1.05, -0.8), P(-0.7, -0.8), P(-0.4, 0.35), P(0.75, 0.35)]); g.lineWidth = s * 0.2; g.stroke();
    path([P(-0.62, -0.5), P(1.0, -0.5), P(0.8, 0.18), P(-0.45, 0.18)]); g.closePath(); g.fill();
    for (const dx of [-0.3, 0.6]) { g.beginPath(); g.arc(x + s * dx, y + s * 0.78, s * 0.2, 0, Math.PI * 2); g.fill(); }
  } else if (kind === 'store') {
    round(-0.8, -0.4, 0.8, 0.95, 0.15);
    g.lineWidth = s * 0.2; g.lineCap = 'butt'; g.beginPath(); g.arc(x, y - s * 0.525, s * 0.42, Math.PI, Math.PI * 2); g.stroke();
  } else if (kind === 'cafe') {
    g.beginPath(); g.moveTo(...P(-0.85, -0.55)); g.lineTo(...P(0.55, -0.55)); g.lineTo(...P(0.45, 0.45));
    g.quadraticCurveTo(...P(0.4, 0.7), ...P(0.15, 0.7)); g.lineTo(...P(-0.45, 0.7)); g.quadraticCurveTo(...P(-0.7, 0.7), ...P(-0.75, 0.45)); g.closePath(); g.fill();
    round(-1.0, 0.82, 0.75, 1.0, 0.09);
    g.lineWidth = s * 0.18; g.beginPath(); g.arc(x + s * 0.68, y - s * 0.08, s * 0.28, 0, Math.PI * 2); g.stroke();
    g.lineWidth = s * 0.13;
    for (const dx of [-0.45, -0.05]) { g.beginPath(); g.moveTo(...P(dx, -0.75)); g.quadraticCurveTo(...P(dx + 0.2, -0.95), ...P(dx, -1.15)); g.stroke(); }
  } else {
    round(-0.9, -0.7, 0.9, 0.85, 0.12);
    g.fillStyle = fill; g.fillRect(x - s * 0.13, y - s * 0.7, s * 0.26, s * 1.55); g.fillRect(x - s * 0.9, y - s * 0.2, s * 1.8, s * 0.14);
  }
}

function canvas(size, kind, scale) {
  const c = document.createElement('canvas');
  c.width = Math.round(size * scale); c.height = Math.round(size * scale);
  c.style.width = `${size}px`; c.style.height = `${size}px`;
  const g = c.getContext('2d'); g.scale(scale, scale); drawFood(g, size / 2, size / 2, size / 2, kind);
  return c;
}
/** The badge for lists and keys. */
export function foodBadge(x, size = 18) {
  const c = canvas(size, typeof x === 'string' ? x : foodKind(x), devicePixelRatio || 1);
  c.className = 'food-badge'; c.setAttribute('aria-hidden', 'true');
  return c;
}
/** Adds the map's badges ('food-<kind>', 18 px at 2x) where missing. */
export function addFoodImages(map) {
  for (const kind of FOOD_KINDS) {
    const id = `food-${kind}`;
    if (map.hasImage(id)) continue;
    const c = canvas(18, kind, 2);
    map.addImage(id, { width: c.width, height: c.height, data: new Uint8Array(c.getContext('2d').getImageData(0, 0, c.width, c.height).data.buffer) }, { pixelRatio: 2 });
  }
}
