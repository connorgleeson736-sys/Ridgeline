# Extra ground. With a patch: a finer photograph inside a region, {"n","of","lon","lat","km","az","ez","as"}; then gap.py <data>/geo <n>.
# Without: the pull-back photographs and every DOC hut.   LINZ_API_KEY=… python3 tools/patch.py <data>/geo ['{...}']
import sys,json,urllib.request,urllib.parse,concurrent.futures as cf
sys.path.insert(0,sys.argv[0].rsplit('/',1)[0]); import fetch
G=sys.argv[1]
def huts():
    u='https://services1.arcgis.com/3JjYDyG3oajxU6HO/ArcGIS/rest/services/DOC_Huts/FeatureServer/0/query?'; out=[]
    while True:
        r=json.load(urllib.request.urlopen(u+urllib.parse.urlencode(dict(where='1=1',outFields='name',outSR=4326,resultOffset=len(out),f='json')),timeout=40))['features']
        out+=[[round(f['geometry']['x'],4),round(f['geometry']['y'],4)] for f in r if f.get('geometry')]
        if len(r)<1000: break
    json.dump(out,open(f'{G}/huts.json','w')); print('huts',len(out))
if len(sys.argv)>2:
    R=json.loads(sys.argv[2]); json.dump(R,open(f"{G}/{R['n']}.json",'w')); fetch.grab('aerial',R['lon'],R['lat'],R['km'],R['az'],R['as'],R['n']+'_aer')
else:
    with cf.ThreadPoolExecutor(3) as ex:
        for x in [ex.submit(fetch.grab,'aerial',173.0,-41.0,2600,9,8192,'nz_aer'),ex.submit(fetch.grab,'aerial',168.7,-44.42,420,11,8192,'south_aer'),ex.submit(huts)]: x.result()
