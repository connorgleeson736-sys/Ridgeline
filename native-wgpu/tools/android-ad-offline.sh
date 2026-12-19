#!/usr/bin/env bash
# Ad footage: the real app's offline download, painted along the Mt Aspiring route by a
# scripted finger, one frame captured per finger step (the emulator's software GPU is too
# slow to screen-record smoothly; frame by frame it is exact). Then Download and its progress.
# Needs a debuggable build (capture mode). Writes $1 (default footage): frames/NNNNN.png,
# frames.txt (frame, time, finger x y, what), diag/*.png, ui/*.xml, logcat.txt.
#   POSE="lon,lat,zoom,bearing,pitch,elevation"  ROUTE=file of "lon,lat,elev;…"
set -uo pipefail
# From Git Bash on Windows: device paths (/sdcard/...) stay as they are.
export MSYS_NO_PATHCONV=1
PY=python3; python3 -c 1 2>/dev/null || PY=python
OUT="${1:-footage}"; mkdir -p "$OUT/frames" "$OUT/diag" "$OUT/ui"
# The installed build (its id depends on how it was built): asked for, or the one installed.
PKG="${RIDGELINE_PACKAGE:-$(adb shell pm list packages | tr -d '\r' | sed 's/^package://' | grep -E '^(nz\.co\.razorbackmaps|nz\.ridgeline\.nativeapp)' | head -1)}"
echo "package $PKG"
ACTION=nz.ridgeline.nativeapp.CAPTURE
POSE="${POSE:-168.6930,-44.4460,11.75,0,0,900}"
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
sleep 30; diag 01-start; keepui 01-start
# First-run notes and tips, whatever is showing.
for label in "Got it" "OK" "Not now" "Close" "Skip" "Dismiss"; do try eq "$label"; done
sleep 2; diag 02-clear

# The route, as a GPX (the Mt Aspiring route of the web footage), through the system picker.
if [ -n "${GPX:-}" ] && [ -f "$GPX" ]; then
  adb push "$GPX" /sdcard/Download/aspiring-route.gpx >/dev/null
  adb shell am broadcast -a android.intent.action.MEDIA_SCANNER_SCAN_FILE -d file:///sdcard/Download/aspiring-route.gpx >/dev/null 2>&1
  if tapon ends "open planner"; then sleep 2; diag 03-menu; keepui 03-menu
    if tapon contains "Import GPX" || { tapon eq "Routes"; sleep 1; tapon contains "Import GPX"; }; then
      sleep 4; diag 04-picker; keepui 04-picker
      try contains "aspiring-route" || { try eq "Show roots"; sleep 1; try eq "Downloads"; sleep 2; diag 04b-downloads; try contains "aspiring-route"; }
      sleep 8; diag 05-imported; keepui 05-imported
      try eq "Close route"; try eq "Close saved routes"; sleep 2
    fi
  fi
  diag 06-after-import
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
diag 09-detail; keepui 09-detail

# Where the route is on screen (the app's own perspective and ground pick).
PTS=$(tr -d '\n' < "$ROUTE")
NP=$(printf %s "$PTS" | tr ';' '\n' | grep -c .)
cap --es path project --es points "'$PTS'"
for i in $(seq 1 60); do [ "$(caplog ' project ' | wc -l)" -ge "$NP" ] && break; sleep 1; done
caplog ' project ' | sed 's/.*project //' | sort -n > "$OUT/project.txt"
echo "projected $(wc -l < "$OUT/project.txt") of $NP"; head -3 "$OUT/project.txt"; tail -3 "$OUT/project.txt"

[ -s "$OUT/project.txt" ] || { echo "no projection: capture mode not answering"; diag 99-noproject; adb logcat -d > "$OUT/logcat.txt"; exit 1; }
# The finger's path: the projected points, every 7 px along, on the open map.
"$PY" -I - "$OUT/project.txt" "$OUT/path.txt" <<'EOF'
import sys,math
pts=[]
for line in open(sys.argv[1]):
    v=line.split()
    if len(v)>=4 and v[3]!='nohit': pts.append((float(v[1]),float(v[2])))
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
# Download, and its progress.
p=$(find eq "Download")
if [ -n "$p" ]; then read dx dy <<<"$p"; frame $dx $dy tap
  # Real time from here (a phone keeps up; the emulator's software GPU may not): the
  # device's own recorder, and frames as well.
  adb shell rm -f /sdcard/ad-download.mp4
  adb shell screenrecord --bit-rate 24000000 --time-limit 45 /sdcard/ad-download.mp4 & REC=$!
  sleep 1.5; echo "$N $(date +%s.%N) $dx $dy tap-record" >> "$OUT/frames.txt"
  adb shell input tap $dx $dy
  for i in $(seq 1 60); do frame - - download; sleep 0.2; done
  keepui 11-downloading
  wait $REC; adb pull /sdcard/ad-download.mp4 "$OUT/download.mp4" >/dev/null 2>&1 && echo "recorded download.mp4"
fi
diag 12-end
adb logcat -d > "$OUT/logcat.txt"
echo "frames $N"
