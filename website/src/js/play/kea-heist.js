// Kea Heist (/play/kea-heist/, a prototype): plan a kea's flight to a hut on the real 3D map,
// keeping ridges between it and the lookouts, then watch it flown. The rules are in sight.js,
// the bird in kea.js, the map and the drawing in stage.js.
import { el, distance } from '../map/ui.js';
import { makePath, addRouteLayers, settled } from '../map/flyover.js';
import { clamp, lerp, smooth } from '../core/light.js';
import { length, pointAlong } from '../core/geo.js';
import { RULES, look, cost, fly, bestFlight } from './sight.js';
import { $, begin, button, collection, drawing, empty, frame, gently, lineOf, loadGround, makeMap, meter, movable, note, percent, reducedMotion, row, show, spot, stars, wash } from './stage.js';
import { addKea } from './kea.js';
import { LEVEL } from './level.js';

const panel = $('panel'), hud = $('hud'), danger = $('danger'), tilt = $('tilt');
const everything = [LEVEL.hut.p, LEVEL.start.p, LEVEL.shiny.p, ...LEVEL.lookouts.map((l) => l.p)];
let map, grid, plan, seen = null, looking, kea, spots = [], mode = 'intro', tries = 0, best = null;

// ---- The map ----
async function start() {
  [map, grid] = await Promise.all([makeMap(LEVEL.hut.p), loadGround(LEVEL.hut.p, LEVEL.reach)]);
  window.keaHeist = { map, level: LEVEL, get kea() { return kea; } }; // for checks by hand
  spots = LEVEL.lookouts.map((l) => spot(map, 'lookout', l.name, l.p, 'eye', { above: true }).node);
  spot(map, 'hut', LEVEL.hut.name, LEVEL.hut.p, 'hut');
  spot(map, 'shiny', LEVEL.shiny.name, LEVEL.shiny.p, 'shiny');
  spot(map, 'start', LEVEL.start.name, LEVEL.start.p);
  plan = drawing(map, { start: LEVEL.start.p, end: LEVEL.hut.p, inside: grid.inside, label: 'The kea: drag to draw its flight', onChange: figure });
  map.addSource('best', { type: 'geojson', data: empty });
  map.addLayer({ id: 'best', type: 'line', source: 'best', layout: { 'line-cap': 'round', 'line-join': 'round' }, paint: { 'line-color': '#38b6ff', 'line-width': 4.5 } }, 'plan-line');
  kea = addKea(map);
  // What the lookouts see: amber where any of them does.
  looking = gently(look(grid, LEVEL.lookouts)).then((s) => { seen = s; wash(map, 'sight', grid, (i) => seen[i], [255, 150, 30], 'plan-casing'); });
  looking.catch((e) => { console.warn(e); });
  intro();
}
const showSight = (on) => map.getLayer('sight') && map.setPaintProperty('sight', 'raster-opacity', on ? 0.42 : 0);

// ---- Panels ----
function intro() {
  mode = 'intro';
  show(false,
    el('h1', {}, 'Kea Heist'),
    el('p', {}, `You are a cheeky kea. There’s ${LEVEL.prize} drying on the deck at ${LEVEL.hut.name}, and three lookouts who know your sort.`),
    el('ul', {},
      el('li', {}, 'Draw a flight from ', el('b', {}, LEVEL.start.name), ' to the hut.'),
      el('li', {}, 'Lookouts see up to 4 km, but not through mountains. Keep a ridge between you and them.'),
      el('li', {}, 'Time in view raises the alarm. Climbing burns energy.'),
      el('li', {}, `Bonus: grab the ${LEVEL.shiny.name.toLowerCase()} by ${LEVEL.shiny.where}.`)),
    button('Plan the heist', planning, true));
  panel.querySelector('.btn').classList.add('block');
  frame(map, everything, 0);
}
let energyMeter, figures, undo, clear;
function planning() {
  mode = 'plan';
  stopFlight();
  showSight(false); kea.set(null);
  map.getSource('best').setData(empty);
  energyMeter = meter('energy', 'Energy'); figures = el('p', { class: 'muted' });
  undo = button('Undo', plan.undo);
  clear = button('Clear', plan.clear);
  show(true,
    el('h2', {}, 'Plan the flight'),
    el('p', { class: 'hint' }, 'Drag the kea to draw, or tap the map to add points. The dashed leg to the hut is flown for you. Read the contours: what can each lookout see?'),
    energyMeter.node, figures,
    row(undo, clear, button('Fly', () => launch(), true)));
  plan.start();
  if (!plan.drawn) { frame(map, everything); if (innerWidth < 800) note('Drag the kea to draw, or tap the map', 5000); }
}
function figure() {
  const line = plan.full(), used = cost(grid, line) / LEVEL.energy;
  energyMeter.set(1 - used, used > 1 ? 'None' : percent(1 - used), used > 1);
  figures.textContent = used > 1 ? 'Too much flying: this kea won’t make the hut.' : `${distance(length(line))} · energy left at the hut`;
  undo.disabled = clear.disabled = !plan.drawn;
}

