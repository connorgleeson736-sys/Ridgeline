#!/usr/bin/env python3
"""Finds Name that Skyline's viewpoints: data/skyline.json.

Every named peak, pass, hut and headland away from town is tried. From each, the horizon is
traced over LINZ's elevation, all the way round. A place is kept for how good its best view
is: a skyline with shape, near and far ground, and not a wall in the face. They are then
spread over the country, so the Southern Alps don't take every day.

    LINZ_API_KEY=... python3 tools/skyline/views.py CACHE_DIR [places.tsv]

CACHE_DIR keeps the elevation tiles (about 150 MB). Needs numpy and Pillow.
"""
import io, json, math, multiprocessing, os, re, sys, urllib.request
from concurrent.futures import ThreadPoolExecutor
from functools import lru_cache
import numpy as np
from PIL import Image

HERE = os.path.dirname(os.path.abspath(__file__))
ARGS = [a for a in sys.argv[1:] if not a.startswith('--')]
CACHE = ARGS[0]
PLACES = ARGS[1] if len(ARGS) > 1 else os.path.join(HERE, '../../../native-wgpu/android/app/src/main/assets/search/places.tsv')
OUT = os.path.join(HERE, '../../data/skyline.json')
KEY = os.environ['LINZ_API_KEY']
Z, X0, X1, Y0, Y1 = 11, 1968, 2042, 1246, 1338  # New Zealand's three main islands
FINE = 14
AZ = np.arange(0, 360, 3.0)
FAR = np.concatenate([np.arange(150, 2000, 75), np.geomspace(2000, 60000, 130)])
# Skylines people know, for the first rounds of a day.
ICONS = {'Aoraki / Mount Cook': (170.1418, -43.5950), 'Mount Taranaki': (174.0634, -39.2968), 'Mount Ruapehu': (175.5683, -39.2817),
         'Mount Ngauruhoe': (175.6323, -39.1568), 'Mitre Peak': (167.8564, -44.6322), 'Mount Aspiring / Tititea': (168.7280, -44.3840),
         'Rangitoto': (174.8600, -36.7867), 'The Remarkables': (168.8130, -45.0560), 'Mount Tarawera': (176.5060, -38.2270)}


def lonlat(p, z):
    lon, lat = np.asarray(p[0], float), np.radians(np.asarray(p[1], float))
    n = 2 ** z * 256
    return (lon + 180) / 360 * n, (1 - np.log(np.tan(lat) + 1 / np.cos(lat)) / math.pi) / 2 * n


@lru_cache(maxsize=4000)
def tile(z, x, y):
    path = os.path.join(CACHE, f'{z}-{x}-{y}.png')
    if not os.path.exists(path):
        url = f'https://basemaps.linz.govt.nz/v1/tiles/elevation/WebMercatorQuad/{z}/{x}/{y}.png?pipeline=terrain-rgb&api={KEY}'
        for go in range(5):
            try:
                with urllib.request.urlopen(url, timeout=30) as r: data = r.read()
                break
            except urllib.error.HTTPError as e:
                if e.code in (204, 404): data = b''; break
                if go == 4: raise
            except OSError:
                if go == 4: raise
        with open(path + '.part', 'wb') as f: f.write(data)
        os.rename(path + '.part', path)
    data = open(path, 'rb').read()
    if not data: return np.zeros((256, 256), np.float32)
    a = np.asarray(Image.open(io.BytesIO(data)).convert('RGB'), np.float32)
    h = -10000 + (a[..., 0] * 65536 + a[..., 1] * 256 + a[..., 2]) * 0.1
    return np.where(h < -100, 0, h)


places = []
for line in open(PLACES, encoding='utf-8'):
    f = line.rstrip('\n').split('\t')
    if len(f) < 7: continue
    places.append({'kind': f[0], 'name': f[1], 'lat': float(f[3]), 'lon': float(f[4]), 'rank': float(f[5]), 'type': f[6]})
inside = [p for p in places if 166 < p['lon'] < 179 and -47.4 < p['lat'] < -34.2]

