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
| NativeBridge.kt | Bridge/ridgeline.h (generated) | ☑ |
| RouteDomain, CameraMath, TopoLayers, MapSettings | Core/ (same names) | ☑ |
| VectorTile, TopographyStyle | Core/ — exact parity with Kotlin goldens (SwiftGoldens.kt) | ☑ |
| WalkRecords, WalkLines, WalkRecordStore | Core/WalkRecords.swift | ☑ |
| DocTracks, DocWalks, DocPages, DocRoute, WalkRoutes | Core/ (same names) | ☑ |
| WalkOptions, WalkDirections, TrackFollow | Core/ (same names) | ☑ |
| PlaceSearch, GpxCodec, MagneticModel, RouteHuts, TrackHits, BoundaryIndex | Core/ | ☑ |
| TeAraroa, HuntingAreas | Core/ (same names) | ☑ |
| DemSampling, RouteProfile, RouteController, RouteDatabase (RouteBlob) | Core/ (SQLite store: app) | ◐ |
| GestureMotion (and TwoFingerGesture) | Core/GestureMotion.swift | ☑ |
| MainActivity.kt | App/MapViewController.swift | ◐ |
| TerrainView.kt | Map/TerrainView.swift, Map/TerrainGestures.swift: uploads paced by UploadAdmission in rank order, provisional terrain interiors, demand, style, gestures, drawing only on change (renderer frame wake and fade delay), detail focus (SurfaceFocus) and recentring, residency and coverage (ResidentCoverage) | ◐ (CI) |
| DetailPolicy, SourceDemand | Core/TilePlanning.swift | ☑ |
| TileLoader, TileTransport, HttpTileBackend, NativeImagery, caches | Map/TileLoader.swift, Map/NativeImagery.swift: LINZ terrain, corrected overview imagery, shading taken out, gap blending, prepared terrain and composed-imagery caches (Core/PreparedCache.swift, with HttpFreshness), idle parent preload and prepare-ahead (ParentPreload in Core/TilePlanning.swift), residency read back from the renderer, coarse bootstrap and plan cache, progressive terrain (Core/MeasuredInterior.swift), shared elevation decodes, download-job limits, retry schedule, RAM tile cache, prediction, parked downloads, region prefetch, HTTP metrics (Core/Transport.swift) | ◐ (CI) |
| MapLayers, LayerCover, FlatSelection, NativeLabels (placement, line packets), PaintedName (layout) | Core/MapLayers.swift, Core/MapLabels.swift, Core/MapLayerRules.swift, Core/PaintedName.swift — tested on Linux against real LINZ tiles | ☑ |
| NativeLabels (atlas drawing), PaintedName (letter outlines) | Map/LabelRaster.swift (Core Text) | ◐ (CI) |
| NativeUi, MapControls, LayersUi, LocationUi, HuntingDetails | UI/ (same names); main screen layout in App/MapViewController.swift | ◐ (CI; Advanced has Android's options except the overview imagery ZIPs, left out on request; GPU textures applies after restart) |
| TrackSheet (huts, tracks, DOC walks, Te Araroa pages, live alerts), ElevationProfileView (ProfileIndex in Core) | UI/TrackSheet.swift, UI/TrackSheet+TeAraroa.swift, UI/ElevationProfileView.swift | ◐ (CI; Te Araroa offline download with OfflineUi) |
| PlannerUi (routes menu with search, route sheet, drawing along tracks, waypoint drag, GPX import/export/share), NativeSheet, RouteThumbnailView, RouteDatabase (SQLite) | UI/PlannerUi.swift, UI/NativeSheet.swift, App/RouteDatabase.swift | ◐ (CI) |
| OfflineUi (paint and region tabs, saved regions, Save as PDF), RegionFrame | UI/OfflineUi.swift | ◐ (CI) |
| OfflineStore, TileLoader.downloadRegion, stored detail (CacheCoverage) | App/OfflineStore.swift, Map/TileLoader+Offline.swift | ◐ (CI) |
| PaintedArea, CacheCoverage, TeAraroaOffline, PrintMap.plan, PdfLayout sizes | Core/PaintedArea.swift, Core/PrintPlanning.swift, Core/Gzip.swift | ☑ (tested on Linux) |

Each ported file's Kotlin tests are ported too (CoreTests/, run with `swift test
--build-system native` on Linux and by CI in the iOS Simulator).

Android loader pieces with no separate Swift file, and why:
TileTransport, HttpTileBackend, HedgedBodyCache, HttpCachePublisher and OkHttpCacheAccess
(URLSession and its URLCache do the HTTP, caching and connection sharing);
SharedLocalReads, DerivedReadGate, PreparedShortcut, PreparationControl,
PublishedReadHandle, LatestCamera, BoundedWrites (Android thread-pool, SQLite-handle and
GPU-thread plumbing; on iOS the prepared caches read directly, the camera lives on the
main thread, and writes go through one bounded background queue);
OverviewAttachments and OverviewDownload (imagery ZIPs: not wanted on iOS).