// ---- The flight ----
let raf = 0, cleanUp = null;
function stopFlight() { cancelAnimationFrame(raf); raf = 0; cleanUp?.(); cleanUp = null; }

async function launch() {
  if (mode !== 'plan') return;
  mode = 'fly'; tries++;
  const line = plan.full();
  show(true, el('p', { class: 'muted' }, 'The lookouts are settling in…'));
  try { await looking; } catch { mode = 'plan'; note('Something went wrong. Reload the page to try again.', 0); return; }
  const flight = fly(grid, seen, LEVEL, line);
  const count = Math.max(200, Math.min(900, Math.round(flight.length / 12)));
  const samples = Array.from({ length: count + 1 }, (_, i) => { const d = (i / count) * flight.length, p = pointAlong(line, d); return { d, p, h: grid.height(p) }; });
  const path = makePath(samples, line);
  panel.hidden = true; tilt.hidden = true;
  plan.stop();
  const progress = addRouteLayers(map, path);
  map.moveLayer('kea');
  for (const id of ['fly-dot', 'fly-glow']) map.setLayoutProperty(id, 'visibility', 'none');
  movable(map, false);
  map.setCenterClampedToGround(false);
  const alarm = meter('alarm', 'Alarm'), energy = meter('energy', 'Energy');
  let skip = false;
  hud.replaceChildren(alarm.node, energy.node, el('button', { class: 'btn', type: 'button', onclick: () => { skip = true; } }, 'Skip to the end'));
  hud.hidden = false;
  cleanUp = () => {
    for (const id of ['fly-route', 'fly-glow', 'fly-dot']) if (map.getLayer(id)) map.removeLayer(id);
    if (map.getSource('fly-dot')) map.removeSource('fly-dot');
    movable(map, true);
    map.setCenterClampedToGround(true);
    hud.hidden = true; panel.hidden = false; tilt.hidden = false; danger.style.opacity = 0;
    spots.forEach((s) => s.classList.remove('sees'));
  };
  // The bird over the ground: smoothed, so it glides across gullies instead of dropping in.
  const altitude = (x) => { let s = 0; for (let k = -4; k <= 4; k++) s += path.at(x + k * 30).h; return Math.max(s / 9, path.at(x).h) + RULES.hug; };
  // The flight's own zoom: closer on a wide screen, where the same view takes in more.
  const zoom = innerWidth > innerHeight ? 14.5 : 14.1, overview = { ...cameraNow() };
  // Tilted as far as 60° while the camera keeps clear of the hills behind the kea, easing
  // over to look from higher up where they would stand in the way.
  const pitches = clearPitches(path, zoom);
  const follower = (x) => { const u = clamp(x / path.L, 0, 1) * (pitches.length - 1), i = Math.min(pitches.length - 2, Math.floor(u)); return { center: path.centreAt(x), zoom, pitch: lerp(pitches[i], pitches[i + 1], u - i), bearing: path.bearing(x), elevation: path.lift(x) }; };
  const place = (x, t, extra = {}) => {
    const p = path.dotAt(x), a = path.dotAt(Math.max(0, x - 60)), b = path.dotAt(Math.min(path.L, x + 60)), kx = Math.cos(path.lat0 * Math.PI / 180);
    const heading = (Math.atan2((b[0] - a[0]) * kx, b[1] - a[1]) * 180) / Math.PI, turn = ((((path.bearing(Math.min(path.L, x + 150)) - path.bearing(Math.max(0, x - 150))) % 360) + 540) % 360) - 180;
    const rise = altitude(x + 60) - altitude(x - 60);
    // Drawn far larger than life, so lifted to keep its wings out of the slope.
    const size = 46 * (40_075_016.686 * kx) / (512 * 2 ** map.getZoom());
    kea.set({ p, alt: altitude(x) + size * 0.55, heading, bank: clamp(turn / 60, -0.7, 0.7), climb: clamp(Math.atan2(rise, 120) * 0.7, -0.6, 0.6), flap: t * (rise > 0 ? 13 : 8), ...extra });
  };
  kea.set(null); place(0, 0);
  if (!reducedMotion) { map.jumpTo(follower(0)); await settled(map, 5000); if (mode !== 'fly') return; }
  showSight(true);
  const E = path.E, seconds = clamp(12 + (path.L / 1000) * 2.4, 16, 34), last = flight.steps.length - 1;
  let clock = -1.2, then = performance.now(), told = 0, shiny = false;
  await new Promise((done) => {
    const tick = (now) => {
      if (mode !== 'fly') return;
      clock += Math.min(0.1, (now - then) / 1000); then = now;
      const u = clamp(clock / seconds, 0, 1), x = Math.min(flight.flown, path.xAt(E * lerp(u, smooth(u), 0.25)));
      const step = flight.steps[Math.min(last, Math.round(x / RULES.step))], who = step.who;
      if (!reducedMotion) map.jumpTo(follower(x));
      const rays = LEVEL.lookouts.filter((_, i) => who & (1 << i)).map((l) => [l.p, grid.height(l.p) + RULES.eye + 20]);
      place(x, clock, { rays }); progress(x);
      alarm.set(step.alarm, percent(step.alarm)); energy.set(step.energy, percent(step.energy));
      danger.style.opacity = who ? 0.35 + 0.65 * step.alarm : 0;
      spots.forEach((s, i) => s.classList.toggle('sees', !!(who & (1 << i))));
      if (who & ~told) { const i = LEVEL.lookouts.findIndex((_, k) => (who & ~told) & (1 << k)); told |= 1 << i; note(`${LEVEL.lookouts[i].name}: “Is that a kea?”`); }
      if (!shiny && flight.shinyAt != null && x >= flight.shinyAt) { shiny = true; note(`${LEVEL.shiny.name} pinched!`); }
      if (skip || x >= flight.flown - 0.5) { done(); return; }
      raf = requestAnimationFrame(tick);
    };
    raf = requestAnimationFrame(tick);
  });
  if (mode !== 'fly') return;
  if (!skip) {
    // Home: once around the hut with the boot. Caught or worn out: a moment to take it in.
    const home = flight.end === 'home', from = performance.now(), base = grid.height(LEVEL.hut.p);
    note(home ? 'Got the boot!' : flight.end === 'spotted' ? 'Busted!' : 'Out of puff!');
    await new Promise((done) => {
      const tick = (now) => {
        const t = (now - from) / 1000, k = Math.min(1, t / 0.8);
        if (home) {
          const turn = t * 1.7, r = 130 * k, lat = LEVEL.hut.p[1];
          kea.set({ p: [LEVEL.hut.p[0] + (Math.sin(turn) * r) / (111_320 * Math.cos((lat * Math.PI) / 180)), lat + (Math.cos(turn) * r) / 111_320], alt: base + 210, heading: (turn * 180) / Math.PI + 90, bank: 0.15, flap: t * 11, boot: true });
        } else place(flight.flown, 0, { flap: 0.5 });
        if (t > (home ? 3.6 : 1.8) || skip || mode !== 'fly') { done(); return; }
        raf = requestAnimationFrame(tick);
      };
      raf = requestAnimationFrame(tick);
    });
  }
  if (mode !== 'fly') return;
  stopFlight();
  result(flight, line, overview);
}
/** The steepest clear look along the flight, at even steps, smoothed. */
function clearPitches(path, zoom) {
  const n = 120, lat = (path.lat0 * Math.PI) / 180, away = (1.5 * map.getContainer().clientHeight * 40_075_016.686 * Math.cos(lat)) / (512 * 2 ** zoom);
  const clear = (x, pitch) => {
    const c = path.centreAt(x), b = (path.bearing(x) * Math.PI) / 180, tilted = (pitch * Math.PI) / 180, base = path.lift(x);
    for (let t = 0.12; t <= 1.001; t += 0.08) {
      const back = away * t * Math.sin(tilted), p = [c[0] - (Math.sin(b) * back) / (111_320 * Math.cos(lat)), c[1] - (Math.cos(b) * back) / 111_320];
      if (grid.height(p) + 90 * t > Math.max(base, path.at(x).h) + away * t * Math.cos(tilted)) return false;
    }
    return true;
  };
  const raw = Array.from({ length: n + 1 }, (_, i) => { let pitch = 60; while (pitch > 20 && !clear((i / n) * path.L, pitch)) pitch -= 4; return pitch; });
  const low = raw.map((_, i) => Math.min(...raw.slice(Math.max(0, i - 6), i + 7)));
  return low.map((_, i) => { let s = 0, w = 0; for (let k = -6; k <= 6; k++) { const g = Math.exp(-(k * k) / 18); s += low[clamp(i + k, 0, n)] * g; w += g; } return s / w; });
}
const cameraNow = () => ({ center: map.getCenter(), zoom: map.getZoom(), bearing: map.getBearing(), pitch: map.getPitch() });

