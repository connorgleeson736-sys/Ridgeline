// Beat the Track (/play/beat-the-track/, a prototype): draw a way between two huts and race
// a tramper on the marked track. How fast each kind of ground goes is in walk.js.
import { el, distance } from '../map/ui.js';
import { clamp } from '../core/light.js';
import { length, pointAlong } from '../core/geo.js';
import { GROUND, TRACK, fastest, footing, reached, walk } from './walk.js';
import { $, begin, button, collection, drawing, empty, frame, lineOf, loadCover, loadGround, makeMap, movable, note, reducedMotion, row, show, spot, stars } from './stage.js';

const A = { name: 'Angelus Hut', p: [172.74869, -41.88825] }, B = { name: 'Hopeless Hut', p: [172.75649, -41.93039] };
const MIDDLE = [172.7526, -41.9093], REACH = 5500;
/** Each ground's colour on the walked line, easy to hard. */
const COLOURS = ['#ffe08a', '#e0762f', '#d1495b', '#f0a83c', '#8fd3ff', '#2f7fd8', '#a3122a', '#5fd07a'];
const hud = $('hud'), tilt = $('tilt');
let map, grid, cover, plan, track, best = null, raf = 0;

const time = (m) => { const n = Math.round(m), h = Math.floor(n / 60); return h ? `${h} h ${String(n % 60).padStart(2, '0')}` : `${n} min`; };
const everything = () => [A.p, B.p, ...track.line];

async function start() {
  [map, grid] = await Promise.all([makeMap(MIDDLE), loadGround(MIDDLE, REACH)]);
  cover = await loadCover(grid);
  const line = fastest(grid, cover, A.p, B.p, { only: TRACK });
  track = { line, walk: walk(grid, cover, line) };
  window.beatTheTrack = { map, grid, cover, track, get best() { return bestWalk(); } }; // for checks by hand
  map.addSource('rivals', { type: 'geojson', data: empty });
  map.addLayer({ id: 'rivals', type: 'line', source: 'rivals', layout: { 'line-cap': 'round', 'line-join': 'round' }, paint: { 'line-color': ['get', 'color'], 'line-width': 4.5 } });
  plan = drawing(map, { start: A.p, end: B.p, inside: grid.inside, handleClass: 'walker', art: 'boot', label: 'Your boots: drag to draw your way', onChange: figure });
  spot(map, 'start', A.name, A.p);
  spot(map, 'hut', B.name, B.p, 'hut');
  intro();
}
/** The fastest way found: over the tops, or the track itself. */
function bestWalk() {
  if (!best) { const line = footing(grid, cover, fastest(grid, cover, A.p, B.p)), w = walk(grid, cover, line); best = w.minutes < track.walk.minutes ? { line, walk: w } : track; }
  return best;
}
function rivals(on, ideal = false) {
  map.getSource('rivals').setData(collection([on && lineOf(track.line, { color: '#ff5a45' }), ideal && lineOf(bestWalk().line, { color: '#38b6ff' })].filter(Boolean)));
}

function intro() {
  show(false,
    el('h1', {}, 'Beat the Track'),
    el('p', {}, `${A.name} to ${B.name}: ${distance(length([A.p, B.p]))} apart, but ${distance(track.walk.length)} by the marked track. Can you find a quicker way?`),
    el('ul', {},
      el('li', {}, 'Tracks are fastest. Open tops are fine; bush and scrub are slow.'),
      el('li', {}, 'Scree is a slog going up and a quick run coming down.'),
      el('li', {}, 'Bluffs and lakes will cost you hours. Zoom in: tight contours are a warning.'),
      el('li', {}, 'You pick the way. Your boots pick the best footing within 100 m of it.')),
    button('Find a way', planning, true));
  frame(map, everything(), 0);
}
let figures, undo, clear;
function planning() {
  cancelAnimationFrame(raf);
  rivals(true);
  figures = el('p', { class: 'muted' });
  undo = button('Undo', plan.undo); clear = button('Clear', plan.clear);
  show(true,
    el('h2', {}, 'Draw your way'),
    el('p', { class: 'hint' }, 'Drag the boot to draw, or tap to add points. The red line is the track. Follow it where it helps, and leave it where it doesn’t.'),
    figures, row(undo, clear, button('Race', race, true)));
  plan.start();
  if (!plan.drawn) { frame(map, everything()); if (innerWidth < 800) note('Drag the boot to draw, or tap the map', 5000); }
}
/** The line's shape, but not its time: that is for the race to tell. */
function figure() {
  const w = walk(grid, cover, plan.full());
  figures.textContent = `${distance(w.length)}, climbing ${Math.round(w.up).toLocaleString('en-NZ')} m. The track: ${distance(track.walk.length)}, climbing ${Math.round(track.walk.up).toLocaleString('en-NZ')} m.`;
  undo.disabled = clear.disabled = !plan.drawn;
}

