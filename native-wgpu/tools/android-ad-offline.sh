#!/usr/bin/env bash
# Ad footage: the real app's offline download, painted along the Mt Aspiring route by a
# scripted finger, one frame captured per finger step (the emulator's software GPU is too
# slow to screen-record smoothly; frame by frame it is exact). Then Download and its progress.
# Needs a debuggable build (capture mode). Writes $1 (default footage): frames/NNNNN.png,
# frames.txt (frame, time, finger x y, what), diag/*.png, ui/*.xml, logcat.txt.
#   POSE="lon,lat,zoom,bearing,pitch,elevation"  ROUTE=file of "lon,lat,elev;…"
set -uo pipefail
# Every adb call reads no stdin (inside a while-read loop it would eat the loop's input).
adb(){ command adb "$@" </dev/null; }
# From Git Bash on Windows: device paths (/sdcard/...) stay as they are.
export MSYS_NO_PATHCONV=1
PY=python3; python3 -c 1 2>/dev/null || PY=python
OUT="${1:-footage}"; mkdir -p "$OUT/frames" "$OUT/diag" "$OUT/ui"
# The installed build (its id depends on how it was built): asked for, or the one installed.
PKG="${RIDGELINE_PACKAGE:-$(adb shell pm list packages | tr -d '\r' | sed 's/^package://' | grep -E '^(nz\.co\.razorbackmaps|nz\.ridgeline\.nativeapp)' | head -1)}"
echo "package $PKG"
ACTION=nz.ridgeline.nativeapp.CAPTURE
POSE="${POSE:-168.6930,-44.4300,11.1,0,0,900}"
ROUTE="${ROUTE:-$(dirname "$0")/ad-offline-route.txt}"
W=$(adb shell wm size | grep -o '[0-9]*x[0-9]*' | tail -1 | cut -dx -f1); H=$(adb shell wm size | grep -o '[0-9]*x[0-9]*' | tail -1 | cut -dx -f2)
echo "screen ${W}x${H}"
diag(){ adb exec-out screencap -p > "$OUT/diag/$1.png"; echo "diag $1"; }
dump(){ adb shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1; adb pull /sdcard/ui.xml "$OUT/.ui.xml" >/dev/null 2>&1; }
keepui(){ dump; cp "$OUT/.ui.xml" "$OUT/ui/$1.xml" 2>/dev/null; }
find(){ dump; "$PY" -I - "$OUT/.ui.xml" "$1" "$2" "${3:-}" <<'EOF'
import sys,re,xml.etree.ElementTree as T
path,mode,want,box=sys.argv[1:5]
try: root=T.parse(path).getroot()
except Exception: sys.exit(0)
ok={'eq':lambda s:s==want,'starts':lambda s:s.startswith(want),'ends':lambda s:s.endswith(want),'contains':lambda s:want in s}[mode]
for n in root.iter('node'):
    edit=(n.get('class') or '').endswith('EditText')
    for s in (n.get('content-desc') or '','' if edit else n.get('text') or ''):
        if s and ok(s):
            a,b,c,d=map(int,re.findall(r'\d+',n.get('bounds')))
            print(a,b,c,d) if box else print((a+c)//2,(b+d)//2);sys.exit(0)
EOF
}
unstick(){ [ -n "$(find contains "isn't responding")" ] && { local w; w=$(find eq "Wait"); [ -n "$w" ] && { adb shell input tap $w; sleep 1; }; }; }
tapon(){ local p; unstick; for _ in 1 2 3 4 5; do p=$(find "$1" "$2"); [ -n "$p" ] && { adb shell input tap $p; echo "tap $1 $2 at $p"; return 0; }; sleep 1; done; echo "not found: $1 $2"; return 1; }
try(){ local p; p=$(find "$1" "$2"); [ -n "$p" ] && { adb shell input tap $p; echo "tap $1 $2 at $p"; sleep 1; return 0; }; return 1; }
cap(){ adb shell "am broadcast -a $ACTION $*" >/dev/null; }
caplog(){ adb logcat -d -s RazorbackCapture:I | grep -E "$1"; }
N=0
frame(){ adb exec-out screencap -p > "$OUT/frames/$(printf %05d $N).png"; echo "$N $(date +%s.%N) $*" >> "$OUT/frames.txt"; N=$((N+1)); }

adb logcat -c
adb shell am start -W -n "$PKG/nz.ridgeline.nativeapp.MainActivity"
# LINZ imagery only (the ad credits LINZ; no Esri World Imagery in its footage).
sleep 4; cap --es path noesri
sleep 26; diag 01-start; keepui 01-start
caplog "esri blocked" | tail -1
# First-run notes and tips, whatever is showing.
for label in "Got it" "OK" "Not now" "Close" "Skip" "Dismiss"; do try eq "$label"; done
sleep 2; diag 02-clear

# A clean status bar (the emulator's): demo mode, a set time, full signal, no notifications.
if [ "${DEMO:-0}" = 1 ]; then
  adb shell settings put global sysui_demo_allowed 1
  d(){ adb shell am broadcast -a com.android.systemui.demo -e command "$@" >/dev/null; }
  d enter; d clock -e hhmm 0930; d battery -e level 100 -e plugged false; d network -e wifi show -e level 4 -e mobile hide; d notifications -e visible false
fi
# The route (the web footage's Mt Aspiring route), opened in the planner as Import GPX would.
if [ -n "${GPX:-}" ] && [ -f "$GPX" ]; then
  adb shell mkdir -p "/sdcard/Android/data/$PKG/files"
  adb push "$GPX" "/sdcard/Android/data/$PKG/files/ad-route.gpx" >/dev/null
  cap --es path route; sleep 6
  caplog " route " | tail -1
  diag 05-route; keepui 05-route
  for label in "Got it" "OK" "Not now"; do try eq "$label"; done
fi

# The offline download: Paint.
tapon ends "open planner"; sleep 2
tapon starts "Offline maps"; sleep 1; tapon contains "Create new" && sleep 1
tapon eq "Create a new offline download"; sleep 5
diag 07-paint; keepui 07-paint
# The camera over the whole route, then everything loaded.
cap --es path place --es keys "'$POSE'"; sleep 3
for i in $(seq 1 40); do cap --es path ready; sleep 1; caplog "ready true" >/dev/null && break; done
sleep 25; caplog "placed|ready" | tail -3
diag 08-placed; keepui 08-placed
tapon eq "Detailed detail" && sleep 2
# The download's name (off camera, before the footage): the route's mountain, the keyboard then away.
if [ -n "${NAME:-}" ]; then
  # The Name field (find skips text fields: it matches labels, not what is typed).
  dump; nb=$(grep -ao '<node[^>]*class="android.widget.EditText"[^>]*>' "$OUT/.ui.xml" | grep -v 'bounds="\[0,0\]\[0,0\]"' | tail -1 | grep -o 'bounds="[^"]*"' | grep -o '[0-9][0-9]*' | tr '\n' ' ')
  read n1 n2 n3 n4 <<<"$nb"; echo "name field at $nb"
  adb shell input tap $(( (n1 + n3) / 2 )) $(( (n2 + n4) / 2 )); sleep 1.5
  adb shell input text "$(printf %s "$NAME" | sed 's/ /%s/g')"; sleep 1
  adb shell dumpsys input_method | grep -q "mInputShown=true" && adb shell input keyevent 4; sleep 1.5
  diag 09a-named
fi
diag 09-detail; keepui 09-detail

# Where the route is on screen (the app's own perspective and ground pick); the camera then
# fitted to the route (all of it above the panel), and the route projected again.
PTS=$(tr -d '\n' < "$ROUTE")
NP=$(printf %s "$PTS" | tr ';' '\n' | grep -c .)
project(){
  adb logcat -c
  cap --es path project --es points "'$1'"
  for i in $(seq 1 90); do [ "$(caplog ' project ' | wc -l)" -ge "$2" ] && break; sleep 1; done
  caplog ' project ' | sed 's/.*project //' | sort -n > "$3"
}
for pass in 1 2; do
  C=$(printf %s "$POSE" | cut -d, -f1,2,6)
  project "$C;$PTS" $((NP + 1)) "$OUT/project-$pass.txt"
  echo "pass $pass: projected $(wc -l < "$OUT/project-$pass.txt") of $((NP + 1))"
  [ -s "$OUT/project-$pass.txt" ] || { echo "no projection: capture mode not answering"; diag 99-noproject; adb logcat -d > "$OUT/logcat.txt"; exit 1; }
  [ "$pass" = 2 ] && break
  keepui 09b-fit
  NEW=$("$PY" -I - "$OUT/project-1.txt" "$ROUTE" "$POSE" "$OUT/.ui.xml" "$W" <<'EOF'
import sys,math,re
proj,route,pose,ui,W=sys.argv[1:6]; W=int(W)
v=[l.split() for l in open(proj)]
xy={int(a[0]):(float(a[1]),float(a[2])) for a in v if len(a)>=4 and a[3]!='nohit'}
pts=[tuple(map(float,p.split(',')[:2])) for p in open(route).read().strip().split(';') if p]
lon,lat,z,b,pi,el=map(float,pose.split(','))
c=xy[0]
# The panel's top: the Paint tab's row, less its handle.
top=1920
for m in re.finditer(r'text="Paint"[^>]*bounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"',open(ui,encoding='utf-8',errors='ignore').read()): top=min(top,int(m.group(2))-90)
R=[xy[i+1] for i in range(len(pts)) if i+1 in xy]
xs=[p[0] for p in R]; ys=[p[1] for p in R]
w,h=max(xs)-min(xs),max(ys)-min(ys)
x0,x1,y0,y1=110,W-110,230,top-80
s=min((x1-x0)/w,(y1-y0)/h)
k=math.cos(math.radians(lat))
i1=len(pts)-1
dm=math.hypot((pts[i1][0]-pts[0][0])*111320*k,(pts[i1][1]-pts[0][1])*110540)
dp=math.hypot(xy[i1+1][0]-xy[1][0],xy[i1+1][1]-xy[1][1])
mpp=dm/dp/s
B=((max(xs)+min(xs))/2,(max(ys)+min(ys))/2); O=((x0+x1)/2,(y0+y1)/2)
Bn=(c[0]+s*(B[0]-c[0]),c[1]+s*(B[1]-c[1]))
dx,dy=O[0]-Bn[0],O[1]-Bn[1]
print(f'{lon-dx*mpp/(111320*k):.5f},{lat+dy*mpp/110540:.5f},{z+math.log2(s):.3f},{b:g},{pi:g},{el:g}')
print(f'fit: panel top {top}, route {w:.0f}x{h:.0f} px, scale {s:.3f}, {mpp:.1f} m/px',file=sys.stderr)
EOF
)
  echo "pose $POSE -> $NEW"; POSE="$NEW"
  cap --es path place --es keys "'$POSE'"; sleep 3
  for i in $(seq 1 40); do cap --es path ready; sleep 1; caplog "ready true" >/dev/null && break; done
  sleep 20; diag 09c-fitted
done
tail -n +2 "$OUT/project-2.txt" | awk '{print $1-1, $2, $3, $4}' > "$OUT/project.txt"
echo "route on screen: $(head -1 "$OUT/project.txt") ... $(tail -1 "$OUT/project.txt")"

# The finger's path: the projected points, moved onto the route as the app draws it (the orange
# line on screen: a projection can stray from it on the high ground), every 7 px along.
diag 09d-route
"$PY" -c "import PIL" 2>/dev/null || "$PY" -m pip install --quiet pillow
"$PY" - "$OUT/project.txt" "$OUT/path.txt" "$OUT/diag/09d-route.png" <<'EOF'
import sys,math
from PIL import Image
pts=[]
for line in open(sys.argv[1]):
    v=line.split()
    if len(v)>=4 and v[3]!='nohit': pts.append((float(v[1]),float(v[2])))
im=Image.open(sys.argv[3]).convert('RGB'); W,H=im.size; px=im.load()
def orange(c): r,g,b=c; return abs(r-232)<34 and abs(g-121)<38 and abs(b-68)<44 and r>g+60 and g>b+20
R=56
off=[]
for x,y in pts:
    best=None
    for dy in range(-R,R+1,2):
        yy=int(round(y+dy))
        if not 0<=yy<H: continue
        for dx in range(-R,R+1,2):
            xx=int(round(x+dx))
            if 0<=xx<W and dx*dx+dy*dy<=R*R and orange(px[xx,yy]):
                d=dx*dx+dy*dy
                if best is None or d<best[0]: best=(d,dx,dy)
    off.append(None if best is None else (best[1],best[2]))
found=sum(o is not None for o in off)
# Smoothed: the median of each point's neighbours (the stray grows with height, so slowly).
def med(v): v=sorted(v); return v[len(v)//2]
sm=[]
for i in range(len(pts)):
    near=[off[j] for j in range(max(0,i-3),min(len(pts),i+4)) if off[j] is not None]
    sm.append((med([o[0] for o in near]),med([o[1] for o in near])) if near else (0,0))
sm=[(sum(o[0] for o in sm[max(0,i-2):i+3])/len(sm[max(0,i-2):i+3]),sum(o[1] for o in sm[max(0,i-2):i+3])/len(sm[max(0,i-2):i+3])) for i in range(len(sm))]
pts=[(x+o[0],y+o[1]) for (x,y),o in zip(pts,sm)]
print(f'route line found for {found} of {len(off)} points; largest move {max(math.hypot(*o) for o in sm):.0f} px')
out=[pts[0]]
for a,b in zip(pts,pts[1:]):
    d=math.hypot(b[0]-a[0],b[1]-a[1]); n=max(1,int(d/7))
    for k in range(1,n+1): out.append((a[0]+(b[0]-a[0])*k/n,a[1]+(b[1]-a[1])*k/n))
open(sys.argv[2],'w').write('\n'.join(f'{round(x)} {round(y)}' for x,y in out)+'\n')
print('finger steps',len(out))
EOF

# Footage: a still moment, the press and hold, the stroke, the estimate.
for i in 1 2 3 4 5 6 7 8; do frame - - idle; sleep 0.1; done
read x y < "$OUT/path.txt"
adb shell input motionevent DOWN $x $y
for i in 1 2 3; do frame $x $y hold; done
while read x y; do adb shell input motionevent MOVE $x $y; sleep 0.08; frame $x $y paint; done < <(tail -n +2 "$OUT/path.txt")
adb shell input motionevent UP $x $y
for i in $(seq 1 14); do frame - - painted; sleep 0.15; done
keepui 10-painted
# The estimate, then Download once the app allows it.
for i in $(seq 1 60); do grep -aq 'text="About ' "$OUT/.ui.xml" && break; frame - - painted; sleep 0.4; dump; done
for i in 1 2 3 4; do frame - - painted; sleep 0.3; done
keepui 10b-ready
# Download, and its progress (and whatever it asks first, tapped through).
p=$(find eq "Download")
if [ -n "$p" ]; then read dx dy <<<"$p"; frame $dx $dy tap
  adb shell input tap $dx $dy
  for i in 1 2 3 4 5; do frame - - download; sleep 0.2; done
  keepui 11-tapped; diag 11-tapped
  for label in "Download" "Continue" "OK" "Start"; do try eq "$label" && { frame - - download; break; }; done
  for i in $(seq 1 90); do frame - - download; sleep 0.3; done
  keepui 11-downloading; diag 11-downloading
  for i in $(seq 1 40); do frame - - download; sleep 1; done
  keepui 11-later
fi
diag 12-end
adb logcat -d > "$OUT/logcat.txt"
echo "frames $N"
