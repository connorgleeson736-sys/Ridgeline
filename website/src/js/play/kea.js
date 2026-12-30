// The kea: a small paper bird drawn in 3D over the terrain (a MapLibre custom layer), its
// wings beating, about the same size on screen however far the camera is. Also the
// lookouts' sight lines to it, when they have it in view.
import { lonToX, latToY } from '../core/geo.js';

const VERTEX = 'attribute vec3 a_pos; attribute vec4 a_color; uniform mat4 u_matrix; varying vec4 v_color; void main() { v_color = a_color; gl_Position = u_matrix * vec4(a_pos, 1.0); gl_Position.z -= 0.00005 * gl_Position.w; }';
const FRAGMENT = 'precision mediump float; varying vec4 v_color; void main() { gl_FragColor = vec4(v_color.rgb * v_color.a, v_color.a); }';
const OLIVE = [0.52, 0.55, 0.22], DARK = [0.36, 0.39, 0.18], ORANGE = [0.88, 0.35, 0.09], BEAK = [0.16, 0.16, 0.17], BOOT = [0.45, 0.26, 0.13], SOLE = [0.15, 0.13, 0.12];

/** The bird as triangles [a, b, c, colour]: x right, y ahead, z up; a wing is about 1 long. */
function bird(flap, boot) {
  const out = [], tri = (a, b, c, color) => out.push([a, b, c, color]), quad = (a, b, c, d, color) => { tri(a, b, c, color); tri(a, c, d, color); };
  const spindle = (back, front, y, z, r, color) => {
    const ring = Array.from({ length: 6 }, (_, i) => { const t = (i / 6) * Math.PI * 2; return [Math.cos(t) * r, y, z + Math.sin(t) * r]; });
    ring.forEach((p, i) => { const q = ring[(i + 1) % 6]; tri(back, p, q, color); tri(front, q, p, color); });
  };
  spindle([0, -0.6, 0.02], [0, 0.55, 0.06], 0.08, 0, 0.17, OLIVE);
  spindle([0, 0.3, 0.05], [0, 0.72, 0.06], 0.52, 0.09, 0.13, OLIVE);
  for (const s of [-1, 1]) tri([0.05 * s, 0.64, 0.12], [0, 0.88, -0.06], [0, 0.62, 0], BEAK);
  tri([-0.05, 0.64, 0.12], [0.05, 0.64, 0.12], [0, 0.88, -0.06], BEAK);
  for (const [a, b] of [[-0.24, -0.09], [-0.075, 0.075], [0.09, 0.24]]) { quad([a * 0.4, -0.45, 0.03], [b * 0.4, -0.45, 0.03], [b * 0.8, -0.76, 0.02], [a * 0.8, -0.76, 0.02], ORANGE); quad([a * 0.8, -0.76, 0.02], [b * 0.8, -0.76, 0.02], [b, -1, 0], [a, -1, 0], DARK); }
  // The wings: an inner panel and an outer one that lags it, with parted feathers.
  const inner = Math.sin(flap) * 0.55 + 0.12, outer = inner + Math.sin(flap - 0.9) * 0.45;
  const at = (s, x, y) => { const i = Math.min(x, 0.5), o = Math.max(0, x - 0.5); return [s * (0.1 + i * Math.cos(inner) + o * Math.cos(outer)), y, 0.08 + i * Math.sin(inner) + o * Math.sin(outer)]; };
  for (const s of [-1, 1]) {
    quad(at(s, 0, 0.3), at(s, 0.5, 0.42), at(s, 0.5, 0.05), at(s, 0, 0), OLIVE);
    quad(at(s, 0, 0), at(s, 0.5, 0.05), at(s, 0.5, -0.1), at(s, 0, -0.14), ORANGE);
    quad(at(s, 0, -0.14), at(s, 0.5, -0.1), at(s, 0.5, -0.24), at(s, 0, -0.28), DARK);
    for (const [y0, y1, x, y] of [[0.42, 0.24, 1.12, 0.2], [0.26, 0.08, 1.1, 0], [0.1, -0.08, 1, -0.17], [-0.06, -0.24, 0.86, -0.3]]) tri(at(s, 0.5, y0), at(s, x, y), at(s, 0.5, y1), y0 > 0.2 ? OLIVE : DARK);
  }
  if (boot) {
    const box = (x0, x1, y0, y1, z0, z1, color) => { const p = (i, j, k) => [i ? x1 : x0, j ? y1 : y0, k ? z1 : z0]; for (const f of [[[0, 0, 0], [1, 0, 0], [1, 1, 0], [0, 1, 0]], [[0, 0, 1], [1, 0, 1], [1, 1, 1], [0, 1, 1]], [[0, 0, 0], [1, 0, 0], [1, 0, 1], [0, 0, 1]], [[0, 1, 0], [1, 1, 0], [1, 1, 1], [0, 1, 1]], [[0, 0, 0], [0, 1, 0], [0, 1, 1], [0, 0, 1]], [[1, 0, 0], [1, 1, 0], [1, 1, 1], [1, 0, 1]]]) quad(...f.map((q) => p(...q)), color); };
    box(-0.015, 0.015, -0.03, 0, -0.5, 0, SOLE); box(-0.15, 0.15, -0.2, 0.14, -1.1, -0.5, BOOT); box(-0.15, 0.15, -0.2, 0.5, -1.1, -0.84, BOOT); box(-0.18, 0.18, -0.24, 0.54, -1.22, -1.1, SOLE);
  }
  return out;
}

