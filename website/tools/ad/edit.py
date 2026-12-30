"""The Razorback Maps ad, edited from the rendered footage (frames/<shot>/NNNN.jpg + meta.json),
the real app screenshots and an optional soundtrack, straight into ffmpeg.

  python3 -I edit.py <cut> <out.mp4> [--clean] [--still t:file ...] [--preview]
cuts: hero (30 s), c15, c6 and maker (Reddit maker's cut); formats via --format 916|45|169.
"""
import argparse
import json
import math
import os
import subprocess
import sys
from functools import lru_cache

import numpy as np
from PIL import Image, ImageDraw, ImageFilter, ImageFont

REPO = os.path.dirname(os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__)))))
# Rendered footage, fonts and app screenshots live in a work folder outside git (see README).
AD = os.environ.get('AD_WORK') or os.path.join(REPO, 'work', 'ad')
FR = os.path.join(AD, 'frames')
FPS = 30
FONT = os.path.join(AD, 'fonts/x/hinted/static')
KEA = os.path.join(REPO, 'native-wgpu', 'branding', 'razorback-kea-transparent.png')
UI_SHOTS = os.path.join(AD, 'screens-full/UI')
ORANGE = (224, 62, 45)
ORANGE_LIGHT = (240, 103, 90)


def font(weight, size):
    return ImageFont.truetype(os.path.join(FONT, f'Roboto-{weight}.ttf'), size)


def ease(x):
    x = min(1.0, max(0.0, x))
    return x * x * (3 - 2 * x)


def ease_out(x):
    x = min(1.0, max(0.0, x))
    return 1 - (1 - x) ** 3


def lerp(a, b, t):
    return a + (b - a) * t


# ---------------------------------------------------------------- footage
@lru_cache(maxsize=1)
def metas():
    out = {}
    for shot in os.listdir(FR):
        p = os.path.join(FR, shot, 'meta.json')
        if os.path.exists(p):
            m = json.load(open(p))
            m['frames'] = {int(k): v for k, v in m['frames'].items()}
            out[shot] = m
    return out


def meta(shot):
    return metas()[shot]


@lru_cache(maxsize=64)
def frame(shot, i):
    n = meta(shot)['frames']
    keys = sorted(n)
    i = max(keys[0], min(keys[-1], i))
    if i not in n:
        i = max(k for k in keys if k <= i)
    return Image.open(os.path.join(FR, shot, f'{i:04d}.jpg')).convert('RGB')


def sheet_top(shot, i, h_css):
    s = meta(shot)['frames'].get(i, {}).get('sheet')
    return s[1] if s else h_css


@lru_cache(maxsize=4)
def app_screen(name, dim):
    """A real app screenshot (the phone app's Paint tab), status bar cropped, the map
    above the panel dimmed and softened so the panel leads (a dim-the-rest mask)."""
    im = Image.open(os.path.join(UI_SHOTS, name)).convert('RGB')
    im = im.crop((15, 74, im.width - 15, im.height))
    panel = 1690 - 74
    if dim:
        top = im.crop((0, 0, im.width, panel)).filter(ImageFilter.GaussianBlur(10))
        top = Image.blend(top, Image.new('RGB', top.size, (12, 14, 17)), 0.58)
        mask = Image.new('L', im.size, 0)
        d = ImageDraw.Draw(mask)
        d.rectangle((0, 0, im.width, panel - 40), fill=255)
        mask = mask.filter(ImageFilter.GaussianBlur(25))
        full = im.copy()
        full.paste(top, (0, 0))
        im = Image.composite(full, im, mask)
    return im.resize((780, int(780 * im.height / im.width)), Image.LANCZOS)


# ------------------------------------------------------------- sheet slides
@lru_cache(maxsize=4096)
def sheet_px(shot, i):
    """The sheet's top edge in frame pixels (None: no sheet): from the frame's record, or
    found in the picture (the sheet's flat near-white top band, across both sides)."""
    rec = meta(shot)['frames'].get(i, {})
    if rec.get('sheet'):
        return rec['sheet'][1] * meta(shot).get('dsf', 2)
    path = os.path.join(FR, shot, f'{i:04d}.jpg')
    if not os.path.exists(path):
        return None
    a = np.asarray(Image.open(path).convert('L')).astype(float)
    H, W = a.shape
    cols = np.r_[20:int(W * .35), int(W * .65):W - 20]
    rows = a[:, cols]
    flat = (rows.mean(1) > 238) & (rows.std(1) < 4)
    for y in range(int(H * .2), H - 24):
        if flat[y:y + 18].all() and not flat[max(0, y - 8):y - 2].any():
            return float(y)
    return None


