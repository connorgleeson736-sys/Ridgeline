// The few small things every game uses, apart from the map (stage.js), so that a page can
// start before the map's code has loaded.
export const $ = (id) => document.getElementById(id);
export const reducedMotion = matchMedia('(prefers-reduced-motion: reduce)').matches;
export const wait = (ms) => new Promise((r) => setTimeout(r, ms));
export const percent = (v) => `${Math.round(v * 100)}%`;
export const empty = { type: 'FeatureCollection', features: [] };
export const lineOf = (coordinates, properties = {}) => ({ type: 'Feature', properties, geometry: { type: 'LineString', coordinates } });
export const collection = (features) => ({ type: 'FeatureCollection', features });
