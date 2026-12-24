// The export's 3D trees: every tree along the route stood up where LINZ's laser survey found
// it, at its height. Its colours are the map's own: each part of a crown takes the picture
// already drawn on the ground beneath it (the full aerial photo, in whatever light is on), and
// the tree adds height, shape and shade. Each is one flat card that shows its
// three nearest of 64 stored pictures of a tree, blended, so it turns smoothly as
// the camera passes. The pictures were made once, ahead of time; no AI runs here.
// A layer of its own over the map's imagery and terrain, which are untouched.
import { trees as worker } from './workers.js';
import { clamp, mercX, mercY, rad } from '../core/light.js';

const N = 8, REACH = 1.52, STRIDE = 32, BASE = [0.36 * 0.8, 0.30 * 0.8, 0.28 * 0.8];
const VERTEX = `#version 300 es
precision highp float;
in vec2 corner; in vec4 A, B;
uniform mat4 u_matrix; uniform vec3 u_eye; uniform float u_base[3];
out vec3 co, q, wc, ws; flat out vec2 cs; flat out vec4 f0, f1; flat out vec3 wt; flat out float shaded, kind, foot, steep;
void main() {
  int k = int(B.w); float base = u_base[k], c = cos(A.w), s = sin(A.w);
  kind = float(k); steep = .5 + fract(B.w) / 1.8; cs = vec2(c, s); shaded = B.z; foot = A.y + .6;
  ws = vec3(B.y * 1.12, B.x * (1. - base) * .5, B.y * 1.12);
  wc = A.xyz + vec3(0., B.x * (1. + base) * .5, 0.);
  vec3 o = u_eye - wc; co = vec3(c * o.x - s * o.z, o.y, s * o.x + c * o.z) / ws;
  vec3 d = normalize(co), r = normalize(cross(abs(d.y) > .999 ? vec3(0., 0., -1.) : vec3(0., 1., 0.), d)), u = cross(d, r);
  q = (r * corner.x + u * corner.y) * ${REACH};
  vec3 v = q * ws; v = vec3(c * v.x + s * v.z, v.y, -s * v.x + c * v.z);
  // Which three of the stored pictures are nearest, and how much of each.
  d.y = max(d.y, .03); d /= abs(d.x) + abs(d.y) + abs(d.z);
  vec2 g = clamp(vec2(d.x + d.z, d.x - d.z) * .5 + .5, 0., .99999) * ${N - 1}., i = floor(g), f = g - i, mid = f.x > f.y ? vec2(1., 0.) : vec2(0., 1.);
  f0 = vec4(i, i + mid); f1 = vec4(i + 1., 0., 0.); wt = vec3(1. - max(f.x, f.y), abs(f.x - f.y), min(f.x, f.y));
  gl_Position = u_matrix * vec4(wc + v, 1.);
}`;
const FRAGMENT = `#version 300 es
precision highp float; precision highp sampler2DArray;
uniform sampler2DArray u_leaves, u_shape; uniform sampler2D u_ground; uniform mat4 u_matrix; uniform vec3 u_eye, u_dir; 
in vec3 co, q, wc, ws; flat in vec2 cs; flat in vec4 f0, f1; flat in vec3 wt; flat in float shaded, kind, foot, steep;
out vec4 color;
vec3 V;
const vec3 GREY = vec3(.3, .6, .1);
const float CONTRAST = 1.35, BRIGHT = .63;
float leafy(vec3 k) { return clamp(k.g / (k.r + k.g + k.b + .001) * 2. - .3 + k.r * 2.5, 0., 1.); }
void frame(vec2 c, out vec2 uv, out vec3 d, out float inside) {
  vec2 e = c / ${N - 1}. * 2. - 1.; d = vec3((e.x + e.y) * .5, 0., (e.x - e.y) * .5); d.y = max(0., 1. - abs(d.x) - abs(d.z)); d = normalize(d);
  vec3 r = normalize(cross(d.y > .999 ? vec3(0., 0., -1.) : vec3(0., 1., 0.), d)), u = cross(d, r); float vd = min(dot(V, d), -.2);
  vec3 p = q - V * (dot(q, d) / vd); vec2 z = vec2(dot(p, r), dot(p, u)) / ${REACH} * .5 + .5; uv = clamp(z, .004, .996);
  inside = step(max(abs(z.x - .5), abs(z.y - .5)), .497);
}
void main() {
  V = normalize(q - co);
  vec2 a, b, c; vec3 da, db, dc, on; frame(f0.xy, a, da, on.x); frame(f0.zw, b, db, on.y); frame(f1.xy, c, dc, on.z);
  vec3 ga = vec3((f0.xy + a) / ${N}., kind), gb = vec3((f0.zw + b) / ${N}., kind), gc = vec3((f1.xy + c) / ${N}., kind);
  float lod = clamp(log2(max(length(fwidth(q)) / ${REACH} * 70., 1e-4)), 0., 5.);
  vec4 ca = textureLod(u_leaves, ga, lod), cb = textureLod(u_leaves, gb, lod), cc = textureLod(u_leaves, gc, lod);
  vec3 w = pow(wt, vec3(1.8)); w = w / (w.x + w.y + w.z) * on;
  vec3 wa = w * vec3(ca.a, cb.a, cc.a); float al = wa.x + wa.y + wa.z, cut = mix(.42, .24, clamp(lod / 4., 0., 1.));
  if (al < cut * .55) discard;
  vec3 k = pow((ca.rgb * w.x + cb.rgb * w.y + cc.rgb * w.z) / al, vec3(2.2)), z = wa / al;
  float nl = max(0., lod - 1.); vec4 na = textureLod(u_shape, ga, nl), nb = textureLod(u_shape, gb, nl), nc = textureLod(u_shape, gc, nl), m = na * z.x + nb * z.y + nc * z.z;
  vec3 n; n.xz = m.rg * 2. - 1.; n.y = sqrt(max(.05, 1. - dot(n.xz, n.xz))); n = normalize(vec3(cs.x * n.x + cs.y * n.z, n.y, -cs.y * n.x + cs.x * n.z));
  vec3 hh = (vec3(na.b, nb.b, nc.b) * 2. - 1.) * ${REACH};
  float t = dot(z, vec3((hh.x - dot(q, da)) / min(dot(V, da), -.2), (hh.y - dot(q, db)) / min(dot(V, db), -.2), (hh.z - dot(q, dc)) / min(dot(V, dc), -.2)));
  vec3 L = (q + V * t) * ws, W = vec3(cs.x * L.x + cs.y * L.z, L.y, -cs.y * L.x + cs.x * L.z) + wc;
  // The photo's colour carries the forest's own light and shade; the tree adds its leaves and its own.
  float up = clamp(L.y / ws.y * .5 + .5, 0., 1.), open = .12 + .88 * smoothstep(.1, .9, up), sunlit = smoothstep(shaded - .16, shaded + .1, up);
  // The map's own picture of the ground straight below, as an aerial photo sees this crown.
  // Lower on the crown takes the photo nearer the camera, or one spot of it would streak down the side.
  vec2 out_ = normalize(u_eye.xz - W.xz) * (.65 - up) * ws.y * 1.3 + (vec2(leafy(k), leafy(k.gbr)) - .5) * 1.2;
  vec4 g = u_matrix * vec4(W.x + out_.x, foot, W.z + out_.y, 1.); vec2 s = g.xy / g.w * .5 + .5;
  // Just past the picture's edge there is none: mirrored, as a stretched edge would show as streaks.
  s = 1. - abs(1. - abs(s));
  vec3 photo = pow(textureLod(u_ground, clamp(s, .001, .999), 0.).rgb, vec3(2.2));
  // Half of it (all, on steep ground, where the photo is stretched downhill) is one colour for
  // the whole tree, the photo's average about its trunk: its leaves do the rest.
  {
    g = u_matrix * vec4(wc.x, foot, wc.z, 1.); s = 1. - abs(1. - abs(g.xy / g.w * .5 + .5));
    vec4 e = u_matrix * vec4(wc.x, foot + ws.x, wc.z, 1.); float size = length((e.xy / e.w - g.xy / g.w) * .5 * vec2(textureSize(u_ground, 0)));
    vec3 one = pow(textureLod(u_ground, clamp(s, .004, .996), clamp(log2(max(size, 1.)) - .8, 0., 5.)).rgb, vec3(2.2));
    // The hue is always the average's: a dark pixel's own, lit up, would come out a vivid green.
    float own = dot(photo, GREY) / max(dot(one, GREY), 1e-4);
    photo = one * mix(min(own, 3.), .86 + .28 * fract(wc.x * 1.37 + wc.z * 2.11), steep);
  }
  float leaf = dot(k, vec3(.3, .6, .1)) / .165, facing = max(0., dot(n, u_dir) * .8 + .2);
  // About 1 over a whole crown, so the forest stays as bright as the photo of it.
  float light = (.30 + .30 * open + 1.05 * facing * (.25 + .75 * sunlit) * (.4 + .6 * open)) * mix(1., leaf, .55 + .3 * steep);
  // CONTRAST and BRIGHT are fitted to the photo with the trees off, on the Kepler and in the Tararuas.
  vec3 o = photo * pow(light, CONTRAST) * BRIGHT; o = pow(o, vec3(1. / 2.2));
  color = vec4(o, clamp((al - cut) / max(fwidth(al), .02) + .5, 0., 1.));
}`;
const DAY = [0.30, 0.72, -0.63]; // the sun, as when most of the photos were taken: north, high (east, up, south)

