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
GROUND, BUSH, SCRUB, PINE, TOWN = '#eceeeb', '#c9d8ac', '#dbe6c6', '#d9e5c0', '#babcb7'
# Its lettering: Helvetica for water, coast, tracks and roads; narrow for huts, hills and heights.
WIDE, WIDE_ITALIC, NARROW, NARROW_ITALIC, NARROW_BOLD = 'Arimo', 'Arimo Italic', 'Archivo Narrow', 'Archivo Narrow Italic', 'Archivo Narrow Bold'

DROP = re.compile(r'^(Background|hillshade|Contours|Parcels|Building3D|Housenumber|Buildings-(Shadow|Outline)|Poi-Tank-Pt-Background|'
                  r'Place-(?!Label-(Suburb|Locality|Town|City-14))|Transport-Roads-9|Vegetation-Exotic-Random-Dense(-Quarter)?$|Poi-Railway-Symbol|Landcover-Rock-Pt|Landcover-GolfCourse-Symbol|Landcover-Tree-Pt|Landuse-Mangrove-Symbol|Landuse-Boom|Landcover-Shingle-poly-quarter|Waterway-Waterfall-Pt|Poi-Tank-Pt|Landcover-Rock-Ln|'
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
            'Landuse-Residential': TOWN, 'Buildings': BLACK, 'Water-Lake': WATER_FILL, 'Water-Lagoon': WATER_FILL, 'Water-River-Poly': WATER_FILL,
            'Water-Canal-Poly': WATER_FILL, 'Landuse-Pond': WATER_FILL, 'Landcover-Ice': '#fafcfc', 'Landcover-Swamp-Fill': '#dfecee', 'Landcover-Sand': '#dcebf2', 'Landcover-GolfCourse': SCRUB, 'Poi-SportsField': SCRUB}
    if i in fill:
        p['fill-color'] = fill[i]; p.pop('fill-opacity', None); p.pop('fill-outline-color', None)
    if i in ('Vegetation-Native', 'Vegetation-Exotic', 'Vegetation-Scrub'): p['fill-outline-color'] = '#a9c077'
    own = {'Landcover-Scree-poly': 'scree', 'Landcover-Scree-poly-half': 'scree', 'Landcover-Shingle-poly': 'scree', 'Landuse-GravelPit-poly': 'scree', 'Landuse-GravelPit-poly-half': 'scree', 'Landcover-Moraine-poly': 'scree', 'Landcover-Moraine-poly-half': 'scree', 'Landcover-Moraine-Wall-pattern': 'scree', 'Landcover-Sand-land-pattern-half': 'sand', 'Vegetation-Exotic-Random-Dense-Half': 'pine'}
    if 'fill-pattern' in p: p['fill-opacity'] = 1 if i in own else 0.75
    if i == 'Vegetation-Exotic-Random-Dense-Half': out.pop('maxzoom', None)
    if i == 'Landcover-Shingle-poly': out['minzoom'] = START
    if kind == 'line' and 'line-pattern' not in p:
        w = None
        if i.startswith('Transport'):
            wide = 'Casing' in i or 'Bridge-VT' in i
            lanes = '1' if re.search(r'-1|UnMetalled$', i) and '2UnM' not in i else '2'
            base = {'1': 4.4, '2': 6.4}[lanes] + (.8 if 'HWY' in i else 0)
            if 'HWY' in i and lanes == '2' and not re.search(r'-2HWY', i): base = 9.5
            if 'Track' not in i and 'Rail' not in i and 'Cable' not in i and 'Ski' not in i and 'Ferry' not in i and 'Bridge-Foot' not in i and 'Tunnel' not in i:
                extra = 2.2 if 'Casing' in i else 5.2 if wide else 0
                w = at([(z, round(base * k + extra * (1 if z < 15 else 1.2), 2)) for z, k in ((14, .95), (16, 1.35), (19, 2.6))])
                y['line-cap'] = 'butt' if 'Bridge' in i or 'line-dasharray' in p else 'round'; y['line-join'] = 'round'
                p['line-color'] = BLACK if wide else HIGHWAY if 'HWY' in i else '#ffffff' if re.search('White|UnMetalled', i) else ORANGE
            else:
                p['line-color'] = BLACK
                if 'Track' in i:
                    w = at([(14, 2.3), (16, 2.8), (19, 3.8)]); p['line-dasharray'] = [5.5, 1.7] if 'Vehicle' in i else [3, 1.5]
                    y['line-join'] = 'round'
            if 'Rail' in i: w = at([(14, 1.8 if 'Siding' in i else 3.2), (19, 5)])
            p.pop('line-blur', None); p.pop('line-opacity', None)
        elif re.match(r'(Waterway-(River|Canal|Drain|WaterRace|Rapid$)|Water-Polys|Coastline)', i):
            p['line-color'] = WATER; p.pop('line-opacity', None)
            if i != 'Waterway-Rapid': w = at([(14, 2), (16, 2.3), (19, 3)])
        elif 'Vegetation' not in i and 'Breakwater' not in i: p['line-color'] = BLACK
        if i == 'Fence-Ln' or 'Powerline' in i or 'Telephone' in i: w = .9; p.pop('line-blur', None)
        if w: p['line-width'] = w
    if kind == 'symbol' and 'text-field' in y:
        water = re.search('Water|Lake|River|Canal|Reef|Spring|Swamp', i)
        place = i.startswith('Place-Label')
        town = 'Town' in i or 'City' in i
        height = 'Elevation' in i or 'Trig' in i
        y['text-font'] = [WIDE_ITALIC if water else NARROW_ITALIC if height else NARROW_BOLD if town else WIDE if re.search('Road|Track', i) else NARROW]
        y['text-size'] = 26 if town else 20 if place else 12.5 if 'Road-Labels' in i else 14.5 if 'Track' in i else 16
        p.update({'text-color': WATER if water else BLACK, 'text-opacity': 1})
        for k in [k for k in p if k.startswith('text-halo')]: p.pop(k)
        if town: p.update({'text-halo-color': GROUND, 'text-halo-width': 1.6}); y.update({'text-anchor': 'bottom-left', 'text-offset': [.6, -.5]})
        elif place or i == 'All-Road-Labels': p.update({'text-halo-color': 'rgba(236,238,235,.8)', 'text-halo-width': 1.1})  # they cross black buildings
        if 'Highway' in i: p['text-color'] = '#ffffff'; y['text-size'] = 13
        if 'Track-Labels' in i:
            # Along the track, as printed, without LINZ's walker symbol.
            for k in [k for k in y if k.startswith('icon')]: y.pop(k)
            y.update({'symbol-placement': 'line', 'symbol-spacing': 260, 'text-anchor': 'center', 'text-offset': [0, -.9], 'text-allow-overlap': False, 'text-max-angle': 35})
            for k in ('text-rotation-alignment', 'text-pitch-alignment', 'text-max-width'): y.pop(k, None)
            y['text-field'] = '{name}'
        if 'Names' in i and y.get('symbol-placement') == 'line': y.update({'symbol-spacing': 520, 'text-max-angle': 25, 'text-allow-overlap': False, 'text-ignore-placement': False})
        if i == 'Poi-Hut-Label': y.update({'icon-image': 'nzt:square_pnt_fill', 'text-size': 16, 'text-max-width': 12})
        if i == 'All-Road-Labels':
            out['filter'] = [*out['filter'], ['!=', 'kind', 'track'], ['!=', 'kind', 'rail']]
            for k in [k for k in y if k.startswith('icon')]: y.pop(k)
            y.update({'text-offset': [0, -1.05], 'symbol-spacing': 500, 'text-padding': 14, 'text-letter-spacing': .05})
        if 'Waterfall' in i: y['text-field'] = '{name}'
        if 'Trig' in i and 'icon-image' in y: p['icon-opacity'] = 1; y['icon-size'] = 1
        if place: y.update({'text-letter-spacing': .02, 'text-max-width': 12})
    if 'icon-image' in y:
        v = y['icon-image']
        pre = lambda s: s if s.startswith('nzt:') or not s else f'nzt:{s}'
        y['icon-image'] = pre(v) if isinstance(v, str) else {**v, 'stops': [[z, pre(s)] for z, s in v['stops']]}
    for k in ('fill-pattern', 'line-pattern'):
        if k in p and i in own: p[k] = f'nzt-{own[i]}'
        elif k in p: p[k] = f'nzt:{p[k]}' if isinstance(p[k], str) else {**p[k], 'stops': [[z, f'nzt:{s}'] for z, s in p[k]['stops']]}
    return out

