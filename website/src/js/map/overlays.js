// DOC's walk lines (zooms 9–12, before the map's own tracks show) and hunting
// permit areas, fetched per data tile as the app does: nearest the centre
// first, a few at a time, obsolete requests cancelled, a bounded tile cache,
// and the map's sources updated once per batch rather than per tile.
import { syncer, sameProps, sameFeature } from './geojson-sync.js';
import { tilesFor, lonToX, latToY } from '../core/geo.js';
import { large } from '../core/walks.js';
import * as doc from './doc.js';
import { decodePolyline } from '../core/share.js';
import { length } from '../core/geo.js';
import { drawer } from '../core/shared-lines.js';
import { dataUrl } from './data-url.js';

const WALK_ZOOM = 10, WALK_MIN = 9, WALK_TILES = 240;
const HUNT_MIN = 7, HUNT_TILES = 120;
const huntZoom = (zoom) => (zoom < 10.5 ? 8 : zoom < 12.5 ? 11 : 13);
const PARALLEL = 4;

function tileBox(z, x, y) {
  const n = 2 ** z, lon = (v) => (v / n) * 360 - 180, lat = (v) => (Math.atan(Math.sinh(Math.PI * (1 - (2 * v) / n))) * 180) / Math.PI;
  return [lon(x), lat(y + 1), lon(x + 1), lat(y)];
}

class TileSet {
  constructor({ max, load, changed }) { this.max = max; this.load = load; this.changed = changed; this.tiles = new Map(); this.loading = new Map(); this.failed = new Map(); this.wanted = []; }
  /** The tiles to load: the `limit` nearest the centre of those in view, nearest first
   * (the app's overlay priority). Tiles already loaded stay drawn (see current). */
  want(ids, center, limit = Infinity) {
    const key = (t) => t.join('/');
    const cx = lonToX(center[0]), cy = latToY(center[1]);
    this.wanted = ids.map((t) => ({ t, k: key(t), d: Math.hypot((t[1] + 0.5) / 2 ** t[0] - cx, (t[2] + 0.5) / 2 ** t[0] - cy) })).sort((a, b) => a.d - b.d).slice(0, limit);
    const keep = new Set(this.wanted.map((w) => w.k));
    for (const [k, c] of this.loading) if (!keep.has(k)) { c.abort(); this.loading.delete(k); }
    this.pump();
  }
  pump() {
    const now = Date.now();
    for (const w of this.wanted) {
      if (this.loading.size >= PARALLEL) break;
      if (this.tiles.has(w.k) || this.loading.has(w.k) || (this.failed.get(w.k) || 0) > now) continue;
      const c = new AbortController();
      this.loading.set(w.k, c);
      this.load(w.t, c.signal).then((value) => {
        this.tiles.delete(w.k); this.tiles.set(w.k, value);
        while (this.tiles.size > this.max) this.tiles.delete(this.tiles.keys().next().value);
        this.changed();
      }).catch((e) => { if (e?.name !== 'AbortError') this.failed.set(w.k, Date.now() + 15000); }).finally(() => {
        if (this.loading.get(w.k) === c) this.loading.delete(w.k);
        this.pump();
      });
    }
  }
  /** Everything loaded at data zoom z (all of it, up to the cache's size): tiles that
   * leave the wanted set while the map moves are not dropped from the map. */
  current(z) { const out = []; for (const [k, v] of this.tiles) if (z == null || k.startsWith(`${z}/`)) out.push(v); return out; }
  clear() { for (const c of this.loading.values()) c.abort(); this.loading.clear(); this.wanted = []; }
}

/** The area hatched is the polygon; its name sits where it is widest. */
function anchor(geometry) {
  const rings = geometry.type === 'Polygon' ? geometry.coordinates : geometry.type === 'MultiPolygon' ? geometry.coordinates.flat() : [];
  let w = Infinity, s = Infinity, e = -Infinity, n = -Infinity;
  for (const r of rings) for (const [x, y] of r) { w = Math.min(w, x); e = Math.max(e, x); s = Math.min(s, y); n = Math.max(n, y); }
  let best = null, width = 0;
  for (const f of [0.5, 0.35, 0.65, 0.2, 0.8]) {
    const y = s + (n - s) * f, hits = [];
    for (const r of rings) for (let i = 1; i < r.length; i++) { const a = r[i - 1], b = r[i]; if ((a[1] > y) !== (b[1] > y)) hits.push(a[0] + ((b[0] - a[0]) * (y - a[1])) / (b[1] - a[1])); }
    hits.sort((a, b) => a - b);
    for (let i = 0; i + 1 < hits.length; i += 2) if (hits[i + 1] - hits[i] > width) { width = hits[i + 1] - hits[i]; best = [(hits[i] + hits[i + 1]) / 2, y]; }
  }
  return best;
}

