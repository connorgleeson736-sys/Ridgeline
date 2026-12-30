// Lost Tramper (/play/lost-tramper/, a prototype): work out where someone is from what they
// can see, and send the helicopter. The clues are in callout.js, made afresh each time.
import { el } from '../map/ui.js';
import { clamp, smooth, lerp } from '../core/light.js';
import { meters } from '../core/geo.js';
import { look } from './sight.js';
import { GROUND, TRACK, BLUFF, coverAt } from './walk.js';
import { RULES, callout, cellAt, compass, fall, heard, pointOf, score, summit } from './callout.js';
import { begin, button, collection, empty, frame, gently, loadCover, loadGround, makeMap, note, reducedMotion, row, show, spot, stars, wash } from './stage.js';

const MIDDLE = [172.757, -41.885], REACH = 5200, BASE = [172.8, -41.845];
const LANDMARKS = [
  { name: 'Angelus Hut', p: [172.74869, -41.88825], art: 'hut', up: true, hut: true },
  { name: 'Speargrass Hut', p: [172.75183, -41.85223], art: 'hut', hut: true },
  { name: 'Angelus Peak', p: [172.74384, -41.90759], art: 'peak' },
  { name: 'Mount Cedric', p: [172.71057, -41.89554], art: 'peak', up: true },
  { name: 'Julius Peak', p: [172.77525, -41.86393], art: 'peak' },
  { name: 'Flagtop', p: [172.78591, -41.85225], art: 'peak', up: true },
  { name: 'Hinapouri Tarn', p: [172.74242, -41.89623], art: 'lake' },
];
let map, grid, cover, seen, job = null, mode = 'intro', given = 0, misses = [], ring = null, placed = [];
const corners = () => [grid.point(30, 30), grid.point(grid.w - 30, grid.h - 30)];

async function start() {
  [map, grid] = await Promise.all([makeMap(MIDDLE), loadGround(MIDDLE, REACH, 12)]);
  cover = await loadCover(grid);
  // A peak is the top of its ground: the names' points can sit just off it.
  const marks = LANDMARKS.map((l) => (l.art === 'peak' ? { ...l, p: summit(grid, l.p) } : l));
  // What can be seen from where: the same both ways, so looked at from each landmark.
  seen = await gently(look(grid, marks, { eye: 4, hug: 2, range: 15_000 }));
  window.lostTramper = { map, get job() { return job; } }; // for checks by hand
  map.addSource('rings', { type: 'geojson', data: empty });
  map.addLayer({ id: 'rings-fill', type: 'fill', source: 'rings', paint: { 'fill-color': ['get', 'color'], 'fill-opacity': 0.22 } });
  map.addLayer({ id: 'rings', type: 'line', source: 'rings', paint: { 'line-color': ['get', 'color'], 'line-width': 3 } });
  for (const l of LANDMARKS) spot(map, l.art, l.name, l.p, l.art, { above: l.up });
  map.on('click', (e) => { if (mode === 'search') aim([e.lngLat.lng, e.lngLat.lat]); });
  intro();
}
const circle = (p, color) => ({ type: 'Feature', properties: { color }, geometry: { type: 'Polygon', coordinates: [Array.from({ length: 65 }, (_, i) => { const a = (i / 64) * Math.PI * 2, m = RULES.ring / 111_320; return [p[0] + (Math.sin(a) * m) / Math.cos((p[1] * Math.PI) / 180), p[1] + Math.cos(a) * m]; })] } });
const rings = (extra = []) => map.getSource('rings').setData(collection([...misses.map((m) => circle(m.p, '#e02819')), ...(ring ? [circle(ring, '#ffc94a')] : []), ...extra]));

