# Directors Viewfinder

A professional **cinema director's viewfinder** for iOS — turns an iPhone into an
on-set previsualization tool that simulates the exact field of view of ~65 real
cinema camera + lens + recording-format combinations, applies scientifically
derived film-emulation color grades in real time, and generates production-ready
PDF shot reports with slate, GPS/compass, and sun-position data.

Built as a full professional-grade iOS app (SwiftUI + SwiftData, iOS 18) — not a
toy demo. It's a from-scratch simulation of how a cinema camera actually sees a
scene, paired with a color pipeline built on physically-derived transforms rather
than eyeballed presets, and it ships with 650+ automated tests.

> Not distributed on the App Store — a personal engineering project built to
> professional standards for portfolio purposes.

## What it does

Point the phone at a scene, pick a camera body (ARRI ALEXA, RED V-RAPTOR, Sony
VENICE, Panavision DXL2, …), a lens from a real focal-length set, and a recording
format/aspect ratio — the live preview crops and scales to show *exactly* what
that rig would frame, at the correct horizontal field of view. Apply a film
emulation, hit record, and get a graded still or clip with full production
metadata baked in, ready to drop into a PDF shot report.

## Core features

**Cinema camera & lens simulation**
- ~65-camera library (ARRI, RED, Sony, Panavision, Blackmagic, Z CAM, Kinefinity,
  Fujifilm, Panasonic, …) with real sensor dimensions and recording formats
- Field-of-view math that matches the live preview, captured stills, gallery
  thumbnails, and PDF reports pixel-for-pixel — one canonical crop everywhere
- Per-project lens sets with individual lens selection (choose 5 of 8 primes, etc.)
- AR "Stand In" mode — places human-scale reference figures in the frame via
  ARKit with real person-occlusion, so a director can block a shot without an
  actor present; automatically gates/clamps lens choice to what the AR session
  can actually represent

**Color science, derived not eyeballed**
- Full scene-referred pipeline: Apple Log → camera-native log curve (LogC3,
  S-Log3, F-Log2, …) → gamut rotation (Rec.2020 → camera gamut) → film-emulation
  LUT, built from analytic OETF transforms rather than hand-tuned curves
- 22+ film stock/simulation looks (Kodak 2383, Fuji 3513DI, and the full Fujifilm
  film-simulation line) rebuilt as **display-referred looks** that grade the
  iPhone's own processed image — so exposure/white-balance normalize for free
  instead of fighting a floating log signal indoors
- Non-destructive grading: the master image is stored clean, the grade is applied
  on demand and re-renders identically in the live monitor, gallery, share sheet,
  and PDF
- A live "Color Check" export pipeline lets you verify device color accuracy
  against the original LUT in DaVinci Resolve — an objective, ground-truth
  accuracy test, not a vibe check
- User-LUT import with an auto-detecting wizard (reads `.cube` headers, bakes
  scene-referred LUTs into display-referred looks in-app)

**On-set capture workflow**
- Full production slate (scene/shot, int/ext, day/night, named locations, camera
  movement) with live sync between the phone and a companion iPad app over
  Multipeer Connectivity, including an asset-cache manifest so re-connecting
  never re-transfers a capture the iPad already has
- GPS + compass-referenced sun/moon position tracking, with a satellite shadow
  map and an altitude-over-time elevation graph per capture
- Live video scopes (histogram, waveform, vectorscope) and a signal-integrity
  diagnostic to verify the camera is actually delivering clean Apple Log
- 16 camera-movement pictograms (dolly, crane, pan, tilt, truck, …), derived
  purely from CoreGraphics vector math, burned into reports

**Reporting & distribution**
- Auto-generated PDF shot reports: production slate, full technical spec, color
  pipeline recipe (expressed as a *real* cinema-camera grading chain, e.g.
  "ARRI ALEXA Mini LF → Cineon → Kodak 2383 → DCI-P3"), shadow map, sun-position
  graph, and production branding/logo
- A home-screen widget (WidgetKit) showing the active production's slate and
  last capture, with deep links straight into the gallery or a running take
  from the lock screen
- iPhone 16 Camera Control button support — launches directly into the
  viewfinder of the last-open project

## Engineering highlights

- **Single source of truth for FOV math** shared by the live preview, capture
  pipeline, gallery, and PDF renderer — a bug class (four different crops of the
  same shot across four screens) was found and fixed by unifying this
- **Analytic color transforms** (`CameraLogCurve`, `*Transfer` OETFs) instead of
  baked presets, so every LUT's behavior can be verified mathematically and
  locked with regression tests (`ConformCubeAccuracyTests`) rather than "it
  looked right that one time"
- **Performance-profiled SwiftUI**: per-frame camera output (graded preview,
  scopes) was split out of the main `ObservableObject` into a dedicated
  `LiveMonitor`, because a single `@Published` change on a shared object was
  re-rendering a 2,500-line view body at 30–60 fps
- **Thread-safety fixes found via flaky parallel tests** (an unguarded LUT cache
  that could race and silently render a graded capture clean) — caught by the
  test suite, not by a device bug report
- 650+ Swift Testing (`@Test`/`@Suite`) tests covering color math, geometry
  parity, companion sync protocol, and UI state machines

## Tech stack

Swift, SwiftUI, SwiftData · AVFoundation & Core Image (capture + live grading) ·
Metal (`CIColorCube` live preview) · ARKit + SceneKit (Stand In) · MapKit
(shadow maps) · WidgetKit · ExtensionKit (Locked Camera Capture) ·
MultipeerConnectivity (companion iPad sync) · PDFKit · Swift Testing

## Project layout

```
DirectorsViewfinder/
├── DirectorsViewfinder/          # App target
│   ├── Models/                   # SwiftData models
│   ├── Imaging/                  # FOV engine, color pipeline, LUT system
│   ├── Camera/                   # AVFoundation capture, live monitor
│   ├── StandIn/                  # ARKit reference-figure mode
│   ├── Views/                    # SwiftUI screens
│   ├── Data/                     # PDF reporting, companion sync, deep links
│   └── Resources/                # Bundled LUTs, film emulations, sky-map assets
├── SlateWidget/                  # Home-screen widget extension
├── CameraCaptureExtension/       # Locked Camera Capture extension
└── DirectorsViewfinderTests/     # 650+ Swift Testing tests
```

## Building

Open `DirectorsViewfinder/DirectorsViewfinder.xcodeproj` in Xcode 16+ and run
(⌘R) or test (⌘U) against an iOS 18 simulator or device. From the CLI:

```bash
xcodebuild -project DirectorsViewfinder/DirectorsViewfinder.xcodeproj \
  -scheme DirectorsViewfinder \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' test
```

The camera, ARKit, and Camera Control features require a physical device — the
simulator has no camera. The Locked Camera Capture extension and App Group
capability require a paid Apple Developer Program account to sign and are
currently detached from the build for that reason (see inline comments in the
project entitlements).

## License & attribution

Source is shared for portfolio review. The app bundles a small number of
third-party assets under their own licenses (a CC BY 2.0 reference photo, an
Adobe Stock–licensed figure sheet baked into non-extractable reference art) —
see [`ATTRIBUTIONS.md`](ATTRIBUTIONS.md) for details.
