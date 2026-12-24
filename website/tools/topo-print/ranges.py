"""Ranges, whose names are printed over them in spaced capitals, often more than once: rng.out, for
each word its places [score, size, spacing, slope, x, y, width], best first."""
from match import *
import sys,csv,io,time
from multiprocessing import Pool
@functools.lru_cache(200)
def base(word,size,gap):
    q=2;f=font('Italic',round(size*q));w=[f.getlength(c) for c in word];W=sum(w)+gap*size*q*(len(word)-1)
    im=Image.new('L',(int(W+8*q),int(size*q*1.1+6*q)));d=ImageDraw.Draw(im);x=4*q
    for c,a in zip(word,w): d.text((x,2*q),c,fill=255,font=f);x+=a+gap*size*q
    return im,W/q,q
def make(word,size,gap,turn,scale):
    im,W,q=base(word,size,gap);im=im.rotate(-turn,expand=True,resample=Image.BICUBIC)
    return np.asarray(im.resize((max(3,round(im.width*scale/q)),max(3,round(im.height*scale/q))),Image.LANCZOS)).astype(np.float32)/255,W
def word(wd,I,q,sizes):
    s4=cv2.resize(I,None,fx=.25,fy=.25,interpolation=cv2.INTER_AREA);C=[]
    for sz in sizes:
        for gap in (.15,.3,.5,.75,1.05,1.4,1.8):
            for t in range(-88,92,5):
                m,_=make(wd,round(sz*q,1),gap,t,.25)
                if m.shape[0]>=s4.shape[0] or m.shape[1]>=s4.shape[1]: continue
                r=cv2.matchTemplate(s4,m,cv2.TM_CCOEFF_NORMED);
                for _ in range(3):
                    _,v,_,p=cv2.minMaxLoc(r)
                    if v<.3: break
                    C.append((v,sz,gap,t,4*(p[0]+m.shape[1]/2),4*(p[1]+m.shape[0]/2)));cv2.circle(r,p,25,-1,-1)
    C.sort(reverse=True);out=[];K=[]
    for c in C:  # the two best guesses at each place
        if sum(math.hypot(c[4]-k[4],c[5]-k[5])<50 for k in K)<2: K.append(c)
        if len(K)>=14: break
    for v,sz,gap,t,x,y in K:
        b=(0,)
        for g in (gap*.85,gap*.93,gap,gap*1.08,gap*1.17):
            for tt in (t-3,t,t+3):
                m,W=make(wd,round(sz*q,1),round(g,3),tt,.5)
                h=half(I);a,c=m.shape;X=int(x/2-c/2)-8;Y=int(y/2-a/2)-8;X=max(0,X);Y=max(0,Y);z=h[Y:Y+a+16,X:X+c+16]
                if z.shape[0]<a or z.shape[1]<c: continue
                r=cv2.matchTemplate(z,m,cv2.TM_CCOEFF_NORMED);_,v2,_,p=cv2.minMaxLoc(r)
                if v2>b[0]: b=(float(v2),sz,round(g,2),tt,2*(X+p[0]+c/2),2*(Y+p[1]+a/2),W)
        if len(b)>1: out.append(b)
    out.sort(reverse=True);best=[]
    for b in out:
        if b[0]>.4 and all(math.hypot(b[4]-k[4],b[5]-k[5])>70 for k in best): best.append(b)
    return best[:6]
_h=[None,None]
def half(I):
    if _h[0] is not I: _h[0]=I;_h[1]=cv2.resize(I,None,fx=.5,fy=.5,interpolation=cv2.INTER_AREA)
    return _h[1]
def go(j):
    n,x,y=j[:3];R=j[3] if len(j)>3 else 1100
    lat=math.degrees(math.atan(math.sinh(math.pi*(1-2*y/(N*256)))));q=1/math.cos(math.radians(lat))
    I=cv2.GaussianBlur(ink(area(int(x-R),int(y-R),2*R,2*R),0),(0,0),.6);out=[]
    for w in n.upper().split(' '):
        t=time.time();b=word(w,I,q,(21.2,25,29,33.5)) if len(w)>2 else None
        out.append((w,[[round(b[0],3),b[1],b[2],b[3],round(x-R+b[4]),round(y-R+b[5]),round(b[6])] for b in b or []],round(time.time()-t,1)))
    return n,x,y,out
if __name__=='__main__':
    G=sorted([(g[2],*px(g[0],g[1]),1400) for g in json.load(open('gaznames.json')) if g[3]==2],key=lambda g:g[2])
    done={json.loads(l)[0:3].__repr__() for l in open('rng.out')} if os.path.exists('rng.out') else set()
    G=[g for g in G if list(g[:3]).__repr__() not in done];print(len(G),flush=True)
    with Pool(4) as p,open('rng.out','a') as o:
        for i,r in enumerate(p.imap_unordered(go,G)):
            o.write(json.dumps(r,ensure_ascii=False)+'\n');o.flush()
