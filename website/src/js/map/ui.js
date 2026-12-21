// Small DOM, formatting and storage helpers for the map.

/** The Flyover button for a sheet's actions: the flyover (flyover.js) loads on the first press. */
export function flyoverButton(ctx, name, line) {
  return el('button', { class: 'btn', type: 'button', onclick: () => import('./flyover.js').then((m) => m.openFlyover(ctx, { name, line })) }, 'Flyover');
}

/** Create an element: el('div', { class: 'x', onclick }, child, 'text', …). */
export function el(tag, attrs = {}, ...children) {
  const node = document.createElement(tag);
  for (const [k, v] of Object.entries(attrs || {})) {
    if (v == null || v === false) continue;
    if (k.startsWith('on') && typeof v === 'function') node.addEventListener(k.slice(2), v);
    else if (k === 'html') node.innerHTML = v;
    else if (k === 'dataset') Object.assign(node.dataset, v);
    else node.setAttribute(k, v === true ? '' : v);
  }
  for (const c of children.flat()) if (c != null && c !== false) node.append(c.nodeType ? c : document.createTextNode(String(c)));
  return node;
}

const ICONS = {
  menu: '<path d="M4 7h16M4 12h16M4 17h16"/>',
  search: '<circle cx="10.5" cy="10.5" r="6.5"/><path d="m16 16 5 5"/>',
  layers: '<path d="m12 3 9 5-9 5-9-5 9-5Z"/><path d="m3 13 9 5 9-5"/>',
  close: '<path d="M6 6l12 12M18 6 6 18"/>',
  // The app's back arrow (NativeUi LineIcon.BACK: its 20 units scaled to 24).
  back: '<path d="M19.2 12H4.8M10.8 5.4L4.2 12l6.6 6.6"/>',
  locate: '<circle cx="12" cy="12" r="3.5"/><path d="M12 2v3M12 19v3M2 12h3M19 12h3"/><circle cx="12" cy="12" r="8"/>',
  plus: '<path d="M12 5v14M5 12h14"/>',
  route: '<circle cx="5" cy="6" r="2"/><circle cx="19" cy="18" r="2"/><path d="M7 6h8a4 4 0 0 1 0 8H9a4 4 0 0 0 0 8h8"/>',
  undo: '<path d="M9 7 4 12l5 5"/><path d="M4 12h10a6 6 0 0 1 0 12h-2" transform="translate(0 -6)"/>',
  trash: '<path d="M4 7h16M9 7V4h6v3M6 7l1 13h10l1-13"/>',
  share: '<circle cx="18" cy="5" r="2.5"/><circle cx="6" cy="12" r="2.5"/><circle cx="18" cy="19" r="2.5"/><path d="m8.2 10.8 7.6-4.6M8.2 13.2l7.6 4.6"/>',
  edit: '<path d="M4 20h4L19 9l-4-4L4 16Z"/><path d="m13 7 4 4"/>',
  hut: '<path d="M3 11 12 4l9 7"/><path d="M5 10v10h14V10"/><path d="M10 20v-5h4v5"/>',
  external: '<path d="M14 4h6v6M20 4l-9 9"/><path d="M18 14v5a1 1 0 0 1-1 1H5a1 1 0 0 1-1-1V7a1 1 0 0 1 1-1h5"/>',
  phone: '<rect x="6" y="2.5" width="12" height="19" rx="2.5"/><path d="M11 18h2"/>',
  mountain: '<path d="m2 20 7-13 4 7 3-5 6 11Z"/>',
  chevron: '<path d="m6 9 6 6 6-6"/>',
  more: '<circle cx="5" cy="12" r="1.5"/><circle cx="12" cy="12" r="1.5"/><circle cx="19" cy="12" r="1.5"/>',
  pin: '<path d="M12 21s-6-6.2-6-11a6 6 0 0 1 12 0c0 4.8-6 11-6 11Z"/><circle cx="12" cy="10" r="2.2"/>',
  ruler: '<rect x="2.5" y="8.5" width="19" height="7" rx="1.5" transform="rotate(-45 12 12)"/><path d="m8.6 8.6 1.6 1.6M11.1 6.1l1.6 1.6M13.6 3.6l1.6 1.6" transform="translate(0 3)"/>',
  upload: '<path d="M12 15V4M7.5 8.5 12 4l4.5 4.5"/><path d="M5 15v4h14v-4"/>',
};
/** An inline SVG icon (stroke style). */
export function icon(name, size = 22) {
  const span = document.createElement('span');
  span.className = 'ic';
  span.innerHTML = `<svg viewBox="0 0 24 24" width="${size}" height="${size}" aria-hidden="true">${ICONS[name] || ''}</svg>`;
  return span;
}

