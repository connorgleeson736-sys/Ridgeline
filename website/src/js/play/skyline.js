// Wop Wops (/play/wopwops/): you stand somewhere in New Zealand's
// hills, look around, and pin where you are on the map. Five views a day, the same for
// everyone, or as many random ones as you like. The rules are in skyline-rules.js, the
// view in skyline-pano.js, the guess map in skyline-map.js; the views are found and drawn
// ahead by tools/skyline/.
import { el, store } from '../map/ui.js';
import { dataUrl } from '../map/data-url.js';
import { $, reducedMotion, wait } from './basics.js';
import { idOf, makeViewer } from './skyline-pano.js';
import { CLUES, MOST, ROUNDS, anyFive, away, daily, dayNumber, distanceOf, firstClue, points, record, ringFor, said, share, tier, title, untilNext, where } from './skyline-rules.js';

const body = document.body, num = (n) => n.toLocaleString('en-NZ'), roomy = matchMedia('(min-width: 800px)');
/** The place on the 3D map, looking the way the view does. */
const onMap = (v) => `/#14/${v.p[1]}/${v.p[0]}/${v.f}/68`;
const views = fetch(dataUrl('/data/skyline.json')).then((r) => { if (!r.ok) throw new Error(`Views ${r.status}`); return r.json(); });
let all = null, game = null, look = null, guessMap = null, map = null, at = 0, clues = 0, phase = 'start', ticker = 0;

const totalOf = (rounds) => rounds.reduce((a, r) => a + r.points, 0);
/** What the page shows: 'start', 'look', 'result', 'view' (the answer, seen from there), 'end'. */
function go(to) { phase = to; body.dataset.phase = to; names(); if (to !== 'look') openMap(false); }

// ---- A game ----
const of = (views) => views.map((v) => idOf(v.p)).join();
function todays() {
  const day = dayNumber(), kept = store.get('skyline.day', null), views = daily(all, day);
  // Rounds kept from other views (the day's were changed since) do not count.
  return { day, views, rounds: kept?.day === day && kept.of === of(views) ? kept.rounds : [] };
}
/** The first view starts loading at once, behind the start card. */
async function start() {
  all = (await views).filter((v) => v.d); // the ones drawn so far
  game = todays();
  look = makeViewer($('decks'), turned);
  look.stand(game.views[Math.min(game.rounds.length, ROUNDS - 1)]);
  card();
  window.skyline = { all, look, get game() { return game; }, get map() { return map; } }; // for checks by hand
  look.seen.then(() => body.classList.add('ready'), trouble);
  // The guess map after the view: it is not needed until a guess.
  await Promise.race([look.seen.catch(() => {}), wait(1500)]);
  ({ guessMap } = await import('./skyline-map.js'));
  map = guessMap($('guessmap'), pinned);
}
function begin(next) {
  game = next; at = game.rounds.length;
  $('card').hidden = true;
  if (at >= ROUNDS) { finish(); return; }
  round();
}
async function round() {
  const v = game.views[at];
  clues = 0;
  look.stand(v);
  map.fresh();
  $('go').disabled = true; $('go').textContent = 'Place your pin';
  $('cluetext').hidden = true; clueButton(); pips();
  go('look');
  // Mist until there is a picture, unless there already is.
  let clear = false;
  let failed = false;
  const done = look.seen.then(() => { clear = true; }, () => { failed = clear = true; });
  await wait(30);
  if (!clear) { body.classList.add('misty'); await done; }
  if (look.view !== v) return;
  body.classList.remove('misty');
  if (failed) { trouble(); return; }
  body.classList.add('ready');
  $('hint').hidden = at > 0 || store.get('skyline.turned', false);
  look.ahead(game.views[at + 1]);
}
function clueButton() {
  const b = $('clue');
  b.hidden = clues >= CLUES.length;
  b.replaceChildren(clues ? 'Another clue' : 'Clue', el('small', {}, `−${num(CLUES[clues] || 0)}`));
}
function clue() {
  if (phase !== 'look' || clues >= CLUES.length) return;
  clues++;
  const v = game.views[at];
  $('cluetext').hidden = false;
  $('cluetext').textContent = clues === 1 ? firstClue(v) : `${firstClue(v)} The circle on the map has you in it.`;
  if (clues === 2) { openMap(true); map.ring(ringFor(v)); }
  clueButton();
}
function pinned() { $('go').disabled = false; $('go').textContent = 'Guess'; }
function guess() {
  const pin = map?.pin;
  if (phase !== 'look' || !pin) return;
  const v = game.views[at], m = distanceOf(pin, v), got = { guess: pin.map((c) => +c.toFixed(4)), m: Math.round(m), clues, points: points(m, clues) };
  game.rounds.push(got);
  if (game.day) {
    store.set('skyline.day', { day: game.day, of: of(game.views), rounds: game.rounds });
    if (game.rounds.length === ROUNDS) store.set('skyline.record', record(store.get('skyline.record', {}), game.day, totalOf(game.rounds)));
  }
  body.classList.remove('misty'); $('hint').hidden = true;
  go('result'); pips();
  result(v, got);
}

