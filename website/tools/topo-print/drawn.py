"""What Topo50 draws by hand, to data/topo-drawn/ (see README): run in the folder with the readers' results.

strokes.pkl: {zoom-14 tile: its reefs' lines, in pixels at zoom 16} (reefs.py)
outcrops.pkl: [((x, y), (match, shape, dx, dy))] (outcrops.py)"""
import collections, json, os, pickle, sys
from forms import FORMS

out = sys.argv[1]
os.makedirs(out, exist_ok=True)
for f in os.listdir(out):
    if f.endswith('.json'): os.remove(os.path.join(out, f))
squares = collections.defaultdict(dict)
half = lambda u, v, x, y: (round((u - x * 16384) * 2), round((v - y * 16384) * 2))
for (x, y), lines in pickle.load(open('strokes.pkl', 'rb')).items():
    x, y = x // 16, y // 16
    for l in lines or []:
        p = [half(u, v, x, y) for u, v in l]
        row = list(p[0])
        for a, b in zip(p, p[1:]):
            if a != b: row += [b[0] - a[0], b[1] - a[1]]
        if len(row) > 2: squares[(x, y)].setdefault('r', []).append(row)
shapes = list(FORMS)
for (u, v), (match, shape, _, _) in pickle.load(open('outcrops.pkl', 'rb')):
    x, y = int(u // 16384), int(v // 16384)
    # Nothing like one there: the plainest.
    squares[(x, y)].setdefault('o', []).append([*half(u, v, x, y), shapes.index(shape if match > 0.45 else 'one')])
put = lambda name, what: open(os.path.join(out, f'{name}.json'), 'w').write(json.dumps(what, separators=(',', ':')))
put('index', sorted(f'{x}-{y}' for x, y in squares))
for (x, y), what in squares.items(): put(f'{x}-{y}', what)
size = [os.path.getsize(os.path.join(out, f)) for f in os.listdir(out)]
print(len(squares), 'squares', sum(size) // 1024, 'KB, the largest', max(size) // 1024)
