// The export's 3D trees: every tree along the route stood up where LINZ's laser survey found
// it, at its height and with the crown it measured. Which kind of tree is chosen in the worker,
// from a map of what grows where. Each takes its colour from the picture already drawn on the
// ground beneath it (the full aerial photo, in whatever light is on), and is lit here as the
// solid thing it is. Each is one flat card, cut close to the tree, that shows the nearest of 64 stored pictures of a tree of its kind, easing into the next as the camera
// passes. The pictures were made once, ahead of time; no AI runs here.
// A layer of its own over the map's imagery and terrain, which are untouched.
import { trees as worker } from './workers.js';
import { clamp, mercX, mercY, rad } from '../core/light.js';
import HULLS from './tree-hulls.js';

export const N = 8;
const REACH = 1.52, STRIDE = 44;
// A middling crown (4 m from its trunk) this many pixels wide or more: every tree is drawn. Smaller: fewer, down to LEAST.
const FULL = 3, LEAST = 0.3;
const LIVE_CARD = `  float turn = 6.2831853 / float(u_sides), a = float(gl_VertexID) * turn; vec2 m = vec2(cos(a), sin(a)), m2 = vec2(cos(a + turn), sin(a + turn));
  float spare = 1.5 * length(o) / (u_scale * min(ws.y, min(ws.x, ws.z))), grow = 1.03 + .4 / length(co);
  float h = widest(r * m.x + u * m.y) * grow + spare, k = widest(r * m2.x + u * m2.y) * grow + spare;
  vec2 corner = m * h + vec2(-m.y, m.x) * (k - h * cos(turn)) / sin(turn);
`, CORE_CARD = `  float a = float(gl_VertexID) * .7853982, size_ = 4. * u_scale / length(o); vec2 m = vec2(cos(a), sin(a));
  float far = smoothstep(9., 5., size_) * 10.;
  vec2 corner = m * solid(r * m.x + u * m.y, far);
  if (corner == vec2(0.)) { gl_Position = vec4(0., 0., 2., 1.); return; }
`;
/** The drawing program's two halves. `live`: the 3D map's (forest.js), where every frame counts: a
 * tree's colour comes with it, not from the map just drawn, and `core` draws only its solid middle. */
