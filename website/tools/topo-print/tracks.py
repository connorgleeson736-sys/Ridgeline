from gather import *
def two(t):
    Z,x,y=t;N=2**Z;r=b''
    for k in range(3):
        try: r=urllib.request.urlopen(f'https://basemaps.linz.govt.nz/v1/tiles/topographic-v2/WebMercatorQuad/{Z}/{x}/{y}.pbf?api={K}',timeout=25).read();break
        except urllib.error.HTTPError as e:
            if e.code in(204,404): return []
        except Exception: pass
    if not r: return []
    r=gzip.decompress(r) if r[:2]==b'\x1f\x8b' else r
    l=m.decode(r,default_options={'y_coord_down':True}).get('streets')
    if not l: return []
    E=l['extent'];o=[]
    for f in l['features']:
        p=f['properties'];n=p.get('name')
        if not n or p.get('kind')!='track' or not(p.get('track_use')=='foot' or p.get('subclass') in('foot_closed','foot_route_closed')): continue
        g=f['geometry'];L=[g['coordinates']] if g['type']=='LineString' else g['coordinates'] if g['type']=='MultiLineString' else []
        for c in L: o.append((n,p.get('kind'),{k:v for k,v in p.items() if k not in('name',)},[(round((x+a/E)/N*2**23,1),round((y+b/E)/N*2**23,1)) for a,b in c]))
    return o
def go(ts):
    with ThreadPoolExecutor(10) as e: return [o for r in e.map(two,ts) for o in r]
if __name__=='__main__':
    T=tiles(12);print(len(T),flush=True)
    with Pool(4) as p: R=[o for r in p.imap_unordered(go,[T[i::120] for i in range(120)]) for o in r]
    json.dump(R,open('tracks.json','w'),ensure_ascii=False)
    print(len(R),'pieces',len({r[0] for r in R}),'names');print(collections.Counter(r[1] for r in R).most_common(12));print(R[0][:3])
