"""Every name's place on the printed map: names.out, a JSON line each. With LAT LON FOLDER: just those round a place, into the folder."""
from match import *
from multiprocessing import Pool
import csv,io,re,sys,time
TN=json.load(open('tilenames.json'))
BUILD={'homestead','hut','marae','hall','lodge','bivouac','shelter','camp','church','prison','substation','power generation','energy facility','stamping battery','university','polytechnic','museum','observatory','golf_course','mill'}
S,M,L=21.2,24.5,28.5
WET=set('Lake|Lagoon|Glacier|Ice Feature|Snowfield|Neve|Waterfall|Bay|Sound|Inlet|Harbour|Estuary|Channel|Rapid|Spring|Swamp|Wetland|Bend|Reach|Fiord|Strait|Passage|Cove|Arm'.split('|'))
HILL=set('Mountain|Volcano|Peak|Hill|Knoll|Saddle|Pass|Spur|Ridge'.split('|'))
TURN={'Glacier','Ridge','Spur','Range','Valley','Gorge','Canyon','Basin','Beach','Peninsula','Point','Arm','Sound','Channel','Reach','Fiord','Passage','Saddle','Pass','Plateau','Neve','Snowfield','Inlet','Cirque','Flat','Harbour','Bay','Cliff','Bluff'}
J=[]
for ln,k,n,x0,y0,x1,y1 in TN:
    P=((x0+x1)/2*N*256,(y0+y1)/2*N*256);reach=min(420,200+int(max(x1-x0,y1-y0)*N*128))
    if k in BUILD: J.append(('b',k,n,*P,0,[('Regular',True)],[S,20.4],200,()))
    elif k in('locality','suburb','village'): J.append(('p',k,n,*P,0,[('Regular',True),('Bold',True)],[24.9,26.4,28.6,30.2],240,()))
    elif k in('town','city'): J.append(('p',k,n,*P,0,[('Bold',True)],[28.4,30.4,33,36,40,45,50],320,()))
    elif ln=='water_polygons' and k in('lake','reef') or k=='swamp': J.append(('w',k,n,*P,1,[('Italic',False)],[S,M,L,33],reach,range(-84,90,12)))
G=json.load(open('gaznames.json'));T={}
for r in csv.DictReader(io.StringIO(open('gaz.csv',encoding='utf-8-sig').read())):
    try: T[(round(float(r['crd_longitude']),5),round(float(r['crd_latitude']),5))]=r['feat_type']
    except ValueError: pass
for lon,lat,n,r,w in G:
    t=T.get((lon,lat),'?')
    J.append(('g',t,n,*px(lon,lat),w,[('Italic',True)] if t in HILL else [('Italic',False)],[M,S,L] if t in HILL else [S,M,L],420 if t in('Glacier','Valley','Range','Sound','Bay','Harbour') else 280,range(-84,90,6) if t in TURN else ()))
def go(j):
    src,k,n,x,y,blue,faces,sizes,reach,turns=j
    try:
        lat=math.degrees(math.atan(math.sinh(math.pi*(1-2*y/(N*256)))));q=1/math.cos(math.radians(lat));b=None
        I=cv2.GaussianBlur(ink(area(int(x-reach),int(y-reach),2*reach,2*reach),blue),(0,0),.6);names=[n]
        if ' / ' in n: names.append(n.split(' / ')[0])
        if '/' in n and ' / ' not in n: names.append(n.replace('/',' / '))
        for nm in names:
            nm=nm.replace('Mount ','Mt ')
            for f,nar in faces:
                r=search(nm,x,y,blue,f,nar,[round(q*s,2) for s in sizes],reach,I=I)
                if r and (not b or r['v']>b['v']): b={**r,'face':f}
            if turns and (not b or b['v']<.6):
                f,nar=faces[0]
                r=search(nm,x,y,blue,f,nar,[round(q*s,2) for s in sizes],reach,turns=turns,most=1,I=I)
                if r and (not b or r['v']>b['v']+.03): b={**r,'face':f,'turned':1}
        if b: b['base']=round(b['size']/q,1)
        return [src,k,n,x,y,blue,b]
    except Exception as e: return [src,k,n,x,y,blue,{'v':0,'err':repr(e)[:80]}]
if __name__=='__main__':
    J.sort(key=lambda j:(int(j[4]//4096),int(j[3]//2048)));done=set()
    if len(sys.argv)<4 and os.path.exists('names.out'):
        for l in open('names.out'):
            r=json.loads(l);done.add((r[0],r[1],r[2],r[3]))
    J=[j for j in J if (j[0],j[1],j[2],j[3]) not in done];print(len(J),flush=True)
    OUT='names.out'
    if len(sys.argv)>3:
        X,Y=px(float(sys.argv[2]),float(sys.argv[1]));OUT=sys.argv[3]+'/names.out';os.makedirs(sys.argv[3],exist_ok=True);J=[j for j in J if abs(j[3]-X)<2600 and abs(j[4]-Y)<2600];print(len(J))
    t=time.time()
    with Pool(4) as p,open(OUT,'a') as o:
        for i,r in enumerate(p.imap(go,J,chunksize=40)):
            o.write(json.dumps(r,ensure_ascii=False)+'\n')
            if i%200==0: o.flush();print(i,round(time.time()-t),flush=True)