// ---- After a guess ----
const padding = () => (roomy.matches ? { top: 110, bottom: 300, left: 80, right: 80 } : { top: 110, bottom: Math.min(innerHeight * 0.5, $('result').offsetHeight + 40), left: 50, right: 50 });
function result(v, got) {
  const last = at === ROUNDS - 1, count = el('b', {}, '0'), bar = el('i');
  const seen = v.v.slice(0, 3).map((p) => p[0]);
  $('result').replaceChildren(
    el('div', { class: 'verdict' }, el('p', { class: `points t${tier(got.points)}` }, count, el('span', {}, ' points')), el('div', { class: `bar t${tier(got.points)}` }, bar),
      el('p', { class: 'off' }, el('strong', {}, `${said(got.m, got.clues)}. `), `${away(got.m)} away`, got.clues ? el('span', {}, ` · ${got.clues} ${got.clues === 1 ? 'clue' : 'clues'}`) : '')),
    el('div', { class: 'place' }, el('h2', {}, v.n), el('p', {}, `${where(v)} · ${num(v.g)} m`), seen.length ? el('p', { class: 'quiet' }, `In view: ${seen.join(', ')}`) : '',
      el('a', { class: 'link', href: onMap(v), target: '_blank', rel: 'noopener' }, 'Explore it on the 3D map')),
    el('div', { class: 'row' },
      el('button', { class: 'b ghost', type: 'button', onclick: () => { if (v.v.length) look.faceTo(nearest(v)); go('view'); } }, v.v.length ? 'Name the peaks' : 'See the view'),
      el('button', { class: 'b', type: 'button', id: 'next', onclick: next }, last ? 'See your score' : 'Next view')));
  requestAnimationFrame(() => { map.answers([{ guess: got.guess, p: v.p }], padding()); bar.style.width = `${(got.points / MOST) * 100}%`; });
  countUp(count, got.points);
  $('next').focus({ preventScroll: true });
}
/** The named peak nearest to the way the player last faced. */
const nearest = (v) => v.v.map((p) => p[1]).sort((a, b) => turnTo(a) - turnTo(b))[0];
const turnTo = (bearing) => Math.abs(((bearing - look.face + 540) % 360) - 180);
function countUp(node, to, ms = 900) {
  if (reducedMotion) { node.textContent = num(to); return; }
  let begun = 0;
  const tick = (now) => { begun ||= now; const t = Math.min(1, (now - begun) / ms); node.textContent = num(Math.round(to * (1 - (1 - t) ** 3))); if (t < 1 && node.isConnected) requestAnimationFrame(tick); };
  requestAnimationFrame(tick);
}
function next() {
  if (phase !== 'result' && phase !== 'view') return;
  at++;
  if (at >= ROUNDS) finish(); else round();
}

