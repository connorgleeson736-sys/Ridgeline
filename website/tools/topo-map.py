#!/usr/bin/env python3
"""NZ Topo close in, as things to draw rather than a picture (src/js/map/topo-fine.js):

  data/topo-map.json      LINZ's own drawing of its topographic data (its "topographic-v2"
                          style), kept to what Topo50 shows, in Topo50's colours, with
                          lettering that stays one size
  data/topo-sprite/       LINZ's symbols for it
  data/topo-names.json    names of hills, valleys, ridges, craters, bays…: LINZ's map tiles
                          leave most of them out, so they come from the NZ Gazetteer

  LINZ_API_KEY=… python3 tools/topo-map.py

All LINZ, CC BY 4.0. Run again when LINZ's style or names change, and look at the map after."""
import csv, io, json, os, re, urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
DATA = os.path.join(HERE, '..', 'data')
BASE = 'https://basemaps.linz.govt.nz/v1'
read = lambda url: urllib.request.urlopen(url, timeout=60).read()
START = 14  # the map zoom it takes over from the Topo50 picture (style.js FINE_TOPO)

# Topo50's inks, read off LINZ's picture of it.
BLACK, WATER, WATER_FILL, ORANGE, HIGHWAY = '#232220', '#0a86c2', '#cfe7f5', '#f0931e', '#eb632a'
GROUND, BUSH, SCRUB, PINE, TOWN = '#eceeeb', '#c5d3ab', '#dbe6c6', '#cfdfae', '#babcb7'
HALO = 'rgba(244,246,241,.85)'

DROP = re.compile(r'^(Background|hillshade|Contours|Parcels|Building3D|Housenumber|Buildings-(Shadow|Outline)|Poi-Tank-Pt-Background|'
                  r'Place-(?!Label-(Suburb|Locality|Town|City-14))|Transport-Roads-9|Vegetation-Exotic-Random|Landuse-Boom|'
                  r'Height-Point|Poi-GeoBore|Fence-Posts|Landcover-Shingle-pattern-shade|.*-Shadow$|All-River-Names|Poi-Slipway)')

def at(stops):  # straight lines between zooms
    return ['interpolate', ['linear'], ['zoom'], *[v for s in stops for v in s]]

