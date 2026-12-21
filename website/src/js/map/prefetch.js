// Tiles just past the screen's edges, loaded ahead (NZ Topo and LINZ aerial).
//
// MapLibre asks only for the tiles in view, so a tile coming in at the edge as the
// map pans starts downloading then, and LINZ takes up to a second or more for a tile
// it has not served lately. This asks for the ring of tiles around each in-view tile
// (two deep ahead of the way the map is moving), with low priority, a few at a time.
// LINZ and the overview let the browser keep tiles (a week, or for good), so when
// MapLibre asks for one, the browser already has it. Nothing is drawn from here.
import { urls } from './style.js';
import { warmUrls } from './overview.js';

const SOURCES = ['topo', 'topo50', 'aerial'];
const AT_ONCE = 4; // requests of ours in flight
const MOST = 96; // tiles queued per look at the view
const SEEN = 4000; // tile addresses remembered as already asked for

const fill = (t, z, x, y) => t.replace('{z}', z).replace('{x}', x).replace('{y}', y);

export function prefetch(map) {
  // The browser's data saver, or a phone on mobile data (where the browser says so): nothing ahead.
  const net = navigator.connection;
  const saving = () => !!net && (net.saveData || net.type === 'cellular' || /2g|3g/.test(net.effectiveType || ''));
  const seen = new Set();
  let queue = [], active = 0, timer = 0, last = null;

  const remember = (url) => {
    seen.add(url);
    if (seen.size > SEEN) seen.delete(seen.values().next().value);
  };
  function pump() {
    while (active < AT_ONCE && queue.length) {
      const url = queue.shift();
      if (seen.has(url)) continue;
      remember(url);
      active++;
      fetch(url, { priority: 'low' }).then((r) => r.arrayBuffer()).catch(() => seen.delete(url)).finally(() => { active--; pump(); });
    }
  }

  // Which way the map is moving, in tiles (x east, y south), from the last look.
  function heading() {
    const c = map.getCenter(), lat = Math.max(-85, Math.min(85, c.lat)) * (Math.PI / 180);
    const now = [(c.lng + 180) / 360, (1 - Math.log(Math.tan(Math.PI / 4 + lat / 2)) / Math.PI) / 2];
    const was = last; last = now;
    if (!was) return [0, 0];
    const dx = now[0] - was[0], dy = now[1] - was[1], d = Math.hypot(dx, dy);
    return d < 1e-9 ? [0, 0] : [dx / d, dy / d];
  }

  async function look() {
    timer = 0;
    if (document.hidden) return;
    if (saving()) { queue = []; return; }
    const [hx, hy] = heading();
    const natural = !/[?&]raw/.test(map.getSource('aerial')?.tiles?.[0] || '');
    const ahead = [], around = [];
    for (const id of SOURCES) {
      const tm = map.style?.tileManagers?.[id];
      if (!tm?.used || typeof tm.getIds !== 'function') continue;
      const inView = new Set(), tiles = [];
      for (const key of tm.getIds()) {
        const c = tm.getTileByID(key)?.tileID?.canonical;
        if (!c) continue;
        const k = `${c.z}/${c.x}/${c.y}`;
        if (!inView.has(k)) { inView.add(k); tiles.push(c); }
      }
      // Only the finest tiles in view: their neighbours are the ones that come in next.
      const top = Math.max(-1, ...tiles.map((c) => c.z));
      for (const c of tiles) {
        if (c.z < top - 1) continue;
        const n = 2 ** c.z;
        for (let dy = -2; dy <= 2; dy++) for (let dx = -2; dx <= 2; dx++) {
          const far = Math.abs(dx) === 2 || Math.abs(dy) === 2;
          const toward = dx * hx + dy * hy;
          if (far && toward < 0.9) continue; // two out only straight ahead
          const x = c.x + dx, y = c.y + dy;
          if (y < 0 || y >= n || x < 0 || x >= n || inView.has(`${c.z}/${x}/${y}`)) continue;
          (toward > 0.3 ? ahead : around).push([id, c.z, x, y]);
        }
      }
    }
    const want = [];
    for (const [id, z, x, y] of [...ahead, ...around]) {
      if (want.length >= MOST) break;
      if (id === 'aerial') want.push(...(await warmUrls(z, x, y, natural)));
      else want.push(fill(id === 'topo' ? urls.topo250 : urls.topo50, z, x, y));
    }
    queue = [...new Set(want)].filter((u) => !seen.has(u));
    pump();
  }
  const soon = (ms) => { if (!timer) timer = setTimeout(look, ms); };
  map.on('move', () => soon(250));
  map.on('moveend', () => { clearTimeout(timer); timer = 0; soon(60); });
  map.on('idle', () => soon(0));
}
