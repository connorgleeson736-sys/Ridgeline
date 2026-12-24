#!/usr/bin/env python3
"""NZ Topo close in, as things to draw rather than a picture (src/js/map/topo-fine.js):

  data/topo-map.json      LINZ's own drawing of its topographic data (its "topographic-v2"
                          style), kept to what Topo50 shows, in Topo50's colours, with
                          lettering that stays one size
  data/topo-sprite/       LINZ's symbols for it

The names are data/topo-names.json, by tools/topo-names.py.

  LINZ_API_KEY=… python3 tools/topo-map.py

All LINZ, CC BY 4.0. Run again when LINZ's style or names change, and look at the map after."""
import json, os, re, urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
DATA = os.path.join(HERE, '..', 'data')
BASE = 'https://basemaps.linz.govt.nz/v1'
read = lambda url: urllib.request.urlopen(url, timeout=60).read()
START = 14  # the map zoom it takes over from the Topo50 picture (style.js FINE_TOPO)

# Topo50's inks, read off LINZ's picture of it.
BLACK, WATER, WATER_FILL, ORANGE, HIGHWAY = '#232220', '#0a86c2', '#cfe7f5', '#f0931e', '#eb632a'
GREEN = '#a8bf5e'
GROUND, BUSH, SCRUB, PINE, TOWN = '#eceeeb', '#c9d8ac', '#dbe6c6', '#d9e5c0', '#babcb7'
# Its lettering: Helvetica for water, coast, tracks and roads; narrow for huts, hills and heights.
WIDE, WIDE_ITALIC, NARROW, NARROW_ITALIC, NARROW_BOLD = 'Arimo', 'Arimo Italic', 'Archivo Narrow', 'Archivo Narrow Italic', 'Archivo Narrow Bold'

DROP = re.compile(r'^(Background|Landcover-Sand-land|hillshade|Contours|Parcels|Poi-Mine-Quarry-Poly|Poi-Storage-Tank-(Empty|Water)|Landcover-(GolfCourse$|Orchard-Fill|Vineyard-Fill|Swamp-Fill|Sand$|Shingle-pattern|Swamp-sparse-half|Scree-poly-half|Moraine-poly-half)|Landuse-(Landfill$|Mangrove$|Mangrove-poly-sparse-half|GravelPit-(shade|poly-half)|Cemetery-poly|MarineFarm-half)|Poi-(RifleRange-Fill|Showground$|Grave-Pt)|Aeroway-Aerodrome$|Building3D|Housenumber|Buildings-(Shadow|Outline)|Poi-Tank-Pt-Background|'
                  r'Place-(?!Label-(Suburb|Locality|Town|City-14))|Transport-Roads-9|Vegetation-Exotic-Random-Dense(-Quarter)?$|Poi-Railway-Symbol|Landcover-Rock-Pt|Landcover-GolfCourse-Symbol|Landcover-Tree-Pt|Landuse-Mangrove-Symbol|Landuse-Boom|Landcover-Shingle-poly-quarter|Waterway-Waterfall-Pt|Poi-Tank-Pt|Landcover-Rock-Ln|'
                  r'Height-Point|Poi-GeoBore|Fence-Posts|Landcover-Shingle-pattern-shade|.*-Shadow$|All-River-Names|Poi-Slipway)')

# Topo50's own marks (topo-marks.js), over areas and along lines, and at points.
PATTERN = {'Landcover-Scree-poly': 'scree', 'Landcover-Shingle-poly': 'scree', 'Landuse-GravelPit-poly': 'scree', 'Landuse-PumicePit': 'scree', 'Landcover-Moraine-poly': 'scree',
           'Landcover-Moraine-Wall-pattern': 'moraine', 'Vegetation-Exotic-Random-Dense-Half': 'pine', 'Vegetation-Scatteredscrub': 'scrub',
           'Landcover-Swamp-sparse': 'swamp', 'Landuse-Mangrove-poly-sparse': 'mangrove', 'Landuse-MarineFarm': 'floats',
           'Landcover-Cliff-Ln': 'cliff', 'Landcover-Cutting-Ln': 'cutting', 'Landcover-Slip-Ln': 'cliff', 'Poi-Dredge-Tailing': 'arc'}
