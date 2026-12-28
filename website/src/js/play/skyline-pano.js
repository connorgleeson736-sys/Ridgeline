// Wop Wops' view: a picture all the way round, drawn ahead from the map's own terrain
// and photographs (tools/skyline/panoramas.py), and turned by the graphics chip. Turning loads
// nothing: a view is a small picture, then a medium one, then the full one in squares, the ones
// being looked at first. Squares are decoded off the main thread and handed over one a frame.
import { el } from '../map/ui.js';
import { clamp } from '../core/light.js';
import { reducedMotion } from './basics.js';
import config from '../map/config.js';

const RAD = Math.PI / 180, TOP = 46, BOTTOM = -62; // as panoramas.py draws them
// The pictures are with the map's own on the tiles host, which serves them without the site's Worker.
const HOST = (config.overviewUrl || '').replace(/\/$/, '');
// Squares across and down, by a view's `d`: 57 pixels a degree, or the first ones' 28.
const SIZES = { 1: { root: `${HOST}/sky/v1`, cols: 10, rows: 3, kept: 20 }, 2: { root: `${HOST}/sky/v2`, cols: 20, rows: 6, kept: 40 } };
const STEP = 24; // a square's mesh
const wide = () => clamp(innerWidth < innerHeight ? 58 : 44, 20, 70);
export const idOf = (p) => `${Math.floor(p[0] * 1e4 + 0.5)}-${Math.floor(-p[1] * 1e4 + 0.5)}`;
const apart = (a, b) => Math.abs(((((a - b) % 360) + 540) % 360) - 180);

const VERTEX = `#version 300 es
in vec2 at; uniform vec4 square; uniform vec4 turn; uniform vec2 lens; out vec2 whole; out vec2 part;
void main() {
  part = at; whole = square.xy + at * square.zw;
  float az = whole.x * 6.283185307, h = radians(mix(${TOP}., ${BOTTOM}., whole.y));
  vec3 d = vec3(cos(h) * sin(az), cos(h) * cos(az), sin(h));
  float x = d.x * turn.y - d.y * turn.x, y = d.x * turn.x + d.y * turn.y;
  float ahead = y * turn.w + d.z * turn.z, high = d.z * turn.w - y * turn.z;
  gl_Position = vec4(x * lens.x, high * lens.y, 0., ahead);
}`;
const PIXEL = `#version 300 es
precision highp float;
in vec2 whole; in vec2 part; uniform sampler2D small, medium, full; uniform vec2 sharp; out vec4 colour;
void main() {
  vec3 c = sharp.x < 1. ? texture(small, whole).rgb : vec3(0.);
  if (sharp.x > 0.) c = mix(c, texture(medium, whole).rgb, sharp.x);
  if (sharp.y > 0.) c = mix(c, texture(full, part, -.4).rgb, sharp.y);
  colour = vec4(c, 1.);
}`;

