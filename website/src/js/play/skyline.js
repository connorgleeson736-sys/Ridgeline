// Name that Skyline (/play/skyline/, a prototype): the view from a hut's deck on the real
// terrain, and four huts to choose from. Five views a game.
import { el } from '../map/ui.js';
import { settled } from '../map/flyover.js';
import { $, begin, button, loadGround, makeMap, movable, note, reducedMotion, row, show, spot, stars } from './stage.js';

/** `face`: the bearing the view opens on. Points from the app's places.tsv (DOC). */
export const VIEWS = [
  { name: 'Mueller Hut', where: 'Aoraki/Mount Cook', p: [170.0646, -43.72111], face: 20 },
  { name: 'Liverpool Hut', where: 'Matukituki Valley', p: [168.66528, -44.4312], face: 100 },
  { name: 'Syme Hut', where: 'Taranaki', p: [174.06633, -39.30845], face: 315 },
  { name: 'Brewster Hut', where: 'Haast Pass', p: [169.41226, -44.08783], face: 330 },
  { name: 'Angelus Hut', where: 'Nelson Lakes', p: [172.74869, -41.88825], face: 215 },
  { name: 'Plateau Hut', where: 'Aoraki/Mount Cook', p: [170.18414, -43.58375], face: 285 },
  { name: 'Lake Mackenzie Hut', where: 'Fiordland', p: [168.17355, -44.76763], face: 270 },
  { name: 'Mangatepopo Hut', where: 'Tongariro', p: [175.59673, -39.14458], face: 110 },
  { name: 'Powell Hut', where: 'Tararua Range', p: [175.42421, -40.88484], face: 290 },
  { name: 'Barker Hut', where: 'Arthur’s Pass', p: [171.39761, -42.98898], face: 5 },
  { name: 'Welcome Flat Hut', where: 'Westland', p: [169.94647, -43.63057], face: 90 },
];
const ROUNDS = 5, POINTS = [200, 100, 50, 0], NEAR = 700;
const shuffle = (a) => { const b = [...a]; for (let i = b.length - 1; i > 0; i--) { const j = Math.floor(Math.random() * (i + 1)); [b[i], b[j]] = [b[j], b[i]]; } return b; };
let map, order = shuffle(VIEWS).slice(0, ROUNDS), round = 0, total = 0, right = 0, view = null, face = 0, up = 0, eye = 0, looking = false, pin = null;

async function start() {
  // Zoom 0 and a pitch past level: the camera stands on the ground and looks up at the tops.
  map = await makeMap(order[0].p, { layers: { names: false, tracks: false, contours: false }, options: { minZoom: 0, maxZoom: 20, maxPitch: 130, fadeDuration: 0 } });
  window.skyline = { map, VIEWS, stand, get view() { return view; } }; // for checks by hand
  map.setCenterClampedToGround(false);
  $('tilt').hidden = true;
  lookAbout();
  await stand(order[0]);
  show(false,
    el('h1', {}, 'Name that Skyline'),
    el('p', {}, 'You step out onto the deck of a hut somewhere in New Zealand. Which one?'),
    el('ul', {}, el('li', {}, 'Drag to look around.'), el('li', {}, `${ROUNDS} views, 200 points each. A wrong guess halves it.`)),
    button('Step outside', game, true));
}
/** How high the skyline stands where the view opens, in degrees above level. */
function skylineOver(grid, v) {
  let top = -90;
  for (let turn = -14; turn <= 14; turn += 2) for (let d = 300; d < 8800; d += 100) {
    const a = ((v.face + turn) * Math.PI) / 180, p = [v.p[0] + (Math.sin(a) * d) / (111_320 * Math.cos((v.p[1] * Math.PI) / 180)), v.p[1] + (Math.cos(a) * d) / 111_320];
    if (grid.inside(p)) top = Math.max(top, (Math.atan2(grid.height(p) - eye, d) * 180) / Math.PI);
  }
  return top;
}
/** The camera on a hut's deck. */
async function stand(v) {
  const [ground, around] = await Promise.all([loadGround(v.p, 250, 14), loadGround(v.p, 9000, 11)]);
  // Above the roof, and above any bump close by that would fill the view.
  let high = ground.height(v.p);
  for (let a = 0; a < 16; a++) { const t = (a / 16) * Math.PI * 2; high = Math.max(high, ground.height([v.p[0] + (Math.sin(t) * 45) / (111_320 * Math.cos((v.p[1] * Math.PI) / 180)), v.p[1] + (Math.cos(t) * 45) / 111_320])); }
  view = v; eye = high + 14; face = v.face; up = Math.max(innerWidth < 800 ? -9 : 3, skylineOver(around, v) - 12); looking = true;
  movable(map, false);
  point();
}
function point() {
  const a = (face * Math.PI) / 180, to = [view.p[0] + (Math.sin(a) * NEAR) / (111_320 * Math.cos((view.p[1] * Math.PI) / 180)), view.p[1] + (Math.cos(a) * NEAR) / 111_320];
  map.jumpTo(map.calculateCameraOptionsFromTo(view.p, eye, to, eye + NEAR * Math.tan((up * Math.PI) / 180)));
}
/** Dragging turns the head, as the view follows the finger; so do the arrow keys. */
function lookAbout() {
  const box = map.getCanvasContainer();
  document.body.classList.add('look');
  let last = null, frame = 0;
  const later = () => { frame ||= requestAnimationFrame(() => { frame = 0; if (looking) point(); }); };
  box.addEventListener('pointerdown', (e) => { if (looking && e.isPrimary) { last = [e.clientX, e.clientY]; box.setPointerCapture(e.pointerId); } });
  box.addEventListener('pointermove', (e) => {
    if (!last || !looking) return;
    const k = 37 / innerHeight;
    face -= (e.clientX - last[0]) * k; up = Math.max(-25, Math.min(35, up + (e.clientY - last[1]) * k)); last = [e.clientX, e.clientY]; later();
  });
  for (const type of ['pointerup', 'pointercancel']) box.addEventListener(type, () => { last = null; });
  addEventListener('keydown', (e) => {
    const d = { ArrowLeft: [-6, 0], ArrowRight: [6, 0], ArrowUp: [0, 4], ArrowDown: [0, -4] }[e.key];
    if (d && looking) { e.preventDefault(); face += d[0]; up = Math.max(-25, Math.min(35, up + d[1])); later(); }
  });
}

