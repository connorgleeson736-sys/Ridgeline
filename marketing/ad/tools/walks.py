# Named DOC walks at full detail (Gillespie Pass Circuit, Hooker Valley, Mueller Hut Route): run inside <data>/geo
import json,gzip,urllib.request,urllib.parse
d=json.load(gzip.open('/home/user/Ridgeline/website/data/walk-pages.json.gz'))
B='https://services1.arcgis.com/3JjYDyG3oajxU6HO/ArcGIS/rest/services/DOC_WebsiteWalkingandTrampingLns_DTO/FeatureServer/0/query?'
for want,out in(('Gillespie Pass Circuit','gillespie'),('Hooker Valley Track','hooker'),('Mueller Hut Route','mueller')):
    ids=[k for k,v in d.items() if want.lower() in v.get('o',{}).get('title','').lower()]
    print(want,ids,[d[k]['o'] for k in ids][:1])
    if not ids: continue
    w=" OR ".join(f"EPISERVERGUID='{i}'" for i in ids)
    r=json.load(urllib.request.urlopen(B+urllib.parse.urlencode(dict(where=w,f='json',outSR=4326,geometryPrecision=6)),timeout=40))
    P=[p for f in r['features'] for p in f['geometry']['paths']]; json.dump(P,open(out+'_paths.json','w'))
    xs=[q[0] for p in P for q in p]; ys=[q[1] for p in P for q in p]
    print(len(P),[len(p) for p in P][:12],min(xs),max(xs),min(ys),max(ys)) if P else print('none')
