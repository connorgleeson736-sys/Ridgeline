// Name that Skyline's panoramas: the ground traced outward from one spot, column by column.
// Built and called by panoramas.py.  gcc -O3 -march=native -ffast-math -fopenmp -shared -fPIC
#include <math.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

typedef struct { const float *h; int w, height; double x0, y0, scale, reach; } Dem; // scale: pixels a world unit
static const double PI = 3.14159265358979323846;

static float bil(const Dem *m, double wx, double wy) {
  double x = (wx - m->x0) * m->scale - .5, y = (wy - m->y0) * m->scale - .5;
  if (x < 0) x = 0; if (y < 0) y = 0; if (x > m->w - 1.001) x = m->w - 1.001; if (y > m->height - 1.001) y = m->height - 1.001;
  int i = (int)x, j = (int)y; float u = x - i, v = y - j; const float *p = m->h + (size_t)j * m->w + i;
  return (p[0] * (1 - u) + p[1] * u) * (1 - v) + (p[m->w] * (1 - u) + p[m->w + 1] * u) * v;
}
// Finest ground first, easing into the next over the last fifth of its reach.
static float ground(const Dem *m, int n, double wx, double wy, double d) {
  int k = 0; while (k < n - 1 && d >= m[k].reach) k++;
  float h = bil(m + k, wx, wy);
  if (k < n - 1) { double t = (d / m[k].reach - .8) / .2; if (t > 0) h = h * (1 - t) + bil(m + k + 1, wx, wy) * t; }
  return h < 0 ? 0 : h;
}
// World units: web mercator, 0 to 1. mpu: metres a unit here.

/* Distance along the ground to where each row's edge meets it (0: sky), for one direction. rows
 * run from the bottom; tans[r] is the tangent of edge r's height. */
static void trace(const Dem *m, int n, double cx, double cy, double mpu, double eye, double az, const float *tans, int edges, float far, float *out) {
  double sx = sin(az) / mpu, sy = -cos(az) / mpu, d = 2; int r = 0;
  double h0 = ground(m, n, cx + sx * d, cy + sy * d, d) - eye, d0 = d;
  while (r < edges && tans[r] <= h0 / d0) out[r++] = d0;
  while (d < far && r < edges) {
    double finest = d < 160 ? .7 : d < 500 ? 1.2 : d < 1300 ? 2.4 : d < 4500 ? 5 : d < 14000 ? 9 : d < 40000 ? 18 : 36, step = d * .0025; if (step < .25) step = .25; if (step > finest) step = finest;
    d += step;
    double h = ground(m, n, cx + sx * d, cy + sy * d, d) - eye;
    while (r < edges && tans[r] * d <= h) { // the ray meets the ground between d0 and d
      double a = h0 - tans[r] * d0, b = h - tans[r] * d, t = a - b == 0 ? 1 : a / (a - b);
      if (t < 0) t = 0; if (t > 1) t = 1;
      out[r++] = d0 + (d - d0) * t;
    }
    h0 = h; d0 = d;
  }
  while (r < edges) out[r++] = 0;
}
static int level(double d, double per, double mpu, int lo, int hi) {
  int z = (int)floor(log2(mpu / 256 / (d / per)) + .65); return z < lo ? lo : z > hi ? hi : z;
}
static int64_t key(int z, int x, int y) { return ((int64_t)z << 48) | ((int64_t)x << 24) | y; }

/* The photo tiles a panorama needs. out: keys, with repeats; returns how many. */
int64_t needs(const Dem *m, int n, double cx, double cy, double mpu, double eye, int W, const float *tans, int edges, float far, double per, int lo, int hi, int64_t *out, int64_t most) {
  int64_t count = 0;
  #pragma omp parallel
  {
    float *d = malloc(edges * sizeof(float));
    #pragma omp for schedule(dynamic, 16)
    for (int c = 0; c < W; c++) {
      double az = 2 * PI * (c + .5) / W; int64_t last = -1;
      trace(m, n, cx, cy, mpu, eye, az, tans, edges, far, d);
      for (int r = 0; r < edges; r++) {
        if (d[r] <= 0) break;
        int z = level(d[r], per, mpu, lo, hi); double s = ldexp(1, z);
        int64_t k = key(z, (int)((cx + sin(az) * d[r] / mpu) * s), (int)((cy - cos(az) * d[r] / mpu) * s));
        if (k != last) { int64_t at;
          #pragma omp atomic capture
          at = count++;
          if (at < most) out[at] = k; last = k; }
      }
    }
    free(d);
  }
  return count < most ? count : most;
}