function intro() {
  show(false,
    el('h1', {}, 'Lost Tramper'),
    el('p', {}, 'The radio crackles. Someone is lost near Lake Angelus, and all they can tell you is what’s around them.'),
    el('ul', {},
      el('li', {}, 'Match their clues to the map: height, slope, bush, and what they can see.'),
      el('li', {}, 'Tap the map to check a spot, then send the helicopter.'),
      el('li', {}, `You have fuel for ${RULES.searches} searches. After a miss, they’ll tell you what they heard.`)),
    button('Answer the radio', fresh, true));
  frame(map, corners(), 0);
}
function fresh() {
  show(true, el('p', { class: 'muted' }, 'Listening…'));
  placed.forEach((s) => s.remove()); placed = [];
  if (map.getLayer('possible')) map.setPaintProperty('possible', 'raster-opacity', 0);
  misses = []; ring = null; given = RULES.given; rings();
  setTimeout(() => {
    job = callout(grid, cover, LANDMARKS, seen, Math.floor(Math.random() * 2 ** 31));
    mode = 'search'; search(); frame(map, corners());
  }, 30);
}
let checked, send;
function search() {
  checked = el('p', { class: 'muted' }); send = button('Send the helicopter', fly, true);
  const more = button(`Another clue (−${RULES.extra})`, () => { given++; search(); });
  more.disabled = given >= job.clues.length;
  show(false,
    el('h2', {}, `“${misses.length ? 'Still here!' : 'Hello? Anyone?'}”`),
    el('ul', { class: 'clues' }, job.clues.slice(0, given).map((c) => el('li', {}, c.text)), misses.map((m, i) => el('li', { class: 'radio' }, `Search ${i + 1}: “${m.text}”`))),
    checked, row(more, send),
    el('p', { class: 'muted', style: 'margin:10px 0 0' }, `Searches left: ${RULES.searches - misses.length}`));
  aim(ring);
}
/** The ring where the player would search, and what the ground is like there. */
function aim(p) {
  if (p && !grid.inside(p)) { note('They can’t be that far away'); return; }
  ring = p; rings(); send.disabled = !p;
  if (!p) { checked.textContent = 'Tap the map to check a spot.'; return; }
  const f = fall(grid, cellAt(grid, p)), kind = coverAt(grid, cover, p);
  checked.textContent = `Here: ${Math.round(grid.height(p)).toLocaleString('en-NZ')} m, ${GROUND[kind].toLowerCase()}, ${f.slope > 0.12 ? `dropping to the ${compass(f.bearing)}` : 'fairly flat'}.`;
}
async function fly() {
  if (mode !== 'search' || !ring) return;
  mode = 'fly';
  const to = ring, from = misses.at(-1)?.p || BASE, chopper = spot(map, 'chopper', '', from, 'chopper');
  send.disabled = true; note('On its way…', 0);
  await new Promise((done) => {
    let begun = 0;
    const tick = (now) => {
      begun ||= now;
      const t = clamp((now - begun) / (reducedMotion ? 1 : 1900), 0, 1), k = smooth(t);
      chopper.move([lerp(from[0], to[0], k), lerp(from[1], to[1], k)]);
      if (t < 1) requestAnimationFrame(tick); else done();
    };
    requestAnimationFrame(tick);
  });
  note('');
  chopper.remove();
  if (meters(to, job.p) <= RULES.ring) { result(true); return; }
  misses.push({ p: to, ...heard(job.p, to) }); ring = null;
  if (misses.length >= RULES.searches) { result(false); return; }
  mode = 'search'; note('No sign of them there'); search();
}
function result(found) {
  mode = 'result';
  const extra = given - RULES.given, points = score(extra, misses.length, found), n = points >= 900 ? 3 : points >= 600 ? 2 : points ? 1 : 0;
  const all = [...job.clues.slice(0, given)], fits = (i) => all.every((c) => c.test(i)) && misses.every((m) => m.test(pointOf(grid, i)));
  wash(map, 'possible', grid, fits, [255, 201, 74], 'rings-fill');
  map.setPaintProperty('possible', 'raster-opacity', 0.55);
  placed = [spot(map, found ? 'found' : 'lost', found ? 'Found!' : 'They were here', job.p, 'person')];
  rings([circle(job.p, '#2c7d46')]);
  const kind = cover[job.cell], ground = GROUND[kind === TRACK || kind === BLUFF ? 0 : kind].toLowerCase();
  show(false,
    el('h2', {}, found ? ['', 'Found, just in time', 'Good work', 'Straight to them!'][n] : 'Out of fuel'),
    stars(n),
    el('p', {}, found ? `They were at ${Math.round(grid.heights[job.cell]).toLocaleString('en-NZ')} m on ${ground === 'bush' ? 'a bushy slope' : ground}, cold but fine.` : 'A ground crew walked in and found them at last. The clues did fit, though: have a look.'),
    el('table', { class: 'score' }, el('tbody', {},
      el('tr', {}, el('td', {}, `Searches that missed: ${misses.length}`), el('td', {}, misses.length ? `−${misses.length * RULES.miss}` : '0')),
      el('tr', {}, el('td', {}, `Extra clues: ${extra}`), el('td', {}, extra ? `−${extra * RULES.extra}` : '0')),
      el('tr', {}, el('td', {}, 'Score'), el('td', {}, `${points.toLocaleString('en-NZ')} / 1,000`)))),
    el('p', { class: 'muted' }, 'Yellow: everywhere that fits all you were told.'),
    row(button('Next callout', fresh, true), button('Look around', () => map.flyTo({ center: job.p, zoom: 14.3, pitch: 62, bearing: fall(grid, job.cell).bearing, duration: reducedMotion ? 0 : 2500 }))),
    el('p', { class: 'muted', style: 'margin:12px 0 0' }, 'For real trips, carry a personal locator beacon: it tells rescuers exactly where you are.'));
  frame(map, corners());
}
begin('Lost Tramper', start);