// ---- How it went ----
/** The flown line in pieces, by whether anyone saw it. */
function pieces(line, flight) {
  const out = [];
  let from = 0;
  for (let i = 1; i < flight.steps.length; i++) {
    const kind = flight.steps[i].who ? 'seen' : 'hidden', next = flight.steps[i + 1];
    if (next && (next.who ? 'seen' : 'hidden') === kind) continue;
    const a = flight.steps[from].d, b = flight.steps[i].d, pts = [];
    for (let d = a; d < b; d += 30) pts.push(pointAlong(line, d));
    out.push(lineOf([...pts, pointAlong(line, b)], { color: kind === 'seen' ? '#ff3b28' : '#ffffff' }));
    from = i;
  }
  return collection(out);
}
function result(flight, line, camera) {
  mode = 'result';
  note(''); kea.set(null); showSight(true);
  plan.stop(pieces(line, flight));
  map.jumpTo(camera);
  const home = flight.end === 'home', worst = flight.by.indexOf(Math.max(...flight.by));
  const title = home ? ['', 'Got away with it', 'Slick work', 'Legendary heist'][flight.stars] : flight.end === 'spotted' ? 'Busted!' : 'Out of puff';
  const story = home ? `You made off with ${LEVEL.prize}${flight.shinyAt != null ? ` and the ${LEVEL.shiny.name.toLowerCase()}` : ''}.`
    : flight.end === 'spotted' ? `${LEVEL.lookouts[worst].name} had you in view for ${distance(flight.by[worst])} and raised the alarm.`
      : `The kea ran out of energy ${distance(flight.length - flight.flown)} short of the hut.`;
  const rows = [['Out of sight', percent(flight.hidden), flight.parts[0]], ['Energy left', percent(flight.energy), flight.parts[1]], [LEVEL.shiny.name, flight.shinyAt != null ? 'grabbed' : 'left behind', flight.parts[2]]];
  const bestNote = el('p', { class: 'muted', hidden: true });
  const bestButton = button('Best route', () => {
    bestButton.disabled = true; bestButton.textContent = 'Looking…';
    setTimeout(() => {
      best ||= bestFlight(grid, seen, LEVEL);
      if (mode !== 'result') return;
      map.getSource('best').setData(lineOf(best.line));
      bestNote.textContent = flight.score > best.flight.score ? `You beat our best route (${best.flight.score}, in blue).` : `Our best route, in blue, scores ${best.flight.score}.`;
      bestNote.hidden = false; bestButton.textContent = 'Best route';
    }, 30);
  });
  show(false,
    el('h2', {}, title),
    home && stars(flight.stars),
    el('p', {}, story),
    home && el('table', { class: 'score' }, el('tbody', {}, rows.map(([a, b, c]) => el('tr', {}, el('td', {}, `${a}: ${b}`), el('td', {}, c))), el('tr', {}, el('td', {}, `Try ${tries}`), el('td', {}, `${flight.score} / 1,000`)))),
    el('p', { class: 'muted' }, 'Amber: ground the lookouts can see. Red: where they saw you.'),
    bestNote,
    row(button('Change route', planning, true), bestButton),
    row(el('a', { class: 'btn', href: `/#map=13.5/${LEVEL.hut.p[1]}/${LEVEL.hut.p[0]}/0/55` }, `Explore ${LEVEL.hut.name}`)),
    home && el('p', { class: 'muted', style: 'margin:12px 0 0' }, 'Real kea are endangered: enjoy them, but never feed them, and keep your boots inside.'));
  frame(map, everything);
}

begin('Kea Heist', start);
