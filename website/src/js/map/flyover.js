// Flyover: a walk, track or route flown in 3D, the camera following a dot along it as
// the line draws in behind (as Strava's Flyover and Relive's videos do): it starts on
// the whole route, swoops down to the start, follows it to the end and pulls back out.
// The live distance, height and climb, and a small elevation profile, ride along.
// Export: the same flight drawn frame by frame (each frame waits for its tiles, so the
// video is never blurry), encoded to MP4 (WebCodecs, lib/mp4-muxer.mjs) for stories,
// reels and posts, with a small Razorback Maps mark in its corner.
import { Map as MapLibre } from '/vendor/maplibre-gl-6.16.0-p2/maplibre-gl.mjs';
import { el, distance, height, toast, ask, store } from './ui.js';
import { data as worker } from './workers.js';
import { length } from '../core/geo.js';
import { sunset } from './sunset.js';
import { ground, finerMesh } from './ground.js';
import { trees } from './trees.js';

const FORMATS = {
  story: { w: 1080, h: 1920, label: 'Story 9:16' },
  square: { w: 1080, h: 1080, label: 'Square 1:1' },
  wide: { w: 1920, h: 1080, label: 'Wide 16:9' },
};
const PACES = { slow: ['Slow', 1], normal: ['Normal', 0.6], fast: ['Fast', 0.35] };
const FPS = 30;
const CLIMB = 3; // metres along that a metre up is worth, in the pace
const LINE = 'rgb(255,201,74)'; // the map's selected line
const FONT = getComputedStyle(document.documentElement).getPropertyValue('--font').trim() || 'system-ui, sans-serif';
const reducedMotion = matchMedia('(prefers-reduced-motion: reduce)').matches;

// ---- Small geometry, in metres about the route's middle ----
const R = 6_371_008.8, rad = Math.PI / 180;
const clamp = (v, a, b) => Math.min(b, Math.max(a, v));
const lerp = (a, b, t) => a + (b - a) * t;
const smooth = (t) => t * t * (3 - 2 * t);
const easeInOut = (t) => (t < 0.5 ? 4 * t * t * t : 1 - (-2 * t + 2) ** 3 / 2);
const mercX = (lon) => (lon + 180) / 360;
const mercY = (lat) => (1 - Math.log(Math.tan(Math.PI / 4 + (lat * rad) / 2)) / Math.PI) / 2;
const unX = (x) => x * 360 - 180;
const unY = (y) => (Math.atan(Math.sinh(Math.PI * (1 - 2 * y))) / rad);
const shortest = (a, b) => a + ((((b - a) % 360) + 540) % 360) - 180;

/** The route as samples (distance, height, point) with what the flight needs of it. */
export function makePath(samples, line = samples.map((s) => s.p)) {
  const d = samples.map((s) => s.d), p = samples.map((s) => s.p);
  let last = samples.find((s) => s.h != null)?.h ?? 0;
  const h = samples.map((s) => (last = s.h ?? last));
  const L = d[d.length - 1];
  // Climb so far, as the profile counts it (chart.js stats).
  const up = [0];
  for (let i = 1; i < h.length; i++) up.push(up[i - 1] + Math.max(0, h[i] - h[i - 1]));
  const index = (x) => { let lo = 0, hi = d.length - 1; while (hi - lo > 1) { const m = (lo + hi) >> 1; if (d[m] <= x) lo = m; else hi = m; } return lo; };
  const at = (x) => {
    x = clamp(x, 0, L);
    const i = index(x), j = Math.min(i + 1, d.length - 1), f = d[j] > d[i] ? (x - d[i]) / (d[j] - d[i]) : 0;
    return { i, f, p: [lerp(p[i][0], p[j][0], f), lerp(p[i][1], p[j][1], f)], h: lerp(h[i], h[j], f), up: lerp(up[i], up[j], f) };
  };
  const lat0 = p[Math.floor(p.length / 2)][1], kx = Math.cos(lat0 * rad);
  const bearingOf = (a, b) => (Math.atan2((b[0] - a[0]) * kx, b[1] - a[1]) / rad + 360) % 360;
  // The camera follows the route smoothed hard, not the line itself: it glides along
  // switchbacks and zigzags while the dot works its way up them.
  const N = 600, sigma = clamp(L * 0.03, 180, 2200), K = 16;
  const grid = Array.from({ length: N + 1 }, (_, k) => {
    const x = (k / N) * L;
    let sx = 0, sy = 0, sw = 0;
    for (let j = -K; j <= K; j++) { const o = (j / K) * 2.5 * sigma, q = at(x + o).p, g = Math.exp(-((o / sigma) ** 2) / 2); sx += q[0] * g; sy += q[1] * g; sw += g; }
    return [sx / sw, sy / sw];
  });
  const centreAt = (x) => { const u = clamp(x / L, 0, 1) * N, i = Math.min(N - 1, Math.floor(u)), f = u - i; return [lerp(grid[i][0], grid[i + 1][0], f), lerp(grid[i][1], grid[i + 1][1], f)]; };
  // Its heading: along the smoothed line, over a long reach, then smoothed again.
  const reach = clamp(L * 0.05, 300, 3000);
  const raw = Array.from({ length: N + 1 }, (_, k) => { const x = (k / N) * L, b = bearingOf(centreAt(x - reach), centreAt(x + reach)) * rad; return [Math.sin(b), Math.cos(b)]; });
  const k = Math.max(3, Math.round(N * 0.045)), heading = [];
  for (let i = 0; i <= N; i++) {
    let sx = 0, sy = 0;
    for (let j = -2 * k; j <= 2 * k; j++) { const q = raw[clamp(i + j, 0, N)], g = Math.exp(-(j * j) / (2 * k * k)); sx += q[0] * g; sy += q[1] * g; }
    const b = Math.atan2(sx, sy) / rad;
    heading.push(i ? shortest(heading[i - 1], b) : b);
  }
  const bearing = (x) => { const u = clamp(x / L, 0, 1) * N, i = Math.min(N - 1, Math.floor(u)); return lerp(heading[i], heading[i + 1], u - i); };
  // Heights smoothed along the route: the camera's (long, so it rises and falls in
  // slow swells, not every bump) and the pace's (short, to find the real climbs).
  const smoothed = (sig) => Array.from({ length: N + 1 }, (_, k) => {
    const x = (k / N) * L;
    let s = 0, w = 0;
    for (let j = -K; j <= K; j++) { const o = (j / K) * 2.5 * sig, g = Math.exp(-((o / sig) ** 2) / 2); s += at(x + o).h * g; w += g; }
    return s / w;
  });
  const camH = smoothed(clamp(L * 0.04, 250, 2500));
  const lift = (x) => { const u = clamp(x / L, 0, 1) * N, i = Math.min(N - 1, Math.floor(u)); return lerp(camH[i], camH[i + 1], u - i); };
  // The pace: steady on the flat, a little slower up the climbs (each metre up counts as
  // a few along, at most halving the speed on the steepest), as the walk itself goes.
  const paceH = smoothed(clamp(L * 0.008, 40, 300)), step = L / N, effort = [0];
  for (let i = 1; i <= N; i++) effort.push(effort[i - 1] + step + Math.min(step, CLIMB * Math.max(0, paceH[i] - paceH[i - 1])));
  const E = effort[N];
  const xAt = (e) => {
    e = clamp(e, 0, E);
    let lo = 0, hi = N; while (hi - lo > 1) { const m = (lo + hi) >> 1; if (effort[m] <= e) lo = m; else hi = m; }
    const f = effort[hi] > effort[lo] ? (e - effort[lo]) / (effort[hi] - effort[lo]) : 0;
    return Math.min(L, (lo + f) * step);
  };
  const mean = h.reduce((a, b) => a + b, 0) / h.length;
  // The line as drawn: the route's own points (the samples are evenly spaced and cut the
  // corners of switchbacks), filled in close enough that it follows the ground between
  // them, each with its distance along and its height.
  const kx0 = Math.cos(lat0 * rad), run = [0];
  for (let i = 1; i < line.length; i++) run.push(run[i - 1] + Math.hypot((line[i][0] - line[i - 1][0]) * kx0, line[i][1] - line[i - 1][1]));
  const scale = L / (run[run.length - 1] || 1), gap = Math.max(10, L / 3000), drawn = [];
  for (let i = 0; i < line.length; i++) {
    const x = run[i] * scale;
    if (i) {
      const x0 = run[i - 1] * scale, n = Math.floor((x - x0) / gap);
      for (let k = 1; k < n; k++) { const f = k / n, xx = lerp(x0, x, f); drawn.push({ p: [lerp(line[i - 1][0], line[i][0], f), lerp(line[i - 1][1], line[i][1], f)], x: xx, h: at(xx).h }); }
    }
    drawn.push({ p: line[i], x, h: at(x).h });
  }
  /** Where the dot is: on the line as drawn. */
  const dotAt = (x) => {
    let lo = 0, hi = drawn.length - 1;
    while (hi - lo > 1) { const m = (lo + hi) >> 1; if (drawn[m].x <= x) lo = m; else hi = m; }
    const A = drawn[lo], B = drawn[hi], f = B.x > A.x ? clamp((x - A.x) / (B.x - A.x), 0, 1) : 0;
    return [lerp(A.p[0], B.p[0], f), lerp(A.p[1], B.p[1], f)];
  };
  const lons = p.map((q) => q[0]), lats = p.map((q) => q[1]);
  const box = [[Math.min(...lons), Math.min(...lats)], [Math.max(...lons), Math.max(...lats)]];
  const high = Math.max(...h), low = Math.min(...h);
  return { L, d, h, p, up, at, centreAt, bearing, lift, E, xAt, mean, drawn, dotAt, box, high, low, lat0 };
}

