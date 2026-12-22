# Extra ground for films/flight.js: a fine patch of the col, hut and summit, the pull-back photographs, and every DOC hut.
# LINZ_API_KEY=… python3 tools/patch.py <data>/geo, then python3 tools/gap.py <data>/geo aspiring-hd
import sys,json,urllib.request,urllib.parse,concurrent.futures as cf
sys.path.insert(0,sys.argv[0].rsplit('/',1)[0]); import fetch
G=sys.argv[1]; R=dict(n='aspiring-hd',of='aspiring',lon=168.709,lat=-44.381,km=7,ez=16); json.dump(R,open(f'{G}/aspiring-hd.json','w'))
def huts():
    u='https://services1.arcgis.com/3JjYDyG3oajxU6HO/ArcGIS/rest/services/DOC_Huts/FeatureServer/0/query?'; out=[]
    while True:
        r=json.load(urllib.request.urlopen(u+urllib.parse.urlencode(dict(where='1=1',outFields='name',outSR=4326,resultOffset=len(out),f='json')),timeout=40))['features']
        out+=[[round(f['geometry']['x'],4),round(f['geometry']['y'],4)] for f in r if f.get('geometry')]
        if len(r)<1000: break
    json.dump(out,open(f'{G}/huts.json','w')); print('huts',len(out))
with cf.ThreadPoolExecutor(4) as ex:
    q=[ex.submit(fetch.grab,'aerial',R['lon'],R['lat'],R['km'],16,4096,'aspiring-hd_aer'),ex.submit(fetch.grab,'aerial',173.0,-41.0,2600,8,4096,'nz_aer'),ex.submit(fetch.grab,'aerial',168.7,-44.42,420,10,3600,'south_aer'),ex.submit(huts)]
    [x.result() for x in q]