let pictures = null; // the six stored pictures, fetched once
const picture = (name, leaves) => fetch(`/img/trees/${name}.webp`).then((r) => (r.ok ? r.blob() : Promise.reject(new Error(`${name} ${r.status}`)))).then((b) => createImageBitmap(b, { premultiplyAlpha: leaves ? 'premultiply' : 'none', colorSpaceConversion: 'none', imageOrientation: 'flipY' }));
const stored = () => (pictures ||= Promise.all([0, 1, 2].flatMap((k) => [picture(`leaves${k}`, true), picture(`shape${k}`, false)])).catch((e) => { pictures = null; throw e; }));

/** The trees on one flyover map: `load(path)` finds and draws them → how many (0 where LINZ
 * has no treetop heights yet); `set(on)` shows or hides them; `remove()` when the map goes. */
export function trees(map) {
  let on = false, ready = false, gl = null, program = null, quad = null, ground = null, leaves = null, shape = null, chunks = [], removed = false;
  let origin = [0, 0], unit = 1, count = 0, info = null, size = [0, 0];
  const layer = {
    id: 'fly-trees', type: 'custom', renderingMode: '3d',
    onAdd() {},
    render(_, args) {
      if (!on || !ready) return;
      const M = args.defaultProjectionData.mainMatrix, T = new Float64Array(16);
      // Metres about the route's start (east, up, south), so the numbers stay small.
      for (let r = 0; r < 4; r++) { T[r] = M[r] * unit; T[4 + r] = M[8 + r] * unit; T[8 + r] = M[4 + r] * unit; T[12 + r] = M[r] * origin[0] + M[4 + r] * origin[1] + M[12 + r]; }
      const t = map._camera.transform, at = t.getCameraLngLat(), eye = [(mercX(at.lng) - origin[0]) / unit, t.getCameraAltitude(), (mercY(at.lat) - origin[1]) / unit];
      const sun = map.sunset?.look?.dir || DAY;
      const seen = [];
      const plane = (sign, row) => { const p = [0, 1, 2, 3].map((c) => T[c * 4 + 3] + sign * T[c * 4 + row]), l = Math.hypot(p[0], p[1], p[2]); return p.map((v) => v / l); };
      const planes = [plane(1, 0), plane(-1, 0), plane(1, 1), plane(-1, 1)];
      for (const c of chunks) {
        if (planes.some((p) => p[0] * c.at[0] + p[1] * c.at[1] + p[2] * c.at[2] + p[3] < -c.radius)) continue;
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
      gl.uniformMatrix4fv(p.u_matrix, false, new Float32Array(T)); gl.uniform3fv(p.u_eye, eye); gl.uniform1fv(p.u_base, BASE);
      gl.uniform1i(p.u_leaves, 8); gl.uniform1i(p.u_shape, 9); gl.uniform1i(p.u_ground, 7); gl.uniform3fv(p.u_dir, sun);
      for (const c of seen) {
        gl.bindVertexArray(c.array); gl.drawArraysInstanced(gl.TRIANGLE_FAN, 0, 8, c.count);
      }
      gl.bindVertexArray(null); gl.disable(gl.SAMPLE_ALPHA_TO_COVERAGE); gl.colorMask(true, true, true, true); gl.activeTexture(gl.TEXTURE0);
    },
  };
  function compile() {
    const make = (type, source) => { const s = gl.createShader(type); gl.shaderSource(s, source); gl.compileShader(s); if (!gl.getShaderParameter(s, gl.COMPILE_STATUS)) throw new Error(`Trees: ${gl.getShaderInfoLog(s)}`); return s; };
    const p = gl.createProgram();
    gl.attachShader(p, make(gl.VERTEX_SHADER, VERTEX)); gl.attachShader(p, make(gl.FRAGMENT_SHADER, FRAGMENT));
    ['corner', 'A', 'B'].forEach((n, i) => gl.bindAttribLocation(p, i, n));
    gl.linkProgram(p);
    if (!gl.getProgramParameter(p, gl.LINK_STATUS)) throw new Error(`Trees: ${gl.getProgramInfoLog(p)}`);
    return Object.fromEntries([['program', p], ...['u_matrix', 'u_eye', 'u_base', 'u_leaves', 'u_shape', 'u_ground', 'u_dir'].map((n) => [n, gl.getUniformLocation(p, n)])]);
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
  function build(images, found) {
    program = compile();
    gl.pixelStorei(gl.UNPACK_FLIP_Y_WEBGL, false); gl.pixelStorei(gl.UNPACK_PREMULTIPLY_ALPHA_WEBGL, false); gl.pixelStorei(gl.UNPACK_ALIGNMENT, 4);
    gl.activeTexture(gl.TEXTURE8);
    leaves = texture([images[0], images[2], images[4]]); shape = texture([images[1], images[3], images[5]]);
    ground = gl.createTexture(); gl.activeTexture(gl.TEXTURE7); gl.bindTexture(gl.TEXTURE_2D, ground);
    for (const [k, v] of [[gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE], [gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE], [gl.TEXTURE_MAG_FILTER, gl.LINEAR], [gl.TEXTURE_MIN_FILTER, gl.LINEAR_MIPMAP_LINEAR]]) gl.texParameteri(gl.TEXTURE_2D, k, v);
    // An eight-sided card: the corners of a square one would be empty.
    quad = gl.createBuffer(); gl.bindBuffer(gl.ARRAY_BUFFER, quad);
    const e = 1.02, f = 0.52; gl.bufferData(gl.ARRAY_BUFFER, new Float32Array([-f, -e, f, -e, e, -f, e, f, f, e, -f, e, -e, f, -e, -f]), gl.STATIC_DRAW);
    chunks = found.map((c) => {
      const array = gl.createVertexArray(), buffer = gl.createBuffer();
      gl.bindVertexArray(array);
      gl.bindBuffer(gl.ARRAY_BUFFER, quad); gl.enableVertexAttribArray(0); gl.vertexAttribPointer(0, 2, gl.FLOAT, false, 0, 0);
      gl.bindBuffer(gl.ARRAY_BUFFER, buffer); gl.bufferData(gl.ARRAY_BUFFER, c.data, gl.STATIC_DRAW);
      [[1, gl.FLOAT, false, 0], [2, gl.FLOAT, false, 16]].forEach(([i, type, norm, offset]) => { gl.enableVertexAttribArray(i); gl.vertexAttribPointer(i, 4, type, norm, STRIDE, offset); gl.vertexAttribDivisor(i, 1); });
      return { array, buffer, count: c.count, at: c.at, radius: c.radius };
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
      const [images, found] = await Promise.all([stored(), worker.call({ type: 'trees', points: path.p, km, z: long ? 15 : 16, most: long ? 420 : 300, origin, unit, relief: map.getTerrain?.()?.exaggeration ?? 1 })]);
      if (removed) return 0;
      info = { trees: found.count, tiles: found.tiles, missing: found.missing, cut: found.cut };
      if (!found.count) return 0;
      gl = map.painter.context.gl;
      build(images, found.chunks); count = found.count; ready = true;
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
