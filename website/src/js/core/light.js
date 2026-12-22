// The sums behind the flyover's Cinematic look (map/cinema.js): where the sun is and what
// colour its light, which height tiles a route needs, and heights as the graphics card takes them.

export const rad = Math.PI / 180, EARTH = 40_075.016686; // km around the equator
export const clamp = (v, a, b) => Math.min(b, Math.max(a, v));
export const lerp = (a, b, t) => a + (b - a) * t;
export const smooth = (t) => t * t * (3 - 2 * t);
export const mercX = (lon) => (lon + 180) / 360;
export const mercY = (lat) => (1 - Math.log(Math.tan(Math.PI / 4 + (lat * rad) / 2)) / Math.PI) / 2;

// ---- The light: sun, sky light, haze, haze towards the sun, the sky overhead; haze per km; glow ----
const GOLD = { sun: [2.75, 1.8, 0.98], sky: [0.34, 0.45, 0.72], haze: [0.42, 0.60, 0.92], glow: [1.6, 1.0, 0.55], zenith: [0.03, 0.2, 0.72], fog: 0.0065, shine: 0.8 };
const DAY = { sun: [2.35, 2.1, 1.72], sky: [0.38, 0.52, 0.78], haze: [0.40, 0.66, 1.0], glow: [0.95, 0.97, 0.98], zenith: [0.03, 0.22, 0.72], fog: 0.005, shine: 0.5 };
const EVENING = { sun: [4.3, 2.2, 0.8], sky: [0.46, 0.47, 0.80], haze: [0.92, 0.56, 0.58], glow: [2.5, 1.15, 0.34], zenith: [0.07, 0.17, 0.52], fog: 0.0085, shine: 1 };
const SUNSET = { sun: [5.4, 1.9, 0.5], sky: [0.50, 0.41, 0.78], haze: [0.80, 0.36, 0.48], glow: [2.9, 0.86, 0.2], zenith: [0.06, 0.09, 0.38], fog: 0.0095, shine: 1 };
/** The light at u (0 to 1) of the flight. 'day': the day passes, morning in the east, by way of
 * north, to evening in the west; never low enough to lose the valleys, nor high enough to
 * flatten the land. 'sunset': the last of the sun, going down as the flight ends. */
export function lightAt(u, mode = 'day') {
  u = clamp(u, 0, 1);
  const sunset = mode === 'sunset', noon = Math.sin(Math.PI * u), k = sunset ? smooth(u) : smooth(clamp(noon * 1.15, 0, 1));
  const [A, B] = sunset ? [EVENING, SUNSET] : [GOLD, DAY];
  const az = (sunset ? lerp(-52, -68, u) : lerp(68, -68, u)) * rad, alt = (sunset ? lerp(19, 8.5, u) : lerp(24, 44, noon)) * rad;
  const mix = (n) => (Array.isArray(A[n]) ? A[n].map((v, i) => lerp(v, B[n][i], k)) : lerp(A[n], B[n], k));
  // East, up, south.
  return { dir: [Math.sin(az) * Math.cos(alt), Math.sin(alt), -Math.cos(az) * Math.cos(alt)], sun: mix('sun'), sky: mix('sky'), haze: mix('haze'), glow: mix('glow'), zenith: mix('zenith'), fog: mix('fog'), shine: mix('shine') };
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
