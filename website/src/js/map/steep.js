// The opened track or route coloured by how steep it is (core/steepness.js), on the map and
// its elevation chart: off until "Track gradient" is ticked in Map layers, then kept.
// The key to its colours is on the map, across from the scale bar.
import { grades, runs, pieces, colour, levelColour, STOPS, FULL } from '../core/steepness.js';
import { el, store } from './ui.js';

const KEY = 'steepness';
let on = store.get(KEY, false) === true;

const colourBar = () => el('i', { 'aria-hidden': 'true', style: `background:linear-gradient(90deg,${STOPS.map(([g]) => colour(g)).join(',')})` });
/** The colours' key, shown on the map while they are. */
export const steepKey = () => el('div', { class: 'steep-key', role: 'img', 'aria-label': `Gradient: green is flat, red is ${FULL}% or steeper`, hidden: true }, '0%', colourBar(), `${FULL}%+`);

/** The map's side: `set` gives the line its samples (none: no line), `span` the part of it brought out. */
export function attach(map, key) {
  let line = null, list = [], span = null;
  const feature = (properties, coordinates) => ({ type: 'Feature', properties, geometry: { type: 'LineString', coordinates } });
  /** The edge under the colours, in one piece for each stretch with heights (many short ones would show their ends). */
  const edges = (dim, part) => {
    const whole = [];
    for (const r of list) { const p = whole[whole.length - 1]; if (p && p.to === r.from) p.to = r.to; else whole.push({ from: r.from, to: r.to }); }
    return pieces(line, whole, part).map((p) => feature({ edge: true, dim }, p.line));
  };
  const colours = (dim, part) => pieces(line, list, part).map((p) => feature({ edge: false, dim, c: levelColour(p.k) }, p.line));
  const draw = () => {
    const features = !on || !line ? [] : span ? [...edges(true, null), ...colours(true, null), ...edges(false, span), ...colours(false, span)] : [...edges(false, null), ...colours(false, null)];
    key.hidden = !features.length;
    map.getSource('steepness')?.setData({ type: 'FeatureCollection', features });
  };
  return {
    set(points, samples) { const had = line; line = points || null; list = points ? runs(grades(samples)) : []; span = null; if (line || had) draw(); },
    span(s) { if (!line || (!s && !span)) return; span = s; draw(); },
    /** The line now coloured is these points. */
    is: (points) => !!line && line.length === points.length && line.every((p, i) => p[0] === points[i][0] && p[1] === points[i][1]),
    draw,
  };
}

const charts = new Set();
/** A chart's side. `load(points, samples)` once the heights are in. */
export function steepChart(ctx, chart) {
  let list = null;
  const show = () => { chart.steep = on && list ? list : null; chart.draw(); };
  const entry = { chart, show };
  for (const c of charts) if (!c.chart.canvas.isConnected) charts.delete(c);
  charts.add(entry);
  return { load(points, samples) { list = points ? grades(samples) : null; charts.add(entry); ctx.steep.set(points, samples); show(); } };
}

/** Its row in Map layers. */
export function steepToggle(ctx) {
  const input = el('input', { type: 'checkbox', checked: on, onchange: () => { on = input.checked; store.set(KEY, on); for (const c of charts) c.show(); ctx.steep.draw(); } });
  const bar = colourBar(); bar.className = 'key-steep';
  return el('label', { class: 'check' }, el('span', {}, bar, 'Track gradient'), input);
}
