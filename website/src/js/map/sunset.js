// The flyover's Sunset: the same map in the light of a low sun, from the height data. Slopes
// towards the sun are warmer and brighter, the rest cooler and dimmer, mountains cast their
// shadows, and the sky is a sunset's. Only the light changes: the map's own colours are
// multiplied by it, not graded. It lives in the flyover's own map only, by adding to that
// map's terrain and sky shaders as they are compiled; the main map is as it was.
import { data as worker } from './workers.js';
import { EARTH, clamp, cover, lerp, lightAt, mercX, mercY, rad, smooth } from '../core/light.js';

const COMMON = `
precision highp float;
uniform highp float c_on, c_clear, c_stride; uniform highp vec3 c_dir, c_sun, c_shade, c_haze, c_glow, c_zenith;
vec3 cHaze(vec3 d) { return mix(c_haze, c_glow, pow(max(dot(d, c_dir), 0.), 5.) * .8); }`;
const GROUND = `${COMMON}
in highp vec3 v_cine;
uniform highp sampler2D c_near, c_far; uniform sampler2D c_nearN, c_farN;
uniform highp vec4 c_nearBox, c_farBox; uniform highp vec3 c_eye;
vec2 cIn(vec4 b, vec2 p) { return (p - b.xy) * b.zw; }
float cInside(vec2 q, float e) { vec2 m = min(q, 1. - q); return smoothstep(0., e, min(m.x, m.y)); }
float cHeight(vec2 p) { vec2 q = cIn(c_nearBox, p); return (cInside(q, .001) > .99 ? textureLod(c_near, q, 0.).r : textureLod(c_far, cIn(c_farBox, p), 0.).r) * .001; }
float cShadow(vec3 p) {
  float k = 1., d = .07;
  for (int i = 0; i < 17; i++) {
    vec3 q = p + c_dir * d;
    if (q.y > 3.8) break;
    k = min(k, (q.y - cHeight(q.xz)) * 8. / d);
    if (k < 0.) return 0.;
    d *= c_stride;
    if (d > 9.) break;
  }
  return smoothstep(0., 1., k);
}
vec3 cGround(vec3 photo) {
  vec3 p = v_cine;
  vec2 qn = cIn(c_nearBox, p.xz), qf = cIn(c_farBox, p.xz);
  vec3 n = normalize(mix(texture(c_farN, qf).xyz, texture(c_nearN, qn).xyz, cInside(qn, .04)) * 2. - 1.);
  float known = cInside(qf, .03);
  n = normalize(mix(vec3(0., 1., 0.), n, known));
  float facing = max(dot(n, c_dir), 0.);
  float lit = facing > 0. && known > 0. ? mix(1., cShadow(vec3(p.x, max(p.y, cHeight(p.xz)) + .02, p.z) + n * .02), known) : 1.;
  vec3 c = pow(photo, vec3(2.2)) * (c_sun * facing * lit + c_shade);
  // Snow in full sun keeps the light's colour and its shape.
  float top = max(c.r, max(c.g, c.b));
  if (top > .7) c *= (.7 + .3 * (1. - exp((.7 - top) / .3))) / top;
  vec3 v = p - c_eye; float D = length(v);
  return mix(pow(c, vec3(1. / 2.2)), cHaze(v / D), (1. - exp(-max(D - c_clear, 0.) * .006)) * .7);
}`;
const HEAVEN = `${COMMON}
uniform highp vec3 c_ahead, c_right, c_up; uniform highp vec2 c_view;
vec3 cHeaven() {
  vec2 s = gl_FragCoord.xy / c_view * 2. - 1.;
  vec3 d = normalize(c_ahead + c_right * s.x + c_up * s.y);
  return min(mix(cHaze(d), c_zenith, 1. - exp(-max(d.y, 0.) * 4.)) + c_glow * (pow(max(dot(d, c_dir), 0.), 900.) + pow(max(dot(d, c_dir), 0.), 60.) * .25), 1.);
}`;

