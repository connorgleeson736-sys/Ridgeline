// The flyover's ground, the same from the first frame to the last. MapLibre draws terrain
// from height tiles picked by the distance to the camera, so as a hill comes nearer its
// heights are swapped for finer ones, and ridges change shape. Here the route's heights are
// fetched once, as finely as the route's length allows, and every terrain tile takes its
// heights from them whatever its own zoom. In the flyover's own map only, by adding to that
// map's shaders as they are compiled; the main map is as it was.
import { data as worker } from './workers.js';
import { clamp, cover, lerp, mercX, mercY, smooth } from '../core/light.js';

const GROUND = `
uniform highp float g_on; uniform highp sampler2D g_near, g_far; uniform highp vec3 g_origin; uniform highp vec4 g_nearBox, g_farBox;
float gRead(highp sampler2D t, vec2 q) {
  ivec2 size = textureSize(t, 0); vec2 c = q * vec2(size) - .5, f = fract(c); ivec2 i = ivec2(floor(c)), hi = size - 1;
  float a = texelFetch(t, clamp(i, ivec2(0), hi), 0).r, b = texelFetch(t, clamp(i + ivec2(1, 0), ivec2(0), hi), 0).r;
  float d = texelFetch(t, clamp(i + ivec2(0, 1), ivec2(0), hi), 0).r, e = texelFetch(t, clamp(i + 1, ivec2(0), hi), 0).r;
  return min(min(a, b), min(d, e)) < -9000. ? -9999. : mix(mix(a, b, f.x), mix(d, e, f.x), f.y);
}
float gEdge(vec2 q) { vec2 m = min(q, 1. - q); return smoothstep(0., .05, min(m.x, m.y)); }
float gGround(vec2 pos, float own) {
  if (g_on <= 0.) return own;
  vec2 m = (u_projection_tile_mercator_coords.xy - g_origin.xy) + pos * u_projection_tile_mercator_coords.zw;
  vec2 n = (m - g_nearBox.xy) * g_nearBox.zw, f = (m - g_farBox.xy) * g_farBox.zw;
  float h = own, inside = gEdge(f);
  if (inside > 0.) { float v = gRead(g_far, f); if (v > -9000.) h = mix(own, v, inside); }
  inside = gEdge(n);
  if (inside > 0.) { float v = gRead(g_near, n); if (v > -9000.) h = mix(h, v, inside); }
  return mix(own, h, g_on);
}
`;
/** MapLibre's shaders that stand on the terrain, reading their heights from ours. */
function extend(source) {
  const own = 'return elevation*u_terrain_exaggeration;';
  if (!source.includes(own) || !source.includes('u_projection_tile_mercator_coords;') || !source.includes('void main() {')) return source;
  return source.replace(own, 'return gGround(pos,elevation)*u_terrain_exaggeration;').replace('float get_elevation(vec2 pos) {', 'float gGround(vec2 pos,float own);float get_elevation(vec2 pos) {').replace('void main() {', () => `${GROUND}void main() {`);
}

const kept = new Map(); // the last routes' heights: the viewer's, then the export's
function heights(path, fine) {
  const id = `${fine}${JSON.stringify(path.box)}`;
  if (!kept.has(id)) {
    if (kept.size > 1) kept.delete(kept.keys().next().value);
    const get = (c) => worker.call({ type: 'relief', exact: true, ...c }).then((r) => ({ ...c, ...r }));
    // The view reaches further on a long route, whose camera stands further off.
    const reach = clamp(path.L / 4000, 6, 16);
    const p = Promise.all([get(cover(path.box, reach, path.lat0, fine ? 144 : 64, 14)), get(cover(path.box, 42, path.lat0, fine ? 100 : 36, 12))]);
    p.catch(() => kept.delete(id));
    kept.set(id, p);
  }
  return kept.get(id);
}

/** The fixed ground on one flyover map (made right after the map, before it first draws):
 * `load(path, { fine, ms })` fetches it and eases it in over `ms`; `fine` for a video. */