MARK = {'Poi-Beacon': 'beacon', 'Poi-Beacon-Lighthouse': 'lighthouse', 'Poi-Bivouac-Rock': 'cave', 'Poi-Bivouac': 'hut', 'Poi-Hut-Label': 'hut', 'Poi-Cave-Pt': 'cave', 'Poi-Cemetery-Pt': 'cross',
        'Landuse-Grave-Pt': 'cross', 'Poi-Chimney': 'tank', 'Poi-Radar-Dome': 'tank', 'Poi-Floodgate': 'floodgate', 'Poi-GasValve': 'mast', 'Poi-Mast-Label-Triangle': 'mast', 
        'Poi-Historic-Site': 'star', 'Poi-Mine-Pt': 'mine', 'Poi-Monument': 'monument', 'Poi-Pa': 'pa', 'Poi-Pylon': 'square', 'Poi-Redoubt': 'redoubt', 'Poi-Soakhole': 'soakhole',
        'Poi-Stockyard': 'stockyard', 'Poi-Trig-Symbol': 'trig', 'Poi-Windmill': 'windmill', 'Poi-Wreck': 'wreck', 'Landuse-Tower': 'tower', 'Landcover-Fumarole': 'hot', 'Water-Spring-Hot': 'hot',
        'Water-Spring-Cold': 'cold', 'Landcover-Swamp-pt': 'tuft', 'Aeroway-Helipads': 'helipad', 'All-Highway-Labels-three': 'shield', 'All-Highway-Labels-standard': 'shield',
        # Named, with no mark.
        'Poi-Quarry-Poly-NoName': '', 'Poi-Quarry-Poly-Name': '', 'Poi-RifleRange-Label': '', 'Poi-Showground-Symbol': '', 'Landuse-Landfill-Symbol': '', 'Aeroway-Aerodrome-Label': '', 'Orchard-Label': '', 'Vineyard-Label': ''}