/** MapLibre's own terrain and sky shaders, with the light added after their own colour. */
function extend(source) {
  if (source.includes('u_fog_ground_blend_opacity') && source.includes('u_texture')) return source.replace('void main() {', () => `${GROUND}\nvoid plain() {`) + '\nvoid main() { plain(); if (c_on > 0.) fragColor = vec4(mix(fragColor.rgb, cGround(texture(u_texture, vec2(v_texture_pos.x, 1. - v_texture_pos.y)).rgb), c_on), fragColor.a); }';
  if (source.includes('v_fog_depth=pos.z')) return source.replace('out float v_fog_depth;', 'out float v_fog_depth;out highp vec3 v_cine;uniform highp vec3 c_origin;').replace('v_texture_pos=a_pos3d.xy/8192.0;', 'v_texture_pos=a_pos3d.xy/8192.0;vec2 c_m=((u_projection_tile_mercator_coords.xy-c_origin.xy)+a_pos3d.xy*u_projection_tile_mercator_coords.zw)*c_origin.z;v_cine=vec3(c_m.x,(ele-ele_delta)*0.001,c_m.y);');
  if (source.includes('u_sky_horizon_blend') && source.includes('void main() {')) return source.replace('void main() {', () => `${HEAVEN}\nvoid plain() {`) + '\nvoid main() { plain(); if (c_on > 0.) fragColor = vec4(mix(fragColor.rgb, cHeaven(), c_on), 1.); }';
  return source;
}

const reliefs = new Map(); // the last routes' ground, for the export screen after the viewer
function relief(path) {
  const id = JSON.stringify(path.box);
  if (!reliefs.has(id)) {
    if (reliefs.size > 1) reliefs.delete(reliefs.keys().next().value);
    const get = (c) => worker.call({ type: 'relief', ...c }).then((r) => ({ ...c, ...r }));
    const p = Promise.all([get(cover(path.box, 7, path.lat0, 64, 14)), get(cover(path.box, 42, path.lat0, 36, 11))]);
    p.catch(() => reliefs.delete(id));
    reliefs.set(id, p);
  }
  return reliefs.get(id);
}

/** The sunset on one flyover map (made right after the map, before it first draws).
 * `load(path)` fetches the ground; then `set(on)`, and `light(u)` before each frame. */