/** The flight's timeline: seconds → camera, distance along. */
function makeFlight(path, map, pace, leadFactor) {
  const km = path.L / 1000;
  // Close in on short walks, further out on long tramps.
  const zoom = clamp(14.9 - 0.65 * Math.log2(Math.max(km, 0.3) / 5), 12.3, 15.5);
  const pitch = 60;
  const intro = 3.2, outro = 4.2, hold = 1.6;
  const follow = clamp(8 + 6 * Math.sqrt(km), 12, 48) * pace;
  const T = intro + follow + outro + hold;
  const { clientWidth: cw, clientHeight: ch } = map.getContainer();
  const ex = map.getTerrain?.()?.exaggeration ?? 1;
  const lead = ((40_075_016.686 * Math.cos(path.lat0 * rad)) / (512 * 2 ** zoom)) * ch * leadFactor;
  const follower = (x) => {
    const c = path.centreAt(x), b = path.bearing(x) * rad;
    // The camera's centre on the smoothed line, shifted along the heading so the dot sits where the overlay leaves room.
    const dy = (lead * Math.cos(b)) / R / rad, dx = (lead * Math.sin(b)) / (R * Math.cos(c[1] * rad)) / rad;
    return { center: [c[0] + dx, c[1] + dy], zoom, pitch, bearing: path.bearing(x), elevation: path.lift(x) * ex };
  };
  const overview = (bearing) => {
    const pad = Math.round(Math.min(cw, ch) * 0.14);
    const c = map.cameraForBounds(path.box, { padding: { top: pad * 1.6, bottom: pad * 1.8, left: pad, right: pad }, bearing }) || { center: path.p[0], zoom: 12 };
    const center = c.center.toArray ? c.center.toArray() : [c.center.lng ?? c.center[0], c.center.lat ?? c.center[1]];
    return { center, zoom: Math.min(c.zoom - 0.25, zoom - 0.5), pitch: 42, bearing, elevation: path.mean * ex };
  };
  const start = follower(0), end = follower(path.L);
  const fromView = overview(start.bearing - 25), toView = overview(end.bearing + 20);
  // Between two cameras: the centre moves with the scale, so the zoom reads as one swoop.
  const between = (A, B, t) => {
    const e = easeInOut(t), z = lerp(A.zoom, B.zoom, e);
    const sa = 2 ** -A.zoom, sb = 2 ** -B.zoom, k = Math.abs(sb - sa) < 1e-12 ? e : (2 ** -z - sa) / (sb - sa);
    const x = lerp(mercX(A.center[0]), mercX(B.center[0]), k), y = lerp(mercY(A.center[1]), mercY(B.center[1]), k);
    return { center: [unX(x), unY(y)], zoom: z, pitch: lerp(A.pitch, B.pitch, e), bearing: lerp(A.bearing, shortest(A.bearing, B.bearing), e), elevation: lerp(A.elevation, B.elevation, e) };
  };
  // Along the route: a gentle start and finish, a little slower up the climbs.
  const along = (u) => path.xAt(path.E * (u + (smooth(u) - u) * 0.4));
  const frame = (t) => {
    if (t < intro) {
      const u = clamp((t - 0.5) / (intro - 0.5), 0, 1);
      return { camera: between({ ...fromView, bearing: fromView.bearing + t * 2 }, start, u), x: 0, phase: 'intro' };
    }
    if (t < intro + follow) { const x = along((t - intro) / follow); return { camera: follower(x), x, phase: 'follow' }; }
    const u = clamp((t - intro - follow) / outro, 0, 1), spin = (t - intro - follow) * 3;
    return { camera: between(end, { ...toView, bearing: toView.bearing + spin }, u), x: path.L, phase: 'outro' };
  };
  return { T, frame };
}

// ---- The overlay drawn over the map: name, live figures, profile and the mark ----
let logo = null;
const logoReady = new Promise((resolve) => { logo = new Image(); logo.onload = resolve; logo.onerror = resolve; logo.src = '/img/logo.png'; });

function roundRect(g, x, y, w, h, r) { g.beginPath(); g.moveTo(x + r, y); g.arcTo(x + w, y, x + w, y + h, r); g.arcTo(x + w, y + h, x, y + h, r); g.arcTo(x, y + h, x, y, r); g.arcTo(x, y, x + w, y, r); g.closePath(); }
function fit(g, text, max) { if (g.measureText(text).width <= max) return text; let t = text; while (t.length > 1 && g.measureText(`${t}…`).width > max) t = t.slice(0, -1); return `${t.trimEnd()}…`; }

