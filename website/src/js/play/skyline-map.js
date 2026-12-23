// Name that Skyline's guess map: New Zealand on LINZ's topographic map, one pin, and
// afterwards the lines from guesses to places.
import { Map as MapLibre, Marker, AttributionControl } from '/vendor/maplibre-gl-6.16.0-p2/maplibre-gl.mjs';
import { urls, LINZ_ATTRIBUTION } from '../map/style.js';
import { el } from '../map/ui.js';
import { collection, empty, lineOf, reducedMotion } from './stage.js';
import { RING } from './skyline-rules.js';

const NZ = [[166.2, -47.4], [178.8, -34.2]];
export function guessMap(container, onPin) {
  const map = new MapLibre({
    container, bounds: NZ, fitBoundsOptions: { padding: 8 }, minZoom: 3, maxZoom: 13, maxBounds: [[150, -56], [195, -26]], renderWorldCopies: false,
    dragRotate: false, pitchWithRotate: false, touchPitch: false, attributionControl: false, fadeDuration: 0,
    style: {
      version: 8,
      sources: {
        topo: { type: 'raster', tiles: [urls.topo], tileSize: devicePixelRatio >= 1.75 ? 160 : 256, maxzoom: 14, attribution: LINZ_ATTRIBUTION },
        ring: { type: 'geojson', data: empty }, lines: { type: 'geojson', data: empty },
      },
      layers: [
        { id: 'sea', type: 'background', paint: { 'background-color': '#bfe0ee' } },
        { id: 'topo', type: 'raster', source: 'topo', paint: { 'raster-fade-duration': 120 } },
        { id: 'ring', type: 'fill', source: 'ring', paint: { 'fill-color': '#e03e2d', 'fill-opacity': 0.14 } },
        { id: 'ring-line', type: 'line', source: 'ring', paint: { 'line-color': '#e03e2d', 'line-width': 2 } },
        { id: 'lines', type: 'line', source: 'lines', layout: { 'line-cap': 'round' }, paint: { 'line-color': '#14171b', 'line-width': 2.5, 'line-dasharray': [0.2, 2] } },
      ],
    },
  });
  map.touchZoomRotate.disableRotation(); map.keyboard.disableRotation();
  map.addControl(new AttributionControl({ compact: true }), 'bottom-left');
  const fold = () => container.querySelector('.maplibregl-ctrl-attrib')?.classList.remove('maplibregl-compact-show');
  fold(); map.once('style.load', fold); map.once('load', fold);
  const loaded = new Promise((r) => { map.once('style.load', r); });
  const set = (id, data) => loaded.then(() => map.getSource(id).setData(data));
  const mark = (kind, p, text = '') => new Marker({ element: el('div', { class: `pin ${kind}` }, el('i', {}, text)), anchor: kind === 'mine' ? 'bottom' : 'center' }).setLngLat(p).addTo(map);
  let pin = null, open = true, marks = [];
  map.on('click', (e) => {
    if (!open) return;
    const p = [e.lngLat.lng, e.lngLat.lat];
    if (pin) pin.setLngLat(p); else pin = mark('mine', p);
    onPin(p);
  });
  const fit = (points, padding, ms = 900) => {
    const x = points.map((p) => p[0]), y = points.map((p) => p[1]);
    map.resize();
    map.fitBounds([[Math.min(...x), Math.min(...y)], [Math.max(...x), Math.max(...y)]], { padding, maxZoom: 9.5, duration: reducedMotion ? 0 : ms });
  };
  const circle = (c) => ({ type: 'Feature', properties: {}, geometry: { type: 'Polygon', coordinates: [Array.from({ length: 73 }, (_, i) => { const a = (i / 36) * Math.PI, m = RING / 111_320; return [c[0] + (Math.sin(a) * m) / Math.cos((c[1] * Math.PI) / 180), c[1] + Math.cos(a) * m]; })] } });
  return {
    map,
    get pin() { return pin ? pin.getLngLat().toArray() : null; },
    /** Ready for a guess: nothing on it, all of New Zealand in view. */
    fresh() { pin?.remove(); pin = null; marks.forEach((m) => m.remove()); marks = []; open = true; set('ring', empty); set('lines', empty); map.resize(); map.fitBounds(NZ, { padding: 8, duration: 0 }); },
    ring(c) { set('ring', collection([circle(c)])); fit(circle(c).geometry.coordinates[0], 16, 700); },
    /** Guesses and places: [{ guess, p, n }], each pair joined. */
    answers(list, padding) {
      open = false; pin?.remove(); pin = null; marks.forEach((m) => m.remove());
      marks = list.flatMap(({ guess, p, n }) => [mark('mine', guess), mark('real', p, n || '')]);
      set('ring', empty); set('lines', collection(list.map(({ guess, p }) => lineOf([guess, p]))));
      fit(list.flatMap(({ guess, p }) => [guess, p]), padding);
    },
  };
}
