"""Finds a name on LINZ's printed Topo50 (its map picture, zoom 15): sets it in the print's
lettering at a size, slope and line break, and looks for that near a place. Run from a work folder:
gather.py, then names.py, heights.py and ranges.py (hours; each goes on where it stopped), then
../topo-names.py <the folder>. Then gates.py, and for drawn.py the two pairs reefs_find.py, reefs.py and
outcrops_find.py, outcrops.py. Needs LINZ_API_KEY, opencv-python-headless, mapbox_vector_tile and
Pillow, and the Liberation Sans fonts (Helvetica's measures; Topo50's narrow is 0.82 of it)."""
import os,math,io,json,functools,urllib.request,itertools
import numpy as np, cv2
from PIL import Image,ImageDraw,ImageFont
cv2.setNumThreads(1)
K=os.environ['LINZ_API_KEY'];Z=15;N=2**Z;T='tiles'
os.makedirs(T,exist_ok=True)
LS='/usr/share/fonts/truetype/liberation/LiberationSans-'
def tilefile(x,y):
    f=f'{T}/{x}-{y}'
    if not os.path.exists(f):
        b=b''
        for k in range(3):
            try: b=urllib.request.urlopen(f'https://basemaps.linz.govt.nz/v1/tiles/nz-topo50-new-zealand-mainland-gridless/WebMercatorQuad/{Z}/{x}/{y}.webp?api={K}',timeout=20).read();break
            except urllib.error.HTTPError as e:
                if e.code in(204,404): break
            except Exception: pass
        with open(f'{f}.{os.getpid()}','wb') as h:h.write(b)
        os.replace(f'{f}.{os.getpid()}',f)
    return f
@functools.lru_cache(600)
def tile(x,y):
    b=open(tilefile(x,y),'rb').read()
    return np.asarray(Image.open(io.BytesIO(b)).convert('RGB')) if b else np.full((256,256,3),255,np.uint8)
