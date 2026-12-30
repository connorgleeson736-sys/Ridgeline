// 3D trees on the map itself, wherever you look and as you move: the export's trees (trees.js),
// found a map tile at a time and drawn light enough for a phone. What makes it light:
//  - each tree's solid middle is drawn first, nearest first, and hides what is behind it;
//  - trees are drawn on a picture of their own, smaller than the screen while the map moves and
//    whole once it stops. The map's imagery and terrain keep every pixel;
//  - how small, how far and how many follow from how fast this device is drawing.
// Tracks, routes and names are drawn over the trees, as the map draws them after this layer.
import { forest as worker } from './workers.js';
import { mercX, mercY } from '../core/light.js';
import { pacer } from '../core/pace.js';
import { N, DAY, vertex, fragment } from './trees.js';
import { grade } from './style.js';
import HULLS from './tree-hulls.js';
import CORES from './tree-cores.js';

const Z = 16, STRIDE = 52, SIZE = 1024;
const phone = matchMedia('(pointer: coarse)').matches;
// From light to full: the trees' own pixels to one of the screen's, how far off they end (m), and
// how many pixels wide a middling crown is where they start to thin out.
const LEVELS = [{ scale: 0.4, far: 1300, full: 7 }, { scale: 0.5, far: 1800, full: 6 }, { scale: 0.62, far: 2500, full: 5 }, { scale: 0.78, far: 3200, full: 4 }, { scale: 1, far: 4200, full: 3 }];
const MOST = phone ? 36 : 80, LAYERS = phone ? 6 : 10; // tiles held in view, kinds of tree at once
const ALIKE = [1, 0, 1, 4, 0, 6, 4, 2, 3, 4]; // which kind stands in for one whose pictures aren't here
const picture = (name) => fetch(`/img/trees/small/${name}.webp`).then((r) => (r.ok ? r.blob() : Promise.reject(new Error(`${name} ${r.status}`)))).then((b) => createImageBitmap(b, { premultiplyAlpha: name.startsWith('leaves') ? 'premultiply' : 'none', colorSpaceConversion: 'none', imageOrientation: 'flipY' }));

const SCREEN = '#version 300 es\nout vec2 at; void main() { at = vec2((gl_VertexID << 1) & 2, gl_VertexID & 2); gl_Position = vec4(at * 2. - 1., 0., 1.); }';
// The ground's depth, from the map's own, a few metres further off so that trees stand clear of it.
const GROUND = `#version 300 es
precision highp float; uniform highp sampler2D u_depth; uniform vec3 u_plane; in vec2 at;
void main() {
  float d = dot(texture(u_depth, at), vec4(1. / 16777216., 1. / 65536., 1. / 256., 1.));
  if (d > .99999) { gl_FragDepth = 1.; return; }
  float w = u_plane.y / (d - u_plane.x) * 1.004 + 3. * u_plane.z;
  gl_FragDepth = clamp((u_plane.x + u_plane.y / w) * .5 + .5, 0., 1.);
}`;
// The trees' picture laid over the map, a little sharpened where it was drawn smaller.
const LAY = `#version 300 es
precision highp float; uniform sampler2D u_trees; uniform vec4 u_part; in vec2 at; out vec4 color;
void main() {
  vec2 p = at * u_part.xy, s = u_part.zw, most = u_part.xy - s * .5;
  vec4 c = texture(u_trees, min(p, most)), a = texture(u_trees, min(p + vec2(s.x, 0.), most)), b = texture(u_trees, max(p - vec2(s.x, 0.), s * .5)), e = texture(u_trees, min(p + vec2(0., s.y), most)), f = texture(u_trees, max(p - vec2(0., s.y), s * .5));
  vec4 low = min(c, min(min(a, b), min(e, f))), high = max(c, max(max(a, b), max(e, f)));
  // Inside the forest: sharper. At its edges: softer, as a camera sees them.
  color = low.a > .99 ? clamp(c + (c * 4. - a - b - e - f) * .12, low, high) : (c * 2. + a + b + e + f) / 6.;
}`;

