// Razorback Maps ad: a deterministic film stage. Every frame is a pure function of time,
// so any frame can be rendered on its own (render.mjs splits a film across processes).
// Terrain: LINZ elevation and aerial photography, Esri World Imagery in LINZ's gaps (tools/).
import * as THREE from 'three';
import { Line2 } from 'three/addons/lines/Line2.js';
import { LineMaterial } from 'three/addons/lines/LineMaterial.js';
import { LineGeometry } from 'three/addons/lines/LineGeometry.js';

export const W = 720, H = 1280;
export const C = { ink: '#14161a', paper: '#fafafa', red: '#e03e2d', orange: '#ee7a3f', track: '#f6cd6b', green: '#1f8a4c' };

// ---- Time ----
export const clamp = (x, a = 0, b = 1) => Math.min(b, Math.max(a, x));
export const lerp = (a, b, k) => a + (b - a) * k;
export const ease = {
  lin: (x) => x, io: (x) => x * x * x * (x * (6 * x - 15) + 10), out: (x) => 1 - (1 - x) ** 4, in: (x) => x ** 3,
  back: (x) => 1 + 2.2 * (x - 1) ** 3 + 1.2 * (x - 1) ** 2, expo: (x) => (x >= 1 ? 1 : 1 - 2 ** (-10 * x)),
};
/** 0 to 1 between a and b. */
export const P = (t, a, b, e = 'io') => ease[e](clamp((t - a) / (b - a)));
/** In at a (over i), out at b (over o). */
export const hold = (t, a, b, i = 0.35, o = 0.3) => P(t, a, a + i, 'out') * (1 - P(t, b - o, b, 'in'));
const rand = (n) => { const x = Math.sin(n * 127.1 + 311.7) * 43758.5453; return x - Math.floor(x); };
export { rand };

