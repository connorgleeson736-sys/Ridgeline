# Recording flyover footage (capture mode)

Scripted, repeatable camera flights for the ad (Razorback ad brief, section 6). The
flight is a smooth curve through keyframes with an eased start and finish, so there
are no hand-gesture wobbles. The same flight gives the same frames on every run, so
an aerial pass and an NZ Topo pass line up for a cross-dissolve.

Code: `app/src/main/java/nz/ridgeline/nativeapp/CaptureMode.kt` (the adb control) and
`CaptureFlight.kt` (the path, unit tested in `CaptureFlightTest.kt`).

## Get a capture build

Capture mode is in debuggable builds and builds made with `-PridgelineCapture=true`. It
is never in a store build. For smooth 60 fps footage use the optimized build:

- **On GitHub:** Actions → Android → Run workflow → tick **capture**. The APK is the
  `android` artifact.
- **By hand:**

```bash
RIDGELINE_GRADLE_PROPERTIES=-PridgelineCapture=true native-wgpu/tools/build-android.sh
```

## Before recording

- In Layers, turn off **power saving** and **Lower resolution while moving**. The log
  warns you if either is on.
- Pick the base layer: LINZ aerial or NZ Topo. Never Satellite (see the brief).
- For Flyover C, turn on the Te Araroa layer.
- Close any open sheet. The flight hides buttons, sheets and the system bars unless
  you pass `--ez chrome true`.

## Fly

Start the screen recording (`adb shell screenrecord`, or `scrcpy --record` for 60 fps),
then run one of these:

```bash
adb shell am broadcast -a nz.ridgeline.nativeapp.CAPTURE --es path aoraki
```

```bash
adb shell am broadcast -a nz.ridgeline.nativeapp.CAPTURE --es path south-island
```

```bash
adb shell am broadcast -a nz.ridgeline.nativeapp.CAPTURE --es path mueller
```

Each flight goes through these steps:

1. A rehearsal pass, which loads the tiles.
2. A hold on the first frame (3 s, until it's drawn).
3. The take.
4. One still second at the end.

Use the take, between `take start` and `take end` in the log:

```bash
adb logcat -s RazorbackCapture
```

A touch on the map stops the flight. To stop it from adb:

```bash
adb shell am broadcast -a nz.ridgeline.nativeapp.CAPTURE --es path stop
```

| Extra | Meaning | Default |
|---|---|---|
| `--es path` | `aoraki`, `south-island`, `mueller`, `pose` or `stop` | none |
| `--es keys` | your own keyframes, in place of a preset (see below) | none |
| `--ef seconds` | length of the take | the preset's |
| `--ef ramp` | share of the take spent speeding up, and slowing down (0 to 0.5) | 0.25 |
| `--ez rehearse` | fly once first so the tiles load | true |
| `--ef hold` | seconds on the first frame before the take | 3 |
| `--ez chrome` | keep the app's buttons and sheets visible (for UI shots) | false |

## Your own path

The presets are starting points, and their heights are estimates. To make your own:

1. Move the map by hand to each keyframe you want.
2. At each one, log the camera:

```bash
adb shell am broadcast -a nz.ridgeline.nativeapp.CAPTURE --es path pose
```

3. Each log line looks like `Keyframe: lon,lat,zoom,bearing,pitch,height`. Join the
   lines with `;` and fly them:

```bash
adb shell am broadcast -a nz.ridgeline.nativeapp.CAPTURE --es keys "170.118,-43.625,13.6,18,74,2400;170.159,-43.566,13.4,34,68,3450" --ef seconds 12
```

Keyframes are evenly spaced in time, so space them evenly along the path for an even
speed.