style = json.loads(read(f'{BASE}/styles/topographic-v2.json?api={os.environ["LINZ_API_KEY"]}'))
layers = [layer(l) for l in style['layers'] if not DROP.match(l['id']) and l.get('source-layer') and l.get('maxzoom', 24) > START
          or l['id'] in ('Landuse-Residential', 'Place-Label-Town', 'Place-Label-City-14', 'Place-Label-Locality')]
# What the shading and contours are drawn over (land), and under (all the rest).
under = {f'nzt-{i}' for i in ('Coastline2',)} | {l['id'] for l in layers if l['type'] == 'fill' and l.get('source-layer') == 'land'}
outline = {'nzt-Water-Polys-Outline'}  # over its water, as printed
OUTLINE = next(l for l in layers if l['id'] in outline)
over = [l for l in layers if l['id'] not in under | outline]
# Houses under a town's grey, as printed (only buildings outside it show); a bridge is black either side of its road.
town = next(l for l in layers if l['id'] == 'nzt-Landuse-Residential')
buildings = next(l for l in layers if l['id'] == 'nzt-Buildings')
for l in (town, buildings): layers.remove(l)
first = [l for l in layers if l['id'] in under and l['id'] != town['id']]
under |= {buildings['id'], town['id']}
over = [l for l in over if l['id'] not in under]
bridge = next(l for l in over if l['id'] == 'nzt-Transport-Bridge-VT'); over.remove(bridge)
over.insert(next(i for i, l in enumerate(over) if l['id'].startswith('nzt-Transport-1Casing')), bridge)
last = max(i for i, l in enumerate(over) if l['type'] == 'fill' and l['source-layer'] == 'water_polygons') + 1
layers = first + [buildings, town] + over[:last] + [OUTLINE] + over[last:]
dot = lambda i, layer, filt, radius, colour, stroke=0: {'id': f'nzt-{i}', 'type': 'circle', 'source-layer': layer, 'minzoom': START, 'filter': filt,
    'paint': {'circle-radius': at([(14, radius), (18, radius * 1.6)]), 'circle-color': colour, 'circle-stroke-width': stroke, 'circle-stroke-color': BLACK}}