/** One view's pictures: fetched whole, and decoded as they are wanted. */
class Pictures {
  constructor(view) {
    this.view = view; this.size = SIZES[view.d] || SIZES[1]; this.stop = new AbortController(); this.files = new Map(); this.squares = new Map(); this.base = [null, null];
    const get = (name, priority) => this.fetch(name, priority);
    // The small one is enough to stand in; the medium one, to look at.
    this.small = this.lay(0, get('0', 'high'));
    this.seen = this.lay(1, get('1', 'high'));
    for (const p of [this.small, this.seen]) p.catch(() => {});
  }
  fetch(name, priority) {
    let p = this.files.get(name);
    if (!p) {
      p = (async () => {
        for (let go = 0; ; go++) {
          try { const r = await fetch(`${this.size.root}/${idOf(this.view.p)}/${name}.webp`, { priority, signal: this.stop.signal }); if (!r.ok) throw new Error(`View ${r.status}`); return await r.blob(); } catch (e) { if (this.stop.signal.aborted || go >= 3) throw e; await new Promise((d) => setTimeout(d, 500 * 2 ** go)); }
        }
      })();
      p.catch(() => this.files.delete(name));
      this.files.set(name, p);
    }
    return p;
  }
  async lay(i, file) { this.base[i] = { image: await createImageBitmap(await file) }; this.changed?.(); }
  /** How far, in degrees, a square's middle is from a way of facing. */
  far([x, y], face, up) { return Math.hypot(apart((x + 0.5) * (360 / this.size.cols), face), TOP - (y + 0.5) * ((TOP - BOTTOM) / this.size.rows) - up); }
  /** Fetches the squares within `reach` degrees of a way of facing, nearest first. */
  async all(face, up, reach = 400) {
    await this.seen;
    const { cols, rows } = this.size, list = Array.from({ length: cols * rows }, (_, i) => [i % cols, Math.floor(i / cols)]).filter((q) => this.far(q, face, up) < reach).sort((a, b) => this.far(a, face, up) - this.far(b, face, up));
    await Promise.all(Array.from({ length: 6 }, async () => { for (let q; !this.gone && (q = list.shift());) await this.fetch(q.join('-'), 'auto'); }));
  }
  drop(gl) {
    this.stop.abort(); this.gone = true;
    for (const t of [...this.base, ...this.squares.values()]) { t?.image?.close?.(); if (t?.texture) gl.deleteTexture(t.texture); }
    this.squares.clear(); this.base = [null, null];
  }
}
/** `parent`: where it goes; `onTurn(viewer)`: after every change of view. */
export function makeViewer(parent, onTurn = () => {}) {
  const canvas = el('canvas', { class: 'pano' }); parent.append(canvas);
  const gl = canvas.getContext('webgl2', { alpha: false, antialias: false, depth: false, powerPreference: 'high-performance' });
  if (!gl) throw new Error('No WebGL');
  let program, where, count, now = null, coming = null, face = 0, up = 0, fov = wide(), frame = 0, lost = false;

  function setUp() {
    const shader = (type, text) => { const s = gl.createShader(type); gl.shaderSource(s, text); gl.compileShader(s); gl.attachShader(program, s); };
    program = gl.createProgram(); shader(gl.VERTEX_SHADER, VERTEX); shader(gl.FRAGMENT_SHADER, PIXEL); gl.linkProgram(program);
    if (!gl.getProgramParameter(program, gl.LINK_STATUS) && !gl.isContextLost()) throw new Error(gl.getProgramInfoLog(program));
    gl.useProgram(program);
    where = Object.fromEntries(['square', 'turn', 'lens', 'sharp', 'small', 'medium', 'full'].map((n) => [n, gl.getUniformLocation(program, n)]));
    ['small', 'medium', 'full'].forEach((n, i) => gl.uniform1i(where[n], i));
    const at = [], index = [];
    for (let y = 0; y <= STEP; y++) for (let x = 0; x <= STEP; x++) at.push(x / STEP, y / STEP);
    for (let y = 0; y < STEP; y++) for (let x = 0; x < STEP; x++) { const a = y * (STEP + 1) + x, b = a + STEP + 1; index.push(a, b, a + 1, a + 1, b, b + 1); }
    gl.bindBuffer(gl.ARRAY_BUFFER, gl.createBuffer()); gl.bufferData(gl.ARRAY_BUFFER, new Float32Array(at), gl.STATIC_DRAW);
    gl.bindBuffer(gl.ELEMENT_ARRAY_BUFFER, gl.createBuffer()); gl.bufferData(gl.ELEMENT_ARRAY_BUFFER, new Uint16Array(index), gl.STATIC_DRAW);
    const a = gl.getAttribLocation(program, 'at'); gl.enableVertexAttribArray(a); gl.vertexAttribPointer(a, 2, gl.FLOAT, false, 0, 0);
    count = index.length;
  }
  function upload(t, round) {
    t.texture = gl.createTexture();
    gl.activeTexture(gl.TEXTURE0); gl.bindTexture(gl.TEXTURE_2D, t.texture);
    gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGB8, gl.RGB, gl.UNSIGNED_BYTE, t.image);
    gl.generateMipmap(gl.TEXTURE_2D);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR_MIPMAP_LINEAR);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, round ? gl.REPEAT : gl.CLAMP_TO_EDGE); gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
    t.image.close(); t.image = null; t.since = performance.now();
  }
  const across = () => 2 * Math.atan(Math.tan((fov / 2) * RAD) * (canvas.clientWidth / canvas.clientHeight || 1)) / RAD;

  /** The squares in view and those either side: decoded, and the furthest given up. */
  function tend() {
    if (!now?.base[1]) return;
    const { cols, rows, kept } = now.size, down = (TOP - BOTTOM) / rows, list = [];
    // Looking up or down, the picture's meridians crowd together: more of the way round is in view.
    const reach = Math.min(180, across() / 2 / Math.max(0.5, Math.cos(up * RAD))) + 360 / cols, tall = fov / 2 + down * 0.75;
    for (let y = 0; y < rows; y++) for (let x = 0; x < cols; x++) if (apart((x + 0.5) * (360 / cols), face) < reach && Math.abs(TOP - (y + 0.5) * down - up) < tall) list.push([x, y]);
    list.sort((a, b) => now.far(a, face, up) - now.far(b, face, up));
    const p = now;
    for (const s of list.slice(0, kept)) {
      const k = s.join('-');
      if (p.squares.has(k)) continue;
      const t = { s }; p.squares.set(k, t);
      p.fetch(k, 'high').then((b) => createImageBitmap(b)).then((image) => { if (p.gone || p.squares.get(k) !== t) { image.close(); return; } t.image = image; draw(); }).catch(() => { if (p.squares.get(k) === t) p.squares.delete(k); });
    }
    if (p.squares.size > kept) for (const [k, t] of [...p.squares].sort((a, b) => p.far(b[1].s, face, up) - p.far(a[1].s, face, up)).slice(0, p.squares.size - kept)) { p.squares.delete(k); t.image?.close?.(); if (t.texture) gl.deleteTexture(t.texture); }
  }
  function draw() { if (!frame && !lost) frame = requestAnimationFrame(paint); }
  function paint(time) {
    frame = 0;
    if (lost) return;
    const ratio = Math.min(devicePixelRatio || 1, 3), w = Math.round(canvas.clientWidth * ratio), h = Math.round(canvas.clientHeight * ratio);
    if (!w || !h) return;
    if (canvas.width !== w || canvas.height !== h) { canvas.width = w; canvas.height = h; }
    tend();
    if (!now?.base[0] && !now?.base[1]) return;
    // One picture handed over a frame, so turning never stutters.
    let busy = false;
    for (const t of [...now.base, ...now.squares.values()]) if (t?.image) { if (busy) { draw(); break; } upload(t, now.base.includes(t)); busy = true; }
    // Coming into focus over a fifth of a second.
    const shown = (t) => { if (!t?.texture) return 0; const k = reducedMotion ? 1 : clamp((time - t.since) / 220, 0, 1); if (k < 1) draw(); return k; };
    const [small, medium] = now.base, full = now.base.find((t) => t?.texture); if (!full) return;
    gl.viewport(0, 0, w, h);
    const f = 1 / Math.tan((fov / 2) * RAD);
    gl.uniform4f(where.turn, Math.sin(face * RAD), Math.cos(face * RAD), Math.sin(up * RAD), Math.cos(up * RAD)); gl.uniform2f(where.lens, (f * h) / w, f);
    const mid = small?.texture ? shown(medium) : 1;
    gl.activeTexture(gl.TEXTURE0); gl.bindTexture(gl.TEXTURE_2D, (small?.texture || full.texture));
    gl.activeTexture(gl.TEXTURE1); gl.bindTexture(gl.TEXTURE_2D, (medium?.texture || full.texture));
    gl.activeTexture(gl.TEXTURE2);
    const { cols, rows } = now.size, half = Math.min(180, across() / 2 / Math.max(0.35, Math.cos((Math.abs(up) + fov / 2) * RAD)) + 180 / cols);
    for (let y = 0; y < rows; y++) for (let x = 0; x < cols; x++) {
      if (apart((x + 0.5) * (360 / cols), face) > half) continue;
      const t = now.squares.get(`${x}-${y}`);
      gl.bindTexture(gl.TEXTURE_2D, t?.texture || full.texture);
      gl.uniform2f(where.sharp, mid, shown(t)); gl.uniform4f(where.square, x / cols, y / rows, 1 / cols, 1 / rows);
      gl.drawElements(gl.TRIANGLES, count, gl.UNSIGNED_SHORT, 0);
    }
  }
  // The picture has an end above and below: never past it.
  const settled = (v) => clamp(v.s - wide() * 0.13, -wide() * 0.15, 30); // the skyline a third of the way down
  const level = (u) => clamp(u, BOTTOM + fov / 2 + 0.2, TOP - fov / 2 - 0.2);
  let told = 0;
  const later = () => { up = level(up); draw(); told ||= requestAnimationFrame(() => { told = 0; onTurn(viewer); }); };

  const viewer = {
    canvas,
    get view() { return now?.view; }, get face() { return ((face % 360) + 360) % 360; }, get up() { return up; }, get fov() { return fov; },
    /** Stands at a view, facing its best side: the one loading behind, if it is that. */
    stand(v) {
      if (now?.view === v) return;
      cancelAnimationFrame(glide);
      now?.drop(gl);
      now = coming?.view === v ? coming : new Pictures(v); if (coming !== now) coming?.drop(gl);
      coming = null; now.changed = draw;
      face = v.f; fov = wide();
      up = level(settled(v));
      later();
    },
    /** Once there is a picture to look at. */
    get seen() { return now.seen; },
    /** Fetches the rest of the way round, and then what the view after this one opens on. */
    async ahead(next) {
      const mine = now;
      try {
        await mine.all(face, up);
        if (mine !== now || !next || coming?.view === next) return;
        coming?.drop(gl); const c = coming = new Pictures(next);
        await c.all(next.f, settled(next), 60);
      } catch { /* they are asked for again when they are wanted */ }
    },
    turn(dx, dy) { face += dx; up += dy; later(); },
    /** Turns to a bearing, unless it is well in view already. */
    faceTo(bearing) {
      const by = ((((bearing - face) % 360) + 540) % 360) - 180; if (Math.abs(by) < across() * 0.3) return;
      cancelAnimationFrame(glide);
      if (reducedMotion) { face = bearing; later(); return; }
      const from = face, begun = performance.now(), ms = 500 + Math.abs(by) * 5;
      const go = (t) => { const k = clamp((t - begun) / ms, 0, 1); face = from + by * (k * k * (3 - 2 * k)); later(); if (k < 1) glide = requestAnimationFrame(go); };
      glide = requestAnimationFrame(go);
    },
    zoom(k) { fov = clamp(fov * k, 18, wide() + 6); later(); },
    /** Where a bearing and height in degrees fall on the screen, or null. */
    place(bearing, height) {
      const t = (bearing - face) * RAD, e = height * RAD, u = up * RAD, w = canvas.clientWidth, h = canvas.clientHeight;
      const x = Math.cos(e) * Math.sin(t), y = Math.cos(e) * Math.cos(t), z = Math.sin(e), front = y * Math.cos(u) + z * Math.sin(u);
      if (front < 0.1) return null;
      const f = h / 2 / Math.tan((fov / 2) * RAD);
      return [w / 2 + (f * x) / front, h / 2 - (f * (z * Math.cos(u) - y * Math.sin(u))) / front];
    },
    /** For checks: how many squares are sharp. */
    get sharp() { return [...(now?.squares.values() || [])].filter((t) => t.texture).length; },
  };

  // ---- Turning the head: the view follows the finger, and glides on after it ----
  let drag = null, glide = 0;
  const fingers = new Map();
  const gap = () => { const [a, b] = [...fingers.values()]; return b ? Math.hypot(a[0] - b[0], a[1] - b[1]) : 0; };
  canvas.addEventListener('pointerdown', (e) => {
    cancelAnimationFrame(glide);
    fingers.set(e.pointerId, [e.clientX, e.clientY]); canvas.setPointerCapture(e.pointerId);
    drag = { t: e.timeStamp, vx: 0, vy: 0, apart: gap() };
    canvas.classList.add('dragging');
  });
  canvas.addEventListener('pointermove', (e) => {
    const was = fingers.get(e.pointerId); if (!was || !drag) return;
    fingers.set(e.pointerId, [e.clientX, e.clientY]);
    if (fingers.size > 1) { const g = gap(); if (drag.apart && g) viewer.zoom(drag.apart / g); drag.apart = g; drag.vx = drag.vy = 0; return; }
    // What is under the finger stays under it: degrees a pixel at the middle of the screen.
    const k = (2 * Math.tan((fov / 2) * RAD)) / canvas.clientHeight / RAD, dx = (-(e.clientX - was[0]) * k) / Math.cos(up * RAD), dy = (e.clientY - was[1]) * k, dt = Math.max(1, e.timeStamp - drag.t);
    drag.vx = drag.vx * 0.6 + (dx / dt) * 0.4; drag.vy = drag.vy * 0.6 + (dy / dt) * 0.4; drag.t = e.timeStamp;
    viewer.turn(dx, dy);
  });
  const lift = (e) => {
    if (!fingers.delete(e.pointerId) || fingers.size || !drag) return;
    let { vx, vy } = drag, before = performance.now();
    const still = e.timeStamp - drag.t > 80;
    drag = null; canvas.classList.remove('dragging');
    if (still || reducedMotion) return;
    const go = (t) => { const dt = clamp(t - before, 0, 40); before = t; viewer.turn(vx * dt, vy * dt); const f = Math.exp(-dt / 320); vx *= f; vy *= f; if (Math.hypot(vx, vy) > 0.002) glide = requestAnimationFrame(go); };
    glide = requestAnimationFrame(go);
  };
  canvas.addEventListener('pointerup', lift); canvas.addEventListener('pointercancel', lift);
  canvas.addEventListener('wheel', (e) => { e.preventDefault(); viewer.zoom(Math.exp(clamp(e.deltaY, -60, 60) * 0.003)); }, { passive: false });
  addEventListener('resize', () => { fov = Math.min(fov, wide()); later(); });
  // A phone may take the graphics chip away from a page in the background.
  canvas.addEventListener('webglcontextlost', (e) => { e.preventDefault(); lost = true; });
  canvas.addEventListener('webglcontextrestored', () => {
    lost = false; setUp();
    if (now) { const p = now; p.squares.clear(); p.base = [null, null]; p.lay(0, p.fetch('0')); p.lay(1, p.fetch('1')); }
  });
  setUp();
  return viewer;
}
