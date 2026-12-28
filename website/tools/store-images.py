#!/usr/bin/env python3
"""The stores' screenshots from tools/promo-shots.mjs's renders.

    python3 -I tools/store-images.py <dsf3-dir> <play-dir> <out-dir>

App Store (iPhone 6.9-inch): 1290 x 2796 (430 x 932 at DSF=3). Google Play: 1080 x 2160
(HEIGHT=860 DSF=2.511628). tools/store-frames.mjs then puts them in a phone under a headline.
The paywall is each phone's own screenshot and is not made here.
"""
import os, sys
from PIL import Image
SHOTS = [('offline', '1-offline'), ('topo', '2-topo'), ('recording', '3-recording'), ('route-earnslaw', '4-waypoints-earnslaw'),
         ('route-aspiring', '5-route-aspiring'), ('walk-gillespie', '6-walk-gillespie'), ('region', '7-region')]

def main():
    ios, play, out = sys.argv[1:4]
    for d in ('app-store/plain', 'google-play'): os.makedirs(os.path.join(out, d), exist_ok=True)
    for scene, name in SHOTS:
        im = Image.open(os.path.join(ios, scene + '.png')).convert('RGB'); assert im.size == (1290, 2796), im.size
        im.save(os.path.join(out, 'app-store/plain', f'screenshot-{name}.jpg'), quality=92, optimize=True)
        im = Image.open(os.path.join(play, scene + '.png')).convert('RGB').resize((1080, 2160), Image.Resampling.LANCZOS)
        im.save(os.path.join(out, 'google-play', f'screenshot-{name}.jpg'), quality=92, optimize=True)

main()
