import os,sys,math,io,json,urllib.request,concurrent.futures as cf,time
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
def px(lon,lat,z):
    n=256*2**z; return (lon+180)/360*n,(1-math.asinh(math.tan(math.radians(lat)))/math.pi)/2*n
def grab(kind,lon,lat,km,z,size,name):
    cx,cy=px(lon,lat,z); mpp=156543.03392*math.cos(math.radians(lat))/2**z; h=km*500/mpp
    x0,y0,x1,y1=cx-h,cy-h,cx+h,cy+h
    tx0,ty0,tx1,ty1=int(x0//256),int(y0//256),int(x1//256),int(y1//256)
    jobs=[(x,y) for x in range(tx0,tx1+1) for y in range(ty0,ty1+1)]
    im=Image.new('RGB',((tx1-tx0+1)*256,(ty1-ty0+1)*256)); miss=0
    with cf.ThreadPoolExecutor(24) as ex:
        for (x,y),t in zip(jobs,ex.map(lambda j:get(kind,z,*j),jobs)):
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
    js=[('dem',lon,lat,km,R.get('dz',13),R.get('nd',1024),n+'_dem'),('aerial',lon,lat,km,R.get('az',14),R.get('as',4096),n+'_aer'),
        ('dem',lon,lat,R['far'],R.get('fdz',10),R.get('fd',512),n+'_fdem'),('aerial',lon,lat,R['far'],R.get('fz',11),R.get('fs',2048),n+'_faer')]
    if R.get('topo'): js.append(('topo',lon,lat,km,R.get('tz',14),4096,n+'_top'))
    if R.get('ftz'): js.append(('topo',lon,lat,R['far'],R['ftz'],4096,n+'_ftop'))
    with cf.ThreadPoolExecutor(5) as ex: list(ex.map(lambda j:grab(*j),js))
    json.dump(R,open(f'{OUT}/{n}.json','w'))
