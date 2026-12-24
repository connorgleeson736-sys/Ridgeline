// Laptop trackpads. MapLibre zooms on every scroll, so on a trackpad a two-finger
// swipe zoomed and the map could only be moved by pressing down and dragging, and
// tilted only by a right-button drag. Here, on a trackpad:
//   two fingers: move the map; pinch: zoom, as far as the fingers spread;
//   Shift + two fingers: up and down tilts, left and right turns;
//   Safari's two-finger rotate turns the map.
// A mouse wheel still zooms. The compass can also be dragged: up and down tilts,
// left and right turns (a click still turns to north).

const GAP = 250;            // ms without wheel events that ends a gesture
const TILT = 0.25, TURN = 0.25; // degrees per pixel of finger travel
// A trackpad pinch: Chrome, Edge and Firefox send it as Ctrl + wheel (deltaY about
// -100 × ln(scale) per step), which MapLibre zooms with, keeping the ground under the
// pointer in place over hills. Its rate (0.01) zoomed well short of the fingers' spread.
const PINCH_RATE = 0.028;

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

export function attach(map, { compass, toast, store, tilts = () => true }) {
  const box = map.getContainer();
  const mac = /Mac|iPhone|iPad/.test(navigator.platform || navigator.userAgent);
  let gesture = null, last = 0, safariPinch = false;
  map.scrollZoom.setZoomRate(PINCH_RATE);
  // A pinch handed to MapLibre as Ctrl + wheel steps under 4 px, which it always takes
  // for a trackpad's (a larger first step can be taken for a mouse wheel's, which zooms
  // far less). Safari's pinch comes this way too, from its gesture events.
  const ours = new WeakSet();
  const pinchStep = (e, d) => {
    const n = Math.ceil(Math.abs(d) / 3.9);
    for (let i = 0; i < n; i++) {
      const w = new WheelEvent('wheel', { deltaY: d / n, deltaMode: 0, ctrlKey: true, clientX: e.clientX, clientY: e.clientY, bubbles: true, cancelable: true });
      ours.add(w);
      map.getCanvas().dispatchEvent(w);
    }
  };
  // Capture phase on the map's element: a trackpad gesture never reaches MapLibre's
  // own wheel handler (which would zoom); a mouse wheel and a pinch (ctrlKey) do.
  box.addEventListener('wheel', (e) => {
    if (ours.has(e)) return;
    if (e.ctrlKey || e.metaKey) {
      gesture = null;
      // Safari's pinch is read from its gesture events below; any wheel copy is dropped.
      if (safariPinch && e.ctrlKey) { e.preventDefault(); e.stopPropagation(); return; }
      if (e.ctrlKey && Math.abs(e.deltaY) >= 4 && fromTrackpad(e)) {
        e.preventDefault(); e.stopPropagation();
        pinchStep(e, e.deltaY);
      }
      return;                          // a pinch: MapLibre zooms (a mouse wheel with Ctrl too)
    }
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
      // The camera keeps its height while the fingers move, as a drag does: re-reading the
      // ground's height under the middle each step made the map seem to zoom in and out
      // over ridges and valleys.
      map.panBy([e.deltaX, e.deltaY], { animate: false, freezeElevation: true }, { originalEvent: e });
    }
  }, { capture: true, passive: false });

  // Safari's trackpad gestures: a pinch zooms and two fingers turning turn the map, read
  // from Safari's own gesture events (with them taken, the pinch did not zoom the map;
  // any Ctrl + wheel copy of it is dropped above). On an iPhone or iPad the same events
  // come from fingers on the screen, which MapLibre's own touch handler already pinches
  // and turns (as on Android): there they are left alone, since moving the map here
  // stops MapLibre's handlers and so cut the pinch off. preventDefault still keeps
  // Safari from zooming the page itself.
  let startBearing = 0, startZoom = 0, lastScale = 1, twisting = false, touches = 0;
  const count = (e) => { touches = e.touches.length; };
  for (const t of ['touchstart', 'touchend', 'touchcancel']) box.addEventListener(t, count, { capture: true, passive: true });
  box.addEventListener('gesturestart', (e) => {
    e.preventDefault();
    startBearing = map.getBearing(); startZoom = map.getZoom(); lastScale = 1; twisting = false;
    safariPinch = touches === 0;
  });
  box.addEventListener('gesturechange', (e) => {
    e.preventDefault();
    if (touches > 0 || !safariPinch) return;
    const scale = e.scale || 1;
    if (!twisting && Math.abs(e.rotation) > 2) {
      // From here the zoom follows the pinch from where MapLibre's zoom left it.
      twisting = true; map.stop(); startZoom = map.getZoom() - Math.log2(scale);
    }
    if (!twisting) {
      // A pinch alone: MapLibre's own zoom, the same as in other browsers.
      if (Math.abs(scale / lastScale - 1) > 1e-4) pinchStep(e, -90 * Math.log(scale / lastScale));
    } else {
      // Pinching and turning together: both at once (moving the map this way stops
      // MapLibre's zoom, so the zoom is set here too).
      const r = box.getBoundingClientRect();
      const zoom = Math.max(map.getMinZoom(), Math.min(map.getMaxZoom(), startZoom + Math.log2(scale)));
      map.easeTo({ zoom, bearing: startBearing - e.rotation, around: map.unproject([e.clientX - r.left, e.clientY - r.top]), duration: 0 }, { originalEvent: e });
    }
    lastScale = scale;
  });
  box.addEventListener('gestureend', (e) => { e.preventDefault(); safariPinch = false; });

  // Once, the first time a trackpad moves the map: how to tilt and turn.
  let told = store.get('trackpadHint', false);
  function hint() {
    if (told) return;
    told = true;
    store.set('trackpadHint', true);
    toast(`Two fingers move the map and pinching zooms. Hold Shift and move two fingers to ${tilts() ? 'tilt and turn' : 'turn'}.`, 6000);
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
