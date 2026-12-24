"""Topo50's own reef strokes, traced off the printed map (zoom 16) as lines: strokes.pkl. After reefs_find.py."""
import io,os,json,math,pickle,sys,threading,time,collections,requests
import numpy as np, cv2
from PIL import Image
from skimage.morphology import skeletonize
from concurrent.futures import ThreadPoolExecutor
K=os.environ['LINZ_API_KEY'];Z=16;cv2.setNumThreads(1);L=threading.local()
def tile(x,y):
    s=getattr(L,'s',None) or requests.Session();L.s=s
    for k in range(4):
        try:
            r=s.get(f'https://basemaps.linz.govt.nz/v1/tiles/nz-topo50-new-zealand-mainland-gridless/WebMercatorQuad/{Z}/{x}/{y}.webp',params={'api':K},timeout=20)
            if r.status_code==200: return np.asarray(Image.open(io.BytesIO(r.content)).convert('RGB'))
            if r.status_code in(204,404): break
        except Exception: pass
        time.sleep(1+k)
    return np.full((256,256,3),255,np.uint8)
ex=ThreadPoolExecutor(12)
def rings(g):
    c=g['coordinates'];return c if g['type']=='Polygon' else [r for p in c for r in p]
def mask(gs,size,off,scale):
    m=np.zeros((size,size),np.uint8)
    for g in gs:
        polys=[g['coordinates']] if g['type']=='Polygon' else g['coordinates']
        for p in polys: cv2.fillPoly(m,[np.round((np.array(r,float)*scale+off)*16).astype(np.int32) for r in p],255,shift=4)
    return m
def lines(sk):
    """The skeleton's branches as pixel paths."""
    P={(int(a),int(b)) for a,b in zip(*np.nonzero(sk))};N8=[(-1,0),(1,0),(0,-1),(0,1),(-1,-1),(-1,1),(1,-1),(1,1)]
    def nb(p):
        o=[(p[0]+a,p[1]+b) for a,b in N8 if (p[0]+a,p[1]+b) in P]
        # a diagonal step beside a straight one is the same way
        return [q for q in o if q[0]==p[0] or q[1]==p[1] or not((q[0],p[1]) in P or (p[0],q[1]) in P)]
    deg={p:nb(p) for p in P};seen=set();out=[]
    def walk(p,q):
        path=[p,q];seen.add((p,q));seen.add((q,p))
        while len(deg[q])==2:
            r=[t for t in deg[q] if t!=path[-2]]
            if not r or (q,r[0]) in seen: break
            seen.add((q,r[0]));seen.add((r[0],q));path.append(r[0]);q=r[0]
            if q==path[0]: break
        out.append(path)
    for p in P:
        if len(deg[p])!=2:
            for q in deg[p]:
                if (p,q) not in seen: walk(p,q)
    for p in P:
        for q in deg[p]:
            if (p,q) not in seen: walk(p,q)
    return out
NAMES=None
def names():
    """Where black names are printed (zoom-16 pixels), by 1024-pixel square."""
    global NAMES
    if NAMES is None:
        NAMES=collections.defaultdict(list)
        for f in('names.out','heights.out'):
            for l in open(f):
                if not l.endswith(']\n'): continue
                r=json.loads(l);b=r[6]
                if not b or r[5] or b['v']<(.5 if f[0]=='n' else .36): continue
                e=(b['x']*2+(b['w']*.35 if r[0]=='t' else 0),b['y']*2,b['w']*(1.35 if r[0]=='t' else 1)+4,b['h']+4,b['turn'])  # a trig's height has an m after it
                for i in range(int(e[0]-e[2])//1024,int(e[0]+e[2])//1024+1):
                    for j in range(int(e[1]-e[2])//1024,int(e[1]+e[2])//1024+1): NAMES[(i,j)].append(e)
    return NAMES
def go(t):
    x,y,reef,shore=t;M=48;S=1024+2*M;tx,ty=x*4,y*4   # a zoom-14 tile and a margin
    A=np.zeros((1536,1536,3),np.uint8)
    for (i,j),im in zip([(i,j) for i in range(-1,5) for j in range(-1,5)],ex.map(lambda q:tile(*q),[(tx+i,ty+j) for i in range(-1,5) for j in range(-1,5)])): A[(j+1)*256:(j+2)*256,(i+1)*256:(i+2)*256]=im
    A=A[256-M:256+1024+M,256-M:256+1024+M]
    rk=mask(reef,S,M,1024/4096);k=lambda n:cv2.getStructuringElement(cv2.MORPH_ELLIPSE,(n,n))
    near=cv2.dilate(rk,k(25))>0;land=cv2.erode(mask(shore,S,M,1024/4096),k(7))>0
    ink=(A.max(2)<125).astype(np.uint8)
    blob=cv2.dilate(cv2.morphologyEx(ink,cv2.MORPH_OPEN,k(15)),k(5));ink[blob>0]=0     # what is solid
    for i in {tx//4,(tx+3)//4}:
        for ex_,ey,w,h,turn in names().get((x,y),[]):
            c=cv2.boxPoints(((ex_-tx*256+M,ey-ty*256+M),(w*2,h*2),turn));cv2.fillPoly(ink,[np.round(c).astype(np.int32)],0)
        break
    # Letters and ticks that start on land go whole.
    n,lab,st,_=cv2.connectedComponentsWithStats(ink,connectivity=8);on=np.bincount(lab[land],minlength=n)
    small=np.nonzero((np.maximum(st[:,2],st[:,3])<48)&(on>.3*st[:,4]))[0];ink[np.isin(lab,small[small>0])]=0
    ink[~near|land]=0
    n,lab,st,_=cv2.connectedComponentsWithStats(ink,connectivity=8)
    for i in range(1,n):
        w,h,a=st[i,2:5]
        if a<26 or max(w,h)<=17 and a>.55*w*h: ink[lab==i]=0     # specks and rocks
    out=[]
    for p in lines(skeletonize(ink>0)):
        a=np.array([(q[1],q[0]) for q in p],np.float32)
        if len(a)<3: continue
        mid=a[len(a)//2]-M
        if not(0<=mid[0]<1024 and 0<=mid[1]<1024): continue
        b=cv2.approxPolyDP(a.reshape(-1,1,2),1.1,False).reshape(-1,2)
        out.append([[round(float(u)-M+.5+x*1024,1),round(float(v)-M+.5+y*1024,1)] for u,v in b])
    return out

def many(q):
    r=[]
    for t in q:
        try: r.append((t[0],t[1],go(t)))
        except Exception as e: r.append((t[0],t[1],None))
    return r
if __name__=='__main__':
    from multiprocessing import Pool
    R=pickle.load(open('reefs.pkl','rb'));done={}
    if os.path.exists('strokes.pkl'): done={k:v for k,v in pickle.load(open('strokes.pkl','rb')).items() if v is not None}
    R=[t for t in R if (t[0],t[1]) not in done];t0=time.time();print(len(R),'to do',flush=True)
    n=len(R)//20+1
    with Pool(4) as p:
        for i,q in enumerate(p.imap_unordered(many,[R[j::n] for j in range(n)])):
            for x,y,l in q: done[(x,y)]=l
            if i%5==4: pickle.dump(done,open('strokes.pkl','wb'));print((i+1)*20,round(time.time()-t0),flush=True)
    pickle.dump(done,open('strokes.pkl','wb'));print('done',len(done),'failed',sum(v is None for v in done.values()),'lines',sum(len(v or []) for v in done.values()),'points',sum(len(l) for v in done.values() for l in v or []),round(time.time()-t0),flush=True)
