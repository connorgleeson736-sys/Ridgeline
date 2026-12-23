// A place to stand and look around: the camera held at one spot on the real terrain, for
// Name that Skyline. Two of these take turns, so the next view loads behind the one in play.
import { urls } from '../map/style.js';
import { warmUrls } from '../map/overview.js';
import { el } from '../map/ui.js';
import { clamp } from '../core/light.js';
import { makeMap, movable, reducedMotion } from './stage.js';

const NEAR = 700, RAD = Math.PI / 180;
/** How soon tiles get coarser with distance: [levels, ratio] as MapLibre takes them. A view
 * first loads QUICK, a whole picture from about a quarter of the tiles, then FULL, the main
 * map's detail, over the top of it. */
const QUICK = { aerial: [9, 8], terrain: [9, 6] }, FULL = { aerial: [6, 3.5], terrain: [8, 3.5] };
/** How wide it looks: a tall phone needs more height to see as much across. */
const wide = () => clamp(innerWidth < innerHeight ? 58 : 44, 20, 70);
const saving = () => { const n = navigator.connection; return !!n && (n.saveData || /2g|3g/.test(n.effectiveType || '')); };

/** `parent`: where its map goes; `onTurn(deck)`: after every change of view. */
export async function makeDeck(parent, first, onTurn = () => {}) {
  const box = el('div', { class: 'deck' }); parent.append(box);
  let view = first, face = first.f, up = 0, fov = wide(), alive = false, seen = null, whole = null, ahead = null;
  const map = await makeMap(first.p, {
    credits: 'bottom-left',
    layers: { names: false, tracks: false, contours: false },
    options: { container: box, minZoom: 0, maxZoom: 22, maxPitch: 150, fadeDuration: 0, maxTileCacheSize: 300, keyboard: false },
  });
  map.setCenterClampedToGround(false);
  movable(map, false);

  const detail = (d) => { for (const [id, lod] of Object.entries(d)) { try { map.setSourceTileLodParams(...lod, id); } catch { /* older engines */ } } map.triggerRepaint(); };
  function point() {
    const p = view.p, a = face * RAD, to = [p[0] + (Math.sin(a) * NEAR) / (111_320 * Math.cos(p[1] * RAD)), p[1] + (Math.cos(a) * NEAR) / 111_320];
    if (map.getVerticalFieldOfView() !== fov) map.setVerticalFieldOfView(fov);
    map.jumpTo(map.calculateCameraOptionsFromTo(p, view.e, to, view.e + NEAR * Math.tan(up * RAD)));
    onTurn(deck);
  }
  let frame = 0;
  const later = () => { frame ||= requestAnimationFrame(() => { frame = 0; point(); }); };

  const deck = {
    map, box,
    get view() { return view; }, get face() { return ((face % 360) + 360) % 360; }, get up() { return up; }, get fov() { return fov; },
    /** Stands at a view, facing its best side. */
    stand(v) {
      ahead?.abort(); ahead = null;
      view = v; face = v.f; fov = wide();
      // The skyline a third of the way down, whatever its height.
      up = clamp(v.s - fov * 0.13, -fov * 0.15, 30);
      point();
      const mine = view;
      detail(QUICK);
      // The map lifts a camera that half-loaded ground would bury: put back as it loads.
      const again = setInterval(() => { if (view === mine && !frame && !drag) point(); }, 700);
      const loaded = (ms) => new Promise((done) => {
        const end = () => { clearTimeout(late); map.off('idle', idle); if (view === mine && !drag) point(); done(); };
        const idle = () => { if (map.areTilesLoaded()) end(); }, late = setTimeout(end, ms);
        map.on('idle', idle); map.triggerRepaint();
      });
      seen = loaded(9000).then(() => { if (view === mine) detail(FULL); });
      whole = seen.then(() => (view === mine ? loaded(20_000) : null)).then(() => clearInterval(again));
      return deck;
    },
    /** Once there is a whole picture, though not yet at its sharpest. */
    get seen() { return seen; },
    /** Once it is all there, at full detail. */
    get whole() { return whole; },
    turn(dx, dy) { face += dx; up = clamp(up + dy, -30, 40); later(); },
    /** Faces a bearing, unless it is well in view already. */
    faceTo(bearing) { if (Math.abs(((bearing - face + 540) % 360 + 360) % 360 - 180) > fov * 0.25) { face = bearing; later(); } },
    zoom(k) { fov = clamp(fov * k, 14, 70); later(); },
    /** In front, and turned by hand; or behind, loading. */
    show(on) { alive = on; box.classList.toggle('on', on); if (!on) { drag = null; } else onTurn(deck); },
    /** Where a bearing and height in degrees fall on the screen, or null. */
    place(bearing, height) {
      const t = (bearing - face) * RAD, e = height * RAD, u = up * RAD, w = box.clientWidth, h = box.clientHeight;
      const x = Math.cos(e) * Math.sin(t), y = Math.cos(e) * Math.cos(t), z = Math.sin(e), ahead2 = y * Math.cos(u) + z * Math.sin(u);
      if (ahead2 < 0.1) return null;
      const f = h / 2 / Math.tan((fov / 2) * RAD);
      return [w / 2 + (f * x) / ahead2, h / 2 - (f * (z * Math.cos(u) - y * Math.sin(u))) / ahead2];
    },
    /** Fetches the rest of the way round into the browser's cache, for when the player turns:
     * the zooms this view used at each distance, in every direction. */
    async warm() {
      if (saving() || ahead) return;
      const stop = ahead = new AbortController(), list = [];
      for (const id of ['terrain', 'aerial']) {
        const tiles = map.style?.tileManagers?.[id], rings = new Map(), have = new Set();
        for (const key of tiles?.getIds?.() || []) {
          const c = tiles.getTileByID(key)?.tileID?.canonical; if (!c) continue;
          have.add(`${c.z}/${c.x}/${c.y}`);
          const [x, y] = tileOf(view.p, c.z), d = Math.hypot(c.x + 0.5 - x, c.y + 0.5 - y), r = rings.get(c.z) || rings.set(c.z, [d, d]).get(c.z);
          r[0] = Math.min(r[0], d); r[1] = Math.max(r[1], d);
        }
        for (const [z, [near, far]] of rings) {
          if (z < 9 || far > 12) continue;
          const [x, y] = tileOf(view.p, z);
          for (let v = Math.floor(y - far); v <= y + far; v++) for (let u = Math.floor(x - far); u <= x + far; u++) {
            const d = Math.hypot(u + 0.5 - x, v + 0.5 - y), turn = Math.abs((((Math.atan2(u + 0.5 - x, y - v - 0.5) / RAD - view.f) % 360) + 540) % 360 - 180);
            if (d >= near - 0.3 && d <= far && !have.has(`${z}/${u}/${v}`)) list.push([turn, id, z, u, v]);
          }
        }
      }
      // What is just out of view first.
      list.sort((a, b) => a[0] - b[0]);
      const queue = list.slice(0, 420);
      const worker = async () => {
        for (let t; !stop.signal.aborted && (t = queue.shift());) {
          const [, id, z, x, y] = t;
          const all = id === 'aerial' ? await warmUrls(z, x, y, true) : [urls.elevation.replace('{z}', z).replace('{x}', x).replace('{y}', y)];
          await Promise.all(all.map((u) => fetch(u, { priority: 'low', signal: stop.signal }).then((r) => r.arrayBuffer()).catch(() => {})));
        }
      };
      await Promise.all(Array.from({ length: 6 }, worker));
    },
  };
  function tileOf([lon, lat], z) { const n = 2 ** z; return [((lon + 180) / 360) * n, ((1 - Math.asinh(Math.tan(lat * RAD)) / Math.PI) / 2) * n]; }

  // ---- Turning the head: the view follows the finger, and glides on after it ----
  let drag = null, glide = 0;
  const fingers = new Map(), surface = map.getCanvasContainer(), perPixel = () => fov / box.clientHeight;
  surface.addEventListener('pointerdown', (e) => {
    if (!alive) return;
    cancelAnimationFrame(glide);
    fingers.set(e.pointerId, [e.clientX, e.clientY]); surface.setPointerCapture(e.pointerId);
    drag = { t: e.timeStamp, vx: 0, vy: 0, apart: gap() };
    box.classList.add('dragging');
  });
  const gap = () => { const [a, b] = [...fingers.values()]; return b ? Math.hypot(a[0] - b[0], a[1] - b[1]) : 0; };
  surface.addEventListener('pointermove', (e) => {
    const was = fingers.get(e.pointerId); if (!was || !drag) return;
    fingers.set(e.pointerId, [e.clientX, e.clientY]);
    if (fingers.size > 1) { const g = gap(); if (drag.apart && g) deck.zoom(drag.apart / g); drag.apart = g; return; }
    const k = perPixel(), dx = -(e.clientX - was[0]) * k, dy = (e.clientY - was[1]) * k, dt = Math.max(1, e.timeStamp - drag.t);
    drag.vx = drag.vx * 0.6 + (dx / dt) * 0.4; drag.vy = drag.vy * 0.6 + (dy / dt) * 0.4; drag.t = e.timeStamp;
    deck.turn(dx, dy);
  });
  const lift = (e) => {
    if (!fingers.delete(e.pointerId) || fingers.size || !drag) return;
    let { vx, vy } = drag, last = performance.now();
    const still = e.timeStamp - drag.t > 80;
    drag = null; box.classList.remove('dragging');
    if (still || reducedMotion) return;
    const go = (now) => { const dt = Math.min(40, now - last); last = now; deck.turn(vx * dt, vy * dt); const f = Math.exp(-dt / 240); vx *= f; vy *= f; if (Math.hypot(vx, vy) > 0.002 && alive) glide = requestAnimationFrame(go); };
    glide = requestAnimationFrame(go);
  };
  surface.addEventListener('pointerup', lift); surface.addEventListener('pointercancel', lift);
  surface.addEventListener('wheel', (e) => { if (alive) { e.preventDefault(); deck.zoom(Math.exp(clamp(e.deltaY, -60, 60) * 0.003)); } }, { passive: false });
  addEventListener('resize', () => { fov = Math.min(fov, wide()); later(); });
  return deck.stand(first);
}
