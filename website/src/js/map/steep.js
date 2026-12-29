// The opened track or route coloured by how steep it is (core/steepness.js), on the map and
// its elevation chart: off until "Gradient" on the chart is pressed, then kept for the next one.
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

/** The top corner of the chart its line leaves freer: true for the left. */
const leftFreer = (samples) => {
  const total = samples[samples.length - 1]?.d || 0;
  const top = (a, b) => samples.reduce((m, s) => (s.h != null && s.d >= a * total && s.d <= b * total ? Math.max(m, s.h) : m), -Infinity);
  return top(0, 0.3) < top(0.7, 1);
};
/** The button inside a chart, in its freer top corner. `load(points, samples)` once the heights are in. */
export function steepSwitch(ctx, chart) {
  let list = null;
  const show = () => { chart.steep = on && list ? list : null; chart.draw(); node.setAttribute('aria-pressed', String(on)); };
  const node = el('button', { class: 'steep-button', type: 'button', title: 'Colour by gradient', onclick: () => { on = !on; store.set(KEY, on); show(); ctx.steep.draw(); } }, colourBar(), 'Gradient');
  node.load = (points, samples) => { list = points ? grades(samples) : null; if (points) node.classList.toggle('left', leftFreer(samples)); ctx.steep.set(points, samples); show(); };
  // The chart's notes at the cursor keep below it.
  chart.noteTop = 28;
  show();
  return node;
}
