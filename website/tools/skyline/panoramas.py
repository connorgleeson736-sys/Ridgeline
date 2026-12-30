#!/usr/bin/env python3
"""Draws Wop Wops' views ahead: each a picture all the way round at full detail, so
the game loads a few images instead of hundreds of map tiles, and turning needs none.

    LINZ_API_KEY=... python3 tools/skyline/panoramas.py CACHE_DIR OUT_DIR COUNT [PART/PARTS]
    LINZ_API_KEY=... python3 tools/skyline/panoramas.py CACHE_DIR OUT_DIR only NAME...
    LINZ_API_KEY=... python3 tools/skyline/panoramas.py CACHE_DIR OUT_DIR again [PART/PARTS]
    python3 tools/skyline/panoramas.py CACHE_DIR OUT_DIR mark [DAY]

The first draws COUNT views, of each kind a day needs (or a share of them, to run a few side by
side); more later adds to them. The second draws the ones named; the
third, those only drawn at the first, smaller size. The last notes in data/skyline.json
which are drawn ("d": 2, this size; 1, the first ones, half of it): the game uses only those; with
a DAY, OUT_DIR's are that day's round ("o"). Then set the days (schedule.mjs) and upload OUT_DIR (tools/upload-r2.mjs) as sky/v2, before the
website is published: it reads them from the tiles host. OUT_DIR gets <id>/0.webp (small), 1.webp (medium) and <column>-<row>.webp
(full, in 1024-pixel squares). Finished views are skipped. The ground is LINZ's elevation, the
photographs the website's own (aerial.mjs); run a build first. Needs numpy, Pillow, gcc, Playwright.
"""
import ctypes, glob, io, json, math, os, random, subprocess, sys, time
from concurrent.futures import ThreadPoolExecutor
import urllib.request
import numpy as np
from PIL import Image

HERE = os.path.dirname(os.path.abspath(__file__))
CACHE, OUT = sys.argv[1], sys.argv[2]
KEY = os.environ['LINZ_API_KEY']
# As play/skyline-pano.js has it: 20,480 pixels round (57 a degree, as sharp as a phone's
# screen), from 62 degrees down to 46 up.
W, H, BOTTOM, TOP, TILE = 20480, 6144, -62.0, 46.0, 1024
PER = W / (2 * math.pi)  # pixels a radian
RINGS = [(17, 170), (16, 520), (15, 1400), (14, 4600), (13, 14500), (12, 42000), (11, 88000)]
LOW, HIGH = 11, 19
for sub in ('dem', 'photo'): os.makedirs(os.path.join(CACHE, sub), exist_ok=True)

so = os.path.join(CACHE, f'pano-{os.getpid()}.so')
subprocess.run(['gcc', '-O3', '-march=native', '-ffast-math', '-fopenmp', '-shared', '-fPIC', '-o', so, os.path.join(HERE, 'pano.c'), '-lm'], check=True)
lib = ctypes.CDLL(so); os.remove(so)
class Dem(ctypes.Structure): _fields_ = [('h', ctypes.c_void_p), ('w', ctypes.c_int), ('height', ctypes.c_int), ('x0', ctypes.c_double), ('y0', ctypes.c_double), ('scale', ctypes.c_double), ('reach', ctypes.c_double)]
D, I, L, P, F = ctypes.c_double, ctypes.c_int, ctypes.c_int64, ctypes.c_void_p, ctypes.c_float
lib.needs.restype = L
lib.needs.argtypes = [P, I, D, D, D, D, I, P, I, F, D, I, I, P, L]
lib.render.argtypes = [P, I, D, D, D, D, I, I, P, F, D, I, I, P, P, I, F, F, P, P]
pool = ThreadPoolExecutor(32)


