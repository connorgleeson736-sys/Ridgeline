// The bottom sheet, as the app's NativeSheet: a grip with × at the top right,
// four stops on a phone (peek: the handle only, compact, expanded and full); tap the grip to
// go up a stop (from full, back to compact), or drag it to the nearest.
import { el, store, backTo } from './ui.js';

export class Sheet {
  constructor(root, { onClose = () => {} } = {}) {
    this.root = root;
    this.onClose = onClose;
    this.back = el('button', { class: 'back', type: 'button', hidden: true }, '');
    this.closeButton = el('button', { class: 'close', type: 'button', 'aria-label': 'Close' }, '×');
    this.grip = el('div', { class: 'grip', role: 'button', tabindex: 0, 'aria-label': 'Resize panel' }, this.back, this.closeButton);
    // On a place's own page (lib/seo-pages.mjs) the panel's title is the page's heading.
    this.title = el(document.body.dataset.open ? 'h1' : 'h2', { class: 'sheet-title', id: 'sheet-title' });
    this.subtitle = el('p', { class: 'sheet-subtitle' });
    // A small photo in the corner (the app's 56 dp thumbnail).
    this.photo = el('img', { class: 'thumb', alt: '', hidden: true, decoding: 'async', referrerpolicy: 'no-referrer', onerror: () => { this.photo.hidden = true; } });
    // Beside the title, on the right: a panel's own control (Te Araroa's direction).
    this.aside = el('div', { class: 'sheet-aside' });
    // A symbol before the title (a waypoint's, as in the app's waypoint bar).
    this.icon = el('span', { class: 'title-icon', hidden: true, 'aria-hidden': 'true' });
    this.head = el('header', { class: 'sheet-head' }, this.icon, this.photo, el('div', { class: 'sheet-heading' }, this.title, this.subtitle), this.aside);
    this.body = el('div', { class: 'sheet-body' });
    root.append(this.grip, this.head, this.body);
    root.setAttribute('role', 'dialog');
    root.setAttribute('aria-labelledby', 'sheet-title');
    root.tabIndex = -1;
    this.closeButton.addEventListener('click', (e) => { e.stopPropagation(); this.close(); });
    this.back.addEventListener('click', (e) => { e.stopPropagation(); this.pop(); });
    this.grip.addEventListener('keydown', (e) => { if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); this.toggle(); } });
    this.stack = [];
    this.token = 0;
    // A page's own text (a walk, hut or Te Araroa page: lib/seo-pages.mjs), kept last in
    // its place's panel however the panel fills itself in.
    this.extra = null; this.extraPanel = null; this.extraTest = null;
    new MutationObserver(() => this.syncExtra()).observe(this.body, { childList: true });
    this.dragging();
    this.card();
    this.keyboard();
  }
  /** Typing in a box on a phone, as the app's bars: the sheet opens to its top stop and keeps its
   * foot at the screen's foot, so its paper runs on behind the keyboard (no gap at the keyboard's
   * rounded corners), and the box scrolls to just above the keyboard. Nothing else moves. */
  keyboard() {
    const phone = matchMedia('(max-width: 799.98px)');
    const typed = (t) => t instanceof HTMLElement && t.matches('input:not([type=range]):not([type=checkbox]):not([type=radio]):not([type=file]), textarea, [contenteditable]');
    const vv = window.visualViewport;
    const update = () => {
      const on = phone.matches && this.isOpen && this.root.contains(document.activeElement) && typed(document.activeElement);
      // Safari lays the keyboard over the page; Chrome (resizes-content) shrinks the page instead.
      const kb = on && vv ? Math.max(0, Math.round(innerHeight - vv.height - vv.offsetTop)) : 0;
      this.root.classList.toggle('typing', on);
      this.root.style.setProperty('--kb', `${kb}px`);
      if (on) requestAnimationFrame(() => document.activeElement?.scrollIntoView?.({ block: 'nearest' }));
    };
    this.root.addEventListener('focusin', () => setTimeout(update, 60));
    this.root.addEventListener('focusout', () => setTimeout(update, 60));
    vv?.addEventListener('resize', update);
  }
  get isOpen() { return !this.root.hidden && !this.closing; }
  /** Slides the panel in from the foot of the screen (show) or out to it (close), as the
   * apps' bars (SheetMotion: 0.22 s, slowing to a stop); onMove each frame, so the map's
   * centre and scale bar ride with it. On computers the card rises a little and fades in. */
  slide(entering, done) {
    this.motion?.cancel(); this.motion = null;
    const still = matchMedia('(prefers-reduced-motion: reduce)').matches;
    if (still || !this.root.animate) { done?.(); this.onMove?.(); return; }
    const wide = matchMedia('(min-width: 800px)').matches;
    const away = wide ? { transform: 'translateY(12px)', opacity: 0 } : { transform: 'translateY(100%)' };
    const here = wide ? { transform: 'none', opacity: 1 } : { transform: 'none' };
    const a = this.root.animate(entering ? [away, here] : [here, away],
      { duration: wide ? 160 : 220, easing: entering ? 'cubic-bezier(.2, .7, .3, 1)' : 'cubic-bezier(.4, 0, .8, .4)', fill: entering ? 'none' : 'forwards' });
    this.motion = a;
    const tick = () => { if (this.motion !== a) return; this.onMove?.(); requestAnimationFrame(tick); };
    requestAnimationFrame(tick);
    a.onfinish = () => { if (this.motion !== a) return; this.motion = null; done?.(); a.cancel(); this.onMove?.(); };
  }
  /** Shows a panel: {kind, title, subtitle, size, render(body, alive) → cleanup}. `push`: Back returns here. */
  open(panel, { push = false } = {}) {
    const cur = this.isOpen ? this.current : null;
    // Opened straight from another panel (a track tapped with a route open): Back
    // returns to it. The same panel shown again (a route redrawn) keeps the way back.
    const same = cur && cur.kind === panel.kind && (cur.title || '') === (panel.title || '');
    // A route panel whose route is gone is not gone back to.
    if (cur && (push || !same) && !(cur.keep && !cur.keep())) { this.stack.push(cur); if (this.stack.length > 12) this.stack.shift(); }
    else if (!cur) this.stack = [];
    this.show(panel);
  }
  /** Shows a panel with Back leading to `back` (not shown first): a Te Araroa section
   * opened from the map, Back to the trail. */
  openWithBack(panel, back) {
    this.stack = [back];
    this.show(panel);
  }
  /** `restored`: shown again by Back; panels then leave the map's view as it is. */
  show(panel, { restored = false } = {}) {
    this.cleanup?.();
    this.cleanup = null;
    this.current = panel;
    const token = ++this.token;
    this.title.textContent = panel.title || '';
    this.subtitle.textContent = panel.subtitle || '';
    this.subtitle.hidden = !panel.subtitle;
    this.head.hidden = !panel.title;
    this.photo.hidden = true; this.photo.removeAttribute('src');
    this.icon.replaceChildren(...(panel.icon ? [panel.icon()] : [])); this.icon.hidden = !panel.icon;
    this.aside.replaceChildren();
    this.back.hidden = !this.stack.length;
    // A waypoint's Back sits beside its name (the app's); elsewhere, in the grip.
    if (panel.kind === 'waypoint' && this.stack.length) this.head.prepend(this.back);
    else if (this.back.parentNode !== this.grip) this.grip.prepend(this.back);
    const prev = this.stack[this.stack.length - 1];
    backTo(this.back, prev?.backLabel || prev?.title);
    this.body.replaceChildren();
    this.body.scrollTop = 0;
    // Hidden (or sliding away): it slides in; already up, the new panel takes its place.
    const entering = this.root.hidden || this.closing;
    if (this.root.hidden) this.raise?.();
    this.closing = false;
    this.root.hidden = false;
    this.root.dataset.kind = panel.kind || '';
    // Left at full, the next panel stays full.
    this.size(panel.size || (this.root.dataset.size === 'full' && this.isOpen ? 'full' : 'expanded'));
    document.body.classList.add('sheet-open');
    const r = panel.render?.(this.body, () => token === this.token, { restored });
    if (typeof r === 'function') this.cleanup = r;
    // A panel that adds nothing of its own (a region's: its page's text is all of it)
    // changes no children for the observer: take the page's text now.
    this.syncExtra();
    if (entering) this.slide(true); else if (this.motion) { this.motion.cancel(); this.motion = null; }
    requestAnimationFrame(() => this.root.focus({ preventScroll: true }));
  }
  /** Keeps `node` at the end of the first panel `test` accepts (and of it alone). */
  attachExtra(node, test) { this.extra = node; this.extraTest = test; if (this.isOpen && test(this.current)) this.extraPanel = this.current; this.syncExtra(); }
  syncExtra() {
    if (!this.extra) return;
    if (!this.extraPanel && this.current && this.extraTest?.(this.current)) this.extraPanel = this.current;
    if (this.current === this.extraPanel && this.isOpen) { if (this.body.lastChild !== this.extra) this.body.append(this.extra); }
    else if (this.extra.parentNode === this.body) this.extra.remove();
  }
  setTitle(title, subtitle) {
    // The panel keeps its title as loaded (Back to it names it).
    if (title != null) { this.title.textContent = title; this.head.hidden = !title; if (this.current && title) this.current.title = title; }
    if (subtitle != null) { this.subtitle.textContent = subtitle; this.subtitle.hidden = !subtitle; }
  }
  /** Puts a control beside the title (replacing any there). */
  setAside(node) { this.aside.replaceChildren(...(node ? [node] : [])); }
  setPhoto(src, alt = '') {
    if (!src || !/^https:\/\//.test(src)) { this.photo.hidden = true; return; }
    this.photo.alt = alt; this.photo.src = src; this.photo.hidden = false;
  }
  pop() { const prev = this.stack.pop(); if (prev) this.show(prev, { restored: true }); else this.close(); }
  close() {
    if (this.root.hidden || this.closing) return;
    // A panel opened over one that stays (an open route, its keep()): × goes back to it.
    const at = this.stack.findLastIndex((p) => p.keep?.());
    if (at >= 0 && this.current !== this.stack[at]) {
      const base = this.stack[at];
      this.stack = this.stack.slice(0, at);
      this.show(base, { restored: true });
      return;
    }
    this.token++;
    this.cleanup?.();
    this.cleanup = null;
    this.current = null;
    this.stack = [];
    this.closing = true;
    document.body.classList.remove('sheet-open');
    this.slide(false, () => { if (this.closing) { this.closing = false; this.root.hidden = true; } });
    this.onClose();
  }
  /** compact, expanded, full, or fit (its content's height: the field tools' bars). */
  size(s) { this.root.dataset.size = s; this.applyCard?.(); this.onSize?.(s); }
  toggle() { if (this.root.dataset.size === 'fit') return; this.size({ peek: 'compact', compact: 'expanded', expanded: 'full' }[this.root.dataset.size] || 'compact'); }
  /** On computers: a floating card moved by its top bar and resized from its
   * edges and corners, kept where it was left (position and size remembered). */
  card() {
    const wide = matchMedia('(min-width: 800px)');
    const root = this.root;
    const handles = ['e', 'w', 's', 'n', 'se', 'sw', 'ne', 'nw'].map((d) => el('div', { class: `resize resize-${d}`, 'data-dir': d, 'aria-hidden': 'true' }));
    root.append(...handles);
    let box = store.get('card', null);
    // Dragged down past the window's foot (low): its size stays and the rest slides out of
    // sight, down to its top bar and name. It stays there while other panels take its place;
    // opened again after it was closed, it stands whole on the window's foot (foot).
    const BAR = 66;
    let low = false, foot = false;
    this.raise = () => { low = false; foot = !!box && box.y > innerHeight - 232; };
    const clamp = (b) => {
      const w = Math.min(Math.max(320, b.w), innerWidth - 24), h = b.h == null ? null : Math.min(Math.max(220, b.h), innerHeight - 24);
      // A card sized to its content (a waypoint's, the ruler's) is kept on screen by its own
      // height, not the height saved for the larger panels (which pinned it near the top).
      const tall = root.dataset.size === 'fit' ? Math.min(root.offsetHeight || 220, innerHeight - 24) : h ?? 220;
      return { x: Math.min(Math.max(12, b.x), innerWidth - w - 12), y: Math.min(Math.max(12, b.y), low ? innerHeight - BAR : innerHeight - tall - 12), w, h };
    };
    const apply = () => {
      if (!wide.matches || !box) { for (const k of ['left', 'top', 'width', 'height', 'bottom', 'maxHeight']) root.style[k] = ''; return; }
      if (foot && (box.h == null || root.dataset.size === 'fit')) {
        const b = clamp(box);
        Object.assign(root.style, { left: `${b.x}px`, top: 'auto', bottom: '12px', width: `${b.w}px`, height: '', maxHeight: `${innerHeight - 120}px` });
        return;
      }
      box = clamp(box);
      // A bar sized to its content (a waypoint, the ruler) keeps the card's place, not its height.
      const h = root.dataset.size === 'fit' ? null : box.h;
      Object.assign(root.style, { left: `${box.x}px`, top: `${box.y}px`, bottom: 'auto', width: `${box.w}px`, height: h == null ? '' : `${h}px`, maxHeight: h != null ? '' : low ? `${innerHeight - 120}px` : `${innerHeight - box.y - 12}px` });
    };
    this.applyCard = apply;
    addEventListener('resize', apply);
    wide.addEventListener('change', apply);
    let start = null;
    const down = (e, mode) => {
      if (!wide.matches || e.button !== 0) return;
      const r = root.getBoundingClientRect();
      start = { mode, x: e.clientX, y: e.clientY, r: { x: r.left, y: r.top, w: r.width, h: r.height } };
      e.target.setPointerCapture(e.pointerId);
      e.preventDefault();
      document.body.classList.add(mode === 'move' ? 'card-moving' : 'card-resizing');
    };
    const move = (e) => {
      if (!start) return;
      const dx = e.clientX - start.x, dy = e.clientY - start.y, r = start.r;
      if (start.mode === 'move') box = { x: r.x + dx, y: r.y + dy, w: r.w, h: box?.h ?? null };
      else {
        const d = start.mode;
        let { x, y, w, h } = r;
        if (d.includes('e')) w = r.w + dx;
        if (d.includes('w')) { w = r.w - dx; x = r.x + dx; }
        if (d.includes('s')) h = r.h + dy;
        if (d.includes('n')) { h = r.h - dy; y = r.y + dy; }
        // Only a vertical resize fixes the height; widening alone keeps it fitting its content.
        box = { x, y, w, h: /[ns]/.test(d) ? h : box?.h ?? null };
      }
      const tall = start.mode === 'move' ? r.h : box.h ?? r.h;
      low = box.y + tall > innerHeight - 12; foot = false;
      apply();
    };
    const up = () => { if (!start) return; start = null; document.body.classList.remove('card-moving', 'card-resizing'); store.set('card', box); };
    for (const t of [this.grip, this.head]) t.addEventListener('pointerdown', (e) => { if (!e.target.closest('button')) down(e, 'move'); });
    for (const h of handles) h.addEventListener('pointerdown', (e) => down(e, h.dataset.dir));
    root.addEventListener('pointermove', move);
    root.addEventListener('pointerup', up);
    root.addEventListener('pointercancel', up);
    // Double-click the top bar: back to the default place and size.
    this.grip.addEventListener('dblclick', () => { if (!wide.matches) return; box = null; low = foot = false; store.set('card', null); apply(); });
    apply();
  }
  /** Drag the sheet between its stops by its grip or its title area (the app's
   * drag zone); a tap goes up one. A swipe of 30 px goes to the next stop that way;
   * a longer drag settles at the nearest, so one drag reaches the foot of the screen. */
  dragging() {
    let start = null;
    const PEEK = 34;
    const STOPS = ['peek', 'compact', 'expanded', 'full'];
    const down = (e) => {
      // A sheet sized to its content (a waypoint's) stays put.
      if (this.root.dataset.size === 'fit' || e.target.closest('button, a, input, select, textarea, [role=switch], .switch') || matchMedia('(min-width: 800px)').matches) return;
      start = { y: e.clientY, h: this.root.getBoundingClientRect().height, at: STOPS.indexOf(this.root.dataset.size) };
      e.currentTarget.setPointerCapture(e.pointerId);
      this.root.classList.add('dragging');
    };
    const move = (e) => {
      if (!start) return;
      this.root.style.height = `${Math.max(PEEK, Math.min(innerHeight - 60, start.h - (e.clientY - start.y)))}px`;
    };
    const up = (e) => {
      if (!start) return;
      const moved = e.clientY - start.y, h = start.h - moved;
      this.root.classList.remove('dragging');
      this.root.style.height = '';
      // The lowest stop: the handle only, as the app's bars (a short drag below compact).
      const compact = parseFloat(getComputedStyle(this.root).getPropertyValue('--compact')) || 116;
      const nearest = h < (PEEK + compact) / 2 ? 0 : h < innerHeight * 0.32 ? 1 : h < innerHeight * 0.72 ? 2 : 3;
      const at = start.at < 0 ? nearest : start.at;
      if (Math.abs(moved) < 6) { if (e.type === 'pointerup') this.toggle(); }
      else if (moved < -30) this.size(STOPS[Math.min(3, Math.max(at + 1, nearest))]);
      else if (moved > 30) this.size(STOPS[Math.max(0, Math.min(at - 1, nearest))]);
      else this.size(STOPS[nearest]);
      start = null;
    };
    // Parts of the body marked data-drag (a route's stats) drag it as well.
    this.body.addEventListener('pointerdown', (e) => { if (e.target.closest('[data-drag]')) down(e); });
    this.body.addEventListener('pointermove', move);
    this.body.addEventListener('pointerup', up);
    this.body.addEventListener('pointercancel', up);
    for (const t of [this.grip, this.head]) {
      t.addEventListener('pointerdown', down);
      t.addEventListener('pointermove', move);
      t.addEventListener('pointerup', up);
      t.addEventListener('pointercancel', up);
    }
  }
}