function drawOverlay(g, W, H, { name, path, x, showStats, showName, format, scale, margins, mark = true }) {
  g.clearRect(0, 0, W, H);
  let titleBox = null;
  const u = scale || Math.min(W, H) / 1080;
  // Clear of a story's own bars (Instagram's: about 250 px above, 340 below).
  const story = format === 'story';
  const { top, bottom, side } = margins || (story ? { top: 250, bottom: 220, side: 72 } : { top: 64 * u, bottom: 84 * u, side: 64 * u });
  g.textBaseline = 'alphabetic';
  // Shade top and bottom so white text reads over snow and sky.
  let grad;
  if (showName) {
    grad = g.createLinearGradient(0, 0, 0, top + 230 * u);
    grad.addColorStop(0, 'rgba(8,10,12,0.55)'); grad.addColorStop(1, 'rgba(8,10,12,0)');
    g.fillStyle = grad; g.fillRect(0, 0, W, top + 230 * u);
  }
  if (showStats) {
    const fromY = H - bottom - 300 * u;
    grad = g.createLinearGradient(0, fromY, 0, H);
    grad.addColorStop(0, 'rgba(8,10,12,0)'); grad.addColorStop(0.45, 'rgba(8,10,12,0.5)'); grad.addColorStop(1, 'rgba(8,10,12,0.62)');
    g.fillStyle = grad; g.fillRect(0, fromY, W, H - fromY);
  }
  g.shadowColor = 'rgba(0,0,0,0.45)'; g.shadowBlur = 10 * u; g.shadowOffsetY = 2 * u;
  // The name, and the whole route's figures under it.
  if (showName) {
    g.fillStyle = '#fff';
    g.font = `700 ${56 * u}px ${FONT}`;
    const shown = fit(g, name || 'Route', W - 2 * side);
    g.fillText(shown, side, top + 56 * u);
    titleBox = [side, top, g.measureText(shown).width, 70 * u];
    g.font = `500 ${30 * u}px ${FONT}`;
    g.fillStyle = 'rgba(255,255,255,0.86)';
    g.fillText(`${distance(path.L)} · ${height(path.up[path.up.length - 1])} climb · highest ${height(path.high)}`, side, top + 104 * u);
  }
  if (showStats) {
    const a = path.at(x);
    // Live figures.
    const ph = 116 * u, y0 = H - bottom - ph - 30 * u, colW = (W - 2 * side) / 3;
    [['Distance', distance(x)], ['Elevation', height(a.h)], ['Climb', height(a.up)]].forEach(([label, value], i) => {
      const cx = side + i * colW;
      g.font = `600 ${24 * u}px ${FONT}`; g.fillStyle = 'rgba(255,255,255,0.75)';
      g.fillText(label.toUpperCase(), cx, y0 - 54 * u);
      g.font = `700 ${50 * u}px ${FONT}`; g.fillStyle = '#fff';
      g.fillText(value, cx, y0);
    });
    // The profile, filled to the dot.
    g.shadowColor = 'transparent';
    const px = side, pw = W - 2 * side, py = y0 + 22 * u;
    const span = Math.max(30, path.high - path.low), Y = (hh) => py + ph - ((hh - path.low) / span) * ph * 0.92;
    const X = (dd) => px + (dd / path.L) * pw;
    const area = (to) => {
      g.beginPath(); g.moveTo(px, py + ph);
      for (let i = 0; i < path.d.length && path.d[i] <= to; i++) g.lineTo(X(path.d[i]), Y(path.h[i]));
      g.lineTo(X(to), Y(path.at(to).h)); g.lineTo(X(to), py + ph); g.closePath();
    };
    area(path.L); g.fillStyle = 'rgba(255,255,255,0.2)'; g.fill();
    if (x > 0) { area(x); g.fillStyle = 'rgba(255,201,74,0.78)'; g.fill(); }
    g.beginPath(); path.d.forEach((dd, i) => (i ? g.lineTo(X(dd), Y(path.h[i])) : g.moveTo(X(dd), Y(path.h[i]))));
    g.strokeStyle = 'rgba(255,255,255,0.9)'; g.lineWidth = 2.5 * u; g.stroke();
    g.beginPath(); g.arc(X(x), Y(a.h), 9 * u, 0, Math.PI * 2); g.fillStyle = LINE; g.fill(); g.lineWidth = 4 * u; g.strokeStyle = '#fff'; g.stroke();
  }
  if (!mark) { g.shadowColor = 'transparent'; return titleBox; }
  // The mark: small, in the corner.
  g.shadowColor = 'rgba(0,0,0,0.5)'; g.shadowBlur = 8 * u; g.shadowOffsetY = 1 * u;
  const m = 34 * u, s = 40 * u;
  g.font = `600 ${25 * u}px ${FONT}`;
  const text = 'Razorback Maps', tw = g.measureText(text).width;
  const mx = W - m - tw, my = H - m - 10 * u;
  g.globalAlpha = 0.9;
  if (logo?.naturalWidth) { g.save(); roundRect(g, mx - s - 10 * u, my - s + 9 * u, s, s, 9 * u); g.clip(); g.drawImage(logo, mx - s - 10 * u, my - s + 9 * u, s, s); g.restore(); }
  g.fillStyle = '#fff'; g.fillText(text, mx, my);
  // LINZ's licence asks for credit.
  g.globalAlpha = 0.7; g.font = `400 ${17 * u}px ${FONT}`;
  g.fillText('Imagery and elevation: LINZ CC BY 4.0', m, H - m - 10 * u);
  g.globalAlpha = 1; g.shadowColor = 'transparent';
  return titleBox;
}

// ---- The flyover's own map: the main map's imagery, names and terrain, no overlays ----
function flyoverStyle(main) {
  const style = main.getStyle();
  const drop = new Set(Object.entries(style.sources).filter(([, s]) => s.type === 'geojson').map(([id]) => id));
  for (const id of drop) delete style.sources[id];
  // No labels: their placement is worked out again as the camera moves, and they blink.
  style.layers = style.layers.filter((l) => !drop.has(l.source) && l.type !== 'symbol').map((l) => {
    const src = l.source;
    if (['topo', 'topo50', 'topo-cover', 'satellite', 'satellite-cover'].includes(src)) return { ...l, layout: { ...(l.layout || {}), visibility: 'none' } };
    // The map's own track lines would double the route's.
    if (src === 'ridgeline-tracks' && l.type === 'line') return { ...l, layout: { ...(l.layout || {}), visibility: 'none' } };
    if (['aerial', 'aerial-cover'].includes(src)) return { ...l, layout: { ...(l.layout || {}), visibility: 'visible' } };
    return l;
  });
  style.terrain = { source: 'terrain', exaggeration: style.terrain?.exaggeration || 1 };
  return style;
}