# ---- The country's ground ----
want = set()
for p in inside:
    x, y = lonlat((p['lon'], p['lat']), Z)
    for dx in (-1, 0, 1):
        for dy in (-1, 0, 1):
            tx, ty = int(x // 256) + dx, int(y // 256) + dy
            if X0 <= tx < X1 and Y0 <= ty < Y1: want.add((tx, ty))
ground = np.zeros(((Y1 - Y0) * 256, (X1 - X0) * 256), np.float32)
os.makedirs(CACHE, exist_ok=True)
with ThreadPoolExecutor(16) as pool:
    for (tx, ty), h in zip(want, pool.map(lambda t: tile(Z, *t), want)):
        ground[(ty - Y0) * 256:(ty - Y0 + 1) * 256, (tx - X0) * 256:(tx - X0 + 1) * 256] = h
print(len(want), 'tiles; highest', ground.max())
if '--tiles' in sys.argv: sys.exit()


def height(lon, lat):
    x, y = lonlat((lon, lat), Z)
    x, y = x - X0 * 256 - 0.5, y - Y0 * 256 - 0.5
    x, y = np.clip(x, 0, ground.shape[1] - 2), np.clip(y, 0, ground.shape[0] - 2)
    i, j = x.astype(int), y.astype(int)
    u, v = x - i, y - j
    return (ground[j, i] * (1 - u) + ground[j, i + 1] * u) * (1 - v) + (ground[j + 1, i] * (1 - u) + ground[j + 1, i + 1] * u) * v


def away(lon, lat, az, d):
    a = np.radians(az)
    return lon + np.sin(a) * d / (111320 * math.cos(math.radians(lat))), lat + np.cos(a) * d / 111320


def km(a, b):
    k = math.cos(math.radians((a[1] + b[1]) / 2))
    return math.hypot((a[0] - b[0]) * k, a[1] - b[1]) * 111.32


# ---- Candidates ----
towns = np.array([(p['lon'], p['lat']) for p in inside if p['kind'] == 'place' and p['type'] in ('City', 'Town', 'Suburb')])
seen, tries = set(), []
for p in inside:
    good = p['kind'] in ('peak', 'pass', 'hut') or (p['kind'] == 'coast' and p['type'] in ('Point', 'Cape', 'Head', 'Headland')) or (p['kind'] == 'ridge' and p['type'] in ('Ridge', 'Spur', 'Range'))
    if not good or not p['name'].strip() or re.match(r'^(BM|Trig|\d)', p['name']): continue
    k = math.cos(math.radians(p['lat']))
    if (np.hypot((towns[:, 0] - p['lon']) * k, towns[:, 1] - p['lat']) * 111.32).min() < 3: continue
    lon, lat = p['lon'], p['lat']
    if p['kind'] == 'peak':  # the name can sit off its summit
        az = np.repeat(np.arange(0, 360, 30), 4); d = np.tile([50, 100, 160, 220], 12)
        lo, la = away(lon, lat, az, d); h = height(lo, la)
        if h.max() > height(np.array([lon]), np.array([lat]))[0]: i = h.argmax(); lon, lat = float(lo[i]), float(la[i])
    key = (round(lon, 3), round(lat, 3))
    if key in seen: continue
    seen.add(key); tries.append({**p, 'lon': lon, 'lat': lat})
print(len(tries), 'places to try')

WIDE = 9  # samples each side of the way it faces: 27 degrees


def look(p, eye=None):
    lo, la = away(p['lon'], p['lat'], AZ[:, None], FAR[None, :])
    h = height(lo, la)
    if eye is None:
        near = away(p['lon'], p['lat'], np.arange(0, 360, 45.0), 60)
        eye = max(float(height(np.array([p['lon']]), np.array([p['lat']]))[0]), float(height(*near).max())) + 15
    up = np.degrees(np.arctan2(h - eye, FAR[None, :]))
    top = np.maximum.accumulate(up, 1)
    return eye, h, up, top


def judge(p):
    eye, h, up, top = look(p)
    line = top[:, -1]
    dist = FAR[up.argmax(1)]
    shown = up >= top - 1e-6  # ground in view, by distance
    # How far a hillside close by fills the view, and how high it stands over its surroundings.
    close = np.clip(top[:, np.searchsorted(FAR, 800)] + 6, 0, 24) / 8
    over = float(np.clip((eye - h[:, (FAR > 1000) & (FAR < 4000)].mean()) / 350, -1, 1))
    best = (-1, 0)
    n = len(AZ)
    for i in range(0, n, 2):
        w = np.arange(i - WIDE, i + WIDE + 1) % n
        s, d = line[w], dist[w]
        trend = np.polyval(np.polyfit(np.arange(len(w)), s, 1), np.arange(len(w)))
        shape = min(float((s - trend).std()), 4) + 0.6 * min(float(np.abs(np.diff(s)).mean()), 2)
        rise = min(max(float(s[WIDE - 4:WIDE + 5].max()), 0), 14) / 14
        # Hills on the skyline, or a high place looking out over them; never flat land or open sea.
        if shape < 0.45 or (float(s[WIDE - 5:WIDE + 6].max()) < 3 and over < 0.8): continue
        deep = np.count_nonzero(shown[w][:, FAR > 1500]) / (len(w) * np.count_nonzero(FAR > 1500))
        layers = len(np.unique(np.digitize(d, [1500, 4000, 9000, 18000, 32000])))
        wall = max(0, float(s.mean()) - 13) / 8 + float((d < 700).mean()) * 1.6
        water = float(((h[w] < 1) & shown[w])[:, (FAR > 800) & (FAR < 25000)].mean())
        score = shape * 0.8 + rise * 1.6 + deep * 2.2 + layers * 0.18 + min(water, 0.12) * 2 - wall - float(close[w].mean()) * 0.9
        if score > best[0]: best = (score, i)
    return best[0] + 0.15 * min(float(line.std()), 5) + over * 0.8, float(AZ[best[1]]), float(eye)


with multiprocessing.get_context('fork').Pool() as pool:
    for p, got in zip(tries, pool.map(judge, tries, 200)): p['score'], p['face'], p['eye'] = got
# Parks and conservation land (a hut with a park's name close by) go first.
parks = np.array([(p['lon'], p['lat']) for p in inside if p['kind'] in ('hut', 'camp') and re.search(r'National Park|Forest Park|Conservation|Reserve', p['type'])])
for p in tries:
    if (np.hypot((parks[:, 0] - p['lon']) * math.cos(math.radians(p['lat'])), parks[:, 1] - p['lat']) * 111.32).min() < 7: p['score'] += 0.7
tries.sort(key=lambda p: -p['score'])
print('scores', np.percentile([p['score'] for p in tries], [50, 75, 90, 97]).round(2))

# ---- Spread over the country ----
MOST, APART, BLOCK = 5, 6.0, 45
picked, blocks = [], {}
for p in tries:
    b = (int(p['lon'] * 80 / BLOCK), int(p['lat'] * 111 / BLOCK))
    if p['score'] < 3.2 or blocks.get(b, 0) >= MOST or any(km((p['lon'], p['lat']), (q['lon'], q['lat'])) < APART for q in picked): continue
    blocks[b] = blocks.get(b, 0) + 1; picked.append(p)
print(len(picked), 'picked in', len(blocks), 'blocks')

# ---- What is in each view ----
peaks = [p for p in inside if p['kind'] == 'peak' and not re.match(r'^(BM|Trig|\d)', p['name'])]
PL = np.array([(p['lon'], p['lat']) for p in peaks])
tops = []
for lon, lat in PL:
    az = np.repeat(np.arange(0, 360, 45), 2); d = np.tile([80, 170], 8)
    tops.append(max(height(*away(lon, lat, az, d)).max(), height(np.array([lon]), np.array([lat]))[0]))
tops = np.array(tops)
huts = [p for p in inside if p['kind'] == 'hut' and p['type']]
towns2 = [p for p in inside if p['kind'] == 'place' and p['type'] in ('City', 'Town')]


def fine_eye(p):
    """The ground as the game draws it: the highest within 50 m, and a little over it."""
    x, y = lonlat((p['lon'], p['lat']), FINE)
    r = 50 / (40075016.7 * math.cos(math.radians(p['lat'])) / (2 ** FINE * 256))
    top = -1e9
    for a in np.linspace(0, 2 * math.pi, 24, endpoint=False):
        for q in (0, 0.5, 1):
            u, v = x + math.cos(a) * r * q, y + math.sin(a) * r * q
            top = max(top, float(tile(FINE, int(u // 256), int(v // 256))[int(v % 256), int(u % 256)]))
    return top


def finish(p):
    ground_at = fine_eye(p); eye = ground_at + 20
    _, h, up, top = look(p, eye)
    line = top[:, -1]
    k = math.cos(math.radians(p['lat']))
    dx, dy = (PL[:, 0] - p['lon']) * k * 111320, (PL[:, 1] - p['lat']) * 111320
    d = np.hypot(dx, dy); az = np.degrees(np.arctan2(dx, dy)) % 360; a = np.degrees(np.arctan2(tops - eye, d))
    named = []
    for i in np.where((d > 900) & (d < 50000))[0]:
        s = (az[i] / 3) % len(AZ); near = max(line[int(s)], line[(int(s) + 1) % len(AZ)])
        # On the skyline itself, or in plain sight before it.
        j = int(np.searchsorted(FAR, d[i] * 0.93)) - 1
        if a[i] < top[int(round(s)) % len(AZ), max(j, 0)] + 0.05: continue
        size = tops[i] / 1000 * 1.2 + a[i] * 0.35 - d[i] / 14000 + (1.2 if a[i] > near - 0.35 else 0)
        named.append((size, peaks[i]['name'], round(float(az[i]), 1), round(float(a[i]), 1), round(float(d[i]) / 1000, 1)))
    icon = None
    for name, q in ICONS.items():
        dist = km((p['lon'], p['lat']), q) * 1000
        if not 1200 < dist < 45000: continue
        ih = max(height(*away(q[0], q[1], np.repeat(np.arange(0, 360, 30), 3), np.tile([60, 200, 400], 12))))
        b = math.degrees(math.atan2((q[0] - p['lon']) * k, q[1] - p['lat'])) % 360; j = int(np.searchsorted(FAR, dist * 0.9)) - 1
        high = math.degrees(math.atan2(ih - eye, dist))
        if high > top[int(round(b / 3)) % len(AZ), max(j, 0)]: icon = (name, b, dist, high); break
    named.sort(reverse=True); keep = []
    if icon: keep.append((99, icon[0], round(icon[1], 1), round(icon[3], 1), round(icon[2] / 1000, 1)))
    for n in named:
        if len(keep) < 9 and all(min(abs(n[2] - m[2]), 360 - abs(n[2] - m[2])) > 5 for m in keep): keep.append(n)
    hut = min(huts, key=lambda q: km((q['lon'], q['lat']), (p['lon'], p['lat'])))
    town = min(towns2, key=lambda q: km((q['lon'], q['lat']), (p['lon'], p['lat'])))
    area = hut['type'].split(' · ')[0] if km((hut['lon'], hut['lat']), (p['lon'], p['lat'])) < 9 else ''
    face = p['face']
    if icon and icon[3] > 1.5: face = icon[1]
    i = int(round(face / 3)) % len(AZ)
    over = max(line[(i + s) % len(AZ)] for s in range(-4, 5))
    level = 1 if icon and icon[2] < 26000 else 2 if icon or 'National Park' in area else 3
    return {'n': p['name'], 'k': p['kind'], 'p': [round(p['lon'], 5), round(p['lat'], 5)], 'e': round(eye), 'g': round(ground_at), 'f': round(face), 's': round(float(over), 1),
            'a': area, 't': [town['name'], round(km((town['lon'], town['lat']), (p['lon'], p['lat'])))], 'l': level, 'v': [list(n[1:]) for n in keep]}


with ThreadPoolExecutor(12) as pool: views = list(pool.map(finish, picked))
views.sort(key=lambda v: (v['p'][1], v['p'][0]))
from collections import Counter
print(Counter(v['l'] for v in views), Counter(v['k'] for v in views))
os.makedirs(os.path.dirname(OUT), exist_ok=True)
json.dump(views, open(OUT, 'w', encoding='utf-8'), ensure_ascii=False, separators=(',', ':'))
print(os.path.getsize(OUT) // 1024, 'KB')
