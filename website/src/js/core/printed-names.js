// The hut and track names of LINZ's Topo50 picture, where they are printed, and what each
// names (the apps' search/printed-names.txt, made by tools/topo-print). The names are part of
// the picture, so a tap on one is matched here (the apps' PrintedNames).
const WORLD = 2 ** 23; // Zoom-15 pixels.
/** Names can be read, and so tapped, from this map zoom. */
export const MIN_ZOOM = 12;
const lon = (x) => (x / WORLD) * 360 - 180;
const lat = (y) => (Math.atan(Math.sinh(Math.PI * (1 - (2 * y) / WORLD))) * 180) / Math.PI;

/** Rows of a name's middle, width, height and slope, the hut or the point on the track nearest the word, and the hut's name (none: a track). */
export function parse(text) {
  return text.split('\n').map((l) => l.split('\t')).filter((f) => f.length >= 7).map((f) => {
    const [x, y, w, h, turn, tx, ty] = f.slice(0, 7).map(Number), t = (turn * Math.PI) / 180;
    return { x, y, w: w / 2, h: h / 2, c: Math.cos(t), s: Math.sin(t), at: [lon(tx), lat(ty)], hut: f[7] || null };
  });
}
/** The name at [lng, lat], within `margin` pixels at `zoom`. */
export function nameAt(rows, [lng, la], zoom, margin = 6) {
  const x = ((lng + 180) / 360) * WORLD, y = ((1 - Math.asinh(Math.tan((la * Math.PI) / 180)) / Math.PI) / 2) * WORLD;
  const reach = (margin * WORLD) / (512 * 2 ** zoom);
  let best = null, bestAway = 0, bestMiddle = 0;
  for (const n of rows) {
    const dx = x - n.x, dy = y - n.y, far = n.w + n.h + reach;
    if (Math.abs(dx) > far || Math.abs(dy) > far) continue;
    const away = Math.hypot(Math.max(0, Math.abs(dx * n.c + dy * n.s) - n.w), Math.max(0, Math.abs(dy * n.c - dx * n.s) - n.h));
    if (away > reach) continue;
    const middle = Math.hypot(dx, dy);
    if (!best || away < bestAway || (away === bestAway && middle < bestMiddle)) { best = n; bestAway = away; bestMiddle = middle; }
  }
  return best;
}