// ---- The route: drawn in 3D over the terrain, not painted onto it ----
// A line on the map is painted into the terrain's pictures, one per terrain tile; on a
// phone those pictures are magnified and blurred, and the line came out dull. This one
// is drawn straight to the screen at its own pixels, after the terrain, and the
// terrain's depth hides it behind hills. Built once: as the dot moves only the distance
// walked changes, so nothing is re-made and nothing waits on tiles.
const VERTEX = `
attribute vec3 a_pos; attribute vec3 a_prev; attribute vec3 a_next; attribute float a_side; attribute float a_x;
uniform mat4 u_matrix; uniform vec2 u_viewport; uniform float u_width; uniform float u_lift; uniform float u_bias;
varying float v_x;
vec4 at(vec3 p) { return u_matrix * vec4(p.xy, p.z + u_lift, 1.0); }
vec2 screen(vec4 c) { return c.xy / c.w * u_viewport * 0.5; }
void main() {
  v_x = a_x;
  vec4 c = at(a_pos), pr = at(a_prev), nx = at(a_next);
  if (c.w <= 0.0) { gl_Position = vec4(0.0, 0.0, 2.0, 1.0); return; }
  vec2 sc = screen(c);
  vec2 sp = pr.w > 0.0 ? screen(pr) : sc, sn = nx.w > 0.0 ? screen(nx) : sc;
  vec2 a = sc - sp, b = sn - sc;
  if (dot(a, a) < 1e-6) a = b;
  if (dot(b, b) < 1e-6) b = a;
  if (dot(a, a) < 1e-6) { a = vec2(1.0, 0.0); b = a; }
  vec2 n1 = normalize(vec2(-a.y, a.x)), n2 = normalize(vec2(-b.y, b.x));
  vec2 m = n1 + n2;
  m = dot(m, m) < 1e-6 ? n1 : normalize(m);
  float k = 1.0 / max(dot(m, n1), 0.5);
  vec2 off = m * k * a_side * u_width * 0.5;
  gl_Position = c;
  gl_Position.xy += off / (u_viewport * 0.5) * c.w;
  gl_Position.z -= u_bias * c.w;
}`;
const FRAGMENT = `
precision highp float;
uniform vec4 u_color; uniform float u_upto;
varying float v_x;
void main() { if (v_x > u_upto) discard; gl_FragColor = u_color; }`;
const rgba = (r, g, b, a) => [(r / 255) * a, (g / 255) * a, (b / 255) * a, a]; // premultiplied

export function addRouteLayers(map, path) {
  const ex = map.getTerrain?.()?.exaggeration ?? 1;
  const mz = 1 / (40_075_016.686 * Math.cos(path.lat0 * rad));
  const pts = path.drawn, o = [mercX(pts[0].p[0]), mercY(pts[0].p[1])];
  const world = pts.map((q) => [mercX(q.p[0]) - o[0], mercY(q.p[1]) - o[1], q.h * ex * mz]);
  let walked = 0, program = null, buffers = null, count = 0, u = {};
  const passes = [
    { color: rgba(10, 14, 16, 0.55), width: 7, all: true },
    { color: rgba(255, 255, 255, 0.8), width: 3, all: true },
    { color: rgba(10, 14, 16, 0.6), width: 9 },
    { color: rgba(255, 201, 74, 1), width: 5 },
  ];
  const layer = {
    id: 'fly-route', type: 'custom', renderingMode: '3d',
    onAdd(_, gl) {
      const shader = (type, src) => { const sh = gl.createShader(type); gl.shaderSource(sh, src); gl.compileShader(sh); if (!gl.getShaderParameter(sh, gl.COMPILE_STATUS)) console.warn('Flyover line', gl.getShaderInfoLog(sh)); return sh; };
      program = gl.createProgram();
      gl.attachShader(program, shader(gl.VERTEX_SHADER, VERTEX)); gl.attachShader(program, shader(gl.FRAGMENT_SHADER, FRAGMENT));
      gl.linkProgram(program);
      for (const name of ['u_matrix', 'u_viewport', 'u_width', 'u_lift', 'u_bias', 'u_color', 'u_upto']) u[name] = gl.getUniformLocation(program, name);
      // Two vertices a point (either side of the line), joined as one strip.
      const n = world.length, data = new Float32Array(n * 2 * 11);
      for (let i = 0; i < n; i++) {
        const c = world[i], pv = world[Math.max(0, i - 1)], nx = world[Math.min(n - 1, i + 1)];
        for (const [j, side] of [[0, -1], [1, 1]]) data.set([...c, ...pv, ...nx, side, pts[i].x], (i * 2 + j) * 11);
      }
      count = n * 2;
      buffers = gl.createBuffer();
      gl.bindBuffer(gl.ARRAY_BUFFER, buffers);
      gl.bufferData(gl.ARRAY_BUFFER, data, gl.STATIC_DRAW);
    },
    render(gl, args) { draw(gl, args, map.trees?.on ? 'marked' : 'seen'); },
    // Trees don't hide the route, though hills do. So before the trees are drawn (map/trees.js),
    // the stencil's top bit marks where the ground lets the line show; it is then drawn only there.
    mark(gl, args) { draw(gl, args, 'mark'); },
  };
  function draw(gl, args, how) {
    if (!program) return;
    // The camera's matrix about the route's start (the numbers stay small and steady).
    const M = args.defaultProjectionData.mainMatrix, T = new Float64Array(16);
    for (let c = 0; c < 4; c++) for (let r = 0; r < 4; r++) T[c * 4 + r] = M[c * 4 + r];
    for (let r = 0; r < 4; r++) T[12 + r] = M[r] * o[0] + M[4 + r] * o[1] + M[12 + r];
    const pr = map.getPixelRatio();
    // A little over the ground, more as the view widens, so the terrain's own (coarser)
    // surface doesn't swallow it.
    const mpp = 40_075_016.686 * Math.cos(path.lat0 * rad) / (512 * 2 ** map.getZoom());
    gl.useProgram(program);
    gl.uniformMatrix4fv(u.u_matrix, false, new Float32Array(T));
    gl.uniform2f(u.u_viewport, gl.drawingBufferWidth, gl.drawingBufferHeight);
    gl.uniform1f(u.u_lift, Math.max(3, mpp * 1.5) * mz);
    gl.uniform1f(u.u_bias, 0.00002);
    gl.bindBuffer(gl.ARRAY_BUFFER, buffers);
    const attr = (name, size, offset) => { const l = gl.getAttribLocation(program, name); if (l < 0) return; gl.enableVertexAttribArray(l); gl.vertexAttribPointer(l, size, gl.FLOAT, false, 44, offset * 4); };
    attr('a_pos', 3, 0); attr('a_prev', 3, 3); attr('a_next', 3, 6); attr('a_side', 1, 9); attr('a_x', 1, 10);
    gl.enable(gl.BLEND); gl.blendFunc(gl.ONE, gl.ONE_MINUS_SRC_ALPHA);
    gl.depthFunc(gl.LEQUAL); gl.depthMask(false); gl.enable(gl.STENCIL_TEST); gl.disable(gl.CULL_FACE); gl.clearStencil(0);
    if (how === 'marked') gl.disable(gl.DEPTH_TEST); else gl.enable(gl.DEPTH_TEST);
    if (how === 'mark') {
      gl.stencilMask(0xff); gl.clear(gl.STENCIL_BUFFER_BIT); gl.stencilFunc(gl.ALWAYS, 0x80, 0xff); gl.stencilOp(gl.KEEP, gl.KEEP, gl.REPLACE);
      gl.colorMask(false, false, false, false); gl.uniform1f(u.u_width, 9 * pr); gl.uniform1f(u.u_upto, 1e12);
      gl.drawArrays(gl.TRIANGLE_STRIP, 0, count);
      gl.colorMask(true, true, true, true); gl.disable(gl.STENCIL_TEST);
      return;
    }
    // Each pass covers a pixel once (no darker spots where the line meets or crosses itself).
    gl.stencilMask(0x7f); gl.stencilFunc(gl.EQUAL, how === 'marked' ? 0x80 : 0, 0xff); gl.stencilOp(gl.KEEP, gl.KEEP, gl.INCR);
    if (how === 'seen') { gl.stencilMask(0xff); gl.clear(gl.STENCIL_BUFFER_BIT); gl.stencilMask(0x7f); }
    for (const pass of passes) {
      if (!pass.all && walked <= 0) continue;
      gl.clear(gl.STENCIL_BUFFER_BIT);
      gl.uniform4fv(u.u_color, pass.color);
      gl.uniform1f(u.u_width, pass.width * pr);
      gl.uniform1f(u.u_upto, pass.all ? 1e12 : walked);
      gl.drawArrays(gl.TRIANGLE_STRIP, 0, count);
    }
    gl.stencilMask(0xff); gl.clear(gl.STENCIL_BUFFER_BIT);
    map.painter?.invalidateTileClippingMasks?.();
  }
  map.routeMark = layer.mark;
  map.addLayer(layer);
  map.addSource('fly-dot', { type: 'geojson', data: { type: 'Feature', geometry: { type: 'Point', coordinates: path.drawn[0].p }, properties: {} } });
  map.addLayer({ id: 'fly-glow', type: 'circle', source: 'fly-dot', paint: { 'circle-radius': 17, 'circle-color': LINE, 'circle-opacity': 0.3, 'circle-blur': 0.4, 'circle-pitch-alignment': 'viewport' } });
  map.addLayer({ id: 'fly-dot', type: 'circle', source: 'fly-dot', paint: { 'circle-radius': 7.5, 'circle-color': LINE, 'circle-stroke-color': '#fff', 'circle-stroke-width': 3, 'circle-pitch-alignment': 'viewport' } });
  let shown = -1;
  return (x) => {
    if (x === shown) return;
    shown = x; walked = x;
    map.getSource('fly-dot').setData({ type: 'Feature', geometry: { type: 'Point', coordinates: path.dotAt(x) }, properties: {} });
    map.triggerRepaint();
  };
}

