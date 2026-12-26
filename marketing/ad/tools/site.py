# python site.py <site captures dir> <out dir>: the website's own tracks, peaks and route, trimmed for the flight.
import json,sys
A,O=sys.argv[1:3]; L=lambda n:json.load(open(f'{A}/{n}.json'))
seen=set(); T=[]
for f in L('tracks'):
    p,g=f['p'],f['g']
    if p.get('kind')!='track' or p.get('track_use')!='foot': continue
    for c in ([g['coordinates']] if g['type']=='LineString' else g['coordinates']):
        k=str(c[0])+str(c[-1])+str(len(c))
        if len(c)>1 and k not in seen: seen.add(k); T.append([[round(x,6),round(y,6)] for x,y in c])
json.dump(T,open(f'{O}/flight_tracks.json','w')); json.dump(L('peaks'),open(f'{O}/flight_peaks.json','w')); json.dump(L('route'),open(f'{O}/flight_route.json','w')); print(len(T),'tracks')