function game() { round = 0; total = 0; right = 0; ask(); }
async function ask() {
  const v = order[round];
  pin?.remove(); pin = null;
  show(true, el('p', { class: 'muted' }, 'Walking in to the next hut…'));
  try { await stand(v); } catch (e) { console.warn(e); show(false, el('p', {}, 'That hut’s view didn’t load.'), button('Try again', ask, true)); return; }
  await settled(map, 5000);
  // Again, on the finished ground: the map lifts a camera that coarse ground would bury.
  if (view === v && looking) point();
  let wrong = 0;
  const choices = shuffle([v, ...shuffle(VIEWS.filter((x) => x !== v)).slice(0, 3)]), left = el('p', { class: 'muted' }, `For ${POINTS[0]} points`);
  const buttons = choices.map((c) => el('button', { class: 'btn', type: 'button', onclick: (e) => {
    const b = e.currentTarget;
    if (c === v) { b.classList.add('right'); buttons.forEach((x) => { x.disabled = true; }); reveal(v, wrong); return; }
    wrong++; b.classList.add('wrong'); b.disabled = true; left.textContent = POINTS[wrong] ? `Not that one. For ${POINTS[wrong]} points` : 'Only one left…';
  } }, c.name, el('small', {}, c.where)));
  show(false, el('h2', {}, `View ${round + 1} of ${ROUNDS}`), left, el('div', { class: 'choices' }, buttons));
}
/** Up and back from the deck, to see where it was. */
function reveal(v, wrong) {
  const got = POINTS[wrong];
  total += got; if (!wrong) right++;
  round++;
  looking = false; movable(map, true);
  note(got ? `+${got}` : 'No points this time');
  pin = spot(map, 'hut', v.name, v.p, 'hut');
  map.flyTo({ center: v.p, zoom: 13, pitch: 60, bearing: v.face, elevation: eye - 14, duration: reducedMotion ? 0 : 3000 });
  const last = round >= ROUNDS;
  show(false,
    el('h2', {}, v.name),
    el('p', {}, `${v.where}, ${Math.round(eye - 14).toLocaleString('en-NZ')} m. ${wrong ? `Got there in ${wrong + 1}.` : 'First go!'}`),
    el('p', { class: 'muted' }, `${total} points so far`),
    row(button(last ? 'See my score' : 'Next view', last ? finish : ask, true), el('a', { class: 'btn', href: `/#map=13.5/${v.p[1]}/${v.p[0]}/0/55`, target: '_blank', rel: 'noopener' }, 'Explore it')));
}
function finish() {
  const n = total >= 850 ? 3 : total >= 600 ? 2 : total >= 300 ? 1 : 0;
  show(false, el('h2', {}, ['Time for more tramping', 'Weekend tramper', 'Hut bagger', 'You’ve been everywhere'][n]), stars(n), el('p', {}, `${total.toLocaleString('en-NZ')} of 1,000 points, ${right} of ${ROUNDS} on the first go.`), button('Play again', () => { order = shuffle(VIEWS).slice(0, ROUNDS); game(); }, true));
}
begin('Name that Skyline', start);