/** The terrain carries the imagery and the route as a picture per terrain tile, and to
 * keep panning light the engine redraws those pictures lazily: none in a frame the zoom
 * changed, and only one tile a frame after that. On a flight that moves every frame,
 * tiles showed old pictures (the line at the wrong width, or the walked part behind) and
 * caught up one by one: the blinking. This map redraws every changed tile in the frame. */
export function eagerTerrain(map) {
  const patch = () => {
    const rtt = map.painter?.renderToTexture;
    if (!rtt || rtt.eager || typeof rtt._textureDifference !== 'function') return;
    const difference = rtt._textureDifference;
    rtt._textureDifference = function (tile) { const d = difference.call(this, tile); return d === 'none' ? d : 'revision'; };
    rtt.eager = true;
  };
  map.on('render', patch);
  map.on('terrain', patch);
}

/** Each frame waits for its tiles: drawn only once the map has everything in view. */
export async function settled(map, ms = 8000) {
  // A hidden tab draws nothing: wait until it is seen again.
  while (document.hidden) await new Promise((r) => document.addEventListener('visibilitychange', r, { once: true }));
  return new Promise((resolve) => {
    const t = setTimeout(done, ms);
    function done() { clearTimeout(t); map.off('idle', done); resolve(); }
    map.once('idle', done);
    map.triggerRepaint();
  });
}

// ---- Video ----
async function encoderConfig(w, h) {
  if (typeof VideoEncoder === 'undefined') return null;
  const bitrate = Math.round(w * h * FPS * 0.22);
  for (const codec of ['avc1.640028', 'avc1.4d0028', 'avc1.42002a', 'vp09.00.40.08']) {
    const config = { codec, width: w, height: h, bitrate, framerate: FPS, latencyMode: 'quality', ...(codec.startsWith('avc') ? { avc: { format: 'avc' } } : {}) };
    try { if ((await VideoEncoder.isConfigSupported(config)).supported) return config; } catch { /* next */ }
  }
  return null;
}

/** A row of choices; the pressed one is the value. row.set(value) shows another. */
function chips(options, current, onPick, label, busy = () => false) {
  const row = el('div', { class: 'fly-chips', role: 'group', 'aria-label': label });
  const render = (value) => row.replaceChildren(...Object.entries(options).map(([k, v]) => el('button', { type: 'button', class: 'chip', 'aria-pressed': String(k === value), onclick: () => { if (busy()) return; render(k); onPick(k); } }, Array.isArray(v) ? v[0] : v.label)));
  render(current);
  row.set = render;
  return row;
}
const mmss = (s) => `${Math.floor(s / 60)}:${String(Math.floor(s % 60)).padStart(2, '0')}`;

/** A map for the flight: the main map's look, its own camera. A video's map keeps each
 * frame to be read (and shows tiles without fading in). */
function createMap(container, main, { pixelRatio, video = false }) {
  const style = flyoverStyle(main);
  // A video's frame has two pixels to each of the map's: imagery a zoom finer fills them.
  if (video && style.sources.aerial) style.sources.aerial.tileSize = 128;
  const map = new MapLibre({
    container, style, interactive: false, attributionControl: false,
    pixelRatio, fadeDuration: 0, maxTileCacheSize: 3000, maxPitch: 85,
    center: main.getCenter(), zoom: Math.min(main.getZoom(), 12), pitch: 40,
    canvasContextAttributes: { antialias: true, preserveDrawingBuffer: video },
    cancelPendingTileRequestsWhileZooming: false, centerClampedToGround: false, refreshExpiredTiles: false, renderWorldCopies: false,
  });
  map.on('styleimagemissing', (e) => {
    const img = main.style?.getImage?.(e.id);
    if (img?.data && !map.hasImage(e.id)) map.addImage(e.id, img.data, { pixelRatio: img.pixelRatio, sdf: img.sdf });
  });
  eagerTerrain(map);
  map.sunset = sunset(map);
  map.ground = ground(map);
  if (video) map.trees = trees(map);
  map.once('style.load', () => { for (const [id, levels, ratio] of [['terrain', 8, 3.5], ['aerial', 6, 3.5]]) { try { map.setSourceTileLodParams(levels, ratio, id); } catch { /* older engines */ } } });
  return map;
}

/** Sunset, as last chosen here (off to begin with). */
const sunsetChoice = { get: () => store.get('flyLight', '') === 'sunset', set: (on) => store.set('flyLight', on ? 'sunset' : 'off') };
/** The Sunset switch, for the flight's map (map()): the ground it needs is fetched when it is
 * first turned on. .start() → once the map is as chosen; .value; .set(on) shows another. */
function sunsetSwitch(map, value, redraw) {
  const box = el('input', { type: 'checkbox', checked: value, onchange: () => { value = box.checked; sunsetChoice.set(value); apply(500); } });
  const label = el('label', { class: 'fly-toggle' }, box, 'Sunset');
  let path = null;
  async function apply(ms) {
    const m = map();
    if (!m?.sunset || !path) return;
    if (value && !m.sunset.ready) {
      try { await m.sunset.load(path); } catch (e) { console.warn('Sunset', e); if (m === map()) { value = box.checked = false; toast('Sunset couldn’t load. Try again in a moment.'); } }
      if (m !== map()) return;
    }
    m.sunset.set(value, ms); redraw();
  }
  return { label, get value() { return value; }, set(on) { value = box.checked = on; }, start(p) { path = p; label.hidden = !map()?.sunset; return apply(0); } };
}