def layer(l):
    i, kind, out = l['id'], l['type'], json.loads(json.dumps(l))
    p, y = out.setdefault('paint', {}), out.setdefault('layout', {})
    out.pop('source', None); out.pop('metadata', None); y.pop('visibility', None)
    out['id'] = f'nzt-{i}'
    out['minzoom'] = max(START, l.get('minzoom', 0))
    if l.get('maxzoom', 24) <= 16 and i.startswith('Place-'): out.pop('maxzoom', None)
    if 'Residential' in i: out.pop('maxzoom', None)
    fill = {'Coastline2': GROUND, 'Vegetation-Native': BUSH, 'Vegetation-Exotic': PINE, 'Vegetation-Scrub': SCRUB, 'Vegetation-Scatteredscrub': SCRUB,
            'Landuse-Residential': TOWN, 'Buildings': '#45433f', 'Water-Lake': WATER_FILL, 'Water-Lagoon': WATER_FILL, 'Water-River-Poly': WATER_FILL,
            'Water-Canal-Poly': WATER_FILL, 'Landuse-Pond': WATER_FILL, 'Landcover-Swamp-Fill': '#dfecee', 'Landcover-Sand': '#f1efe2', 'Landcover-GolfCourse': SCRUB, 'Poi-SportsField': SCRUB}
    if i in fill:
        p['fill-color'] = fill[i]; p.pop('fill-opacity', None); p.pop('fill-outline-color', None)
    if i in ('Vegetation-Native', 'Vegetation-Exotic', 'Vegetation-Scrub'): p['fill-outline-color'] = '#a9c077'
    if 'fill-pattern' in p: p['fill-opacity'] = 0.75
    if kind == 'line' and 'line-pattern' not in p:
        w = None
        if i.startswith('Transport'):
            wide = 'Casing' in i or 'Bridge-VT' in i
            lanes = '1' if re.search(r'-1|UnMetalled$', i) and '2UnM' not in i else '2'
            base = {'1': 3.4, '2': 5}[lanes] + (1 if 'HWY' in i else 0)
            if 'HWY' in i and lanes == '2' and not re.search(r'-2HWY', i): base = 8
            if 'Track' not in i and 'Rail' not in i and 'Cable' not in i and 'Ski' not in i and 'Ferry' not in i and 'Bridge-Foot' not in i and 'Tunnel' not in i:
                extra = 2.4 if 'Casing' in i else 4.6 if wide else 0
                w = at([(z, round((base + extra * (0.8 if z < 15 else 1)) * k, 2)) for z, k in ((14, .75), (16, 1.25), (19, 2.6))])
                y['line-cap'] = 'butt' if 'Bridge' in i or 'line-dasharray' in p else 'round'; y['line-join'] = 'round'
                p['line-color'] = BLACK if wide else HIGHWAY if 'HWY' in i else '#ffffff' if re.search('White|UnMetalled', i) else ORANGE
            else:
                p['line-color'] = BLACK
                if 'Track' in i:
                    w = at([(14, 2.1), (16, 2.7), (19, 3.8)]); p['line-dasharray'] = [6, 2] if 'Vehicle' in i else [3.6, 2]
                    y['line-join'] = 'round'
            p.pop('line-blur', None); p.pop('line-opacity', None)
        elif re.match(r'(Waterway-(River|Canal|Drain|WaterRace|Rapid$)|Water-Polys|Coastline)', i):
            p['line-color'] = WATER; p.pop('line-opacity', None)
            if i != 'Waterway-Rapid': w = at([(14, 1.7), (16, 2.1), (19, 3)])
        elif 'Fence' not in i and 'Vegetation' not in i and 'Breakwater' not in i: p['line-color'] = BLACK
        if w: p['line-width'] = w
    if kind == 'symbol' and 'text-field' in y:
        water = re.search('Water|Lake|River|Canal|Reef|Spring|Swamp', i)
        place = i.startswith('Place-Label')
        y['text-font'] = ['Arimo Italic' if water or 'Elevation' in i else 'Open Sans Bold' if 'Town' in i or 'City' in i else 'Arimo']
        y['text-size'] = 11 if 'Road-Labels' in i else 16 if 'Town' in i or 'City' in i else 13.5
        p.update({'text-color': WATER if water else BLACK, 'text-halo-color': HALO, 'text-halo-width': 1.3, 'text-halo-blur': .5, 'text-opacity': 1})
        if 'Track-Labels' in i:
            # Along the track, as printed, without LINZ's walker symbol.
            for k in [k for k in y if k.startswith('icon')]: y.pop(k)
            y.update({'symbol-placement': 'line', 'symbol-spacing': 260, 'text-anchor': 'center', 'text-offset': [0, -.9], 'text-allow-overlap': False, 'text-max-angle': 55})
            for k in ('text-rotation-alignment', 'text-pitch-alignment', 'text-max-width'): y.pop(k, None)
            y['text-field'] = '{name}'
        if 'Names' in i and y.get('symbol-placement') == 'line': y.update({'symbol-spacing': 520, 'text-allow-overlap': False, 'text-ignore-placement': False})
        if i == 'Poi-Hut-Label': y.update({'icon-image': 'nzt:square_pnt_fill', 'text-size': 13, 'text-max-width': 8})
        if i == 'All-Road-Labels': out['filter'] = [*out['filter'], ['!=', 'kind', 'track']]  # tracks have their own
        if 'Waterfall' in i: y['text-field'] = '{name}'
        if place: y.update({'text-letter-spacing': .04, 'text-max-width': 8})
    if 'icon-image' in y:
        v = y['icon-image']
        pre = lambda s: s if s.startswith('nzt:') or not s else f'nzt:{s}'
        y['icon-image'] = pre(v) if isinstance(v, str) else {**v, 'stops': [[z, pre(s)] for z, s in v['stops']]}
    for k in ('fill-pattern', 'line-pattern'):
        if k in p: p[k] = f'nzt:{p[k]}' if isinstance(p[k], str) else {**p[k], 'stops': [[z, f'nzt:{s}'] for z, s in p[k]['stops']]}
    return out

style = json.loads(read(f'{BASE}/styles/topographic-v2.json?api={os.environ["LINZ_API_KEY"]}'))
layers = [layer(l) for l in style['layers'] if not DROP.match(l['id']) and l.get('source-layer') and l.get('maxzoom', 24) > START
          or l['id'] in ('Landuse-Residential', 'Place-Label-Town', 'Place-Label-City-14', 'Place-Label-Locality')]
