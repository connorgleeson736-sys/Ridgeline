#!/usr/bin/env python3
"""Lossless WebP copies of the gap imagery the apps bundle (the atlas's coarse
tiles, public/assets/gap-imagery-v4/*.png), for tools/package-assets.mjs.

Every pixel, transparent ones included, decodes exactly as the PNG (checked
here), at about 60% of the size. The website and the web viewers keep the PNGs.
Run after the gap atlas changes:  python3 native-wgpu/tools/gap-webp.py
"""
import io, json, re, sys
from pathlib import Path
from PIL import Image

ROOT = Path(__file__).resolve().parents[2]
OUT = ROOT / 'native-wgpu/assets/gap-imagery'
atlas = json.loads(re.search(r'const data=(.*);if\(typeof module', (ROOT / 'public/gap-imagery-atlas.js').read_text())[1])
OUT.mkdir(parents=True, exist_ok=True)
wanted, before, after = set(), 0, 0
for row in atlas.get('coarse', {}).values():
    url = row.get('url') or ''
    if not re.fullmatch(r'/assets/gap-imagery-v4/[0-9a-f]{24}\.png', url):
        continue
    source = ROOT / 'public' / url[1:]
    target = OUT / (source.stem + '.webp')
    wanted.add(target.name)
    before += source.stat().st_size
    if not target.exists():
        image = Image.open(source)
        image.load()
        rgba = image.convert('RGBA')
        b = io.BytesIO()
        rgba.save(b, 'WEBP', lossless=True, exact=True, method=6)
        back = Image.open(io.BytesIO(b.getvalue())).convert('RGBA')
        if back.size != rgba.size or back.tobytes() != rgba.tobytes():
            sys.exit(f'{source.name}: WebP does not decode to the same pixels')
        target.write_bytes(b.getvalue())
    after += target.stat().st_size
for stale in OUT.glob('*.webp'):
    if stale.name not in wanted:
        stale.unlink()
print(json.dumps({'images': len(wanted), 'pngBytes': before, 'webpBytes': after}))
