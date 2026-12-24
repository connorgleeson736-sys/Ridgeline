"""Every rock outcrop (zoom-14 tiles over all land): crops.json"""
import reefs_find as reef1,requests,gzip,json,time,os,pickle
import mapbox_vector_tile as m
from multiprocessing import Pool
from concurrent.futures import ThreadPoolExecutor
def one(t):
    x,y=t;L=reef1.L;s=getattr(L,'s',None) or requests.Session();L.s=s
    for k in range(4):
        try:
            r=s.get(f'https://basemaps.linz.govt.nz/v1/tiles/topographic-v2/WebMercatorQuad/14/{x}/{y}.pbf',params={'api':reef1.K},timeout=25)
            if r.status_code in(204,404): return t,[]
            if r.status_code==200: break
        except Exception: pass
        time.sleep(1+k)
    else: return t,None
    b=r.content;b=gzip.decompress(b) if b[:2]==b'\x1f\x8b' else b
    if b'outcrop' not in b: return t,[]
    d=m.decode(b,default_options={'y_coord_down':True})
    return t,[f['geometry']['coordinates'] for f in d.get('pois',{'features':[]})['features'] if f['properties'].get('geological')=='outcrop' and f['geometry']['type']=='Point' and 0<=f['geometry']['coordinates'][0]<4096 and 0<=f['geometry']['coordinates'][1]<4096]
def many(q):
    with ThreadPoolExecutor(12) as e: return list(e.map(one,q))
if __name__=='__main__':
    T=[(4*x+a,4*y+b) for _,x,y in reef1.g.tiles(12) for a in range(4) for b in range(4)] if len(reef1.g.tiles(12)[0])==3 else [(4*x+a,4*y+b) for x,y in reef1.g.tiles(12) for a in range(4) for b in range(4)]
    D=pickle.load(open('crops.pkl','rb')) if os.path.exists('crops.pkl') else {}
    T=[t for t in T if D.get(t) is None];print(len(T),flush=True);t0=time.time();q=[T[i:i+240] for i in range(0,len(T),240)]
    with Pool(4) as p:
        for i,r in enumerate(p.imap_unordered(many,q)):
            D.update(r)
            if i%20==19: pickle.dump(D,open('crops.pkl','wb'));print(i*240,sum(len(v or []) for v in D.values()),round(time.time()-t0),flush=True)
    pickle.dump(D,open('crops.pkl','wb'));print('done',sum(v is None for v in D.values()),'failed',flush=True)
