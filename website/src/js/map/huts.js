// The map's hut and bivouac symbols, in the hut names' cream with a dark outline (dots before):
// a small hut, and NZ Topo50's own bivouac, a rock shelter's round mouth on a ground line. The
// same drawings, as SVG, key the Layers card.

export const HUT_ICONS = ['hut', 'bivouac'];
const SIZE = 20;
/** The hut in a 20 × 20 box: walls under wide eaves, a chimney, and its door. */
const BODY = 'M10 2.6 L18 9.7 L16.6 11.3 L15.6 10.4 L15.6 17 L4.4 17 L4.4 10.4 L3.4 11.3 L2 9.7 L4.9 7.1 L4.9 3.9 L7 3.9 L7 5.3 Z';
/** Topo50's proportions: the disc cut 0.72 of its radius below its middle, the line 1.7 out each way. */
const BIVOUAC = 'M1.7 13.5 L6.36 13.5 A5.05 5.05 0 1 1 13.64 13.5 L18.3 13.5 L18.3 15.1 L1.7 15.1 Z';
const DOOR = 'M8.3 17 L8.3 12.2 L11.7 12.2 L11.7 17 Z';

function draw(kind, scale) {
  const c = document.createElement('canvas');
  c.width = c.height = SIZE * scale;
  const g = c.getContext('2d'); g.scale(scale, scale); g.lineJoin = 'round';
  const body = new Path2D(kind === 'hut' ? BODY : BIVOUAC);
  g.strokeStyle = '#233d34'; g.lineWidth = 2.8; g.stroke(body);
  g.fillStyle = '#f6db94'; g.fill(body);
  if (kind === 'hut') { g.fillStyle = '#233d34'; g.fill(new Path2D(DOOR)); }
  return g.getImageData(0, 0, c.width, c.height);
}
/** Adds the map's hut symbols where missing, as sharp as the screen. */
export function addHutImages(map) {
  const scale = Math.max(2, Math.min(4, Math.ceil(devicePixelRatio || 1)));
  for (const kind of HUT_ICONS) {
    if (map.hasImage(kind)) continue;
    const { width, height, data } = draw(kind, scale);
    map.addImage(kind, { width, height, data: new Uint8Array(data.buffer) }, { pixelRatio: scale });
  }
}
/** The ring round the hut whose page is open, in an open track's yellow with the symbols' dark edge. */
export function addHutRing(map, scale = 3) {
  if (map.hasImage('hut-ring')) return;
  const c = document.createElement('canvas'); c.width = c.height = 42 * scale;
  const g = c.getContext('2d'); g.scale(scale, scale); g.arc(21, 21, 17, 0, 2 * Math.PI);
  g.strokeStyle = '#233d34'; g.lineWidth = 6; g.stroke(); g.strokeStyle = '#ffc94a'; g.lineWidth = 3.4; g.stroke();
  map.addImage('hut-ring', g.getImageData(0, 0, c.width, c.height), { pixelRatio: scale });
}
/** The hut names' distance from their symbols (ems); `ringed`, the open hut's name, clear of its ring. */
export const nameOffset = (ringed) => (ringed ? ['case', ['==', ['get', 'name'], ringed], ['literal', [1.9, 0]], ['literal', [0.95, 0]]] : [0.95, 0]);
/** The app's hut dot layer as these symbols: every hut shows, as its dot did. */
export function hutLayer({ paint, ...dot }) {
  return { ...dot, type: 'symbol', layout: { ...dot.layout, 'icon-image': ['case', ['==', ['get', 'amenity'], 'bivouac'], 'bivouac', 'hut'], 'icon-size': ['interpolate', ['linear'], ['zoom'], 12, 0.85, 15, 1.1], 'icon-allow-overlap': true, 'icon-ignore-placement': true, 'icon-padding': 0 } };
}
/** The symbols for the Layers card. */
export const hutKeys = () => HUT_ICONS.map((kind) => {
  const s = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
  s.setAttribute('viewBox', `0 0 ${SIZE} ${SIZE}`); s.setAttribute('class', 'key-hut'); s.setAttribute('aria-hidden', 'true');
  s.innerHTML = `<path d="${kind === 'hut' ? BODY : BIVOUAC}" fill="#f6db94" stroke="#233d34" stroke-width="2.8" stroke-linejoin="round" paint-order="stroke"/>${kind === 'hut' ? `<path d="${DOOR}" fill="#233d34"/>` : ''}`;
  return s;
});