// ---- Page ----
export const stage = document.getElementById('stage');
export function el(html, parent = stage) { const d = document.createElement('div'); d.innerHTML = html.trim(); const n = d.firstElementChild; parent.append(n); return n; }
export function css(n, o) { for (const k in o) k.startsWith('--') ? n.style.setProperty(k, o[k]) : (n.style[k] = o[k]); }
export const show = (n, a) => { n.style.opacity = a; n.style.visibility = a <= 0.002 ? 'hidden' : 'visible'; };
/** Words that rise out of their own line, one after another. */
export function words(html, cls = '', style = '') {
  const lines = html.split('|');
  const n = el(`<div class="words ${cls}" style="${style}">${lines.map((l) => `<div class="ln">${l.trim().split(' ').map((w) => `<span class="w"><i>${w.replaceAll('_', ' ')}</i></span>`).join(' ')}</div>`).join('')}</div>`);
  const ws = [...n.querySelectorAll('i')];
  n.at = (t, a, b, { gap = 0.055, i = 0.5, o = 0.28, from = 112 } = {}) => {
    const on = t >= a - 0.01 && t <= b + 0.01; n.style.visibility = on ? 'visible' : 'hidden'; if (!on) return;
    ws.forEach((w, k) => {
      const x = P(t, a + k * gap, a + k * gap + i, 'expo'), y = P(t, b - o + k * 0.012, b, 'in');
      w.style.transform = `translateY(${(1 - x) * from - y * from}%)`;
    });
  };
  return n;
}
/** A phone with the app's own screen in it. */
export function phone(src, { w = 330, ratio = 860 / 1864, android = false } = {}) {
  const h = w / ratio, r = w * (android ? 0.085 : 0.135);
  const n = el(`<div class="phone" style="width:${w}px;height:${h}px;border-radius:${r}px;--b:${w * 0.026}px"><div class="scr" style="border-radius:${r}px">${src ? `<img src="${src}">` : ''}</div><div class="${android ? 'punch' : 'isle'}"></div></div>`);
  n.img = n.querySelector('img'); n.scr = n.querySelector('.scr'); n.w = w; n.h = h;
  n.place = (x, y, s = 1, rx = 0, ry = 0, rz = 0, a = 1) => { show(n, a); n.style.transform = `translate(${x - w / 2}px,${y - h / 2}px) perspective(1500px) rotateX(${rx}deg) rotateY(${ry}deg) rotateZ(${rz}deg) scale(${s})`; };
  return n;
}
/** The closing card, the same in every film. */
export function endCard({ tag, dark = true, y = 0, price = true, web = '' }) {
  const n = el(`<div class="end ${dark ? 'dark' : 'light'}" style="top:${y}px"><div class="scrim" style="top:${-y}px"></div><img class="icon" src="/shots/icon.png"><div class="name">Razorback Maps</div><div class="tag">${tag}</div>
    ${price ? '<div class="try">Free for 7 days</div>' : ''}<div class="stores"><img src="/shots/app-store.svg"><img src="/shots/google-play.png"></div>${web ? `<div class="web"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.7"><circle cx="12" cy="12" r="9.2"/><ellipse cx="12" cy="12" rx="4.1" ry="9.2"/><path d="M3.4 9h17.2M3.4 15h17.2"/></svg><span><i>On the web at</i>${web}</span></div>` : ''}
    <div class="fine">${price ? 'Subscription after the free trial. ' : ''}Imagery and maps: LINZ, DOC (CC BY 4.0), Esri World Imagery and contributors.</div></div>`);
  const q = (s) => n.querySelector(s), pop = (e, t, a, d = 24) => { const k = P(t, a, a + 0.6, 'expo'); show(e, k); e.style.transform = `translateY(${(1 - k) * d}px)`; };
  n.at = (t, a, { icon = true } = {}) => {
    show(n, t >= a ? 1 : 0); if (t < a) return; show(q('.scrim'), P(t, a, a + 0.7));
    const k = P(t, a, a + 0.55, 'back'); if (icon) { show(q('.icon'), clamp(k * 1.5)); q('.icon').style.transform = `scale(${0.6 + 0.4 * k})`; } else show(q('.icon'), 0);
    pop(q('.name'), t, a + 0.18); pop(q('.tag'), t, a + 0.34); if (price) pop(q('.try'), t, a + 0.62); pop(q('.stores'), t, a + (price ? 0.76 : 0.6)); if (web) pop(q('.web'), t, a + 0.78); pop(q('.fine'), t, a + 1.0, 8);
  };
  return n;
}

// ---- The 3D world ----
export let renderer, camera, scene; let sky, screenRes;
export const env = {
  sun: new THREE.Vector3(0.6, 0.35, 0.4), sunCol: new THREE.Color(1.5, 1.32, 1.1), amb: new THREE.Color(0.42, 0.5, 0.62),
  fogCol: new THREE.Color(0.66, 0.76, 0.86), fogSun: new THREE.Color(0.95, 0.85, 0.7), fog: 0.012, zen: new THREE.Color(0.2, 0.42, 0.72),
  night: 0, exposure: 1, glow: 1, mist: 0, mistTop: 0.9,
};
const shared = {
  uSun: { value: env.sun }, uSunCol: { value: env.sunCol }, uAmb: { value: env.amb }, uFogCol: { value: env.fogCol }, uFogSun: { value: env.fogSun }, uFog: { value: 0 },
  uZen: { value: env.zen }, uNight: { value: 0 }, uExp: { value: 1 }, uGlow: { value: 1 }, uTime: { value: 0 }, uMist: { value: 0 }, uMistTop: { value: 1 },
};
const COMMON = `
precision highp float; uniform vec3 uSun,uSunCol,uAmb,uFogCol,uFogSun,uZen; uniform float uFog,uNight,uExp,uGlow,uTime,uMist,uMistTop;
vec3 tone(vec3 c){c*=uExp;c=(c*(2.51*c+.03))/(c*(2.43*c+.59)+.14);return pow(clamp(c,0.,1.),vec3(1./2.2));}
float h21(vec2 p){p=fract(p*vec2(123.34,456.21));p+=dot(p,p+45.32);return fract(p.x*p.y);}
float vn(vec2 p){vec2 i=floor(p),f=fract(p);f=f*f*(3.-2.*f);return mix(mix(h21(i),h21(i+vec2(1,0)),f.x),mix(h21(i+vec2(0,1)),h21(i+vec2(1,1)),f.x),f.y);}
float fbm(vec2 p){float a=.5,s=0.;for(int i=0;i<5;i++){s+=a*vn(p);p=mat2(1.6,1.2,-1.2,1.6)*p;a*=.5;}return s;}
vec3 haze(vec3 d){float s=max(dot(d,normalize(uSun)),0.);return mix(uFogCol,uFogSun,pow(s,5.)*.9*uGlow);}
vec3 skyc(vec3 d){float y=max(d.y,0.);vec3 c=mix(haze(d),uZen,1.-exp(-y*6.5));float s=max(dot(d,normalize(uSun)),0.);
 c+=uFogSun*(pow(s,900.)*6.+pow(s,60.)*.35)*uGlow*step(0.,uSun.y+.05);
 if(uNight>.01){vec2 g=vec2(atan(d.x,-d.z)*70.,asin(d.y)*70.);vec2 i=floor(g);float r=h21(i);vec2 o=vec2(h21(i+3.1),h21(i+7.7))-.5;float q=length(fract(g)-.5-o*.7);c+=uNight*smoothstep(.13,.0,q)*step(.86,r)*(r-.8)*7.*smoothstep(.02,.25,d.y);}
 return c;}`;
// The photographs in the website's own colours (website/src/js/map/style.js, grade): MapLibre's saturation -0.25, contrast 0.26, darkest 0.058.
const GRADE = 'vec3 grade(vec3 c){float a=(c.r+c.g+c.b)/3.;c+=(a-c)*.25;c=(c-.5)*1.35135+.5;return clamp(mix(vec3(.058),vec3(1.),c),0.,1.);}';
const SHAPE = new THREE.Vector3();

export function initWorld() {
  const canvas = document.getElementById('gl');
  renderer = new THREE.WebGLRenderer({ canvas, antialias: true, preserveDrawingBuffer: true });
  renderer.setPixelRatio(window.devicePixelRatio || 1); renderer.setSize(W, H, false); renderer.outputColorSpace = THREE.LinearSRGBColorSpace; renderer.autoClear = true;
  renderer.setClearColor(0x14161a);
  scene = new THREE.Scene(); camera = new THREE.PerspectiveCamera(42, W / H, 0.05, 260); screenRes = new THREE.Vector2(W, H);
  sky = new THREE.Mesh(new THREE.PlaneGeometry(2, 2), new THREE.ShaderMaterial({
    uniforms: { ...shared, uInv: { value: new THREE.Matrix4() }, uInk: { value: 0 }, uPlain: { value: 0 }, uInkCol: { value: new THREE.Color(C.ink) } }, depthWrite: false, depthTest: false,
    vertexShader: 'varying vec2 vP;void main(){vP=position.xy;gl_Position=vec4(position.xy,1.,1.);}',
    fragmentShader: `${COMMON} uniform mat4 uInv;uniform float uInk,uPlain;uniform vec3 uInkCol;varying vec2 vP;void main(){vec4 a=uInv*vec4(vP,1.,1.),b=uInv*vec4(vP,-1.,1.);vec3 d=normalize(a.xyz/a.w-b.xyz/b.w);vec3 c=uPlain>.5?mix(vec3(.863,.918,.965),vec3(.471,.710,.996),smoothstep(-.02,.42,d.y)):tone(skyc(d));gl_FragColor=vec4(mix(c,uInkCol,uInk),1.);}`,
  }));
  sky.frustumCulled = false; sky.renderOrder = -10; scene.add(sky);
}
const tex = (img, srgb) => { const t = new THREE.Texture(img); t.flipY = false; t.generateMipmaps = true; t.minFilter = THREE.LinearMipmapLinearFilter; t.magFilter = THREE.LinearFilter; t.anisotropy = 8; t.needsUpdate = true; return t; };
const image = (src) => new Promise((ok, no) => { const i = new Image(); i.onload = () => ok(i); i.onerror = () => no(new Error(src)); i.src = src; });
export { image };

const mercator = (lon, lat) => [(lon + 180) / 360, (1 - Math.asinh(Math.tan((lat * Math.PI) / 180)) / Math.PI) / 2];
const VERT = `
precision highp float; uniform sampler2D uDem;uniform float uKm,uRise,uDrop;uniform vec2 uOff;varying vec2 vUv;varying vec3 vW;varying float vHt;
void main(){vUv=uv;float h=texture2D(uDem,uv).r/1000.;vHt=h*1000.;vec3 p=vec3((uv.x-.5)*uKm+uOff.x,h*uRise-uDrop,(uv.y-.5)*uKm+uOff.y);vW=p;gl_Position=projectionMatrix*viewMatrix*vec4(p,1.);}`;
// Three looks (0 aerial, 1 NZ Topo, 2 ink with contours), mixed from A to B by a front that crosses the land.
const FRAG = `${COMMON}${GRADE}
uniform sampler2D uDem,uAer,uTop,uNrm,uPaint;uniform float uKm,uRise,uShadow,uA,uB,uWipe,uSoft,uContour,uEdge,uFarHole,uPaintK,uSat,uReveal,uFade,uFeather,uMix,uTopShade,uPaintFlat,uPaintKm,uPlain;uniform sampler2D uHd,uHd2,uHd3;uniform vec3 uHdBox,uHdBox2,uHdBox3;uniform vec2 uDir,uAt,uOff,uHole;uniform vec3 uConCol,uEdgeCol,uInkCol,uPaintCol,uPaintCol2;
varying vec2 vUv;varying vec3 vW;varying float vHt;
float dem(vec2 p){return texture2D(uDem,(p-uOff)/uKm+.5).r*.001*uRise;}
float shade(vec3 p,vec3 n){vec3 s=normalize(uSun);if(s.y<=0.)return 0.;float k=1.,d=.09;p+=n*.02+vec3(0,.02,0);for(int i=0;i<17;i++){vec3 q=p+s*d;if(abs(q.x)>uKm*.5||abs(q.z)>uKm*.5||q.y>4.)break;k=min(k,(q.y-dem(q.xz))*7./d+.0);if(k<0.)return 0.;d*=1.33;}return smoothstep(0.,1.,k);}
float line(float h,float st,float w){float f=h/st,d=fwidth(f),a=abs(fract(f-.5)-.5)/max(d,1e-5);return (1.-smoothstep(w-.5,w+.6,a))*(1.-smoothstep(.22,.5,d));}
vec3 fine(vec3 a,sampler2D t,vec3 b){vec2 q=(vW.xz-b.xy)/b.z;float e=max(abs(q.x),abs(q.y));return e<1.?mix(a,texture2D(t,q*.5+.5).rgb,smoothstep(1.,.9,e)):a;}
vec3 photo(){vec3 a=texture2D(uAer,vUv).rgb;if(uHdBox3.z>0.)a=fine(a,uHd3,uHdBox3);if(uHdBox2.z>0.)a=fine(a,uHd2,uHdBox2);if(uHdBox.z>0.)a=fine(a,uHd,uHdBox);return a;}
vec3 look(float m,vec3 n,float sh,float ndl){
 if(m<.5){vec3 a=photo();vec3 t=pow(a,vec3(2.2));float l=dot(t,vec3(.3,.59,.11));t=mix(vec3(l),t,uSat);t=pow(t,vec3(.82));
  vec3 L=uSunCol*ndl*sh*1.55+uAmb*(.55+.45*n.y);return t*L*1.25;}
 if(m<1.5){vec3 t=pow(texture2D(uTop,vUv).rgb,vec3(2.2));float k=mix(1.,.45+.75*ndl*(.4+.6*sh),clamp(uRise*1.3,0.,1.)*uTopShade);return t*k*mix(vec3(1.),uSunCol*.75+uAmb*.25,.55);}
 return uInkCol*(.55+1.9*ndl)+uInkCol*.25;}
void main(){
 if(uFarHole>0.&&abs(vW.x-uHole.x)<uFarHole&&abs(vW.z-uHole.y)<uFarHole)discard;
 float x=uDir.x>8.?length(vW.xz-uAt):dot(vW.xz-uAt,uDir);float m=uMix>=0.?uMix:1.-smoothstep(uWipe-uSoft,uWipe+uSoft,x+(fbm(vW.xz*1.3)-.5)*uSoft*1.6);
 vec3 v=vW-cameraPosition;float D=length(v);vec3 o;
 if(uPlain>.5){o=grade(photo());if(m>0.)o=mix(o,texture2D(uTop,vUv).rgb,m);o=mix(o,vec3(.863,.918,.965),min(uFog*100.,.6)*smoothstep(14.,75.,D));}else{ // the photographs as they are, in clear air: only the horizon pales
 vec3 n=texture2D(uNrm,vUv).xyz*2.-1.;n=normalize(vec3(n.x*max(uRise,.02),n.y,n.z*max(uRise,.02)));vec3 s=normalize(uSun);float ndl=max(dot(n,s),0.);
 float sh=uShadow>.5&&uRise>.05?shade(vW,n):smoothstep(-.02,.12,s.y);
 vec3 c=m<=0.?look(uA,n,sh,ndl):m>=1.?look(uB,n,sh,ndl):mix(look(uA,n,sh,ndl),look(uB,n,sh,ndl),m);
 float ink=mix(step(1.5,uA),step(1.5,uB),m);
 float con=max(line(vHt,100.,1.15),line(vHt,20.,.55)*.42)*uContour;c=mix(c,uConCol*(ink>.5?1.:.9),clamp(con,0.,1.)*(ink>.5?.95:.7));
 c+=uEdgeCol*uEdge*exp(-pow((x-uWipe)/(uSoft*.5+.03),2.));
 if(uPaintK>0.&&uPaintFlat<.5){float q=texture2D(uPaint,vUv).r;c=mix(c,uPaintCol*(.35+.8*(uAmb+uSunCol*ndl*.6)),q*uPaintK);}
 vec3 d=v/D;float f=1.-exp(-D*uFog*(1.+uMist*4.*exp(-max(vW.y-uMistTop*.3,0.)*3.)));
 o=tone(mix(c,haze(d),clamp(f,0.,1.)*(1.-ink*.9)));
 if(ink>0.){vec3 k=pow(clamp(mix(uInkCol*0.+c,uInkCol*.6,clamp(D*.012,0.,1.)),0.,1.),vec3(1./2.2));o=mix(o,k,ink);}}
 if(uPaintFlat>.5&&uPaintK>0.){vec2 q=vW.xz/uPaintKm+.5;if(max(abs(q.x-.5),abs(q.y-.5))<.5){vec2 p=texture2D(uPaint,q).rg;o=mix(o,mix(uPaintCol,uPaintCol2,step(p.r,p.g-.5)),max(p.r,p.g)*uPaintK);}}
 if(uReveal<1.)o=mix(vec3(.0784,.0863,.102),o,uReveal);
 float eg=uFeather>0.?smoothstep(uKm*.5,uKm*.5*(1.-uFeather),max(abs(vW.x-uOff.x),abs(vW.z-uOff.y))+(fbm(vW.xz*.6)-.5)*uKm*.06*uFeather):1.;gl_FragColor=vec4(o,uFade*eg);}`;

/** A region of real ground: near (1024 heights) inside far. */
export async function region(name, { topo = false, seg = 520, cells = 128 } = {}) {
  const meta = await (await fetch(`/geo/${name}.json`)).json();
  const f32 = async (n) => new Float32Array(await (await fetch(`/geo/${name}_${n}.f32`)).arrayBuffer());
  const [near, far, aer, faer, top, ftop] = await Promise.all([f32('dem'), f32('fdem'), image(`/geo/${name}_aer.jpg`), image(`/geo/${name}_faer.jpg`), topo ? image(`/geo/${name}_top.jpg`) : null, topo && meta.ftz ? image(`/geo/${name}_ftop.jpg`) : null]);
  const [mx, my] = mercator(meta.lon, meta.lat), kmPer = 40075.016686 * Math.cos((meta.lat * Math.PI) / 180);
  const FD = meta.fd || 512, ND = meta.nd || 1024, snug = !!meta.nd /* heights read exactly as the picture draws them */, R = { meta, km: meta.km, group: new THREE.Group(), rise: 1 };
  R.xz = (lon, lat) => { const [x, y] = mercator(lon, lat); return [(x - mx) * kmPer, (y - my) * kmPer]; };
  const [ox, oz] = meta.nlon ? R.xz(meta.nlon, meta.nlat) : [0, 0], inside = (x, z) => Math.abs(x - ox) < meta.km / 2 && Math.abs(z - oz) < meta.km / 2;
  const sample = (a, n, km, x, z) => { const e = snug ? n : n - 1, o = snug ? 0.5 : 0, u = clamp((x / km + 0.5) * e - o, 0, n - 1.001), v = clamp((z / km + 0.5) * e - o, 0, n - 1.001), i = u | 0, j = v | 0, s = u - i, q = v - j; return lerp(lerp(a[j * n + i], a[j * n + i + 1], s), lerp(a[(j + 1) * n + i], a[(j + 1) * n + i + 1], s), q); };
  /** Ground height in metres at local km. */
  R.ground = (x, z) => (inside(x, z) ? sample(near, ND, meta.km, x - ox, z - oz) : sample(far, FD, meta.far, x, z));
  /** The height of the drawn surface itself, triangle by triangle: what a line has to lie on. */
  R.mesh = !snug ? R.ground : (x, z) => { if (!inside(x, z)) return R.ground(x, z); const c = meta.km / seg, u = (x - ox) / c + seg / 2, v = (z - oz) / c + seg / 2, i = Math.min(seg - 1, Math.floor(u)), j = Math.min(seg - 1, Math.floor(v)), s = u - i, q = v - j, g = (a, b) => sample(near, ND, meta.km, (a - seg / 2) * c, (b - seg / 2) * c), b = g(i + 1, j), d = g(i, j + 1); if (s + q <= 1) { const a = g(i, j); return a + s * (b - a) + q * (d - a); } const e = g(i + 1, j + 1); return e + (1 - s) * (d - e) + (1 - q) * (b - e); };
  R.at = (lon, lat, up = 0) => { const [x, z] = R.xz(lon, lat); return new THREE.Vector3(x, (R.ground(x, z) + up) / 1000, z); };
  const demTex = (a, n) => { const t = new THREE.DataTexture(a, n, n, THREE.RedFormat, THREE.FloatType); t.minFilter = t.magFilter = THREE.LinearFilter; t.needsUpdate = true; return t; };
  const normals = (a, n, km) => {
    const o = new Uint8Array(n * n * 4), s = (2 * km * 1000) / (n - 1);
    for (let j = 0; j < n; j++) for (let i = 0; i < n; i++) {
      const l = a[j * n + Math.max(0, i - 1)], r = a[j * n + Math.min(n - 1, i + 1)], u = a[Math.max(0, j - 1) * n + i], d = a[Math.min(n - 1, j + 1) * n + i];
      const x = (l - r) / s, z = (u - d) / s, q = 127.5 / Math.hypot(x, 1, z), k = (j * n + i) * 4; o[k] = 127.5 + x * q; o[k + 1] = 127.5 + q; o[k + 2] = 127.5 + z * q; o[k + 3] = 255;
    }
    const t = new THREE.DataTexture(o, n, n); t.generateMipmaps = true; t.minFilter = THREE.LinearMipmapLinearFilter; t.magFilter = THREE.LinearFilter; t.needsUpdate = true; return t;
  };
  const grid = (n) => {
    const uv = new Float32Array((n + 1) ** 2 * 2), idx = new Uint32Array(n * n * 6); let k = 0;
    for (let j = 0; j <= n; j++) for (let i = 0; i <= n; i++) { uv[k++] = i / n; uv[k++] = j / n; } k = 0;
    for (let j = 0; j < n; j++) for (let i = 0; i < n; i++) { const a = j * (n + 1) + i, b = a + 1, c = a + n + 1, d = c + 1; idx.set([a, c, b, b, c, d], k); k += 6; }
    const g = new THREE.BufferGeometry(); g.setAttribute('uv', new THREE.BufferAttribute(uv, 2)); g.setAttribute('position', new THREE.BufferAttribute(new Float32Array((n + 1) ** 2 * 3), 3)); g.setIndex(new THREE.BufferAttribute(idx, 1)); return g;
  };
  R.paint = document.createElement('canvas'); R.paint.width = R.paint.height = cells; R.paintTex = new THREE.CanvasTexture(R.paint); R.paintTex.flipY = false; R.paintTex.minFilter = R.paintTex.magFilter = THREE.NearestFilter;
  R.u = {
    ...shared, uRise: { value: 1 }, uShadow: { value: 1 }, uA: { value: 0 }, uB: { value: 0 }, uWipe: { value: 0 }, uSoft: { value: 0.3 }, uContour: { value: 0 }, uEdge: { value: 0 }, uDir: { value: new THREE.Vector2(9, 0) }, uAt: { value: new THREE.Vector2() },
    uConCol: { value: new THREE.Color(1, 0.62, 0.3) }, uEdgeCol: { value: new THREE.Color(2.2, 1.0, 0.4) }, uInkCol: { value: new THREE.Color(0.012, 0.014, 0.019) }, uPaint: { value: R.paintTex }, uPaintK: { value: 0 }, uPaintCol: { value: new THREE.Color(1.0, 0.72, 0.1) }, uPaintCol2: { value: new THREE.Color(1.0, 0.72, 0.1) }, uSat: { value: 0.92 }, uReveal: { value: 1 }, uFade: { value: 1 }, uFeather: { value: 0 }, uMix: { value: -1 }, uPaintFlat: { value: 0 }, uPlain: { value: 0 }, uPaintKm: { value: meta.km }, uTopShade: { value: 1 }, uHd: { value: null }, uHdBox: { value: new THREE.Vector3() }, uHd2: { value: null }, uHdBox2: { value: new THREE.Vector3() }, uHd3: { value: null }, uHdBox3: { value: new THREE.Vector3() }, uOff: { value: new THREE.Vector2() }, uHole: { value: new THREE.Vector2(ox, oz) },
  };
  // Each ground is drawn in blocks, so what the camera cannot see costs nothing; the pixels are the same.
  const mesh = (a, n, km, img, sg, extra) => {
    const mat = new THREE.ShaderMaterial({ vertexShader: VERT, fragmentShader: FRAG, uniforms: { ...R.u, uDem: { value: demTex(a, n) }, uNrm: { value: normals(a, n, km) }, uAer: { value: tex(img) }, uTop: { value: top ? tex(top) : null }, uKm: { value: km }, uDrop: { value: 0 }, uFarHole: { value: 0 }, ...extra } }), whole = grid(sg), m = new THREE.Object3D(), B = 16, off = mat.uniforms.uOff.value; m.material = mat; R.group.add(m);
    const cut = Array.from({ length: B + 1 }, (_, i) => Math.round((i * sg) / B)), idx = whole.index.array, sorted = new Uint32Array(idx.length), shared = new THREE.BufferAttribute(sorted, 1); let at = 0;
    for (let v = 0; v < B; v++) for (let u = 0; u < B; u++) {
      const g = new THREE.BufferGeometry(), from = at, side = (i) => (i / sg - 0.5) * km; for (let j = cut[v]; j < cut[v + 1]; j++) { const s = (j * sg + cut[u]) * 6, e = (j * sg + cut[u + 1]) * 6; sorted.set(idx.subarray(s, e), at); at += e - s; }
      let hi = 0; const px = (i) => clamp(Math.round((i / sg) * n), 0, n - 1); for (let j = px(cut[v]) - 2; j <= px(cut[v + 1]) + 2; j++) for (let i = px(cut[u]) - 2; i <= px(cut[u + 1]) + 2; i++) hi = Math.max(hi, a[clamp(j, 0, n - 1) * n + clamp(i, 0, n - 1)] / 1000);
      const x0 = side(cut[u]) + off.x, x1 = side(cut[u + 1]) + off.x, z0 = side(cut[v]) + off.y, z1 = side(cut[v + 1]) + off.y, y0 = -0.1, y1 = hi + 0.1;
      g.setAttribute('uv', whole.attributes.uv); g.setAttribute('position', whole.attributes.position); g.setIndex(shared); g.setDrawRange(from, at - from); g.boundingSphere = new THREE.Sphere(new THREE.Vector3((x0 + x1) / 2, (y0 + y1) / 2, (z0 + z1) / 2), Math.hypot(x1 - x0, y1 - y0, z1 - z0) / 2);
      const p = new THREE.Mesh(g, mat); p.box = [x0, x1, z0, z1]; m.add(p);
    }
    return m;
  };
  R.near = mesh(near, ND, meta.km, aer, seg, { uOff: { value: new THREE.Vector2(ox, oz) } }); R.far = mesh(far, FD, meta.far, faer, FD > 512 ? 700 : 260, { uDrop: { value: 0.05 }, uFarHole: { value: meta.km / 2 - 0.12 }, ...(ftop ? { uTop: { value: tex(ftop) } } : {}) }); const hole = meta.km / 2 - 0.12;
  const under = R.far.children.filter(({ box: b }) => b[0] > ox - hole && b[1] < ox + hole && b[2] > oz - hole && b[3] < oz + hole), holed = (on) => under.forEach((p) => { p.visible = !on; }); holed(true); // far blocks wholly under the near ground
  /** A finer photograph over part of the near ground; [slot] '2' lies under the first, '3' under that. */
  R.detail = async (name, slot = '') => { const d = await (await fetch(`/geo/${name}.json`)).json(), [x, z] = R.xz(d.lon, d.lat); R.near.material.uniforms[`uHd${slot}`].value = tex(await image(`/geo/${name}_aer.jpg`)); R.near.material.uniforms[`uHdBox${slot}`].value = new THREE.Vector3(x, z, (d.km / 2) * Math.cos((meta.lat * Math.PI) / 180) / Math.cos((d.lat * Math.PI) / 180)); };
  /** Lets the near ground melt into the far, and both into what lies under them, once the land is flat. */
  R.melt = (on, alpha) => { for (const [m, o] of [[R.far, -3], [R.near, -2]]) { m.material.transparent = on; m.children.forEach((p) => { p.renderOrder = on ? o : 0; }); } holed(!on); R.far.material.uniforms.uFarHole.value = on ? 0 : hole; R.u.uFeather.value = on ? 0.45 : 0; R.u.uFade.value = alpha; };
  scene.add(R.group); return R;
}

/** A flat photograph under everything, for the pull-back to the whole country. */
export async function flat(R, src, lon, lat, km, order) {
  const [x, z] = R.xz(lon, lat), size = (km * Math.cos((R.meta.lat * Math.PI) / 180)) / Math.cos((lat * Math.PI) / 180);
  const m = new THREE.Mesh(new THREE.PlaneGeometry(size, size).rotateX(-Math.PI / 2), new THREE.ShaderMaterial({ transparent: true, depthTest: false, depthWrite: false, uniforms: { uT: { value: tex(await image(src)) }, uA: { value: 1 }, uDim: { value: 1 }, uEdge: { value: 0.04 } },
    vertexShader: 'varying vec2 vU;void main(){vU=vec2(uv.x,1.-uv.y);gl_Position=projectionMatrix*modelViewMatrix*vec4(position,1.);}',
    fragmentShader: `precision highp float;uniform sampler2D uT;uniform float uA,uDim,uEdge;varying vec2 vU;${GRADE}void main(){vec3 c=grade(texture2D(uT,vU).rgb)*uDim;vec2 e=min(vU,1.-vU);gl_FragColor=vec4(c,uA*smoothstep(0.,uEdge,min(e.x,e.y)));}` }));
  m.position.set(x, 0, z); m.renderOrder = order; m.frustumCulled = false; m.visible = false; scene.add(m); m.a = m.material.uniforms.uA; m.dim = m.material.uniforms.uDim; return m;
}
/** Slides the picture up by some pixels, to sit above a panel. */
export const lift = (px) => { camera.setViewOffset(W, H, 0, px, W, H); camera.updateProjectionMatrix(); };

/** Real track geometry on the ground: evenly spaced points with distance and height. */
export function trace(R, pts, step = 0.06, soft = 0) {
  const q = pts.map((p) => R.xz(p[0], p[1])), out = [], cum = []; let d = 0;
  for (let i = 0; i < q.length - 1; i++) { const [ax, az] = q[i], [bx, bz] = q[i + 1], L = Math.hypot(bx - ax, bz - az), n = Math.max(1, Math.ceil(L / step)); for (let k = 0; k < n; k++) { out.push([lerp(ax, bx, k / n), lerp(az, bz, k / n)]); cum.push(d + (L * k) / n); } d += L; }
  out.push(q.at(-1)); cum.push(d);
  const even = (a) => { const r = Math.ceil((soft / step) * 2.5); return a.map((_, i) => { let s = 0, w = 0; for (let j = Math.max(0, i - r); j <= Math.min(a.length - 1, i + r); j++) { const k = Math.exp(-0.5 * ((cum[j] - cum[i]) / soft) ** 2); s += a[j] * k; w += k; } return s / w; }); };
  if (soft) { const x = even(out.map((p) => p[0])), z = even(out.map((p) => p[1])); out.forEach((p, i) => { if (i && i < out.length - 1) { p[0] = x[i]; p[1] = z[i]; } }); } // small jitters evened out over [soft] km
  let h = out.map(([x, z]) => R.mesh(x, z)); if (soft) h = even(h); /** How far through its points [u] of the way along is; at: that place, [x, z]. */
  const frac = (u) => { const e = clamp(u) * d; let a = 0, b = cum.length - 1; while (b - a > 1) { const m = (a + b) >> 1; if (cum[m] <= e) a = m; else b = m; } return (a + (e - cum[a]) / Math.max(1e-9, cum[b] - cum[a])) / (out.length - 1); };
  return { frac, at: (u) => out[Math.round(frac(u) * (out.length - 1))], xz: out, cum, h, km: d, n: out.length, pos: (k, up = 0.02) => { const f = clamp(k) * (out.length - 1), i = Math.min(out.length - 2, f | 0), s = f - i; return new THREE.Vector3(lerp(out[i][0], out[i + 1][0], s), (lerp(h[i], h[i + 1], s) / 1000) * R.rise + up, lerp(out[i][1], out[i + 1][1], s)); } };
}
/** Lets a line lie on the ground itself: it is compared with the land as if [k] of the way nearer the camera (45 m at most, so a line behind a ridge stays behind it), and its width never sinks into a slope. */
const onGround = (m, k) => { if (k) m.vertexShader = m.vertexShader.replace('gl_Position = clip;', `gl_Position = clip; { float w0 = clip.w, w1 = w0 - min(w0 * ${k.toFixed(4)}, 0.045); if (w1 > 0.) gl_Position.z = (projectionMatrix[3][2] - projectionMatrix[2][2] * w1) / w1 * w0; }`); return m; };
/** A line drawn on the land as the app draws it: a colour with a pale edge, seen faintly through hills. */
export function ribbon(T, { color = C.orange, halo = '#fff3e4', w = 5, up = 0.03, ghost = 0.22, hw = 1.75, ho = 0.9, near = 0 } = {}) {
  const g = new THREE.Group(), pos = []; for (let i = 0; i < T.n; i++) { const p = T.pos(i / (T.n - 1), up); pos.push(p.x, p.y, p.z); }
  const geo = new LineGeometry(); geo.setPositions(pos);
  const mk = (col, lw, o, depth, ord) => { const m = new LineMaterial({ color: new THREE.Color().setStyle(col, THREE.LinearSRGBColorSpace), linewidth: lw, transparent: true, opacity: o, depthTest: depth, depthWrite: false }); onGround(m, near); m.resolution.copy(screenRes); const l = new Line2(geo, m); l.renderOrder = ord; l.frustumCulled = false; g.add(l); return m; };
  const ms = [mk(color, w * 0.8, ghost, false, 3), mk(halo, w * hw, ho, true, 4), mk(color, w, 1, true, 5)], base = ms.map((m) => m.opacity); scene.add(g);
  g.set = (k, a = 1) => { g.visible = k > 0.001 && a > 0.01; geo.instanceCount = Math.max(1, Math.round((T.n - 1) * clamp(k))); ms.forEach((m, i) => { m.opacity = base[i] * a; }); };
  g.flat = (on) => ms.forEach((m, i) => { if (i) m.depthTest = !on; }); g.set(0); return g;
}
/** The map's own track: pale dashes on a dark edge (website/src/js/map/style.js, nz-tracks). [px] film pixels to a CSS pixel. */
export function track(T, { px = 2, dash = 0.03, up = 0.022, near = 0 } = {}) {
  const g = new THREE.Group(), pos = []; for (let i = 0; i < T.n; i++) { const p = T.pos(i / (T.n - 1), up); pos.push(p.x, p.y, p.z); }
  const geo = new LineGeometry(); geo.setPositions(pos); const probe = new Line2(geo); probe.computeLineDistances();
  const mk = (col, w, o, dashed, ord) => { const m = new LineMaterial({ color: new THREE.Color().setStyle(col, THREE.LinearSRGBColorSpace), linewidth: w * px, transparent: true, opacity: o, depthWrite: false, dashed, dashSize: dash * 0.78, gapSize: dash * 0.22 }); onGround(m, near); m.resolution.copy(screenRes); const l = new Line2(geo, m); l.renderOrder = ord; l.frustumCulled = false; g.add(l); return m; };
  const a = mk('rgb(15,30,31)', 3.5, 0.8, false, 3), b = mk('#f6db94', 1.6, 1, true, 4), c = mk('#f6db94', 1.6, 0, true, 4); scene.add(g);
  /** [dist]: how far the camera is, km. The dashes keep their size on the screen, one set fading into the next. */
  g.set = (al, dist) => { g.visible = al > 0.01; const e = Math.log2(Math.max(0.5, dist) / 4), n = Math.floor(e), f = clamp((e - n - 0.35) / 0.3); a.opacity = 0.8 * al; [[b, n, 1 - f], [c, n + 1, f]].forEach(([m, k, o]) => { m.dashScale = 2 ** -k; m.opacity = al * o; }); };
  g.flat = (on) => [a, b, c].forEach((m) => { m.depthTest = !on; }); return g;
}
/** A sea of cloud: thins out where the land comes up through it. */
export function clouds(R, y = 1.15) {
  const m = new THREE.Mesh(new THREE.PlaneGeometry(R.meta.far, R.meta.far).rotateX(-Math.PI / 2), new THREE.ShaderMaterial({
    transparent: true, depthWrite: false, side: THREE.DoubleSide, uniforms: { ...shared, uDem: R.near.material.uniforms.uDem, uFdem: R.far.material.uniforms.uDem, uKm: { value: R.km }, uFar: { value: R.meta.far }, uA: { value: 1 }, uRise: R.u.uRise, uCov: { value: 0.5 } },
    vertexShader: 'varying vec3 vW;void main(){vec4 p=modelMatrix*vec4(position,1.);vW=p.xyz;gl_Position=projectionMatrix*viewMatrix*p;}',
    fragmentShader: `${COMMON} uniform sampler2D uDem,uFdem;uniform float uKm,uFar,uA,uRise,uCov;varying vec3 vW;void main(){vec2 p=vW.xz;float h=(abs(p.x)<uKm*.5&&abs(p.y)<uKm*.5?texture2D(uDem,p/uKm+.5).r:texture2D(uFdem,p/uFar+.5).r)*.001*uRise;
     float n=fbm(p*.32+vec2(uTime*.05,uTime*.02)),e=fbm(p*1.7-vec2(uTime*.06,0.));float d=vW.y-h;float a=smoothstep(.02,.42,d+(n-.5)*.5)*smoothstep(uCov-.22,uCov+.16,n*.75+e*.25+.12);
     float l=fbm(p*.32+vec2(uTime*.05,uTime*.02)+normalize(uSun.xz)*.35);vec3 c=mix(uAmb*1.15,uSunCol*.95+uAmb*.5,clamp(.55+(n-l)*2.4+(e-.5)*.5,0.,1.));
     vec3 v=vW-cameraPosition;float D=length(v);float f=1.-exp(-D*uFog*1.2);gl_FragColor=vec4(tone(mix(c,haze(v/D),f)),a*uA*smoothstep(.15,1.2,D));}`,
  }));
  m.position.y = y; m.renderOrder = 2; m.frustumCulled = false; scene.add(m); m.a = m.material.uniforms.uA; m.cov = m.material.uniforms.uCov; return m;
}

/** A camera move: keys of [time, x, z, height, distance, bearing, pitch, fov], smooth through every key. */
export function path(keys) {
  const n = keys.length, D = keys[0].length;
  const slope = (i, c) => { if (i === 0 || i === n - 1) return 0; const a = keys[i - 1], b = keys[i], d = keys[i + 1], s0 = (b[c] - a[c]) / (b[0] - a[0]), s1 = (d[c] - b[c]) / (d[0] - b[0]); return s0 * s1 <= 0 ? 0 : (2 * s0 * s1) / (s0 + s1); };
  return (t) => {
    let i = 0; while (i < n - 2 && t > keys[i + 1][0]) i++; const a = keys[i], b = keys[i + 1], h = b[0] - a[0], s = clamp((t - a[0]) / h), out = [t];
    for (let c = 1; c < D; c++) { const m0 = slope(i, c) * h, m1 = slope(i + 1, c) * h, s2 = s * s, s3 = s2 * s; out.push((2 * s3 - 3 * s2 + 1) * a[c] + (s3 - 2 * s2 + s) * m0 + (3 * s2 - 2 * s3) * b[c] + (s3 - s2) * m1); }
    return out;
  };
}
/** The same keys as one glide: the whole move is averaged over [sigma] seconds, so speed and turning never jump. ends: held still outside them. */
export function glide(keys, sigma = 0.55, hz = 60) {
  const f = path(keys), t1 = keys.at(-1)[0], n = Math.ceil(t1 * hz) + 1, r = Math.ceil(sigma * 3 * hz), D = keys[0].length - 1, raw = []; for (let i = -r; i < n + r; i++) raw.push(f(clamp(i / hz, 0, t1)).slice(1));
  const k = []; let s = 0; for (let j = -r; j <= r; j++) { const v = Math.exp(-0.5 * (j / hz / sigma) ** 2); k.push(v); s += v; }
  const out = []; for (let i = 0; i < n; i++) { const o = new Array(D).fill(0); for (let j = 0; j <= 2 * r; j++) { const q = raw[i + j], w = k[j] / s; for (let c = 0; c < D; c++) o[c] += q[c] * w; } out.push(o); }
  const at = (t) => { const x = clamp(t, 0, t1) * hz, i = Math.min(n - 2, Math.floor(x)), a = x - i; return [t, ...out[i].map((v, c) => lerp(v, out[i + 1][c], a))]; }; at.out = out; at.hz = hz; return at;
}
/** Where the camera stands for a key: [x, y, z]. */
export const stand = ([, x, z, y, d, b, p]) => { const B = (b * Math.PI) / 180, Q = (Math.min(89.9, p) * Math.PI) / 180; return [x - Math.sin(B) * Math.cos(Q) * d, y + Math.sin(Q) * d, z + Math.cos(B) * Math.cos(Q) * d]; };
/** A whole flight worked out beforehand: keys glided, the camera eased up and over any ground nearer than [clear] km, so nothing is corrected mid-shot. */
export function fly(R, keys, { sigma = 0.6, clear = 0.35, wide = 0.35, rise = () => 1, bank = () => 0 } = {}) {
  const at = glide(keys, sigma), n = at.out.length, hz = at.hz, need = new Float64Array(n), w = wide;
  for (let i = 0; i < n; i++) { const o = at.out[i], q = Math.exp(o[3]), [cx, cy, cz] = stand([0, o[0], o[1], o[2], q, o[4], o[5]]); let g = -1e9; for (const [dx, dz] of [[0, 0], [w, 0], [-w, 0], [0, w], [0, -w]]) g = Math.max(g, R.ground(cx + dx, cz + dz) / 1000); need[i] = Math.max(0, g * rise(i / hz) + clear - cy); }
  const m = Math.round(0.9 * hz), top = need.map((_, i) => { let v = 0; for (let j = Math.max(0, i - m); j <= Math.min(n - 1, i + m); j++) v = Math.max(v, need[j]); return v; }), s = 0.45 * hz, r = Math.ceil(s * 2.6), up = new Float64Array(n);
  for (let i = 0; i < n; i++) { let a = 0, b = 0; for (let j = -r; j <= r; j++) { const k = Math.exp(-0.5 * (j / s) ** 2); a += k * top[clamp(i + j, 0, n - 1)]; b += k; } up[i] = a / b; }
  const f = (t) => { const k = at(t), x = clamp(t, 0, keys.at(-1)[0]) * hz, i = Math.min(n - 2, Math.floor(x)); k[4] = Math.exp(k[4]); k.up = lerp(up[i], up[i + 1], x - i); k.roll = bank(t) * (at(t + 0.15)[5] - at(t - 0.15)[5]) / 0.3; return k; }; // leaning into turns: [bank] degrees for each degree a second
  f.put = (k) => { const [cx, cy, cz] = stand(k); camera.position.set(cx, cy + k.up, cz); camera.up.set(0, 1, 0); camera.fov = k[7] || 42; camera.updateProjectionMatrix(); camera.lookAt(SHAPE.set(k[1], k[3], k[2])); if (k.roll) camera.rotateZ((-k.roll * Math.PI) / 180); camera.updateMatrixWorld(); }; return f;
}
/** bearing: the way the camera looks (0 north, 90 east). pitch: 90 straight down, 0 level. */
export function look(R, k, t = 0, shake = 0.4) {
  const [, x, z, y, dist, brg, pit, fov] = k, b = ((brg + Math.sin(t * 0.7) * 0.25 * shake) * Math.PI) / 180, p = (Math.min(89.9, pit + Math.sin(t * 0.9 + 1) * 0.18 * shake) * Math.PI) / 180;
  const T = SHAPE.set(x, y, z); camera.position.set(T.x - Math.sin(b) * Math.cos(p) * dist, T.y + Math.sin(p) * dist, T.z + Math.cos(b) * Math.cos(p) * dist);
  if (R) { const g = (R.ground(camera.position.x, camera.position.z) / 1000) * R.rise + 0.12; if (camera.position.y < g) camera.position.y = g; }
  camera.up.set(pit > 80 ? Math.sin(b) : 0, pit > 80 ? 0 : 1, pit > 80 ? -Math.cos(b) : 0); if (pit > 80) camera.up.lerp(new THREE.Vector3(0, 1, 0), 0.0001);
  camera.fov = fov || 42; camera.updateProjectionMatrix(); camera.lookAt(T); camera.updateMatrixWorld();
}
const v = new THREE.Vector3();
/** Screen pixels of a point in the world. */
export function project(p) { v.copy(p).project(camera); return { x: (v.x * 0.5 + 0.5) * W, y: (-v.y * 0.5 + 0.5) * H, front: v.z < 1 && v.z > -1 }; }
/** Whether the land hides a point. */
export function hidden(R, p) { const a = camera.position, n = 60; for (let i = 1; i < n; i++) { const k = i / n, x = lerp(a.x, p.x, k), y = lerp(a.y, p.y, k), z = lerp(a.z, p.z, k); if (k < 0.985 && (R.ground(x, z) / 1000) * R.rise > y + 0.015) return true; } return false; }
export function draw(t) {
  shared.uFog.value = env.fog; shared.uNight.value = env.night; shared.uExp.value = env.exposure; shared.uGlow.value = env.glow; shared.uTime.value = t; shared.uMist.value = env.mist; shared.uMistTop.value = env.mistTop;
  sky.material.uniforms.uInv.value.copy(camera.projectionMatrixInverse).premultiply(camera.matrixWorld); renderer.render(scene, camera);
}
/** The website's own clear sky in place of the lit one. */
export const plainSky = (on) => { sky.material.uniforms.uPlain.value = on ? 1 : 0; };
export const skyInk = (k, col) => { sky.material.uniforms.uInk.value = k; if (col) sky.material.uniforms.uInkCol.value.set(col); };
/** Sun from a compass bearing and a height, both in degrees. */
export function sun(brg, alt) { const b = (brg * Math.PI) / 180, a = (alt * Math.PI) / 180; env.sun.set(Math.sin(b) * Math.cos(a), Math.sin(a), -Math.cos(b) * Math.cos(a)); }
/** Light by name, mixed: day, gold, dawn, night. */
const L = {
  day: [[1.55, 1.42, 1.22], [0.44, 0.53, 0.66], [0.62, 0.74, 0.86], [0.92, 0.9, 0.84], [0.16, 0.38, 0.7], 0.011, 0, 1.05, 0.7],
  gold: [[2.2, 1.32, 0.66], [0.32, 0.41, 0.62], [0.6, 0.62, 0.72], [1.7, 0.98, 0.5], [0.07, 0.27, 0.78], 0.012, 0, 1.0, 1],
  dawn: [[2.3, 0.9, 0.42], [0.22, 0.31, 0.56], [0.52, 0.36, 0.5], [2.0, 0.74, 0.34], [0.04, 0.12, 0.46], 0.013, 0.1, 1.0, 1],
  night: [[0.16, 0.22, 0.38], [0.05, 0.075, 0.14], [0.03, 0.05, 0.1], [0.05, 0.08, 0.15], [0.006, 0.012, 0.035], 0.012, 1, 1.0, 0.2],
};
export function light(a, b = a, k = 0) {
  const A = L[a], B = L[b], m = (i) => A[i].map((x, j) => lerp(x, B[i][j], k));
  env.sunCol.setRGB(...m(0), THREE.LinearSRGBColorSpace); env.amb.setRGB(...m(1), THREE.LinearSRGBColorSpace); env.fogCol.setRGB(...m(2), THREE.LinearSRGBColorSpace); env.fogSun.setRGB(...m(3), THREE.LinearSRGBColorSpace); env.zen.setRGB(...m(4), THREE.LinearSRGBColorSpace);
  env.fog = lerp(A[5], B[5], k); env.night = lerp(A[6], B[6], k); env.exposure = lerp(A[7], B[7], k); env.glow = lerp(A[8], B[8], k);
}
export { THREE };
