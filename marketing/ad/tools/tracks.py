# DOC track lines at full detail inside a region's near ground: python3 tracks.py <geo dir> <region>
import sys,json,math,urllib.request,urllib.parse
G,n=sys.argv[1:3]; R=json.load(open(f'{G}/{n}.json')); dy=R['km']/2/111.2; dx=dy/math.cos(math.radians(R['lat']))
Q=dict(where='1=1',geometry=f"{R['lon']-dx},{R['lat']-dy},{R['lon']+dx},{R['lat']+dy}",geometryType='esriGeometryEnvelope',inSR=4326,outSR=4326,geometryPrecision=6,f='json',outFields='DIFFICULTY,EPISERVERGUID')
r=json.load(urllib.request.urlopen('https://services1.arcgis.com/3JjYDyG3oajxU6HO/ArcGIS/rest/services/DOC_WebsiteWalkingandTrampingLns_DTO/FeatureServer/0/query?'+urllib.parse.urlencode(Q),timeout=40))
P=[p for f in r['features'] for p in f['geometry']['paths'] if len(p)>1]; json.dump(P,open(f'{G}/{n}_tracks.json','w')); print(n,len(P),sum(map(len,P)))
