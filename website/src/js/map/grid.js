// NZTM2000 (EPSG:2193) and Topo50 sheet references, as the app's NzGrid (FieldMath.kt).

const A = 6378137, F = 1 / 298.257222101, K0 = 0.9996, FE = 1600000, FN = 10000000, LON0 = 173 * Math.PI / 180;
const SHEET_WEST = 1012000, SHEET_NORTH = 6234000, SHEET_WIDTH = 24000, SHEET_HEIGHT = 36000;
const LETTERS = 'ABCDEFGHJKLMNPQRSTUVWXYZ';
const PAIRS = [...LETTERS].flatMap((a) => [...LETTERS].map((b) => a + b));
const ROWS = PAIRS.slice(PAIRS.indexOf('AS'), PAIRS.indexOf('CK') + 1);

/** [lon, lat] to NZTM { e, n } metres (Snyder's series). */
export function nztm([lon, lat]) {
  const phi = lat * Math.PI / 180, lam = lon * Math.PI / 180;
  const e2 = 2 * F - F * F, ep2 = e2 / (1 - e2);
  const s = Math.sin(phi), c = Math.cos(phi), t = Math.tan(phi);
  const n = A / Math.sqrt(1 - e2 * s * s), tt = t * t, cc = ep2 * c * c, a = (lam - LON0) * c;
  const m = A * ((1 - e2 / 4 - 3 * e2 ** 2 / 64 - 5 * e2 ** 3 / 256) * phi - (3 * e2 / 8 + 3 * e2 ** 2 / 32 + 45 * e2 ** 3 / 1024) * Math.sin(2 * phi)
    + (15 * e2 ** 2 / 256 + 45 * e2 ** 3 / 1024) * Math.sin(4 * phi) - (35 * e2 ** 3 / 3072) * Math.sin(6 * phi));
  const x = K0 * n * (a + (1 - tt + cc) * a ** 3 / 6 + (5 - 18 * tt + tt * tt + 72 * cc - 58 * ep2) * a ** 5 / 120);
  const y = K0 * (m + n * t * (a * a / 2 + (5 - tt + 9 * cc + 4 * cc * cc) * a ** 4 / 24 + (61 - 58 * tt + tt * tt + 600 * cc - 330 * ep2) * a ** 6 / 720));
  return { e: FE + x, n: FN + y };
}
/** The Topo50 reference to 100 m ("BX15 693 691"), or null outside the series. */
export function topo50(p) {
  const g = nztm(p);
  const column = Math.floor((g.e - SHEET_WEST) / SHEET_WIDTH) + 1, row = Math.floor((SHEET_NORTH - g.n) / SHEET_HEIGHT);
  if (column < 1 || column > 99 || row < 0 || row >= ROWS.length) return null;
  const fig = (v) => String(Math.floor(Math.floor(v) % 100000 / 100)).padStart(3, '0');
  return `${ROWS[row]}${String(column).padStart(2, '0')} ${fig(g.e)} ${fig(g.n)}`;
}
/** "1369 289 E  5169 138 N". */
export function nztmText(p) {
  const g = nztm(p);
  const split = (v) => { const s = String(Math.floor(v)); return `${s.slice(0, -3)} ${s.slice(-3)}`; };
  return `${split(g.e)} E  ${split(g.n)} N`;
}
/** "-43.65123, 170.10234", as the app writes it. */
export const latLonText = ([lon, lat]) => `${lat.toFixed(5)}, ${lon.toFixed(5)}`;