// ---- The start and the end ----
function rows() {
  return el('ol', { class: 'rows' }, game.rounds.map((r, i) => el('li', {}, el('span', { class: `dot t${tier(r.points)}` }, i + 1), el('a', { class: 'name', href: onMap(game.views[i]), target: '_blank', rel: 'noopener' }, game.views[i].n, el('small', {}, `${where(game.views[i])} · ${away(r.m)} away`)), el('b', {}, num(r.points)))));
}
function finish() {
  go('end'); pips();
  const total = totalOf(game.rounds), rec = store.get('skyline.record', {}), count = el('b', {}, '0'), wait24 = el('b', {});
  const sharing = el('button', { class: 'b', type: 'button', onclick: () => send(total, rec, sharing) }, 'Share');
  $('card').replaceChildren(el('div', { class: 'sheet end' },
    el('p', { class: 'eyebrow' }, game.day ? `Wop Wops #${game.day}` : 'Random five'),
    el('h1', {}, title(total)),
    el('p', { class: 'total' }, count, el('span', {}, ` / ${num(ROUNDS * MOST)}`)),
    // Sharing before the rounds: in sight on a phone without scrolling.
    el('div', { class: 'row' }, el('button', { class: 'b ghost', type: 'button', onclick: random }, game.day ? 'Random views' : 'Five more'), sharing),
    rows(),
    game.day ? el('dl', { class: 'stats' }, [['Played', rec.played], ['Streak', rec.streak], ['Best', rec.best], ['Average', rec.played ? Math.round(rec.sum / rec.played) : 0]].map(([k, n]) => el('div', {}, el('dd', {}, num(n || 0)), el('dt', {}, k)))) : '',
    game.day ? el('p', { class: 'quiet' }, 'Next Wop Wops in ', wait24) : el('p', { class: 'quiet' }, el('button', { class: 'link', type: 'button', onclick: () => location.reload() }, 'Back to today’s five'))));
  $('card').hidden = false; $('card').scrollTop = 0;
  countUp(count, total, 1300);
  tick(wait24);
  const phone = !roomy.matches;
  requestAnimationFrame(() => map.answers(game.rounds.map((r, i) => ({ guess: r.guess, p: game.views[i].p, n: i + 1 })), phone ? { top: 70, bottom: Math.round(innerHeight * 0.64), left: 40, right: 40 } : { top: 90, bottom: 50, left: 60, right: 480 }));
}
function tick(node) {
  clearInterval(ticker);
  const show = () => { const s = Math.floor(untilNext() / 1000), two = (n) => String(n).padStart(2, '0'); node.textContent = `${two(Math.floor(s / 3600))}:${two(Math.floor(s / 60) % 60)}:${two(s % 60)}`; };
  show(); ticker = setInterval(() => (node.isConnected ? show() : clearInterval(ticker)), 1000);
}
async function send(total, rec, node) {
  const text = share({ day: game.day, rounds: game.rounds, total, streak: game.day ? rec.streak : 0, url: `${location.origin}/play/wopwops/` });
  try {
    if (navigator.share && matchMedia('(pointer: coarse)').matches) { await navigator.share({ text }); return; }
    await navigator.clipboard.writeText(text); node.textContent = 'Copied';
  } catch (e) { if (e.name !== 'AbortError') node.textContent = 'Couldn’t share'; }
  setTimeout(() => { node.textContent = 'Share'; }, 2000);
}
function random() { clearInterval(ticker); begin({ day: 0, views: anyFive(all), rounds: [] }); }
/** The start card's buttons, once the day's views are known. */
function card() {
  const done = game.rounds.length, rec = store.get('skyline.record', {}), play = $('play');
  $('number').textContent = `${new Intl.DateTimeFormat('en-NZ', { timeZone: 'Pacific/Auckland', weekday: 'long', day: 'numeric', month: 'long' }).format(new Date())}`;
  play.textContent = done >= ROUNDS ? 'See today’s score' : done ? `Carry on at view ${done + 1}` : 'Play';
  if (rec.streak > 1 && rec.last >= game.day - 1) { $('streak').textContent = `${rec.streak} days in a row`; $('streak').hidden = false; }
  play.disabled = $('random').disabled = false;
  play.onclick = async () => { play.disabled = true; await ready; begin(game); };
  $('random').onclick = async () => { $('random').disabled = true; await ready; random(); };
}

