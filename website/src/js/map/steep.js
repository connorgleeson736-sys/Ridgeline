// The opened track or route coloured by how steep it is (core/steepness.js), on the map and
// its elevation chart: off until switched on under the chart, then kept for the next one.
import { grades, runs, pieces, colour, levelColour, STOPS, FULL } from '../core/steepness.js';
import { el, store } from './ui.js';

const KEY = 'steepness';
let on = store.get(KEY, false) === true;

/** The map's side: `set` gives the line its samples (none: no line), `span` the part of it brought out. */
export function attach(map) {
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

/** The switch under a chart, and the key beside it while on. `load(points, samples)` once the heights are in. */
export function steepSwitch(ctx, chart) {
  let list = null;
  const key = el('span', { class: 'steep-key' }, '0%', el('i', { style: `background:linear-gradient(90deg,${STOPS.map(([g]) => colour(g)).join(',')})` }), `${FULL}%+`);
  const show = () => { chart.steep = on && list ? list : null; chart.draw(); key.hidden = !on; };
  const input = el('input', { type: 'checkbox', role: 'switch', checked: on, onchange: () => { on = input.checked; store.set(KEY, on); show(); ctx.steep.draw(); } });
  const node = el('div', { class: 'steep-row' }, el('label', { class: 'switch' }, input, el('i', { 'aria-hidden': 'true' }), 'Colour by steepness'), key);
  node.load = (points, samples) => { list = points ? grades(samples) : null; ctx.steep.set(points, samples); show(); };
  show();
  return node;
}