/** 3D trees on a map: `set(on)`, `info` (what was last drawn), `remove()`. `before`: the layer they go under. */
export function forest(map, { before } = {}) {
  // From how many pixels wide (a middling crown's half) a tree gets a solid middle, and eight corners in place of four.
  const tune = { core: 8, sides: 7, scale: 0 };
  let on = false, gl = null, programs = null, target = null, leaves = null, shape = null, hull = null, removed = false;
  const pace = pacer({ levels: LEVELS.length, start: phone ? 2 : 3 });
  let level = pace.level, last = null, drawnSharp = false, dirty = true, looked = 0, rest = 0, relief = 1, shown = false;
  const tiles = new Map(), loading = new Set(), kinds = new Map(), wanted = new Set();
  const info = { trees: 0, patches: 0, tiles: 0, waiting: 0, width: 0, height: 0, made: 0 };

  // ---- Which tiles, and their trees ----
  function look(eye, away, see) {
    const n = 2 ** Z, span = 40_075_016.686 * Math.cos(eye.lat * Math.PI / 180) / n, far = reach(away), x0 = eye.x * n, y0 = eye.y * n, k = Math.ceil(far / span), list = [];
    for (let y = Math.floor(y0) - k; y <= Math.floor(y0) + k; y++) for (let x = Math.floor(x0) - k; x <= Math.floor(x0) + k; x++) {
      const d = Math.hypot(x + 0.5 - x0, y + 0.5 - y0) * span;
      if (d < far + span * 0.6 && (d < span || see(x, y, span))) list.push({ x, y, d, key: `${x}/${y}` });
    }
    list.sort((a, b) => a.d - b.d); list.length = Math.min(list.length, MOST);
    wanted.clear();
    for (const t of list) wanted.add(t.key);
    for (const t of list) { const had = tiles.get(t.key); if (had) had.used = performance.now(); else if (loading.size < 6 && !loading.has(t.key)) fetchTile(t); }
    // What has been out of view longest goes first.
    if (tiles.size > MOST * 1.6) for (const [key, t] of [...tiles].filter(([key]) => !wanted.has(key)).sort((a, b) => a[1].used - b[1].used).slice(0, tiles.size - Math.round(MOST * 1.6))) { drop(t); tiles.delete(key); }
    info.waiting = list.filter((t) => !tiles.has(t.key)).length; info.tiles = tiles.size;
  }
  const drop = (t) => { for (const c of t.patches) { gl.deleteVertexArray(c.array); gl.deleteBuffer(c.buffer); } };
  async function fetchTile({ x, y, key }) {
    loading.add(key);
    try {
      const found = await worker.call({ type: 'tile', x, y });
      if (removed || !gl) return;
      const n = 2 ** Z, lat = Math.atan(Math.sinh(Math.PI * (1 - (2 * (y + 0.5)) / n)));
      tiles.set(key, { x: x / n, y: y / n, unit: 1 / (40_075_016.686 * Math.cos(lat)), patches: found.patches.map(upload), used: performance.now(), born: performance.now(), low: found.low });
      info.made += found.count;
      found.tally?.forEach((v, i) => { if (v > found.count * 0.01) kind(i); });
      map.painter.context.setDirty(); dirty = true;
    } catch (e) { console.warn('Trees', e); if (!removed) tiles.set(key, { patches: [], used: 0, born: 0 }); } finally { loading.delete(key); looked = 0; if (on && !removed) map.triggerRepaint(); }
  }
  function upload(c) {
    const array = gl.createVertexArray(), buffer = gl.createBuffer();
    gl.bindVertexArray(array); gl.bindBuffer(gl.ARRAY_BUFFER, buffer); gl.bufferData(gl.ARRAY_BUFFER, c.data, gl.STATIC_DRAW);
    [[0, 4, 0], [1, 4, 16], [2, 3, 32], [3, 2, 44]].forEach(([i, size, offset]) => { gl.enableVertexAttribArray(i); gl.vertexAttribPointer(i, size, gl.FLOAT, false, STRIDE, offset); gl.vertexAttribDivisor(i, 1); });
    gl.bindVertexArray(null); gl.bindBuffer(gl.ARRAY_BUFFER, null);
    return { array, buffer, count: c.count, at: c.at, radius: c.radius };
  }
  // A kind's two pictures, fetched when the first of its trees is found, while there is room.
  async function kind(i) {
    if (kinds.has(i) || kinds.size >= LAYERS) return;
    const layer = kinds.size, k = { layer, ready: false };
    kinds.set(i, k);
    try {
      const images = await Promise.all([picture(`leaves${i}`), picture(`shape${i}`)]);
      if (removed) return;
      gl.pixelStorei(gl.UNPACK_FLIP_Y_WEBGL, false); gl.pixelStorei(gl.UNPACK_PREMULTIPLY_ALPHA_WEBGL, false); gl.pixelStorei(gl.UNPACK_ALIGNMENT, 4);
      gl.activeTexture(gl.TEXTURE8);
      [leaves, shape].forEach((t, j) => { gl.bindTexture(gl.TEXTURE_2D_ARRAY, t); gl.texSubImage3D(gl.TEXTURE_2D_ARRAY, 0, 0, 0, layer, SIZE, SIZE, 1, gl.RGBA, gl.UNSIGNED_BYTE, images[j]); gl.generateMipmap(gl.TEXTURE_2D_ARRAY); images[j].close(); });
      gl.activeTexture(gl.TEXTURE0); map.painter.context.setDirty();
      k.ready = true; dirty = true; map.triggerRepaint();
    } catch (e) { console.warn('Trees', e); }
  }
  const layerOf = (i) => { for (let k = 0; k < 6; k++) { if (kinds.get(i)?.ready) return kinds.get(i).layer; i = ALIKE[i]; } for (const k of kinds.values()) if (k.ready) return k.layer; return -1; };

  // ---- Drawing ----
  function program(vs, fs, names) {
    const make = (type, source) => { const s = gl.createShader(type); gl.shaderSource(s, source); gl.compileShader(s); return s; }, p = gl.createProgram(), parts = [make(gl.VERTEX_SHADER, vs), make(gl.FRAGMENT_SHADER, fs)];
    parts.forEach((s) => gl.attachShader(p, s));
    ['A', 'B', 'C', 'E'].forEach((n, i) => gl.bindAttribLocation(p, i, n));
    gl.linkProgram(p);
    if (!gl.getProgramParameter(p, gl.LINK_STATUS)) throw new Error(`Trees: ${parts.map((s) => gl.getShaderInfoLog(s)).join(' ')} ${gl.getProgramInfoLog(p)}`);
    return Object.fromEntries([['program', p], ...names.map((n) => [n, gl.getUniformLocation(p, n)])]);
  }
  function start() {
    gl = map.painter.context.gl;
    const names = ['u_matrix', 'u_eye', 'u_part', 'u_scale', 'u_hull', 'u_leaves', 'u_shape', 'u_dir', 'u_grade', 'u_look', 'u_sides', 'u_layer'];
    programs = { core: program(vertex({ live: true, core: true }), fragment({ live: true, core: true }), names), edge: program(vertex({ live: true }), fragment({ live: true }), names), ground: program(SCREEN, GROUND, ['u_depth', 'u_plane']), lay: program(SCREEN, LAY, ['u_trees', 'u_part']) };
    const array = () => { const t = gl.createTexture(); gl.bindTexture(gl.TEXTURE_2D_ARRAY, t); gl.texStorage3D(gl.TEXTURE_2D_ARRAY, 6, gl.RGBA8, SIZE, SIZE, LAYERS); for (const [k, v] of [[gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE], [gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE], [gl.TEXTURE_MAG_FILTER, gl.LINEAR], [gl.TEXTURE_MIN_FILTER, gl.LINEAR_MIPMAP_LINEAR]]) gl.texParameteri(gl.TEXTURE_2D_ARRAY, k, v); return t; };
    gl.activeTexture(gl.TEXTURE8); leaves = array(); shape = array();
    // Each kind's reach, then how far it is solid (close by, then further off): two texels a picture.
    hull = gl.createTexture(); gl.activeTexture(gl.TEXTURE10); gl.bindTexture(gl.TEXTURE_2D, hull);
    gl.pixelStorei(gl.UNPACK_FLIP_Y_WEBGL, false); gl.pixelStorei(gl.UNPACK_PREMULTIPLY_ALPHA_WEBGL, false); gl.pixelStorei(gl.UNPACK_ALIGNMENT, 4);
    gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA8, N * N * 2, 30, 0, gl.RGBA, gl.UNSIGNED_BYTE, Uint8Array.from([...HULLS, ...CORES].map((v) => atob(v)).join(''), (v) => v.charCodeAt(0)));
    for (const v of [gl.TEXTURE_MAG_FILTER, gl.TEXTURE_MIN_FILTER]) gl.texParameteri(gl.TEXTURE_2D, v, gl.NEAREST);
    gl.activeTexture(gl.TEXTURE0);
  }
  function surface(width, height) {
    if (target?.width === width && target.height === height) return;
    if (target) { gl.deleteFramebuffer(target.frame); gl.deleteTexture(target.texture); gl.deleteRenderbuffer(target.depth); }
    const texture = gl.createTexture(), depth = gl.createRenderbuffer(), frame = gl.createFramebuffer();
    gl.activeTexture(gl.TEXTURE7); gl.bindTexture(gl.TEXTURE_2D, texture); gl.texStorage2D(gl.TEXTURE_2D, 1, gl.RGBA8, width, height);
    for (const [k, v] of [[gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE], [gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE], [gl.TEXTURE_MAG_FILTER, gl.LINEAR], [gl.TEXTURE_MIN_FILTER, gl.LINEAR]]) gl.texParameteri(gl.TEXTURE_2D, k, v);
    gl.bindRenderbuffer(gl.RENDERBUFFER, depth); gl.renderbufferStorage(gl.RENDERBUFFER, gl.DEPTH_COMPONENT24, width, height);
    gl.bindFramebuffer(gl.FRAMEBUFFER, frame); gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, texture, 0); gl.framebufferRenderbuffer(gl.FRAMEBUFFER, gl.DEPTH_ATTACHMENT, gl.RENDERBUFFER, depth);
    target = { width, height, texture, depth, frame, scale: 1 }; dirty = true;
  }
  // A camera high above needs them further off, up to a point: from there the photo does.
  const reach = (away) => Math.min(Math.max(LEVELS[level].far, away * 1.35), away * 2.4 + 400);

  function prerender(_, args) {
    shown = false;
    const terrain = map.terrain, t = map._camera.transform;
    if (!on || !terrain || map.sunset?.look) return;
    const at = t.getCameraLngLat(), high = t.getCameraAltitude(), centre = map.getCenter(), M = args.defaultProjectionData.mainMatrix;
    const metre = 1 / (40_075_016.686 * Math.cos(centre.lat * Math.PI / 180)), away = Math.hypot((mercX(at.lng) - mercX(centre.lng)) / metre, (mercY(at.lat) - mercY(centre.lat)) / metre, high - (map.queryTerrainElevation?.(centre) || 0));
    // Straight down the photo already is the forest; from high up a tree is a speck.
    const tilt = map.getPitch(), stand = Math.max(0, Math.min(1, (tilt - 12) / 20)) * Math.max(0, Math.min(1, (3600 - away) / 700));
    if (stand < 0.02) return;
    if (!gl) start();
    const now = performance.now(), moved = !last || last.some((v, i) => v !== M[i]);
    last = Array.from(M); relief = terrain.exaggeration ?? 1;
    const eye = { x: mercX(at.lng), y: mercY(at.lat), lat: at.lat };
    const about = (o) => { const T = new Float64Array(16); for (let r = 0; r < 4; r++) { T[r] = M[r] * o.unit; T[4 + r] = M[8 + r] * o.unit; T[8 + r] = M[4 + r] * o.unit; T[12 + r] = M[r] * o.x + M[4 + r] * o.y + M[12 + r]; } return T; };
    const planes = (T) => [[1, 0], [-1, 0], [1, 1], [-1, 1]].map(([sign, row]) => { const p = [0, 1, 2, 3].map((c) => T[c * 4 + 3] + sign * T[c * 4 + row]), l = Math.hypot(p[0], p[1], p[2]); return p.map((v) => v / l); });
    if (now - looked > 250) {
      looked = now;
      const n = 2 ** Z, ground = high - away * Math.cos(tilt * Math.PI / 180), sides = planes(about({ x: eye.x, y: eye.y, unit: metre }));
      look(eye, away, (x, y, span) => { const c = [((x + 0.5) / n - eye.x) / metre, ground, ((y + 0.5) / n - eye.y) / metre]; return sides.every((p) => p[0] * c[0] + p[1] * c[1] + p[2] * c[2] + p[3] > -span * 1.3); });
      if (loading.size) setTimeout(() => { if (on && !removed) map.triggerRepaint(); }, 300);
    }
    if (moved) { level = pace.frame(now); clearTimeout(rest); rest = setTimeout(() => { pace.rest(); if (on && !removed) map.triggerRepaint(); }, 160); }
    const growing = [...tiles.values()].some((t) => now - t.born < 700 && t.patches.length);
    if (growing) map.triggerRepaint();
    const sharp = !moved && !growing;
    if (!moved && !dirty && !growing && drawnSharp) { shown = true; return; }
    const layers = Array.from({ length: 10 }, (_, i) => layerOf(i));
    if (layers[0] < 0) return;
    // ---- The trees' own picture ----
    const W = gl.drawingBufferWidth, H = gl.drawingBufferHeight, full = Math.min(1, Math.sqrt((phone ? 3e6 : 9e6) / (W * H)));
    surface(Math.max(1, Math.round(W * full)), Math.max(1, Math.round(H * full)));
    const scale = sharp ? 1 : Math.min(1, (tune.scale || LEVELS[level].scale) / full), w = Math.max(1, Math.round(target.width * scale)), h = Math.max(1, Math.round(target.height * scale));
    target.part = [w / target.width, h / target.height]; target.small = w < W * 0.95; info.width = w; info.height = h;
    gl.bindFramebuffer(gl.FRAMEBUFFER, target.frame); gl.viewport(0, 0, w, h);
    gl.disable(gl.BLEND); gl.disable(gl.CULL_FACE); gl.disable(gl.STENCIL_TEST); gl.disable(gl.SCISSOR_TEST); gl.enable(gl.DEPTH_TEST); gl.depthMask(true); gl.depthRange(0, 1); gl.colorMask(true, true, true, true);
    gl.clearColor(0, 0, 0, 0); gl.clearDepth(1); gl.clear(gl.COLOR_BUFFER_BIT | gl.DEPTH_BUFFER_BIT);
    const T0 = about({ x: eye.x, y: eye.y, unit: metre }), row = Math.hypot(T0[3], T0[7], T0[11]), a = (T0[2] * T0[3] + T0[6] * T0[7] + T0[10] * T0[11]) / (row * row), b = T0[14] - a * T0[15];
    const depth = terrain._fboDepthTexture?.texture;
    if (depth) {
      gl.useProgram(programs.ground.program); gl.activeTexture(gl.TEXTURE7); gl.bindTexture(gl.TEXTURE_2D, depth); gl.uniform1i(programs.ground.u_depth, 7); gl.uniform3f(programs.ground.u_plane, a, b, row);
      gl.colorMask(false, false, false, false); gl.depthFunc(gl.ALWAYS); gl.bindVertexArray(null); gl.drawArrays(gl.TRIANGLES, 0, 3); gl.colorMask(true, true, true, true);
    }
    gl.depthFunc(gl.LESS);
    const pixels = (Math.hypot(T0[1], T0[5], T0[9]) / row) * h / 2, far = reach(away), seen = [];
    for (const [key, o] of tiles) {
      if (!o.patches.length || !wanted.has(key)) continue;
      const T = about(o), at_ = [(eye.x - o.x) / o.unit, high, (eye.y - o.y) / o.unit], sides = planes(T); let any = null;
      for (const c of o.patches) {
        const y = c.at[1] * relief, r = c.radius * relief;
        if (sides.some((p) => p[0] * c.at[0] + p[1] * y + p[2] * c.at[2] + p[3] < -r)) continue;
        const d = Math.max(1, Math.hypot(c.at[0] - at_[0], y - at_[1], c.at[2] - at_[2]) - c.radius);
        if (d > far) continue;
        any ||= { T: new Float32Array(T), eye: at_, grow: stand * Math.min(1, (now - o.born) / 700 + 0.02) };
        seen.push({ c, d, o: any });
      }
    }
    seen.sort((p, q) => p.d - q.d);
    gl.activeTexture(gl.TEXTURE8); gl.bindTexture(gl.TEXTURE_2D_ARRAY, leaves); gl.activeTexture(gl.TEXTURE9); gl.bindTexture(gl.TEXTURE_2D_ARRAY, shape); gl.activeTexture(gl.TEXTURE10); gl.bindTexture(gl.TEXTURE_2D, hull);
    const tone = grade('aerial', map.getPaintProperty('aerial', 'raster-saturation') < 0), contrast = tone['raster-contrast'];
    let trees = 0;
    const { full: enough } = LEVELS[level];
    for (const pass of ['core', 'edge']) {
      const p = programs[pass]; let was = null, sides = 0;
      gl.useProgram(p.program);
      gl.uniform1i(p.u_leaves, 8); gl.uniform1i(p.u_shape, 9); gl.uniform1i(p.u_hull, 10); gl.uniform3fv(p.u_dir, DAY); gl.uniform1f(p.u_scale, pixels); gl.uniform1fv(p.u_layer, layers);
      gl.uniform4f(p.u_grade, -tone['raster-saturation'], 1 / (1 - contrast), tone['raster-brightness-min'], tone['raster-brightness-max']);
      for (const { c, d, o } of seen) {
        const px = (4 * pixels) / d, part = Math.max(0.2, Math.min(1, px / enough));
        if (pass === 'core' && px < tune.core) break; // the nearest first: the rest are smaller still
        if (o !== was) { was = o; gl.uniformMatrix4fv(p.u_matrix, false, o.T); gl.uniform3fv(p.u_eye, o.eye); gl.uniform3f(p.u_look, relief, o.grow, far); }
        const n = Math.ceil(c.count * part), s = pass === 'core' || px > tune.sides ? 8 : 4;
        if (s !== sides) { sides = s; gl.uniform1i(p.u_sides, s); }
        if (pass === 'edge') trees += n;
        gl.uniform2f(p.u_part, part, c.count); gl.bindVertexArray(c.array); gl.drawArraysInstanced(gl.TRIANGLE_FAN, 0, s, n);
      }
    }
    gl.bindVertexArray(null); gl.invalidateFramebuffer(gl.FRAMEBUFFER, [gl.DEPTH_ATTACHMENT]); gl.bindFramebuffer(gl.FRAMEBUFFER, null); gl.activeTexture(gl.TEXTURE0);
    info.trees = trees; info.patches = seen.length; dirty = false; drawnSharp = sharp; shown = true;
    if (!sharp && !moved && !growing) map.triggerRepaint();
  }
  function render() {
    if (!shown) return;
    const p = programs.lay;
    gl.disable(gl.DEPTH_TEST); gl.depthMask(false); gl.disable(gl.CULL_FACE); gl.enable(gl.BLEND); gl.blendEquation(gl.FUNC_ADD); gl.blendFunc(gl.ONE, gl.ONE_MINUS_SRC_ALPHA);
    gl.useProgram(p.program); gl.activeTexture(gl.TEXTURE7); gl.bindTexture(gl.TEXTURE_2D, target.texture); gl.uniform1i(p.u_trees, 7);
    gl.uniform4f(p.u_part, target.part[0], target.part[1], 1 / target.width, 1 / target.height);
    gl.bindVertexArray(null); gl.drawArrays(gl.TRIANGLES, 0, 3); gl.depthMask(true); gl.activeTexture(gl.TEXTURE0);
  }
  const layer = { id: 'forest', type: 'custom', renderingMode: '2d', onAdd() {}, prerender, render };
  const place = () => { if (on && !removed && !map.getLayer('forest')) { map.addLayer(layer, before && map.getLayer(before) ? before : undefined); map.triggerRepaint(); } };
  return {
    set(value) {
      on = Boolean(value); dirty = true; looked = 0;
      // The style only has to be in: isStyleLoaded() is false for as long as any tile is on its way.
      if (on) { if (map.style?._loaded) place(); else map.once('style.load', place); } else if (map.getLayer('forest')) map.removeLayer('forest');
    },
    get on() { return on; }, info, tune,
    /** Held at one level (0 to 4), or left to follow the device's speed. */
    hold(v) { pace.hold(v); level = v; dirty = true; }, auto() { pace.release(); }, get level() { return level; },
    remove() { removed = true; on = false; },
  };
}