SAYS = {'Poi-Quarry-Poly-NoName': 'Quarry', 'Poi-Quarry-Poly-Name': '{name}', 'Poi-RifleRange-Label': 'Rifle range', 'Poi-Showground-Symbol': 'Showgrounds', 'Landuse-Landfill-Symbol': 'Landfill',
        'Landuse-GravelPit-Label': 'Gravel pit', 'Poi-Floodgate': 'FG', 'Poi-Cemetery-Pt': '', 'Poi-Cave-Pt': '', 'Orchard-Label': '', 'Vineyard-Label': '', 'Poi-Mine-Pt': '', 'Landcover-Fumarole': '',
        'Water-Spring-Cold': '', 'Water-Spring-Hot': '', 'Landuse-MarineFarm-Label': '', 'Poi-FishFarm-Label': ''}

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
    fill = {'Coastline2': GROUND, 'Vegetation-Native': BUSH, 'Vegetation-Exotic': PINE, 'Vegetation-Scrub': SCRUB, 'Aeroway-Runway-Sealed': GROUND, 'Poi-Storage-Tank-Fuel': BLACK,
            'Landuse-Residential': TOWN, 'Buildings': BLACK, 'Water-Lake': WATER_FILL, 'Water-Lagoon': WATER_FILL, 'Water-River-Poly': WATER_FILL,
            'Water-Canal-Poly': WATER_FILL, 'Landuse-Pond': WATER_FILL, 'Landcover-Ice': '#fafcfc', 'Poi-SportsField': SCRUB}
    if i in fill:
        p['fill-color'] = fill[i]; p.pop('fill-opacity', None); p.pop('fill-outline-color', None)
    if i in ('Vegetation-Native', 'Vegetation-Exotic', 'Vegetation-Scrub'): p['fill-outline-color'] = GREEN
    if i in PATTERN:
        p.clear(); p[f'{"line" if kind == "line" else "fill"}-pattern'] = f'nzt-{PATTERN[i]}'
        if kind == 'line': p['line-width'] = {'arc': 18, 'cutting': 20}.get(PATTERN[i], 26 if 'Slip' not in i else 18)
        out['type'] = 'line' if kind == 'line' else 'fill'
        out['minzoom'] = START; out.pop('maxzoom', None)
    elif 'fill-pattern' in p: p['fill-opacity'] = .75
    if kind == 'line' and 'line-pattern' not in p:
        w = None
        if i.startswith('Transport'):
            wide = 'Casing' in i or 'Bridge-VT' in i
            one = re.search(r'-1(?!\d)|UnMetalled$', i) and '2UnM' not in i
            # As measured on the print, by lanes: 1, 2, more. An edge is 1.9 a side.
            by = lambda k, extra: round(4.9 * k + extra, 2) if one else ['case', ['>=', ['coalesce', ['get', 'lane_count'], 2], 3], round(11 * k + extra, 2), *([['==', ['get', 'lane_count'], 1], round(4.9 * k + extra, 2)] if 'Bridge' in i else []), round(7.6 * k + extra, 2)]
            if 'Track' not in i and 'Rail' not in i and 'Cable' not in i and 'Ski' not in i and 'Ferry' not in i and 'Bridge-Foot' not in i and 'Tunnel' not in i:
                extra = 3.8 if 'Casing' in i else 7.4 if wide else 0
                w = at([(z, by(k, round(extra * e, 2))) for z, k, e in ((14, 1, 1), (16, 1.25, 1.1), (19, 2.2, 1.3))])
                y['line-cap'] = 'butt'; y['line-join'] = 'round'
                p['line-color'] = BLACK if wide else HIGHWAY if 'HWY' in i else '#ffffff' if re.search('White|UnMetalled', i) else ORANGE
            else:
                p['line-color'] = BLACK
                if 'Track' in i:
                    w = at([(z, round(v * k, 2)) for v in (3.4 if 'Vehicle' in i else 2.9 if 'Cycle' in i else 2.6,) for z, k in ((14, 1), (16, 1.15), (19, 1.45))]); p['line-dasharray'] = [4.6, 1.4] if 'Vehicle' in i else [3.1, 1.5]
                    y['line-join'] = 'round'
            if 'Rail' in i: w = 3.4 if 'Siding' in i else 6.6 if 'Multiple' in i else 5.4
            p.pop('line-blur', None); p.pop('line-opacity', None)
        elif re.match(r'(Waterway-(River|Canal|Drain|WaterRace|Rapid$)|Water-Polys|Coastline)', i):
            p['line-color'] = WATER; p.pop('line-opacity', None)
            if i != 'Waterway-Rapid': w = at([(14, 2.4), (16, 2.7), (19, 3.4)])
        elif 'Vegetation' not in i and 'Breakwater' not in i: p['line-color'] = BLACK
        if i == 'Vegetation-Ln': p['line-color'] = GREEN; w = 5
        if i in ('Water-Reef', 'Water-Shoal-ln', 'Landcover-Swamp-Ln'): p.update({'line-color': WATER, 'line-dasharray': [5, 3]}); w = 1.3
        if i in ('Poi-Mine-Quarry-Outline', 'Poi-RifleRange-Outline'): p['line-dasharray'] = [7, 3.5]; w = 1.3
        if i == 'Aeroway-Runway-Sealed-Ln': w = 1.8
        if i == 'Poi-Wharf-Ln': w = 3.6
        if i == 'Poi-Wharf-Edge': w = 2.3
        if i == 'Poi-Pipeline': w = 2.4
        if i == 'Landcover-Stopbank': p['line-dasharray'] = [.12, .48]; w = 14
        if i in ('Poi-Racetrack', 'Poi-Raceway'): w = 1.9
        if i == 'Landuse-Breakwater': p['line-color'] = BLACK; w = 5.2
        if i == 'Fence-Ln' or 'Powerline' in i or 'Telephone' in i: w = 1.3; p.pop('line-blur', None)
        if w: p['line-width'] = w
    if kind == 'symbol' and 'text-field' in y:
        water = re.search('Water|Lake|River|Canal|Reef|Spring|Swamp', i)
        place = i.startswith('Place-Label')
        town = 'Town' in i or 'City' in i
        height = 'Elevation' in i or 'Trig' in i
        y['text-font'] = [WIDE_ITALIC if water else NARROW_ITALIC if height else NARROW_BOLD if town or 'Highway' in i else WIDE if re.search('Road|Track', i) else NARROW]
        y['text-size'] = 26 if town else 20 if place else 12.5 if 'Road-Labels' in i else 14.5 if 'Track' in i else 16
        p.update({'text-color': WATER if water else BLACK, 'text-opacity': 1})
        for k in [k for k in p if k.startswith('text-halo')]: p.pop(k)
        if town: p.update({'text-halo-color': GROUND, 'text-halo-width': 1.6}); y.update({'text-anchor': 'bottom-left', 'text-offset': [.6, -.5]})
        elif place or i == 'All-Road-Labels': p.update({'text-halo-color': 'rgba(236,238,235,.8)', 'text-halo-width': 1.1})  # they cross black buildings
        if 'Highway' in i: y['text-size'] = 19; p['text-color'] = HIGHWAY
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
    if i in SAYS: y['text-field'] = SAYS[i]
    if i in MARK:
        for k in [k for k in y if k.startswith('icon')]: y.pop(k)
        for k in [k for k in p if k.startswith('icon')]: p.pop(k)
        if MARK[i]:
            y.update({'icon-image': f'nzt-{MARK[i]}', 'icon-rotation-alignment': 'viewport'})
            if 'shield' in MARK[i]: y.update({'text-rotation-alignment': 'viewport', 'text-max-width': 1.2, 'text-line-height': .85, 'symbol-spacing': 400})
            else:
                y['icon-allow-overlap'] = True
                if y.get('text-field'):
                    y.update({'text-optional': True, 'text-variable-anchor': ['left', 'right', 'top', 'bottom'], 'text-radial-offset': 1.05})
                    y.pop('text-offset', None); y.pop('text-anchor', None)
    elif 'icon-image' in y:
        v = y['icon-image']
        pre = lambda s: s if s.startswith('nzt:') or not s else f'nzt:{s}'
        y['icon-image'] = pre(v) if isinstance(v, str) else {**v, 'stops': [[z, pre(s)] for z, s in v['stops']]}
    for k in ('fill-pattern', 'line-pattern'):
        if k in p and i not in PATTERN: p[k] = f'nzt:{p[k]}' if isinstance(p[k], str) else {**p[k], 'stops': [[z, f'nzt:{s}'] for z, s in p[k]['stops']]}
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
# Small buildings are squares on the print, drawn with the contours (workers/topo-fine.js); close in, as they are.
buildings['minzoom'] = 17
land = lambda i, kind, ty, paint: {'id': f'nzt-{i}', 'type': ty, 'source-layer': 'land', 'minzoom': START, 'filter': ['==', 'kind', kind], 'paint': paint}
first += [land('mud', 'mud', 'fill', {'fill-pattern': 'nzt-mud'}), land('orchards', 'orchard', 'fill', {'fill-pattern': 'nzt-rows'}), land('vineyards', 'vineyard', 'fill', {'fill-pattern': 'nzt-rows'}),
          land('mangrove-edge', 'mangrove', 'line', {'line-color': GREEN, 'line-width': 1.3, 'line-dasharray': [6, 3]}),
          *({**land(f'{i}-edge', '', 'line', {'line-color': GREEN, 'line-width': 1.2}), 'filter': next(l for l in first if l['id'] == f'nzt-Vegetation-{i}')['filter']} for i in ('Native', 'Exotic', 'Scrub')),
          *(land(f'{k}-edge', k, 'line', {'line-color': BLACK, 'line-width': 1.2, 'line-dasharray': [6, 3]}) for k in ('cemetery', 'landfill'))]
