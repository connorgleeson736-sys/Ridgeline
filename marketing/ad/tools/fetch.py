import os,sys,math,io,json,re,threading,urllib.request,concurrent.futures as cf,time
import numpy as np
from PIL import Image
Image.MAX_IMAGE_PIXELS=None
K=os.environ['LINZ_API_KEY']; OUT=sys.argv[1]
U={'aerial':'https://basemaps.linz.govt.nz/v1/tiles/aerial/WebMercatorQuad/{z}/{x}/{y}.webp?api='+K,
'dem':'https://basemaps.linz.govt.nz/v1/tiles/elevation/WebMercatorQuad/{z}/{x}/{y}.png?pipeline=terrain-rgb&api='+K,
'topo':'https://basemaps.linz.govt.nz/v1/tiles/nz-topo50-new-zealand-mainland-gridless/WebMercatorQuad/{z}/{x}/{y}.webp?api='+K}
def get(kind,z,x,y):
    for i in range(4):
        try:
            with urllib.request.urlopen(U[kind].format(z=z,x=x,y=y),timeout=30) as r:
                b=r.read(); return Image.open(io.BytesIO(b)).convert('RGB') if b else None
        except urllib.error.HTTPError as e:
            if e.code in(404,204): return None
            time.sleep(1+i)
        except Exception: time.sleep(1+i)
    return None
# ---- The photograph as the live website composes it (website/src/js/map/overview.js) ----
# To zoom 12 its own overview tiles; beyond, LINZ's, with the hill shading LINZ draws on them to zoom 14 taken back out.
SITE='https://razorbackmaps.co.nz'; HOST='https://tiles.razorbackmaps.co.nz'; site={}; lock=threading.Lock()
def read(u):
    for i in range(4):
        try:
            with urllib.request.urlopen(urllib.request.Request(u,headers={'User-Agent':'Mozilla/5.0'}),timeout=30) as r: return r.read()
        except urllib.error.HTTPError as e:
            if e.code in(404,204): return None
            time.sleep(1+i)
        except Exception: time.sleep(1+i)
def website():
    with lock:
        if site: return site
        js=re.search(r'/js/\w+/map/main\.js',read(SITE+'/').decode()).group(0); v=json.loads(re.search(r'"dataFiles":(\{.*?\})',read(SITE+js.replace('main.js','config.js')).decode()).group(1)); get=lambda n:json.loads(read(f'{SITE}/data/{v[n]}/{n}'))
        o=get('overview.json'); own={}
        for z,r in o['zooms'].items():
            x=0
            for i in range(0,len(r),6): x+=r[i]; own[f'{z}/{x}/{r[i+1]}']=f"{HOST}/ctiles-q95/{o['files'][r[i+2]]}/{r[i+3]}.webp"
        for k,c in o['coarse'].items(): own.setdefault(k,SITE+c[0])
        site.update(own=own,shade={z:set(b) for z,b in get('shade.json')['zooms'].items()},blocks={}); return site
def shading(z,x,y):
    w=website(); k=f'{x>>2}/{y>>2}'
    if z>14 or k not in w['shade'].get(str(z),()): return None
    with lock: hold=w['blocks'].setdefault((z,k),threading.Lock())
    if not isinstance(hold,np.ndarray):
        with hold:
            if not isinstance(w['blocks'][(z,k)],np.ndarray): w['blocks'][(z,k)]=np.asarray(Image.open(io.BytesIO(read(f'{HOST}/shade/v1/{z}/{k}.webp'))).convert('L'))
    a=w['blocks'][(z,k)]; i,j=(x&3)*256,(y&3)*256; return a[j:j+256,i:i+256]
def photo(z,x,y):
    u=website()['own'].get(f'{z}/{x}/{y}') if z<=12 else None; b=u and read(u)
    if b: return Image.open(io.BytesIO(b)).convert('RGB')
    im=get('aerial',z,x,y); g=im and shading(z,x,y)
    if g is None or im is None: return im
    return Image.fromarray(np.clip(np.asarray(im).astype(np.float32)*(255/np.maximum(g,1).astype(np.float32))[...,None],0,255).astype(np.uint8))
def px(lon,lat,z):
    n=256*2**z; return (lon+180)/360*n,(1-math.asinh(math.tan(math.radians(lat)))/math.pi)/2*n
def grab(kind,lon,lat,km,z,size,name):
    cx,cy=px(lon,lat,z); mpp=156543.03392*math.cos(math.radians(lat))/2**z; h=km*500/mpp
    x0,y0,x1,y1=cx-h,cy-h,cx+h,cy+h
    tx0,ty0,tx1,ty1=int(x0//256),int(y0//256),int(x1//256),int(y1//256)
    jobs=[(x,y) for x in range(tx0,tx1+1) for y in range(ty0,ty1+1)]
    im=Image.new('RGB',((tx1-tx0+1)*256,(ty1-ty0+1)*256)); miss=0
    with cf.ThreadPoolExecutor(24) as ex:
        for (x,y),t in zip(jobs,ex.map(lambda j:photo(z,j[0]%2**z,j[1]) if kind=='aerial' else get(kind,z,*j),jobs)):
            if t is None: miss+=1; continue
            if t.width!=256: t=t.resize((256,256),Image.LANCZOS)
            im.paste(t,((x-tx0)*256,(y-ty0)*256))
    box=(x0-tx0*256,y0-ty0*256,x1-tx0*256,y1-ty0*256)
    if kind=='dem':
        a=np.asarray(im).astype(np.float64); e=-10000+(a[...,0]*65536+a[...,1]*256+a[...,2])*.1
        e[a.sum(2)==0]=0
        e=Image.fromarray(e.astype(np.float32),'F').resize((size,size),Image.BICUBIC,box=box)
        e=np.asarray(e).astype('<f4'); e.tofile(f'{OUT}/{name}.f32'); print(name,len(jobs),'miss',miss,'elev',e.min(),e.max(),flush=True)
    else:
        im.resize((size,size),Image.LANCZOS,box=box).save(f'{OUT}/{name}.jpg',quality=92); print(name,len(jobs),'miss',miss,flush=True)
if __name__=='__main__':
    R=json.loads(sys.argv[2]); n,lon,lat,km=R['n'],R['lon'],R['lat'],R['km']
    # Finer ground for a region that asks: as, fs (photograph sizes), fz, fdz (far zooms), fd (far heights), dz, nd (near heights).
    # The near ground may sit off the middle: [nlon, nlat]. Its [km] are the region's own, so both share one scale.
    a,b=R.get('nlon',lon),R.get('nlat',lat); km*=math.cos(math.radians(b))/math.cos(math.radians(lat))
    js=[('dem',a,b,km,R.get('dz',13),R.get('nd',1024),n+'_dem'),('aerial',a,b,km,R.get('az',14),R.get('as',4096),n+'_aer'),
        ('dem',lon,lat,R['far'],R.get('fdz',10),R.get('fd',512),n+'_fdem'),('aerial',lon,lat,R['far'],R.get('fz',11),R.get('fs',2048),n+'_faer')]
    if R.get('topo'): js.append(('topo',a,b,km,R.get('tz',14),R.get('ts',4096),n+'_top'))
    if R.get('ftz'): js.append(('topo',lon,lat,R['far'],R['ftz'],4096,n+'_ftop'))
    with cf.ThreadPoolExecutor(5) as ex: list(ex.map(lambda j:grab(*j),js))
    json.dump(R,open(f'{OUT}/{n}.json','w'))
