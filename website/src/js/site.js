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

// The app previews on phones: one at a time, with arrows and dots (site.css, max-width 600px).
for (const carousel of document.querySelectorAll('[data-carousel]')) {
  const track = carousel.querySelector('.trio');
  const slides = [...track.children];
  const dots = carousel.querySelector('.carousel-dots');
  for (let i = 0; i < slides.length; i++) dots.append(document.createElement('span'));
  const [prev, next] = carousel.querySelectorAll('.carousel-arrow');
  const current = () => Math.round(track.scrollLeft / Math.max(1, track.clientWidth));
  const show = () => {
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
}