under |= {l['id'] for l in first}
# Dotted ground is printed in black over the shading and the contours.
dotted = [l for l in first if l.get('paint', {}).get('fill-pattern') in ('nzt-scree', 'nzt-moraine')]
first = [l for l in first if l not in dotted]
under -= {l['id'] for l in dotted}
layers = first + [buildings, town] + dotted + over[:last] + [OUTLINE] + over[last:]
dot = lambda i, layer, filt, radius, colour, stroke=0: {'id': f'nzt-{i}', 'type': 'circle', 'source-layer': layer, 'minzoom': START, 'filter': filt,
    'paint': {'circle-radius': at([(14, radius), (18, radius * 1.6)]), 'circle-color': colour, 'circle-stroke-width': stroke, 'circle-stroke-color': BLACK}}
USES = {'camp': 'Camp', 'fire lookout': 'Fire lookout', 'hospital': 'Hosp', 'school': 'Sch', 'substation': 'Substn', 'marae': 'Marae', 'mill': 'Mill', 'water treatment plant': 'Water treatment plant', 'church': 'Ch'}
text = lambda font, size, **more: {'text-font': [font], 'text-size': size, **more}
layers += [
    *({'id': f'nzt-power-{ty}', 'type': 'symbol', 'source-layer': 'land', 'minzoom': START, 'filter': ['all', ['==', 'kind', 'powerline'], ['==', 'support_ty', ty]],
     'layout': {'symbol-placement': 'line', 'symbol-spacing': 100, 'icon-image': mark, 'icon-allow-overlap': True, 'icon-ignore-placement': True}} for ty, mark in (('pole', 'nzt-ring'), ('pylon', 'nzt-square'))),
    {'id': 'nzt-golf', 'type': 'symbol', 'source-layer': 'land', 'minzoom': START, 'filter': ['==', 'kind', 'golf_course'], 'layout': {'icon-image': 'nzt-flag', 'icon-allow-overlap': True}},
    {'id': 'nzt-falls', 'type': 'symbol', 'source-layer': 'pois', 'minzoom': START, 'filter': ['==', 'waterway', 'waterfall'],
     'layout': text(WIDE_ITALIC, 16, **{'icon-image': 'nzt-fall', 'icon-rotate': ['*', 57.3, ['coalesce', ['get', 'direction'], 0]], 'icon-allow-overlap': True, 'text-field': '{name}', 'text-variable-anchor': ['left', 'right', 'top', 'bottom'], 'text-radial-offset': .8, 'text-max-width': 7, 'text-optional': True}), 'paint': {'text-color': WATER}},
    *({'id': f'nzt-{i}', 'type': 'symbol', 'source-layer': 'pois', 'minzoom': START, 'filter': f, 'layout': {'icon-image': f'nzt-{mark}', 'icon-allow-overlap': True}} for i, f, mark in (
        ('rocks', ['all', ['==', 'natural', 'rock'], ['!has', 'geological']], 'rock'),
        ('tanks', ['all', ['==', 'building', 'storage_tank'], ['==', 'store_item', 'fuel']], 'tank'),
        ('tanks-open', ['all', ['==', 'building', 'storage_tank'], ['!=', 'store_item', 'fuel']], 'tank-open'))),
    dot('stations', 'public_transport', ['==', 'kind', 'station'], 6, HIGHWAY, 1.6),
    {'id': 'nzt-heights', 'type': 'symbol', 'source-layer': 'contours', 'minzoom': START, 'filter': ['==', 'kind', 'peak'],
     'layout': text(NARROW_ITALIC, 17, **{'icon-image': 'nzt-dot', 'icon-allow-overlap': True, 'text-field': '{elevation}', 'text-variable-anchor': ['bottom-left', 'bottom-right', 'top-left', 'top-right'], 'text-radial-offset': .3, 'text-optional': True}),
     'paint': {'text-color': BLACK}}]
