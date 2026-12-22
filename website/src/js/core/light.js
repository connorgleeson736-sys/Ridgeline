// The sums behind the flyover's sunset (map/sunset.js): where the sun is and what
// colour its light, which height tiles a route needs, and heights as the graphics card takes them.

export const rad = Math.PI / 180, EARTH = 40_075.016686; // km around the equator
export const clamp = (v, a, b) => Math.min(b, Math.max(a, v));
export const lerp = (a, b, t) => a + (b - a) * t;
export const smooth = (t) => t * t * (3 - 2 * t);
export const mercX = (lon) => (lon + 180) / 360;
export const mercY = (lat) => (1 - Math.log(Math.tan(Math.PI / 4 + (lat * rad) / 2)) / Math.PI) / 2;

/** The sunset at u (0 to 1) of the flight: the sun low in the west, sinking as the flight
 * ends. `sun` and `shade` are what the light multiplies the map's own colours by, in the
 * sun and out of it (about 1 together, so the map stays as bright as it was). */
export function lightAt(u) {
  u = clamp(u, 0, 1);
  const az = lerp(-54, -66, u) * rad, alt = lerp(21, 13, u) * rad, mix = (a, b) => a.map((v, i) => lerp(v, b[i], u));
  return {
    dir: [Math.sin(az) * Math.cos(alt), Math.sin(alt), -Math.cos(az) * Math.cos(alt)], // east, up, south
    sun: mix([1.7, 1.12, 0.62], [1.85, 1.0, 0.44]), shade: mix([0.52, 0.52, 0.58], [0.48, 0.47, 0.55]),
    haze: mix([0.86, 0.60, 0.42], [0.88, 0.52, 0.34]), glow: mix([1.0, 0.72, 0.42], [1.0, 0.62, 0.32]), zenith: mix([0.20, 0.34, 0.60], [0.17, 0.27, 0.52]),
  };
}

/** Tiles over `box` ([[w,s],[e,n]]) and `km` around it: the finest zoom of at most `most`. */
export function cover(box, km, lat, most, top) {
  const m = km / (EARTH * Math.cos(lat * rad)), x0 = mercX(box[0][0]) - m, x1 = mercX(box[1][0]) + m, y0 = mercY(box[1][1]) - m, y1 = mercY(box[0][1]) + m;
  for (let z = top; ; z--) {
    const n = 2 ** z, a = Math.floor(x0 * n), b = Math.floor(y0 * n), nx = Math.floor(x1 * n) - a + 1, ny = Math.floor(y1 * n) - b + 1;
    if ((nx * ny <= most && Math.max(nx, ny) <= 16) || z <= 6) return { z, x: a, y: b, nx, ny };
  }
}

const floatView = new Float32Array(1), bitsView = new Uint32Array(floatView.buffer);
/** A height as a half float (the graphics card's 16-bit number); at sea level or above. */
export function half(v) {
  if (!(v > 0.0001)) return 0;
  floatView[0] = v;
  const b = bitsView[0];
  return Math.min(0x7bff, (((b >> 23) - 112) << 10) | ((b >> 13) & 0x3ff));
}