export const vertex = ({ live = false, core = false } = {}) => `#version 300 es
precision highp float; precision highp sampler2D;
in vec4 A, B; in vec3 C;
${live ? `in vec2 E; uniform vec4 u_grade; uniform vec3 u_look; uniform int u_sides; uniform float u_layer[10];
vec3 photo(float v) { vec3 c = vec3(mod(v, 256.), mod(floor(v / 256.), 256.), floor(v / 65536.)) / 255.; c += (dot(c, vec3(1. / 3.)) - c) * u_grade.x; c = (c - .5) * u_grade.y + .5; return pow(clamp(mix(vec3(u_grade.z), vec3(u_grade.w), c), 0., 1.), vec3(2.2)); }` : ''}
uniform mat4 u_matrix; uniform vec3 u_eye; uniform vec2 u_part; uniform float u_scale; uniform sampler2D u_ground, u_hull;
// u_look (live): the map's relief, how far this patch has grown in, and how far off the trees end.
out vec3 co, q, wc, ws; flat out vec2 cs; flat out vec4 f0, f1; flat out vec3 wt, tint; flat out float shaded, kind, around, low, fine;
const vec3 GREY = vec3(.3, .6, .1);
// Fitted to the photo with the trees off. EVEN: how much of the photo's own shade stays. APART: how unlike its neighbours a tree is. SHARP: how far the nearest picture outweighs the others.
const float EVEN = .52, SAT = .97, APART = .45, SHARP = 7.;
vec3 facing(vec2 c) { vec2 e = c / ${N - 1}. * 2. - 1.; vec3 d = vec3((e.x + e.y) * .5, 0., (e.x - e.y) * .5); d.y = max(0., 1. - abs(d.x) - abs(d.z)); return normalize(d); }
// How far one stored picture reaches along e, from its reach in the two measured directions either side.
float reach(vec3 e, vec2 c) {
  vec3 d = facing(c), r = normalize(cross(d.y > .999 ? vec3(0., 0., -1.) : vec3(0., 1., 0.), d)), u = cross(d, r);
  vec2 z = vec2(dot(e, r), dot(e, u)); int i = int(floor(atan(z.y, z.x) / .7853982)); vec2 m = vec2(cos(float(i) * .7853982), sin(float(i) * .7853982)), n = vec2(cos(float(i + 1) * .7853982), sin(float(i + 1) * .7853982));
  int cell = int(c.y + .5) * ${N} + int(c.x + .5), k = int(B.w + .5); ivec2 g = ivec2(i + 8, i + 9) & 7;
  vec4 h0 = texelFetch(u_hull, ivec2(cell * 2 + (g.x >> 2), k), 0), h1 = texelFetch(u_hull, ivec2(cell * 2 + (g.y >> 2), k), 0);
  return (h0[g.x & 3] * (z.x * n.y - z.y * n.x) + h1[g.y & 3] * (m.x * z.y - m.y * z.x)) * 2.2 / .70710678;
}
float widest(vec3 e) { float h = 0.; if (wt.x > 0.) h = reach(e, f0.xy); if (wt.y > 0.) h = max(h, reach(e, f0.zw)); if (wt.z > 0.) h = max(h, reach(e, f1.xy)); return h; }
${core ? `// How far the tree is solid that way, in every picture used: a little inside the line between its measured points.
float inner(vec3 e, vec2 c, float far) {
  vec3 d = facing(c), r = normalize(cross(d.y > .999 ? vec3(0., 0., -1.) : vec3(0., 1., 0.), d)), u = cross(d, r);
  int i = int(floor(atan(dot(e, u), dot(e, r)) / .7853982)), cell = int(c.y + .5) * ${N} + int(c.x + .5), k = 10 + int(B.w + .5) + int(far); ivec2 g = ivec2(i + 8, i + 9) & 7;
  return min(texelFetch(u_hull, ivec2(cell * 2 + (g.x >> 2), k), 0)[g.x & 3], texelFetch(u_hull, ivec2(cell * 2 + (g.y >> 2), k), 0)[g.y & 3]) * 2.2 * .93;
}
float solid(vec3 e, float far) { far = far > 5. ? 10. : 0.; float h = 9.; if (wt.x > 0.) h = inner(e, f0.xy, far); if (wt.y > 0.) h = min(h, inner(e, f0.zw, far)); if (wt.z > 0.) h = min(h, inner(e, f1.xy, far)); return h; }` : ''}
void main() {
  float base = C.y, c = cos(A.w), s = sin(A.w), own = fract(sin(dot(A.xz, vec2(12.9898, 78.233))) * 43758.5453), rise = ${live ? 'A.y * u_look.x' : 'A.y'}, foot = rise + .6;
  kind = ${live ? 'u_layer[int(B.w + .5)]' : 'B.w'}; cs = vec2(c, s); shaded = B.z; around = C.z; low = C.y;
  // The sharpest leaves go to the trees most seen, those standing clear and in the light. One down
  // among its neighbours shows little, and there fine leaves would only shimmer.
  fine = mix(32., 53., max(smoothstep(.8, 1.1, around), smoothstep(.3, .8, shaded)));
  ws = vec3(B.y * 1.12, B.x * (1. - base) * .5, C.x * 1.12);
  // Far off, where a crown is a pixel or so, fewer are drawn and each a little wider, so the
  // forest stays as full. The last of them shrink away as the camera goes, none blinks out.
  float part = u_part.x, last = part < 1. ? clamp((part - float(gl_InstanceID) / u_part.y) / (part * .15), 0., 1.) : 1.;
  if (last <= 0.) { gl_Position = vec4(0., 0., 2., 1.); return; }
  ws.xz *= last / sqrt(mix(part, 1., .15)); ws.y *= last;
  float up = 1.;
${live ? `  // None stands in the camera's way, and the last of them are low, so the forest has no wall at its end.
  float away = distance(u_eye, vec3(A.x, foot + B.x * .5, A.z));
  up = u_look.y * smoothstep(8., 30., away) * smoothstep(1., .8, away / u_look.z); if (up < .02) { gl_Position = vec4(0., 0., 2., 1.); return; } ws *= up;` : ''}
  wc = vec3(A.x, rise + B.x * (1. + base) * .5 * up, A.z);
  vec3 o = u_eye - wc; co = vec3(c * o.x - s * o.z, o.y, s * o.x + c * o.z) / ws;
  vec3 d = normalize(co), r = normalize(cross(abs(d.y) > .999 ? vec3(0., 0., -1.) : vec3(0., 1., 0.), d)), u = cross(d, r), dir = d;
  // Which three of the stored pictures are nearest, and how much of each.
  dir.y = max(dir.y, .03); dir /= abs(dir.x) + abs(dir.y) + abs(dir.z);
  vec2 g = clamp(vec2(dir.x + dir.z, dir.x - dir.z) * .5 + .5, 0., .99999) * ${N - 1}., i = floor(g), f = g - i, mid = f.x > f.y ? vec2(1., 0.) : vec2(0., 1.);
  f0 = vec4(i, i + mid); f1 = vec4(i + 1., 0., 0.); wt = pow(vec3(1. - max(f.x, f.y), abs(f.x - f.y), min(f.x, f.y)), vec3(SHARP));
  wt /= wt.x + wt.y + wt.z; wt = max(wt - ${live ? '.12' : '.04'}, 0.); wt /= wt.x + wt.y + wt.z;
  // The card is cut to the tree: an eight-sided shape that just holds it, and a pixel or two over.
${core ? CORE_CARD : live ? LIVE_CARD : `  float a = float(gl_VertexID) * .7853982; vec2 m = vec2(cos(a), sin(a));
  float spare = 1.5 * length(o) / (u_scale * min(ws.y, min(ws.x, ws.z))), grow = 1.03 + .4 / length(co);
  float h = widest(r * m.x + u * m.y) * grow + spare, k = widest((r * (m.x - m.y) + u * (m.x + m.y)) * .70710678) * grow + spare;
  vec2 corner = m * h + vec2(-m.y, m.x) * (k * 1.41421356 - h);
