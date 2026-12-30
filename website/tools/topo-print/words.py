"""Each word of every walking track's name where Topo50 prints it: along its own line, at the line's slope. words.out"""
from match import *
from multiprocessing import Pool
import sys,time,re,collections
B=384;M=110;S0=24.5
def norm(t): return (t+90)%180-90
def blocks(R):
    D=collections.defaultdict(list)
    for r in R:
        n,l=r[0],r[3]
        for a,b in zip(l,l[1:]):
            L=math.hypot(b[0]-a[0],b[1]-a[1])
            if not L: continue
            for i in range(max(1,math.ceil(L/12))):
                t=(i+.5)/max(1,math.ceil(L/12));D[n].append((a[0]+(b[0]-a[0])*t,a[1]+(b[1]-a[1])*t,b[0]-a[0],b[1]-a[1]))
    J=[]
    for n,P in D.items():
        C=collections.defaultdict(list)
        for p in P: C[(int(p[0]//B),int(p[1]//B))].append(p)
        for c in C:
            near=[p for i in(-1,0,1) for j in(-1,0,1) for p in C.get((c[0]+i,c[1]+j),())]
            J.append((n,c,near))
    J.sort(key=lambda j:(j[1][0]//8,j[1][1]));return J
def go(j):
    n,c,P=j
    try:
        x0,y0=c[0]*B-M,c[1]*B-M;W=B+2*M;P=np.array(P);lat=math.degrees(math.atan(math.sinh(math.pi*(1-2*(c[1]+.5)*B/(N*256)))));q=1/math.cos(math.radians(lat))
        a=area(x0,y0,W,W);I=cv2.GaussianBlur(ink0(a,0)+NOISE[:W,:W],(0,0),.6);sm=cv2.resize(I,None,fx=.5,fy=.5,interpolation=cv2.INTER_AREA)
        # The line's slope over about a word's length, where it is.
        G=np.arange(0,W,16);out=[];X,Y=P[:,0]-x0,P[:,1]-y0;w8=np.hypot(P[:,2],P[:,3])
        ang=np.arctan2(P[:,3],P[:,2])*2;cs,sn=np.cos(ang),np.sin(ang)
        d2=(X[:,None]-X[None])**2+(Y[:,None]-Y[None])**2;K2=np.exp(-d2/(2*28**2));slope=np.degrees(np.arctan2(K2@sn,K2@cs))/2
        yy,xx=np.mgrid[0:W//2,0:W//2]*2.0
        D=np.full((W//2,W//2),1e9,np.float32);A=np.zeros((W//2,W//2),np.float32)
        gx,gy=xx[::4,::4],yy[::4,::4];dd=(gx[...,None]-X)**2+(gy[...,None]-Y)**2;k=dd.argmin(-1)
        D=cv2.resize(np.sqrt(np.take_along_axis(dd,k[...,None],-1)[...,0]).astype(np.float32),(W//2,W//2));A=np.repeat(np.repeat(slope[k],4,0),4,1)[:W//2,:W//2]
        ok=(D<66)
        for wd in dict.fromkeys(re.split(r'[ /]+',n)):
            if len(wd)<3: continue
            F=[]
            for t in range(-90,90,6):
                sl=ok&(np.abs(norm(A-t))<36)
                if sl.sum()<12: continue
                m,w,h=draw((wd,),'Regular',True,round(S0*q,1),t,'c');kk=cv2.resize(m,None,fx=.5,fy=.5,interpolation=cv2.INTER_AREA);b,e=kk.shape
                r=cv2.matchTemplate(sm,kk,cv2.TM_CCOEFF_NORMED);s=sl[b//2:b//2+r.shape[0],e//2:e//2+r.shape[1]];r=np.where(s,r,-1)
                for _ in range(3):
                    _,v,_,p=cv2.minMaxLoc(r)
                    if v<.33: break
                    F.append((v,t,p[0]*2+m.shape[1]/2,p[1]*2+m.shape[0]/2));r[max(0,p[1]-8):p[1]+9,max(0,p[0]-8):p[0]+9]=-1
            F.sort(reverse=True);G2=[]
            for v,t,x,y in F[:9]:
                best=None
                for s2 in (S0*.97,S0,S0*1.03):
                    for t2 in (t-4,t,t+4):
                        m,w,h=draw((wd,),'Regular',True,round(s2*q,1),t2,'c');u,z=int(x-m.shape[1]/2)-7,int(y-m.shape[0]/2)-7
                        cut=I[max(0,z):z+m.shape[0]+15,max(0,u):u+m.shape[1]+15]
                        if cut.shape[0]<m.shape[0] or cut.shape[1]<m.shape[1]: continue
                        r=cv2.matchTemplate(cut,cv2.GaussianBlur(m,(0,0),.6),cv2.TM_CCOEFF_NORMED);_,v2,_,p=cv2.minMaxLoc(r)
                        if not best or v2>best[0]: best=(v2,max(0,u)+p[0]+m.shape[1]/2,max(0,z)+p[1]+m.shape[0]/2,w,h,t2)
                if best and best[0]>.4 and M<=best[1]<M+B and M<=best[2]<M+B and all(math.hypot(best[1]-g[1],best[2]-g[2])>30 for g in G2): G2.append(best)
            for v,x,y,w,h,t in G2:
                i=((X-x)**2+(Y-y)**2).argmin();out.append([n,wd,round(float(v),3),round(x+x0,1),round(y+y0,1),round(w,1),round(h,1),round(t),round(float(X[i]+x0),1),round(float(Y[i]+y0),1)])
        return out
    except Exception as e: return [['ERR',repr(e)[:100]]]
if __name__=='__main__':
    R=json.load(open(sys.argv[1]));J=blocks(R);O=sys.argv[2]
    if len(sys.argv)>4:
        X,Y=px(float(sys.argv[3]),float(sys.argv[4]));J=[j for j in J if abs((j[1][0]+.5)*B-X)<1200 and abs((j[1][1]+.5)*B-Y)<1200]
    skip=0
    print(len(J),'blocks',flush=True);t=time.time()
    with Pool(4) as p,open(O,'w') as o:
        for i,r in enumerate(p.imap(go,J,chunksize=8)):
            for x in r:o.write(json.dumps(x,ensure_ascii=False)+'\n')
            if i%200==0:o.flush();print(i,round(time.time()-t),flush=True)