def height_tile(t):
    z, x, y = t
    path = os.path.join(CACHE, 'dem', f'{z}-{x}-{y}.png')
    if not os.path.exists(path):
        url = f'https://basemaps.linz.govt.nz/v1/tiles/elevation/WebMercatorQuad/{z}/{x}/{y}.png?pipeline=terrain-rgb&api={KEY}'
        for go in range(6):
            try:
                with urllib.request.urlopen(url, timeout=30) as r: data = r.read()
                break
            except urllib.error.HTTPError as e:
                if e.code in (204, 404): data = b''; break
                if go == 5: raise
            except OSError:
                if go == 5: raise
            time.sleep(0.4 * 2 ** go)
        with open(f'{path}.{os.getpid()}', 'wb') as f: f.write(data)
        os.rename(f'{path}.{os.getpid()}', path)
    data = open(path, 'rb').read()
    if not data: return np.zeros((256, 256), np.float32)
    a = np.asarray(Image.open(io.BytesIO(data)).convert('RGB'), np.float32)
    h = -10000 + (a[..., 0] * 65536 + a[..., 1] * 256 + a[..., 2]) * 0.1
    return np.where(h < -100, 0, h).astype(np.float32)


def ground(cx, cy, mpu):
    """The ground round a point: finer near, coarser far."""
    out = []
    for z, reach in RINGS:
        n = 2 ** z; r = reach * 1.02 / mpu * n
        x0, x1, y0, y1 = int(cx * n - r), int(cx * n + r), int(cy * n - r), int(cy * n + r)
        spots = [(z, x, y) for y in range(y0, y1 + 1) for x in range(x0, x1 + 1)]
        a = np.zeros(((y1 - y0 + 1) * 256, (x1 - x0 + 1) * 256), np.float32)
        for (_, x, y), h in zip(spots, pool.map(height_tile, spots)): a[(y - y0) * 256:(y - y0 + 1) * 256, (x - x0) * 256:(x - x0 + 1) * 256] = h
        out.append((a, x0 / n, y0 / n, n * 256.0, reach))
    dems = (Dem * len(out))(*[Dem(a.ctypes.data, a.shape[1], a.shape[0], x, y, s, reach) for a, x, y, s, reach in out])
    return out, dems


def photo_tile(t):
    try: return np.asarray(Image.open(os.path.join(CACHE, 'photo', f'{t[0]}-{t[1]}-{t[2]}.webp')).convert('RGB').resize((256, 256)), np.uint8)
    except Exception: return None


aerial = subprocess.Popen(['node', os.path.join(HERE, 'aerial.mjs'), os.path.join(CACHE, 'photo')], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)


