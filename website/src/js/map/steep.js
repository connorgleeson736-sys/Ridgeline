// The opened track or route coloured by how steep it is (core/steepness.js), on the map and
// its elevation chart: off until switched on under the chart, then kept for the next one.
import { runs, pieces, shares, COLOURS, NAMES, FROM } from '../core/steepness.js';
import { el, store } from './ui.js';

const KEY = 'steepness';
let on = store.get(KEY, false) === true;

/** The map's side: `set` gives the line its samples (none: no line), `span` the part of it brought out. */
export function attach(map) {
  let line = null, list = [], span = null;
  const draw = () => {
    const features = !on || !line ? [] : [...(span ? pieces(line, list).map((p) => ({ ...p, dim: true })) : []), ...pieces(line, list, span)]
      .map(({ k, line: coordinates, dim = false }) => ({ type: 'Feature', properties: { k, dim }, geometry: { type: 'LineString', coordinates } }));
    map.getSource('steepness')?.setData({ type: 'FeatureCollection', features });
  };
  return {
    set(points, samples) { const had = line; line = points || null; list = points ? runs(samples) : []; span = null; if (line || had) draw(); },
    span(s) { if (!line || (!s && !span)) return; span = s; draw(); },
    /** The line now coloured is these points. */
    is: (points) => !!line && line.length === points.length && line.every((p, i) => p[0] === points[i][0] && p[1] === points[i][1]),
    draw,
  };
}

/** The switch under a chart, and the key beside it while on. `load(points, samples)` once the heights are in. */
export function steepSwitch(ctx, chart) {
  let list = null;
  const key = el('span', { class: 'steep-key' });
  const show = () => {
    chart.steep = on && list ? list : null; chart.draw();
    const m = list && shares(list), total = m ? m[0] + m[1] + m[2] : 0;
    key.hidden = !on;
    key.replaceChildren(...NAMES.map((name, k) => el('span', { title: `${k < 2 ? `${FROM[k]} to ${FROM[k + 1]}%` : `${FROM[k]}% and over`}${total ? `, ${Math.round((m[k] / total) * 100)}% of the way` : ''}` }, el('i', { style: `background:${COLOURS[k]}` }), name)));
  };
  const input = el('input', { type: 'checkbox', role: 'switch', checked: on, onchange: () => { on = input.checked; store.set(KEY, on); show(); ctx.steep.draw(); } });
  const node = el('div', { class: 'steep-row' }, el('label', { class: 'switch' }, input, el('i', { 'aria-hidden': 'true' }), 'Colour by steepness'), key);
  node.load = (points, samples) => { list = points ? runs(samples) : null; ctx.steep.set(points, samples); show(); };
  show();
  return node;
}
