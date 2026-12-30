#!/bin/bash
# One-time setup for the ad tools: checks the tools they need and fetches Roboto (SIL OFL 1.1)
# into the work folder. Footage and fonts stay out of git, in $AD_WORK (default <repo>/work/ad).
set -e
TOOLS="$(cd "$(dirname "$0")" && pwd)"
WORK="${AD_WORK:-$TOOLS/../../../work/ad}"
mkdir -p "$WORK/fonts" "$WORK/logs"
for t in node ffmpeg python3; do command -v $t >/dev/null || { echo "missing: $t"; exit 1; }; done
node -e "require('playwright')" 2>/dev/null || echo "Playwright not found: run 'npm i -g playwright && npx playwright install chromium' (or install it in this folder)."
python3 -c "import numpy, PIL" 2>/dev/null || echo "Python packages missing: run 'pip install numpy pillow'."
if [ ! -f "$WORK/fonts/x/hinted/static/Roboto-Medium.ttf" ]; then
  curl -L -o "$WORK/fonts/roboto.zip" https://github.com/googlefonts/roboto-3-classic/releases/download/v3.011/Roboto_v3.011.zip
  (cd "$WORK/fonts" && unzip -q -o roboto.zip -d x)
fi
echo "ready: work folder $WORK"
