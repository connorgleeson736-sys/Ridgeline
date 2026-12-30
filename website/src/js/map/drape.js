// The ground's picture. MapLibre draws the photos and lines of each piece of 3D ground into a
// picture of its own first, 1024 pixels across whatever the screen: a piece is 512 to 1024 CSS
// pixels wide, so a phone drew it at a half to a third of its own sharpness. Here it is as fine
// as the screen, as far as the memory for these pictures goes (the apps draw straight to the screen).
const STEP = 512, LEAST = 1024, MOST = 3072;

/** Pixels across for `tiles` pieces of ground at `zoom`, drawn at `ratio` pixels to a CSS pixel,
 * in `budget` bytes (4 a pixel, and a third more for the smaller copies). */
export function size({ zoom, ratio, tiles, budget }) {
  const wanted = Math.ceil(512 * 2 ** (zoom - Math.floor(zoom)) * ratio / STEP) * STEP;
  const room = Math.floor(Math.sqrt(budget / (Math.max(1, tiles) * 16 / 3)) / STEP) * STEP;
  return Math.max(LEAST, Math.min(wanted, room, MOST));
}

/** Keeps the map's ground as sharp as its screen. Set at rest; a movement that brings in more
 * ground than `budget` holds at the size it has only makes the new pictures smaller. */
export function sharpGround(map, budget) {
  const parts = () => {
    const painter = map.painter, rtt = painter?.renderToTexture, ground = map.terrain?.tileManager;
    return rtt?.rttSize && ground?.getRenderableTiles && painter.clearRTTPool ? { painter, rtt, tiles: ground.getRenderableTiles() } : null; // flat, or another engine
  };
  const best = ({ painter, tiles }) => Math.min(size({ zoom: map.getZoom(), ratio: map.getPixelRatio(), tiles: tiles.length, budget }), painter.context.gl.getParameter(painter.context.gl.MAX_TEXTURE_SIZE));
  const set = () => {
    const p = parts(); if (!p || map.isMoving()) return;
    const next = best(p);
    if (next === p.rtt.rttSize && p.tiles.every((t) => t.rttObjects.every((o) => !o || o.size === next))) return;
    p.rtt.rttSize = next;
    for (const t of p.tiles) t.releaseRTT(p.painter);
    p.painter.clearRTTPool();
    map.triggerRepaint();
  };
  const within = () => {
    const p = parts(); if (!p) return;
    if (p.tiles.length * p.rtt.rttSize ** 2 * 16 / 3 > budget) p.rtt.rttSize = Math.min(p.rtt.rttSize, best(p));
  };
  map.on('render', within);
  for (const e of ['moveend', 'terrain', 'idle']) map.on(e, set);
}
