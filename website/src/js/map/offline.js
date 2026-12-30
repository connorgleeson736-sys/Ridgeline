// Offline: the website needs a connection (offline maps are the app's). When the device is
// offline, a cover over the map says so and points to the app; it lifts when the site can be
// reached again. Only a request that fails outright counts: a slow one that is still loading,
// or one that takes longer than PATIENCE, never shows the cover.
import { el } from './ui.js';

const PATIENCE = 20000, CONFIRM = 3000, RECHECK = 10000, ERROR_GAP = 15000;

/** true: the site answered; false: no network (the request failed outright); null: no answer yet (slow). */
async function reachable() {
  if (!navigator.onLine) return false;
  const stop = new AbortController(), timer = setTimeout(() => stop.abort(), PATIENCE);
  try {
    await fetch(`/site.webmanifest?online=${Date.now()}`, { cache: 'no-store', signal: stop.signal });
    return true;
  } catch {
    return stop.signal.aborted ? null : false;
  } finally {
    clearTimeout(timer);
  }
}
const wait = (ms) => new Promise((r) => setTimeout(r, ms));

export function watch(map) {
  let cover = null, checking = false, again = null, lastError = 0, stilled = [];
  const retry = el('button', { class: 'btn', type: 'button', onclick: () => check(true) }, 'Try again');
  const show = () => {
    if (cover) return;
    cover = el('div', { class: 'offline-cover', role: 'alertdialog', 'aria-modal': 'true', 'aria-labelledby': 'offline-title', tabindex: -1 },
      el('div', { class: 'offline-card' },
        offlineArt(),
        el('b', { id: 'offline-title' }, 'You’re offline'),
        el('p', {}, 'The map needs a connection. To use maps with no signal, download areas in the Razorback Maps app.'),
        el('div', { class: 'offline-actions' }, retry, el('a', { class: 'btn primary', href: '/about/#app' }, 'Get the app'))));
    stilled = [...document.body.children].filter((n) => !n.inert); for (const n of stilled) n.inert = true;
    document.body.append(cover);
    cover.focus({ preventScroll: true });
    again = setInterval(() => check(), RECHECK);
  };
  const hide = () => {
    if (!cover) return;
    cover.remove(); cover = null; clearInterval(again); again = null;
    for (const n of stilled) n.inert = false; stilled = [];
    map?.triggerRepaint();
  };
  // Two outright failures CONFIRM ms apart (not a blip while the phone changes network).
  async function check(byHand = false) {
    if (checking) return;
    checking = true;
    if (byHand) { retry.disabled = true; retry.textContent = 'Checking…'; }
    try {
      const first = await reachable();
      if (first === true) hide();
      else if (first === false && !cover) { await wait(CONFIRM); if ((await reachable()) === false) show(); }
    } finally {
      checking = false;
      retry.disabled = false; retry.textContent = 'Try again';
    }
  }
  addEventListener('offline', () => check());
  addEventListener('online', () => check());
  document.addEventListener('visibilitychange', () => { if (document.visibilityState === 'visible' && (cover || !navigator.onLine)) check(); });
  // Tiles that fail: look once in a while (a slow tile is not an error until it fails).
  map?.on('error', () => { const now = Date.now(); if (now - lastError < ERROR_GAP) return; lastError = now; check(); });
  if (!navigator.onLine) check();
}

function offlineArt() {
  const art = el('span', { class: 'empty-art', 'aria-hidden': 'true' });
  art.innerHTML = '<svg viewBox="0 0 56 56" width="56" height="56" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" stroke-linejoin="round"><path d="M10 22a26 26 0 0 1 36 0"/><path d="M16.5 29a17 17 0 0 1 23 0"/><path d="M23 36a8 8 0 0 1 10 0"/><circle cx="28" cy="43" r="2" fill="currentColor"/><path d="M9 9l38 38"/></svg>';
  return art;
}
