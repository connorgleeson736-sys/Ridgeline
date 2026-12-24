"""Reef polygons (land: bare_rock) and the shore, per zoom-14 tile that has reefs: reefs.pkl"""
import gzip,os,pickle,requests,threading,time
import mapbox_vector_tile as m
from concurrent.futures import ThreadPoolExecutor
from multiprocessing import Pool
import gather as g
K=os.environ['LINZ_API_KEY'];L=threading.local()
def one(t):
    Z,x,y=t;s=getattr(L,'s',None) or requests.Session();L.s=s
    for k in range(4):
        try:
            r=s.get(f'https://basemaps.linz.govt.nz/v1/tiles/topographic-v2/WebMercatorQuad/{Z}/{x}/{y}.pbf',params={'api':K},timeout=25)
            if r.status_code in(204,404): return None
            if r.status_code==200: break
        except Exception: pass
        time.sleep(1+k)
    else: return ('fail',t)
    b=r.content;b=gzip.decompress(b) if b[:2]==b'\x1f\x8b' else b
    if Z==14 and b'bare_rock' not in b: return None
    d=m.decode(b,default_options={'y_coord_down':True})
    if Z==12:
        from shapely.geometry import shape
        a=sum(shape(f['geometry']).buffer(0).area for f in d.get('boundaries',{'features':[]})['features'])/4096**2
        return ('coast',x,y) if .0<a<1.0 else None
    reef=[f['geometry'] for f in d.get('land',{'features':[]})['features'] if f['properties'].get('kind')=='bare_rock']
    return (x,y,reef,[f['geometry'] for f in d.get('boundaries',{'features':[]})['features']]) if reef else None
def many(ts):
    with ThreadPoolExecutor(10) as e: return [r for r in e.map(one,ts) if r]
if __name__=='__main__':
    t=time.time()
    with Pool(4) as p:
        go=lambda T:[r for q in p.imap_unordered(many,[T[i::400] for i in range(400)]) for r in q]
        if not os.path.exists('coast.pkl'): pickle.dump([r for r in go(g.tiles(12)) if r[0]=='coast'],open('coast.pkl','wb'))
        C=pickle.load(open('coast.pkl','rb'));print(len(C),'coast',round(time.time()-t),flush=True)
        T=sorted({(14,4*(x+i)+a,4*(y+j)+b) for _,x,y in C for i in(0,) for j in(0,) for a in range(-1,5) for b in range(-1,5)});print(len(T),flush=True)
        R=go(T)
    F=[r for r in R if r[0]=='fail'];R=[r for r in R if r[0]!='fail'];pickle.dump(R,open('reefs.pkl','wb'));print(len(R),'with reefs',sum(len(r[2]) for r in R),'pieces, failed',len(F),round(time.time()-t))