from concurrent.futures import ThreadPoolExecutor
_pool=None
def get(x0,y0,w,h):
    global _pool
    need=[(i,j) for i in range(x0//256,(x0+w-1)//256+1) for j in range(y0//256,(y0+h-1)//256+1) if not os.path.exists(f'{T}/{i}-{j}')]
    if need:
        _pool=_pool or ThreadPoolExecutor(6);list(_pool.map(lambda t:tilefile(*t),need))
def area(x0,y0,w,h):
    get(x0,y0,w,h);a=np.zeros((h,w,3),np.uint8)
    for i in range(x0//256,(x0+w-1)//256+1):
        for j in range(y0//256,(y0+h-1)//256+1):
            t=tile(i,j);l,u=i*256-x0,j*256-y0;xs=max(0,l);ys=max(0,u);xe=min(w,l+256);ye=min(h,u+256)
            a[ys:ye,xs:xe]=t[ys-u:ye-u,xs-l:xe-l]
    return a
NOISE=np.random.default_rng(1).random((2900,2900),dtype=np.float32)*.06  # flat ground matches nothing
def ink(a,blue):
    return ink0(a,blue)+NOISE[:a.shape[0],:a.shape[1]]
def ink0(a,blue):
    a=a.astype(np.float32);r,g,b=a[...,0],a[...,1],a[...,2]
    if blue: return np.clip((b-r-45)/110,0,1)          # over bush the blue goes teal, still far from red
    return np.clip((150-a.max(2))/110,0,1)
@functools.lru_cache(400)
def font(face,size4): return ImageFont.truetype(LS+face+'.ttf',size4)
@functools.lru_cache(3000)
def draw(lines,face,narrow,size,turn,align):
    """The name as printed, in Z15 pixels: (template, box w, box h) before turning."""
    q=4;f=font(face,round(size*q));lh=size*q*1.08
    ws=[f.getlength(s) for s in lines];W=max(ws);H=lh*(len(lines)-1)+size*q*1.0
    im=Image.new('L',(int(W+8*q),int(H+8*q)));d=ImageDraw.Draw(im)
    for i,(s,w) in enumerate(zip(lines,ws)): d.text((4*q+{'c':(W-w)/2,'l':0,'r':W-w}[align],4*q+lh*i-size*q*.06),s,fill=255,font=f)
    sx=(.82 if narrow else 1)/q
    im=im.resize((max(4,round(im.width*sx)),max(4,round(im.height/q))),Image.LANCZOS)
    if abs(turn)>.3: im=im.rotate(-turn,expand=True,resample=Image.BICUBIC)
    return np.asarray(im).astype(np.float32)/255,W*sx,H/q
def splits(name,most=3):
    w=name.split(' ');out=[(name,)]
    if most>1 and len(w)>1: out+=[(' '.join(w[:i]),' '.join(w[i:])) for i in range(1,len(w))]
    if most>2 and len(w)>2: out+=[(' '.join(w[:i]),' '.join(w[i:j]),' '.join(w[j:])) for i in range(1,len(w)-1) for j in range(i+1,len(w))]
    return out[:9]
def search(name,px,py,blue,face,narrow,sizes,reach,turns=(0,),most=3,upper=False,I=None):
    """Best place for the name round (px,py), Z15 pixels: dict or None."""
    lon=px/(N*256)*360-180;lat=math.degrees(math.atan(math.sinh(math.pi*(1-2*py/(N*256)))))
    tilt=(lon-173)*math.sin(math.radians(lat))  # Topo50's grid north against this map's; clockwise positive
    x0,y0=int(px-reach),int(py-reach)
    if I is None: I=cv2.GaussianBlur(ink(area(x0,y0,2*reach,2*reach),blue),(0,0),.6)
    if upper: name=name.upper()
    small=cv2.resize(I,None,fx=.5,fy=.5,interpolation=cv2.INTER_AREA);C=[]
    for lines in splits(name,most):
        for s in sizes:
            for t in turns:
                for al in ('c',):
                    m,_,_=draw(lines,face,narrow,s,round(t+tilt,1),al);k=cv2.resize(m,None,fx=.5,fy=.5,interpolation=cv2.INTER_AREA)
                    if k.shape[0]>=small.shape[0] or k.shape[1]>=small.shape[1] or k.shape[1]<6: continue
                    r=cv2.matchTemplate(small,k,cv2.TM_CCOEFF_NORMED);_,v,_,p=cv2.minMaxLoc(r);C.append((v,lines,s,t,al,p))
    C.sort(key=lambda c:-c[0]);best=None
    C=[(v,l,s,t,a2,p) for v,l,s,t,_,p in C[:4] for a2 in (('c',) if len(l)==1 else ('c','l','r'))]
    for v,lines,s,t,al,p in C:
        for s2 in (s*.97,s,s*1.03):
          for t2 in ((t,) if len(turns)==1 else (t-2,t,t+2)):
            m,w,h=draw(lines,face,narrow,round(s2,2),round(t2+tilt,1),al);X,Y=max(0,2*p[0]-6),max(0,2*p[1]-6)
            a=I[Y:Y+m.shape[0]+14,X:X+m.shape[1]+14]
            if a.shape[0]<m.shape[0] or a.shape[1]<m.shape[1]: continue
            r=cv2.matchTemplate(a,cv2.GaussianBlur(m,(0,0),.6),cv2.TM_CCOEFF_NORMED);_,v2,_,q=cv2.minMaxLoc(r)
            if not best or v2>best['v']: best=dict(v=float(v2),lines=lines,size=float(s2),turn=float(t2+tilt),al=al,x=x0+X+q[0]+m.shape[1]/2,y=y0+Y+q[1]+m.shape[0]/2,w=float(w),h=float(h))
    return best
def px(lon,lat): return (lon+180)/360*N*256,(1-math.asinh(math.tan(math.radians(lat)))/math.pi)/2*N*256
