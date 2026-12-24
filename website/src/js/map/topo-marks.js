// The marks printed on Topo50, copied from it at its own size: LINZ's symbols for its live map
// (data/topo-sprite) are other drawings. Drawn at the screen's own density: shrunk to
// it, their edges go rough and small dots square.

export const BLACK = '#232220', BLUE = '#0a86c2', GREEN = '#a8bf5e', RED = '#dd5a2b', HIGHWAY = '#eb632a';

let scale = 3;
/** `w` × `h` screen pixels, drawn by `f` with the origin in the middle (`corner`: top left). */
function draw(w, h, f, corner) {
  const g = new OffscreenCanvas(w * scale, h * scale).getContext('2d');
  g.scale(scale, scale);
  if (!corner) g.translate(w / 2, h / 2);
  g.lineCap = 'round';
  f(g);
  return g.getImageData(0, 0, w * scale, h * scale);
}
const line = (g, d, width = 1.3, colour = BLACK) => { g.lineWidth = width; g.strokeStyle = colour; g.stroke(new Path2D(d)); };
const fill = (g, d, colour = BLACK) => { g.fillStyle = colour; g.fill(new Path2D(d)); };
const disc = (g, x, y, r, colour = BLACK) => { g.fillStyle = colour; g.beginPath(); g.arc(x, y, r, 0, 7); g.fill(); };
/** A speck with the print's soft edge. */
const speck = (g, x, y, r, colour = BLACK) => {
  const ink = g.createRadialGradient(x, y, Math.max(0, r - 0.55), x, y, r + 0.55);
  ink.addColorStop(0, colour); ink.addColorStop(1, `${colour}00`);
  g.fillStyle = ink; g.fillRect(x - r - 1, y - r - 1, 2 * r + 2, 2 * r + 2);
};
const cross = (colour) => draw(16, 16, (g) => line(g, 'M-6.5,-6.5L6.5,6.5M-6.5,6.5L6.5,-6.5', 1.4, colour));
/** Over a square `size` wide: evenly but not in rows, the same every time, clear of its edges. */
function scatter(n, size, f) {
  let a = 7;
  const rnd = () => (a = (a * 16807) % 2147483647) / 2147483647, step = size / n;
  for (let i = 0; i < n; i++) for (let j = 0; j < n; j++) f((i + 0.2 + 0.6 * rnd()) * step, (j + 0.2 + 0.6 * rnd()) * step, rnd());
}
const dots = (colour, n, r) => draw(72, 72, (g) => scatter(n, 72, (x, y) => speck(g, x, y, r, colour)), true);
/** Loose ground (scree, shingle, sand), as thick as printed: specks at random, some touching,
 * and on scree a few small stones. LOOSE pixels across, for repeating. */
export const LOOSE = 144;
export function loose(g, colour, stones) {
  let a = 11;
  const rnd = () => (a = (a * 16807) % 2147483647) / 2147483647, n = stones ? 16 : 17, each = LOOSE / n;
  for (let i = 0; i < n; i++) for (let j = 0; j < n; j++) {
    const x = (i + rnd()) * each, y = (j + rnd()) * each, t = rnd(), r = (stones ? 1.05 : 0.85) + 0.25 * rnd();
    // Over an edge, on at the other side: the squares join without a seam.
    for (const u of [x, x - LOOSE, x + LOOSE]) for (const v of [y, y - LOOSE, y + LOOSE]) {
      if (u < -3 || v < -3 || u > LOOSE + 3 || v > LOOSE + 3) continue;
      if (!stones || t < 0.93) speck(g, u, v, r, colour); else line(g, `M${u + 1.3},${v}A1.3,1.3 0 1 1 ${u + 1.3},${v - 0.01}Z`, 0.75, 'rgba(35,34,32,.85)');
    }
  }
}
const ground = (colour, stones) => draw(LOOSE, LOOSE, (g) => loose(g, colour, stones), true);
// Rows of bushes, or of a marine farm's floats.
const rows = (colour) => draw(12, 13, (g) => { fill(g, 'M-2.8,-1.8H2.8V1.8H-2.8Z', colour); line(g, 'M-4,0H4', 1.3, colour); });

