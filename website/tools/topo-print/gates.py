"""Which way each gate stands on the print, and whether red: gates.pkl"""
import reefs_find as reef1,reefs as T,requests,gzip,time,pickle,os,numpy as np,cv2,math,collections
import mapbox_vector_tile as m
from multiprocessing import Pool
from concurrent.futures import ThreadPoolExecutor
def one(t):
    x,y=t;s=getattr(reef1.L,'s',None) or requests.Session();reef1.L.s=s
    for k in range(4):
        try:
            r=s.get(f'https://basemaps.linz.govt.nz/v1/tiles/topographic-v2/WebMercatorQuad/12/{x}/{y}.pbf',params={'api':reef1.K},timeout=25)
            if r.status_code in(200,204,404): break
        except Exception: pass
        time.sleep(1+k)
    b=r.content;b=gzip.decompress(b) if b[:2]==b'\x1f\x8b' else b
    if b'gate' not in b: return []
    d=m.decode(b,default_options={'y_coord_down':True})
    return [(x*4096+c[0]*1,y*4096+c[1]*1) for f in d.get('pois',{'features':[]})['features'] if f['properties'].get('barrier')=='gate' and f['geometry']['type']=='Point' for c in [f['geometry']['coordinates']] if 0<=c[0]<4096 and 0<=c[1]<4096]
def many(q):
    with ThreadPoolExecutor(12) as e: return [g for r in e.map(one,q) for g in r]
R=40
_a=np.radians(np.arange(0,180,3))[:,None,None,None];_o=(np.array([-3,-1.5,0,1.5,3])[:,None]+np.array([0,6,-6]))[None,:,:,None];_t=np.arange(-20,20.5,1)[None,None,None]
IX=np.rint(R+_t*np.cos(_a)-_o*np.sin(_a)).astype(int);IY=np.rint(R+_t*np.sin(_a)+_o*np.cos(_a)).astype(int)
def read(j):
    X,Y=j;x0,y0=int(X)-R,int(Y)-R;A=np.zeros((2*R,2*R,3),np.uint8)
    for i in range(x0//256,(x0+2*R-1)//256+1):
        for k in range(y0//256,(y0+2*R-1)//256+1):
            im=T.tile(i,k);a,b=max(x0,i*256),max(y0,k*256);c,d=min(x0+2*R,i*256+256),min(y0+2*R,k*256+256)
            A[b-y0:d-y0,a-x0:c-x0]=im[b-k*256:d-k*256,a-i*256:c-i*256]
    f=A.astype(np.float32);black=np.clip((130-f.max(2))/70,0,1);red=((f[...,0]>150)&(f[...,1]<118)&(f[...,2]<95)&(f[...,0]-f[...,1]>70)).astype(np.float32);best=(-9,0,0)
    for c,M in enumerate((black,red)):
        M=cv2.GaussianBlur(M,(0,0),.7);g=M[IY,IX].mean(3);q=g[:,:,0]-.5*g[:,:,1]-.5*g[:,:,2];i=np.unravel_index(q.argmax(),q.shape)
        if q[i]>best[0]: best=(float(q[i]),int(i[0])*3,c)
    return j,best
if __name__=='__main__':
    T12=[tuple(t[-2:]) for t in reef1.g.tiles(12)];t0=time.time()
    with Pool(4) as p:
        if not os.path.exists('gates0.pkl'): pickle.dump([g for r in p.imap_unordered(many,[T12[i::200] for i in range(200)]) for g in r],open('gates0.pkl','wb'))
        G=pickle.load(open('gates0.pkl','rb'));G=[(a/4096*4096,b/4096*4096) for a,b in G];print(len(G),round(time.time()-t0),flush=True)
        r=[]
        for i,v in enumerate(p.imap_unordered(read,G,chunksize=8)):
            r.append(v)
            if i%500==0: print(i,round(time.time()-t0),flush=True)
        pickle.dump(r,open('gates.pkl','wb'))
    print(len(r),collections.Counter(b[2] for _,b in r),np.percentile([b[0] for _,b in r],[5,10,25,50,75]),round(time.time()-t0))
