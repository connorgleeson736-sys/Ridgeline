import json,math,collections,re
def boxes(path):
    """The other names read off the print (huts, hills…), to keep track words off them."""
    G=collections.defaultdict(list)
    for l in open(path):
        r=json.loads(l);b=r[6]
        if b and b.get('v',0)>=.6 and r[0]!='g' or b and b.get('v',0)>=.72: G[(int(b['x']//256),int(b['y']//256))].append((b['x'],b['y'],b['w'],b['h'],math.radians(b['turn'] if b.get('turned') else 0),b['v'],r[2]))
    return G
def inside(x,y,b,pad=0):
    dx,dy=x-b[0],y-b[1];c,s=math.cos(b[4]),math.sin(b[4]);return abs(dx*c+dy*s)<b[2]/2+pad and abs(-dx*s+dy*c)<b[3]/2+pad
def pick(rows,G,alone=.58,kin=.54):
    rows=[r for r in rows if len(r)>3 and r[0]!='ERR']
    rows=[r for r in rows if not any(inside(r[3],r[4],b) and b[5]>r[2]-.05 for i in(-1,0,1) for j in(-1,0,1) for b in G.get((int(r[3]//256)+i,int(r[4]//256)+j),()))]
    by=collections.defaultdict(list)
    for r in rows: by[r[0]].append(r)
    S=[]
    for n,L in by.items():
        W=[w for w in dict.fromkeys(re.split(r'[ /]+',n)) if len(w)>2]
        for r in L:
            need=.66 if len(r[1])<=3 else .62 if len(r[1])==4 else alone
            # Its neighbours in the name, in their order, near it along the line.
            i=W.index(r[1]);near=0
            for q in L:
                j=W.index(q[1])
                if abs(i-j)!=1 or q[2]<.52: continue
                d=math.hypot(q[3]-r[3],q[4]-r[4]);a,b=(r,q) if i<j else (q,r);u=((b[3]-a[3])*math.cos(math.radians(a[7]))+(b[4]-a[4])*math.sin(math.radians(a[7])))/max(d,1)
                if (r[5]+q[5])*.45<d<420 and u>.55: near=max(near,q[2])
            if r[2]>=need or near and r[2]>=kin+(.05 if len(r[1])<5 else 0): S.append((r[2]+.12*(near>0),r))
    S.sort(key=lambda s:-s[0]);o=[];C=collections.defaultdict(list)
    for v,r in S:
        c=(int(r[3]//256),int(r[4]//256))
        if any(math.hypot(r[3]-q[3],r[4]-q[4])<(r[5]+q[5])*.36 for i in(-1,0,1) for j in(-1,0,1) for q in C[(c[0]+i,c[1]+j)]): continue
        C[c].append(r);o.append(r)
    return o