// ---- Around the view ----
function pips() {
  const now = phase === 'end' || phase === 'start' ? -1 : at;
  $('pips').replaceChildren(...Array.from({ length: ROUNDS }, (_, i) => el('i', { class: game.rounds[i] ? `t${tier(game.rounds[i].points)}` : i === now ? 'now' : '' })));
  $('pips').setAttribute('aria-label', `View ${Math.min(at + 1, ROUNDS)} of ${ROUNDS}`);
  $('score').textContent = num(totalOf(game.rounds));
}
const tape = $('tape');
for (let d = -180; d < 540; d += 15) tape.append(el('span', { class: d % 45 ? '' : d % 90 ? 'half' : 'main', style: `left:${(d + 180) / 7.2}%` }, d % 45 ? '' : ['N', 'NE', 'E', 'SE', 'S', 'SW', 'W', 'NW'][(((d % 360) + 360) % 360) / 45]));
function turned(deck) {
  if (!deck.view) return;
  tape.style.transform = `translateX(${-((deck.face + 180) / 720) * 100}%)`;
  if (phase === 'look' && !$('hint').hidden && Math.abs(((deck.face - deck.view.f + 540) % 360) - 180) > 12) { $('hint').hidden = true; store.set('skyline.turned', true); }
  if (phase === 'view') place();
}
/** The peaks' names, over the skyline, once the answer is out. */
let tags = [];
function names() {
  $('names').replaceChildren(); tags = [];
  if (phase !== 'view') return;
  tags = look.view.v.map(([n, bearing, up, km]) => ({ bearing, up, node: el('div', { class: 'tag' }, el('span', {}, n, el('small', {}, `${km < 10 ? km : Math.round(km)} km`))) }));
  $('names').append(...tags.map((t) => t.node));
  place();
}
function place() {
  for (const t of tags) {
    const p = look.place(t.bearing, t.up);
    t.node.hidden = !p || p[0] < -80 || p[0] > innerWidth + 80;
    if (!t.node.hidden) t.node.style.transform = `translate(${p[0]}px, ${p[1]}px)`;
  }
}

// ---- The guess map: a corner that grows on a computer, a sheet on a phone ----
let leaving = 0;
function openMap(on) { clearTimeout(leaving); $('guess').classList.toggle('open', on); body.classList.toggle('mapping', on); }
$('guess').addEventListener('pointerenter', (e) => { if (e.pointerType === 'mouse' && roomy.matches && phase === 'look') openMap(true); });
$('guess').addEventListener('pointerleave', (e) => { if (e.pointerType === 'mouse' && roomy.matches) leaving = setTimeout(() => openMap(false), 500); });
$('open').onclick = () => openMap(true);
$('close').onclick = () => openMap(false);
$('go').onclick = guess;
$('clue').onclick = clue;
$('tomap').onclick = () => go('result');
addEventListener('keydown', (e) => {
  if (e.target.closest?.('button, a, input') && (e.key === 'Enter' || e.key === ' ')) return;
  const d = { ArrowLeft: [-6, 0], ArrowRight: [6, 0], ArrowUp: [0, 4], ArrowDown: [0, -4] }[e.key];
  if (d && (phase === 'look' || phase === 'view') && !e.target.closest?.('#guess')) { e.preventDefault(); look.turn(...d); } else if (e.key === 'Enter') { if (phase === 'look') guess(); else next(); } else if (e.key === 'Escape') openMap(false);
});

const ready = start();
/** No picture to play with: says so, over whatever was showing, and offers to try again. The day's guesses are kept. */
function trouble(e) {
  if (e) console.error(e);
  if (!$('play').isConnected) { location.reload(); return; }
  $('card').hidden = false; $('trouble').hidden = false; $('random').hidden = true;
  $('play').textContent = 'Try again'; $('play').disabled = false; $('play').onclick = () => location.reload();
}
ready.catch(trouble);