// ---- DOC's walk lines ----
// DOC's line service has dropped some walks' lines (the Kepler and Routeburn tracks
// among them); their shorter section walks remain, so a tap on the Great Walk found
// only a section. The lines shipped with the site (build.mjs) fill in any walk the
// live answer for a tile lacks.
let shipped = null;
const shippedLines = () => shipped || (shipped = fetch(dataUrl('/data/walk-lines.json')).then((r) => (r.ok ? r.json() : {})).catch(() => { shipped = null; return {}; }));
const decoded = new Map();
async function walkLinesIn(box, signal) {
  const [live, all] = await Promise.all([doc.linesNear(box, signal).catch((e) => { if (e.name === 'AbortError') throw e; return null; }), shippedLines()]);
  const out = live ? [...live] : [];
  const have = new Set(out.map((l) => l.guid));
  for (const [guid, entry] of Object.entries(all)) {
    const b = entry[0];
    if (have.has(guid) || b[0] > box[2] || b[2] < box[0] || b[1] > box[3] || b[3] < box[1]) continue;
    if (!decoded.has(guid)) {
      const paths = entry.slice(1).map((p) => { try { return decodePolyline(p); } catch { return []; } }).filter((p) => p.length >= 2);
      decoded.set(guid, { guid, meters: paths.reduce((s, p) => s + length(p), 0), paths });
    }
    const l = decoded.get(guid);
    if (l.paths.length) out.push(l);
  }
  // Neither DOC nor the shipped lines: let the tile try again later.
  if (!live && !out.length) throw new Error('DOC lines unavailable');
  return out;
}

// Label anchors per hunting area geometry (worked out once, not on every update).
const anchors = new WeakMap();
const anchorOf = (geometry) => {
  if (!anchors.has(geometry)) anchors.set(geometry, anchor(geometry));
  return anchors.get(geometry);
};