/** The 3D trees switch, on the export screen: the trees are found when it is first turned on. */
function treesSwitch(map, busy, redraw) {
  let path = null, value = store.get('flyTrees', '') === 'on';
  const box = el('input', { type: 'checkbox', checked: value, onchange: () => { value = box.checked; store.set('flyTrees', value ? 'on' : 'off'); apply(); } });
  const label = el('label', { class: 'fly-toggle' }, box, '3D trees');
  async function apply() {
    const m = map();
    if (!m?.trees || !path) return;
    if (value && !m.trees.count) {
      busy('Finding the trees along the route…'); box.disabled = true;
      let problem = '';
      try { if (!await m.trees.load(path)) problem = 'No tree heights along this route yet, so 3D trees can’t be turned on here.'; } catch (e) { console.warn('Trees', e); problem = 'The trees couldn’t load. Try again in a moment.'; }
      if (m !== map()) return;
      busy(''); box.disabled = false;
      if (problem) { value = box.checked = false; toast(problem, 8000); }
    }
    m.trees.set(value); redraw();
  }
  return { label, start(p) { path = p; return apply(); } };
}

/** The export screen: the flight at the video's own shape and size, its name and
 * options, and the video made from it. Closing it returns to the viewer (onClose). */
function openStudio(ctx, { name, path, pace, showStats, showName, dusk, at = 0, onClose }) {
  const main = ctx.map;
  let format = 'story';
  let map = null, flight = null, update = null, t = 0, playing = false, raf = 0, exporting = null, closed = false;

  // ---- The panel ----
  const stage = el('div', { class: 'fly-stage' });
  const mapBox = el('div', { class: 'fly-map' });
  const hud = el('canvas', { class: 'fly-hud' });
  const status = el('p', { class: 'fly-status' }, 'Loading the map…');
  stage.append(mapBox, hud, status);
  const playButton = el('button', { class: 'fly-play', type: 'button', 'aria-label': 'Play', disabled: true, onclick: () => (playing ? pause() : play()) });
  const scrub = el('input', { class: 'fly-scrub', type: 'range', min: 0, max: 1000, value: 0, step: 1, 'aria-label': 'Position in the flyover', disabled: true, oninput: () => { pause(); seek((scrub.value / 1000) * (flight?.T || 0)); } });
  const clock = el('span', { class: 'fly-time' }, '0:00');
  const statsToggle = el('label', { class: 'fly-toggle' }, el('input', { type: 'checkbox', checked: showStats, onchange: (e) => { showStats = e.target.checked; draw(); } }), 'Show stats');
  const nameToggle = el('label', { class: 'fly-toggle' }, el('input', { type: 'checkbox', checked: showName, onchange: (e) => { showName = e.target.checked; title.disabled = !showName; draw(); } }), 'Show name');
  const light = sunsetSwitch(() => map, dusk, () => { if (flight && !exporting) seek(t); });
  const wood = treesSwitch(() => map, (text) => { status.textContent = text; status.hidden = !text; exportButton.disabled = Boolean(text) || !flight; }, () => { if (flight && !exporting) seek(t); });
  // The name on the video: theirs to change (the route itself keeps its own).
  const title = el('input', { class: 'fly-title', type: 'text', value: name, maxlength: 80, disabled: !showName, 'aria-label': 'Name on the video', placeholder: 'Name on the video', enterkeyhint: 'done',
    oninput: () => { name = title.value.trim(); nameLabel.textContent = name || 'Route'; draw(); },
    onkeydown: (e) => { if (e.key === 'Enter') title.blur(); e.stopPropagation(); } });
  const nameLabel = el('span', { class: 'fly-name' }, name);
  const exportButton = el('button', { class: 'btn primary fly-export', type: 'button', disabled: true, onclick: () => exportVideo() }, 'Export video');
  const progress = el('div', { class: 'fly-progress', hidden: true }, el('div', { class: 'fly-bar' }, el('i')), el('span', {}, ''), el('button', { class: 'btn', type: 'button', onclick: () => { if (exporting) exporting.cancelled = true; } }, 'Cancel'));
  const result = el('div', { class: 'fly-result', hidden: true });
  const close = el('button', { class: 'close fly-close', type: 'button', 'aria-label': 'Back to the flyover', onclick: () => shut() }, '✕');
  const panel = el('div', { class: 'flyover', role: 'dialog', 'aria-modal': 'true', 'aria-label': `Flyover: ${name}` },
    el('header', { class: 'fly-head' }, el('h2', {}, 'Export flyover'), nameLabel, close),
    el('div', { class: 'fly-view' }, stage),
    el('div', { class: 'fly-controls' },
      el('div', { class: 'fly-transport' }, playButton, scrub, clock),
      el('div', { class: 'fly-options' },
        chips(FORMATS, format, (k) => { format = k; layout(); }, 'Video shape', () => exporting),
        chips(PACES, pace, (k) => { pace = k; rebuild(); }, 'Speed', () => exporting),
        el('div', { class: 'fly-toggles' }, light.label, wood.label, nameToggle, statsToggle)),
      el('div', { class: 'fly-naming' }, title, el('div', { class: 'fly-actions' }, exportButton, progress, result))));
  document.body.append(panel);
  document.body.classList.add('fly-open');
  const onKey = (e) => { if (e.key === 'Escape' && !exporting) shut(); else if (e.key === ' ' && e.target === document.body) { e.preventDefault(); playing ? pause() : play(); } };
  addEventListener('keydown', onKey);
  const onResize = () => scale();
  addEventListener('resize', onResize);
  close.focus();

  function scale() {
    const f = FORMATS[format], view = stage.parentElement;
    const k = Math.min(view.clientWidth / (f.w / 2), view.clientHeight / (f.h / 2), 1.5);
    stage.style.width = `${f.w / 2}px`; stage.style.height = `${f.h / 2}px`;
    stage.style.transform = `translate(-50%, -50%) scale(${k})`;
  }
  function layout() {
    const f = FORMATS[format];
    hud.width = f.w; hud.height = f.h;
    scale();
    if (map) { map.resize(); rebuild(); }
  }
  function rebuild() {
    if (!map || !path) return;
    const at = flight ? t / flight.T : 0;
    flight = makeFlight(path, map, PACES[pace][1], format === 'story' ? 0.05 : -0.08);
    seek(at * flight.T);
  }
  function draw() {
    if (!path || !flight) return;
    drawOverlay(hud.getContext('2d'), hud.width, hud.height, { name, path, x: flight.frame(t).x, showStats, showName, format });
  }
  function seek(time) {
    if (!flight) return;
    t = clamp(time, 0, flight.T);
    const fr = flight.frame(t);
    map.sunset?.light(t / flight.T);
    map.jumpTo(fr.camera);
    update(fr.x);
    draw();
    if (!exporting) { scrub.value = String(Math.round((t / flight.T) * 1000)); clock.textContent = `${mmss(t)} / ${mmss(flight.T)}`; }
  }
  function play() {
    if (!flight || exporting) return;
    if (t >= flight.T - 0.05) t = 0;
    playing = true; playButton.classList.add('on'); playButton.setAttribute('aria-label', 'Pause');
    let last = performance.now();
    const tick = (now) => {
      if (!playing) return;
      const dt = Math.min(0.1, (now - last) / 1000); last = now;
      seek(t + dt);
      if (t >= flight.T) { pause(); return; }
      raf = requestAnimationFrame(tick);
    };
    raf = requestAnimationFrame(tick);
  }
  function pause() { playing = false; cancelAnimationFrame(raf); playButton.classList.remove('on'); playButton.setAttribute('aria-label', 'Play'); }
  function shut() {
    if (closed) return;
    closed = true;
    if (exporting) exporting.cancelled = true;
    pause();
    removeEventListener('keydown', onKey); removeEventListener('resize', onResize);
    map?.trees?.remove(); map?.sunset?.remove(); map?.ground?.remove(); map?.remove();
    panel.remove();
    document.body.classList.remove('fly-open');
    onClose?.({ name, pace, showStats, showName, dusk: light.value, at: flight ? t / flight.T : at });
  }

  async function exportVideo() {
    if (exporting || !flight) return;
    const f = FORMATS[format];
    const config = await encoderConfig(f.w, f.h);
    if (!config) { toast('This browser can’t make videos. Try a recent Chrome, Edge, Safari or Firefox.', 5000); return; }
    const { Muxer, ArrayBufferTarget } = await import('../lib/mp4-muxer.mjs');
    pause();
    const job = exporting = { cancelled: false };
    panel.classList.add('exporting');
    exportButton.hidden = true; result.hidden = true; progress.hidden = false;
    const bar = progress.querySelector('i'), label = progress.querySelector('span');
    const out = el('canvas', { width: f.w, height: f.h }), g = out.getContext('2d');
    const target = new ArrayBufferTarget();
    const muxer = new Muxer({ target, video: { codec: config.codec.startsWith('avc') ? 'avc' : 'vp9', width: f.w, height: f.h, frameRate: FPS }, fastStart: 'in-memory', firstTimestampBehavior: 'offset' });
    let failed = null;
    const encoder = new VideoEncoder({ output: (chunk, meta) => muxer.addVideoChunk(chunk, meta), error: (e) => { failed = e; } });
    encoder.configure(config);
    const frames = Math.ceil(flight.T * FPS);
    const was = map.getCanvas().style.visibility;
    try {
      for (let i = 0; i <= frames && !job.cancelled && !failed; i++) {
        seek(i / FPS);
        await settled(map);
        if (job.cancelled) break;
        g.drawImage(map.getCanvas(), 0, 0, f.w, f.h);
        g.drawImage(hud, 0, 0);
        const frame = new VideoFrame(out, { timestamp: Math.round((i * 1e6) / FPS), duration: Math.round(1e6 / FPS) });
        encoder.encode(frame, { keyFrame: i % (FPS * 2) === 0 });
        frame.close();
        while (encoder.encodeQueueSize > 6) await new Promise((r) => setTimeout(r, 5));
        const pct = Math.round((i / frames) * 100);
        bar.style.width = `${pct}%`; label.textContent = document.hidden ? 'Paused while this tab is hidden' : `Making the video… ${pct}%`;
        scrub.value = String(Math.round((i / frames) * 1000));
      }
      if (job.cancelled || failed) throw failed || new Error('cancelled');
      await encoder.flush();
      muxer.finalize();
      const file = new File([target.buffer], `${name.replace(/[^\w]+/g, '-').replace(/^-|-$/g, '').toLowerCase() || 'route'}-flyover.mp4`, { type: 'video/mp4' });
      showResult(file);
    } catch (e) {
      if (!job.cancelled && !closed) { console.warn('Flyover export', e); toast('The video couldn’t be made. Try again, or a shorter length.', 5000); }
    } finally {
      try { if (encoder.state !== 'closed') encoder.close(); } catch { /* closed */ }
      map.getCanvas().style.visibility = was;
      exporting = null;
      if (!closed) { panel.classList.remove('exporting'); progress.hidden = true; exportButton.hidden = false; seek(t); }
    }
  }
  function showResult(file) {
    const url = URL.createObjectURL(file);
    const mb = (file.size / 1e6).toFixed(1);
    const download = el('a', { class: 'btn', href: url, download: file.name }, `Download (${mb} MB)`);
    const share = navigator.canShare?.({ files: [file] }) ? el('button', { class: 'btn primary', type: 'button', onclick: () => navigator.share({ files: [file], title: `${name || 'Route'} flyover` }).catch(() => {}) }, 'Share') : null;
    result.replaceChildren(...[share, download].filter(Boolean));
    result.hidden = false;
  }

  // ---- Start: the map at the video's size ----
  layout();
  const f = FORMATS[format];
  map = createMap(mapBox, main, { pixelRatio: 2, video: true });
  hud.width = f.w; hud.height = f.h;
  const ready = async () => {
    if (closed) return;
    update = addRouteLayers(map, path);
    flight = makeFlight(path, map, PACES[pace][1], format === 'story' ? 0.05 : -0.08);
    await logoReady;
    if (closed) return;
    finerMesh(map, 256);
    seek(at * flight.T);
    status.textContent = 'Loading the ground in full detail…';
    await Promise.all([light.start(path), map.ground?.load(path, { fine: true }).catch((e) => console.warn('Ground', e))]);
    if (closed) return;
    await wood.start(path);
    if (closed) return;
    status.hidden = false; status.textContent = 'Loading the ground in full detail…';
    await settled(map, 12000);
    if (closed) return;
    status.hidden = true;
    playButton.disabled = false; scrub.disabled = false; exportButton.disabled = false;
  };
  if (map.isStyleLoaded()) ready(); else map.once('style.load', ready);
}

