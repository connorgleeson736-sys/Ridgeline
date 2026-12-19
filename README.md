# Razorback Maps

3D topographic maps and route planning for New Zealand: an Android and iOS app on one
shared Rust renderer, and the website at [razorbackmaps.co.nz](https://razorbackmaps.co.nz).

## What is where

| Folder | What it is |
|---|---|
| [`native-wgpu/`](native-wgpu/README.md) | The app. `renderer/` is the shared Rust (wgpu) renderer; `android/` the Android app (Kotlin); `ios/` the iOS app (Swift); `tools/` build and data tools; `checkpoints/` the latest Android test builds to download. |
| [`website/`](website/README.md) | razorbackmaps.co.nz: the web map, the walk, hut and Te Araroa pages, and its deploy tools. |
| `docs/history/` | Status reports, validation records and audits from earlier stages, kept for reference. |
| `.github/workflows/ios.yml` | Builds and tests the iOS app on GitHub's Macs, with screenshots. |

### Older apps (kept for their data)

The first versions of Ridgeline live on in `public/`, `capacitor/`, `android/`, `app/`,
`lib/`, `build/`, `checks/`, `scripts/`, `tools/` and `vendor/`: a MapLibre website, the
Capacitor "Ridgeline 3D" app and an earlier native Android app. They are no longer
developed, but the current app's build still reads some of their data (for example
`public/imagery-boundary-data.js` and `capacitor/overview-catalog.json`, in
`native-wgpu/tools/package-assets.mjs`), so they stay until that data moves.

## Building

- **Android:** `native-wgpu/tools/build-android.sh` (Rust renderer, unit tests, lint, APK).
- **iOS:** pushed commits build on GitHub (`ios.yml`); the iOS core tests also run on
  Linux with `swift test` in `native-wgpu/ios`.
- **Website:** `node build.mjs` and `npm test` in `website/`.

Project notes for coding agents are in [AGENTS.md](AGENTS.md).