/** Adds the kea to a map. `set({ p, alt, heading, bank, climb, flap, boot, rays })` places it
 * (rays: [[point, altitude], …] of the lookouts who see it); set(null) hides it. */
export function addKea(map, id = 'kea') {
  let state = null, program = null, buffer = null, matrix = null;
  const layer = {
    id, type: 'custom', renderingMode: '3d',
    onAdd(_, gl) {
      const shader = (type, code) => { const s = gl.createShader(type); gl.shaderSource(s, code); gl.compileShader(s); if (!gl.getShaderParameter(s, gl.COMPILE_STATUS)) console.warn('Kea', gl.getShaderInfoLog(s)); return s; };
      program = gl.createProgram();
      gl.attachShader(program, shader(gl.VERTEX_SHADER, VERTEX)); gl.attachShader(program, shader(gl.FRAGMENT_SHADER, FRAGMENT));
      gl.linkProgram(program);
      matrix = gl.getUniformLocation(program, 'u_matrix');
      buffer = gl.createBuffer();
    },
    render(gl, args) {
      if (!state || !program) return;
      const { p, alt, heading, bank = 0, climb = 0, flap = 0, boot = false, rays = [] } = state;
      const mz = 1 / (40_075_016.686 * Math.cos((p[1] * Math.PI) / 180)), size = 46 / (512 * 2 ** map.getZoom() * mz);
      // The camera's matrix about the kea, in metres (east, north, up).
      const M = args.defaultProjectionData.mainMatrix, T = new Float32Array(16), o = [lonToX(p[0]), latToY(p[1]), alt * mz];
      for (let r = 0; r < 4; r++) { T[r] = M[r] * mz; T[4 + r] = -M[4 + r] * mz; T[8 + r] = M[8 + r] * mz; T[12 + r] = M[r] * o[0] + M[4 + r] * o[1] + M[8 + r] * o[2] + M[12 + r]; }
      const data = [], push = (v, c, a) => data.push(v[0], v[1], v[2], c[0], c[1], c[2], a);
      const h = (heading * Math.PI) / 180, [ch, sh, cb, sb, cc, sc] = [Math.cos(h), Math.sin(h), Math.cos(bank), Math.sin(bank), Math.cos(climb), Math.sin(climb)];
      const turn = ([x, y, z]) => { const x1 = x * cb + z * sb, z1 = -x * sb + z * cb, y2 = y * cc - z1 * sc, z2 = y * sc + z1 * cc; return [(x1 * ch + y2 * sh) * size, (-x1 * sh + y2 * ch) * size, z2 * size]; };
      for (const [a, b, c, color] of bird(flap, boot)) {
        const v = [a, b, c].map(turn), u = v[1].map((q, i) => q - v[0][i]), w = v[2].map((q, i) => q - v[0][i]);
        const n = [u[1] * w[2] - u[2] * w[1], u[2] * w[0] - u[0] * w[2], u[0] * w[1] - u[1] * w[0]], l = Math.hypot(...n) || 1;
        // Lit from the north-west and above, either side of a panel alike.
        const light = 0.72 + 0.4 * Math.abs((-0.4 * n[0] + 0.4 * n[1] + 0.82 * n[2]) / l);
        for (const q of v) push(q, color.map((k) => Math.min(1, k * light)), 1);
      }
      const solid = data.length / 7, wide = size * 0.05;
      for (const [q, up] of rays) {
        const e = (lonToX(q[0]) - o[0]) / mz, n = -(latToY(q[1]) - o[1]) / mz, z = up - alt, l = Math.hypot(e, n) || 1, sx = (-n / l) * wide, sy = (e / l) * wide, red = [1, 0.25, 0.15];
        for (const [dx, dy, dz] of [[sx, sy, 0], [0, 0, wide]]) {
          const A = [dx, dy, dz], B = [-dx, -dy, -dz], C = [e + dx, n + dy, z + dz], D = [e - dx, n - dy, z - dz];
          push(A, red, 0.9); push(B, red, 0.9); push(C, red, 0.45); push(B, red, 0.9); push(D, red, 0.45); push(C, red, 0.45);
        }
      }
      gl.useProgram(program);
      gl.uniformMatrix4fv(matrix, false, T);
      gl.bindBuffer(gl.ARRAY_BUFFER, buffer);
      gl.bufferData(gl.ARRAY_BUFFER, new Float32Array(data), gl.DYNAMIC_DRAW);
      for (const [name, n, at] of [['a_pos', 3, 0], ['a_color', 4, 12]]) { const l = gl.getAttribLocation(program, name); gl.enableVertexAttribArray(l); gl.vertexAttribPointer(l, n, gl.FLOAT, false, 28, at); }
      gl.disable(gl.CULL_FACE); gl.disable(gl.STENCIL_TEST);
      gl.enable(gl.BLEND); gl.blendFunc(gl.ONE, gl.ONE_MINUS_SRC_ALPHA);
      gl.enable(gl.DEPTH_TEST); gl.depthFunc(gl.LEQUAL); gl.depthMask(true);
      gl.drawArrays(gl.TRIANGLES, 0, solid);
      gl.depthMask(false);
      if (rays.length) gl.drawArrays(gl.TRIANGLES, solid, data.length / 7 - solid);
    },
  };
  map.addLayer(layer);
  return { set(next) { state = next; map.triggerRepaint(); } };
}
