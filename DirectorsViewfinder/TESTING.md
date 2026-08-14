# Testing & Logging — Directors Viewfinder

This document covers the new unit-test suite and the logging system, and how to
run/extend them.

## Running the tests

A `DirectorsViewfinderTests` unit-test target is now wired into the project with a
shared **DirectorsViewfinder** scheme.

1. Open `DirectorsViewfinder.xcodeproj` in Xcode.
2. Select the **DirectorsViewfinder** scheme and any iOS Simulator (e.g. iPhone 15 Pro).
   The logic tests do not need a physical device.
3. Press **⌘U** (Product ▸ Test), or open the Test navigator (**⌘6**) and run individual
   suites.

From the command line:

```
cd "DirectorsViewfinder"
xcodebuild test \
  -project DirectorsViewfinder.xcodeproj \
  -scheme DirectorsViewfinder \
  -destination 'platform=iOS Simulator,name=iPhone 15 Pro'
```

If a test fails, copy the failure text (the `#expect(...)` line and the recorded values)
back into chat and I'll fix it.

## What's covered

The suite targets deterministic, device-independent logic — the parts that can
silently break as the app grows (159 tests across 38 suites):

| Suite | File | What it locks down |
|-------|------|--------------------|
| FOVEngine | `FOVEngineTests.swift` | cinema HFOV, anamorphic squeeze, zoom-factor derivation (tooWide / clamped / normal), on-screen crop rect, camera-library integrity (unique IDs, positive dimensions) |
| UnitsManager | `UnitsManagerTests.swift` | metric/imperial distance, weight, length, image-circle, unit labels |
| DOFEngine | `DOFEngineTests.swift` | hyperfocal formula, near/far limits, infinite far past hyperfocal, aperture/focal monotonicity, DOFResult display + flags |
| HistogramCalculator | `HistogramTests.swift` | BGRA binning against synthetic pixel buffers (solid colour, black, white), Rec.709 luma weights, subsampling totals |
| SolarCalculator | `SolarCalculatorTests.swift` | phase-boundary classifier, sun-position invariants (N + S hemisphere), shadow geometry, SunData Codable round-trip |
| LUTLoader | `LUTLoaderTests.swift` | `.cube` dimension detection, RGBA payload sizing, metadata skipping, rejection of malformed / 1D / undersized cubes |
| Waveform + Vectorscope | `ScopesTests.swift` | column bucketing, channel separation, U/V chroma projection (grey→origin, red→+Cr, blue→+Cb), plane bounds, subsample cap |
| MoonCalculator | `MoonCalculatorTests.swift` | phase-label/icon boundaries, full/new-moon illumination, position invariants, refraction-aware horizon |
| Models | `ModelsTests.swift` | sensor diagonal + CoC, lens aperture stops / zoom detection, Project scope-colorspace storage + fallback, Capture↔SunData round-trip, LiveScopeMode cycle |
| LensCatalog | `LensCatalogTests.swift` | JSON decoding, image-circle median + coverage fallback, type flags, display formatting, search haystack |
| Imaging helpers | `ImagingHelpersTests.swift` | frame-guide geometry (fit/no-fit/centering), lens-coverage % + vignetting, camera colour-profile lookup + fallback, log-curve transform names, LayerState enabled list + Codable, MetadataOverlay field formatting (incl. compass) |
| Capture pipeline | `CapturePipelineTests.swift` | CaptureStore disk round-trips (save/reload image, unique names, video move, missing-file nil), CaptureConfig defaults, BarsRenderer letterbox geometry (passthrough vs. inset+black), PDFReporter producing a valid multi-page PDF with correct title + page-count behaviour + grade-layer on/off |
| Non-destructive grade | `GradeRendererTests.swift` | GradeRenderer grade-presence (nil/empty/none = no grade), true-passthrough identity when ungraded, unresolvable-id fallback, Capture.gradeLUTID metadata round-trip + clean-original guarantee |

The tests use **Swift Testing** (`@Test` / `#expect`) and `@testable import
DirectorsViewfinder`, so they can reach internal types.

A few suites (CaptureStore, PDFReporter, BarsRenderer) touch the real Documents /
temp directory and do genuine UIKit/PDFKit rendering. They run against the host
app (the test target's `TEST_HOST`) and clean up the files they create, so they're
safe to re-run. They are still simulator-friendly — no camera required.

### Deliberately not covered yet
Camera/AVFoundation capture, ARKit Stand-In, depth blur on real frames, and other
device-only paths can't run on a simulator or in CI. Those are best verified on device;
the logic underneath them (FOV, DOF, scopes) is what these tests pin down.

## Logging

`Data/AppLog.swift` adds a thin wrapper over Apple's unified logging (`os.Logger`).
All scattered `print()` calls were replaced with categorized loggers:

```swift
AppLog.camera.debug("pre-selected format: \(dims)")
AppLog.capture.error("No image data available")
AppLog.lut.info("selected format …")
```

Categories: `camera`, `capture`, `lut`, `imaging`, `data`, `viewfinder`, `standIn`,
`sky`, `general`, all under subsystem `com.colby.DirectorsViewfinder`.

**Viewing logs:** open **Console.app**, select your device/simulator, and filter by
subsystem `com.colby.DirectorsViewfinder`. Narrow further by category. `error` / `fault`
are always recorded; `debug` / `info` are effectively free in Release and ideal for
the high-volume capture/format paths.

**Why this matters for "know early and often":** errors during capture, LUT format
selection, preset seeding, and PDF export now surface as searchable, level-tagged log
entries instead of console noise that vanishes — so a regression is visible the moment
it happens.

## Adding more tests

The test target uses a file-system-synchronized group, so **any new `.swift` file you
drop into `DirectorsViewfinderTests/` is picked up automatically** — no need to edit the
project file. Mirror the existing pattern: one `@Suite` per type, `#expect` for
assertions, `try #require(...)` to unwrap optionals.
