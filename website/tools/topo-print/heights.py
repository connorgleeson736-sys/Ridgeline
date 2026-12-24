"""Where the print has heights, trig names and words for buildings (Sch, Camp): heights.out."""
from match import *
from multiprocessing import Pool
import time
USES={'camp':'Camp','fire lookout':'Fire lookout','hospital':'Hosp','school':'Sch','substation':'Substn','marae':'Marae','mill':'Mill','water treatment plant':'Water treatment plant','church':'Ch'}
def go(p):
    k,a,e,x,y=p;lat=math.degrees(math.atan(math.sinh(math.pi*(1-2*y/(N*256)))));q=1/math.cos(math.radians(lat));out=[]
    R=110;I=cv2.GaussianBlur(ink(area(int(x-R),int(y-R),2*R,2*R),0),(0,0),.6)
    jobs=[(USES[a],'Regular',21.2,'b')] if k=='u' else ([(str(round(float(a))),'Italic',s,'h') for s in (24.5,)] if k=='h' and a is not None else [])
    if k=='t': jobs=([(str(round(float(e))),'Italic',24.5,'h')] if e else [])+([(a,'Italic',21.2,'t')] if a else [])
    for t,f,s,c in jobs:
        try: r=search(t,x,y,0,f,True,[round(q*s,2),round(q*s*1.05,2)],R,I=I,most=2)
        except Exception: r=None
        out.append([c,a if k=='u' else k,t,x,y,0,r])
    return out
if __name__=='__main__':
    P=json.load(open('points.json'));P.sort(key=lambda p:(int(p[4]//4096),p[3]));print(len(P))
    import sys
    if len(sys.argv)>1:
        X,Y=px(float(sys.argv[2]),float(sys.argv[1]));P=[p for p in P if abs(p[3]-X)<2600 and abs(p[4]-Y)<2600];print(len(P))
    had={(json.loads(l)[3],json.loads(l)[4]) for l in open('heights.out') if l.endswith(']\n')} if len(sys.argv)<2 else set()
    P=[p for p in P if (p[3],p[4]) not in had and not(p[0]=='h' and p[1] is None)];print('left',len(P),flush=True)
    t=time.time()
    with Pool(12) as p,open(sys.argv[3]+'/heights.out' if len(sys.argv)>3 else 'heights.out','w' if len(sys.argv)>3 else 'a') as o:
        for i,r in enumerate(p.imap_unordered(go,P,chunksize=50)):
            for a in r:o.write(json.dumps(a,ensure_ascii=False)+'\n')
            if i%2000==0:print(i,round(time.time()-t),flush=True);o.flush()
