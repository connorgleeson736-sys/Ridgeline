#!/usr/bin/env python3
"""The stores' screenshots from tools/promo-shots.mjs's renders.

    python3 -I tools/store-images.py <dsf3-dir> <play-dir> <out-dir>

App Store (iPhone 6.9-inch): 1290 x 2796 (430 x 932 at DSF=3), a heading on all but the
region frame, which fills the top. Google Play: 1080 x 2160 (HEIGHT=860 DSF=2.511628), no heading.
The paywall is each phone's own screenshot and is not made here.
"""
import os, sys
from PIL import Image, ImageDraw, ImageFilter, ImageFont
FONT = os.path.join(os.path.dirname(os.path.abspath(__file__)), '../../native-wgpu/ios/Razorback/Fonts/Roboto-Bold.ttf')
SHOTS = [('offline', '1-offline', 'Offline maps you paint'), ('route-earnslaw', '2-waypoints-earnslaw', 'Waypoints on the way'),
         ('route-aspiring', '3-route-aspiring', 'Plan your own routes'), ('topo', '4-topo', 'Sharp NZ Topo maps'),
         ('walk-gillespie', '5-walk-gillespie', 'Every DOC walk and hut'), ('region', '6-region', None)]

def heading(im, text, light=False):
    w, h = im.size
    if light:  # on the white topo map: the app's ink on a pale fade
        shade = Image.new('L', (1, h), 0)
        for y in range(520): shade.putpixel((0, y), 225 if y < 330 else round(225 * (1 - (y - 330) / 190)))
        im = Image.composite(Image.new('RGB', im.size, (250, 250, 250)), im, shade.resize(im.size))
        ImageDraw.Draw(im).text((w // 2, 250), text, (34, 37, 42), ImageFont.truetype(FONT, 104), anchor='mm')
        return im
    # The top a little darker, fading out below the words.
    shade = Image.new('L', (1, h), 0)
    for y in range(480): shade.putpixel((0, y), round(120 * (1 - y / 480) ** 1.2))
    im = Image.composite(Image.new('RGB', im.size, (0, 0, 0)), im, shade.resize(im.size))
    font, at = ImageFont.truetype(FONT, 104), (w // 2, 250)
    glow = Image.new('L', im.size, 0); ImageDraw.Draw(glow).text((at[0], at[1] + 4), text, 255, font, anchor='mm')
    glow = glow.filter(ImageFilter.GaussianBlur(14)).point(lambda v: min(255, round(v * 1.1)))
    im = Image.composite(Image.new('RGB', im.size, (0, 0, 0)), im, glow)
    ImageDraw.Draw(im).text(at, text, (255, 255, 255), font, anchor='mm')
    return im

def main():
    ios, play, out = sys.argv[1:4]
    for d in ('app-store', 'google-play'): os.makedirs(os.path.join(out, d), exist_ok=True)
    for scene, name, text in SHOTS:
        im = Image.open(os.path.join(ios, scene + '.png')).convert('RGB'); assert im.size == (1290, 2796), im.size
        (heading(im, text, scene == 'topo') if text else im).save(os.path.join(out, 'app-store', f'screenshot-{name}.jpg'), quality=92, optimize=True)
        im = Image.open(os.path.join(play, scene + '.png')).convert('RGB').resize((1080, 2160), Image.Resampling.LANCZOS)
        im.save(os.path.join(out, 'google-play', f'screenshot-{name}.jpg'), quality=92, optimize=True)

main()