USES = {'camp': 'Camp', 'fire lookout': 'Fire lookout', 'hospital': 'Hosp', 'school': 'Sch', 'substation': 'Substn', 'marae': 'Marae', 'mill': 'Mill', 'water treatment plant': 'Water treatment plant', 'church': 'Ch'}
text = lambda font, size, **more: {'text-font': [font], 'text-size': size, **more}
layers += [
    *({'id': f'nzt-power-{ty}', 'type': 'symbol', 'source-layer': 'land', 'minzoom': START, 'filter': ['all', ['==', 'kind', 'powerline'], ['==', 'support_ty', ty]],
     'layout': {'symbol-placement': 'line', 'symbol-spacing': 100, 'icon-image': mark, 'icon-allow-overlap': True, 'icon-ignore-placement': True}} for ty, mark in (('pole', 'nzt-ring'), ('pylon', 'nzt-square'))),
    {'id': 'nzt-golf', 'type': 'symbol', 'source-layer': 'land', 'minzoom': START, 'filter': ['==', 'kind', 'golf_course'], 'layout': {'icon-image': 'nzt-flag', 'icon-allow-overlap': True}},
    {'id': 'nzt-falls', 'type': 'symbol', 'source-layer': 'pois', 'minzoom': START, 'filter': ['==', 'waterway', 'waterfall'],
     'layout': text(WIDE_ITALIC, 16, **{'icon-image': 'nzt-fall', 'icon-allow-overlap': True, 'text-field': '{name}', 'text-variable-anchor': ['left', 'right', 'top', 'bottom'], 'text-radial-offset': .8, 'text-max-width': 7, 'text-optional': True}), 'paint': {'text-color': WATER}},
    dot('rocks', 'pois', ['==', 'natural', 'rock'], 2.2, BLACK),
    dot('stations', 'public_transport', ['==', 'kind', 'station'], 6, HIGHWAY, 1.6),
    dot('tanks', 'pois', ['==', 'building', 'storage_tank'], 3.4, GROUND, 1.1),
    {'id': 'nzt-heights', 'type': 'symbol', 'source-layer': 'contours', 'minzoom': START, 'filter': ['==', 'kind', 'peak'],
     'layout': text(NARROW_ITALIC, 17, **{'icon-image': 'nzt-dot', 'icon-allow-overlap': True, 'text-field': '{elevation}', 'text-variable-anchor': ['bottom-left', 'bottom-right', 'top-left', 'top-right'], 'text-radial-offset': .3, 'text-optional': True}),
     'paint': {'text-color': BLACK}}]