export function distance(m) {
  if (m == null || !isFinite(m)) return '–';
  return m >= 1000 ? `${(m / 1000).toFixed(m >= 100_000 ? 0 : m >= 10_000 ? 1 : 2)} km` : `${Math.round(m)} m`;
}
export function height(m) {
  return m == null || !isFinite(m) ? '–' : `${Math.round(m).toLocaleString('en-NZ')} m`;
}

/** localStorage that never throws (private windows, blocked storage). */
export const store = {
  get(key, fallback) { try { const v = localStorage.getItem('bushline.' + key); return v == null ? fallback : JSON.parse(v); } catch { return fallback; } },
  set(key, value) { try { localStorage.setItem('bushline.' + key, JSON.stringify(value)); return true; } catch { return false; } },
};

/** A short message at the top of the map. Several stack under each other (at most three:
 * the oldest goes), as in the app. */
export function toast(text, ms = 3200) {
  const notes = document.getElementById('notes');
  if (!notes) return;
  const shown = notes.querySelectorAll('.toast.message');
  if (shown.length >= 3) shown[0].remove();
  const node = el('div', { class: 'toast message', role: 'status' }, text);
  notes.append(node);
  setTimeout(() => { node.classList.add('out'); setTimeout(() => node.remove(), 250); }, ms);
}

/** When something happened, as the app says it: "just now", "5 min ago", "2 h ago",
 * "yesterday", "3 days ago", then "2 Nov" (this year) or "2 Nov 2025". */
export function ago(t, now = Date.now()) {
  if (!t) return '';
  const min = Math.floor((now - t) / 60_000);
  if (min < 1) return 'just now';
  if (min < 60) return `${min} min ago`;
  const then = new Date(t), today = new Date(now);
  const days = Math.round((new Date(today.getFullYear(), today.getMonth(), today.getDate()) - new Date(then.getFullYear(), then.getMonth(), then.getDate())) / 86_400_000);
  if (min < 6 * 60) return `${Math.floor(min / 60)} h ago`;
  if (days === 0) return 'today';
  if (days === 1) return 'yesterday';
  if (days < 7) return `${days} days ago`;
  return then.toLocaleDateString('en-NZ', then.getFullYear() === today.getFullYear() ? { day: 'numeric', month: 'short' } : { day: 'numeric', month: 'short', year: 'numeric' });
}

/** A back button as in the app: a dark arrow alone, with "Te Araroa" beside it only on
 * the pages that go back to the trail. */
export function backTo(button, label) {
  const named = label === 'Te Araroa';
  button.replaceChildren(icon('back', 19), named ? el('span', {}, label) : '');
  button.setAttribute('aria-label', `Back to ${label || 'the last page'}`);
  button.title = `Back to ${label || 'the last page'}`;
}

/** "Download for offline" on the web: offline maps are the app's, so this says so. */
export async function offlineInApp(name) {
  const r = await dialog({
    title: 'Download for offline',
    message: `Offline maps are in the Razorback Maps app. Download ${name ? `“${name}”` : 'this track'} in one tap, with its huts and Topo50, and use it with no signal.`,
    buttons: [{ label: 'Not now', value: null }, { label: 'Get the app', primary: true, value: 'app' }],
  });
  if (r === 'app') location.href = '/about/#app';
}

// ---- Popups: the app's own dialogs and menus in place of the browser's. ----
let popupClose = null;
/** A dialog: {title, message, input: {value, placeholder}, buttons: [{label, danger, primary, value}]}.
 * Resolves with the chosen button's value (and the text, for an input), or null when dismissed. */
