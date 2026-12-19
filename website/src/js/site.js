// The pages' small behaviour: app links that do not exist yet read "coming soon",
// the folded privacy policy and credits open when linked to, and the "Get notified"
// form (worker/notify.js).
const unfold = () => {
  const target = location.hash && document.getElementById(location.hash.slice(1));
  const fold = target && (target.matches('details') ? target : target.querySelector(':scope > .narrow > details.legal'));
  if (fold) { fold.open = true; target.scrollIntoView(); }
};
addEventListener('hashchange', unfold);
unfold();
for (const link of document.querySelectorAll('[data-beta], [data-play]')) {
  const href = link.getAttribute('href');
  if (!href) {
    link.setAttribute('aria-disabled', 'true');
    link.removeAttribute('href');
    link.textContent = link.hasAttribute('data-play') ? 'Google Play – coming soon' : 'Beta – opening soon';
  }
}
for (const form of document.querySelectorAll('[data-notify]')) {
  const status = form.querySelector('.notify-status');
  form.addEventListener('submit', async (e) => {
    e.preventDefault();
    const data = Object.fromEntries(new FormData(form));
    if (!/^[^\s@]+@[^\s@]+\.[^\s@]{2,}$/.test(String(data.email || '').trim())) { status.textContent = 'Enter your email address.'; return; }
    const button = form.querySelector('button'); button.disabled = true; status.textContent = 'Sending…';
    try {
      const r = await fetch('/api/notify', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(data) });
      if (r.ok) { form.reset(); status.textContent = "Thanks – we'll email you when it's ready."; }
      else status.textContent = (await r.json().catch(() => null))?.error || 'That did not work. Try again later.';
    } catch { status.textContent = 'That did not work. Check your connection.'; }
    button.disabled = false;
  });
}

// The app previews, on every screen: one in the middle, a smaller faded one either side
// (going round, so there is always one each side); the arrows, dots, keys, a swipe or a side
// one move it. (Every width now: on phones too, the neighbours peeking in at the edges.)
const wide = matchMedia('all');
for (const carousel of document.querySelectorAll('[data-carousel]')) {
  const track = carousel.querySelector('.trio'), slides = [...track.children];
  const dots = carousel.querySelector('.carousel-dots'), [prev, next] = carousel.querySelectorAll('.carousel-arrow');
  let at = Math.max(0, slides.findIndex((f) => f.hasAttribute("data-start"))); // the one marked data-start opens in the middle
  const n = slides.length;
  const place = () => {
    if (!carousel.classList.contains('cover')) return;
    const w = slides[0].offsetWidth;
    slides.forEach((f, i) => {
      let d = ((i - at) % n + n) % n; if (d > n / 2) d -= n;
      const a = Math.abs(d);
      // Side ones: three quarters the size, their inner edge tucked behind the middle one.
      const scale = a === 0 ? 1 : a === 1 ? 0.78 : 0.6;
      const x = d === 0 ? 0 : Math.sign(d) * (w * 0.5 + w * scale * 0.5 - w * 0.1 + (a - 1) * w * 0.5);
      f.style.transform = `translateX(${x}px) scale(${scale})`;
      f.style.transformOrigin = '50% 40%';
      f.style.opacity = a === 0 ? 1 : a === 1 ? 0.45 : 0;
      f.style.zIndex = String(10 - a);
      f.style.visibility = a > 1 ? 'hidden' : 'visible';
      f.classList.toggle('on', a === 0);
      f.setAttribute('aria-hidden', String(a !== 0));
    });
    [...dots.children].forEach((d, k) => d.classList.toggle('on', k === at));
    prev.disabled = false; next.disabled = false;
    // The stage as tall as the middle preview with its words.
    track.style.setProperty('--stage', `${slides[at].offsetHeight + 8}px`);
  };
  const go = (i) => { at = (i % n + n) % n; place(); };
  const setup = () => {
    carousel.classList.toggle('cover', wide.matches);
    if (wide.matches) { track.scrollLeft = 0; place(); }
    else slides.forEach((f) => { f.removeAttribute('style'); f.classList.remove('on'); f.removeAttribute('aria-hidden'); });
  };
  // A swipe across the middle one: the next or the one before (a mostly-sideways drag of
  // 40 px or more; up and down still scroll the page).
  let swipe = null, swiped = false;
  track.addEventListener('pointerdown', (e) => { if (wide.matches && e.isPrimary) { swipe = { x: e.clientX, y: e.clientY }; swiped = false; } });
  track.addEventListener('pointerup', (e) => {
    if (!swipe) return;
    const dx = e.clientX - swipe.x, dy = e.clientY - swipe.y;
    swipe = null;
    if (Math.abs(dx) >= 40 && Math.abs(dx) > Math.abs(dy) * 1.2) { swiped = true; go(at + (dx < 0 ? 1 : -1)); }
  });
  track.addEventListener('pointercancel', () => { swipe = null; });
  carousel.addEventListener('click', (e) => {
    if (!wide.matches) return;
    // The click that ends a swipe does not also pick a side one.
    if (swiped) { swiped = false; e.preventDefault(); e.stopImmediatePropagation(); return; }
    const f = e.target.closest('.trio > figure');
    if (f && !f.classList.contains('on')) { e.preventDefault(); go(slides.indexOf(f)); return; }
    const b = e.target.closest('.carousel-arrow');
    if (b) { e.stopImmediatePropagation(); go(at + Number(b.dataset.dir)); return; }
    const dot = e.target.closest('.carousel-dots span');
    if (dot) go([...dots.children].indexOf(dot));
  }, true);
  track.addEventListener('keydown', (e) => { if (wide.matches && (e.key === 'ArrowRight' || e.key === 'ArrowLeft')) { e.preventDefault(); e.stopImmediatePropagation(); go(at + (e.key === 'ArrowRight' ? 1 : -1)); } }, true);
  carousel._cover = { setup, place };
}

// The app previews on phones: one at a time, with arrows and dots (site.css, max-width 600px).
for (const carousel of document.querySelectorAll('[data-carousel]')) {
  const track = carousel.querySelector('.trio');
  const slides = [...track.children];
  const dots = carousel.querySelector('.carousel-dots');
  for (let i = 0; i < slides.length; i++) dots.append(document.createElement('span'));
  const [prev, next] = carousel.querySelectorAll('.carousel-arrow');
  const current = () => Math.round(track.scrollLeft / Math.max(1, track.clientWidth));
  const show = () => {
    if (carousel.classList.contains('cover')) return;
    const i = current();
    [...dots.children].forEach((d, k) => d.classList.toggle('on', k === i));
    prev.disabled = i <= 0; next.disabled = i >= slides.length - 1;
  };
  const go = (i) => {
    i = Math.max(0, Math.min(slides.length - 1, i));
    track.scrollTo({ left: slides[i].offsetLeft - slides[0].offsetLeft, behavior: matchMedia('(prefers-reduced-motion: reduce)').matches ? 'auto' : 'smooth' });
  };
  for (const b of [prev, next]) b.addEventListener('click', () => go(current() + Number(b.dataset.dir)));
  track.addEventListener('keydown', (e) => { if (e.key === 'ArrowRight' || e.key === 'ArrowLeft') { e.preventDefault(); go(current() + (e.key === 'ArrowRight' ? 1 : -1)); } });
  track.addEventListener('scroll', show, { passive: true });
  addEventListener('resize', show);
  show();
  const cover = carousel._cover;
  if (cover) { cover.setup(); wide.addEventListener('change', () => { cover.setup(); show(); }); addEventListener('resize', cover.place); addEventListener('load', cover.place); }
}
