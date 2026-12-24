#!/usr/bin/env python3
"""Where LINZ's national 1 m LiDAR DEM has heights, for NZ Topo's fine contours
(src/js/workers/topo-fine.js): one bit per zoom-17 map tile (about 230 m), set where
all of the tile's land is surveyed. Land is where LINZ's older 8 m DEM has heights, so
the sea off a surveyed coast does not count against it.

  python3 -m venv v && v/bin/pip install rasterio pyproj numpy
  v/bin/python tools/lidar-cover.py        # writes data/lidar-cover.bin.gz

Reads small overviews of LINZ's public files (nz-elevation, CC BY 4.0). Run again when
LINZ adds surveys. Format, gzipped: four little-endian uint32 (first x, first y, columns,
rows at zoom 17), then the bits, row by row, each row padded to a byte (high bit first)."""
import concurrent.futures as futures, gzip, json, math, os, re, struct, urllib.request
import numpy as np, rasterio
from pyproj import Transformer

os.environ.update(GDAL_DISABLE_READDIR_ON_OPEN='EMPTY_DIR', GDAL_HTTP_MAX_RETRY='4', GDAL_HTTP_RETRY_DELAY='1')
HOST = 'https://nz-elevation.s3.ap-southeast-2.amazonaws.com/'
FINE, OLD = 'new-zealand/new-zealand/dem_1m/2193/', 'new-zealand/new-zealand-contour/dem_8m/2193/'
Z, SUB = 17, 4
N = 2 ** Z
WEST, SOUTH, EAST, NORTH = 166.2, -47.6, 178.8, -34.0
fx = lambda lon: (lon + 180) / 360 * N
fy = lambda lat: (1 - math.asinh(math.tan(math.radians(lat))) / math.pi) / 2 * N
X0, X1, Y0, Y1 = int(fx(WEST)), int(fx(EAST)) + 1, int(fy(NORTH)), int(fy(SOUTH)) + 1
to_grid = Transformer.from_crs(4326, 2193, always_xy=True)

def sheets(prefix):
    keys, token = [], ''
    while True:
        t = urllib.request.urlopen(f'{HOST}?list-type=2&prefix={prefix}' + (f'&continuation-token={urllib.request.quote(token)}' if token else ''), timeout=30).read().decode()
        keys += re.findall(r'<Key>([^<]*\.tiff)</Key>', t)
        m = re.search(r'<NextContinuationToken>([^<]*)<', t)
        if not m: return keys
        token = m[1]

def valid(key, step):
    """The sheet's bounds and whether each `step` metres of it has a height."""
    with rasterio.open(f'/vsicurl/{HOST}{key}') as d:
        w, h = round((d.bounds.right - d.bounds.left) / step), round((d.bounds.top - d.bounds.bottom) / step)
        return d.bounds, d.read(1, out_shape=(h, w)) != d.nodata

def samples(b):
    """Sub-samples of the zoom-17 cells over a sheet that fall inside it: cell and sheet position."""
    back = Transformer.from_crs(2193, 4326, always_xy=True)
    lon, lat = back.transform([b.left, b.right, b.left, b.right], [b.bottom, b.bottom, b.top, b.top])
    x0, x1, y0, y1 = int(fx(min(lon))) - 1, int(fx(max(lon))) + 2, int(fy(max(lat))) - 1, int(fy(min(lat))) + 2
    xs, ys = x0 + (np.arange((x1 - x0) * SUB) + .5) / SUB, y0 + (np.arange((y1 - y0) * SUB) + .5) / SUB
    gx, gy = np.meshgrid(xs, ys)
    e, n = to_grid.transform(gx / N * 360 - 180, np.degrees(np.arctan(np.sinh(math.pi * (1 - 2 * gy / N)))))
    inside = (e >= b.left) & (e < b.right) & (n > b.bottom) & (n <= b.top)
    return gx[inside].astype(int) - X0, gy[inside].astype(int) - Y0, (e[inside] - b.left) / (b.right - b.left), (b.top - n[inside]) / (b.top - b.bottom)

def sheet(name):
    out = []
    try:
        b, land = valid(OLD + name, 64)
    except rasterio.errors.RasterioIOError:
        return None
    try:
        _, fine = valid(FINE + name, 64) if name in have else (b, np.zeros((2, 2), bool))
    except rasterio.errors.RasterioIOError as e:
        raise SystemExit(f'{name}: {e}')
    cx, cy, u, v = samples(b)
    at = lambda a: a[np.minimum((v * a.shape[0]).astype(int), a.shape[0] - 1), np.minimum((u * a.shape[1]).astype(int), a.shape[1] - 1)]
    l, f = at(land), at(fine)
    return cx, cy, l & ~f, f

have = {k.split('/')[-1] for k in sheets(FINE)}
names = sorted({k.split('/')[-1] for k in sheets(OLD)} | have)
missing, seen = np.zeros((Y1 - Y0, X1 - X0), np.int32), np.zeros((Y1 - Y0, X1 - X0), np.int32)
with futures.ThreadPoolExecutor(32) as pool:
    for r in pool.map(sheet, names):
        if r is None: continue
        cx, cy, m, f = r
        ok = (cx >= 0) & (cy >= 0) & (cx < missing.shape[1]) & (cy < missing.shape[0])
        np.add.at(missing, (cy[ok], cx[ok]), m[ok]); np.add.at(seen, (cy[ok], cx[ok]), f[ok])
cover = (missing == 0) & (seen > 0)
land = (missing > 0) | (seen > 0)
data = struct.pack('<4I', X0, Y0, cover.shape[1], cover.shape[0]) + np.packbits(cover, axis=1).tobytes()
out = os.path.join(os.path.dirname(__file__), '..', 'data', 'lidar-cover.bin.gz')
with open(out, 'wb') as fh: fh.write(gzip.compress(data, 9, mtime=0))
print(f'{len(names)} sheets, {cover.sum() / land.sum():.1%} of land cells surveyed, {os.path.getsize(out) / 1024:.0f} KB')
