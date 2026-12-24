// Which kind of tree stands here. Shares by place come from forest.json (see its notes); the rules below choose one tree's kind from its size, shape and height above the sea.
// Kinds: 0 red, hard and black beech, 1 silver beech, 2 mountain beech, 3 rimu, kauri and other native conifers, 4 broadleaf, 5 tree fern, 6 manuka, kanuka and scrub, 7 standing dead, 8 plantation conifers.
//
//   use(json);                             // the grid, once
//   const m = mix(lon, lat);               // once every hundred metres or so is plenty
//   const kind = pick(m, { height, altitude, slope, point, ratio, lat, random, above, gully, exotic });

let G = null;
export function use(j) {
  const code = new Uint8Array(128);
  for (let i = 0; i < 64; i++) code[j.alphabet.charCodeAt(i)] = i;
  const runs = (s, n) => {
    const out = new Uint8Array(n);
    let at = 0, on = 0, v = 0, shift = 0;
    for (let i = 0; i < s.length; i++) {
      const c = code[s.charCodeAt(i)];
      v += (c & 31) << shift; shift += 5;
      if (c & 32) continue;
      if (on) out.fill(1, at, at + v);
      at += v; on ^= 1; v = 0; shift = 0;
    }
    return out;
  };
  const g = j.grid, n = g.columns * g.rows, land = runs(j.land, n), q = j.standsFiner;
  const share = new Float32Array(n * 8), known = land;
  for (let i = 0, k = 0; i < n; i++) if (land[i]) {
    let sum = 0;
    for (let b = 0; b < 8; b++) { const v = code[j.cells.charCodeAt(k++)]; share[i * 8 + b] = v; if (b < 7) sum += v; }
    for (let b = 0; b < 7; b++) share[i * 8 + b] /= sum || 1;
    share[i * 8 + 7] /= 63;
  }
  // Altitudes by whole and half degrees, so that a tree costs one look-up.
  const at = (t, lat) => { let i = 0; while (i < t.length - 2 && lat > t[i + 1][0]) i++; const a = t[i], b = t[i + 1], f = Math.min(1, Math.max(0, (lat - a[0]) / (b[0] - a[0]))); return a[1] + (b[1] - a[1]) * f; };
  const A = j.altitude, limits = [];
  for (let lat = -48; lat <= -34; lat += 0.1) limits.push([at(A.upper[0], lat), at(A.upper[1], lat), at(A.mountainLow, lat), at(A.upper[3], lat), at(A.upper[4], lat), at(A.upper[5], lat), at(A.treeline, lat)]);
  G = { ...g, q, share, known, stand: runs(j.stands, n * q * q), limits };
  return G;
}

const clamp = (v) => (v < 0 ? 0 : v > 1 ? 1 : v);

// The shares of kinds 0 to 8 at a place, adding to 1. Share 8 is over a half inside a plantation (told to about 1 km) and never outside.
export function mix(lon, lat, out = new Float32Array(9)) {
  const g = G, w = g.columns, h = g.rows, q = g.q, share = g.share, known = g.known;
  const fx = (lon - g.west) / g.dx, fy = (lat - g.north) / g.dy, x = Math.floor(fx - 0.5), y = Math.floor(fy - 0.5), u = fx - 0.5 - x, v = fy - 0.5 - y;
  let a0 = 0, a1 = 0, a2 = 0, a3 = 0, a4 = 0, a5 = 0, a6 = 0, a8 = 0, sum = 0;
  for (let r = 0; sum === 0 && r < 9; r++) { // the four cells about it; off the edge of the land, the nearest that is known
    const more = r > 1 ? r - 1 : 0, far = r || 1;
    for (let j = Math.max(0, y - more); j <= y + far && j < h; j++) for (let i = Math.max(0, x - more); i <= x + far && i < w; i++) {
      const c = j * w + i, f = r ? 1 : (i === x ? 1 - u : u) * (j === y ? 1 - v : v), at = c * 8;
      if (known[c] === 0) continue;
      a0 += share[at] * f; a1 += share[at + 1] * f; a2 += share[at + 2] * f; a3 += share[at + 3] * f; a4 += share[at + 4] * f; a5 += share[at + 5] * f; a6 += share[at + 6] * f;
      a8 += share[at + 7] * f; sum += f;
    }
  }
  if (sum === 0) { out.fill(0); out[4] = 1; return out; }
  const sx = Math.floor(fx * q), sy = Math.floor(fy * q), inside = sx >= 0 && sy >= 0 && sx < w * q && sy < h * q && g.stand[sy * w * q + sx] === 1;
  const pine = inside ? 0.95 : Math.min(0.4, a8 / sum), n = (1 - pine) / (a0 + a1 + a2 + a3 + a4 + a5 + a6);
  out[0] = a0 * n; out[1] = a1 * n; out[2] = a2 * n; out[3] = a3 * n; out[4] = a4 * n; out[5] = a5 * n; out[6] = a6 * n; out[7] = 0;
  out[8] = pine;
  return out;
}