/** Their images, `ratio` pixels to one of the screen's. */
export const marks = (ratio) => (scale = ratio, {
  'nzt-hut': draw(10, 10, (g) => fill(g, 'M-4.2,-4.2H4.2V4.2H-4.2Z')),
  'nzt-square': draw(13, 13, (g) => line(g, 'M-5,-5H5V5H-5Z', 1.1)),
  'nzt-ring': draw(17, 17, (g) => { disc(g, 0, 0, 6.6, '#eceeeb'); line(g, 'M6.6,0A6.6,6.6 0 1 1 6.6,-.01Z', 1.3); }),
  'nzt-tank': draw(16, 16, (g) => disc(g, 0, 0, 6.6)),
  'nzt-tank-open': draw(16, 16, (g) => line(g, 'M6.4,0A6.4,6.4 0 1 1 6.4,-.01Z', 1)),
  'nzt-dot': draw(7, 7, (g) => disc(g, 0, 0, 2.7)),
  'nzt-rock': draw(9, 9, (g) => disc(g, 0, 0, 3.5)),
  'nzt-trig': draw(24, 20, (g) => fill(g, 'M0,-9.5L11,9.5H-11Z')),
  'nzt-mast': draw(26, 28, (g) => line(g, 'M-1.5,-12.5H1.5L8,12.5M-1.5,-12.5L-8,12.5M-11,12.5H11')),
  'nzt-beacon': draw(24, 30, (g) => { line(g, 'M0,-7L8,12.5M0,-7L-8,12.5M-10,12.7L10.5,12.2'); line(g, 'M3.4,-10.4A3.4,3.4 0 1 1 3.4,-10.41Z'); }),
  'nzt-lighthouse': draw(22, 30, (g) => line(g, 'M-4.8,11.5V-10Q0,-17 4.8,-10V11.5M-8,-9H8M-4.8,11.5L-9,13.5H9L4.8,11.5')),
  'nzt-cave': draw(28, 16, (g) => { fill(g, 'M-7.3,4.5A7.3,7.3 0 1 1 7.3,4.5Z'); line(g, 'M-12.8,4.8H12.8', 1.4); }),
  // Across its road, as read off the print; red ones are printed over the road's edges.
  'nzt-gate': draw(24, 5, (g) => line(g, 'M-10.5,0H10.5', 1.9)),
  'nzt-gate-red': draw(24, 5, (g) => line(g, 'M-10.5,0H10.5', 2.6, 'rgba(221,72,30,.8)')),
  'nzt-floodgate': draw(22, 8, (g) => line(g, 'M-9,-1.5L9,1.5', 1.8)),
  'nzt-star': draw(18, 18, (g) => fill(g, 'M0,-8.4L2,-2.6L8,-2.6L3.2,1L5,6.8L0,3.3L-5,6.8L-3.2,1L-8,-2.6L-2,-2.6Z', RED)),
  'nzt-hot': cross(RED),
  'nzt-cold': cross(BLUE),
  'nzt-mine': draw(24, 24, (g) => { line(g, 'M-8,8L6,-6M8,8L-6,-6', 1.8); line(g, 'M1.5,-7.5Q8,-8 8.5,-1.5M-9,-3L-3,-9', 2); }),
  'nzt-monument': draw(20, 26, (g) => fill(g, 'M0,-12.5Q3.2,-11 3.8,-7L5,6Q6,8.5 9.2,11H-9.2Q-6,8.5 -5,6L-3.8,-7Q-3.2,-11 0,-12.5Z')),
  'nzt-tower': draw(22, 26, (g) => { fill(g, 'M-4.8,-10.5H4.8L6.2,10.5H-6.2Z'); line(g, 'M-7.5,-10.5H7.5M-9.5,10.5H9.5', 1.2); }),
  'nzt-windmill': draw(28, 28, (g) => { fill(g, 'M0,-7L3.6,12H-3.6Z'); line(g, 'M-8,12H8', 1.9); g.lineCap = 'butt'; line(g, 'M-12,-3L12,-12M-12,-12L12,-3', 2); }),
  'nzt-wreck': draw(44, 24, (g) => line(g, 'M-20,6.5L21,8.5L-13,-7.5L-10,7M4.5,1L10.5,-11.5')),
  'nzt-pa': draw(26, 26, (g) => { line(g, 'M-6.5,-6.5H6.5V6.5H-6.5Z', 1.5); line(g, 'M-6.5,-6.5L-10.8,-10.8M6.5,-6.5L10.8,-10.8M-6.5,6.5L-10.8,10.8M6.5,6.5L10.8,10.8', 1.5); }),
  'nzt-redoubt': draw(20, 20, (g) => line(g, 'M-8,-8H8V8H-8ZM-8,-8L8,8M8,-8L-8,8', 1.5)),
  'nzt-stockyard': draw(24, 24, (g) => line(g, 'M-9.5,-9.5H9.5V9.5H-9.5ZM0,-9.5V9.5M-9.5,0H9.5', 2.3)),
  'nzt-cross': draw(18, 18, (g) => line(g, 'M0,-7.5V7.5M-7.5,0H7.5', 1.5)),
  'nzt-helipad': draw(30, 30, (g) => { line(g, 'M13,0A13,13 0 1 1 13,-.01Z', 1.1); line(g, 'M-4.5,-7.5V7.5M4.5,-7.5V7.5M-4.5,0H4.5', 1.9); }),
  'nzt-soakhole': draw(18, 16, (g) => line(g, 'M0,-7V6M-7,-3L0,6L7,-3', 2, BLUE)),
  'nzt-shield': draw(42, 42, (g) => {
    const d = 'M-14,-18.5Q0,-20.5 14,-18.5Q15,-13 19,-9Q18,9 0,18.5Q-18,9 -19,-9Q-15,-13 -14,-18.5Z';
    fill(g, d, '#ffffff'); line(g, d, 1.7, HIGHWAY);
  }),
  'nzt-fall': draw(20, 20, (g) => line(g, 'M-7.5,-2.3H7.5M-7.5,2.3H7.5', 1.9, BLUE)),
  'nzt-flag': draw(30, 30, (g) => { g.scale(1.35, 1.35); line(g, 'M-1,7L1,-8M4,7A5,2 0 1 1 4,6.99Z', 1.2); fill(g, 'M1,-8L-5,-6L.4,-3Z'); }),
  'nzt-tuft': draw(20, 24, (g) => line(g, 'M-3.5,-10Q0,-4 .5,3M5.5,-8Q3.5,-3 3.5,3M9,-4Q7.5,0 7,3.5M-6,-3L-2.5,4.5M-4.5,7L9,6M-1,9.5L6,9', 1.7, BLUE)),
  // Along a line, whose middle is the middle: teeth on the low side.
  'nzt-cliff': draw(13, 26, (g) => { g.lineCap = 'butt'; line(g, 'M-7,0H7', 1.3); fill(g, 'M-3.1,0Q-.7,1.2 0,11.5Q.7,1.2 3.1,0Z'); }),
  'nzt-cutting': draw(12, 20, (g) => { g.lineCap = 'butt'; line(g, 'M-7,0H7', 0.95); fill(g, 'M-1.3,0Q-.5,.8 -.42,8H.42Q.5,.8 1.3,0Z'); }),
  'nzt-arc': draw(26, 18, (g) => line(g, 'M3.4,-6.8Q-3.6,-4.6 -3.2,.6Q-2.8,4.8 1.8,6.9', 1.5)), // hollow side on along the line
  // Over an area.
  'nzt-scree': ground(BLACK, true),
  'nzt-moraine': draw(72, 72, (g) => { // close rows, leaning
    let a = 7;
    const rnd = () => (a = (a * 16807) % 2147483647) / 2147483647 * 0.2, step = 72 / 14;
    for (let i = -1; i < 16; i++) for (let j = -5; j < 16; j++) speck(g, (i + 0.4 + (i > 0 && i < 13 ? rnd() : 0.1)) * step, (j + 0.4 + i * 3 / 14 + 0.1) * step, 1);
  }, true),
  'nzt-mud': ground(BLUE), // sand is black, and drawn with the contours (workers/topo-fine.js)
  'nzt-rows': rows(GREEN),
  'nzt-floats': rows(BLUE),
  'nzt-swamp': draw(72, 64, (g) => {
    for (const [x, y] of [[18, 18], [54, 49]]) line(g, `M${x - 12.5},${y - 0.5}L${x + 12.5},${y + 0.8}M${x - 9},${y + 3.4}L${x + 7},${y + 4}M${x - 7.6},${y - 0.6}l-.4,-6.4M${x - 3},${y - 0.4}l-.6,-9M${x + 1.4},${y}l.2,-9.6M${x + 5.4},${y}l.6,-10.6M${x + 9.6},${y}l1,-4.8`, 1.4, BLUE);
    line(g, 'M42,8h11M41,29h10M5,37h12M24,57h11', 1.4, BLUE);
  }, true),
  'nzt-mangrove': draw(68, 68, (g) => {
    for (const [x, y] of [[20, 18], [52, 50]]) line(g, `M${x - 9},${y + 4}h5M${x - 3},${y + 7}V${y}a4.5,4.5 0 1 1 7,3.5`, 1.3, GREEN);
    line(g, 'M42,10h7M10,40h7M28,58h7M56,28h7', 1.3, GREEN);
  }, true),
  'nzt-scrub': draw(64, 64, (g) => {
    g.setLineDash([4.5, 2.6]);
    for (const [x, y, a] of [[14, 14, 0.4], [46, 20, 2], [20, 47, 4], [52, 51, 5.2]]) { g.lineWidth = 1.2; g.strokeStyle = GREEN; g.beginPath(); g.arc(x, y, 5.6, a, a + 4.4); g.stroke(); }
  }, true),
  'nzt-pine': draw(29, 30, (g) => line(g, 'M14.5,6V24M14.5,9l-3.5,2.6M14.5,9l3.5,2.6M14.5,13.2l-5,3.2M14.5,13.2l5,3.2M14.5,16.8l-7.4,4.6M14.5,16.8l7.4,4.6', 1.15, 'rgba(158,187,82,.9)'), true),
});