export function attach(map, settings) {
  let infos = {};
  const syncWalks = syncer(map, 'doc-walks', (a, b) => a.geometry.coordinates === b.geometry.coordinates && sameProps(a.properties, b.properties));
  // What is drawn of them: a path several walks share once, so its dashes stay dashes.
  const syncDrawn = syncer(map, 'doc-walks-drawn', (a, b) => a.geometry.coordinates === b.geometry.coordinates), draw = drawer();
  const syncHunting = syncer(map, 'hunting', sameFeature);
  let walkDirty = false, huntDirty = false, frame = 0, huntZ = 8, lastHuntZ = null, shownHuntZ = 8;
  const flush = () => {
    frame = 0;
    if (walkDirty) {
      walkDirty = false;
      const seen = new Set(), features = [], shown = [];
      for (const lines of walkSet.current()) for (const l of lines) {
        if (seen.has(l.guid)) continue;
        seen.add(l.guid); shown.push(l);
        const info = infos[l.guid];
        features.push({ type: 'Feature', id: l.guid, properties: { guid: l.guid, name: info?.name || '', large: !!(info && large(info)) }, geometry: { type: 'MultiLineString', coordinates: l.paths } });
      }
      syncWalks(features);
      syncDrawn([...draw(shown)].filter(([, paths]) => paths.length).map(([guid, paths]) => ({ type: 'Feature', id: guid, properties: {}, geometry: { type: 'MultiLineString', coordinates: paths } })));
    }
    if (huntDirty) {
      huntDirty = false;
      const seen = new Set(), features = [];
      // The areas at the current data zoom; until its first tile arrives, those already drawn.
      let lists = huntSet.current(huntZ);
      if (lists.length) shownHuntZ = huntZ; else lists = huntSet.current(shownHuntZ);
      for (const list of lists) for (const f of list) {
        const id = f.properties.OBJECTID;
        if (seen.has(id)) continue;
        seen.add(id);
        const props = { id, name: f.properties.HuntBlockName || '', permit: f.properties.PermitArea || '', type: f.properties.BlockType || '', page: f.properties.HuntingWebPage || '', ha: f.properties.Ha || 0 };
        features.push({ type: 'Feature', id, properties: props, geometry: f.geometry });
        const a = props.name && anchorOf(f.geometry);
        if (a) features.push({ type: 'Feature', id: `${id}:name`, properties: props, geometry: { type: 'Point', coordinates: a } });
      }
      syncHunting(features);
    }
  };
  const schedule = () => { if (!frame) frame = requestAnimationFrame(flush); };
  const walkSet = new TileSet({ max: WALK_TILES, load: ([z, x, y], signal) => walkLinesIn(tileBox(z, x, y), signal), changed: () => { walkDirty = true; schedule(); } });
  const huntSet = new TileSet({ max: HUNT_TILES, load: ([z, x, y], signal) => doc.huntingIn(tileBox(z, x, y), (tileBox(z, x, y)[2] - tileBox(z, x, y)[0]) / 1024, signal), changed: () => { huntDirty = true; schedule(); } });

  doc.walks().then((w) => { infos = w; walkDirty = true; schedule(); }).catch(() => {});

  function view() {
    const b = map.getBounds(), zoom = map.getZoom(), c = map.getCenter();
    // Pitched views reach the horizon: only what is reasonably near.
    const span = Math.max(b.getEast() - b.getWest(), b.getNorth() - b.getSouth());
    const clamp = (box, max) => { const w = Math.min(max, box[2] - box[0]) / 2, h = Math.min(max, box[3] - box[1]) / 2; return [Math.max(box[0], c.lng - w), Math.max(box[1], c.lat - h), Math.min(box[2], c.lng + w), Math.min(box[3], c.lat + h)]; };
    return { box: clamp([b.getWest(), b.getSouth(), b.getEast(), b.getNorth()], span), zoom, center: [c.lng, c.lat] };
  }
  function update() {
    const s = settings(), v = view();
    if ((s.tracks || s.base === 'topo') && v.zoom >= WALK_MIN - 0.5) walkSet.want(tilesFor(clampTo(v.box, v.center, 4), WALK_ZOOM), v.center, 80); else walkSet.want([], v.center);
    if (s.hunting && v.zoom >= HUNT_MIN) { huntZ = huntZoom(v.zoom); huntSet.want(tilesFor(clampTo(v.box, v.center, 8 / 2 ** (huntZ - 8)), huntZ), v.center, 64); if (huntZ !== lastHuntZ) { lastHuntZ = huntZ; huntDirty = true; schedule(); } } else huntSet.want([], v.center);
  }
  const clampTo = (box, c, deg) => [Math.max(box[0], c[0] - deg), Math.max(box[1], c[1] - deg), Math.min(box[2], c[0] + deg), Math.min(box[3], c[1] + deg)];
  let timer = 0;
  const later = () => { clearTimeout(timer); timer = setTimeout(() => { timer = 0; update(); }, 120); };
  map.on('moveend', later);
  // While moving: at most every 120 ms.
  map.on('move', () => { if (!timer) later(); });
  // Zoom-12 tiles carry DOC's lines and the map's own (style.js): once the map's are in,
  // DOC's leave them, until the view is too far out to have any.
  let until = 13;
  const handOver = (z) => { if (z === until) return; until = z; for (const id of ['doc-walks-halo', 'doc-walks-line']) if (map.getLayer(id)) map.setFilter(id, ['<', ['zoom'], z]); };
  const close = () => map.getZoom() >= 12 || (map.getZoom() >= 11 && map.getPitch() >= 40);
  map.on('idle', () => { if (close()) handOver(12); });
  map.on('move', () => { if (!close()) handOver(13); });
  update();
  return {
    refresh: () => { walkDirty = true; huntDirty = true; schedule(); update(); },
    infos: () => infos,
    walkLines: () => walkSet.current().flat(),
    huntingAt(lngLat) {
      const hits = map.queryRenderedFeatures(map.project(lngLat), { layers: ['hunting-fill'] });
      const seen = new Set();
      return hits.map((f) => f.properties).filter((p) => !seen.has(p.id) && seen.add(p.id)).sort((a, b) => a.ha - b.ha);
    },
  };
}
