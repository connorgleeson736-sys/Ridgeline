"""What to look for on the print: tilenames.json (names in LINZ's map tiles), points.json (heights,
trigs, buildings named by use) and gaznames.json (the gazetteer's: [lon, lat, name, 1 a hill or
2 a range, 1 if in blue])."""
import os,math,gzip,json,csv,io,re,urllib.request,collections,sys
from multiprocessing import Pool
from concurrent.futures import ThreadPoolExecutor
import mapbox_vector_tile as m
K=os.environ['LINZ_API_KEY']
USES={'camp','fire lookout','hospital','school','substation','marae','mill','water treatment plant','church'}
def xy(la,lo,N): return int((lo+180)/360*N),int((1-math.asinh(math.tan(math.radians(la)))/math.pi)/2*N)
def one(t):
    Z,x,y=t;N=2**Z
    for k in range(3):
        try:
            r=urllib.request.urlopen(f'https://basemaps.linz.govt.nz/v1/tiles/topographic-v2/WebMercatorQuad/{Z}/{x}/{y}.pbf?api={K}',timeout=25).read();break
        except urllib.error.HTTPError as e:
            if e.code in(204,404): return []
            r=b''
        except Exception: r=b''
    if not r: return []
    r=gzip.decompress(r) if r[:2]==b'\x1f\x8b' else r
    out=[]
    if Z==12:
        d=m.decode(r,default_options={'y_coord_down':True})
        for ln,test,val in (('contours',lambda p:p.get('kind')=='peak','elevation'),('pois',lambda p:p.get('man_made')=='trig_point','name'),('pois',lambda p:p.get('building') in USES,'building')):
            l=d.get(ln)
            if not l: continue
            E=l['extent']
            for f in l['features']:
                if f['geometry']['type']!='Point' or not test(f['properties']): continue
                c=f['geometry']['coordinates']
                if 0<=c[0]<E and 0<=c[1]<E: out.append(('h' if ln=='contours' else 't' if val=='name' else 'u',f['properties'].get(val),f['properties'].get('elevation'),(x+c[0]/E)/N*2**23,(y+c[1]/E)/N*2**23))
        return out
    for ln,l in m.decode(r,default_options={'y_coord_down':True}).items():
        if ln not in('water_polygons','pois','place_labels','land'): continue
        E=l['extent']
        for f in l['features']:
            p=f['properties'];n=p.get('label') or p.get('name') or p.get('ref')
            if not n: continue
            g=f['geometry'];c=g['coordinates']
            k=(p.get('building') or p.get('amenity') or p.get('historic') or p.get('man_made') or p.get('natural') or p.get('water') or p.get('place') or p.get('kind') or p.get('landuse') or '?')
            if g['type']=='Point': pts=[c]
            elif g['type']=='Polygon': pts=c[0]
            elif g['type']=='MultiPolygon': pts=[q for a in c for q in a[0]]
            else: continue
            X=[(x+q[0]/E)/N for q in pts];Y=[(y+q[1]/E)/N for q in pts]
            if g['type']=='Point' and not(0<=c[0]<E and 0<=c[1]<E): continue
            out.append((ln,k,n,min(X),min(Y),max(X),max(Y)))
    return out
def many(ts):
    with ThreadPoolExecutor(8) as ex: return [o for r in ex.map(one,ts) for o in r]
def tiles(Z):
    N=2**Z;x0,y0=xy(-34,166.3,N);x1,y1=xy(-47.5,178.7,N)
    def land(x,y):
        lo=(x+.5)/N*360-180;la=math.degrees(math.atan(math.sinh(math.pi*(1-2*(y+.5)/N))))
        mid=170.3+(la+45)*.62 if la<-40.5 else 174.9+(la+38)*(-.55)  # the country's slant: far seas either side skipped
        return abs(lo-mid)<(3.4 if la<-40.5 else 3.2)
    return [(Z,x,y) for x in range(x0,x1+1) for y in range(y0,y1+1) if land(x,y)]
if __name__=='__main__':
    open('gaz.csv','wb').write(urllib.request.urlopen('https://gazetteer.linz.govt.nz/gaz.csv',timeout=60).read())
    LAND = 'Hill Mountain Peak Volcano Pass Saddle Crater Valley Gorge Canyon Basin Flat Ridge Range Spur Cliff Bluff Rock Plateau Plain Terrace Knoll Cave Clearing Gully Slip Point Cape Island Peninsula Beach Head Spit Isthmus Area Stack Moraine Cirque Fan Place Landing Track'.split()
    WET = ['Glacier', 'Ice Feature', 'Snowfield', 'Neve', 'Waterfall', 'Bay', 'Sound', 'Inlet', 'Harbour', 'Estuary', 'Channel', 'Rapid', 'Spring', 'Swamp', 'Wetland', 'Bend', 'Reach', 'Fiord', 'Strait', 'Passage', 'Cove', 'Arm']
    out, seen = [], set()
    for r in csv.DictReader(io.StringIO(open('gaz.csv',encoding='utf-8-sig').read())):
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
    json.dump(out,open('gaznames.json','w'),ensure_ascii=False)
    with Pool(4) as p:
        R,P=([o for r in p.imap_unordered(many,[T[i::200] for i in range(200)]) for o in r] for T in (tiles(11),tiles(12)))
        R,P=list(R),list(P)
    json.dump(P,open('points.json','w'))
    D={}
    for ln,k,n,*b in R:   # pieces of one thing in neighbouring tiles
        for q in D.get((ln,k,n),[]):
            if b[0]<=q[2]+1e-5 and b[2]>=q[0]-1e-5 and b[1]<=q[3]+1e-5 and b[3]>=q[1]-1e-5: q[:]=[min(q[0],b[0]),min(q[1],b[1]),max(q[2],b[2]),max(q[3],b[3])];break
        else: D.setdefault((ln,k,n),[]).append(b)
    out=[[*k,*b] for k,v in D.items() for b in v];json.dump(out,open('tilenames.json','w'));C=collections.Counter((a[0],a[1]) for a in out);print(len(out),C.most_common(60))