export function sunset(map) {
  const gl = map.painter?.context?.gl;
  if (!(typeof WebGL2RenderingContext !== 'undefined' && gl instanceof WebGL2RenderingContext)) return null;
  const programs = new Map();
  let current = null, frame = 0, stride = 1.34, on = 0, wanted = 0, fade = 0, now = lightAt(0), ground = null, origin = [0, 0, 1], removed = false;
  const { shaderSource, useProgram, drawElements } = gl;
  gl.shaderSource = function (shader, source) { return shaderSource.call(gl, shader, extend(source)); };
  gl.useProgram = function (p) { current = p; return useProgram.call(gl, p); };
  gl.drawElements = function (...a) {
    if (current) {
      let p = programs.get(current);
      if (p === undefined) { p = gl.getUniformLocation(current, 'c_on') ? { at: {}, frame: -1 } : null; programs.set(current, p); }
      if (p && p.frame !== frame) { p.frame = frame; upload(current, p); }
    }
    return drawElements.apply(gl, a);
  };
  const ended = () => { frame++; };
  map.on('render', ended);

  function upload(program, p) {
    const u = (name) => (name in p.at ? p.at[name] : (p.at[name] = gl.getUniformLocation(program, name)));
    gl.uniform1f(u('c_on'), ground ? on : 0);
    gl.uniform3fv(u('c_origin'), origin);
    // Every sampler has its own unit whether or not the look is on (two kinds may not share one).
    if (u('c_near')) ['c_near', 'c_far', 'c_nearN', 'c_farN'].forEach((n, i) => gl.uniform1i(u(n), 12 + i));
    if (!ground || on <= 0) return;
    for (const [n, k] of [['c_dir', 'dir'], ['c_sun', 'sun'], ['c_shade', 'shade'], ['c_haze', 'haze'], ['c_glow', 'glow'], ['c_zenith', 'zenith']]) gl.uniform3fv(u(n), now[k]);
    gl.uniform1f(u('c_stride'), stride);
    const t = map._camera.transform, b = t.bearing * rad, q = t.pitch * rad, tan = t.height / 2 / t.cameraToCenterDistance, wide = tan * (t.width / t.height);
    if (u('c_near')) {
      const eye = t.getCameraLngLat();
      // The haze begins past what the camera looks at, so the route itself is always clear.
      gl.uniform1f(u('c_clear'), t.cameraToCenterDistance / t.pixelsPerMeter / 1000);
      gl.uniform3f(u('c_eye'), (mercX(eye.lng) - origin[0]) * origin[2], t.getCameraAltitude() / 1000, (mercY(eye.lat) - origin[1]) * origin[2]);
      gl.uniform4fv(u('c_nearBox'), ground.near.box); gl.uniform4fv(u('c_farBox'), ground.far.box);
      const active = gl.getParameter(gl.ACTIVE_TEXTURE);
      [ground.near.heights, ground.far.heights, ground.near.normals, ground.far.normals].forEach((x, i) => { gl.activeTexture(gl.TEXTURE12 + i); gl.bindTexture(gl.TEXTURE_2D, x); });
      gl.activeTexture(active);
    } else {
      gl.uniform3f(u('c_ahead'), Math.sin(b) * Math.sin(q), -Math.cos(q), -Math.cos(b) * Math.sin(q));
      gl.uniform3f(u('c_right'), Math.cos(b) * wide, 0, Math.sin(b) * wide);
      gl.uniform3f(u('c_up'), Math.sin(b) * Math.cos(q) * tan, Math.sin(q) * tan, -Math.cos(b) * Math.cos(q) * tan);
      gl.uniform2f(u('c_view'), gl.drawingBufferWidth, gl.drawingBufferHeight);
    }
  }
  function texture(internal, format, type, w, h, pixels, mips) {
    const t = gl.createTexture();
    gl.bindTexture(gl.TEXTURE_2D, t);
    gl.texImage2D(gl.TEXTURE_2D, 0, internal, w, h, 0, format, type, pixels);
    for (const [k, v] of [[gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE], [gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE], [gl.TEXTURE_MAG_FILTER, gl.LINEAR], [gl.TEXTURE_MIN_FILTER, mips ? gl.LINEAR_MIPMAP_LINEAR : gl.LINEAR]]) gl.texParameteri(gl.TEXTURE_2D, k, v);
    if (mips) gl.generateMipmap(gl.TEXTURE_2D);
    return t;
  }
  function make(r) {
    const n = 2 ** r.z;
    return {
      heights: texture(gl.R16F, gl.RED, gl.HALF_FLOAT, r.w, r.h, r.heights), normals: texture(gl.RGBA8, gl.RGBA, gl.UNSIGNED_BYTE, r.w, r.h, r.normals, true),
      box: [(r.x / n - origin[0]) * origin[2], (r.y / n - origin[1]) * origin[2], n / r.nx / origin[2], n / r.ny / origin[2]],
    };
  }
  const step = (to, ms) => {
    cancelAnimationFrame(fade); wanted = to;
    if (!ms) { on = to; map.triggerRepaint(); return; }
    const from = on, start = performance.now();
    const tick = (time) => { if (removed) return; const k = clamp((time - start) / ms, 0, 1); on = lerp(from, to, smooth(k)); map.triggerRepaint(); if (k < 1) fade = requestAnimationFrame(tick); };
    fade = requestAnimationFrame(tick);
  };
  return {
    async load(path) {
      const [near, far] = await relief(path);
      if (removed) return false;
      // Everything is measured from a tile corner near the route, so the numbers stay exact.
      const o = 4096, mid = path.p[Math.floor(path.p.length / 2)];
      origin = [Math.floor(mercX(mid[0]) * o) / o, Math.floor(mercY(mid[1]) * o) / o, EARTH * Math.cos(path.lat0 * rad)];
      gl.pixelStorei(gl.UNPACK_FLIP_Y_WEBGL, false); gl.pixelStorei(gl.UNPACK_PREMULTIPLY_ALPHA_WEBGL, false); gl.pixelStorei(gl.UNPACK_ALIGNMENT, 1);
      gl.activeTexture(gl.TEXTURE12);
      ground = { near: make(near), far: make(far) };
      map.painter.context.setDirty();
      return true;
    },
    /** On or off, over `ms`. */
    set(value, ms = 0) { step(value ? 1 : 0, ms); },
    get ready() { return Boolean(ground); },
    get on() { return wanted > 0 && Boolean(ground); },
    light(u) { now = lightAt(u); },
    /** The light as it is now, for what stands on the ground (trees.js); null when off. */
    get look() { return on > 0.5 && ground ? now : null; },
    /** Fewer steps to each shadow (its edges a little rougher), for a device that can't keep up. */
    lighter() { stride = 1.75; },
    remove() { removed = true; cancelAnimationFrame(fade); map.off('render', ended); },
  };
}
