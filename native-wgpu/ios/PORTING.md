# Razorback Maps for iOS — port of the Android app

The iOS app is the Android app (`android/app/src/main/java/nz/ridgeline/nativeapp`)
rebuilt in Swift/UIKit, screen for screen, on the same Rust renderer
(`renderer/`, through `renderer/src/session.rs` and the C bridge `ios.rs`).
Each Kotlin file has a Swift counterpart of the same name and role; the UI
copies Android's sizes (dp → pt), colours, fonts and layouts.

Built and tested on GitHub's Mac machines (`.github/workflows/ios.yml`): the
renderer as a static library, the app with XcodeGen (`project.yml`), unit tests,
and UI tests that drive the app in the Simulator and save screenshots.

## Layout

- `project.yml` — XcodeGen project (app, unit tests, UI tests).
- `Razorback/Bridge/` — `ridgeline.h` (generated: `tools/ios-bridge.py`) and the bridging header.
- `Razorback/App/` — app delegate, main view controller (MainActivity).
- `Razorback/Core/` — pure logic, Foundation only (also compiled and tested on Linux).
- `Razorback/Map/` — the map view, tile loading, layers, labels (TerrainView, TileLoader, MapLayers…).
- `Razorback/UI/` — screens and controls (NativeUi, MapControls, NativeSheet, LayersUi…).
- `RazorbackTests/`, `RazorbackUITests/`.
- The bundled data is Android's `assets/` folder, shared (not copied).

## Status (Kotlin → Swift)

Legend: ☐ to do · ◐ in progress · ☑ ported and tested

| Kotlin | Swift | Status |
|---|---|---|
| NativeBridge.kt | Bridge/ridgeline.h + Map/Native.swift | ◐ |
| MainActivity.kt | App/MapViewController.swift | ◐ |
| TerrainView.kt | Map/TerrainView.swift | ◐ |
| (all others) | | ☐ |
