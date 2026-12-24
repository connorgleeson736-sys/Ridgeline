"""Which of the print's nine shapes each rock outcrop is: outcrops.pkl. After outcrops_find.py."""
import collections
import reefs as T,pickle,sys,numpy as np,cv2,time,random
from multiprocessing import Pool
R=48
def win(j):
    X,Y=j;x0,y0=round(X)-R-3,round(Y)-R-3;S=2*R+6;A=np.zeros((S,S,3),np.uint8)
    need=[(i,k) for i in range(x0//256,(x0+S-1)//256+1) for k in range(y0//256,(y0+S-1)//256+1)]
    for (i,k),im in zip(need,T.ex.map(lambda q:T.tile(*q),need)):
        a,b=max(x0,i*256),max(y0,k*256);c,d=min(x0+S,i*256+256),min(y0+S,k*256+256)
        A[b-y0:d-y0,a-x0:c-x0]=im[b-k*256:d-k*256,a-i*256:c-i*256]
    return j,np.clip((160.-A.max(2))/110,0,1).astype(np.float32)
def many(q): return [win(j) for j in q]
def jobs():
    D=pickle.load(open('crops.pkl','rb'));return [(t[0]*1024+c[0]/4,t[1]*1024+c[1]/4) for t,v in D.items() for c in v or []]
from forms import FORMS
from multiprocessing import Pool
def stamp(f):
    m=np.zeros((768,768),np.uint8)
    for l in f: cv2.polylines(m,[np.int32((np.array(l)+48)*8*16)],False,255,20,cv2.LINE_AA,4)
    m=cv2.resize(m,(96,96),interpolation=cv2.INTER_AREA);return cv2.GaussianBlur(m.astype(np.float32)/255,(0,0),.8)
S={k:stamp(f) for k,f in FORMS.items()}
def box(k):
    y,x=np.nonzero(S[k]>.1);return max(0,y.min()-3),min(96,y.max()+4),max(0,x.min()-3),min(96,x.max()+4)
B={k:box(k) for k in S}
def which(w):
    im=cv2.GaussianBlur(w,(0,0),.8);best=(0,None,0,0)
    for k in S:
        a,b,c,d=B[k];r=cv2.matchTemplate(im[a:b+6,c:d+6],S[k][a:b,c:d],cv2.TM_CCOEFF_NORMED);_,v,_,p=cv2.minMaxLoc(r)
        if v>best[0]: best=(v,k,p[0]-3,p[1]-3)
    return best
def go(q): return [(j,which(w)) for j,w in many(q)]
if __name__=='__main__':
    J=jobs();
    if len(sys.argv)>1: J=J[::max(1,len(J)//int(sys.argv[1]))]
    t=time.time()
    with Pool(4) as p: R_=[r for q in p.imap_unordered(go,[J[i::60] for i in range(60)]) for r in q]
    pickle.dump(R_,open('outcrops.pkl','wb'));print(len(R_),collections.Counter(r[1][1] for r in R_),np.percentile([r[1][0] for r in R_],[1,5,10,25,50]),round(time.time()-t))