// One tree's kind. height and altitude in metres, slope as rise over run, point 0 (flat top) to 1 (cone), ratio crown radius over height.
// Optional: above, metres it stands over the canopy about it; gully, 0 (ridge) to 1 (gully floor); pale, bronze and fresh, how the photo shows this crown against the forest about it (workers/trees.js); exotic, true or false where a map of plantations is to hand (it then overrules the grid's).
export function pick(m, o) {
  const random = o.random;
  if (o.exotic === undefined ? m[8] > 0.5 : o.exotic) return 8; // a stand is all one kind
  const h = o.height, a = o.altitude, row = ((o.lat + 48) * 10 + 0.5) | 0, L = G.limits[row < 0 ? 0 : row > G.limits.length - 1 ? G.limits.length - 1 : row];
  const point = o.point === undefined ? 0.5 : o.point, ratio = o.ratio === undefined ? 0.2 : o.ratio, slope = o.slope || 0, above = o.above;
  // By altitude: each kind fades out over 200 m about its limit, and mountain beech takes over towards the treeline.
  const high = clamp((a - L[2]) / (L[6] - L[2] || 1));
  let w0 = m[0] * clamp((L[0] + 100 - a) / 200), w1 = m[1] * clamp((L[1] + 100 - a) / 200) * (1 + 0.5 * high), w2 = m[2] * (0.6 + 3.4 * high);
  let w3 = m[3] * (0.2 + 0.8 * clamp((L[3] + 100 - a) / 200)), w4 = m[4] * (0.15 + 0.85 * clamp((L[4] + 100 - a) / 200)), w5 = m[5] * clamp((L[5] + 100 - a) / 200), w6 = m[6];
  // By size: tall conifers over the rest, tree ferns and scrub low down.
  const tall = above === undefined ? 1 + 3 * clamp((h - 22) / 14) : 0.6 + 5.4 * clamp((above - 2) / 10);
  w3 *= tall * (h < 6 ? 0.5 : 1) * (0.6 + 0.8 * point);
  w4 *= (h > 30 ? 0.4 : 1) * (1.25 - 0.5 * point);
  if (a > L[3]) w3 *= clamp((24 - h) / 8); // above the rimu line only small cedars and mountain totara
  if (h > 24) w2 *= clamp((32 - h) / 8);
  const low = (ratio * h > 3.6 ? 0 : 1) * clamp((11 - h) / 4) * clamp((h - 1.5) / 1.5); // a tree fern's crown is 3 to 10 m up
  w5 *= low * (2.6 - 1.4 * point) * (ratio > 0.25 ? 1.5 : 0.8) * (above === undefined ? 1 : clamp((4 - above) / 4));
  w5 *= o.gully === undefined ? (slope > 0.9 ? 0.5 : 1) : 0.25 + 2.25 * o.gully;
  w6 *= h < 5 ? 2.5 : 1.6 * clamp((10 - h) / 5) * (ratio * h > 3 ? 0.2 : 1);
  if (h < 5) { w6 += 0.04; if (a > L[6] - 150) w6 += 0.3; } // the scrub at the top of the forest
  // By the photo: rimu are browner than what they stand among, broadleaves and ferns a fresher green.
  if (o.bronze !== undefined) { w3 *= Math.exp(1.1 * o.bronze - 0.5 * o.fresh); w4 *= Math.exp(0.7 * o.fresh - 0.4 * o.bronze); w5 *= Math.exp(1.1 * o.fresh - 0.6 * o.bronze); }
  const sum = w0 + w1 + w2 + w3 + w4 + w5 + w6;
  if (!(sum > 1e-6)) return h < 6 ? 6 : m[0] + m[1] + m[2] > 0.1 ? 2 : 4;
  let r = random() * sum, k;
  if ((r -= w4) < 0) k = 4; else if ((r -= w3) < 0) k = 3; else if ((r -= w0) < 0) k = 0; else if ((r -= w1) < 0) k = 1; else if ((r -= w2) < 0) k = 2; else if ((r -= w6) < 0) k = 6; else k = w5 > 0 ? 5 : w4 >= w2 ? 4 : 2;
  // Dead ones show in the photo as pale grey crowns; without one, about as many as there usually are.
  return h > 8 && k !== 5 && k !== 6 && (o.pale === undefined ? k < 3 && h > 15 && random() < 0.015 : o.pale > 0.35) ? 7 : k;
}
