# Every DOC walking line in the country, simplified: run inside <data>/geo
import json,urllib.request,urllib.parse,sys,concurrent.futures as cf
B='https://services1.arcgis.com/3JjYDyG3oajxU6HO/ArcGIS/rest/services/'
def q(svc,**p):
    p={'where':'1=1','f':'json','outSR':4326,'geometryPrecision':5,**p}
    return json.load(urllib.request.urlopen(B+svc+'/query?'+urllib.parse.urlencode(p),timeout=40))
W='DOC_WebsiteWalkingandTrampingLns_DTO/FeatureServer/0'
def page(o): return q(W,outFields='*',resultRecordCount=500,resultOffset=o,maxAllowableOffset=0.0015).get('features',[])
n=q(W,returnCountOnly='true')['count']; print('lines',n)
with cf.ThreadPoolExecutor(8) as ex: F=[f for p in ex.map(page,range(0,n,500)) for f in p]
print(len(F),list(F[0]['attributes'].items())[:12])
json.dump([p for f in F for p in f['geometry']['paths']],open('doclines.json','w'))
g=[f for f in F if 'illespie' in json.dumps(f['attributes'])]; print('gillespie',len(g),[f['attributes'] for f in g][:2])
