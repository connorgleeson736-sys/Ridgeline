// Incremental updates for the map's own GeoJSON sources (map/overlays.js).
/**
 * Keeps a GeoJSON source equal to `features` (each with an `id`) by sending only
 * what changed (updateData): MapLibre then re-tiles just those features instead of
 * every line on each tile's arrival. A new source object (a style reload) or the
 * first call gets the whole collection.
 */
export function syncer(map, sourceId, same) {
  let source = null, sent = new Map();
  return (features) => {
    const now = map.getSource(sourceId);
    if (!now) return;
    const next = new Map(features.map((f) => [f.id, f]));
    if (now !== source || !now.updateData) {
      source = now;
      sent = next;
      now.setData({ type: 'FeatureCollection', features });
      return;
    }
    const remove = [], add = [];
    for (const id of sent.keys()) if (!next.has(id)) remove.push(id);
    for (const [id, f] of next) {
      const old = sent.get(id);
      if (!old) add.push(f);
      else if (!same(old, f)) { remove.push(id); add.push(f); }
    }
    sent = next;
    if (remove.length || add.length) now.updateData({ remove, add });
  };
}
export const sameProps = (a, b) => {
  const ka = Object.keys(a);
  return ka.length === Object.keys(b).length && ka.every((k) => a[k] === b[k]);
};
export const sameFeature = (a, b) => sameProps(a.properties, b.properties) && (a.geometry === b.geometry
  || (a.geometry.type === 'Point' && b.geometry.type === 'Point' && a.geometry.coordinates[0] === b.geometry.coordinates[0] && a.geometry.coordinates[1] === b.geometry.coordinates[1]));
