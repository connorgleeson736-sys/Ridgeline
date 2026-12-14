// Laptop trackpads. MapLibre zooms on every scroll, so on a trackpad a two-finger
// swipe zoomed and the map could only be moved by pressing down and dragging, and
// tilted only by a right-button drag. Here, on a trackpad:
//   two fingers: move the map; pinch: zoom (MapLibre, as before);
//   Shift + two fingers: up and down tilts, left and right turns;
//   Safari's two-finger rotate turns the map.
// A mouse wheel still zooms. The compass can also be dragged: up and down tilts,
// left and right turns (a click still turns to north).

const GAP = 250;            // ms without wheel events that ends a gesture
const TILT = 0.25, TURN = 0.25; // degrees per pixel of finger travel

/** Whether this wheel event comes from a trackpad's two-finger scroll, not a mouse wheel. */
export function fromTrackpad(e) {
  if (e.deltaMode !== 0) return false;             // lines or pages: a mouse wheel
  if (e.deltaX !== 0 && e.deltaY !== 0) return true; // both ways at once: fingers
  if (e.deltaX !== 0 && !e.shiftKey) return true;  // sideways movement: fingers
  // Shift + a mouse wheel arrives sideways on Windows and Linux: judge the axis that moved.
  const d = e.deltaY || e.deltaX, wd = e.wheelDeltaY || e.wheelDeltaX;
  // A Mac mouse wheel's step (as MapLibre tells them apart).
  if (d !== 0 && d % 4.000244140625 === 0) return false;
  // Chrome, Edge and Safari: a mouse wheel moves in notches of 120.
  if (typeof wd === 'number' && wd !== 0) return wd % 120 !== 0;
  return Math.abs(d) < 40;                         // Firefox: small steps are fingers
}

export function attach(map, { compass, toast, store }) {
  const box = map.getContainer();
  const mac = /Mac|iPhone|iPad/.test(navigator.platform || navigator.userAgent);
  let gesture = null, last = 0;
  // Capture phase on the map's element: a trackpad gesture never reaches MapLibre's
  // own wheel handler (which would zoom); a mouse wheel and a pinch (ctrlKey) do.
  box.addEventListener('wheel', (e) => {
    if (e.ctrlKey || e.metaKey) { gesture = null; return; } // pinch: MapLibre zooms
    const now = e.timeStamp || performance.now();
    if (!gesture || now - last > GAP) gesture = fromTrackpad(e) ? 'trackpad' : 'mouse';
    last = now;
    if (gesture !== 'trackpad') return;
    e.preventDefault();
    e.stopPropagation();
    hint();
    if (e.shiftKey) {
      // Windows and Linux browsers hand Shift + a vertical scroll over as a sideways one.
      const up = mac ? e.deltaY : e.deltaX || e.deltaY, side = mac ? e.deltaX : e.deltaX ? e.deltaY : 0;
      map.stop();
      map.jumpTo({ pitch: map.getPitch() + up * TILT, bearing: map.getBearing() - side * TURN }, { originalEvent: e });
    } else {
      map.panBy([e.deltaX, e.deltaY], { animate: false }, { originalEvent: e });
    }
  }, { capture: true, passive: false });

  // Safari's rotate gesture (two fingers turning on the trackpad). Its pinch arrives
  // as ctrlKey wheel events too, which MapLibre zooms with, so only the turn is used.
  // On an iPhone or iPad the same events come from fingers on the screen, which
  // MapLibre's own touch handler already pinches and turns (as on Android): there the
  // turn is left alone, since jumpTo stops MapLibre's handlers and so cut the pinch off.
  // preventDefault still keeps Safari from zooming the page itself.
  let startBearing = 0, touches = 0;
  const count = (e) => { touches = e.touches.length; };
  for (const t of ['touchstart', 'touchend', 'touchcancel']) box.addEventListener(t, count, { capture: true, passive: true });
  box.addEventListener('gesturestart', (e) => { e.preventDefault(); startBearing = map.getBearing(); });
  box.addEventListener('gesturechange', (e) => {
    e.preventDefault();
    if (touches > 0) return;
    if (Math.abs(e.rotation) > 2) map.jumpTo({ bearing: startBearing - e.rotation }, { originalEvent: e });
  });
  box.addEventListener('gestureend', (e) => e.preventDefault());

  // Once, the first time a trackpad moves the map: how to tilt and turn.
  let told = store.get('trackpadHint', false);
  function hint() {
    if (told) return;
    told = true;
    store.set('trackpadHint', true);
    toast('Two fingers move the map and pinching zooms. Hold Shift and move two fingers to tilt and turn.', 6000);
  }

  // Dragging the compass tilts (up and down) and turns (left and right).
  if (compass) {
    let drag = null, dragged = false;
    compass.style.touchAction = 'none';
    // A drag is not a click: keep the bearing it was turned to.
    compass.addEventListener('click', (e) => { if (dragged) { dragged = false; e.stopImmediatePropagation(); e.preventDefault(); } }, { capture: true });
    compass.addEventListener('pointerdown', (e) => {
      if (e.button !== 0) return;
      dragged = false;
      drag = { id: e.pointerId, x: e.clientX, y: e.clientY, moved: false };
      compass.setPointerCapture(e.pointerId);
    });
    compass.addEventListener('pointermove', (e) => {
      if (!drag || e.pointerId !== drag.id) return;
      const dx = e.clientX - drag.x, dy = e.clientY - drag.y;
      if (!drag.moved && Math.hypot(dx, dy) < 4) return;
      drag.moved = true;
      drag.x = e.clientX; drag.y = e.clientY;
      map.stop();
      map.jumpTo({ pitch: map.getPitch() - dy * 0.5, bearing: map.getBearing() + dx * 0.8 }, { originalEvent: e });
    });
    const end = (e) => {
      if (!drag || e.pointerId !== drag.id) return;
      dragged = drag.moved;
      drag = null;
    };
    compass.addEventListener('pointerup', end);
    compass.addEventListener('pointercancel', (e) => { if (drag && e.pointerId === drag.id) drag = null; });
  }
}
