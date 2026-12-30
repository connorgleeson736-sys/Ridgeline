#!/bin/bash
# Renders web-map shots in order; each stdin line: shot [extra args]. Run from anywhere.
# Footage goes to $AD_WORK (default: <repo>/work/ad, which git ignores).
TOOLS="$(cd "$(dirname "$0")" && pwd)"
WORK="${AD_WORK:-$TOOLS/../../../work/ad}"
mkdir -p "$WORK/logs"
while read -r shot extra; do
  [ -z "$shot" ] && continue
  echo "== $shot $(date +%T)"
  node "$TOOLS/render.cjs" "$shot" "$WORK" $extra > "$WORK/logs/$shot.log" 2>&1 || echo "!! $shot failed"
  tail -1 "$WORK/logs/$shot.log"
done
echo "== batch done $(date +%T)"
