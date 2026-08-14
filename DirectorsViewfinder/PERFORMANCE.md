# Performance pass — live scope path

This pass targeted the one path that runs continuously while the viewfinder is
open: the per-frame video-data delegate that drives the live scopes (histogram,
waveform, vectorscope). Everything else (DOF render, PDF export, LUT parsing) is
on-demand, not per-frame, so it isn't the bottleneck.

## What was slow

**1. All three scopes computed every frame, even though only one is visible.**
The viewfinder shows a single scope at a time (`switch scopeMode`), but both the
normal camera delegate (`CameraManager.captureOutput`) and the Stand-In AR scope
path (`StandInARView.computeScopes`) computed the histogram **and** waveform
**and** vectorscope on every processed frame. That's three full scans of the
pixel buffer when one would do.

**2. Waveform rebuilt and grew its column arrays from empty each frame.**
`WaveformCalculator` allocated 128 `[UInt8]` sub-arrays and `.append`-ed into
them with no reserved capacity, so each frame triggered repeated geometric
reallocations as the columns filled.

**3. Dead index variable.** The full-res waveform path carried a `var i` that was
incremented every pixel but never read.

## What changed

| Fix | File | Effect |
|-----|------|--------|
| Compute only the on-screen scope | `CameraManager.swift`, `StandInARView.swift` | ~3× fewer pixel-buffer scans per frame on the live path (1 scope instead of 3) |
| New `activeScope` mirror, wired from the viewfinder | `CameraManager`, `StandInManager`, `QuickViewfinderView` | the delegates know which single scope to compute; `nonisolated(unsafe)` for lock-free reads on the video queue |
| Reserve column capacity up front | `Scopes.swift` (both compute paths) | removes per-frame reallocation churn in the waveform |
| Remove dead `var i` | `Scopes.swift` | minor; clears a warning and a wasted increment |

The LUT/Apple-Log preview path was reviewed and is already correct: parsed
`.cube` cubes are cached by key (`_transformLUT` / `_gradeLUT`) and the
range-expansion `CIFilter` is built once, so nothing re-parses LUTs per frame.
The histogram calculator was already efficient (fixed 256-int bins).

## Behaviour is unchanged

Switching scopes still updates instantly — `activeScope` is set in the same
`onChange(of: scopeMode)` and activation handlers that already toggled
`scopesEnabled` / `scopesWanted`. The inactive scopes simply stop being
recomputed; their last value (or `.empty`) stays in place, and nothing reads
them while they're off screen.

## Camera-freeze fix (Stand-In AR scope path)

**Symptom:** opening the viewfinder froze the feed; log showed
`ARSession: The delegate is retaining N ARFrames. The camera will stop
delivering camera images…`.

**Cause:** `StandInARView.session(_:didUpdate:)` grabbed `frame.capturedImage`
(a `CVPixelBuffer` from ARKit's small frame pool) and dispatched it to a
background queue for scope math. ARKit recycles only a handful of frame buffers;
holding one past the next frame — and the heavy scope math meant several piled
up — makes ARKit stall the camera.

**Fix:**
- Copy ARKit's buffer into our **own** `scopeBuffer` *synchronously* on the
  delegate thread (`renderIntoScopeBuffer`), so the ARFrame is released the
  instant `didUpdate` returns. The background queue now only ever touches our
  owned buffer — never `frame.capturedImage`.
- Added a `scopeBusy` flag (NSLock-guarded) that **drops** frames while a scope
  computation is in flight, instead of queueing them. This caps the work and
  prevents backlog regardless of how heavy the active scope is.

The normal (non-AR) camera path was checked and is safe: it reads the sample
buffer synchronously and only captures the resulting value types into the
`@MainActor` task.

## Camera↔ARKit handoff fix (Stand-In freeze + capture failure)

**Symptoms:** after the ARFrame fix, opening the viewfinder with Stand-In active
still misbehaved — stills failed with `[Capture] Photo output connection
inactive/disabled. Active: false`, and the log flooded with
`FigCaptureSourceRemote err=-17281`.

**Root cause:** the AVCaptureSession and the ARSession both want exclusive
access to the back camera, and the handoff between them was **fire-and-forget**:

- On entering `.arkit` mode the code called `camera.stop()` (async) and set
  `feedMode = .arkit` in the same breath. `arSession.run()` (from the ARView's
  `makeUIView`) then fired *before* the AVCaptureSession had released the camera
  → collision → `err=-17281` retry storm.
- On the `.arkit → .capture` auto-switch, `restartAfterAR()` was called
  immediately after flipping `feedMode`, racing the (async) ARView teardown that
  pauses the AR session — so it tried to `startRunning()` while ARKit still held
  the camera, and spun its 8× retry loop flooding the log.
- `shoot()` decided how to capture purely from `feedMode`. During a handoff
  desync (ARKit owns the camera but `feedMode != .arkit`), it fired into the
  stopped `photoOutput` → "connection inactive".

**Fixes:**
- Added `CameraManager.stopAndWait { }` — stops the session and runs the
  completion only *after* `stopRunning()` returns (camera actually released).
  Both the initial `.arkit` activation and the `.capture → .arkit` switch now
  gate the ARSession start on this, so AVCapture fully releases before ARKit
  grabs the camera.
- On the `.arkit → .capture` switch, explicitly `arSession.pause()` **before**
  `restartAfterAR()`, so the camera is released before AV tries to reacquire.
- `restartAfterAR()` now early-returns if already running and logs success/
  failure (so a stuck handoff is visible instead of a silent flood).
- `shoot()` now routes by **actual** camera ownership: if Stand-In is active and
  the AV session isn't running, it snapshots the AR view regardless of
  `feedMode`; and it refuses to fire a doomed capture into a stopped session,
  surfacing a "camera settling" message instead.

## Worth doing later (not done here)

- **vDSP / Accelerate for binning.** The histogram and scope scans are scalar
  loops; `vImageHistogramCalculation` or `vDSP` could vectorise them. Worth it
  only if profiling on-device shows the scope still costs measurable frame time
  after the "compute one" change.
- **Reuse scope output buffers across frames.** The calculators still return
  fresh `WaveformData` / `VectorscopeData` each call. A double-buffered pool
  would cut the remaining allocation, but adds complexity — defer until a
  Time Profiler trace justifies it.

These are deliberately left for an Instruments-guided pass rather than guessed at.