typedef struct { const int64_t *keys; const uint8_t *px; int n; int64_t k; const uint8_t *t; } Tiles;
static const uint8_t *find(Tiles *s, int64_t k) {
  if (k == s->k) return s->t;
  int a = 0, b = s->n - 1; const uint8_t *t = NULL;
  while (a <= b) { int c = (a + b) >> 1; if (s->keys[c] == k) { t = s->px + (size_t)c * 196608; break; } if (s->keys[c] < k) a = c + 1; else b = c - 1; }
  s->k = k; s->t = t; return t;
}
static int photo(Tiles *s, int z, int lo, double wx, double wy, float *rgb) {
  for (; z >= lo; z--) {
    double f = ldexp(256, z), x = wx * f - .5, y = wy * f - .5; int i = (int)floor(x), j = (int)floor(y); float u = x - i, v = y - j;
    const uint8_t *main = find(s, key(z, (int)floor(wx * f) >> 8, (int)floor(wy * f) >> 8)); if (!main) continue;
    int tx = (int)floor(wx * f) >> 8, ty = (int)floor(wy * f) >> 8; float c[3] = {0, 0, 0};
    for (int q = 0; q < 4; q++) {
      int a = i + (q & 1), b = j + (q >> 1); float w = ((q & 1) ? u : 1 - u) * ((q >> 1) ? v : 1 - v);
      const uint8_t *t = main;
      if (a >> 8 != tx || b >> 8 != ty) { t = find(s, key(z, a >> 8, b >> 8)); if (!t) { t = main; a = a < tx << 8 ? tx << 8 : a > (tx << 8) + 255 ? (tx << 8) + 255 : a; b = b < ty << 8 ? ty << 8 : b > (ty << 8) + 255 ? (ty << 8) + 255 : b; } }
      const uint8_t *p = t + ((b & 255) * 256 + (a & 255)) * 3; for (int e = 0; e < 3; e++) c[e] += w * p[e];
    }
    for (int e = 0; e < 3; e++) rgb[e] = c[e] / 255;
    return 1;
  }
  return 0;
}
static float smooth(float a, float b, float x) { x = (x - a) / (b - a); x = x < 0 ? 0 : x > 1 ? 1 : x; return x * x * (3 - 2 * x); }

static float grade(float v, float mean) { v += (mean - v) * .25f; v = (v - .5f) / (1 - .26f) + .5f; v = .058f + (1 - .058f) * v; return v < 0 ? 0 : v > 1 ? 1 : v; }

