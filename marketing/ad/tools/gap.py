# Esri World Imagery inside the app's own gap outlines, LINZ outside; seams colour-matched and feathered.
import sys,json,math,io,glob,urllib.request,concurrent.futures as cf,numpy as np
from PIL import Image,ImageDraw,ImageFilter,ImageChops
Image.MAX_IMAGE_PIXELS=None
sys.path.insert(0,sys.argv[0].rsplit('/',1)[0]); G=sys.argv[1]; n=sys.argv[2]
R=json.load(open(f'{G}/{n}.json')); E='https://services.arcgisonline.com/ArcGIS/rest/services/World_Imagery/MapServer/tile/{z}/{y}/{x}'
def px(lo,la,z):
    N=256*2**z; return (lo+180)/360*N,(1-math.asinh(math.tan(math.radians(la)))/math.pi)/2*N
rings=json.load(open(glob.glob('/home/user/Ridgeline/public/assets/imagery-boundary-v5/*.geojson')[0]))['features'][0]['geometry']['coordinates']
closed=sum(r[0]==r[-1] for r in rings)
def mask(km,size):
    cx,cy=px(R['lon'],R['lat'],13); m=156543.03392*math.cos(math.radians(R['lat']))/2**13/1000
    M=Image.new('1',(size,size))
    for r in rings:
        q=[(((px(*c[:2],13)[0]-cx)*m/km+.5)*size,((px(*c[:2],13)[1]-cy)*m/km+.5)*size) for c in r]
        if max(a for a,_ in q)<0 or min(a for a,_ in q)>size or max(b for _,b in q)<0 or min(b for _,b in q)>size: continue
        L=Image.new('1',(size,size)); ImageDraw.Draw(L).polygon(q,fill=1); M=ImageChops.logical_xor(M,L)
    return M.convert('L')
def fetch(u):
    for _ in range(3):
        try: return Image.open(io.BytesIO(urllib.request.urlopen(u,timeout=25).read())).convert('RGB')
        except Exception as e: err=e
    return None
def fill(kind,km,z,size):
    f=f'{G}/{n}_{kind}.jpg'; base=Image.open(f).convert('RGB'); M=mask(km,size); a=np.asarray(M)
    share=a.mean()/255
    if share<.0005: print(n,kind,'no gap'); return
    cx,cy=px(R['lon'],R['lat'],z); mpp=156543.03392*math.cos(math.radians(R['lat']))/2**z; h=km*500/mpp; x0,y0=cx-h,cy-h; k=size/(2*h)
    im=Image.new('RGB',(size,size)); jobs=[]
    for tx in range(int(x0//256),int((cx+h)//256)+1):
        for ty in range(int(y0//256),int((cy+h)//256)+1):
            b=[round(v) for v in((tx*256-x0)*k,(ty*256-y0)*k,((tx+1)*256-x0)*k,((ty+1)*256-y0)*k)]
            c=a[max(0,b[1]-20):max(0,b[3]+20),max(0,b[0]-20):max(0,b[2]+20)]
            if c.size and c.max()>0: jobs.append((tx,ty,b))
    miss=0
    with cf.ThreadPoolExecutor(12) as ex:
        for (tx,ty,b),t in zip(jobs,ex.map(lambda j:fetch(E.format(z=z,x=j[0],y=j[1])),jobs)):
            if t is None: miss+=1; continue
            im.paste(t.resize((b[2]-b[0],b[3]-b[1]),Image.LANCZOS),(b[0],b[1]))
    I=np.asarray(im).astype(np.float32); B=np.asarray(base).astype(np.float32)
    # Match Esri to the LINZ photography just outside the seam: each side of it, snow apart (its own white).
    s=max(1,size//512); m2=np.asarray(M.resize((512,512),Image.BILINEAR))
    near=lambda q:np.asarray(Image.fromarray(q).filter(ImageFilter.MaxFilter(61)))
    out=near((m2<8).astype(np.uint8)*255)>0; inn=near((m2>247).astype(np.uint8)*255)>0
    i2,b2=I[::s,::s][:512,:512],B[::s,::s][:512,:512]
    A=(m2>247)&out&(i2.mean(2)<170); Bz=(m2<8)&inn&(b2.mean(2)<170)
    if A.sum()>200 and Bz.sum()>200:
        for c in range(3):
            g=np.clip(b2[Bz][:,c].std()/max(1,i2[A][:,c].std()),.75,1.35); o=b2[Bz][:,c].mean()-g*i2[A][:,c].mean()
            w=np.clip((215-I[...,c])/60,0,1); I[...,c]=I[...,c]*(1-w)+(I[...,c]*g+o)*w
    w=np.asarray(M.filter(ImageFilter.GaussianBlur(size/340))).astype(np.float32)[...,None]/255
    Image.fromarray(np.clip(B*(1-w)+I*w,0,255).astype(np.uint8)).save(f,quality=92)
    print(n,kind,f'gap {share:.0%}',len(jobs),'Esri tiles, miss',miss,flush=True)
print('rings',len(rings),'closed',closed)
fill('aer',R['km'],R.get('ez',15),R.get('as',4096))
if 'far' not in R:
    # A fine patch inside another region: its detail, that region's colours.
    P=json.load(open(f"{G}/{R['of']}.json")); a=px(R['lon'],R['lat'],13); b=px(P['lon'],P['lat'],13); m=156543.03392*math.cos(math.radians(P['lat']))/2**13/1000
    w=P.get('as',4096); s=w/P['km']; cx,cy=((a[i]-b[i])*m*s+w/2 for i in(0,1)); h=R['km']*s/2*math.cos(math.radians(P['lat']))/math.cos(math.radians(R['lat'])); f=f'{G}/{n}_aer.jpg'
    hd=Image.open(f); lo=Image.open(f"{G}/{R['of']}_aer.jpg").resize((512,512),Image.BILINEAR,box=(cx-h,cy-h,cx+h,cy+h)); q=np.asarray(hd.resize((512,512),Image.BOX)).astype(np.float32)
    d=np.asarray(lo).astype(np.float32)-q; d=np.asarray(Image.fromarray(np.clip(d/2+128,0,255).astype(np.uint8)).filter(ImageFilter.GaussianBlur(9)).resize(hd.size,Image.BICUBIC)).astype(np.float32)*2-256
    Image.fromarray(np.clip(np.asarray(hd).astype(np.float32)+d,0,255).astype(np.uint8)).save(f,quality=93); print(n,'matched to',R['of'],'mean shift',np.abs(d).mean().round(1)); sys.exit()
fs=R.get('fs',2048); fill('faer',R['far'],R.get('fz',11),fs)
# The far ground's colours matched to the near ground's.
near=np.asarray(Image.open(f'{G}/{n}_aer.jpg').resize((512,512))).astype(np.float32); F=np.asarray(Image.open(f'{G}/{n}_faer.jpg')).astype(np.float32)
q=R['km']/R['far']; a,b=int(fs/2*(1-q)),int(fs/2*(1+q)); c0=F[a:b,a:b]
lo=np.percentile(c0,[5,50,95],axis=(0,1)); hi=np.percentile(near,[5,50,95],axis=(0,1))
for c in range(3): F[...,c]=np.interp(F[...,c],[0,*lo[:,c],255],[0,*hi[:,c],255])
Image.fromarray(np.clip(F,0,255).astype(np.uint8)).save(f'{G}/{n}_faer.jpg',quality=92)