/** What the trees cost here, in a corner of the map: for trying them on a phone (?trees). */
export function counter(map, wood) {
  window.forestTest = wood;
  const box = document.createElement('div'); box.className = 'tree-count';
  const cycle = document.createElement('button'); cycle.type = 'button';
  const text = document.createElement('span'); box.append(text, cycle); document.body.append(box);
  // Automatic, or held at one level.
  let held = 0; cycle.textContent = 'Auto';
  cycle.onclick = () => { held = (held + 1) % (LEVELS.length + 1); if (held) wood.hold(held - 1); else wood.auto(); cycle.textContent = held ? `Level ${held}` : 'Auto'; map.triggerRepaint(); };
  // Frames drawn in the last second the map was moving.
  let stamps = [], last = 0, fps = 0;
  map.on('render', () => { const now = performance.now(); if (now - last > 250) stamps = []; last = now; stamps.push(now); while (stamps[0] < now - 1000) stamps.shift(); if (stamps.length > 8) fps = Math.round(((stamps.length - 1) * 1000) / (now - stamps[0])); });
  setInterval(() => { const i = wood.info; text.textContent = !wood.on ? 'Trees off' : `${fps || '–'} fps · ${Math.round(i.trees / 1000)}k trees · detail ${wood.level + 1}/5${i.waiting ? ` · ${i.waiting} areas to load` : ''}`; }, 400);
}
