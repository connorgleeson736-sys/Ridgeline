#!/usr/bin/env bash
# Drives the app on an Android emulator through the same screens as the iOS
# ScreenshotTests (RazorbackUITests) and saves a PNG of each in $1 (default shots).
# Elements are found by their accessibility text, as the iOS test finds them.
set -uo pipefail
OUT="${1:-shots}"; mkdir -p "$OUT"
PKG="${RIDGELINE_PACKAGE:-nz.ridgeline.nativeapp}"
W=$(adb shell wm size | grep -o '[0-9]*x[0-9]*' | tail -1 | cut -dx -f1); H=$(adb shell wm size | grep -o '[0-9]*x[0-9]*' | tail -1 | cut -dx -f2)
shot(){ adb exec-out screencap -p > "$OUT/$1.png"; echo "shot $1"; }
dump(){ adb shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1; adb pull /sdcard/ui.xml "$OUT/.ui.xml" >/dev/null 2>&1; }
# find MODE VALUE: centre "x y" of the first node whose text or content-desc matches
# (MODE: eq, starts, ends, contains), or nothing.
find(){ dump; python3 -I - "$OUT/.ui.xml" "$1" "$2" <<'EOF'
import sys,re,xml.etree.ElementTree as T
path,mode,want=sys.argv[1:4]
try: root=T.parse(path).getroot()
except Exception: sys.exit(0)
ok={'eq':lambda s:s==want,'starts':lambda s:s.startswith(want),'ends':lambda s:s.endswith(want),'contains':lambda s:want in s}[mode]
for n in root.iter('node'):
    edit=(n.get('class') or '').endswith('EditText')  # a field's typed text is not a target
    for s in (n.get('content-desc') or '','' if edit else n.get('text') or ''):
        if s and ok(s):
            a,b,c,d=map(int,re.findall(r'\d+',n.get('bounds')));print((a+c)//2,(b+d)//2);sys.exit(0)
EOF
}
tapon(){ local p; for _ in 1 2 3 4 5; do p=$(find "$1" "$2"); [ -n "$p" ] && { adb shell input tap $p; return 0; }; sleep 1; done; echo "not found: $1 $2"; return 1; }
at(){ echo $(( W * $1 / 100 )) $(( H * $2 / 100 )); }
type_text(){ adb shell input text "$(printf %s "$1" | sed 's/ /%s/g')"; }

adb logcat -c
adb shell am start -W -n "$PKG/nz.ridgeline.nativeapp.MainActivity"
for t in 2 5 10 20; do sleep 2; adb shell pidof "$PKG" >/dev/null && echo "running after ~${t}s" || { echo "::error::the app is not running"; break; }; done
sleep 20; shot 01-map-20s
sleep 25; shot 02-map-45s
# The layers panel; Advanced; a tap outside closes it.
tapon eq "Map layers" && { sleep 2; shot 05-layers; tapon eq "Advanced" && { sleep 1; shot 06-layers-advanced; }; adb shell input tap $(at 20 50); sleep 2; shot 07-layers-closed; }
adb shell input tap $(at 50 45); sleep 10; shot 08-map-tap
# The routes menu: search, then the Offline maps tab and its Create new.
tapon ends "open planner" && { sleep 2; shot 09-routes-menu; }
if tapon eq "Search places, huts and tracks"; then sleep 1; type_text "Mueller Hut"; sleep 6; shot 10-search; tapon eq "Clear search"; adb shell input keyevent 111; sleep 1; fi
tapon starts "Offline maps" && { sleep 1; shot 10b-offline-tab; }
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
if tapon contains "Create new"; then sleep 2
  adb shell input tap $(at 35 35); sleep 3; adb shell input tap $(at 60 45); sleep 10; shot 14-route-drawing
fi
rm -f "$OUT/.ui.xml"