export function dialog({ title, message, input, buttons = [{ label: 'OK', primary: true, value: true }] }) {
  popupClose?.(null);
  return new Promise((resolve) => {
    const field = input ? el('input', { class: 'popup-input', type: 'text', value: input.value ?? '', placeholder: input.placeholder ?? '', maxlength: input.max ?? 80, 'aria-label': title }) : null;
    const cover = el('div', { class: 'popup-cover' });
    const done = (v) => { if (popupClose !== done) return; popupClose = null; cover.remove(); removeEventListener('keydown', key, true); resolve(v == null ? null : input ? { value: v, text: field.value } : v); };
    const key = (e) => { if (e.key === 'Escape') { e.stopPropagation(); done(null); } else if (e.key === 'Enter' && field) { e.preventDefault(); done(buttons.find((b) => b.primary)?.value ?? true); } };
    const box = el('div', { class: 'popup', role: 'dialog', 'aria-modal': 'true', 'aria-label': title },
      title ? el('h3', {}, title) : null,
      message ? el('p', {}, message) : null,
      field,
      el('div', { class: 'popup-buttons' }, ...buttons.map((b) => el('button', { type: 'button', class: `popup-button${b.primary ? ' primary' : ''}${b.danger ? ' danger' : ''}`, onclick: () => done(b.value) }, b.label))));
    cover.append(box);
    cover.addEventListener('pointerdown', (e) => { if (e.target === cover) done(null); });
    document.body.append(cover);
    popupClose = done;
    addEventListener('keydown', key, true);
    (field || box.querySelector('.primary') || box.querySelector('button'))?.focus();
    if (field) field.select();
  });
}
/** Asks for text (a name): resolves with it trimmed, or null. */
export async function ask(title, value, { action = 'Save', placeholder = '' } = {}) {
  const r = await dialog({ title, input: { value, placeholder }, buttons: [{ label: 'Cancel', value: null }, { label: action, primary: true, value: true }] });
  const text = r?.text?.trim();
  return text ? text : null;
}
/** Asks to confirm: resolves true or false. */
export async function confirmPopup(title, action, { message, danger = false } = {}) {
  return (await dialog({ title, message, buttons: [{ label: 'Cancel', value: null }, { label: action, primary: !danger, danger, value: true }] })) === true;
}
/** Shows text to copy (where the clipboard cannot be used). */
export function showText(title, text) {
  return dialog({ title, input: { value: text }, buttons: [{ label: 'Done', primary: true, value: true }] });
}
/** The ⋯ menu: [{label, danger, action}] under `anchor`. */
/** A small menu under [anchor] (above it when there is no room); its right edge on the
 * anchor's, or its left with [alignStart]. A tap elsewhere closes it. */
export function menu(anchor, items, { alignStart = false } = {}) {
  popupClose?.(null);
  const cover = el('div', { class: 'popup-cover menu-cover' });
  const done = () => { if (popupClose !== done) return; popupClose = null; cover.remove(); removeEventListener('keydown', key, true); anchor.focus?.(); };
  const key = (e) => { if (e.key === 'Escape') { e.stopPropagation(); done(); } };
  // Items: {label, action, danger?, icon? (an icon name or a node), divider? (a line above it)}.
  const list = el('div', { class: 'popup-menu', role: 'menu' }, ...items.flatMap((it) => [
    it.divider ? el('hr', { class: 'menu-line', 'aria-hidden': 'true' }) : null,
    el('button', { type: 'button', role: 'menuitem', class: [it.danger ? 'danger' : '', it.icon ? 'with-icon' : ''].join(' ').trim() || null, onclick: () => { done(); it.action(); } }, it.icon ? (typeof it.icon === 'string' ? icon(it.icon, 20) : it.icon) : null, it.label)]).filter(Boolean));
  cover.append(list);
  cover.addEventListener('pointerdown', (e) => { if (e.target === cover) done(); });
  document.body.append(cover);
  const r = anchor.getBoundingClientRect(), w = list.offsetWidth, h = list.offsetHeight;
  list.style.left = `${Math.max(8, Math.min(innerWidth - w - 8, alignStart ? r.left : r.right - w))}px`;
  list.style.top = `${r.bottom + 4 + h > innerHeight - 8 ? Math.max(8, r.top - h - 4) : r.bottom + 4}px`;
  popupClose = done;
  addEventListener('keydown', key, true);
  list.querySelector('button')?.focus();
}

/** Saves [text] as a file. */
export function download(name, text, type) {
  const url = URL.createObjectURL(new Blob([text], { type }));
  const a = el('a', { href: url, download: name });
  document.body.append(a); a.click(); a.remove();
  setTimeout(() => URL.revokeObjectURL(url), 60000);
}

export function debounce(fn, ms) {
  let t = 0;
  return (...a) => { clearTimeout(t); t = setTimeout(() => fn(...a), ms); };
}

/** Escape text for attribute/HTML use. */
export const escape = (s) => String(s ?? '').replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[c]);

/** Metres per CSS pixel at a latitude and zoom (512-pixel tiles, as MapLibre). */
export const metresPerPixel = (lat, zoom) => (40_075_016.686 * Math.cos((lat * Math.PI) / 180)) / (512 * 2 ** zoom);
