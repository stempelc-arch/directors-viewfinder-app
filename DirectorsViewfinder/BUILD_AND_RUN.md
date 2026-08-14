# Directors Viewfinder — Build & Run Guide

A SwiftUI + SwiftData iOS app scaffolded from the MVP spec. iOS 17+, iPhone + iPad.

## Open the project
1. Open `DirectorsViewfinder/DirectorsViewfinder.xcodeproj` in **Xcode 16 or newer**
   (the project uses file-system–synchronized groups, an Xcode 16 feature — every
   `.swift` file in the `DirectorsViewfinder/` folder is included automatically, so
   you never have to add files to the target by hand).
2. Select the **DirectorsViewfinder** scheme.
3. Set your signing team: project → target → **Signing & Capabilities** → pick your
   Apple ID team. The bundle ID is `com.colby.DirectorsViewfinder` — change it if needed.

## Run
- **Camera, depth (LiDAR), and video require a real device.** The Simulator has no
  camera, so the viewfinder preview will be black there. Build to a physical iPhone/iPad
  to exercise capture.
- First launch seeds 15 cinema-camera presets and 18 lens presets into SwiftData.

## What works now (MVP core)
- Projects: create, list, delete; assign a camera body + lens sets.
- Lens sets: create, add lenses from the bundled library or define custom lenses.
- Viewfinder: live preview, lens carousel, aperture/focus sliders, capture-config
  toggles (Ref / DOF / Meta / LUT), shutter with haptics, reference video recording.
- Review: still + metadata, **f-stop wheel** for post-capture DOF, RGB histogram,
  scene label + notes, save into the project.
- Storage: stills (JPEG), clips (.mov), and depth maps (.f32) saved to the app
  Documents folder; all metadata persisted in SwiftData.

## Known limitations / next steps (intentionally deferred)
- **DOF depth reconstruction:** depth is *saved* (`.f32`) but the review screen does
  not yet reload it into a `CIImage`, so DOF blur currently falls back to a uniform
  aperture-scaled blur. `DOFEngine.applyDepthBlur` already accepts a depth image —
  wire `ReviewView.loadDepthImage(...)` to rebuild a normalised grayscale `CIImage`
  from the saved buffer to get true depth-driven blur. (Marked with a comment in code.)
- **LUTs:** `.cube` parser + `CIColorCube` applier are implemented (`LUTLoader`), but
  no `.cube` files are bundled yet and the import/picker UI isn't wired. Drop `.cube`
  files into `Resources/` and add a picker to finish 2.3.
- **Live histogram** in the viewfinder is a placeholder strip; the real histogram runs
  in Review. Add an `AVCaptureVideoDataOutput` frame tap to make it live.
- **Scopes:** histogram only (per MVP). Waveform/vectorscope are Phase 2.
- **Export to Photos**, location tagging, and ML monocular depth fallback are stubs/next.

## File map
- `Models/Models.swift` — SwiftData models: CameraBody, Lens, LensSet, Project, Capture
- `Data/PresetLibrary.swift` — seeds bundled presets; `Data/CaptureStore.swift` — file I/O
- `Camera/` — `CameraManager` (AVFoundation) + `CameraPreview` (SwiftUI bridge)
- `Imaging/` — `DOFEngine`, `LUTLoader`, `Histogram`
- `Views/` — ProjectList, ProjectDetail, LensSet editors, Viewfinder, Review
- `Resources/CameraPresets.json` — 15 cameras + 18 lenses
