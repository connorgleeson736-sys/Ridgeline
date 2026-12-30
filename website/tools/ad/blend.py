"""Blend each frame's sub-frames into one (motion blur, averaged in linear light) and encode.
python3 -I blend.py <frames dir> <sub> <out.mp4>"""
import glob
import os
import subprocess
import sys

import numpy as np
from PIL import Image

src, sub, out = sys.argv[1], int(sys.argv[2]), sys.argv[3]
idx = sorted({int(os.path.basename(f)[:4]) for f in glob.glob(os.path.join(src, '[0-9][0-9][0-9][0-9]_0.jpg'))})
assert idx == list(range(len(idx))), 'missing frames'
lut_lin = ((np.arange(256) / 255.0) ** 2.2).astype(np.float32)


def blended(i):
    acc = None
    for s in range(sub):
        a = lut_lin[np.asarray(Image.open(os.path.join(src, f'{i:04d}_{s}.jpg')).convert('RGB'))]
        acc = a if acc is None else acc + a
    return ((acc / sub) ** (1 / 2.2) * 255 + 0.5).clip(0, 255).astype(np.uint8)


first = blended(0)
H, W = first.shape[:2]
cmd = ['ffmpeg', '-hide_banner', '-loglevel', 'error', '-y', '-f', 'rawvideo', '-pix_fmt', 'rgb24', '-s', f'{W}x{H}', '-r', '30', '-i', '-',
       '-c:v', 'libx264', '-preset', 'slow', '-crf', '14', '-pix_fmt', 'yuv420p', '-profile:v', 'high', '-movflags', '+faststart',
       '-color_primaries', 'bt709', '-color_trc', 'bt709', '-colorspace', 'bt709', out]
p = subprocess.Popen(cmd, stdin=subprocess.PIPE)
p.stdin.write(first.tobytes())
for i in idx[1:]:
    p.stdin.write(blended(i).tobytes())
p.stdin.close()
p.wait()
print('frames', len(idx), 'size', W, H)