def draw(v):
    t0 = time.time()
    lon, lat = v['p']; cx = (lon + 180) / 360; cy = (1 - math.asinh(math.tan(math.radians(lat))) / math.pi) / 2
    mpu = 40075016.686 * math.cos(math.radians(lat)); far = RINGS[-1][1]
    keep, dems = ground(cx, cy, mpu); t1 = time.time()
    # Edges of the rows and of the half rows, from the bottom.
    tans = np.tan(np.radians(np.linspace(BOTTOM, TOP, H * 2 + 1))).astype(np.float32)
    whole = np.ascontiguousarray(tans[::2]).copy()  # kept while C reads it
    raw = np.zeros(40_000_000, np.int64)
    n = lib.needs(dems, len(keep), cx, cy, mpu, v['e'], W // 2, whole.ctypes.data, H + 1, far, PER, LOW, HIGH, raw.ctypes.data, raw.size)
    keys = np.unique(raw[:n]); spots = [(int(k >> 48), int(k >> 24 & 0xffffff), int(k & 0xffffff)) for k in keys]
    aerial.stdin.write(''.join(f'{z}/{x}/{y}\n' for z, x, y in spots) + 'go\n'); aerial.stdin.flush()
    said = aerial.stdout.readline().split(); t2 = time.time()
    if not said or said[0] != 'done': raise RuntimeError('aerial.mjs stopped')
    got = list(pool.map(photo_tile, spots)); good = [i for i, g in enumerate(got) if g is not None]
    px = np.stack([got[i] for i in good]); keys = keys[good].copy(); del got
    out = np.zeros((H, W, 3), np.uint8); miss = L(0)
    lib.render(dems, len(keep), cx, cy, mpu, v['e'], W, H, tans.ctypes.data, far, PER, LOW, HIGH, keys.ctypes.data, px.ctypes.data, len(keys), BOTTOM, TOP, out.ctypes.data, ctypes.byref(miss)); t3 = time.time()
    folder = os.path.join(OUT, v['id']); part = folder + '.part'; os.makedirs(part, exist_ok=True)
    im = Image.fromarray(out)
    im.resize((1024, 307), Image.LANCZOS).save(f'{part}/0.webp', quality=70, method=5)
    im.resize((4096, 1229), Image.LANCZOS).save(f'{part}/1.webp', quality=80, method=4)
    list(pool.map(lambda t: im.crop((t[0] * TILE, t[1] * TILE, (t[0] + 1) * TILE, (t[1] + 1) * TILE)).save(f'{part}/{t[0]}-{t[1]}.webp', quality=86, method=4), [(x, y) for x in range(W // TILE) for y in range(H // TILE)]))
    os.rename(part, folder)
    size = sum(os.path.getsize(os.path.join(folder, f)) for f in os.listdir(folder)) // 1024
    print(f"{v['id']} {v['n']}: {len(spots)} photos ({said[1]} new, {said[2]} failed), {miss.value} missing; ground {t1 - t0:.0f}s, photos {t2 - t1:.0f}s, drawing {t3 - t2:.0f}s, saving {time.time() - t3:.0f}s; {size} KB", flush=True)


def name(p):
    """A view's folder, from where it is, as play/skyline-pano.js has it."""
    return f'{math.floor(p[0] * 1e4 + 0.5)}-{math.floor(-p[1] * 1e4 + 0.5)}'


def whole(views):
    """The views with LINZ's photographs all about them: not beside one of its gaps, which the
    website fills from Esri (the last build's gap index)."""
    with open(glob.glob(os.path.join(HERE, '../../dist/data/*/gaps-index.json'))[0]) as f: gaps = json.load(f)
    n = 2 ** gaps['z']; keys = set(gaps['keys'])
    def clear(p):
        x = int((p[0] + 180) / 360 * n); y = int((1 - math.asinh(math.tan(math.radians(p[1]))) / math.pi) / 2 * n)
        return not any(f'{x + i}/{y + j}' in keys for i in range(-2, 3) for j in range(-2, 3))
    return [v for v in views if clear(v['p'])]


def order(views):
    """The views as a day takes them: two known, one other from the north, two from the south."""
    north = lambda p: p[1] > -40.4 or (p[0] > 174.56 and p[1] > -41.65)
    mixed = sorted(whole(views), key=lambda v: name(v['p'])); random.Random(5).shuffle(mixed)
    known = [v for v in mixed if v['l'] < 3]; wild = [v for v in mixed if v['l'] == 3]
    queues = [known, [v for v in wild if north(v['p'])], [v for v in wild if not north(v['p'])]]
    out = []
    while any(queues):
        for q, n in zip(queues, (2, 1, 2)): out += q[:n]; del q[:n]
    return out


if __name__ == '__main__':
    path = os.path.join(HERE, '../../data/skyline.json'); views = json.load(open(path, encoding='utf-8'))
    if sys.argv[3] == 'mark':
        good = {name(v['p']) for v in whole(views)}
        for v in views:
            if v.get('d') == 2: v.pop('d')
            if name(v['p']) in good and os.path.exists(os.path.join(OUT, name(v['p']))):
                v['d'] = 2
                if len(sys.argv) > 4: v['o'] = int(sys.argv[4])
        with open(path, 'w', encoding='utf-8') as f: json.dump(views, f, ensure_ascii=False, separators=(',', ':'))
        if len(sys.argv) > 4 and sum(v.get('o') == int(sys.argv[4]) for v in views) != 5: print('A day needs exactly five: it is not set until it has them')
        print(sum('d' in v for v in views), 'drawn')
    else:
        named = sys.argv[3] == 'only'
        chosen = [v for v in whole(views) if v['n'] in sys.argv[4:]] if named else [v for v in order(views) if v.get('d') == 1] if sys.argv[3] == 'again' else order(views)[:int(sys.argv[3])]
        part, parts = map(int, (sys.argv[4] if len(sys.argv) > 4 and not named else '0/1').split('/'))
        for v in chosen[part::parts]:
            v['id'] = name(v['p'])
            if not os.path.exists(os.path.join(OUT, v['id'])): draw(v)
    aerial.stdin.close()