/** Opens the flyover for a line ([lon, lat] points) and its name: played full screen
 * on the website's own map, with its controls in a bar; Export / share opens the
 * export screen (the video's shape, name and file). */
export async function openFlyover(ctx, { name, line }) {
  if (!line || line.length < 2) return;
  const main = ctx.map;
  name = name || 'Route';
  let pace = 'normal', showStats = true, showName = true;
  let map = null, path = null, flight = null, update = null, t = 0, playing = false, raf = 0, closed = false, ready = false;

  const mapBox = el('div', { class: 'fly-map' });
  const hud = el('canvas', { class: 'fly-hud' });
  const status = el('p', { class: 'fly-status' }, 'Getting the route’s heights…');
  const playButton = el('button', { class: 'fly-play', type: 'button', 'aria-label': 'Play', disabled: true, onclick: () => (playing ? pause() : play()) });
  const scrub = el('input', { class: 'fly-scrub', type: 'range', min: 0, max: 1000, value: 0, step: 1, 'aria-label': 'Position in the flyover', disabled: true, oninput: () => { pause(); seek((scrub.value / 1000) * (flight?.T || 0)); } });
  const clock = el('span', { class: 'fly-time' }, '0:00');
  const speed = chips(PACES, pace, (k) => { pace = k; rebuild(); }, 'Speed');
  const nameBox = el('input', { type: 'checkbox', checked: true, onchange: (e) => { showName = e.target.checked; draw(); } });
  const statsBox = el('input', { type: 'checkbox', checked: true, onchange: (e) => { showStats = e.target.checked; draw(); } });
  const light = sunsetSwitch(() => map, sunsetChoice.get(), () => { if (flight) seek(t); });
  // 3D trees as it plays (forest.js): off in Sunset's light, which they don't have yet.
  let wood = null, treesOn = store.get('flyLiveTrees', false);
  const treesBox = el('input', { type: 'checkbox', checked: treesOn, onchange: (e) => { treesOn = e.target.checked; store.set('flyLiveTrees', treesOn); showTrees(); } });
  async function showTrees() {
    const m = map;
    if (!m || !ready || (!treesOn && !wood)) return;
    if (!wood) { const { forest } = await import('./forest.js'); if (m !== map || wood) return; wood = forest(m, { before: 'fly-route' }); }
    wood.set(treesOn);
  }
  const exportButton = el('button', { class: 'btn primary fly-export', type: 'button', disabled: true, onclick: () => toStudio() }, 'Export / share');
  const close = el('button', { class: 'fly-close', type: 'button', 'aria-label': 'Close flyover', onclick: () => shut() }, '✕');
  const bar = el('div', { class: 'fly-live-bar' },
    el('div', { class: 'fly-transport' }, close, playButton, scrub, clock),
    el('div', { class: 'fly-options' }, speed, light.label, el('label', { class: 'fly-toggle' }, treesBox, el('span', { class: 'fly-long' }, '3D '), 'trees'), el('label', { class: 'fly-toggle' }, nameBox, el('span', { class: 'fly-long' }, 'Show '), 'name'), el('label', { class: 'fly-toggle' }, statsBox, el('span', { class: 'fly-long' }, 'Show '), 'stats'), exportButton));
  // The name at the top: a tap renames it (for this flyover and its video).
  const rename = el('button', { class: 'fly-rename', type: 'button', hidden: true, 'aria-label': 'Rename', title: 'Rename', onclick: async () => {
    const was = playing; pause();
    const next = await ask('Name on the flyover', name, { action: 'Rename' });
    if (next) { name = next.slice(0, 80); draw(); }
    if (was) play();
  } }, el('span', { class: 'fly-pencil', 'aria-hidden': 'true' }, '✎'));
  const viewer = el('div', { class: 'fly-live', role: 'dialog', 'aria-modal': 'true', 'aria-label': `Flyover: ${name}` }, mapBox, hud, rename, status, bar);
  document.body.append(viewer);
  document.body.classList.add('fly-live-open');
  const onKey = (e) => {
    if (viewer.hidden) return;
    if (e.key === 'Escape') shut();
    else if (e.key === ' ' && (e.target === document.body || e.target === viewer)) { e.preventDefault(); playing ? pause() : play(); }
  };
  addEventListener('keydown', onKey);
  const onResize = () => { if (!map || viewer.hidden) return; map.resize(); sizeHud(); rebuild(); };
  addEventListener('resize', onResize);
  close.focus();

  const dpr = () => Math.min(devicePixelRatio || 1, 2);
  function sizeHud() { hud.width = Math.round(innerWidth * dpr()); hud.height = Math.round(innerHeight * dpr()); }
  // The dot near the middle on a tall screen, a little above it on a wide one (the figures sit below).
  const leadFactor = () => (innerHeight > innerWidth ? 0 : -0.06);
  function rebuild() {
    if (!map || !path || !ready) return;
    const at = flight ? t / flight.T : 0;
    flight = makeFlight(path, map, PACES[pace][1], leadFactor());
    seek(at * flight.T);
  }
  function draw() {
    if (!path || !flight) return;
    const k = dpr(), cw = innerWidth, ch = innerHeight;
    const barTop = bar.getBoundingClientRect().top || ch - 120;
    const box = drawOverlay(hud.getContext('2d'), hud.width, hud.height, {
      name, path, x: flight.frame(t).x, showStats, showName, mark: false,
      scale: k * clamp(Math.min(cw, ch) / 1100, 0.5, 0.62),
      margins: { top: 22 * k, side: 22 * k, bottom: (ch - barTop + 14) * k },
    });
    rename.hidden = !box;
    if (box) Object.assign(rename.style, { left: `${box[0] / k - 6}px`, top: `${box[1] / k - 4}px`, width: `${box[2] / k + 40}px`, height: `${box[3] / k + 4}px` });
  }
  function seek(time) {
    if (!flight) return;
    t = clamp(time, 0, flight.T);
    const fr = flight.frame(t);
    map.sunset?.light(t / flight.T);
    map.jumpTo(fr.camera);
    update(fr.x);
    draw();
    scrub.value = String(Math.round((t / flight.T) * 1000)); clock.textContent = `${mmss(t)} / ${mmss(flight.T)}`;
  }
  function play() {
    if (!flight) return;
    if (t >= flight.T - 0.05) t = 0;
    playing = true; playButton.classList.add('on'); playButton.setAttribute('aria-label', 'Pause');
    let last = performance.now(), frames = 0, spent = 0;
    const tick = (now) => {
      if (!playing) return;
      const dt = Math.min(0.1, (now - last) / 1000); last = now;
      // Under 40 frames a second over the sunset's first second or so: simpler shadows.
      if (map.sunset?.on && ++frames > 10) { spent += dt; if (frames === 60 && spent / 50 > 0.025) map.sunset.lighter(); }
      seek(t + dt);
      if (t >= flight.T) { pause(); return; }
      raf = requestAnimationFrame(tick);
    };
    raf = requestAnimationFrame(tick);
  }
  function pause() { playing = false; cancelAnimationFrame(raf); playButton.classList.remove('on'); playButton.setAttribute('aria-label', 'Play'); }
  function enable(on) { playButton.disabled = scrub.disabled = exportButton.disabled = !on; }
  function shut() {
    if (closed) return;
    closed = true;
    pause();
    removeEventListener('keydown', onKey); removeEventListener('resize', onResize);
    map?.sunset?.remove(); map?.ground?.remove(); map?.remove();
    viewer.remove();
    document.body.classList.remove('fly-live-open');
  }
  /** The viewer's map, at a point in the flight. */
  function startMap(at, autoplay) {
    ready = false; enable(false);
    status.hidden = false; status.textContent = 'Loading the map…';
    sizeHud();
    map = createMap(mapBox, main, { pixelRatio: main.getPixelRatio() });
    const go = async () => {
      if (closed) return;
      update = addRouteLayers(map, path);
      flight = makeFlight(path, map, PACES[pace][1], leadFactor());
      ready = true; showTrees();
      finerMesh(map, 256);
      seek(at * flight.T);
      // The route's ground, whole before it moves; on a slow connection it eases in when it comes.
      const still = map.ground?.load(path, { ms: 600 }).catch((e) => console.warn('Ground', e));
      await Promise.all([light.start(path), Promise.race([still, new Promise((r) => setTimeout(r, 6000))])]);
      if (closed || !map) return;
      // The first view sharp before it moves.
      await settled(map, 6000);
      if (closed || !map) return;
      status.hidden = true;
      enable(true);
      if (autoplay) play();
    };
    if (map.isStyleLoaded()) go(); else map.once('style.load', go);
  }
  // Export / share: the viewer's map gives way to the export screen's (one map drawing
  // at a time), and comes back where it was when that closes.
  function toStudio() {
    if (!flight) return;
    pause();
    const at = t / flight.T;
    wood?.remove(); wood = null; map.sunset?.remove(); map.ground?.remove(); map.remove(); map = null; ready = false;
    viewer.hidden = true;
    openStudio(ctx, { name, path, pace, showStats, showName, dusk: light.value, at, onClose: (st) => {
      if (closed) return;
      ({ name, pace, showStats, showName } = st);
      light.set(st.dusk);
      speed.set(pace); nameBox.checked = showName; statsBox.checked = showStats;
      viewer.hidden = false;
      startMap(st.at, false);
    } });
  }

  sizeHud();
  const samples = await worker.call({ type: 'profile', points: line, max: Math.min(900, Math.max(200, Math.round(length(line) / 15))) }).catch(() => null);
  if (closed) return;
  if (!samples?.length || samples.length < 2) { status.textContent = 'Couldn’t load this route’s heights. Try again in a moment.'; return; }
  path = makePath(samples, line);
  startMap(0, !reducedMotion);
}