def slide(old, new, yo, yn, e):
    """The new frame's sheet sliding in over the old frame (or the old one's away); yo, yn:
    the sheet tops in pixels (None: none)."""
    H = new.height
    yo = H if yo is None else yo
    yn = H if yn is None else yn
    if yn <= yo:  # appearing or growing: new sheet rises
        y = lerp(yo, yn, ease_out(e))
        out = old.copy()
        strip = new.crop((0, int(max(0, yn - 30)), new.width, H))
        out.paste(strip, (0, int(y - (yn - max(0, yn - 30)))))
        return out
    y = lerp(yo, yn, ease(e))  # shrinking or closing: old sheet falls
    out = new.copy()
    strip = old.crop((0, int(max(0, yo - 30)), old.width, H))
    out.paste(strip, (0, int(y - (yo - max(0, yo - 30)))))
    return out


def screen_with_slides(shot, i, start, length=11, pre=None):
    """Frame i of a phone shot with any sheet change shown as a slide over `length` frames.
    pre(img, i): drawn onto each raw app frame before the slide, so it moves with the sheet."""
    fr = meta(shot)['frames']
    if pre:
        get = lambda j: pre(frame(shot, j).copy(), i)
    else:
        get = lambda j: frame(shot, j)
    for c in range(i, max(start, i - length), -1):
        if c - 1 not in fr or c not in fr:
            continue
        ta, tb = sheet_px(shot, c - 1), sheet_px(shot, c)
        if (ta is None) != (tb is None) or (ta is not None and abs(ta - tb) > 40):
            e = (i - c + 1) / length
            return slide(get(c - 1), get(c), ta, tb, e)
    return get(i)


# ------------------------------------------------------------- overlays
def ripple(img, x, y, t, scale):
    """A soft touch: a dot and a ring opening and fading (t in seconds since the touch)."""
    if t < 0 or t > 0.55:
        return
    d = ImageDraw.Draw(img, 'RGBA')
    r = (16 + 26 * ease_out(t / 0.55)) * scale
    a = int(200 * (1 - t / 0.55))
    d.ellipse((x - r, y - r, x + r, y + r), outline=(255, 255, 255, a), width=max(2, int(3 * scale)))
    if t < 0.22:
        rr = 14 * scale
        d.ellipse((x - rr, y - rr, x + rr, y + rr), fill=(255, 255, 255, int(150 * (1 - t / 0.22))))


def hold_ring(img, x, y, p, scale, fade=1.0):
    """Press and hold: a ring that fills as the hold goes on (p 0..1)."""
    d = ImageDraw.Draw(img, 'RGBA')
    r = 26 * scale
    d.ellipse((x - 14 * scale, y - 14 * scale, x + 14 * scale, y + 14 * scale), fill=(255, 255, 255, int(120 * fade)))
    d.arc((x - r, y - r, x + r, y + r), -90, -90 + 360 * p, fill=(255, 255, 255, int(230 * fade)), width=max(3, int(4 * scale)))


def drag_trail(img, pts, t, scale):
    """A finger painting: a soft white trail along pts (screen px) drawn out over time."""
    n = max(2, int(len(pts) * min(1, t)))
    d = ImageDraw.Draw(img, 'RGBA')
    seg = pts[:n]
    for k in range(1, len(seg)):
        a = int(120 * (k / len(seg)))
        d.line([seg[k - 1], seg[k]], fill=(255, 255, 255, a), width=int(10 * scale))
    x, y = seg[-1]
    rr = 15 * scale
    d.ellipse((x - rr, y - rr, x + rr, y + rr), fill=(255, 255, 255, 140))


# ------------------------------------------------------------- formats
FORMATS = {
    # stage size; phone screen (x centre, top, height); caption box (x, y centre, width, align, size)
    '916': dict(size=(1080, 1920), phone=(540, 486, 1372), cap=(540, 372, 980, 'center', 60), small=30),
    '45': dict(size=(1080, 1350), phone=(540, 262, 1048), cap=(540, 140, 980, 'center', 54), small=28),
    '11': dict(size=(1080, 1080), phone=(540, 300, 900), cap=(540, 160, 980, 'center', 56), small=28),
    '169': dict(size=(1920, 1080), phone=(1330, 70, 940), cap=(150, 540, 820, 'left', 64), small=30),
}
ASPECT = 780 / 1688


class Stage:
    def __init__(self, fmt):
        self.f = FORMATS[fmt]
        self.fmt = fmt
        self.W, self.H = self.f['size']
        cx, top, h = self.f['phone']
        w = h * ASPECT
        self.base = (cx - w / 2, top, w, h)

    def phone_rect(self, push):
        """The screen rect after a push-in: (z, u, v, tx, ty) scales by z about the screen
        point (u, v) (0..1) and moves that point to stage (tx, ty)."""
        x, y, w, h = self.base
        if not push:
            return self.base
        z, u, v, tx, ty = push
        px, py = x + u * w, y + v * h
        nw, nh = w * z, h * z
        return (tx - u * nw, ty - v * nh, nw, nh)


