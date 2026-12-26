# Ad footage tools

These scripts film Razorback Maps' real web map (razorbackmaps.co.nz) frame by frame in headless Chromium, then edit and encode the frames into ad videos. There is no screen recording: each frame is captured only after every map tile has loaded, so motion is perfectly smooth.

- **Esri:** imagery requests are blocked during capture, so no Esri tile can appear.
- **Data:** imagery, terrain and Topo50 are LINZ; tracks and huts are DOC; the Te Araroa line is the Te Araroa Trust's.
- **Credit:** credit all three on any finished ad.
- **Price:** Razorback Maps is not free. Make no price claims.

## Setup

```bash
website/tools/ad/setup.sh
```

The scripts need Node.js with Playwright and Chromium, ffmpeg, and Python with numpy and Pillow. `setup.sh` checks for these and fetches Roboto (SIL OFL 1.1).

Footage, fonts and logs go to a work folder outside git. It is `work/ad` at the repo root by default; set `AD_WORK` to use another folder. Frames are large, about 1 MB each.

Rendering is GPU-bound. On a machine without a GPU, Chromium falls back to SwiftShader, which is slow: about 4 s per frame here. A machine with a real GPU is much faster.

## Continuous flights (`flight.cjs`)

A flight is one unbroken camera move.

- **Path:** the camera flies its own smooth path through space, given as longitude, latitude, altitude in metres, bearing and pitch. It is never pinned to the ground, so it can't bob with the terrain.
- **Keyframes:** shots live in `SHOTS` in `flight.cjs`, as keyframes `[time s, [lng, lat, alt m], bearing, pitch]`. The keys are joined with a Catmull-Rom spline, and the shot's clock eases in and out.

```bash
# Quick check: every 24th frame, no motion blur. Each frame's terrain clearance goes to check.json.
node website/tools/ad/flight.cjs test "$AD_WORK" --check 24

# Full render with 4 sub-frames per frame (motion blur, 180 degree shutter).
# Split into ranges to run in parallel.
node website/tools/ad/flight.cjs test "$AD_WORK" --sub 4 --from 0 --to 119
node website/tools/ad/flight.cjs test "$AD_WORK" --sub 4 --from 120 --to 239

# Blend the sub-frames (in linear light) and encode.
python3 -I website/tools/ad/blend.py "$AD_WORK/frames/test" 4 flight-test.mp4
```

Helpers for planning a path:

- `dem.cjs` prints an elevation grid, in hundreds of metres, for planning a line through a valley.
- `probe.cjs` lists the map engine's camera and sky features.

## UI shots and the edit (`render.cjs`, `edit.py`)

`render.cjs` films shots that drive the real UI: the DOC walk sheet, route planning by taps, press-and-hold for a grid reference, the aerial-to-Topo50 dissolve and Te Araroa. It records the taps and sheet positions in `meta.json`.

`edit.py` composes those shots into cuts (`hero`, `c15`, `c6`, `maker`) and formats (`916`, `45`, `11`, `169`), with captions, touch indicators and the end card.

```bash
echo "hook" | website/tools/ad/batch.sh
python3 -I website/tools/ad/edit.py hero out.mp4 --format 916 [--clean] [--audio track.wav]
python3 -I website/tools/ad/edit.py hero x --stills 1.5:a.png,13.2:b.png   # proof single frames
```

The first ad was cut this way. Its feedback:

- It should be one continuous shot, not cuts inside a phone frame.
- The music was poor.
- It must not say "Free".
- Te Araroa should be shown north-up.
- The camera bobbed.
- The offline beat was faked from screenshots.

`flight.cjs` is the replacement approach. The offline beat (`src_offline` in `edit.py`) expects real app footage, which has to be recorded on a device: see `native-wgpu/android/CAPTURE.md`.