# What the shading and contours are drawn over (land), and under (all the rest).
under = {f'nzt-{i}' for i in ('Coastline2',)} | {l['id'] for l in layers if l['type'] == 'fill' and l.get('source-layer') == 'land'}
outline = {'nzt-Water-Polys-Outline'}  # over its water, as printed
over = [l for l in layers if l['id'] not in under | outline]
last = max(i for i, l in enumerate(over) if l['type'] == 'fill' and l['source-layer'] == 'water_polygons') + 1
layers = [l for l in layers if l['id'] in under] + over[:last] + [l for l in layers if l['id'] in outline] + over[last:]
heights = {'id': 'nzt-heights', 'type': 'symbol', 'source-layer': 'contours', 'minzoom': START, 'filter': ['==', 'kind', 'peak'],
           'layout': {'icon-image': 'nzt-dot', 'icon-allow-overlap': True, 'text-field': '{elevation}', 'text-font': ['Arimo Italic'], 'text-size': 13, 'text-variable-anchor': ['bottom-left', 'bottom-right', 'top-left', 'top-right'], 'text-radial-offset': .35, 'text-optional': True},
           'paint': {'text-color': BLACK, 'text-halo-color': HALO, 'text-halo-width': 1.3, 'text-halo-blur': .5}}
layers.append(heights)
# The sea, hiding the picture below; and the land fetched a zoom early, so it is there at the change.
sea = {'id': 'nzt-sea', 'type': 'background', 'minzoom': START, 'paint': {'background-color': WATER_FILL}}
ahead = {'id': 'nzt-ahead', 'type': 'fill', 'source-layer': 'boundaries', 'minzoom': START - 0.6, 'maxzoom': START, 'paint': {'fill-opacity': 0}}
layers = [ahead, sea, *layers]
names = lambda water: {'id': f'nzt-names{"-water" if water else ""}', 'type': 'symbol', 'source': 'topo-names', 'minzoom': START, 'filter': ['==', ['get', 'w'], 1 if water else 0],
    'layout': {'text-field': ['get', 'n'], 'text-font': ['Arimo Italic'], 'text-size': ['match', ['get', 'r'], 2, 17, 1, 15, 14], 'symbol-sort-key': ['-', 0, ['get', 'r']], 'text-max-width': 7, 'text-padding': 6,
               'text-variable-anchor': ['top', 'bottom', 'left', 'right'], 'text-radial-offset': .55, 'text-letter-spacing': ['match', ['get', 'r'], 2, .18, 0]},
    'paint': {'text-color': WATER if water else BLACK, 'text-halo-color': HALO, 'text-halo-width': 1.3, 'text-halo-blur': .5}}
layers += [names(False), names(True)]
with open(os.path.join(DATA, 'topo-map.json'), 'w') as f:
    json.dump({'under': len(under) + 2, 'layers': layers}, f, separators=(',', ':'), ensure_ascii=False)

os.makedirs(os.path.join(DATA, 'topo-sprite'), exist_ok=True)
for f in ('topographic.json', 'topographic.png', 'topographic@2x.json', 'topographic@2x.png'):
    with open(os.path.join(DATA, 'topo-sprite', f), 'wb') as h: h.write(read(f'{BASE}/sprites/{f}'))

# Names the tiles do carry (towns, streams, rivers, lakes, huts, roads) are left to them.
LAND = 'Hill Mountain Peak Volcano Pass Saddle Crater Valley Gorge Canyon Basin Flat Ridge Range Spur Cliff Bluff Rock Plateau Plain Terrace Knoll Cave Clearing Gully Slip Point Cape Island Peninsula Beach Head Spit Isthmus Area Stack Moraine Cirque Fan Place Landing Track'.split()
WET = ['Glacier', 'Ice Feature', 'Snowfield', 'Neve', 'Waterfall', 'Bay', 'Sound', 'Inlet', 'Harbour', 'Estuary', 'Channel', 'Rapid', 'Spring', 'Swamp', 'Wetland', 'Bend', 'Reach', 'Fiord', 'Strait', 'Passage', 'Cove', 'Arm']
out, seen = [], set()
for r in csv.DictReader(io.StringIO(read('https://gazetteer.linz.govt.nz/gaz.csv').decode('utf-8-sig'))):
    t = r['feat_type']
    if t not in LAND and t not in WET or r['status'] in ('Unofficial Discontinued', 'Unofficial Replaced'): continue
    try: lat, lon = float(r['crd_latitude']), float(r['crd_longitude'])
    except ValueError: continue
    if not (165 <= lon <= 180 and -48.5 <= lat <= -33): continue
    name = re.sub(r'^Mount\b', 'Mt', r['name'].strip())
    key = (name.lower(), round(lat, 2), round(lon, 2))
    if key in seen: continue
    seen.add(key)
    out.append([round(lon, 5), round(lat, 5), name, 2 if t == 'Range' else 1 if t in ('Mountain', 'Volcano', 'Peak', 'Pass', 'Saddle', 'Glacier', 'Bay') else 0, int(t in WET)])
with open(os.path.join(DATA, 'topo-names.json'), 'w') as f: json.dump(out, f, separators=(',', ':'), ensure_ascii=False)
print(len(layers), 'layers,', len(under), 'under the contours;', len(out), 'names')