@lru_cache(maxsize=8)
def rounded_mask(w, h, r):
    m = Image.new('L', (w * 2, h * 2), 0)
    ImageDraw.Draw(m).rounded_rectangle((0, 0, w * 2 - 1, h * 2 - 1), r * 2, fill=255)
    return m.resize((w, h), Image.LANCZOS)


@lru_cache(maxsize=4)
def background(W, H):
    y = np.linspace(0, 1, H)[:, None]
    x = np.linspace(-1, 1, W)[None, :]
    base = np.array([13, 16, 19]) + (np.array([22, 26, 30]) - np.array([13, 16, 19])) * (1 - y)[..., None] * (1 - 0.35 * x[..., None] ** 2)
    return Image.fromarray(base.clip(0, 255).astype('uint8'))


def compose_phone(stage_img, content, rect, bezel_alpha=1.0, glow=True):
    """The generic phone: a dark body, thin rim, punch-hole camera, soft shadow, and the
    screen (content scaled into rect)."""
    W, H = stage_img.size
    x, y, w, h = rect
    sx, sy, sw, sh = int(round(x)), int(round(y)), int(round(w)), int(round(h))
    if glow:
        # Ambient light from the screen, soft-edged: drawn small, blurred wide, scaled up.
        q = 8
        amb = Image.new('RGB', (W // q, H // q), (0, 0, 0))
        g = content.resize((max(1, int(sw * 1.2 / q)), max(1, int(sh * 1.1 / q))), Image.BILINEAR)
        amb.paste(g, (int((sx - sw * 0.1) / q), int((sy - sh * 0.05) / q)))
        amb = amb.filter(ImageFilter.GaussianBlur(14)).resize((W, H), Image.BILINEAR)
        stage_img.paste(Image.blend(stage_img, amb, 0.3 * bezel_alpha))
    bz = max(8, int(sw * 0.026))
    r = int(sw * 0.115)
    d = ImageDraw.Draw(stage_img, 'RGBA')
    if bezel_alpha > 0:
        # Shadow.
        sh_img = Image.new('L', (W // 4, H // 4), 0)
        ImageDraw.Draw(sh_img).rounded_rectangle(((sx - bz) // 4, (sy - bz + 30) // 4, (sx + sw + bz) // 4, (sy + sh + bz + 40) // 4), (r + bz) // 4, fill=int(170 * bezel_alpha))
        sh_img = sh_img.filter(ImageFilter.GaussianBlur(12)).resize((W, H), Image.BILINEAR)
        stage_img.paste(Image.new('RGB', (W, H), (0, 0, 0)), (0, 0), sh_img)
        d.rounded_rectangle((sx - bz - 2, sy - bz - 2, sx + sw + bz + 2, sy + sh + bz + 2), r + bz + 2, fill=(74, 78, 84, int(255 * bezel_alpha)))
        d.rounded_rectangle((sx - bz, sy - bz, sx + sw + bz, sy + sh + bz), r + bz, fill=(17, 18, 20, int(255 * bezel_alpha)))
    scr = content.resize((sw, sh), Image.LANCZOS if sw < content.width else Image.BICUBIC)
    rr = int(r * min(1, bezel_alpha * 1.2)) if bezel_alpha < 1 else r
    stage_img.paste(scr, (sx, sy), rounded_mask(sw, sh, max(0, rr)))
    if bezel_alpha > 0.5:
        cr = max(5, int(sw * 0.017))
        cx, cy = sx + sw // 2, sy + int(sw * 0.045)
        d.ellipse((cx - cr, cy - cr, cx + cr, cy + cr), fill=(8, 8, 10, int(255 * min(1, (bezel_alpha - 0.5) * 2))))


# ------------------------------------------------------------- captions
@lru_cache(maxsize=64)
def caption_img(text, size, width, align, weight='Medium', color=(255, 255, 255)):
    f = font(weight, size)
    lines = text.split('\n')
    if max(f.getlength(l) for l in lines) > width:
        # Too wide for its column: re-break the words into the fewest lines that fit,
        # balanced so no line is left with a single stray word.
        words = text.replace('\n', ' ').split()
        from itertools import combinations
        best = None
        for n in range(2, len(words) + 1):
            for cuts in combinations(range(1, len(words)), n - 1):
                parts = [' '.join(words[i:j]) for i, j in zip((0,) + cuts, cuts + (len(words),))]
                m = max(f.getlength(x) for x in parts)
                if m <= width and (best is None or m < best[0]):
                    best = (m, parts)
            if best:
                break
        lines = best[1] if best else lines
    lh = int(size * 1.22)
    w = max(int(f.getlength(l)) for l in lines)
    img = Image.new('RGBA', (w + 80, lh * len(lines) + 80), (0, 0, 0, 0))
    sh = Image.new('RGBA', img.size, (0, 0, 0, 0))
    ds, d = ImageDraw.Draw(sh), ImageDraw.Draw(img)
    for i, l in enumerate(lines):
        lw = f.getlength(l)
        x = 40 + ((w - lw) / 2 if align == 'center' else 0)
        y = 40 + i * lh
        ds.text((x, y + 2), l, font=f, fill=(0, 0, 0, 200))
        d.text((x, y), l, font=f, fill=color + (255,))
    sh = sh.filter(ImageFilter.GaussianBlur(10))
    sh.alpha_composite(img)
    return sh


def draw_caption(stage_img, st, text, t, t0, t1, small=False):
    if not (t0 - 0.01 <= t <= t1):
        return
    a = min(ease((t - t0) / 0.4), ease((t1 - t) / 0.3))
    rise = (1 - ease_out((t - t0) / 0.5)) * 14
    x, yc, width, align, size = st.f['cap']
    if small:
        size = st.f['small']
    im = caption_img(text, size, width, align)
    al = im.getchannel('A').point(lambda v: int(v * a))
    im = im.copy()
    im.putalpha(al)
    if align == 'center':
        px = int(x - im.width / 2)
    else:
        px = int(x - 40)
    py = int(yc - im.height / 2 + rise)
    stage_img.paste(im, (px, py), im)


def end_card(st, t, lines):
    W, H = st.W, st.H
    img = Image.new('RGB', (W, H), (16, 19, 22))
    kea = Image.open(KEA).convert('RGBA')
    k = 0.92 + 0.08 * ease_out(t / 1.2)
    scale = {'916': 300, '45': 250, '169': 250}[st.fmt] * k
    kw = int(scale)
    kh = int(kw * kea.height / kea.width)
    kea = kea.resize((kw, kh), Image.LANCZOS)
    a = ease(t / 0.6)
    kea.putalpha(kea.getchannel('A').point(lambda v: int(v * a)))
    cy = {'916': 760, '45': 470, '169': 360}[st.fmt]
    img.paste(kea, (W // 2 - kw // 2, cy - kh // 2), kea)
    y = cy + kh // 2 + {'916': 70, '45': 50, '169': 40}[st.fmt]
    sizes = {'916': (84, 46, 34, 22), '45': (72, 40, 30, 20), '169': (72, 40, 30, 20)}[st.fmt]
    specs = [(lines[0], 'Medium', sizes[0], (255, 255, 255), 0.25), (lines[1], 'Regular', sizes[1], ORANGE_LIGHT, 0.45), (lines[2], 'Regular', sizes[2], (168, 174, 181), 0.6)]
    d = ImageDraw.Draw(img)
    for text, wgt, sz, col, delay in specs:
        if not text:
            continue
        f = font(wgt, sz)
        aa = ease((t - delay) / 0.5)
        c = tuple(int(16 + (cc - 16) * aa) for cc in col)
        tw = f.getlength(text)
        d.text((W / 2 - tw / 2, y + (1 - ease_out((t - delay) / 0.6)) * 10), text, font=f, fill=c)
        y += int(sz * 1.45)
    # The credit, small, at the foot of the safe area.
    f = font('Regular', sizes[3])
    credit = 'Imagery and topographic data: LINZ (CC BY 4.0). Tracks and huts: DOC. Te Araroa: Te Araroa Trust.'
    tw = f.getlength(credit)
    cyc = {'916': int(H * 0.78), '45': H - 70, '169': H - 70}[st.fmt]
    c = tuple(int(16 + (cc - 16) * ease((t - 0.7) / 0.5)) for cc in (120, 126, 133))
    d.text((W / 2 - tw / 2, cyc), credit, font=f, fill=c)
    return img


# ------------------------------------------------------------- screen sources
def crop_to(img, aspect):
    w, h = img.size
    if w / h > aspect:
        nw = int(h * aspect)
        return img.crop(((w - nw) // 2, 0, (w - nw) // 2 + nw, h))
    nh = int(w / aspect)
    return img.crop((0, (h - nh) // 2, w, (h - nh) // 2 + nh))


def bleed_shot(shot, fmt):
    return shot + '-wide' if fmt == '169' else shot


def touches_for(shot):
    return meta(shot).get('touches', [])


def src_bleed_in_phone(shot, fmt, f0):
    def s(k):
        img = frame(bleed_shot(shot, fmt), f0 + k)
        return crop_to(img, ASPECT).resize((780, 1688), Image.LANCZOS)
    return s


def src_walk(f0=0):
    def s(k):
        k = k + f0
        if k < 36:
            return frame('walk-a', k)
        if k < 48:
            return slide(frame('walk-a', k), frame('walk-b', k), None, sheet_px('walk-b', k), (k - 35) / 12)
        return frame('walk-b', k)
    return s


def src_ui(shot, f0, ring=None, pre=None):
    """A phone shot with real UI events: slides for sheet changes, touches drawn."""
    def s(k):
        i = f0 + k
        img = screen_with_slides(shot, i, f0, pre=pre).copy()
        for tch in touches_for(shot):
            if tch['kind'] == 'tap':
                ripple(img, tch['x'] * 2, tch['y'] * 2, (i - tch['frame'] + 4) / FPS, 2)
        if ring:
            a, b = ring
            if a <= i <= b + 6:
                p = meta(shot)['frames'][min(i, b)]['points'][0]
                hold_ring(img, p[0] * 2, p[1] * 2, min(1, (i - a) / (b - a)), 2, fade=1 - max(0, (i - b) / 6))
        return img
    s.shot, s.f0 = shot, f0
    return s


@lru_cache(maxsize=2)
def plot_box(last):
    """The route profile's plot area (frame px), measured from the finished chart: its fill."""
    c = meta('route')['frames'][last]['chart']
    x, y, w, h = [v * 2 for v in c]
    a = np.asarray(frame('route', last)).astype(int)[int(y):int(y + h), int(x):int(x + w)]
    pink = (a[..., 0] > 235) & (a[..., 1] > 195) & (a[..., 1] < 232) & (a[..., 2] > 185) & (a[..., 2] < 228)
    rows, cols = np.where(pink.any(1))[0], np.where(pink.any(0))[0]
    return (x + cols.min() + 2, y + h * 0.07, min(x + w, x + cols.max() + 16), y + rows.max() + 3)


def src_route(f0):
    """The planner, with the elevation profile drawing itself left to right once the sheet
    has opened. The wipe is drawn onto the raw app frame, so it rides the sheet's slide."""
    def wipe(img, i):
        fr = meta('route')['frames']
        done = min(k for k, v in fr.items() if v.get('chart'))
        last = max(fr)
        if i < done:
            return img
        w0 = done + 11
        p = ease((i - w0) / 12)
        if p >= 1 or not img_has_chart(img, last):
            return img
        x0, y0, x1, y1 = plot_box(last)
        cut = x0 + (x1 - x0) * p
        bg = frame('route', last).getpixel((int(x1 - 2), int(y0 + 2)))
        ImageDraw.Draw(img).rectangle((cut, y0, x1, y1), fill=bg)
        return img
    s = src_ui('route', f0, pre=wipe)
    return s


def img_has_chart(img, last):
    """Whether this raw frame shows the expanded sheet (its chart where the last frame has it)."""
    x0, y0, x1, y1 = plot_box(last)
    return img.getpixel((int(x0 - 4), int((y0 + y1) / 2))) == frame('route', last).getpixel((int(x0 - 4), int((y0 + y1) / 2)))


PAINT_PATH = [(180 + 420 * (k / 40) + 60 * math.sin(k / 5), 520 + 380 * math.sin(k / 13) * (k / 40) + 140 * (k / 40)) for k in range(41)]


def src_offline():
    a = app_screen('11-offline-paint.png', True)
    b = app_screen('11b-offline-painted.png', True)

    def s(k):
        t = k / FPS
        if t < 1.7:
            img = a.copy()
            drag_trail(img, PAINT_PATH, (t - 0.25) / 1.2 if t > 0.25 else 0.01, 2)
            if t < 0.25:
                img = a.copy()
            return img
        if t < 1.95:
            return Image.blend(a, b, ease((t - 1.7) / 0.25))
        img = b.copy()
        ripple(img, 654, 1622, t - 2.35, 2)
        return img
    s.taps = [2.35]
    return s


def src_dissolve(f0, at=1.0, length=1.0):
    def s(k):
        e = ease((k / FPS - at) / length)
        a = frame('topo-aerial', f0 + k)
        if e <= 0:
            return a
        b = frame('topo-topo', f0 + k)
        return Image.blend(a, b, e) if e < 1 else b
    return s


# ------------------------------------------------------------- cuts
def hero_cut():
    return dict(
        duration=30.0,
        stage=[('bleed', 0.0, 2.0, 'hook', 0), ('morph', 2.0, 3.3, 'hook', 60, 'in'), ('phone', 3.3, 24.8), ('morph', 24.8, 26.0, 'te-araroa', 9, 'out'),
               ('bleed', 26.0, 27.9, 'te-araroa', 45), ('card', 27.5, 30.0)],
        screen=[(3.3, 4.6, src_bleed_in_phone('hook', '916', 99), 0), (4.3, 8.9, src_walk(), 0.3), (8.6, 13.9, src_route(7), 0.3),
                (13.6, 17.2, src_offline(), 0.3), (16.9, 20.3, src_dissolve(5), 0.3), (20.0, 24.9, src_ui('hold', 15, ring=(16, 40)), 0.3),
                (24.5, 25.0, src_bleed_in_phone('te-araroa', '916', 0), 0.3)],
        push=[(5.9, 8.6, 1.22, 0.5, 0.78), (12.2, 13.8, 1.22, 0.5, 0.78), (14.6, 17.0, 1.2, 0.5, 0.8), (21.0, 22.3, 1.3, 0.5, 0.9), (23.5, 24.8, 1.16, 0.5, 0.86, 0.0)],
        captions=[('Aoraki/Mount Cook', 0.35, 1.85, True), ('Every ridge in New Zealand.\nIn 3D.', 2.3, 4.3, False),
                  ('Every DOC track and hut.', 4.7, 8.5, False), ('Plan your route.\nSee every metre of climb.', 9.0, 13.5, False),
                  ('Paint the area.\nTake it offline.', 14.0, 16.9, False), ('Aerial photos or Topo50.', 17.3, 20.0, False),
                  ('Hold for a grid reference.\nDrop a waypoint.', 20.4, 24.4, False), ('Te Araroa,\nsection by section.', 24.9, 27.4, False)],
        card=('Razorback Maps', 'razorbackmaps.co.nz', 'Coming soon on Android and iPhone'),
        card_at=27.5,
    )


def c15_cut():
    return dict(
        duration=15.0,
        stage=[('bleed', 0.0, 2.0, 'hook', 0), ('morph', 2.0, 3.1, 'hook', 60, 'in'), ('phone', 3.1, 12.6), ('card', 12.2, 15.0)],
        screen=[(3.1, 3.9, src_bleed_in_phone('hook', '916', 93), 0), (3.6, 8.9, src_route(7), 0.3), (8.6, 12.6, src_offline(), 0.3)],
        push=[(7.2, 8.8, 1.22, 0.5, 0.78), (9.5, 12.0, 1.2, 0.5, 0.8)],
        captions=[('Every ridge in New Zealand.\nIn 3D.', 2.2, 3.7, False), ('Plan your route.\nSee every metre of climb.', 4.0, 8.5, False),
                  ('Paint the area.\nTake it offline.', 9.0, 11.9, False)],
        card=('Razorback Maps', 'razorbackmaps.co.nz', 'Coming soon on Android and iPhone'),
        card_at=12.2,
    )


def c6_cut():
    return dict(
        duration=6.0,
        stage=[('bleed', 0.0, 2.0, 'hook', 0), ('morph', 2.0, 2.7, 'hook', 60, 'in'), ('phone', 2.7, 4.9), ('card', 4.5, 6.0)],
        screen=[(2.7, 3.0, src_bleed_in_phone('hook', '916', 81), 0), (2.8, 4.9, src_route(102), 0.2)],
        push=[],
        captions=[('Plan the climb.\nNot just the distance.', 0.5, 4.4, False)],
        card=('Razorback Maps', 'razorbackmaps.co.nz', ''),
        card_at=4.5,
    )


def maker_cut():
    return dict(
        duration=36.0,
        stage=[('bleed', 0.0, 3.0, 'hook', 0), ('morph', 3.0, 4.3, 'hook', 90, 'in'), ('phone', 4.3, 30.6), ('morph', 30.6, 31.8, 'te-araroa', 9, 'out'),
               ('bleed', 31.8, 33.6, 'te-araroa', 45), ('card', 33.2, 36.0)],
        screen=[(4.3, 4.9, src_bleed_in_phone('hook', '916', 129), 0), (4.6, 9.9, src_walk(), 0.3), (9.6, 15.0, src_route(7), 0.3),
                (14.7, 19.0, src_offline(), 0.3), (18.7, 22.3, src_dissolve(0, at=1.4, length=1.2), 0.3), (22.0, 26.9, src_ui('hold', 0, ring=(16, 40)), 0.3),
                (26.6, 30.6, src_ui('hold', 110), 0.3), (30.3, 30.8, src_bleed_in_phone('te-araroa', '916', 0), 0.3)],
        push=[(7.0, 9.6, 1.2, 0.5, 0.78), (13.2, 14.9, 1.2, 0.5, 0.78), (15.6, 18.6, 1.18, 0.5, 0.8), (23.5, 24.8, 1.3, 0.5, 0.9), (26.1, 28.8, 1.16, 0.5, 0.86, 0.0)],
        captions=[("I've been building a 3D topo map\nof Aotearoa.", 0.5, 4.2, False), ('Every DOC track and hut is on it,\nwith the distance and climb.', 4.8, 9.5, False),
                  ('Tap a few points and the route\nfollows the tracks.', 9.9, 14.6, False), ('In the app, you paint the area you need\nand download it for offline use.', 15.0, 18.7, False),
                  ('Aerial photos or the Topo50 map.', 19.0, 22.0, False), ('Press and hold anywhere for the\ngrid reference and height.', 22.4, 30.2, False),
                  ('Te Araroa is in there too,\nsection by section.', 30.8, 33.2, False)],
        card=('Razorback Maps', 'razorbackmaps.co.nz', 'Coming soon on Android and iPhone'),
        card_at=33.2,
    )


CUTS = {'hero': hero_cut, 'c15': c15_cut, 'c6': c6_cut, 'maker': maker_cut}


def fit_screen(img, size=(780, 1688)):
    if img.size == size:
        return img
    return crop_to(img, size[0] / size[1]).resize(size, Image.LANCZOS)


def screen_at(cut, t):
    """The phone's screen at t: the clip there, cross-faded with the one before."""
    clips = [c for c in cut['screen'] if c[0] - 1e-6 <= t < c[1]]
    if not clips:
        c = min(cut['screen'], key=lambda c: abs(c[1] - t))
        clips = [c]
    cur = clips[-1]
    img = fit_screen(cur[2](int(round((t - cur[0]) * FPS))))
    if len(clips) > 1 and cur[3] > 0 and t < cur[0] + cur[3]:
        prev = clips[-2]
        old = fit_screen(prev[2](int(round((t - prev[0]) * FPS))))
        img = Image.blend(old, img, ease((t - cur[0]) / cur[3]))
    return img


def push_at(st, cut, t):
    for t0, t1, z, u, v, *rest in cut['push']:
        if t0 <= t <= t1:
            move = rest[0] if rest else 0.55
            w = min(ease((t - t0) / 0.8), ease((t1 - t) / 0.7))
            x, y, bw, bh = st.base
            px, py = x + u * bw, y + v * bh
            # The point pushed towards the middle of the free area under the caption
            # (move 0: the push zooms in place about it).
            tx = px
            ty = py - (py - st.H * (0.56 if st.fmt != '169' else 0.5)) * move
            return (1 + (z - 1) * w, u, v, tx, lerp(py, ty, w))
    return None


def push_weight(cut, t):
    for t0, t1, *_ in cut['push']:
        if t0 <= t <= t1:
            return min(ease((t - t0) / 0.8), ease((t1 - t) / 0.7))
    return 0.0


@lru_cache(maxsize=4)
def scrim_mask(W, H, y_end):
    y = np.arange(H)[:, None]
    a = np.clip(1 - (y - y_end * 0.55) / (y_end * 0.45), 0, 1) ** 1.6
    return np.broadcast_to(a, (H, W))


@lru_cache(maxsize=4)
def scrim_mask_side(W, H, x_end):
    x = np.arange(W)[None, :]
    a = np.clip(1 - (x - x_end * 0.55) / (x_end * 0.45), 0, 1) ** 1.6
    return np.broadcast_to(a, (H, W))


def caption_alpha(cut, t):
    a = 0.0
    for text, t0, t1, small in cut['captions']:
        if not small and t0 - 0.01 <= t <= t1:
            a = max(a, min(ease((t - t0) / 0.4), ease((t1 - t) / 0.3)))
    return a


def scrim(img, st, w):
    if st.fmt == '169':
        x_end = int(st.f['cap'][0] + st.f['cap'][2] + 60)
        a = scrim_mask_side(st.W, st.H, x_end)[:, :x_end + 1] * 0.62 * w
        arr = np.asarray(img).astype(np.float32)
        arr[:, :x_end + 1] *= (1 - a[..., None])
        return Image.fromarray(arr.clip(0, 255).astype('uint8'))
    y_end = int(st.f['cap'][1] + 190)
    a = scrim_mask(st.W, st.H, y_end)[:y_end + 1] * 0.62 * w
    arr = np.asarray(img).astype(np.float32)
    arr[:y_end + 1] *= (1 - a[..., None])
    return Image.fromarray(arr.clip(0, 255).astype('uint8'))


def render_stage(cut, st, t, clean):
    W, H = st.W, st.H
    seg = [s for s in cut['stage'] if s[1] - 1e-6 <= t < s[2]]
    out = None
    for s in seg:
        kind = s[0]
        if kind == 'bleed':
            img = frame(bleed_shot(s[3], st.fmt), s[4] + int(round((t - s[1]) * FPS)))
            img = crop_to(img, W / H).resize((W, H), Image.LANCZOS) if img.size != (W, H) else img
        elif kind == 'morph':
            e = ease((t - s[1]) / (s[2] - s[1]))
            if s[5] == 'out':
                e = 1 - e
            src = frame(bleed_shot(s[3], st.fmt), s[4] + int(round((t - s[1]) * FPS)))
            full = (0, 0, W, H)
            px, py, pw, ph = st.base
            rect = (lerp(0, px, e), lerp(0, py, e), lerp(W, pw, e), lerp(H, ph, e))
            img = background(W, H).copy()
            content = crop_to(src, rect[2] / rect[3])
            compose_phone(img, content, rect, bezel_alpha=ease((e - 0.25) / 0.75), glow=False)
        elif kind == 'phone':
            img = background(W, H).copy()
            compose_phone(img, screen_at(cut, t), st.phone_rect(push_at(st, cut, t)))
        elif kind == 'card':
            img = end_card(st, t - s[1], cut['card'])
            if out is not None:
                img = Image.blend(out, img, ease((t - s[1]) / 0.5))
        out = img if out is None or kind != 'card' else img
    if out is None:
        out = end_card(st, t - cut['card_at'], cut['card'])
    # While the phone is pushed in, a soft scrim under the caption keeps it clear of the map.
    w = push_weight(cut, t) if st.fmt != '169' and any(s[0] == 'phone' for s in seg) else 0.0
    # Over a full-frame map (bleed, or a morph still near full frame) the caption needs the scrim too.
    for s in seg:
        if s[0] == 'bleed':
            w = max(w, caption_alpha(cut, t))
        elif s[0] == 'morph':
            e = ease((t - s[1]) / (s[2] - s[1]))
            e = 1 - e if s[5] == 'out' else e
            w = max(w, caption_alpha(cut, t) * (1 - e))
    if w > 0 and not clean:
        out = scrim(out, st, w)
    if not clean:
        for text, t0, t1, small in cut['captions']:
            if small:
                save = st.f['cap']
                st.f['cap'] = (save[0], int(H * 0.72) if st.fmt != '169' else int(H * 0.86), save[2], save[3], save[4])
                draw_caption(out, st, text, t, t0, t1, small=True)
                st.f['cap'] = save
            else:
                draw_caption(out, st, text, t, t0, t1)
    return out


def ticks(cut):
    """Times of the taps in this cut (for the score's soft UI ticks)."""
    out = []
    for c in cut['screen']:
        fn = c[2]
        if hasattr(fn, 'shot'):
            for tc in touches_for(fn.shot):
                lead = 4 if tc['kind'] == 'tap' else 0
                tt = c[0] + (tc['frame'] - lead - fn.f0) / FPS
                if c[0] + 0.1 <= tt < c[1]:
                    out.append(round(tt, 3))
        for tt in getattr(fn, 'taps', []):
            out.append(round(c[0] + tt, 3))
    return sorted(out)


def main():
    p = argparse.ArgumentParser()
    p.add_argument('cut')
    p.add_argument('out')
    p.add_argument('--format', default='916')
    p.add_argument('--clean', action='store_true')
    p.add_argument('--audio', default=None)
    p.add_argument('--stills', default='')  # t:path,t:path
    p.add_argument('--copy-stills', default='')
    p.add_argument('--only', default='')    # t0:t1 preview range
    p.add_argument('--step', type=int, default=1)
    a = p.parse_args()
    cut = CUTS[a.cut]()
    st = Stage(a.format)
    if a.cut and len(sys.argv) > 2 and a.out == 'ticks':
        print(','.join(str(x) for x in ticks(cut)))
        return
    if a.copy_stills:
        # Carousel stills: t|headline|path;... a clean frame with one line of copy, fully shown.
        for spec in a.copy_stills.split(';'):
            t, text, path = spec.split('|')
            img = render_stage(cut, st, float(t), True)
            w = push_weight(cut, float(t)) if st.fmt != '169' else 0.0
            if any(g[0] == 'bleed' and g[1] <= float(t) < g[2] for g in cut['stage']):
                w = 1.0
            if w > 0:
                img = scrim(img, st, w)
            draw_caption(img, st, text.replace('/', '\n'), 10.0, 0.0, 20.0)
            img.save(path)
        return
    if a.stills:
        for spec in a.stills.split(','):
            t, path = spec.split(':', 1)
            render_stage(cut, st, float(t), a.clean).save(path)
        return
    n = int(round(cut['duration'] * FPS))
    r0, r1 = (0, n)
    if a.only:
        x, y = a.only.split(':')
        r0, r1 = int(float(x) * FPS), int(float(y) * FPS)
    cmd = ['ffmpeg', '-hide_banner', '-loglevel', 'error', '-y', '-f', 'rawvideo', '-pix_fmt', 'rgb24', '-s', f'{st.W}x{st.H}', '-r', str(FPS // a.step), '-i', '-']
    if a.audio:
        cmd += ['-ss', str(r0 / FPS), '-i', a.audio, '-c:a', 'aac', '-b:a', '256k', '-shortest']
    cmd += ['-c:v', 'libx264', '-preset', 'slow', '-crf', '16', '-pix_fmt', 'yuv420p', '-profile:v', 'high', '-movflags', '+faststart',
            '-color_primaries', 'bt709', '-color_trc', 'bt709', '-colorspace', 'bt709', a.out]
    pr = subprocess.Popen(cmd, stdin=subprocess.PIPE)
    for i in range(r0, r1, a.step):
        img = render_stage(cut, st, i / FPS, a.clean)
        pr.stdin.write(img.tobytes())
        if i % 60 == 0:
            print(f'{a.cut} {a.format} {i}/{n}', flush=True)
    pr.stdin.close()
    pr.wait()
    print('ticks', ticks(cut))


if __name__ == '__main__':
    main()
