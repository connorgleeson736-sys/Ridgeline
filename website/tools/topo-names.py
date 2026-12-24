"""NZ Topo's names, each where Topo50 prints it: data/topo-names.json, from the places read off
the printed map by tools/topo-print (names.out, heights.out and rng.out in the folder given).

A list of [lon, lat, name, class] or, where the print was read, [lon, lat, name, class, anchor, turn]:
the point is then the edge of the printed name nearest what it names, and `anchor` the side of our
(smaller) name that goes there, so it keeps to the printed spot at every zoom.
A range's name is printed over it in spaced capitals: a row for each word, turned, with its spacing (in ems) last.
Classes: 0 other, 1 hills, 2 ranges, 3 water, 4 buildings, 5 places, 6 towns, 7 heights, 8 trigs, 9 gates
(gates.pkl: `name` is its mark, `turn` its way across the road)."""
import json, math, os, pickle, re, sys, collections
W = 256 * 2 ** 15
HERE = os.path.dirname(os.path.abspath(__file__))
HILL = {'Mountain', 'Volcano', 'Peak', 'Hill', 'Knoll', 'Saddle', 'Pass', 'Spur', 'Ridge'}
lon = lambda x: round(x / W * 360 - 180, 5)
lat = lambda y: round(math.degrees(math.atan(math.sinh(math.pi * (1 - 2 * y / W)))), 5)

def spot(x, y, b, turned):
    """The printed box's side nearest (x, y), and where it is."""
    t = math.radians(b['turn']) if turned else 0
    dx, dy = x - b['x'], y - b['y']
    u, v = dx * math.cos(t) + dy * math.sin(t), -dx * math.sin(t) + dy * math.cos(t)  # along and across the name
    w, h = b['w'] / 2, b['h'] / 2
    a = 'left' if u < -w else 'right' if u > w else ''
    o = 'top' if v < -h else 'bottom' if v > h else ''
    # Beside it: level with its middle, or against its top or bottom.
    if a and o and abs(v) < h * 1.6: o = ''
    p, q = {'left': -w, 'right': w, '': 0}[a], {'top': -h, 'bottom': h, '': 0}[o]
    return b['x'] + p * math.cos(t) - q * math.sin(t), b['y'] + p * math.sin(t) + q * math.cos(t), '-'.join(filter(None, (o, a))) or 'center'

def read(folder):
    rows = []
    for f in ('names.out', 'heights.out'):
        p = os.path.join(folder, f)
        if os.path.exists(p): rows += [json.loads(l) for l in open(p, encoding='utf-8') if l.endswith(']\n')]
    sure, rest = [], []
    for src, kind, name, x, y, blue, b in rows:
        k = 7 if src == 'h' else 8 if src == 't' else 4 if src == 'b' else 6 if kind in ('town', 'city') else 5 if src == 'p' else 3 if blue else 2 if kind == 'Range' else 1 if kind in HILL else 0
        name = re.sub(r'^Mount\b', 'Mt', name)
        need = .68 if len(name) <= 4 else .6 if len(name) <= 6 else .53
        if b and b['v'] >= need:
            turned = bool(b.get('turned')) and abs(b['turn']) > 5
            X, Y, a = spot(x, y, b, turned)
            sure.append((b['v'], X, Y, '\n'.join(b['lines']), k, a, round(b['turn']) if turned else 0, name, b['x'], b['y'], b['w'], b['h']))
        elif k == 8: pass
        elif k != 4 or kind in ('hut', 'bivouac', 'lodge', 'shelter'): rest.append((x, y, name, k))
    # One printed name is one of ours: what is read best has it, and others of that spot are dropped.
    sure.sort(key=lambda r: -r[0])
    out, near, named = [], collections.defaultdict(list), collections.defaultdict(list)
    for v, X, Y, text, k, a, turn, name, cx, cy, w, h in sure:
        c = (int(cx // 512), int(cy // 512))
        if any(abs(cx - p) < (w + q) * .3 and abs(cy - r) < (h + s) * .3 for i in (-1, 0, 1) for j in (-1, 0, 1) for p, r, q, s in near[(c[0] + i, c[1] + j)]): continue
        near[c].append((cx, cy, w, h)); named[name.lower()].append((cx, cy))
        out.append([lon(X), lat(Y), text, k, a, turn] if turn else [lon(X), lat(Y), text, k, a])
    read = len(out)
    for x, y, name, k in rest:
        if k != 7 and any(math.hypot(x - p, y - q) < 900 for p, q in named[name.lower()]): continue
        named[name.lower()].append((x, y))
        out.append([lon(x), lat(y), name, k])
    return ranges(folder, out), read

COMMON = {'RANGE', 'RANGES', 'HILLS', 'HILL', 'MOUNTAINS', 'MOUNTAIN', 'THE', 'PEAK', 'RIDGE', 'BLOCK', 'SPUR'}
def ranges(folder, out):
    p = os.path.join(folder, 'rng.out')
    if not os.path.exists(p): return out
    words, whole = [], set()
    for l in open(p, encoding='utf-8'):
        name, x, y, found = json.loads(l)
        need = [w for w, *_ in found if len(w) > 2 and w != 'THE']
        # A long range has its name on it more than once: each good copy of the words that are its own
        # leads one, with the nearest of the others of the same size and about the same slope.
        for w, best, *_ in found:
            if w in COMMON: continue
            for lead in best:
                if lead[0] < (.55 if len(w) > 4 else .65): continue
                kin = [(w, lead)]
                for o, others, *_ in found:
                    if o == w: continue
                    fit = [b for b in others if b[0] > (.5 if o in COMMON else .45) and abs(b[1] - lead[1]) < 4.5 and min(abs(b[3] - lead[3]), 180 - abs(b[3] - lead[3])) < 45 and math.hypot(b[4] - lead[4], b[5] - lead[5]) < 1500]
                    if fit: kin.append((o, min(fit, key=lambda b: math.hypot(b[4] - lead[4], b[5] - lead[5]))))
                if len([1 for o, _ in kin if o in need]) < len(need): continue  # part of a name would mislead
                whole.add(name)
                words += [(b[0], o, b, name) for o, b in kin]
    words.sort(key=lambda w: -w[0])
    spots, rows = [], []
    for v, w, b, name in words:
        if any(w == o and math.hypot(b[4] - p, b[5] - q) < 60 for o, p, q in spots): continue
        spots.append((w, b[4], b[5]))
        rows.append([lon(b[4]), lat(b[5]), w, 2, 'center', round(b[3]) or 1, b[2]])
    print(len(whole), 'ranges read,', len(rows), 'words')
    return [r for r in out if not (r[3] == 2 and r[2].replace('\n', ' ') in whole)] + rows

if __name__ == '__main__':
    out, n = read(sys.argv[1])
    p = os.path.join(sys.argv[1], 'gates.pkl')  # zoom-16 pixels
    if os.path.exists(p): out += [[lon(x / 2), lat(y / 2), 'nzt-gate-red' if b[2] else 'nzt-gate', 9, 'center', b[1] or 1] for (x, y), b in pickle.load(open(p, 'rb'))]
    out.sort(key=lambda r: (r[0], r[1]))
    with open(os.path.join(HERE, '..', 'data', 'topo-names.json'), 'w', encoding='utf-8') as f:
        f.write('[\n' + ',\n'.join(json.dumps(r, separators=(',', ':'), ensure_ascii=False) for r in out) + '\n]\n')
    print(len(out), 'names,', n, 'where the print has them')