export function ground(map) {
  const gl = map.painter?.context?.gl;
  if (!(typeof WebGL2RenderingContext !== 'undefined' && gl instanceof WebGL2RenderingContext)) return null;
  const programs = new Map();
  let current = null, frame = 0, on = 0, fade = 0, set = null, origin = [0, 0, 0], removed = false;
  const { shaderSource, useProgram, drawElements } = gl;
  gl.shaderSource = function (shader, source) { return shaderSource.call(gl, shader, extend(source)); };
  gl.useProgram = function (p) { current = p; return useProgram.call(gl, p); };
  gl.drawElements = function (...a) {
    if (current) {
      let p = programs.get(current);
      if (p === undefined) { p = gl.getUniformLocation(current, 'g_on') ? { at: {}, frame: -1 } : null; programs.set(current, p); }
      if (p && p.frame !== frame) { p.frame = frame; upload(current, p); }
    }
    return drawElements.apply(gl, a);
  };
  const ended = () => { frame++; };
  map.on('render', ended);
  function upload(program, p) {
    const u = (name) => (name in p.at ? p.at[name] : (p.at[name] = gl.getUniformLocation(program, name)));
    gl.uniform1f(u('g_on'), set ? on : 0);
    gl.uniform1i(u('g_near'), 10); gl.uniform1i(u('g_far'), 11);
    if (!set) return;
    gl.uniform3fv(u('g_origin'), origin); gl.uniform4fv(u('g_nearBox'), set[0].box); gl.uniform4fv(u('g_farBox'), set[1].box);
    const active = gl.getParameter(gl.ACTIVE_TEXTURE);
    set.forEach((s, i) => { gl.activeTexture(gl.TEXTURE10 + i); gl.bindTexture(gl.TEXTURE_2D, s.texture); });
    gl.activeTexture(active);
  }
  function make(r) {
    const n = 2 ** r.z, texture = gl.createTexture();
    gl.bindTexture(gl.TEXTURE_2D, texture);
    gl.texImage2D(gl.TEXTURE_2D, 0, gl.R32F, r.w, r.h, 0, gl.RED, gl.FLOAT, r.heights);
    for (const [k, v] of [[gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE], [gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE], [gl.TEXTURE_MAG_FILTER, gl.NEAREST], [gl.TEXTURE_MIN_FILTER, gl.NEAREST]]) gl.texParameteri(gl.TEXTURE_2D, k, v);
    return { texture, box: [r.x / n - origin[0], r.y / n - origin[1], n / r.nx, n / r.ny] };
  }
  return {
    async load(path, { fine = false, ms = 0 } = {}) {
      const got = await heights(path, fine);
      if (removed) return;
      // Measured from a tile corner near the route, so the numbers stay exact.
      const o = 4096, mid = path.p[Math.floor(path.p.length / 2)];
      origin = [Math.floor(mercX(mid[0]) * o) / o, Math.floor(mercY(mid[1]) * o) / o, 0];
      gl.pixelStorei(gl.UNPACK_FLIP_Y_WEBGL, false); gl.pixelStorei(gl.UNPACK_PREMULTIPLY_ALPHA_WEBGL, false); gl.pixelStorei(gl.UNPACK_ALIGNMENT, 1);
      gl.activeTexture(gl.TEXTURE10);
      set = got.map(make);
      map.painter.context.setDirty();
      if (!ms) { on = 1; map.triggerRepaint(); return; }
      const start = performance.now();
      const tick = (time) => { if (removed) return; const k = clamp((time - start) / ms, 0, 1); on = lerp(0, 1, smooth(k)); map.triggerRepaint(); if (k < 1) fade = requestAnimationFrame(tick); };
      fade = requestAnimationFrame(tick);
    },
    get on() { return on; },
    remove() { removed = true; cancelAnimationFrame(fade); map.off('render', ended); },
  };
}

/** The terrain in smaller tiles (`size` in place of 512 pixels), so more points across the
 * same hill and less of a change from one tile zoom to the next. Each tile's picture shrinks
 * to match: the imagery keeps its sharpness and memory. */
export function finerMesh(map, size) {
  const t = map.terrain?.tileManager, rtt = map.painter?.renderToTexture;
  if (!t?.tileManager || !rtt?.rttSize || !(t.tileSize > size)) return;
  rtt.rttSize *= size / t.tileSize;
  t.tileSize = size; t.tileManager.tileSize = size;
  t.releaseAllRTT?.();
  map.triggerRepaint();
}