# Buildings Topo50 names by what they are, with its short forms: first to give way, so before other names.
layers.insert(next(i for i, l in enumerate(layers) if 'text-field' in l.get('layout', {})), {'id': 'nzt-uses', 'type': 'symbol', 'source-layer': 'pois', 'minzoom': START, 'filter': ['in', 'building', *USES],
     'layout': text(NARROW, 16, **{'text-field': ['match', ['get', 'building'], *[v for kv in USES.items() for v in kv], ''], 'text-max-width': 7, 'text-padding': 26, 'text-variable-anchor': ['left', 'right', 'top', 'bottom'], 'text-radial-offset': .7}), 'paint': {'text-color': BLACK}})
# The names file (tools/topo-names.py; k: its class). A name read off the print has the side (a) that goes
# at its point, and its turn (t), which stays with the map; another takes whichever side has room.
def names(i, k, font, size, colour, more={}, halo=None):
    at = lambda suffix, filt, extra: {'id': f'nzt-names-{i}{suffix}', 'type': 'symbol', 'source': 'topo-names', 'minzoom': START, 'filter': ['all', ['==', ['get', 'k'], k], *filt],
        'layout': text(font, size, **{'text-field': ['get', 'n'], 'text-max-width': 40 if suffix else 7, 'text-line-height': 1.08, **more, **extra}),
        'paint': {'text-color': colour, **({'text-halo-color': halo[0], 'text-halo-width': halo[1]} if halo else {})}}
    side = {'text-anchor': ['get', 'a'], 'text-padding': 1, 'text-justify': ['match', ['get', 'a'], ['left', 'top-left', 'bottom-left'], 'left', ['right', 'top-right', 'bottom-right'], 'right', 'center']}
    return [at('', [['!', ['has', 'a']]], {'text-padding': 5, 'text-variable-anchor': ['top', 'bottom', 'left', 'right'], 'text-radial-offset': .55}),
            at('-placed', [['has', 'a'], ['!', ['has', 't']]], side),
            at('-turned', [['has', 't']], {**side, 'text-rotate': ['get', 't'], 'text-rotation-alignment': 'map', 'text-pitch-alignment': 'viewport'})]
