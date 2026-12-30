#!/usr/bin/env python3
"""Adds the mountains everyone knows to each view of data/skyline.json that has them in plain
sight, in place of any lesser name beside them ("Te Heuheu" for Ruapehu).

    LINZ_API_KEY=... python3 tools/skyline/landmarks.py CACHE_DIR

Run after views.py. Running it again changes nothing. Needs numpy and Pillow.
"""
import ast, io, json, math, os, re, sys, time, urllib.request
from concurrent.futures import ThreadPoolExecutor
import numpy as np
from PIL import Image

HERE = os.path.dirname(os.path.abspath(__file__)); CACHE = sys.argv[1]; KEY = os.environ['LINZ_API_KEY']
ICONS = ast.literal_eval(re.search(r'^ICONS = (\{.*?\})', open(os.path.join(HERE, 'views.py'), encoding='utf-8').read(), re.S | re.M).group(1))
NEAR, FAR, BESIDE, MOST, Z = 1200, 50_000, 6.0, 9, 12
os.makedirs(CACHE, exist_ok=True); tiles = {}


def tile(x, y):
    if (x, y) in tiles: return tiles[x, y]
    path = os.path.join(CACHE, f'{Z}-{x}-{y}.png')
    if not os.path.exists(path):
        for go in range(6):
            try:
                with urllib.request.urlopen(f'https://basemaps.linz.govt.nz/v1/tiles/elevation/WebMercatorQuad/{Z}/{x}/{y}.png?pipeline=terrain-rgb&api={KEY}', timeout=30) as r: data = r.read()
                break
            except urllib.error.HTTPError as e:
                if e.code in (204, 404): data = b''; break
                if go == 5: raise
            except OSError:
                if go == 5: raise
            time.sleep(0.4 * 2 ** go)
        with open(f'{path}.{os.getpid()}.{id(data)}', 'wb') as f: f.write(data)
        os.replace(f.name, path)
    data = open(path, 'rb').read()
    if data:
        a = np.asarray(Image.open(io.BytesIO(data)).convert('RGB'), np.float32); h = -10000 + (a[..., 0] * 65536 + a[..., 1] * 256 + a[..., 2]) * 0.1
        tiles[x, y] = np.where(h < -100, 0, h)
    else: tiles[x, y] = np.zeros((256, 256), np.float32)
    return tiles[x, y]


def heights(lon, lat):
    n = 2 ** Z * 256; x = ((lon + 180) / 360 * n).astype(int); y = ((1 - np.arcsinh(np.tan(np.radians(lat))) / math.pi) / 2 * n).astype(int)
    return np.array([tile(int(a) // 256, int(b) // 256)[int(b) % 256, int(a) % 256] for a, b in zip(x, y)])


def summit(q):
    """The highest ground within 600 m of a mountain's point, and where it is."""
    g = np.arange(-600, 601, 40); dx, dy = (m.ravel() for m in np.meshgrid(g, g))
    lon, lat = q[0] + dx / (111320 * math.cos(math.radians(q[1]))), q[1] + dy / 111320
    h = heights(lon, lat); i = int(h.argmax()); return lon[i], lat[i], float(h[i])


def sight(v, top):
    """Bearing, degrees up and km to a summit, or None when it is out of range or hidden."""
    (lon, lat), (a, b, high) = v['p'], top; k = math.cos(math.radians(lat)) * 111320
    dx, dy = (a - lon) * k, (b - lat) * 111320; d = math.hypot(dx, dy)
    if not NEAR < d < FAR: return None
    # The way there, short of the mountain's own top; the earth's curve less the air's bend.
    s = np.arange(120, d - min(700, d * 0.25), 40); drop = lambda m: m * m * 0.87 / (2 * 6371000)
    way = np.degrees(np.arctan2(heights(lon + s / d * (a - lon), lat + s / d * (b - lat)) - drop(s) - v['e'], s))
    up = math.degrees(math.atan2(high - drop(d) - v['e'], d))
    return None if way.max() > up else (round(math.degrees(math.atan2(dx, dy)) % 360, 1), round(up, 1), round(d / 1000, 1))


path = os.path.join(HERE, '../../data/skyline.json'); views = json.load(open(path, encoding='utf-8'))
tops = {n: summit(q) for n, q in ICONS.items()}
apart = lambda a, b: abs((a - b + 180) % 360 - 180)


def name(v):
    # What views.py found stays: a broad mountain shows though its near side hides its very top.
    had = {p[0]: p for p in v['v'] if p[0] in ICONS}
    seen = sorted((had.get(n) or [n, *s] for n, t in tops.items() if n in had or (s := sight(v, t))), key=lambda p: p[3] / 10 - p[2])
    rest = [p for p in v['v'] if p[0] not in ICONS and all(apart(p[1], q[1]) > BESIDE for q in seen)]
    return (seen + rest)[:MOST]


with ThreadPoolExecutor(12) as pool: found = list(pool.map(name, views))
changed = 0
for v, new in zip(views, found):
    old = {p[0] for p in v['v'] if p[0] in ICONS}; now = {p[0] for p in new if p[0] in ICONS}
    if old != now: changed += 1; print(v['n'], '-', ', '.join(sorted(old)) or 'none', '→', ', '.join(sorted(now)) or 'none')
    v['v'] = new
with open(path, 'w', encoding='utf-8') as f: json.dump(views, f, ensure_ascii=False, separators=(',', ':'))
print(changed, 'views changed')
