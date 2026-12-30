"""The apps' search/printed-names.txt: the hut and track names NZ Topo's picture prints, and what a tap on
each opens. Run from a work folder: gather.py and names.py (huts), tracks.py, `words.py tracks.json words.out`,
then `taps.py <names.out> <words.out>`. Needs LINZ_API_KEY, opencv-python-headless, mapbox_vector_tile, Pillow
and the Liberation Sans fonts. A row: the name's middle, width, height and slope (zoom-15 pixels, degrees
clockwise), then the hut, or the point of the track nearest the word, and the hut's name."""
import json, os, sys
from pick import boxes, pick
OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), '../../../native-wgpu/android/app/src/main/assets/search/printed-names.txt')
rows = []
for l in open(sys.argv[1], encoding='utf-8'):
    src, kind, name, x, y, _, b = json.loads(l)
    if src != 'b' or kind not in ('hut', 'bivouac') or not b or b['v'] < (.6 if len(name) <= 6 else .53): continue
    rows.append((b['x'], b['y'], b['w'], b['h'], b['turn'], x, y, name.strip()))
huts = len(rows)
words = [json.loads(l) for l in open(sys.argv[2], encoding='utf-8') if l.endswith(']\n')]
for r in pick(words, boxes(sys.argv[1])): rows.append((r[3], r[4], r[5], r[6], r[7], r[8], r[9]))
rows.sort(key=lambda r: (r[1] // 2048, r[0]))
with open(OUT, 'w', encoding='utf-8') as f:
    for r in rows: f.write('\t'.join(str(round(v)) if not isinstance(v, str) else v for v in r) + '\n')
print(huts, 'huts,', len(rows) - huts, 'track words,', os.path.getsize(OUT) // 1024, 'kB')
