#!/usr/bin/env bash
# Drives the app on an Android emulator through the same screens as the iOS
# ScreenshotTests (RazorbackUITests) and saves a PNG of each in $1 (default shots).
# Elements are found by their accessibility text, as the iOS test finds them.
set -uo pipefail
OUT="${1:-shots}"; mkdir -p "$OUT"
PKG="${RIDGELINE_PACKAGE:-nz.co.razorbackmaps}"
W=$(adb shell wm size | grep -o '[0-9]*x[0-9]*' | tail -1 | cut -dx -f1); H=$(adb shell wm size | grep -o '[0-9]*x[0-9]*' | tail -1 | cut -dx -f2)
shot(){ adb exec-out screencap -p > "$OUT/$1.png"; echo "shot $1"; }
dump(){ adb shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1; adb pull /sdcard/ui.xml "$OUT/.ui.xml" >/dev/null 2>&1; }
# find MODE VALUE [box]: centre "x y" (or with box, its bounds "x1 y1 x2 y2") of the first node
# whose text or content-desc matches (MODE: eq, starts, ends, contains; along: starts with it, but not its own heading; field: an empty
# text field by its hint), or nothing.
find(){ dump; python3 -I - "$OUT/.ui.xml" "$1" "$2" "${3:-}" <<'EOF'
import sys,re,xml.etree.ElementTree as T
path,mode,want,box=sys.argv[1:5]
try: root=T.parse(path).getroot()
except Exception: sys.exit(0)
ok={'eq':lambda s:s==want,'starts':lambda s:s.startswith(want),'ends':lambda s:s.endswith(want),'contains':lambda s:want in s,'field':lambda s:s==want,
    'along':lambda s:s.startswith(want) and s!=want+'a route'}[mode]
for n in root.iter('node'):
    edit=(n.get('class') or '').endswith('EditText')  # a field's typed text is not a target
    if mode=='field': texts=(n.get('hint') or '',n.get('text') or '') if edit else ()
    else: texts=(n.get('content-desc') or '','' if edit else n.get('text') or '')
    for s in texts:
        if s and ok(s):
            a,b,c,d=map(int,re.findall(r'\d+',n.get('bounds')))
            print(a,b,c,d) if box else print((a+c)//2,(b+d)//2);sys.exit(0)
EOF
}
# The emulator's own launcher sometimes stops answering on the software GPU; its
# "isn't responding" dialog covers the app: wait for it (the app is not the one stuck).
unstick(){ local w; [ -n "$(find contains "isn't responding")" ] && { w=$(find eq "Wait"); [ -n "$w" ] && { adb shell input tap $w; echo "dismissed a system 'not responding' dialog"; sleep 1; }; }; }
tapon(){ local p; unstick; for _ in 1 2 3 4 5; do p=$(find "$1" "$2"); [ -n "$p" ] && { adb shell input tap $p; return 0; }; sleep 1; done; echo "not found: $1 $2"; return 1; }
at(){ echo $(( W * $1 / 100 )) $(( H * $2 / 100 )); }
# gripdown NAME: an unhurried drag down from a bar's grip row (found by its description).
gripdown(){ local p x y; unstick; p=$(find starts "$1"); [ -z "$p" ] && { echo "not found: grip $1"; return 1; }; read x y <<<"$p"; local e=$(( y + H / 5 )); [ $e -gt $(( H - 2 )) ] && e=$(( H - 2 )); adb shell input swipe $x $y $x $e 600; }
type_text(){ adb shell input text "$(printf %s "$1" | sed 's/ /%s/g')"; }

# Only some groups of screens (faster previews): SCREENS="drafts route" (first, route, offline,
# drafts, hut, weather, field, paint, far, tips, paywall, dark), or "[screens: drafts route]" in the commit message. All by default.
[ -z "${SCREENS:-}" ] && SCREENS=$(printf %s "${COMMIT_MESSAGE:-}" | grep -o '\[screens: [a-z ]*\]' | head -1 | sed 's/^\[screens: //;s/\]$//')
want(){ [ -z "${SCREENS:-}" ] || [[ " $SCREENS " == *" $1 "* ]]; }
[ -n "${SCREENS:-}" ] && echo "Screens: $SCREENS"

adb logcat -c
adb shell am start -W -n "$PKG/nz.ridgeline.nativeapp.MainActivity"
for t in 2 5 10 20; do sleep 2; adb shell pidof "$PKG" >/dev/null && echo "running after ~${t}s" || { echo "::error::the app is not running"; echo "The app is not running after launch" >> "$OUT/../failed.txt"; break; }; done
sleep 20; shot 01-map-20s
want first && { sleep 25; shot 02-map-45s; }
# basemap NAME: chooses it in the layers panel, and closes the panel.
basemap(){ tapon eq "Map layers" && { sleep 2; tapon eq "$1"; sleep 1; adb shell input tap $(at 20 50); sleep 1; }; }
# "[screens: video]" only (never by default): a screen recording for Google Play's
# FOREGROUND_SERVICE_LOCATION declaration. Start a recording, walk (emulator GPS), see the
# notification, leave the app while it keeps recording, come back, stop and save.
if [[ " ${SCREENS:-} " == *" video "* ]]; then
  adb shell pm grant "$PKG" android.permission.ACCESS_FINE_LOCATION 2>/dev/null; adb shell pm grant "$PKG" android.permission.POST_NOTIFICATIONS 2>/dev/null
  # The walker waits at the start (warming the emulator's GPS while the map loads), then walks
  # about 12 m a second once recording starts, so the recorded line shows at this zoom.
  fix(){ adb emu geo fix $(python3 -c "import math;i=$1;print(round(170.10+i*0.00012+0.0002*math.sin(i/12),6), round(-43.72-i*0.00006+0.0001*math.cos(i/15),6), 900+i)") >/dev/null 2>&1; }
  ( i=0; while [ ! -f "$OUT/.walk-stop" ]; do fix $i; [ -f "$OUT/.walk-go" ] && i=$((i+1)); sleep 1; done ) & WALK=$!
  # NZ Topo, flat: the emulator's software GPU hides map lines under 3D terrain (real phones draw them).
  sleep 30; basemap "NZ Topo · 2D"; sleep 5; adb shell input tap $(at 8 12); sleep 75        # follow the walker; let the tiles finish
  adb shell rm -f /sdcard/fgs.mp4
  adb shell screenrecord --size 1080x2348 --bit-rate 8000000 --time-limit 150 /sdcard/fgs.mp4 & REC=$!
  sleep 2; adb shell pidof screenrecord >/dev/null || { adb shell screenrecord --size 736x1600 --bit-rate 8000000 --time-limit 150 /sdcard/fgs.mp4 & REC=$!; }
  sleep 2
  tapon ends "open planner" && { sleep 1; tapon eq "Routes"; tapon contains "Create new"; sleep 1; }
  if tapon eq "Record a GPS track"; then sleep 2
    tapon eq "Not now"; touch "$OUT/.walk-go"; sleep 20; shot video-recording-line
    adb shell cmd statusbar expand-notifications; sleep 4; adb shell cmd statusbar collapse; sleep 1
    adb shell input keyevent 3; sleep 3                      # home: the walk keeps recording
    adb shell cmd statusbar expand-notifications; sleep 4; adb shell cmd statusbar collapse; sleep 1
    adb shell am start -n "$PKG/nz.ridgeline.nativeapp.MainActivity" >/dev/null; sleep 15
    adb shell input tap $(at 86 96); sleep 3
    tapon eq "Save" && sleep 4
    echo "video: stopped at $SECONDS s"
  else echo "::error::no Record a GPS track button"; fi
  adb shell pkill -INT screenrecord; wait $REC 2>/dev/null; touch "$OUT/.walk-stop"; wait $WALK 2>/dev/null; sleep 3
  shot video-saved-route
  tapon ends "open planner" && { sleep 2; tapon eq "Routes"; sleep 2; shot video-routes-list; }
  adb pull /sdcard/fgs.mp4 "$OUT/foreground-service-location.mp4" && echo "video saved"
fi
# "[screens: lines]" only: are lines drawn on the map (ruler, recording), flat (NZ Topo) and in 3D?
if [[ " ${SCREENS:-} " == *" lines "* ]]; then
  adb shell pm grant "$PKG" android.permission.ACCESS_FINE_LOCATION 2>/dev/null; adb shell pm grant "$PKG" android.permission.POST_NOTIFICATIONS 2>/dev/null
  tapon ends "open planner" && { sleep 2; tapon eq "Routes"; sleep 1; tapon contains "Create new"; sleep 2; }
  if tapon eq "Measure distance and bearing"; then sleep 1
    adb shell input tap $(at 40 45); sleep 2; adb shell input tap $(at 60 50); sleep 2; adb shell input tap $(at 50 65); sleep 8
    shot lines-ruler-3d
    basemap "NZ Topo · 2D"; sleep 10; shot lines-ruler-2d
    basemap "LINZ aerial"; sleep 10; shot lines-ruler-3d-again
    tapon eq "×"; sleep 2
  fi
  for i in $(seq 1 30); do adb emu geo fix 170.10 -43.72 900 >/dev/null 2>&1; sleep 2; done
  adb shell input tap $(at 8 12); sleep 15
  tapon ends "open planner" && { sleep 2; tapon eq "Routes"; sleep 1; tapon contains "Create new"; sleep 2; }
  if tapon eq "Record a GPS track"; then sleep 2; tapon eq "Not now"; sleep 2
    for i in $(seq 1 40); do adb emu geo fix $(python3 -c "i=$i;print(round(170.10+i*0.0003,6), round(-43.72-i*0.0002,6), 900+i)") >/dev/null 2>&1; sleep 1; done
    sleep 3; shot lines-recording-3d
    basemap "NZ Topo · 2D"; sleep 10; shot lines-recording-2d
  fi
fi
# "[screens: follow]" only: a short walk saved, then followed on another recording: the followed
# route's whole graph, with where the walk is. By position while recording: its clock never lets the
# UI dump settle.
if [[ " ${SCREENS:-} " == *" follow "* ]]; then
  adb shell pm grant "$PKG" android.permission.ACCESS_FINE_LOCATION 2>/dev/null; adb shell pm grant "$PKG" android.permission.POST_NOTIFICATIONS 2>/dev/null
  stand(){ adb emu geo fix $(python3 -c "import math;i=$1;print(round(170.10+i*0.0003,6), round(-43.72-i*0.0002,6), round(900+90*math.sin(i/6)))") >/dev/null 2>&1; sleep 1.5; }
  record(){ tapon ends "open planner"; sleep 2; tapon eq "Routes"; sleep 1; tapon contains "Create new"; sleep 2; tapon eq "Record a GPS track" && { sleep 3; tapon eq "Not now"; sleep 2; }; }
  for i in 0 0 0; do stand 0; done
  record; for i in $(seq 1 30); do stand $i; done
  adb shell input tap $(at 85 96); sleep 5; tapon eq "Save" || tapon starts "Save"; sleep 10; shot follow-1-saved
  for i in 2 1 0; do stand $i; done
  record; sleep 2; shot follow-2-started
  for i in $(seq 1 12); do stand $i; done
  adb shell input tap $(at 8 12); sleep 4
  adb shell input swipe $(at 50 88) $(at 50 58) 500; sleep 3; shot follow-3-graph
  adb emu geo fix 170.1036 -43.7270 900 >/dev/null 2>&1; sleep 4; shot follow-4-off-route
  for i in 14 15 16; do stand $i; done; shot follow-5-back-on
  adb shell pidof "$PKG" >/dev/null && echo "running after following a route" || { echo "The app closed while following a route" >> "$OUT/../failed.txt"; }
fi
# "[screens: gradient]": Track gradient on an opened track (graph, map line and key), hut and
# bivouac symbols on the aerial map, and NZ Topo's printed huts and tracks tapped.
if [[ " ${SCREENS:-} " == *" gradient "* ]]; then
  findplace(){ tapon ends "open planner"; sleep 2; tapon eq "Clear search" 2>/dev/null; tapon eq "Search places, huts and tracks" || tapon field "Search places, huts, tracks" || return 1; sleep 1; type_text "$1"; sleep 6; adb shell input keyevent 111; sleep 1; tapon "$2" "$1"; sleep "${3:-15}"; }
  tapon eq "Map layers" && { sleep 2; shot gradient-0-layers; tapon eq "Track gradient"; sleep 1; shot gradient-1-layers-on; tapon eq "NZ Topo · 2D"; sleep 1; adb shell input tap $(at 20 50); sleep 2; }
  findplace "Hooker Valley Track" starts 30; shot gradient-2-track-topo
  p=$(find starts "Expand track summary"); [ -n "$p" ] && { read x y <<<"$p"; adb shell input swipe $x $y $x $(( H * 45 / 100 )) 700; sleep 3; shot gradient-3-graph; }
  tapon eq "Close track summary"; sleep 3
  # Its printed line, tapped (somewhere along a row across the map).
  hit=; for row in 40 50 30; do for c in $(seq 10 4 90); do adb shell input tap $(at $c $row); sleep 2; [ -n "$(find eq "Close track summary")" ] && { hit=1; break 2; }; done; done
  sleep 12; shot gradient-4-topo-track-tapped; [ -z "$hit" ] && echo "no printed track was hit"
  tapon eq "Close track summary"; sleep 2
  findplace "Liverpool Hut" ends 15; shot gradient-5-topo-hut; tapon eq "Close track summary"; sleep 3; shot gradient-5b-topo-hut-closed
  # Its printed name, left of its square in the middle: well outside the square's reach.
  hit=; for row in 50 49 48 51; do for c in 36 32 28 24; do adb shell input tap $(at $c $row); sleep 2; [ -n "$(find ends "Liverpool Hut")" ] && { hit=1; break 2; }; [ -n "$(find eq "Close track summary")" ] && { tapon eq "Close track summary"; sleep 2; }; done; done
  sleep 8; shot gradient-5c-topo-name-tapped; [ -z "$hit" ] && echo "the printed hut name was not hit"
  tapon eq "Close track summary"; sleep 2
  basemap "LINZ aerial"; findplace "Mueller Hut" ends 40; shot gradient-5d-aerial-hut-ring; tapon eq "Close track summary"; sleep 5; shot gradient-6-aerial-huts
  # The hut dragged low and left, then tapped: it slides to the middle above its page.
  adb shell input swipe $(at 50 50) $(at 28 68) 2500; sleep 6; shot gradient-6b-hut-low; adb shell input tap $(at 28 68); sleep 8; shot gradient-6c-hut-slid-to-middle; sleep 15; shot gradient-6d-hut-ring-later; tapon eq "Close track summary"; sleep 3
  findplace "Hooker Valley Track" starts 45; shot gradient-7-track-aerial
  exit 0
fi
# "[screens: lock]" only: the map over the lock screen of a phone with a PIN, while recording.
if [[ " ${SCREENS:-} " == *" lock "* ]]; then
  focus(){ echo "lock: $1 $(adb shell dumpsys window | grep -E 'mCurrentFocus|isKeyguardShowing' | tr -s ' ' | tr -d '\n')"; }
  # Two fingers a quarter turn about the middle of the map, as the touch screen itself reports it.
  turn(){ python3 - "$W" "$H" "$1" <<'PY' > /tmp/turn.sh
import math,re,subprocess,sys
w,h,deg=int(sys.argv[1]),int(sys.argv[2]),float(sys.argv[3])
t=subprocess.run(['adb','shell','getevent','-pl'],capture_output=True,text=True).stdout
dev=None;parts=t.split('add device')[1:];parts.sort(key=lambda p:0 if re.search(r'touch_1"',p) else 1)
print('devices:',[re.search(r'name:\s*(.*)',p).group(1) for p in parts if 'ABS_MT_POSITION_X' in p],file=sys.stderr)
for part in parts:
    if 'ABS_MT_POSITION_X' in part:
        dev=re.search(r'(/dev/input/event\d+)',part).group(1);mx=int(re.search(r'ABS_MT_POSITION_X.*?max (\d+)',part).group(1));my=int(re.search(r'ABS_MT_POSITION_Y.*?max (\d+)',part).group(1));break
def p(a,r=230): return int((w*.5+r*math.cos(a))/w*mx),int((h*.4+r*math.sin(a))/h*my)
def ev(*e): print(';'.join('sendevent %s %d %d %d'%(dev,*x) for x in e))
n=24
for i in range(n+1):
    a=math.radians(deg*i/n);e=[]
    for slot,o in ((0,0),(1,math.pi)):
        x,y=p(a+o);e+=[(3,47,slot)]
        if i==0:e+=[(3,57,100+slot)]
        e+=[(3,53,x),(3,54,y)]
        if i==0:e+=[(3,58,50)]
    if i==0:e+=[(1,330,1)]
    ev(*e,(0,0,0))
ev((3,47,0),(3,57,-1),(3,47,1),(3,57,-1),(1,330,0),(0,0,0))
PY
    adb push /tmp/turn.sh /data/local/tmp/turn.sh >/dev/null; adb shell sh /data/local/tmp/turn.sh; }
  adb root >/dev/null 2>&1; sleep 5; adb wait-for-device
  adb shell pm grant "$PKG" android.permission.ACCESS_FINE_LOCATION 2>/dev/null; adb shell pm grant "$PKG" android.permission.POST_NOTIFICATIONS 2>/dev/null
  adb shell locksettings set-pin 1234
  lockwake(){ adb shell input keyevent 223; sleep 6; adb shell input keyevent 224; sleep ${1:-14}; }
  pin(){ sleep 3; adb shell input text 1234; adb shell input keyevent 66; sleep 6; }
  for i in 1 2 3; do adb emu geo fix 170.10 -43.72 900 >/dev/null 2>&1; sleep 1; done
  tapon ends "open planner" && { sleep 2; tapon eq "Routes"; sleep 1; tapon contains "Create new"; sleep 2; }
  if tapon eq "Record a GPS track"; then sleep 3; tapon eq "Not now"; sleep 2
    for i in $(seq 1 30); do adb emu geo fix $(python3 -c "import math;i=$i;print(round(170.10+i*0.0003,6), round(-43.72-i*0.0002,6), round(900+90*math.sin(i/6)))") >/dev/null 2>&1; sleep 1; done
    shot lock-0-before
    lockwake 25; focus page; shot lock-1-page
    adb emu geo fix 170.112 -43.728 960 >/dev/null 2>&1
    turn 60; sleep 3; shot lock-2-turned
    adb shell input tap $(at 50 30); sleep 1; adb shell input tap $(at 30 45); sleep 5; focus tapped; shot lock-3-tapped
    adb shell input swipe $(at 50 50) $(at 80 25) 300; sleep 3; shot lock-4-dragged
    adb shell input tap $(at 92 18); sleep 6; shot lock-5-find-me
    adb shell input tap $(at 92 13); sleep 2; shot lock-6-choose
    tapon eq "NZ Topo · 2D" || adb shell input tap $(at 70 18); sleep 12; shot lock-7-topo
    x=$(( W * 89 / 100 )); y=$(( H * 79 / 100 )); adb shell input tap $x $y; sleep 4; shot lock-8-paused
    adb shell input tap $x $y; sleep 3
    adb emu geo fix 170.1125 -43.7285 962 >/dev/null 2>&1; sleep 3
    adb shell input tap $(at 74 79); sleep 2; shot lock-8b-waypoint; sleep 8; adb shell input tap $(at 74 79); sleep 2; adb shell input tap $(at 88 66); sleep 1; shot lock-8c-undone
    adb shell input swipe $(at 50 88) $(at 50 60) 600; sleep 4; focus swiped; shot lock-9-pin; pin; focus unlocked; shot lock-10-app
    lockwake 10; adb shell input keyevent 4; sleep 4; focus back; shot lock-11-back
    adb shell wm dismiss-keyguard; pin; shot lock-12-app-again
    # The walk saved, then followed on another recording: the list of routes to follow.
    adb shell input tap $(at 85 96); sleep 5; shot lock-13-stop; tapon eq "Save" || tapon starts "Save"; sleep 6; shot lock-14-saved
    tapon eq "×"; sleep 2; tapon ends "open planner" && { sleep 2; tapon eq "Routes"; sleep 1; shot lock-14b-list; tapon contains "Create new"; sleep 2; }
    tapon eq "Record a GPS track" && { sleep 5; tapon eq "Not now"; sleep 3; adb shell input tap $(at 50 91); sleep 3; shot lock-15-choose-route
      tapon starts "Track" || adb shell input tap $(at 40 86); sleep 6; shot lock-16-following; lockwake 14; shot lock-17-page-following; }
  fi
  adb shell locksettings clear --old 1234
fi
if want first; then
# The compass: north up (it is already), straight down, tilted again.
for s in down tilted; do tapon starts "Compass" && { sleep 4; shot "04-compass-$s"; }; done
# The layers panel; Advanced; a tap outside closes it.
tapon eq "Map layers" && { sleep 2; shot 05-layers; tapon eq "Advanced" && { sleep 1; shot 06-layers-advanced; adb shell input swipe $(at 70 62) $(at 70 20) 500; sleep 1; shot 06b-layers-saving; }; adb shell input tap $(at 20 50); sleep 2; shot 07-layers-closed; }
adb shell input tap $(at 50 45); sleep 10; shot 08-map-tap
# The routes menu: search, then the Offline maps tab and its Create new.
tapon ends "open planner" && { sleep 2; shot 09-routes-menu; }
if tapon eq "Search places, huts and tracks"; then sleep 1; type_text "Mueller Hut"; sleep 6; shot 10-search; tapon eq "Clear search"; adb shell input keyevent 111; sleep 1; fi
tapon starts "Offline maps" && { sleep 1; shot 10b-offline-tab; }
tapon contains "Create new" && sleep 1
if tapon eq "Create a new offline download"; then
  sleep 4; shot 11-offline-paint
  # Hold, then drag: a painted stroke.
  read x1 y1 <<<"$(at 30 30)"; read x2 y2 <<<"$(at 65 45)"
  adb shell input motionevent DOWN $x1 $y1; sleep 0.7
  for i in 1 2 3 4 5 6 7 8; do adb shell input motionevent MOVE $(( x1 + (x2-x1)*i/8 )) $(( y1 + (y2-y1)*i/8 )); done
  adb shell input motionevent UP $x2 $y2; sleep 4; shot 11b-offline-painted
  tapon eq "Region" && { sleep 6; shot 12-offline-region; }
  tapon eq "Close offline maps"; sleep 2
fi
# Te Araroa from search.
tapon ends "open planner"; sleep 2
if tapon eq "Search places, huts and tracks"; then sleep 1; type_text "Te Araroa"; sleep 4; adb shell input keyevent 111; sleep 1
  tapon ends "Te Araroa" && { sleep 8; shot 13-te-araroa; }
  tapon eq "Close track summary"; sleep 2
fi
# A new route: two taps on the map, then the route sheet.
tapon ends "open planner"; sleep 2
tapon eq "Clear search"; adb shell input keyevent 111; sleep 1
tapon eq "Routes"; sleep 1
if tapon contains "Create new"; then sleep 2; shot 13b-create-new; tapon eq "Route"; sleep 2
  adb shell input tap $(at 35 35); sleep 3; adb shell input tap $(at 60 45); sleep 10; shot 14-route-drawing
fi

fi
# More pages, on a fresh launch (as the iOS testMorePages): the route sheet and its chart
# (a section with A and B on the map, then a tap that clears it), the Region page's pickers,
# size card, keyboard and a started download, a hut, then the main pages in dark.
cancel(){ tapon eq "Cancel" >/dev/null && sleep 1; }
open_offline(){ tapon ends "open planner" || return 1; sleep 2; tapon starts "Offline maps"; sleep 1; tapon contains "Create new" && sleep 1; tapon eq "Create a new offline download" || return 1; sleep 4; }
adb shell am force-stop "$PKG"; sleep 2
adb shell am start -W -n "$PKG/nz.ridgeline.nativeapp.MainActivity" >/dev/null; sleep 20
if want route; then
tapon ends "open planner"; sleep 2
tapon eq "Routes"; sleep 1
if tapon contains "Create new"; then sleep 2; tapon eq "Route"; sleep 2
  adb shell input tap $(at 35 35); sleep 3; adb shell input tap $(at 60 45); sleep 10
  tapon starts "Resize route panel" && { sleep 3; shot 15-route-expanded; }
  read x1 y1 x2 y2 <<<"$(find starts "Route elevation profile" box)"
  if [ -n "${x2:-}" ]; then
    cy=$(( (y1+y2)/2 )); w=$(( x2-x1 )); sx=$(( x1 + w/4 )); ex=$(( x1 + w*7/10 ))
    adb shell input motionevent DOWN $sx $cy
    for i in 1 2 3 4 5 6 7 8; do adb shell input motionevent MOVE $(( sx + (ex-sx)*i/8 )) $cy; done
    adb shell input motionevent UP $ex $cy; sleep 3; shot 16-chart-section
    adb shell input tap $(( x1 + w/2 )) $cy; sleep 3; shot 17-chart-cleared
  fi
  # Pulled down a stop at a time: compact, then closed.
  gripdown "Resize route panel" && { sleep 2; shot 17b-route-compact; }
  gripdown "Resize route panel" && { sleep 2; shot 17c-route-swiped-closed; }
  tapon eq "Close route"; sleep 2
fi
fi
if want offline; then
if open_offline; then
  tapon eq "Region"; sleep 4
  tapon eq "Maps" && { sleep 2; shot 18-region-maps; cancel; }
  tapon eq "Page" && { sleep 2; shot 19-region-page; cancel; }
  tapon eq "Detail" && { sleep 2; shot 20-region-detail; cancel; }
  tapon starts "About" && { sleep 2; shot 21-region-info; adb shell input tap $(at 50 15); sleep 1; }
  tapon field "Region name" && { sleep 2; shot 22-region-keyboard; adb shell input keyevent 111; sleep 1; }
  if tapon eq "Download"; then sleep 8; shot 23-region-downloading; tapon eq "Stop the download"; sleep 3; shot 24-region-stopped; fi
  tapon eq "Close offline maps"; sleep 2
  # Deleted from the menu: its card is gone in the next picture, a second later.
  tapon ends "open planner"; sleep 2; tapon starts "Offline maps"; sleep 2; shot 24f-before-delete
  tapon contains "ore for Region" && { sleep 1; tapon eq "Delete"; sleep 2; shot 24g-delete-asked; tapon eq "Delete"; sleep 1; shot 24h-deleted; }
  tapon eq "Close saved routes"; sleep 1
fi
fi
if want drafts; then
# A painted draft: hold and drag to paint, Save draft, then Drafts in the menu and the draft
# opened again on the Paint tab.
if open_offline; then
  tapon eq "Paint"; sleep 2
  read px py <<<"$(at 40 32)"
  adb shell input motionevent DOWN $px $py; sleep 0.8
  for i in 1 2 3 4 5 6 7 8 9 10; do adb shell input motionevent MOVE $(( px + i*W/40 )) $(( py + i*H/120 )); done
  adb shell input motionevent UP $(( px + W/4 )) $(( py + H/12 )); sleep 4; shot 24b-draft-painted
  tapon eq "Save draft" && { sleep 1; shot 24c-draft-saved; sleep 2; }
  tapon eq "Close offline maps"; sleep 2
  if tapon ends "open planner"; then sleep 2; tapon starts "Offline maps"; sleep 2; shot 24d-drafts-menu
    if tapon ends ", draft"; then sleep 5; shot 24e-draft-reopened; tapon eq "Close offline maps"; sleep 2; else tapon eq "Close saved routes"; sleep 1; fi
  fi
fi
fi
if want hut; then
tapon ends "open planner"; sleep 2
if tapon eq "Search places, huts and tracks"; then sleep 1; type_text "Mueller Hut"; sleep 5; adb shell input keyevent 111; sleep 1
  tapon ends "Mueller Hut" && { sleep 8; shot 25-hut; gripdown "Expand track summary" && { sleep 2; shot 25b-hut-swiped-closed; }; }
  tapon eq "Close track summary"; sleep 12; shot 25c-hut-symbol
  # The menu keeps the search; clear it so the menu shows the Tools row and routes again.
  tapon ends "open planner" && { sleep 2; tapon eq "Clear search"; adb shell input keyevent 111; sleep 1; tapon eq "Close saved routes"; sleep 1; }
fi
fi
if want weather; then
# A walk's Weather section with signal, then with none (the copy saved on the phone).
weather_walk(){
  tapon ends "open planner"; sleep 2
  tapon eq "Search places, huts and tracks" || return 1; sleep 1; type_text "Hooker Valley Track"; sleep 6; adb shell input keyevent 111; sleep 1
  tapon starts "Hooker Valley Track" || return 1; sleep 12
  local p x y; p=$(find starts "Expand track summary"); [ -n "$p" ] && { read x y <<<"$p"; adb shell input swipe $x $y $x $(( H / 8 )) 700; sleep 3; }
  # Weather can be below the panel's first screen (it opens part way): scroll until it shows.
  local i w; for i in 1 2 3 4; do w=$(find eq "Weather"); [ -n "$w" ] && break; adb shell input swipe $(at 50 88) $(at 50 60) 900; sleep 2; done
  [ -n "$w" ] && { adb shell input tap $w; sleep 6; }
  # Up to the end of the forecast (its source note).
  adb shell input swipe $(at 50 85) $(at 50 35) 900; sleep 1; adb shell input swipe $(at 50 85) $(at 50 55) 900; sleep 2
}
if weather_walk; then shot 40-weather-online
  adb shell cmd connectivity airplane-mode enable; sleep 3
  adb shell am force-stop "$PKG"; adb shell am start -W -n "$PKG/nz.ridgeline.nativeapp.MainActivity" >/dev/null; sleep 20
  weather_walk && shot 41-weather-offline
  adb shell cmd connectivity airplane-mode disable; sleep 3
fi
fi
if want field; then
# Field tools: the point card (press and hold), a waypoint and its card, the ruler, the
# layers panel, the waypoints in the menu, then a recording and its bar.
longpress(){ adb shell input swipe $1 $2 $1 $2 1400; }
longpress $(at 50 42); sleep 4; shot 31-point-card
if tapon eq "Add waypoint"; then sleep 2
  tapon eq "Waypoint name" && { sleep 1; type_text "Camp spot"; sleep 1; }
  shot 32-waypoint-editor
  adb shell input keyevent 111; sleep 1
  tapon eq "Water"; tapon eq "Save" && sleep 3
  shot 33-waypoint-card
  tapon eq "×"; sleep 1
fi
tapon ends "open planner" && { sleep 2; tapon eq "Routes"; sleep 1; tapon contains "Create new"; sleep 2; }
if tapon eq "Measure distance and bearing"; then sleep 1
  adb shell input tap $(at 30 30); sleep 2; adb shell input tap $(at 60 38); sleep 2; adb shell input tap $(at 55 60); sleep 6
  shot 34-ruler; tapon eq "×"; sleep 1
fi
if tapon eq "Map layers"; then sleep 2
  shot 35-layers; adb shell input tap $(at 20 50); sleep 2
fi
tapon ends "open planner" && { sleep 2; tapon eq "Routes"; sleep 1; shot 37-menu-waypoints; tapon eq "Close saved routes"; sleep 1; }
adb shell pm grant "$PKG" android.permission.ACCESS_FINE_LOCATION 2>/dev/null; adb shell pm grant "$PKG" android.permission.POST_NOTIFICATIONS 2>/dev/null
tapon ends "open planner" && { sleep 2; tapon eq "Routes"; sleep 1; tapon contains "Create new"; sleep 2; }
if tapon eq "Record a GPS track"; then sleep 3
  tapon eq "Not now"; sleep 6; shot 38-recording
  tapon eq "Close"; sleep 2; shot 38b-recording-chip; tapon starts "Recording"; sleep 2
  # GPS fixes along a short line (the emulator's location), a waypoint on the way, then Save.
  # A winding 1.5 km walk (24 fixes, climbing), so the track, its distance and its profile show.
  for i in $(seq 0 23); do adb emu geo fix $(python3 -c "import math;i=$i;print(round(170.10+i*0.00055+0.0006*math.sin(i/2.5),6), round(-43.72-i*0.00035+0.0004*math.cos(i/3),6), round(900+130*math.sin(i/6)))") >/dev/null 2>&1; sleep $(( i%8<4 ? 2 : 5 ))
    # By position: while recording, the UI dump never settles, so names can't be found.
    [ "$i" = 1 ] && adb shell input tap $(at 8 12)
    [ "$i" = 12 ] && shot 38c-recording-fixes; done
  adb shell input tap $(at 8 12); sleep 1; adb shell input tap $(at 8 12); sleep 6
  sleep 2; shot 38c2-recording-walked
  # Pulled up: the elevation graph so far, a touch on it, then back down. Discard asks first.
  adb shell input swipe $(at 50 80) $(at 50 52) 500; sleep 2; shot 38e-recording-graph
  adb shell input tap $(at 62 78); sleep 1; shot 38f-recording-graph-touched
  adb shell input swipe $(at 50 60) $(at 50 77) 500; sleep 2; shot 38g-recording-graph-closed
  adb shell input tap $(at 14 95); sleep 2; shot 38h-recording-discard; adb shell input keyevent 4; sleep 1
  # Battery Saver turned on part way through: the app says so.
  adb shell dumpsys battery unplug; adb shell settings put global low_power 1; sleep 4; shot 38i-battery-saver
  adb shell input keyevent 4; adb shell settings put global low_power 0; adb shell dumpsys battery reset; sleep 2
  if tapon eq "Waypoint"; then sleep 2; tapon eq "Save" && sleep 2; shot 38d-after-waypoint; fi
  { tapon eq "Stop & save" || adb shell input tap $(at 88 96); } && { sleep 2; shot 39-recording-save; tapon eq "Save" && { sleep 6; shot 39b-recording-saved; }; }
  # The saved recording's sheet, pulled up: its graph, times and heights as recorded; a touch on it.
  { tapon contains "Resize route panel" || adb shell input swipe $(at 50 84) $(at 50 40) 500; } && { sleep 4; shot 39c-saved-graph
    read x1 y1 x2 y2 <<<"$(find starts "Route elevation profile" box)"
    [ -n "${x2:-}" ] && { adb shell input tap $(( x1 + (x2-x1)*6/10 )) $(( (y1+y2)/2 )); sleep 2; shot 39d-saved-graph-touched; }
    # Its other graphs, a section dragged on the speed, and the red picture in the list.
    tapon eq "Gradient" && { sleep 2; shot 39e-saved-gradient; }
    tapon eq "Speed" && { sleep 2; shot 39f-saved-speed
      [ -n "${x2:-}" ] && { adb shell input swipe $(( x1 + (x2-x1)*3/10 )) $(( (y1+y2)/2 )) $(( x1 + (x2-x1)*7/10 )) $(( (y1+y2)/2 )) 700; sleep 1; shot 39g-saved-speed-section; }; }
    tapon ends "open planner" && { sleep 2; tapon eq "Routes"; sleep 2; shot 39h-recording-in-list; tapon eq "Close saved routes"; sleep 1; }; }
  # Record first, then choose the route to follow from the recording's bar (by position: its
  # clock never lets the UI dump settle).
  adb shell input keyevent 4; sleep 2; adb shell input keyevent 111
  { tapon ends "open planner" || tapon contains "Saved routes"; } && { sleep 2; tapon eq "Routes"; sleep 1; tapon contains "Create new"; sleep 2; }
  tapon eq "Record a GPS track" && { sleep 5; tapon eq "Not now"; sleep 3; shot 39i-recording-follow-button
    adb shell input tap $(at 50 91); sleep 3; shot 39j-choose-route
    { tapon starts "Track" || tapon starts "Untitled" || adb shell input tap $(at 40 90); }; sleep 6; shot 39k-following
    # Some of the way along it: its whole graph with where the walk is.
    for i in $(seq 0 9); do adb emu geo fix $(python3 -c "import math;i=$i;print(round(170.10+i*0.00055+0.0006*math.sin(i/2.5),6), round(-43.72-i*0.00035+0.0004*math.cos(i/3),6), round(900+130*math.sin(i/6)))") >/dev/null 2>&1; sleep 2; done
    adb shell input swipe $(at 50 80) $(at 50 52) 500; sleep 2; shot 39k2-following-graph; adb shell input swipe $(at 50 60) $(at 50 77) 500; sleep 2
    adb shell input keyevent 26; sleep 5; adb shell input keyevent 224; sleep 6; shot 39l-lock-page; adb shell wm dismiss-keyguard; sleep 4; shot 39m-unlocked; }
  adb shell pidof "$PKG" >/dev/null && echo "running after saving a recording" || { echo "::error::the app closed after saving a recording"; echo "The app closed after saving a recording" >> "$OUT/../failed.txt"; }
  adb logcat -d -b crash > "$OUT/../crash-record.txt" 2>/dev/null || true
  adb shell pidof "$PKG" >/dev/null || { adb shell am start -W -n "$PKG/nz.ridgeline.nativeapp.MainActivity" >/dev/null; sleep 20; }
  # A second recording, discarded.
  tapon ends "open planner" && { sleep 2; tapon eq "Routes"; sleep 1; tapon contains "Create new"; sleep 2; }
  if tapon eq "Record a GPS track"; then sleep 4
    adb emu geo fix 170.11 -43.73 900 >/dev/null 2>&1; sleep 3
    tapon eq "Stop & save" && { sleep 2; tapon eq "Discard" && { sleep 1; tapon eq "Discard"; sleep 4; }; }
    adb shell pidof "$PKG" >/dev/null && echo "running after discarding a recording" || echo "::error::the app closed after discarding a recording"
  fi
fi
fi
if want paint; then
# The Paint tab's maps: painted, the Maps list, NZ Topo alone (the map switches to it), then
# along a saved route (after "route", which draws one) in the brush's colour, then Maximum; closed, the map is back.
if open_offline; then
  tapon eq "Paint"; sleep 3; shot 46-paint-fresh
  read px py <<<"$(at 40 32)"
  adb shell input motionevent DOWN $px $py; sleep 0.8
  for i in 1 2 3 4 5 6 7 8 9 10; do adb shell input motionevent MOVE $(( px + i*W/40 )) $(( py + i*H/120 )); done
  adb shell input motionevent UP $(( px + W/4 )) $(( py + H/12 )); sleep 4; shot 46b-paint-maps-both
  tapon starts "Maps to download" && { sleep 2; shot 46c-paint-maps-list; tapon eq "LINZ aerial"; sleep 1; tapon eq "Done"; sleep 15; shot 46d-paint-topo-only; }
  if tapon eq "Paint along a route"; then sleep 3; tapon along "Paint along " && { sleep 12; shot 46e-paint-route; tapon starts "Maximum"; sleep 2; shot 46f-paint-route-maximum; }; fi
  adb shell input keyevent 4; sleep 2; tapon eq "Discard"; sleep 12; shot 46g-paint-closed
fi
fi
if want far; then
# DOC's walks from further out (zoom 9 to 12), where several share a path: a long circuit, fitted, its bar closed.
tapon ends "open planner"; sleep 2
if tapon eq "Search places, huts and tracks"; then sleep 1; type_text "Travers-Sabine Circuit"; sleep 8; adb shell input keyevent 111; sleep 1
  tapon starts "Travers-Sabine Circuit" && { sleep 20; shot 60-far-walk; tapon eq "Close track summary"; sleep 12; shot 61-far-tracks; }
fi
fi
if want tips; then
# One-off tips: the first route's (Create new > Route), then press and hold's (a relaunch with "-e tip press").
if tapon ends "open planner"; then sleep 2; tapon eq "Routes"; sleep 1; tapon contains "Create new"; sleep 2
  tapon eq "Route" && { sleep 4; shot 41-route-tip; }
fi
adb shell am force-stop "$PKG"; sleep 1
adb shell am start -W -n "$PKG/nz.ridgeline.nativeapp.MainActivity" -e tip press; sleep 25; shot 42-press-tip
fi
if want paywall; then
# The paywall (test builds show it with sample prices only when asked).
adb shell am force-stop "$PKG"; sleep 1
adb shell am start -W -n "$PKG/nz.ridgeline.nativeapp.MainActivity" -e paywall preview >/dev/null; sleep 12; shot 50-paywall
# The Google Play picture: the same page on a 1080 x 2160 screen.
adb shell am force-stop "$PKG"; adb shell wm size 1080x2160; adb shell wm density 432; adb shell settings put global hide_error_dialogs 1; sleep 3
adb shell am start -W -n "$PKG/nz.ridgeline.nativeapp.MainActivity" -e paywall preview >/dev/null; sleep 20; shot 50b-paywall-play
adb shell am force-stop "$PKG"; adb shell wm size reset; adb shell wm density 480; sleep 3
adb shell am start -W -n "$PKG/nz.ridgeline.nativeapp.MainActivity" -e paywall preview >/dev/null; sleep 12
# Every button: each plan, the button for it, Restore, and Privacy (opens the browser).
check(){ [ -n "$(find contains "$1")" ] && echo "paywall ok: $2" || echo "paywall FAIL: $2"; }
tapon starts "Monthly,"; sleep 1; check "7 days free, selected" "monthly picked"
tapon eq "Start 7-day free trial"; sleep 1; check "Preview: Monthly purchase" "monthly button"; shot 51-paywall-monthly
tapon starts "Yearly,"; sleep 1; check "Start 7-day free trial" "yearly picked"
tapon eq "Start 7-day free trial"; sleep 1; check "Preview: Yearly purchase" "yearly button"
tapon eq "Restore purchase"; sleep 1; check "Preview: restore" "restore"
tapon eq "Privacy"; sleep 6
top=$(adb shell dumpsys activity activities 2>/dev/null | grep -m1 -E "mResumedActivity|topResumedActivity")
[ -n "$top" ] && [[ "$top" != *"$PKG/"* ]] && echo "paywall ok: privacy link" || echo "paywall FAIL: privacy link ($top)"
adb shell am force-stop "$PKG"; sleep 1
adb shell am start -W -n "$PKG/nz.ridgeline.nativeapp.MainActivity" >/dev/null; sleep 15
fi
if want dark; then
# Dark: Layers > Advanced > Dark (the app restarts in dark).
tapon eq "Map layers"; sleep 2
[ -n "$(find eq "Dark")" ] || { tapon eq "Advanced"; sleep 1; }
if tapon eq "Dark"; then sleep 12
  tapon eq "Map layers" && { sleep 2; shot 26-dark-layers; adb shell input tap $(at 20 50); sleep 2; }
  shot 27-dark-map
  tapon ends "open planner" && { sleep 2; shot 28-dark-menu; tapon eq "Close saved routes"; sleep 1; }
  if open_offline; then shot 29-dark-paint; tapon eq "Region" && { sleep 4; shot 30-dark-region; }; tapon eq "Close offline maps"; sleep 2; fi
fi
fi
rm -f "$OUT/.ui.xml"