async function race() {

  const line = footing(grid, cover, plan.full()), mine = walk(grid, cover, line);
  plan.stop(collection([lineOf(line)]));
  $('panel').hidden = true; tilt.hidden = true;
  let skip = false;
  const clock = el('b', {}), you = el('b', {}), rival = el('b', {});
  hud.replaceChildren(el('div', { class: 'race' }, el('p', {}, 'Time walked', clock), el('p', {}, 'You', you), el('p', {}, 'The track', rival)), el('button', { class: 'btn', type: 'button', onclick: () => { skip = true; } }, 'Skip to the end'));
  hud.hidden = false;
  movable(map, false);
  frame(map, [...line, ...track.line], 0);
  map.easeTo({ center: map.getCenter(), zoom: map.getZoom() + 0.15, pitch: 50, bearing: -20, duration: reducedMotion ? 0 : 1200 });
  const racers = [spot(map, 'rival', 'The track', track.line[0], 'boot'), spot(map, 'you', 'You', line[0], 'boot', { above: true })];
  // The race runs until both are in, but never drags on for a very slow line.
  const first = Math.min(mine.minutes, track.walk.minutes), last = Math.min(Math.max(mine.minutes, track.walk.minutes), first * 1.8), seconds = 11 * (last / first);
  let begun = 0, won = false;
  await new Promise((done) => {
    const tick = (now) => {
      begun ||= now + 900;
      const t = clamp((now - begun) / 1000 / seconds, 0, 1) * last;
      for (const [r, l, w, out] of [[racers[0], track.line, track.walk, rival], [racers[1], line, mine, you]]) {
        const d = reached(w, t);
        r.move(pointAlong(l, d)); out.textContent = t >= w.minutes ? `There in ${time(w.minutes)}` : `${distance(w.length - d)} to go`;
      }
      clock.textContent = time(t);
      if (!won && t >= first) { won = true; note(mine.minutes < track.walk.minutes ? 'You’re there first!' : 'The track gets there first'); }
      if (skip || t >= last) { done(); return; }
      raf = requestAnimationFrame(tick);
    };
    raf = requestAnimationFrame(tick);
  });
  racers.forEach((r) => r.remove());
  hud.hidden = true; tilt.hidden = false; movable(map, true);
  result(line, mine);
}
/** The walked line in the colours of its ground. */
function coloured(line, w) {
  const out = [];
  let from = 0;
  for (let i = 1; i < w.steps.length; i++) {
    if (w.steps[i + 1]?.kind === w.steps[i].kind) continue;
    const a = w.steps[from].d, b = w.steps[i].d, pts = [];
    for (let d = a; d < b; d += 30) pts.push(pointAlong(line, d));
    out.push(lineOf([...pts, pointAlong(line, b)], { color: COLOURS[w.steps[i].kind] }));
    from = i;
  }
  return collection(out);
}
function result(line, mine) {
  note('');
  if (mine.minutes < bestWalk().walk.minutes) best = { line, walk: mine };
  const gap = track.walk.minutes - mine.minutes, ideal = bestWalk().walk.minutes, close = mine.minutes <= ideal * 1.06;
  const n = gap > 1 ? (close ? 3 : 2) : gap > -20 ? 1 : 0;
  plan.stop(coloured(line, mine)); rivals(true);
  const title = gap > 1 ? (close ? 'What a line!' : 'You beat the track') : n ? 'So close' : 'The track wins';
  const parts = mine.by.map((m, k) => [k, m]).filter(([, m]) => m >= 1).sort((a, b) => b[1] - a[1]).slice(0, 4);
  const said = el('p', { class: 'muted', hidden: true });
  const ideas = button('Best way', () => { rivals(true, true); said.textContent = best === track ? 'We can’t beat the track either.' : `Our best way, in blue, takes ${time(ideal)}.`; said.hidden = false; ideas.disabled = true; });
  show(false,
    el('h2', {}, title), stars(n),
    el('p', {}, `You took ${time(mine.minutes)}. The track takes ${time(track.walk.minutes)}${Math.abs(gap) >= 1 ? `, ${time(Math.abs(gap))} ${gap > 0 ? 'slower' : 'faster'}` : ''}.`),
    el('table', { class: 'score grounds' }, el('tbody', {}, parts.map(([k, m]) => el('tr', {}, el('td', {}, el('span', { style: `color:${COLOURS[k]};-webkit-text-stroke:1px #0006` }, '● '), `${GROUND[k]}: ${distance(mine.on[k])}`), el('td', {}, time(m)))))),
    said,
    row(button('Change my way', planning, true), ideas),
    el('p', { class: 'muted', style: 'margin:12px 0 0' }, 'A game, not route advice: the times are estimates, and real tops have bluffs, rivers and weather no map shows. Stick to the track out there.'));
  frame(map, [...everything(), ...line]);
}
begin('Beat the Track', start);