`}  q = r * corner.x + u * corner.y;
  vec3 v = q * ws; v = vec3(c * v.x + s * v.z, v.y, -s * v.x + c * v.z);
  gl_Position = u_matrix * vec4(wc + v, 1.);
${live && !core ? '  gl_Position.z += gl_Position.w * 4e-6; // just behind its own solid middle' : ''}
  // The photo gives only the colour of the leaves, one for the whole tree: the average about its
  // trunk, with most of the photo's own light and shade taken out. All the light on it is worked
  // out here, or the tree would look painted with a picture of a forest.
${live ? '  vec3 crown = photo(E.x), area = photo(E.y);' : `  vec4 p = u_matrix * vec4(wc.x, foot, wc.z, 1.), e = u_matrix * vec4(wc.x, foot + (ws.x + ws.z) * .5, wc.z, 1.); vec2 at = p.xy / p.w * .5 + .5;
  // Just past the picture's edge there is none: mirrored, as a stretched edge would show as streaks.
  at = clamp(1. - abs(1. - abs(at)), .004, .996);
  float size = log2(max(1., length((e.xy / e.w - p.xy / p.w) * .5 * vec2(textureSize(u_ground, 0)))));
  vec3 crown = pow(textureLod(u_ground, at, clamp(size - .3, 0., 6.)).rgb, vec3(2.2)), area = pow(textureLod(u_ground, at, clamp(size + 2.5, 3., 7.)).rgb, vec3(2.2));`}
  float lc = dot(crown, GREY) + 1e-4, la = dot(area, GREY) + 1e-4;
  // Beside a river or a road what lies about it is far brighter than the tree: that must not bleach it.
  float beside = min(la, lc * 1.25);
  tint = mix(crown / lc, area / la, .4 * smoothstep(1.8, 1.1, la / lc)) * beside * pow(clamp(lc / beside, .25, 3.), EVEN) * (1. + APART * (own - .5));
  tint = mix(vec3(dot(tint, GREY)), tint, SAT);
}`;
export const fragment = ({ live = false, core = false } = {}) => `#version 300 es
precision highp float; precision highp sampler2DArray;
uniform sampler2DArray u_leaves, u_shape; uniform vec3 u_dir;
in vec3 co, q, wc, ws; flat in vec2 cs; flat in vec4 f0, f1; flat in vec3 wt, tint; flat in float shaded, kind, around, low, fine;
out vec4 color;
const vec3 GREY = vec3(.3, .6, .1);
// Skylight a little blue, sunlight a little warm.
const vec3 SKY = vec3(.47, .56, .65), SUN = vec3(1.54, 1.43, 1.24);
const vec3 BEECH = vec3(.95, 1.11, .49); // the three beeches' own mean hue
// HUE: how much of the kind's own colour shows over the photo's. ROUND: the crown's own form over its leaves'. FLECK: how strongly leaves show. FLOOR: light left down in the gaps. WRAP: how softly light turns to shade.
// CREASE: the shade where one crown meets the next, which is what sets them apart with the sun behind the camera.
const float BRIGHT = .85, LEAF = 3., DEEP = 2., HUE = .8, CREASE = .75, ROUND = .55, FLECK = 1., FLOOR = .3, WRAP = .2, MATT = .5;
vec3 V, leaves, shape; float al, depth, lod;
// One stored picture's part in this pixel. Seen a little from the side, its leaves are first moved
// by how far they stand from its plane, so that it and the next agree on where a branch is.
void view(vec2 cell, float w) {
  if (w <= 0.) return;
  vec2 e = cell / ${N - 1}. * 2. - 1.; vec3 d = vec3((e.x + e.y) * .5, 0., (e.x - e.y) * .5); d.y = max(0., 1. - abs(d.x) - abs(d.z)); d = normalize(d);
  vec3 r = normalize(cross(d.y > .999 ? vec3(0., 0., -1.) : vec3(0., 1., 0.), d)), u = cross(d, r); float vd = min(dot(V, d), -.2), off = dot(q, d), h = 0.;
  vec3 p = q - V * (off / vd); vec2 z = vec2(dot(p, r), dot(p, u)) / ${REACH} * .5 + .5;
  if (max(abs(z.x - .5), abs(z.y - .5)) > .497) return;
  if (lod < ${live ? '1.5' : '4.'}) { h = (textureLod(u_shape, vec3((cell + z) / ${N}., kind), 1.).b * 2. - 1.) * ${REACH}; p = q - V * ((off - h) / vd); z = clamp(vec2(dot(p, r), dot(p, u)) / ${REACH} * .5 + .5, .004, .996); }
  vec3 at = vec3((cell + z) / ${N}., kind); vec4 c = textureLod(u_leaves, at, lod), s = textureLod(u_shape, at, max(0., lod - 1.)); float a = c.a * w;
  leaves += c.rgb * w; shape += vec3(s.rg, 0.) * a; al += a; depth += a * (((s.b * 2. - 1.) * ${REACH} - off) / vd);
}
void main() {
  V = normalize(q - co); leaves = shape = vec3(0.); al = depth = 0.;
  lod = clamp(log2(max(length(fwidth(q)) / ${REACH} * fine${live ? ' * .5' : ''}, 1e-4)), 0., 5.);
  view(f0.xy, wt.x); view(f0.zw, wt.y); view(f1.xy, wt.z);
  float cut = mix(.42, .24, clamp(lod / 4., 0., 1.));
${core ? '  al = max(al, .02);' : live ? '  if (al < cut) discard;' : '  if (al < cut * .55) discard;'}
  vec3 k = pow(leaves / al, vec3(2.2)), n; shape /= al;
  n.xz = shape.xy * 2. - 1.; n.y = sqrt(max(.05, 1. - dot(n.xz, n.xz))); n = normalize(vec3(cs.x * n.x + cs.y * n.z, n.y, -cs.y * n.x + cs.x * n.z));
  vec3 L = (q + V * (depth / al)) * ws;
  float up = clamp(L.y / ws.y * .5 + .5, 0., 1.), whole = mix(low, 1., up);
  // Some of the kind's own colour: grey trunks and dead limbs, a rimu's bronze.
  float most = max(k.r, max(k.g, k.b)), bark = 1. - smoothstep(.12, .34, (most - min(k.r, min(k.g, k.b))) / (most + .001));
  vec3 own = mix(tint * mix(vec3(1.), clamp(k / (dot(k, GREY) + .003) / BEECH, .4, 2.2), HUE), vec3(.97, 1.02, .95) * dot(tint, GREY) * 1.7, bark * .85);
  // The crown's round form, roughened by its leaves.
  vec3 round_ = L / (ws * ws); round_ = normalize(vec3(cs.x * round_.x + cs.y * round_.z, round_.y, -cs.y * round_.x + cs.x * round_.z)); n = normalize(n * (1. - ROUND) + round_ * ROUND);
  // Down between its neighbours: less sky, then none.
  float sky = mix(FLOOR, 1., smoothstep(around - .62, around + .12, whole)) * (.55 + .45 * n.y);
  float sunlit = smoothstep(shaded - .14, shaded + .08, whole) * smoothstep(around - .75, around - .1, whole);
  // A bare tree shades itself little.
  sky = mix(sky, 1., bark * .4);
  float facing = max(0., (dot(n, u_dir) + WRAP) / (1. + WRAP)), leaf = pow(dot(k, GREY) / .165, LEAF);
  // Leaves are matt: the brightest are held back, or the forest has a sheen.
  leaf *= (1. + MATT) / (1. + MATT * leaf);
  // Leaves with the sun behind them glow a little.
  float through = pow(max(0., dot(normalize(vec3(cs.x * V.x * ws.x + cs.y * V.z * ws.z, V.y * ws.y, -cs.y * V.x * ws.x + cs.x * V.z * ws.z)), u_dir)), 3.) * .14;
  vec3 light = SKY * pow(sky, DEEP) + SUN * sunlit * (facing + through);
  // Towards the crown's edge, and more so lower down, its neighbours close in.
  light *= 1. - CREASE * smoothstep(.4, 1., length(L.xz / ws.xz)) * (1. - .6 * smoothstep(.5, 1., up));
  vec3 o = own * light * mix(1., leaf, FLECK) * BRIGHT; o = pow(o, vec3(1. / 2.2));
  color = vec4(o, ${live ? '1.' : 'clamp((al - cut) / max(fwidth(al), .02) + .5, 0., 1.)'});
}`;
export const DAY = [0.30, 0.72, -0.63]; // the sun, as when most of the photos were taken: north, high (east, up, south)