# Buildings Topo50 names by what they are, with its short forms: first to give way, so before other names.
layers.insert(next(i for i, l in enumerate(layers) if 'text-field' in l.get('layout', {})), {'id': 'nzt-uses', 'type': 'symbol', 'source-layer': 'pois', 'minzoom': START, 'filter': ['in', 'building', *USES],
     'layout': text(NARROW, 16, **{'text-field': ['match', ['get', 'building'], *[v for kv in USES.items() for v in kv], ''], 'text-max-width': 7, 'text-padding': 26, 'text-variable-anchor': ['left', 'right', 'top', 'bottom'], 'text-radial-offset': .7}), 'paint': {'text-color': BLACK}})
# r: 0 other names, 1 hills (narrow), 2 ranges (spaced capitals); w: in blue.
names = lambda i, filt, font, size, colour, **more: {'id': f'nzt-names{i}', 'type': 'symbol', 'source': 'topo-names', 'minzoom': START, 'filter': filt,
    'layout': text(font, size, **{'text-field': ['get', 'n'], 'text-max-width': 7, 'text-padding': 5, 'text-variable-anchor': ['top', 'bottom', 'left', 'right'], 'text-radial-offset': .55, **more}),
    'paint': {'text-color': colour}}
of = lambda r, w: ['all', ['==', ['get', 'r'], r], ['==', ['get', 'w'], w]]
layers += [names('', of(0, 0), WIDE_ITALIC, 16, BLACK), names('-hills', of(1, 0), NARROW_ITALIC, 18, BLACK), names('-water', ['==', ['get', 'w'], 1], WIDE_ITALIC, 16, WATER),
           names('-ranges', of(2, 0), WIDE_ITALIC, 18, BLACK, **{'text-field': ['upcase', ['get', 'n']], 'text-letter-spacing': .3, 'text-max-width': 12})]
# The sea, hiding the picture below; and the land fetched a zoom early, so it is there at the change.
sea = {'id': 'nzt-sea', 'type': 'background', 'minzoom': START, 'paint': {'background-color': WATER_FILL}}
ahead = {'id': 'nzt-ahead', 'type': 'fill', 'source-layer': 'boundaries', 'minzoom': START - 0.6, 'maxzoom': START, 'paint': {'fill-opacity': 0}}
reefs = {'id': 'nzt-reefs', 'type': 'line', 'source-layer': 'land', 'minzoom': START, 'filter': ['==', 'kind', 'bare_rock'], 'paint': {'line-pattern': 'nzt-reef', 'line-width': 24}}  # its land half under the land
town = [l for l in layers if re.match('nzt-Place-Label-(Town|City)', l['id'])]  # kept before any other name
layers = [ahead, sea, reefs, *(l for l in layers if l not in town), *town]
with open(os.path.join(DATA, 'topo-map.json'), 'w') as f:
    json.dump({'under': len(under) + 3, 'layers': layers}, f, separators=(',', ':'), ensure_ascii=False)

os.makedirs(os.path.join(DATA, 'topo-sprite'), exist_ok=True)
for f in ('topographic.json', 'topographic.png', 'topographic@2x.json', 'topographic@2x.png'):
    with open(os.path.join(DATA, 'topo-sprite', f.replace('@', '-')), 'wb') as h: h.write(read(f'{BASE}/sprites/{f}'))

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
    out.append([round(lon, 5), round(lat, 5), name, 2 if t == 'Range' else 1 if t in ('Mountain', 'Volcano', 'Peak', 'Hill', 'Knoll', 'Saddle', 'Pass', 'Spur', 'Ridge') else 0, int(t in WET)])
with open(os.path.join(DATA, 'topo-names.json'), 'w') as f: json.dump(out, f, separators=(',', ':'), ensure_ascii=False)
print(len(layers), 'layers,', len(under), 'under the contours;', len(out), 'names')