/* The picture, W by H, top row first, from 2 by 2 rays a pixel. */
void render(const Dem *m, int n, double cx, double cy, double mpu, double eye, int W, int H, const float *tans, float far, double per, int lo, int hi, const int64_t *keys, const uint8_t *px, int tiles, float bottom, float top, uint8_t *out, int64_t *missing) {
  int edges = H * 2 + 1; int64_t miss = 0;
  static const float SKY[3] = {.471f, .710f, .996f}, LOW[3] = {.875f, .925f, .965f}, HAZE[3] = {.745f, .845f, .935f};
  // The sea past its photographs: the colour of the water that is photographed, if there is any.
  float SEA[3] = {.115f, .275f, .355f}; double sum[3] = {0, 0, 0}; int wet = 0; Tiles look = {keys, px, tiles, -1, NULL};
  for (int c = 0; c < 720; c++) for (double e = 300; e < 8000; e *= 1.12) {
    double x = cx + sin(c * PI / 360) * e / mpu, y = cy - cos(c * PI / 360) * e / mpu; float q[3];
    if (ground(m, n, x, y, e) >= .5f || !photo(&look, level(e, per, mpu, lo, hi), lo, x, y, q)) continue;
    if (q[0] > .13f || q[0] + q[1] + q[2] < .05f) continue;
    wet++; for (int k = 0; k < 3; k++) sum[k] += q[k];
  }
  if (wet > 150) { float mean = (sum[0] + sum[1] + sum[2]) / 3 / wet; for (int k = 0; k < 3; k++) { float v = sum[k] / wet; v = grade(v, mean); SEA[k] = v; } }
  #pragma omp parallel reduction(+ : miss)
  {
    float *d = malloc(edges * sizeof(float)), *acc = malloc(H * 3 * sizeof(float)); Tiles s = {keys, px, tiles, -1, NULL};
    #pragma omp for schedule(dynamic, 16)
    for (int c = 0; c < W; c++) {
      memset(acc, 0, H * 3 * sizeof(float));
      for (int half = 0; half < 2; half++) {
        double az = 2 * PI * (c + .25 + .5 * half) / W, ex = sin(az) / mpu, ey = -cos(az) / mpu;
        trace(m, n, cx, cy, mpu, eye, az, tans, edges, far, d);
        for (int r = 0; r < H * 2; r++) {
          float col[3]; double a = d[r], b = d[r + 1];
          if (a > 0) {
            if (b <= 0) b = a; // the skyline itself
            double mid = (a + b) / 2, foot = mid / per; int z = level(mid, per, mpu, lo, hi), taps = (int)((b - a) / foot) + 1; if (taps > 7) taps = 7;
            // Past a ridge the next row is far away: this one stays on its own side.
            if (b - a > mid * .25 + 20) { b = a; taps = 1; }
            float q[3] = {0, 0, 0}, sea = 0; int got = 0;
            for (int t = 0; t < taps; t++) { double e = a + (b - a) * (t + .5) / taps; float p[3]; if (photo(&s, z, lo, cx + ex * e, cy + ey * e, p)) { got++; for (int k = 0; k < 3; k++) q[k] += p[k]; } }
            if (got) for (int k = 0; k < 3; k++) q[k] /= got; else { miss++; q[0] = .32f; q[1] = .38f; q[2] = .33f; }
            // The sea's photographs fade to white some way out, or stop at black: the white taken
            // back out, easing into a sea colour of its own (sand and the surf nearby are left).
            if (ground(m, n, cx + ex * a, cy + ey * a, a) < .5f) {
              float lum = (q[0] + q[1] + q[2]) / 3, dark = 1 - smooth(.01f, .05f, lum), w = (q[0] - .10f) / .9f; if (w < 0) w = 0; if (w > .8f) w = .8f;
              float on = smooth(60, 170, mid) * (1 - smooth(.02f, .07f, q[0] - q[2]));
              for (int k = 0; k < 3; k++) { float v = (q[k] - w) / (1 - w); if (v < 0) v = 0; q[k] += (v - q[k]) * on; }
              sea = smooth(.04f, .42f, w) * on; if (dark > sea) sea = dark;
            }
            // The website's colours (map/style.js grade): MapLibre's raster saturation, contrast, brightness.
            float mean = (q[0] + q[1] + q[2]) / 3;
            for (int k = 0; k < 3; k++) q[k] = grade(q[k], mean);
            float haze = .72f * (1 - expf(-powf((float)mid / 52000, 1.15f)));
            for (int k = 0; k < 3; k++) { float v = q[k] * (1 - sea) + SEA[k] * sea; col[k] = v * (1 - haze) + HAZE[k] * haze; }
          } else {
            float up = bottom + (top - bottom) * (r + .5f) / (H * 2), t = up <= 0 ? 0 : 1 - expf(-up / 8.5f); if (up > top - 6) t += (1 - t) * smooth(top - 6, top, up);
            for (int k = 0; k < 3; k++) col[k] = LOW[k] * (1 - t) + SKY[k] * t;
          }
          float *o = acc + (r >> 1) * 3; for (int k = 0; k < 3; k++) o[k] += col[k];
        }
      }
      uint32_t noise = c * 2654435761u;
      for (int r = 0; r < H; r++) { uint8_t *o = out + ((size_t)(H - 1 - r) * W + c) * 3; noise = noise * 1664525u + 1013904223u; float dither = (noise >> 24) / 255.f - .5f; for (int k = 0; k < 3; k++) { float v = acc[r * 3 + k] * 63.75f + .5f + dither * .8f; o[k] = v < 0 ? 0 : v > 255 ? 255 : (uint8_t)v; } }
    }
    free(d); free(acc);
  }
  *missing = miss;
}