const pictures = new Map(); // each kind's two stored pictures, fetched once
// A phone gets them at half size: it has the memory for that many trees, but not at full size.
const small = () => matchMedia('(pointer: coarse)').matches;
const picture = (name, leaves) => fetch(`/img/trees/${name}.webp`).then((r) => (r.ok ? r.blob() : Promise.reject(new Error(`${name} ${r.status}`)))).then((b) => createImageBitmap(b, { premultiplyAlpha: leaves ? 'premultiply' : 'none', colorSpaceConversion: 'none', imageOrientation: 'flipY', ...(leaves && small() ? { resizeWidth: 1024, resizeHeight: 1024, resizeQuality: 'high' } : {}) }));
const stored = (kinds) => Promise.all(kinds.map((k) => {
  if (!pictures.has(k)) pictures.set(k, Promise.all([picture(`leaves${k}`, true), picture(`shape${k}`, false)]).catch((e) => { pictures.delete(k); throw e; }));
  return pictures.get(k);
}));

/** The trees on one flyover map: `load(path)` finds and draws them → how many (0 where LINZ
 * has no treetop heights yet); `set(on)` shows or hides them; `remove()` when the map goes. */
export function trees(map) {
  let on = false, ready = false, gl = null, program = null, hull = null, land = null, ground = null, leaves = null, shape = null, chunks = [], removed = false;
  let origin = [0, 0], unit = 1, count = 0, info = null, size = [0, 0];
  // Behind a hill: every line from the eye to the patch's treetops passes under the ground.
  const hidden = (c, eye) => {
    if (!land) return false;
    const { low, columns, rows, top, x, y, cell } = land;
    for (let j = 0; j < 9; j++) {
      const k = (j + 4) % 9, tx = c.at[0] + ((k % 3) - 1) * c.half, tz = c.at[2] + (Math.floor(k / 3) - 1) * c.half, dx = eye[0] - tx, dy = eye[1] - c.high, dz = eye[2] - tz;
      const n = Math.hypot(dx, dz) / cell, end = dy > 0 ? Math.min(n, ((top - c.high) / dy) * n) : n; // above the highest ground nothing is in the way
      let blocked = false;
      for (let i = 1.5; i < end; i++) {
        const f = i / n, u = Math.floor((tx + dx * f - x) / cell), v = Math.floor((tz + dz * f - y) / cell);
        if (u >= 0 && v >= 0 && u < columns && v < rows && low[v * columns + u] - 4 > c.high + dy * f) { blocked = true; break; }
      }
      if (!blocked) return false;
    }
    return true;
  };
  const layer = {
    id: 'fly-trees', type: 'custom', renderingMode: '3d',
    onAdd() {},
    render(_, args) {
      if (!on || !ready) return;
      const M = args.defaultProjectionData.mainMatrix, T = new Float64Array(16);
      // Metres about the route's start (east, up, south), so the numbers stay small.
      for (let r = 0; r < 4; r++) { T[r] = M[r] * unit; T[4 + r] = M[8 + r] * unit; T[8 + r] = M[4 + r] * unit; T[12 + r] = M[r] * origin[0] + M[4 + r] * origin[1] + M[12 + r]; }
      map.routeMark?.(gl, args);
      const t = map._camera.transform, at = t.getCameraLngLat(), eye = [(mercX(at.lng) - origin[0]) / unit, t.getCameraAltitude(), (mercY(at.lat) - origin[1]) / unit];
      const sun = map.sunset?.look?.dir || DAY;
      const seen = []; let drawn = 0;
      const plane = (sign, row) => { const p = [0, 1, 2, 3].map((c) => T[c * 4 + 3] + sign * T[c * 4 + row]), l = Math.hypot(p[0], p[1], p[2]); return p.map((v) => v / l); };
      const planes = [plane(1, 0), plane(-1, 0), plane(1, 1), plane(-1, 1)];
      for (const c of chunks) {
        if (planes.some((p) => p[0] * c.at[0] + p[1] * c.at[1] + p[2] * c.at[2] + p[3] < -c.radius)) continue;
        if (hidden(c, eye)) continue;
        c.d = Math.hypot(c.at[0] - eye[0], c.at[1] - eye[1], c.at[2] - eye[2]) - c.radius; seen.push(c);
      }
      // Nearest first: what they hide is then skipped.
      seen.sort((a, b) => a.d - b.d);
      gl.enable(gl.DEPTH_TEST); gl.depthFunc(gl.LEQUAL); gl.depthMask(true); gl.disable(gl.BLEND); gl.disable(gl.CULL_FACE); gl.disable(gl.STENCIL_TEST);
      gl.enable(gl.SAMPLE_ALPHA_TO_COVERAGE); gl.colorMask(true, true, true, false);
      gl.activeTexture(gl.TEXTURE8); gl.bindTexture(gl.TEXTURE_2D_ARRAY, leaves); gl.activeTexture(gl.TEXTURE9); gl.bindTexture(gl.TEXTURE_2D_ARRAY, shape);
      // The map as drawn so far: the imagery on the terrain.
      gl.activeTexture(gl.TEXTURE7); gl.bindTexture(gl.TEXTURE_2D, ground);
      const [width, height] = [gl.drawingBufferWidth, gl.drawingBufferHeight];
      if (size[0] !== width || size[1] !== height) { size = [width, height]; gl.copyTexImage2D(gl.TEXTURE_2D, 0, gl.RGBA, 0, 0, width, height, 0); } else gl.copyTexSubImage2D(gl.TEXTURE_2D, 0, 0, 0, 0, 0, width, height);
      gl.generateMipmap(gl.TEXTURE_2D);
      const p = program;
      gl.useProgram(p.program);
      gl.uniformMatrix4fv(p.u_matrix, false, new Float32Array(T)); gl.uniform3fv(p.u_eye, eye);
      gl.uniform1i(p.u_leaves, 8); gl.uniform1i(p.u_shape, 9); gl.uniform1i(p.u_ground, 7); gl.uniform3fv(p.u_dir, sun);
      gl.activeTexture(gl.TEXTURE10); gl.bindTexture(gl.TEXTURE_2D, hull); gl.uniform1i(p.u_hull, 10);
      // How many pixels a metre spans, a metre off.
      const scale = Math.hypot(T[1], T[5], T[9]) / Math.hypot(T[3], T[7], T[11]) * height / 2;
      gl.uniform1f(p.u_scale, scale);
      for (const c of seen) {
        const px = (4 * scale) / Math.max(1, c.d), part = clamp(px / FULL, LEAST, 1), n = Math.ceil(c.count * part);
        drawn += n;
        gl.uniform2f(p.u_part, part, c.count); gl.bindVertexArray(c.array); gl.drawArraysInstanced(gl.TRIANGLE_FAN, 0, 8, n);
      }
      if (info) { info.drawn = drawn; info.patches = seen.length; }
      gl.bindVertexArray(null); gl.disable(gl.SAMPLE_ALPHA_TO_COVERAGE); gl.colorMask(true, true, true, true); gl.activeTexture(gl.TEXTURE0);
    },
  };
  function compile() {
    const make = (type, source) => { const s = gl.createShader(type); gl.shaderSource(s, source); gl.compileShader(s); if (!gl.getShaderParameter(s, gl.COMPILE_STATUS)) throw new Error(`Trees: ${gl.getShaderInfoLog(s)}`); return s; };
    const p = gl.createProgram();
    gl.attachShader(p, make(gl.VERTEX_SHADER, vertex())); gl.attachShader(p, make(gl.FRAGMENT_SHADER, fragment()));
    ['A', 'B', 'C'].forEach((n, i) => gl.bindAttribLocation(p, i, n));
    gl.linkProgram(p);
    if (!gl.getProgramParameter(p, gl.LINK_STATUS)) throw new Error(`Trees: ${gl.getProgramInfoLog(p)}`);
    return Object.fromEntries([['program', p], ...['u_matrix', 'u_eye', 'u_part', 'u_scale', 'u_hull', 'u_leaves', 'u_shape', 'u_ground', 'u_dir'].map((n) => [n, gl.getUniformLocation(p, n)])]);
  }
  function texture(images) {
    const t = gl.createTexture(), size = images[0].width;
    gl.bindTexture(gl.TEXTURE_2D_ARRAY, t);
    gl.texStorage3D(gl.TEXTURE_2D_ARRAY, 6, gl.RGBA8, size, size, images.length);
    images.forEach((image, i) => gl.texSubImage3D(gl.TEXTURE_2D_ARRAY, 0, 0, 0, i, size, size, 1, gl.RGBA, gl.UNSIGNED_BYTE, image));
    gl.generateMipmap(gl.TEXTURE_2D_ARRAY);
    for (const [k, v] of [[gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE], [gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE], [gl.TEXTURE_MAG_FILTER, gl.LINEAR], [gl.TEXTURE_MIN_FILTER, gl.LINEAR_MIPMAP_LINEAR]]) gl.texParameteri(gl.TEXTURE_2D_ARRAY, k, v);
    return t;
  }
  function build(images, found, kinds) {
    program = compile();
    gl.pixelStorei(gl.UNPACK_FLIP_Y_WEBGL, false); gl.pixelStorei(gl.UNPACK_PREMULTIPLY_ALPHA_WEBGL, false); gl.pixelStorei(gl.UNPACK_ALIGNMENT, 4);
    gl.activeTexture(gl.TEXTURE8);
    leaves = texture(images.map((i) => i[0])); shape = texture(images.map((i) => i[1]));
    ground = gl.createTexture(); gl.activeTexture(gl.TEXTURE7); gl.bindTexture(gl.TEXTURE_2D, ground);
    for (const [k, v] of [[gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE], [gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE], [gl.TEXTURE_MAG_FILTER, gl.LINEAR], [gl.TEXTURE_MIN_FILTER, gl.LINEAR_MIPMAP_LINEAR]]) gl.texParameteri(gl.TEXTURE_2D, k, v);
    // Each drawn kind's reach, two texels a picture (tree-hulls.js).
    hull = gl.createTexture(); gl.activeTexture(gl.TEXTURE10); gl.bindTexture(gl.TEXTURE_2D, hull);
    gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA8, N * N * 2, kinds.length, 0, gl.RGBA, gl.UNSIGNED_BYTE, Uint8Array.from(kinds.map((k) => atob(HULLS[k])).join(''), (v) => v.charCodeAt(0)));
    for (const v of [gl.TEXTURE_MAG_FILTER, gl.TEXTURE_MIN_FILTER]) gl.texParameteri(gl.TEXTURE_2D, v, gl.NEAREST);
    chunks = found.map((c) => {
      const array = gl.createVertexArray(), buffer = gl.createBuffer();
      gl.bindVertexArray(array);
      gl.bindBuffer(gl.ARRAY_BUFFER, buffer); gl.bufferData(gl.ARRAY_BUFFER, c.data, gl.STATIC_DRAW);
      [[0, 4, 0], [1, 4, 16], [2, 3, 32]].forEach(([i, n, offset]) => { gl.enableVertexAttribArray(i); gl.vertexAttribPointer(i, n, gl.FLOAT, false, STRIDE, offset); gl.vertexAttribDivisor(i, 1); });
      return { array, buffer, count: c.count, at: c.at, half: c.half, high: c.high, radius: c.radius };
    });
    gl.bindVertexArray(null); gl.bindBuffer(gl.ARRAY_BUFFER, null); gl.activeTexture(gl.TEXTURE0);
    map.painter.context.setDirty();
  }
  return {
    async load(path) {
      if (ready) return count;
      const mid = path.p[Math.floor(path.p.length / 2)];
      origin = [mercX(mid[0]), mercY(mid[1])];
      unit = 1 / (40_075_016.686 * Math.cos(path.lat0 * rad));
      // The camera stands further off a longer route: more ground in view, each tree smaller.
      const long = path.L > 9000, km = clamp(1.3 + path.L / 9000, 1.6, 3);
      const found = await worker.call({ type: 'trees', points: path.p, km, z: long ? 15 : 16, most: long ? 420 : 300, origin, unit, relief: map.getTerrain?.()?.exaggeration ?? 1 });
      if (removed) return 0;
      info = { trees: found.count, tiles: found.tiles, missing: found.missing, cut: found.cut, kinds: found.kinds, tally: found.tally };
      if (!found.count) return 0;
      const images = await stored(found.kinds);
      if (removed) return 0;
      gl = map.painter.context.gl;
      build(images, found.chunks, found.kinds); land = found.land; count = found.count; ready = true;
      map.addLayer(layer, map.getLayer('fly-route') ? 'fly-route' : undefined);
      map.triggerRepaint();
      return count;
    },
    set(value) { on = Boolean(value); map.triggerRepaint(); },
    get on() { return on && ready; },
    get count() { return count; },
    get info() { return info; },
    remove() { removed = true; on = false; },
  };
}