plain = ('rgba(236,238,235,.8)', 1.1)
named = [*names('heights', 7, NARROW_ITALIC, 17, BLACK), *names('trigs', 8, NARROW_ITALIC, 16, BLACK), *names('buildings', 4, NARROW, 16, BLACK), *names('other', 0, WIDE_ITALIC, 16, BLACK), *names('hills', 1, NARROW_ITALIC, 18, BLACK), *names('water', 3, WIDE_ITALIC, 16, WATER),
         *names('ranges', 2, WIDE_ITALIC, 18, BLACK, {'text-field': ['upcase', ['get', 'n']], 'text-letter-spacing': ['coalesce', ['get', 'g'], .3], 'text-max-width': 12}),
         *names('places', 5, NARROW, 20, BLACK, {'text-letter-spacing': .02}, plain), *names('towns', 6, NARROW_BOLD, 26, BLACK, halo=(GROUND, 1.6))]
kind = lambda l: (0 if l['id'].endswith('-turned') or l['id'].endswith('-placed') else -1)
layers += sorted(named, key=kind)  # those with a printed place go first (the last layers do)
# Those the tiles name too: their marks alone from the tiles.
for l in layers:
    if l['id'] in ('nzt-heights', 'nzt-falls', 'nzt-Poi-Trig-Symbol', 'nzt-Poi-Hut-Label', 'nzt-Poi-Bivouac', 'nzt-Poi-Bivouac-Rock'): l['layout'] = {k: v for k, v in l['layout'].items() if not k.startswith('text')}
# Bridges, tunnels and rock outcrops are drawn with the contours, each as on the print (workers/topo-fine.js).
layers = [l for l in layers if not re.match('nzt-(uses|Transport-(Bridge|Tunnel-VT)|Landcover_RockOutcrop|Waterway-Waterfall-Label|Poi-Trig-Elevation|All-Lake-Names|All-Reef-Names|Landcover-Swamp-Name|Place-Label)', l['id'])]
# Gates stand as on the print (tools/topo-print/gates.py), which the tiles do not say.
gate = next(i for i, l in enumerate(layers) if l['id'] == 'nzt-Poi-Gate')
layers[gate] = {'id': 'nzt-Poi-Gate', 'type': 'symbol', 'source': 'topo-names', 'minzoom': START, 'filter': ['==', ['get', 'k'], 9],
    'layout': {'icon-image': ['get', 'n'], 'icon-rotate': ['get', 't'], 'icon-rotation-alignment': 'map', 'icon-allow-overlap': True, 'icon-ignore-placement': True}}
# The sea, hiding the picture below; and the land fetched a zoom early, so it is there at the change.
sea = {'id': 'nzt-sea', 'type': 'background', 'minzoom': START, 'paint': {'background-color': WATER_FILL}}
embankment = next(l for l in layers if l['id'] == 'nzt-Landcover-Embankment')
embankment['paint'] = {'line-color': BLACK, 'line-width': 25, 'line-dasharray': [.067, .388]}
i = next(i for i, l in enumerate(layers) if l['id'] == 'nzt-Transport-Railway-Multiple')
layers.insert(i + 1, {**layers[i], 'id': 'nzt-rail-white', 'layout': {}, 'paint': {'line-color': '#ffffff', 'line-width': 2.4, 'line-dasharray': [5, .9]}})
ahead = {'id': 'nzt-ahead', 'type': 'fill', 'source-layer': 'boundaries', 'minzoom': START - 0.6, 'maxzoom': START, 'paint': {'fill-opacity': 0}}
# No name over another: the marks may touch, their names give way.
for l in layers:
    if l.get('layout', {}).get('text-field'): l['layout'].pop('text-allow-overlap', None); l['layout'].pop('text-ignore-placement', None)
layers = [ahead, sea, *layers]
with open(os.path.join(DATA, 'topo-map.json'), 'w') as f:
    json.dump({'under': len(under) + 2, 'layers': layers}, f, separators=(',', ':'), ensure_ascii=False)

os.makedirs(os.path.join(DATA, 'topo-sprite'), exist_ok=True)
for f in ('topographic.json', 'topographic.png', 'topographic@2x.json', 'topographic@2x.png'):
    with open(os.path.join(DATA, 'topo-sprite', f.replace('@', '-')), 'wb') as h: h.write(read(f'{BASE}/sprites/{f}'))

print(len(layers), 'layers,', len(under), 'under the contours')
