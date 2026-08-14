# Directors Viewfinder — Project Guide

A professional iOS **cinema director's viewfinder** app (SwiftUI + SwiftData).
Simulates pro cinema camera + lens + recording-format field of view on an iPhone,
captures stills/clips with rich metadata, applies non-destructive color grades
(film/look LUTs), shows live video scopes, and generates PDF shot reports.
**Not** shipped to the App Store — built as a full professional dev project.

> This file is the handoff/context for continuing work in Claude Code (VS Code).
> It was migrated from a Cowork session. Treat it as the source of truth for
> intent and current state; verify specifics against the code.

## How to build & test

- Open `DirectorsViewfinder/DirectorsViewfinder.xcodeproj` in Xcode.
- Run the app with ⌘R; run the test suite with **⌘U** (Swift Testing framework).
- From CLI: `xcodebuild -project DirectorsViewfinder/DirectorsViewfinder.xcodeproj \
  -scheme DirectorsViewfinder -destination 'platform=iOS Simulator,name=iPhone 15 Pro' test`
- **There is no Swift toolchain available to the previous (Cowork) assistant**, so
  none of the recent changes have been compiled. First task in VS Code: build + run
  the tests and fix any compile errors before adding features.
- Target: iOS 18. ~24 test files under `DirectorsViewfinderTests/` (Swift Testing,
  `@Test`/`@Suite`). Build tests into everything — this is a standing requirement.

## Project layout

- `DirectorsViewfinder/DirectorsViewfinder/` — app source
  - `Models/Models.swift` — SwiftData @Models: `Project`, `LensSet`, `Lens`,
    `Capture`, `CameraBody`, `ProjectLocation`.
  - `Imaging/FOVEngine.swift` — `CinemaCamera`/`RecordingFormat`/`AspectRatio` +
    `CinemaLibrary` (the camera database, ~53 cameras) + FOV→zoom math.
  - `Imaging/CameraColorProfile.swift` — `CameraLogCurve`, `CameraColorProfile`,
    `CameraColorLibrary` (maps camera id → log curve + gamut).
  - `Imaging/ColorPipelineEngine.swift` — `LUTGrade`, the AppleLog→CameraLog→LUT
    pipeline, `FilmEmulationLibrary`.
  - `Imaging/LUTLibrary.swift`, `LogInputSpace.swift`, `*Transfer.swift` (analytic
    OETFs: AppleLog, LogC3, FLog2), `GradeRenderer.swift`.
  - `Views/` — `ProjectListView`, `ProjectDetailView`, `QuickViewfinderView`
    (the viewfinder), `ReviewView`, `GalleryView`, `SlateView`, `LUTModeView`.
  - `Data/PDFReporter.swift` — PDF shot report generation.
  - `Resources/TransformLUTs/`, `Resources/FilmEmulations/` — bundled `.cube` LUTs.
- The Xcode project uses **`PBXFileSystemSynchronizedRootGroup`**: any file added
  under `DirectorsViewfinder/` (source OR resource) is auto-included in the target —
  no manual pbxproj edits needed. Only `Info.plist` is excepted.

## Architecture notes / invariants

- **Camera source of truth is `CinemaLibrary` (FOVEngine.swift)** — the SAME list the
  viewfinder and the New Project picker both use. `Project.cinemaCameraID: String`
  stores the chosen camera's id. Legacy `Project.cameraBodyID: UUID?` (from the older
  `CameraBody` @Model) is kept only for back-compat; `Project.resolvedCinemaCamera(bodies:)`
  resolves id-first, then falls back to nearest-sensor matching for old projects.
- **Color pipeline = AppleLog → CameraLog → grade LUT.** Every camera id in
  `CinemaLibrary` must resolve to an exact `CameraColorProfile` in
  `CameraColorLibrary.table` (keyed by the real ids). A name-substring `fallback`
  exists only as a safety net. Log transforms are bundled `AppleLog_to_X.cube` files.
- **Grades are non-destructive.** Stills are saved CLEAN (Apple Log); the grade is a
  `LUTItem.id` stored on `Capture.gradeLUTID` and re-applied on demand by `GradeRenderer`
  (gallery thumbnails, share, PDF). `LUTGrade.resolve(fromID:)` maps a stored id →
  the right grade case (none / lookLUT / userLUT).
- **Deleting a Project/Capture: cascade removes the SwiftData rows but NOT the image
  files on disk.** Always call `CaptureRenderer.invalidateThumbnail(cap)` +
  `CaptureStore.deleteCapture(cap)` for each capture before `context.delete(...)`.
- SwiftData migrations here are lightweight (added optional/defaulted props + new
  @Models). The `ModelContainer` schema list lives in `DirectorsViewfinderApp.swift`.

## Working style (from the project owner)

- Prefer being asked **multiple-choice questions** when there's a real decision.
- Build tests into everything; include a verification step.
- Keep responses concise and direct.

## Current state (recent work — verify by building)

Camera library + color pipeline:
- Expanded `CinemaLibrary` to ~53 cameras (added RED V-RAPTOR/XL, KOMODO/KOMODO-X,
  Panavision DXL/DXL2, Sony FX3/a7SIII/a1, Panasonic S1H/GH7, Z CAM E2 line,
  Kinefinity MAVO Edge, **Fujifilm GFX ETERNA 55**). Specs web-researched.
- Rebuilt `CameraColorLibrary.table` to key on the real `CinemaLibrary` ids so every
  camera gets an exact log/gamut profile (previously most fell through to fallback).
- Added `CameraLogCurve.fLog2` for the GFX ETERNA (F-Log2 C / F-Gamut C). Generated a
  dedicated **`Resources/TransformLUTs/AppleLog_to_FLog2.cube`** (33³, from AppleLog
  decode → scene-linear → FLog2 encode) so the live preview is pixel-exact and matches
  the analytic still-path encode. Pairs with the bundled Fuji film-sim LUTs.

Luts tab (new bottom tab, between Lenses and Gallery — `AppTab.luts = 3`):
- `Views/LutsView.swift` mirrors the Lenses tab: two segments — **Library** (every
  preinstalled LUT, searchable + grouped by category) and **User** (import/preview/delete
  `.cube`). A shared preview pane at top shows the selected LUT on a standardized test
  frame; tap to A/B against the original.
- `Imaging/LutCatalog.swift` categorizes the bundled LUTs into Film Prints, Fuji Film
  Simulations, Creative Looks (Log Transforms are intentionally HIDDEN), reusing
  `FilmEmulationLibrary` + bundle scans. `Imaging/LutPreviewRenderer.swift` loads the
  bundled **`Resources/LutTestFrame_LogC3.png`** — a photographic reference still ("Morning
  Routine" by Gumilang Aryo Sahadewo, CC BY 2.0, see ATTRIBUTIONS.md; skin tones + warm key +
  smoke highlights + deep shadows) stored in NATIVE LogC3 / AWG3 16-bit (source sRGB → linear →
  Rec.709→AWG3 → LogC3, so the shared conform round-trips it exactly; verified err 0.0). Film
  prints (LogC3) → applied DIRECTLY; Fuji sims →
  conformed analytically `LogC3Transfer.decodeToLinear` → target OETF
  (`FLog2Transfer.encodeToFLog2`, …); the bundled "creative looks" are authored for
  **Rec.709 display input** (e.g. "Rec.709 Neutral" is an identity LUT) so they conform
  LogC3 → `Rec709Transfer.encodeToRec709` first (`LutCatalog.creativeLookIDs`). The
  single-file Demystify print stocks (Kodak 2383/2393, Fuji 3513/3521, Agfa CP-30) are
  excluded from the library. **Do NOT route the preview
  through the `AppleLog_to_LogC3` cube** — it compresses the signal (lifts blacks to
  ~0.28), which washed out every print/look (Fuji survived because it used
  `AppleLog_to_FLog2`). **Also critical:** the preview CIContext uses
  `.workingColorSpace: NSNull()` + sRGB output (mirrors `CaptureRenderer`); a managed
  working space colour-manages the raw code values before the `CIColorCube` and the grade
  lands wrong. The rendered frame is then **tagged with the colour space the LUT outputs**
  (`LutPreviewRenderer.outputColorSpace(for:)`: DCI-P3 prints → `dcip3`/gamma 2.6, else
  Rec.709) so iOS colour-manages it to the screen — without this the DCI-P3 variants
  (gamma 2.6) display washed. All pitfalls are guarded by `LutPreviewDiagnosticsTests`.

New Project / Project pages:
- Rebuilt New Project sheet: production Title doubles as the project name (removed the
  redundant Name field); removed free-text Location + Director-notes fields. Searchable
  camera picker (`CinemaCameraPicker`), `RecordingFormatPicker`, and a lens picker
  (`LensSelectionView`) that lets you choose INDIVIDUAL lenses from a set (e.g. 5 of 8).
- `Project.selectedLenses: [Lens]` (subset) + `Project.effectiveLenses` (selected, else
  union of sets). The viewfinder follows the project's chosen lens subset.
- **Default look per project**: `Project.defaultLUTID`; `DefaultLookPicker` in New Project
  + Project Settings; the viewfinder applies it on open (once, only if no grade chosen
  that session).
- **Named locations**: `ProjectLocation` @Model; assign per shot in the slate + capture
  review; a named location replaces the GPS coords in gallery/report (`Capture.locationDisplay`,
  coords still stored). Managed in Project Settings + New Project.
- **Multi-select delete on the projects list** (Select mode, Select All, bottom-bar Delete,
  confirmation) — mirrors the project gallery's multi-select. Delete cleans capture files.

PDF reports (verified: app + 358 tests build/pass on iPhone 17 Pro sim):
- **Production slate graphic** on each capture page (right column, under the color
  pipeline): a clean ink-header + label/value grid — Production, Director, Director of
  Photography, Interior/Exterior, Day/Night, Location — no abbreviations. Fields come from
  `PDFReporter.slateFields(capture:project:)` (pure/testable; per-shot slate overrides win,
  else project crew metadata). The duplicated Int/Ext·Day/Night + Location rows were removed
  from the left spec column. Scene labels now spell out "Scene 1" (header + shot index), not "SC 1".
- **Production logo** (`Project.productionLogoData`, externally-stored PNG; SVG/PNG/JPEG upload
  via `LogoImporter`, SVG rasterized to PNG through an off-screen WKWebView at import). Uploaded
  in New Project + Project Settings via `ProductionLogoPicker`. Featured LARGE on the report
  cover, small at the right of every other page's footer, and — when the Generate Report
  "Logo Watermark" toggle (`PDFReportConfig.logoWatermark`) is on — centered + scaled +
  semi-transparent over each still.

Framing parity (viewfinder ↔ gallery ↔ report) — the FOV crop:
- **The captured master is the full phone-sensor frame; only the cinema-aspect CROP
  makes it the framed shot.** Bug: `CaptureRenderer.render` only composited a frame
  when `fovRatio > 1` (tooWide), so a normal capture (e.g. ALEXA Mini LF 35mm) showed
  the FULL sensor in the gallery — taller + wider than the 1.85 the viewfinder framed.
  Separately the live feed filled the whole screen while `FramingOverlay` pillarboxed
  the cinema frame inside it, so the live frame spanned only ~85% of the cinema HFOV
  (tighter than the still). Three surfaces, three framings.
- **Fix = one canonical frame everywhere: cinema HFOV × selected aspect.**
  `CaptureRenderer.cinemaFramed` (tooWide bars, then `cropToAspect`) is now applied to
  the gallery detail render AND grid thumbnails (every thumbnail path), so they match
  the PDF (which already cropped to aspect). `aspectCropRect`/`cropToAspect` moved to
  `CaptureRenderer`; `PDFReporter` forwards to them (shared math). The live viewfinder
  feed is now confined to `FOVEngine.cropRect(aspect, screen)` and aspect-fills it, so
  its full width = cinema HFOV (matches the still); tooWide/clamped keep the old
  full-screen + scaleEffect behavior. Locked by `GeometryParityTests.AspectCropParityTests`.
  NOTE: the live-feed layout change needs an on-device look (sim has no camera).

ROOT-CAUSE FIX — film prints expect CINEON, not LogC3 (the "LUTs look wrong in every way" bug):
- **The bundled "Resolve Film Look LUT" matrix prints declare `Input: Cineon Log`, NOT ARRI LogC3.**
  Every `Rec709/DCI-P3 <Kodak 2383 / Fuji 3513DI> D55/D60/D65.cube` header says Cineon. The whole
  pipeline (and the Luts preview) conformed to LogC3, so the prints got a signal ~17% off at
  mid-gray (Cineon 18% ≈ 0.457 vs LogC3 ≈ 0.391), per-channel — washed/dark/cast/"doesn't look like
  the stock", EVERYWHERE. (Only the Demystify `ArriLogC3AWG3_*` single-file prints are truly LogC3,
  and they're excluded from the catalog.) The previous "match the preview" effort never looked right
  because the PREVIEW had the same wrong-input bug.
- **Fix:** new `Imaging/CineonTransfer.swift` (standard Kodak Cineon OETF, refBlack 95 / refWhite 685);
  `LogInputSpace.cineon`; regenerated `AppleLog_to_Cineon.cube` TRANSFER-ONLY (the old one was a
  broken linear ramp). `LUTInputClassifier.inputSpace(forFilename:)` now READS each `.cube`'s header
  `Input:` line (authoritative, cached) — so a LUT classifies by what it actually declares, not a
  name guess; drop-ins self-classify. Locked by `ConformCubeAccuracyTests.cineon` + Cineon recipe/
  GradeRenderer tests. The report (`ColorRecipe`) now prints "… → Cineon → <stock>" automatically.
- **ONE shared grade engine: `Imaging/LutGradePipeline.graded(_:sourceLog:lut:)`.** Both the Luts
  PREVIEW (`LutPreviewRenderer`, source `.logC3`) and the still CAPTURE/gallery/report
  (`GradeRenderer`, source `.appleLog`) call it — so a LUT renders IDENTICALLY in the preview tile and
  on a real capture, by construction. It conforms via the analytic `*Transfer` OETFs (`LogPipeline.encode`
  is the shared scene-linear→log table); the live `ColorPipelineEngine` still uses the `AppleLog_to_X`
  cubes for GPU speed, locked to those same transfers by `ConformCubeAccuracyTests`. GradeRenderer no
  longer uses the cubes directly (it's analytic now).
- **PROOF, not vibes:** `LutPreviewConformTests.captureMatchesPreviewEndToEnd` feeds ONE frame through
  the real capture path and the real preview path and requires pixel parity for EVERY catalog LUT.
  In-app: the Luts tab's **checkmark-seal** toolbar button → `PipelineCheckView` (backed by
  `PipelineCheckEngine`) shows each LUT's input log + measured preview-vs-capture ΔRGB + side-by-side
  renders. NOTE: on a REAL scene the capture still won't look like the test chart — exposure & white
  balance differ; parity is only defined on identical input. (Live exposure/mid-gray anchoring to make
  real scenes sit where LUTs expect is still an on-device TODO.)
- **Latent bug the parity test caught:** in a synchronized-group (flat) build, `Bundle.urls(subdirectory:
  "LUTs")` returns an EMPTY array (not nil), so `LUTLibrary.all()`'s `??` fallback never fired and the 6
  creative-look cubes were missing — a capture graded with one silently rendered CLEAN in gallery/report.
  Fixed with an `.isEmpty` root fallback (mirrors the FilmEmulations scan).

SHOW LUTs — monitoring variants that fix the iPhone↔cinema DYNAMIC-RANGE mismatch:
- Root insight (confirmed via Signal Check: input IS clean Apple Log): the print/film-sim stocks are
  contrasty FINISHING looks tuned for cinema cameras' 14–16 stops; the iPhone has ~12–13, so its
  narrower range hits the print's steep midtone and the highlights/shadows read as "low DR". The fix is
  a proper monitoring SHOW LUT, not a manual trim (the trim feature was removed).
- `/tmp/genshow.swift` (pattern; cubes are the committed artifact) derives each show LUT with ZERO
  hand-tuned values (owner requirement — "mathematical, not eyes"): tone = a **log-domain filmic DRT**.
  Scene-linear → stops over mid-gray `s=log2(L/0.18)`; a cubic-Hermite curve rises from mid and eases
  into white (slope 0) at the iPhone's MEASURED highlight headroom `Hs=log2(12/0.18)≈6.06 stops`
  (`Lw=12=AppleLogTransfer.decode(1.0)`), with a symmetric toe to true black. Mid pinned to the display
  standard `Dmid=encode(0.18)`. **MID-SLOPE FIX (washout):** the mid contrast `k` was originally the
  chord-to-white `(1−Dmid)/Hs≈0.0975` — only ~62% of the display standard's real midtone contrast, which
  flattened/washed every Show look (confirmed on device). `k` is now the **display OETF's OWN slope at
  mid-gray** (Rec.709 → 0.1585, toe to black at −2.58 st; richer blacks, mids at standard contrast, the
  long shoulder still holds the sky to ~+5.85 st). Print CHROMA kept (scale RGB by target-luma/print-luma).
  **Per-output-space:** the generator is parameterized by the print's display `encode` (`rec709` OR DCI
  gamma-2.6 `L^(1/2.6)`, Dmid≈0.517) so it emits BOTH `Rec709 <stock> Dxx Show.cube` AND
  `DCI-P3 <stock> Dxx Show.cube` (12 cubes), header `# Input: Cineon Log`. Tune via the ANCHORS
  (`encode`, measured `Lw`) — all physical/standard, never by feel.
- Surfaced as a first-class **"Show LUTs · Monitoring"** catalog category (`LutCatalog`), resolved via
  `LUTLibrary.all()` (flat-build safe). They flow through the EXACT same pipeline as any Cineon print
  (classifier reads the header → `.cineon`; `isFilmEmulationFilename` also matches `" Show.cube"`), so
  live/capture/gallery/report + the parity proof all just work — zero pipeline/persistence changes.
  Locked by `ShowLUTTests` (catalogued + Cineon + opens-DR, both Rec.709 and DCI-P3 variants). To
  retune, edit `k`/anchors in the generator and re-run; tune values are a device-eye call.

OUTPUT-GAMUT TOGGLE (Rec.709 ↔ DCI-P3) — the owner's accuracy plan #3, DONE:
- A viewfinder **"display" chip** flips `ColorPipelineEngine.outputSpace` (only shown when the active grade
  has both variants — `outputSpaceToggleApplies`). The bundled prints + Show LUTs ship as `Rec709 …` /
  `DCI-P3 …` sibling cubes; `FilmOutputSpace.resolvedVariant(ofGradeID:)` remaps the active look to the
  toggled space's sibling (pass-through for creative looks / user LUTs / single-space sims — toggle is a
  no-op, chip hidden). The `.lookLUT` live path applies the resolved variant; `capturedGradeLUTID` returns
  it — so the **stored capture id carries the output gamut** and `GradeRenderer.outputColorSpace` (keys on
  the `dci-p3` prefix) tags the bake + gallery/report + live monitor correctly, with NO new `Capture` field.
  `enable(grade:)` adopts the prefix of an explicitly-picked variant so the toggle reflects the selection.
  The catalog still lists both variants (locked by `filmCountsMatchLibrary`) — the toggle is the master
  output control on top. Locked by `OutputSpaceToggleTests`. NEXT (owner's "after #3"): DCI-P3 was done
  alongside; still pending — **Show variants for the Fuji sims** (Eterna/Velvia, F-Log2 input).

WHITE-PATCH WB NEUTRALIZE — so the LUT's D55/D60/D65 intention reads accurately:
- The D55/D60/D65 print variants ARE the white-balance intention (measured: D65 white axis R=G=B
  neutral, D55 R−B=+0.115 warm). For that to show, the LUT needs a NEUTRAL input; the iPhone's auto-WB
  leaves a mild cast so a neutral scene reads warm through the (neutral) D65 print. `WhiteBalanceNeutralizer`
  estimates the scene illuminant by WHITE-PATCH (average the BRIGHT + low-saturation samples = sky/white;
  sat cap 0.35 keeps tinted whites, rejects grass/foliage so it never de-greens a color-dominant frame the
  way gray-world would) and returns luma-preserving `WBGains` rotating it to neutral (clamped 0.5–2.0).
  `ColorPipelineEngine` estimates from the live feed every 12 frames (downscaled 40×22 → AppleLog decode →
  estimate → smoothed), and when `wbNeutralize` is on routes the look through `LutGradePipeline.graded(…,
  wb:)` (applies the gains on scene-linear BEFORE the gamut/LUT) so live == the baked capture. Toggle:
  viewfinder "Neutralize" chip. `WhiteBalanceTests` lock the estimator (neutral→identity, warm→corrected,
  grass→identity). NOTE: persisted only via the baked HEIC (the common two-layer path); a gallery RE-grade
  re-renders from clean without the gains — add `Capture.wbGains` if that edge case matters.

SCENE CONDITIONING (exposure anchor) — the fix for "LUTs look terrible on interiors":
- Root cause: the print/look LUTs are FINISHING curves authored for a KNOWN input — mid-gray at scene-linear
  0.18 AND a neutral white. A cinema DP delivers that by exposing + WB'ing the camera; the iPhone runs full
  auto-exposure, so the signal that hits the LUT floats. Outdoors the auto-meter happens to park mid-gray
  near 0.18 (prints look ok); indoors (lower light, mixed/tungsten) it lands elsewhere → the LUT's steep
  midtone curve crushes/washes. WB neutralize fixed the white-point half; this fixes the EXPOSURE half.
- `Imaging/SceneConditioner.swift`: `estimateExposureGain(linearSamples:)` returns the scene-linear scalar
  that moves the scene's KEY — its **log-average luminance** (geometric mean = the classic 18%-gray reflected-
  meter assumption / Reinhard key, derived not eyeballed) — back to 0.18. Clamped to ±2 stops (an exposure
  ASSIST, not a hard normalize, so a genuinely dark scene isn't forced to mid-gray); black/near-lightless
  frames (key < 1e-3) pass through at unity. `smoothedGain` smooths in the log (stops) domain. A `Codable`
  `SceneConditioning {exposureGain, wb}` bundles both as ONE diagonal scene-linear gain (`linearGains`).
- Threaded through the SHARED `LutGradePipeline.graded/conform` next to `wb:` as `exposure:` (folded into the
  same scene-linear diagonal BEFORE the gamut rotation), so live==capture==preview by construction — the
  parity proof still holds. `graded(…, conditioning:)` convenience takes the bundle.
- Live: `ColorPipelineEngine.exposureAnchor` toggle; `updateSceneEstimate` derives BOTH WB + exposure from
  ONE downsampled sample pass (throttled, every 12 frames), `liveConditioning()` gates each by its toggle,
  and `process()` routes the look through `LutGradePipeline.graded(…, conditioning:)` when non-identity
  (identity → fast cube path). Capture bake uses the same `process()`, so the saved HEIC matches the monitor.
  Viewfinder **"Anchor"** chip (circle.lefthalf.filled) next to "Neutralize". `liveExposureGain` for UI.
- Locked by `SceneConditionerTests` (anchors under/over-exposed to 0.18, ±2-stop clamp, black→unity, log
  smoothing no overshoot, bundle combine). 439 tests build/pass (iPhone 17 Pro sim).
- NOT yet on device (sim has no camera). NEXT in this effort (owner's accepted plan): (2) feed WB+exposure
  from the iPhone's HARDWARE estimates (`deviceWhiteBalanceGains`→`temperatureAndTint`, `exposureTargetOffset`)
  — robust indoors where image-based white-patch fails (no white reference); image estimate = fallback.
  (3) MANUAL override: AE/AWB lock (`exposureMode/whiteBalanceMode=.locked`, `exposureTargetBias`) + false-
  color/zebra/waveform metering with markers at the LUT's mid-gray/clip points (expose-for-the-LUT, the
  pro path). (4) USER-LUT import wizard: auto-detect input from header/filename, prompt (transfer+gamut+ref
  white) when unknown, conform via the shared pipeline so conditioning applies to user LUTs too. (5) Persist
  `Capture.exposureGain` (+`wbGains`) so a gallery RE-grade reproduces the conditioned look (today persists
  only via the baked HEIC).
- ⚠️ STRATEGY PIVOT (owner, after this): the scene-conditioning/conform approach kept fighting the iPhone's
  floating signal with estimate-on-estimate. Owner asked how Artemis does it → Artemis applies DISPLAY-
  referred "looks" to the normal image as a PREVIZ aid, not a scientific film-emulation conform. Owner chose
  to PIVOT the default to that model (see FILM LOOKS below), **fully automated, NO new drawer chips**. The
  `SceneConditioner` + `exposureAnchor` engine code REMAINS (tested, unused) for a possible future optional
  "Accurate mode"; the **"Anchor" chip was REMOVED** from the viewfinder. `SceneConditionerTests` still pass.

FILM LOOKS — display-referred, robust-on-interiors looks (the Artemis-style pivot, default direction):
- Insight: film PRINT LUTs are scene-referred FINISHING transforms expecting a perfectly-exposed/neutral
  cinema-camera log signal — the one thing iPhone auto-everything can't reliably give, esp. indoors. Instead
  of forcing the iPhone signal into that mold (conform + WB + exposure estimates, all fragile), DERIVE a
  DISPLAY-referred look that applies to the iPhone's ALREADY-rendered image, so the iPhone's own AE/AWB does
  the exposure/WB normalising for free. Robust because the input is bounded/exposed, and no manual chips.
- Generator `/tmp/genlook.swift` (pattern; cube is the committed artifact) bakes a Cineon-input print stock
  into a **Rec.709-display-INPUT** cube, fully DERIVED (owner's no-eyeball rule): for each Rec.709 grid code →
  Rec.709 inverse-OETF → display-linear → Cineon encode → trilinear sample the real Kodak print → output.
  i.e. "the Kodak 2383 print, accepting a Rec.709 image as input." NO extra DRT — the print's OWN toe/shoulder
  carry the tone; a scene-referred DRT on a display signal double-tone-maps and CRUSHES shadows (verified: the
  first attempt clipped code 0.125 → black; removed). Header `# Input: Rec.709`. PROOF stock committed:
  `Resources/FilmEmulations/Kodak 2383 Look.cube` (D65). Regen: `swift /tmp/genlook.swift "<base print>.cube"
  "<out> Look.cube" "<title>"`.
- AUTO-ROUTING (zero new pipeline code): `LUTInputClassifier.parseHeaderInputSpace` now also reads
  `Input: Rec.709` → `.rec709`; so the live `.lookLUT` path + still `LutGradePipeline.graded` both conform
  `AppleLog_to_Rec709` (the iPhone's normal display render) then apply the cube — live==capture==preview.
  `isFilmEmulationFilename` matches `" Look.cube"` (flat-build safe, like `" Show.cube"`) → `LUTGrade.resolve`
  → `.lookLUT`. `LutCatalog` new **"Film Looks"** category (LEADS `categoryOrder`) lists `" Look.cube"` files.
- Locked by `FilmLookTests` (catalogued + leads order; classifies Rec.709 → AppleLog_to_Rec709; `.lookLUT`
  routing; neutral axis holds shadow+highlight detail, monotone — the no-crush/no-clip guarantee). 443 pass.
- ⚠️ FIRST DEVICE TEST FAILED + ROOT CAUSE FOUND (then fixed below): "Kodak 2383 Look" looked TERRIBLE on
  device — neon-yellow walls/grass, blown highlights — because the foundation it sat on was broken. The live
  `.lookLUT` Rec.709 routing conforms via **`AppleLog_to_Rec709.cube`, which is a naive transfer that HARD-
  CLIPS each channel** (gray axis: AppleLog 0.75→1.0 pure white, no rolloff — vs `AppleLog_to_Cineon`/`_LogC3`
  which roll smoothly to 0.98/0.84 because the downstream print does the rolloff). Per-channel clipping turns
  any bright tinted area into a saturated primary: warm wall (R,G clip, B low)→neon yellow, grass→neon green,
  laptop screen→neon cyan. EVERY display-referred look (Film Looks AND bundled creative looks) inherits this.
  The prints looked "ok outside" only because they ride the non-clipping Cineon/LogC3 conforms.
- FIX (owner picked, via AskUserQuestion): apply display-referred looks to the iPhone's **PROCESSED video**
  (Apple's ISP — auto-exposure/WB/tone-map/highlight-rolloff = a perfect clean display image), like Artemis,
  NOT to our hard-clipped log→709 conversion. The Look cube applies DIRECTLY (no conform). Mechanism:
  `CameraManager.setProcessedFeed(_:)` switches `device.activeColorSpace` to **sRGB** (Rec.709 primaries —
  matches the look's input gamut; P3 would over-saturate) with NO format switch when the active format
  supports it (no FOV change; falls back to P3/HLG, or stays log if the format is log-only). The `lutDataOutput`
  then delivers 32BGRA processed frames via the EXISTING `LUTOutputDelegate.approximateMode` (look applied
  directly, no Apple Log decode, no range expansion). `isAppleLogActive→false` → `sensorIsAppleLog=false` →
  `ColorPipelineEngine.process()` already skips the conform and applies the look straight to the frame.
- WIRING: `ColorPipelineEngine.usesProcessedFeed` (true when active grade is a Rec.709-display look, i.e.
  `appleLogConformLUTName == "AppleLog_to_Rec709"` — Film Looks + creative looks). The viewfinder calls
  `camera.setProcessedFeed(colorPipeline.usesProcessedFeed)` on grade/enable change. Log-input prints / Show
  LUTs / Fuji sims / plain LOG stay on Apple Log (unchanged). Signal chip text shows "Processed display video"
  when engaged (intentional, NOT an error). The naive `AppleLog_to_Rec709` cube + the analytic `.rec709`
  conform are NO LONGER on the Film-Look live path, so the clip bug is bypassed (they remain for the parity
  tests / any residual creative-look-on-log path; could be rebuilt as a proper DRT later if needed).
- CONSISTENCY: the baked graded HEIC stays consistent with live (the capture bake calls the same `process()`
  on the same stashed processed frame). KNOWN follow-up: a GALLERY RE-GRADE-from-clean uses `GradeRenderer`
  which still assumes the clean layer is Apple Log (conforms appleLog→rec709) — in processed mode the saved
  clean layer is sRGB, so a re-grade would double-transform. Only fires if you CHANGE the grade in the gallery;
  defer until the look direction is confirmed on device.
- 443 tests pass, app builds. NOT yet device-verified (sim has no camera). ON-DEVICE: select "Kodak 2383 Look"
  (Film Looks) → camera switches to processed video, look applies to Apple's ISP image → should look RIGHT
  indoors + out. If good: bake the rest of the library as Rec.709 Looks, make Film Looks the default, fix the
  gallery re-grade path, and route user-uploaded scene-referred LUTs through the same `genlook` bake.
- ✅ DEVICE TEST #2: neon GONE, looks natural — but owner saw it "flatter than log." Cause: the print maps
  diffuse black→~0.066 (lifted, cool) and reference white→~0.88, so the image sat in a compressed [0.066,0.88]
  band (milky blacks, dull whites = flat — authentic print density, but reads washed on a phone). FIX (derived,
  not eyeballed): `genlook.swift` now measures the print's OWN neutral diffuse black (Kb) + reference white (Kw)
  and stretches that band to full [0,1] (single neutral scalar shift+gain, so the film's cool-shadow/warm-
  highlight CASTS survive). Regenerated `Kodak 2383 Look.cube` (black→~0, mid→~0.49, white→~1.0). `FilmLookTests`
  updated to assert full-range + monotone shadow detail. AWAITING device test #3.
- ✅ DEVICE TEST #3: contrast restored (not flat) — but a blue cast in the shadows (a navy-black door read
  saturated blue). Cause: the single NEUTRAL-scalar black shift left Kodak 2383's blue-heavy diffuse black
  (0.049,0.070,0.080) dominant at the bottom. FIX: normalization is now PER-CHANNEL (each channel's diffuse
  black→0, white→1) → NEUTRAL black + white endpoints, film character retained in the MIDTONES. Regenerated;
  diagonal now 0→(0,0,0), white→(1,1,1), mild residual cool only in low shadow. `FilmLookTests` still pass.
  AWAITING device test #4. After objective bugs (neon, flat, cast) are gone, remaining tuning is AESTHETIC
  (how much film character / warmth) — an explicit dial to set with the owner, not guesswork.
- ✅ DEVICE TEST #4: owner approved — door reads black, natural + filmic, "subtle/natural" target hit.
  Kodak 2383 Look recipe LOCKED. Owner's goal now: WHOLE compatible library (Rec.709 + Rec.2020/P3), user-LUT
  support, accurate through preview→capture→gallery→reports.
- ✅ LIBRARY (Rec.709 prints): `genlook.swift` generalized to loop a base dir → bakes every
  `Rec709 <stock> <wp>.cube` Cineon print → `<stock> <wp> Look.cube`. Committed 6: Kodak 2383 + Fujifilm
  3513DI × D55/D60/D65 (the old single `Kodak 2383 Look.cube` proof was removed; D65 is its successor).
  Regen: `swift /tmp/genlook.swift "Film Emulation Luts" "DirectorsViewfinder/DirectorsViewfinder/Resources/FilmEmulations"`.
- ✅ END-TO-END ACCURACY (confirmed, not just claimed): for the COMMON two-layer capture, gallery DETAIL +
  THUMBNAIL (`CaptureRenderer`) and the REPORT (`PDFReporter`→`CaptureRenderer.render`) all LOAD the baked
  graded HEIC that the live `process()` produced on the processed feed — so preview==capture==gallery==report
  by construction. `GradeRenderer` (sourceLog `.appleLog`) is ONLY the RAW/legacy re-render + parity-proof
  path; it is NOT the Film Look capture path, so it stays Apple-Log-sourced and the parity proof stays green.
  443 tests pass (incl. `captureMatchesPreviewEndToEnd` for all 6 looks).
- REMAINING for the owner's goal (NEXT): (1) Rec.2020/P3 variants — bake the 6 `DCI-P3 <stock>` bases as P3
  Film Looks, switch `setProcessedFeed` to a P3 display space for them, wire the output-space toggle, tag
  dci-p3 output. (2) Fuji film-sim Film Looks — generalize `genlook` to F-Log2 input (port the F-Log2 encode).
  (3) USER-UPLOADED LUTs — import wizard: detect input (header/filename); a scene-referred film LUT → bake to
  a Film Look in-app (port the `genlook` recipe to Swift using the existing `*Transfer` + a trilinear sampler);
  a display look → use directly; unknown → prompt. Then conditioning/processed-feed applies to user LUTs too.
- ✅ LIBRARY CONSOLIDATION (owner: "compatible versions of all luts, remove old non-functional, reorganize +
  relabel"). The WHOLE bundled film library is now display-referred `<…> Look.cube` cubes; the old scene-
  referred cubes (raw Cineon prints, Show LUTs, raw F-Log2 sims, Demystify LogC3 prints) were DELETED from the
  bundle and the dead `FilmEmulation`/`FilmStock`/`FilmWhitePoint`/`.filmEmulation` code path RETIRED.
  - NORMALIZATION (in `genlook` `makeLook`): per-channel BLACK subtract (neutral blacks — a navy-black door
    reads black, not blue) + a SINGLE neutral gain to full range (PRESERVES the stock's white-point
    chromaticity, so Warm/Neutral/Daylight stay visibly distinct). A per-channel WHITE divide (an earlier
    attempt) forced every white to (1,1,1) and made D55/D60/D65 identical — don't do that.
  - Baked 22 looks via the generalized `/tmp/genlook.swift` (per-input encode: Cineon for prints, F-Log2 for
    sims): **Film Stocks** = Kodak 2383 + Fujifilm 3513DI ×
    Warm(D55)/Neutral(D60)/Daylight(D65) × Rec.709/DCI-P3 (12); **Film Simulations** = 10 Fuji sims (Eterna,
    Velvia, Provia, Astia, Classic Chrome/Neg, Pro Neg Std, Reala Ace, Acros, Eterna BB), Rec.709. Regen:
    `swift /tmp/genlook.swift "Film Emulation Luts" "Film Emulation Luts" <Resources/FilmEmulations>` (raw
    print bases live in "Film Emulation Luts/", the `FLog2 *` sim bases were MOVED there too; both are
    non-bundled sources). Demystify prints EXCLUDED (LogC3→LogC3 density transforms, not display looks).
  - `LutCatalog` rewritten: **Film Stocks / Film Simulations / Creative Looks** (categoryOrder). Stocks list the
    Rec.709 entry only; the output chip toggles to the `DCI-P3 ` sibling (`FilmOutputSpace.resolvedVariant`).
    Labels via `stockLabel` (D55→Warm, D60→Neutral, D65→Daylight; "Fujifilm"→"Fuji") / `simLabel`.
  - P3 feed: `CameraManager.setProcessedFeed(_:wide:)` picks Display-P3 vs sRGB by the active look's gamut
    (`ColorPipelineEngine.processedFeedIsP3` — capturedGradeLUTID hasPrefix "DCI-P3 "); the viewfinder syncs it
    on grade/enable/outputSpace change. Output tagged via `GradeRenderer.outputColorSpace` ("dci-p3" prefix).
  - `FilmEmulationLibrary` is now just `isFilmEmulationFilename` = `hasSuffix(" Look.cube")`. 439 tests pass
    (parity proof holds for all 22 looks). Tests updated/retired: ShowLUTTests deleted; GradeRendererTests,
    LutPreviewDiagnosticsTests, LutCatalogTests, OutputSpaceToggleTests, CaptureDestinationTests, FilmLookTests,
    LogInputSpaceTests repointed to the Look cubes / new categories.
  - ✅ WHITE-POINT FIX: the per-channel WHITE divide collapsed D55/D60/D65 into identical looks (neutralized
    the white point). `genlook` `makeLook` now does per-channel BLACK subtract (neutral blacks) + a SINGLE
    neutral gain (preserves the stock's warm/neutral/daylight chromaticity). All 22 rebaked. The Rec.709↔DCI-P3
    output chip shows ONLY on Film Stocks (they have both gamuts); Sims/Creative are single-gamut (chip hidden).

USER-LUT IMPORT (done) — "import your LUT and have it work on the iPhone":
- `Imaging/FilmLookBaker.swift`: in-app Swift port of `genlook` (Rec.709 display code → Rec.709 inverse-OETF
  → the LUT's input-log encode → trilinear-sample the LUT → per-channel-black + neutral-gain normalize). Uses
  the scalar `*Transfer.encode` + new `Rec709Transfer.decode` so the bake matches every other render.
- `LUTLibrary.importLUT(from:input:)`: **display/Rec.709** LUT → copied + header stamped `# Input: Rec.709`
  (applies DIRECTLY to the processed feed, no transform); **any log space** (LogC3/Cineon/S-Log3/F-Log2/
  Log3G10/V-Log) → BAKED into a `<name> Look.cube`. Either way the result classifies as Rec.709 → routes
  through the processed feed.
- KEY: `LUTInputClassifier.parseHeaderInputSpace` now also reads `LUTLibrary.userLUTDir` (the classifier was
  bundle-only, so a user file's header was invisible → mis-routed to the log feed). Plus `inputSpace(fromHeaderText:)`
  (reusable) + `detectInput(fileURL:)` (header → filename heuristic) to pre-select the wizard.
- UI: `LutBrowserView` import now stages the picked file to a temp copy (security scope) then shows an **import
  wizard sheet** — pick the LUT's input (auto-detected default): "Rec.709 / Creative (display)" or a log format.
  Confirm → `importLUT`. Locked by `LUTImportTests` (detect, bake structure, log→bake routing, display→stamp).
  444 tests pass.
  - LIMITATION (inherent, not a bug): a headerless log LUT whose input the user doesn't know can't be
    auto-baked correctly — the wizard's pick is required (every pro tool needs the input color space too).
    Only affects log LUTs; display/creative LUTs never hit it.

WIDE-ONLY OUTPUT (owner: "ship with wide color and no toggle"):
- On-device, Rec.709 vs DCI-P3 looked near-identical (correct — both are colour-managed to the P3 screen, so
  they only diverge on out-of-Rec.709 saturated colours / as delivery headroom). Owner chose to ship DCI-P3
  (wide) only and DROP the toggle.
- The 6 `Rec709 <stock> … Look.cube` cubes were DELETED; Film Stocks now ship as the `DCI-P3 …` variants only
  (catalog lists them; `stockLabel` strips the prefix → "Fuji 3513DI — Warm"). The output-gamut chip was
  REMOVED from the viewfinder. Feed still keys off the look's gamut: a DCI-P3 stock → `processedFeedIsP3` →
  P3 feed + dci-p3 output tag; Fuji sims/creative are single-gamut Rec.709 (sRGB feed). `OutputSpaceToggleTests`
  deleted; `FilmOutputSpace.declared`/`resolvedVariant` remain (used by `enable`/`capturedGradeLUTID`, pass-
  through now). The viewfinder **chip label** is now the clean `LutCatalog.displayLabel(forID:)` (gamut-agnostic).
- Also removed the **Signal** and **Neutralize** chips from the drawer (owner request; underlying code parked).
- 438 tests pass. REMAINING: on-device eval of the wide library + real user-LUT imports.

ACCURACY TEST — "Color Check" export (objective, ground-truth diff):
- The most mathematical on-device accuracy test: export the look's `.cube` + the captured CLEAN and GRADED
  frames, then in DaVinci Resolve apply the cube to the clean frame → it must EQUAL the graded frame
  (ΔRGB ≈ 0). That proves the device's apply + colour-management + capture path is correct (the part the
  in-sim parity proof can't see). Apply the ORIGINAL film print LUT (correct input CST) to gauge bake fidelity.
- UI: Review screen → share button → "Color Check — LUT + Clean/Graded Frames" (shown only when the capture
  has a grade + a graded layer). `ReviewView.exportColorCheck()` stages `payload.logFilename` (clean),
  `payload.gradedFilename` (graded) + the resolved `gradeLUTID` cube into a share sheet (clear filenames).
- Other on-device methods (no build): shoot a ColorChecker/gray card + use the built-in SCOPES — vectorscope
  (neutral centred on clean; shifts per Warm/Neutral/Daylight stock) + waveform (true black/white, no clip).
- ✅ COLOR-CHECK RESULT (owner ran it, Kodak 2383 D55, JPG): mean ΔRGB ≈ 0.8 (R0.81/G0.61/B0.93), channels
  balanced, residual is JPEG noise → app applies the look correctly (verified by an independent diff tool;
  the tool + test frames were temporary and were cleaned up).

REPORT RECIPE = REAL cinema-camera workflow (owner: "the app is a simulator, but the recipe should be how to
apply the real scene-referred LUT to the user-defined camera"):
- `ColorRecipe` describes grading the chosen camera's footage with the ACTUAL film LUT — NOT the iPhone
  display bake. `sourceInput(forLookID:)` maps a Look back to the stock's TRUE scene-referred input: Cineon
  (Kodak 2383 / Fuji 3513DI "Resolve Film Look" prints), F-Log2 (Fuji sims), LogC3 (AWG3 prints). Reads a
  `# Source:` header first (FilmLookBaker writes it for user-imported looks) then a name map for bundled.
- Pipeline/chain: `<camera> → <stock input> → <look> → <output gamut>` (e.g. "ARRI ALEXA Mini LF → Cineon →
  Kodak 2383 — Daylight → DCI-P3"); no Apple Log/iPhone hop. Output gamut = `outputGamut(forID:)` (DCI-P3 wide
  for the prints, else Rec.709). `chainNodes` conforms camera-native-log → stock input → look(output gamut).
- ⚠️ THREAD-SAFETY FIX (found via the parity proof flaking under parallel tests): `LUTLibrary.cache` (parsed-
  cube cache) was an unguarded static dict; `cube(for:)` runs off-main (capture/thumbnail/live) and imports
  mutate it → a data race could corrupt lookups and silently render a GRADED capture CLEAN. Now `NSLock`-
  guarded (`invalidateCache(_:)` for re-imports). A real latent production bug, not just a test artifact.

SIGNAL CHECK — verify the live feed is REAL Apple Log (the whole pipeline's assumption):
- If Apple Log isn't actually engaged (8-bit/32BGRA fallback) the pipeline gets display-referred video
  but treats it as log → contrasty/crushed/"doesn't look log" for every LUT, unfixable downstream.
  `Views/SignalDiagnosticView.swift` (viewfinder "Signal" chip, filled orange when NOT Apple Log) reads
  the on-device signal: Apple Log engaged? (`camera.isAppleLogActive`), pixel format/range
  (`signalFormatText`, set at LUT-format selection), and the un-graded CENTER-PATCH raw code value
  (`liveCenterCode`, sampled in `LUTOutputDelegate.captureOutput` via CIAreaAverage when
  `signalProbeWanted`). Aim center at 18% gray → real Apple Log reads ≈0.49 (→0.18 linear); far off or
  R/G/B diverging on neutral ⇒ the feed isn't clean log. Reference: black≈0, 18%≈0.489, 90%≈0.682.
  NOTE (open): the trim/look-knob feature was removed by request — the goal is to make the LUTs correct
  on a verified-correct input, not to hand-trim.

Pipeline consistency (preview ↔ viewfinder ↔ capture ↔ gallery ↔ report):
- **The `AppleLog_to_X` conform cubes were miscalibrated** (lifted shadows ~0.18, compressed
  highlights) for LogC3, S-Log3, Log3G10, V-Log — only F-Log2 was correct, which is why Fuji
  sims always looked right and film prints/looks were washed EVERYWHERE (live `ColorPipelineEngine`,
  the baked capture, gallery, reports). Regenerated all four analytically
  (`AppleLogTransfer.decode` → target OETF, scene-linear clamped ≥0, 33³). Asset-only fix — every
  consumer is now accurate + matches the Luts preview. `ConformCubeAccuracyTests` locks each cube
  to its analytic transfer so it can't silently drift again. NOTE: captures taken BEFORE this fix
  have the washed grade baked into their `gradedFilename` HEIC; only new captures / re-renders are fixed.
- **Output colour space is now tagged per grade** via `GradeRenderer.outputColorSpace(forGradeID:)`
  (DCI-P3 variants → `dcip3`, else `itur_709`), shared by the capture bake
  (`QuickViewfinderView.renderPipelineLayer`), gallery/report (`CaptureRenderer`, `GradeRenderer`),
  and the Luts preview. `GradeRenderer`'s context is now `.workingColorSpace: NSNull()` too.

Live viewfinder color + unified LUT pickers:
- **Conform cubes are GAMUT-AWARE (Rec.2020 → the LUT's gamut).** The iPhone captures Rec.2020
  primaries; the ARRI/Cineon prints expect AWG3, creative looks Rec.709. Conforming transfer-only fed
  the iPhone's wide Rec.2020 greens straight in → over-saturated foliage (measured ~12% over). The
  conform now rotates the gamut: `LutGradePipeline.conform` decodes the source log → scene-linear →
  `CameraGamut.matrix(fromGamut:toGamut:)` (from `LogInputSpace.gamut`) → target OETF. `AppleLog_to_
  Cineon/LogC3` bake Rec.2020→AWG3, `AppleLog_to_Rec709` bakes Rec.2020→Rec.709 (regen pattern in
  `/tmp/genconform.swift`). Gray axis is preserved (both D65 → no white-balance shift, verified: gray
  node R=G=B). `ConformCubeAccuracyTests.conformsRotateGamut` asserts non-separable; the gray-diagonal
  accuracy tests still pass. KEY for the parity proof: the preview frame is native AWG3 and the capture
  is Rec.2020, so they reach the LUT's gamut by DIFFERENT rotations that CONVERGE — the tests synthesize
  the Apple-Log frame by first rotating the AWG3 chart → Rec.2020 (`PipelineCheckEngine.appleLogTestFrame`,
  `captureMatchesPreviewEndToEnd`) so the round-trip holds and capture==preview. (F-Gamut ≈ Rec.2020, so
  Fuji from the iPhone needs no rotation; the preview's AWG3 Fuji frame does rotate AWG3→Rec.2020.) The
  camera color science recipe still lives in `ColorRecipe` (report metadata).
- **Live conform unified with the library.** Creative looks now resolve to `.lookLUT` and
  conform via `LUTInputClassifier.appleLogConformLUTName(forFilename:)` → `AppleLog_to_Rec709`
  (creative looks are Rec.709-input), matching `LutPreviewRenderer`. So film/Fuji/creative all
  render the same live, captured, in the gallery/report, and in the Luts preview.
- **Live Metal preview is colour-managed PER-GRADE, mirroring the capture.** `LUTMTKView`
  renders with `workingColorSpace: NSNull()` (cube lookups stay on raw code values) and tags
  the output via BOTH the `CIRenderDestination.colorSpace` AND the `CAMetalLayer.colorspace`
  — exactly like the capture's `createCGImage(colorSpace:)` — using the active grade's output
  space (`GradeRenderer.outputColorSpace` → Rec.709 / DCI-P3; sRGB fallback for the flat log
  view). `QuickViewfinderView.liveDisplayColorSpace` supplies it per frame. Critical detail:
  set the layer colour space BEFORE acquiring `currentDrawable`, or the frame's drawable is
  created with the old space and Rec.709 expands into the display P3 (the live
  over-saturation). Verified: live monitor now matches the captured still for the same frame.
- **The conform/capture pipeline is verified correct** by a round-trip (native LogC3 → Apple
  Log → `AppleLog_to_LogC3` gamut cube → Kodak reproduces native-LogC3 → Kodak, Δ≈0.0001).
  F-Gamut == Rec.2020, so Fuji needs no gamut rotation (always correct).
- **One LUT browser everywhere.** `Views/LutBrowserView.swift` (extracted from `LutsView`) is
  the shared split-preview + categorized-list layout. `LutsView` (tab, browse-only),
  `ViewfinderLUTPicker` (replaces the retired `LUTModeView`; commits to `ColorPipelineEngine`),
  and `DefaultLookPicker` (commits `defaultLUTID`) all use it. Preview pane = the standardized
  test frame via `LutPreviewRenderer`.

PERFORMANCE PASS (lens-switch / LUT-select lag + launch rotation):
- **`LUTLibrary.all()` is now MEMOIZED** (`allCache` + `allCacheLock`, `invalidateAll()`). It was
  uncached and did 3 bundle resource scans + a `FileManager.contentsOfDirectory` enumeration EVERY
  call — and was hit PER FRAME on the video queue (`process()` `.lookLUT` path →
  `FilmOutputSpace.resolvedItem` → `all()` ×2/frame) and repeatedly from SwiftUI bodies
  (`capturedGradeLUTID`/`usesProcessedFeed`/`chipLabel`/`outputSpaceToggleApplies`). That filesystem
  I/O on the hot path was the dominant cause of the general lag. Invalidated on user-LUT import
  (`importLUT`) + delete (`LutBrowserView.deleteUserLUTs`). Bundle contents are fixed for the process
  lifetime; only userLUTDir changes. (`LutCatalog.sections` was already a build-once static.)
- **`LUTMTKView.draw()` no longer allocates a Metal command queue per frame** — the queue was built
  via `device?.makeCommandQueue()` on every draw (graded-preview stutter). Now created once in `init`
  (`commandQueue`) and reused.
- **Launch rotation glitch fixed.** `CameraPreview` derived rotation from
  `UIDevice.current.orientation`, which is `.unknown` at launch (→ defaulted to portrait 90°) until the
  orientation notifications spin up — the wrong-orientation flash on first open. Now falls back to the
  window scene's `interfaceOrientation` (valid immediately) via `interfaceRotationAngle` (UI landscape
  is the inverse of device landscape — handled). The graded LUT overlay was already fixed-orientation
  (`.oriented(.left)`), so only the always-present native preview needed this.
- 438 tests pass, app builds (iPhone 17 Pro sim). All on-device-perceptible; sim can't show camera
  smoothness — owner to confirm the lens-switch/LUT-select responsiveness + clean launch rotation on device.

PERFORMANCE PASS #2 (the big one — viewfinder body re-rendering at frame rate):
- ROOT CAUSE: `QuickViewfinderView` owns `CameraManager` as a `@StateObject`, and an `ObservableObject`
  invalidates EVERY observing view on ANY `@Published` change (it's all-or-nothing, not per-property).
  The per-frame outputs — `latestLUTFrame` (graded preview) + the live scopes (`liveHistogram`/
  `liveWaveform`/`liveVectorscope`/`liveWaveformLuma`/`liveWaveformRGB`) + `liveCenterCode` (signal probe)
  — were `@Published` on `CameraManager`, so the entire ~2,500-line body re-evaluated at 30–60fps whenever
  grading or scopes were on. Discrete interactions (lens switch, LUT tap) then queued behind that
  saturation → the lag.
- FIX: moved those 7 per-frame properties into a separate `Camera/LiveMonitor.swift` `ObservableObject`,
  owned by `CameraManager` as a plain `let monitor` (NOT `@Published`, so reading `camera.monitor` creates
  no observation dependency on the parent). Only small dedicated child views observe it:
  `LUTFeedOverlay` (graded Metal preview) and `ScopeOverlay` (the histogram/waveform/vectorscope), both
  `private struct`s at the bottom of `QuickViewfinderView.swift` taking `@ObservedObject var monitor`.
  `SignalDiagnosticView` got an `init` that wires `@ObservedObject monitor = camera.monitor`. Writers in
  `CameraManager` now target `mgr.monitor.X`; the StandIn AR scope sink too. The big body now re-renders
  only on genuine config changes (lens/format/aspect/grade/scope-mode), not per frame.
- CATALOG FIX (caught by the parity proof under parallel tests): `LutCatalog.sections` (a one-time static
  `let`) iterated `LUTLibrary.all()` and INCLUDED user imports. A transient user-LUT test file could leak
  into that frozen static and then render clean once deleted → flaked the proof. `sections` now filters
  `!item.isUserImported` (Library = bundled only; user imports live in the browser's "User" segment).
  Also fixes a latent production quirk (a user `… Look.cube` could appear in the Library catalog).
- 438 tests pass, app builds. NOT device-verified (sim has no camera) — owner to confirm the body no
  longer hitches while scopes/grading are live, and lens/LUT switches feel immediate.
- ✅ DEVICE: warm runs are SMOOTH (the body/frame-rate + LUTLibrary fixes hold). The remaining
  roughness was COLD-START only (first run after a fresh launch) — see warmup below.

COLD-START WARMUP (first-run-after-launch lag):
- Owner observed the FIRST run after a cold launch was laggy but a restart was smooth → the lag was
  one-time cache/compile warmup on the user's critical path, not steady-state. `Imaging/ColdStartWarmer.swift`
  primes it OFF the main thread at launch (`warmInBackground()`, called from `DirectorsViewfinderApp.init`,
  `Task.detached(.utility)`, idempotent): forces `LUTLibrary.all()` + `LutCatalog.sections`, parses+caches
  every bundled look cube (`LUTLibrary.cube`), warms the conform transform cubes
  (`AppleLog_to_Rec709/LogC3/Cineon/FLog2`), runs one full `LutPreviewRenderer.preview` (loads the test
  frame + compiles the CIColorCube kernel), and runs a tiny CIColorCube render on a Metal `CIContext`
  (matches the live `LUTMTKView` path so the first graded frame doesn't stall on shader compile). Doesn't
  touch the camera's first hardware configure (unavoidable). All primed objects are thread-safe off-main.
  Locked by `ColdStartWarmerTests`. 439 tests pass.

CAPTURE SUN/MOON MAP (gallery detail done; PDF deferred):
- A top-down **satellite map** on each GPS-tagged capture, above the "Sky" section in the gallery
  detail (`CaptureDetailView.skyMapSection`, ProjectDetailView.swift). Hour **markers sit at the
  SUN's azimuth** (its path: morning→east, noon→south, evening→west) and the **arrow points INWARD**
  to the subject = the shadow direction (do NOT place markers at the shadow azimuth — that put
  mornings in the west). Sunrise/sunset endpoints **teal**; a unique **magenta capture-time marker**
  (the nearest hourly arrow within ±30 min — `captureSuppressWindow` — is dropped so it doesn't stack
  underneath). The amber **FOV cone** is **angle-accurate**: half-angle = `capturedHFOVDeg/2` (the
  real horizontal FOV from camera+lens+aspect+anamorphic squeeze, via `cinemaCameraHFOV`), so a long
  lens draws a narrow cone and a wide/anamorphic lens a wide one. Cone heading uses
  `headingDeg ?? capturedSunHeadingDeg` — the CoreLocation **compass** bearing shown in Framing
  ("43° NE"), so the cone agrees with that label (CoreMotion yaw `capturedSunHeadingDeg` rotated it
  wrongly). No geo/address text
  (shown elsewhere). Owner spec: matches the PhotoPills-style reference; static graphic so the SAME
  renderer can feed the PDF later (PDF formatting intentionally DEFERRED — ask owner before wiring
  `PDFReporter`).
- `Imaging/CaptureSkyMapRenderer.swift`, two layers: **`SkyMapModel`** = PURE geometry (azimuths,
  north-up `azimuthToUnitVector` = `(sin, −cos)`, cone edges), no MapKit, built from a `Capture`;
  **`CaptureSkyMapRenderer.image(for:size:)`** = composites the model over an `MKMapSnapshotter`
  `.satellite` snapshot (north-up, 180m span) via `UIGraphicsImageRenderer`. `async`, needs network
  for tiles (detail view shows a ProgressView placeholder, caches the `UIImage` in `@State`).
- **Sun/moon-finder unison (no new wiring):** every position is computed at `Capture.celestialDate`
  (= `sunFinderDate ?? createdAt`), so a sun-finder SIMULATED time drives the capture-time arrow's
  angle automatically (matches the existing `sunSection` "Simulated" row). Map **always** appears for
  GPS captures; defaults to the **sun** (shadow arrows), **switches to the moon track** (arrows point
  AT the moon) when `skyBody == "moon"`. Cone heading prefers `capturedSunHeadingDeg ?? headingDeg`,
  half-angle = `capturedHFOVDeg/2` (absent when HFOV is 0/legacy).
- ⚠️ **PITFALL found:** `SolarCalculator.compute()`'s `sunriseTime/sunsetTime` anchor solar noon at
  **12:00 UTC**, so they're unreliable away from longitude 0 (came back nil for SF). The map does NOT
  use them — it derives the visible window by **sampling each whole hour** of `celestialDate`'s local
  day and keeping hours above `SkyMapModel.horizonAltitude` (−0.833°), first/last flagged as key. Same
  sampler for sun and moon (`visibleHours`). Robust everywhere; no dependence on `compute()` rise/set.
- Locked by `CaptureSkyMapTests` (geometry, sun shadow=sun+180, moon track above-horizon, simulated-
  time drives the capture arrow, cone derivation/fallback, GPS guard). 480 tests pass, app builds
  (iPhone 17 Pro sim). NOT device-verified (sim has no camera/real GPS captures); satellite tiles need
  network.
- ✅ PDF REPORT INTEGRATION (the capture-page metadata block was reorganized per owner spec):
  - LEFT column is now **"Technical Data"** (`PDFReporter.renderTechnicalData`): the **production SLATE
    moved to the TOP** of this column, then a "TECHNICAL DATA" header + the spec table (Lens, Camera,
    Format, Aspect, Desqueeze, Heading, Tilt, Dutch). The old **"Grade" text row was REPLACED by the
    COLOR-PIPELINE chain graphic** (`drawColorChain`) at the bottom of the table.
  - RIGHT column (`renderSkyColumn`): the **satellite SHADOW MAP on top**, then the **sun-azimuth dome**
    (`drawSkyGraphic`) beneath it — "shadow map above the sun azimuth". (Slate + color pipeline left this
    column for the left one; the old `renderSpecFields`/`renderSunAndPipeline` were replaced.)
  - The map is the SAME `CaptureSkyMapRenderer.image` as the gallery detail. Because `MKMapSnapshotter` is
    ASYNC but the PDF pass is synchronous, `PDFReporter.prerenderSkyMaps(for:size:scale:)` pre-renders all
    GPS captures' maps OFF-main (sequential) and passes them in via `PDFReportConfig.skyMaps:
    [PersistentIdentifier: UIImage]`; `GenerateReportView.generateReport` awaits it inside its existing
    detached Task before building the config. Non-GPS / offline captures simply have no map (graph still
    draws). NOT device-verified — owner to eyeball the new layout + a real satellite tile in an export.
- ✅ THREE REFINEMENTS (owner, after first device look at the report):
  - **Red centre box REMOVED** from the shadow map (`CaptureSkyMapRenderer.draw` step 4) — now just a small
    black subject dot with a thin white ring (no `systemRed` focus box).
  - **Shadow clock starts at TRUE sunrise, ends at TRUE sunset** (not rounded hours). `SkyMapModel.trackSamples`
    replaces the old whole-hour `visibleHours`: it finds the horizon up/down crossings between hourly altitude
    samples and **binary-searches each to the second** (`refineCrossing`), making the teal key endpoints the
    real rise/set times; whole hours within `keyTimeSuppressWindow` (22 min) of an endpoint are dropped so the
    endpoint stands alone (e.g. a 5:55 sunrise no longer stacks on the 6:00 arrow). Falls back to first/last
    visible hour when the body never crosses (polar / up-all-day). Same sampler for sun + moon. Locked by
    `CaptureSkyMapTests.keyEndpointsAtHorizon` (endpoint altitude ≈ −0.833° horizon, not a whole hour).
  - **Sun graphic redesigned: azimuth DOME → ALTITUDE-over-time ELEVATION graph** (PhotoPills-style; the old
    N-E-S-W dome plotted a fake sin-of-azimuth height = nonsensical). New pure model `Sun/SunDayCurve.swift`
    samples the body's altitude across the local day (10-min steps), symmetric altitude domain so the **horizon
    sits at mid-height** (domainTop = day peak + 12% headroom, floored at 15°; no eyeballed constant), maps
    time→X / altitude→Y. Rendered by BOTH the gallery `SunArcWidget` (rewritten: blue sky gradient above
    horizon, dark ground below, dashed 6h gridlines, 12AM/6AM/12PM/6PM labels, sun-flare disc on the curve at
    `celestialDate`, moon sprite at the same instant when up; above-horizon curve bright via a mask, below dim)
    AND the PDF `PDFReporter.drawSunGraph` (CoreGraphics mirror, clipped to its rect). `SunArcWidget` now takes
    `latitude/longitude/date` (was `SunData`); the old PDF `drawSkyGraphic`/dome is gone (`skyDomePoint` kept
    only for its existing `CapturePipelineTests`; `sunForReport`/`recomputedSun` now dead but harmless). Locked
    by `SunDayCurveTests` (symmetric domain, axis mapping, peak scaling, marker time, real-sun sanity).
  - 486 tests pass, app builds (iPhone 17 Pro sim). NOT device-verified (sim has no camera/GPS).

SLATE HOME-SCREEN WIDGET (medium + large; PROD row + LAST-CAPTURE THUMBNAIL — owner swapped the
original Director/DP rows for the thumbnail):
- **New Xcode target `SlateWidget`** (app-extension, WidgetKit) — the pbxproj was hand-edited (A2xxxxxx ids):
  its own synchronized root group `SlateWidget/` (Info.plist excepted, mirrors the app pattern) plus a
  SHARED synchronized group **`WidgetShared/`** listed in BOTH the app and widget targets'
  `fileSystemSynchronizedGroups` — that's how one file compiles into two targets with synced groups.
  App embeds the appex (Embed Foundation Extensions, dstSubfolderSpec 13) + target dependency.
  **App Group `group.com.colby.DirectorsViewfinder`** via `DirectorsViewfinder.entitlements` /
  `SlateWidget.entitlements` (project-dir root, referenced by CODE_SIGN_ENTITLEMENTS only — automatic
  signing; on a DEVICE Xcode must register the group; if signing fails, add the App Groups capability
  once in Signing & Capabilities). NOTE: if Xcode shows "Unsupported Swift Version" for SlateWidget it
  loaded the project mid-edit — close/reopen the project (on-disk file is fine; happened to the owner).
- **Data flow: app → App Group snapshot → widget** (widget never touches SwiftData).
  `WidgetShared/SlateWidgetShared.swift`: `SlateWidgetSnapshot` (projectID, productionTitle,
  captureCount, updatedAt), `SlateWidgetStore` (JSON + logo PNG + **last-capture thumbnail JPEG**
  in the group container; nil image on save REMOVES the stale file; container injectable for tests),
  `SlateDeepLink` (dvf://project/<uuid>/gallery|viewfinder, round-trip parse).
  App side `Data/SlateWidgetBridge.swift`: `projectOpened(_:)` marks the LAST-OPENED project (id in
  group UserDefaults) + writes snapshot + `WidgetCenter.reloadTimelines`; `refresh(using:)` re-fetches
  by id (clears the widget if the project was deleted). The thumbnail is the NEWEST capture as
  `SlateWidgetBridge.thumbnailJPEG(for:)` — the SAME composite the gallery detail shows:
  `CaptureRenderer.thumbnail(for:)` base (NSCache'd) + sun/moon overlay
  (`SunOverlayRenderer.render ?? baked PNG`, cropped to the cinema aspect, full alpha) + stand-in
  (cropped, 0.4 alpha = LayerComposer's default). @MainActor (model access); only the file write +
  widget reload go off-main.
  Hooks: ProjectDetailView.onAppear (defines "last opened"), viewfinder fullScreenCover onDismiss +
  capture-delete (count changes), project deletes in both list + detail, and RootView
  scenePhase→background (catch-all re-snapshot).
- **Deep links:** app Info.plist registers scheme `dvf`. RootView `.onOpenURL` → `SlateDeepLinkRouter`
  (singleton ObservableObject) + switches to the Projects tab; ProjectListView consumes
  `pendingProjectID` (pushes `path = [project]`, drops stale links); ProjectDetailView
  `consumeArrival(at:) -> Arrival?` (.gallery/.viewfinder) from BOTH `.onAppear` AND
  `.onChange(of: router.pendingProjectID)` (a tap can land while the page is already on screen).
  ⚠️ The REC arrival opens the fullScreenCover after a ~450ms sleep — UIKit silently DROPS a cover
  presented while the nav push is still animating. A gallery arrival sets showViewfinder=false so
  the captures grid is revealed if the viewfinder was covering it.
- **Widget UI** (`SlateWidget/SlateWidget.swift`): clapper-stick stripe bars (Canvas, two bands offset
  half a period), PROD row (underlined on large), logo well (`productionLogoData` PNG via the store;
  `film` placeholder), **last-capture thumbnail** (`CaptureThumbWell`: shown at the capture's OWN
  cinema aspect via scaledToFit — owner spec: correct aspect, NO border/box, square corners, sun/
  stand-in overlays included; height-capped on medium (in the bottom row next to the captures
  cell); on LARGE it owns the WHOLE middle: edge-to-edge width (the large layout applies its 16pt
  padding per-row so the image escapes it), vertically centered in the space the header/footer
  leave; 16:9 viewfinder-icon placeholder when no captures; tap → gallery). **`SlateHeaderRow`** = the header per owner iteration: PRODUCTION title + SCENE +
  SHOT as UNBOXED fields at the SAME size/font, value bottoms anchored to ONE shared hairline
  rule that runs under all three; logo at the right drawn RAW (no grey well) and the slate
  background LIGHTENED to 0.15 so black logos read. (History: a "SCENE · SHOT" text caption
  under the thumbnail, a boxed `SceneShotCells` top row, and a full-width `SlateBottomStrip`
  footer were each built then REVERTED by owner feedback — don't reintroduce.) Footer = amber
  captures pill (**Link → gallery**) + red REC capsule (**Link → viewfinder**). Scene/shot ride
  the snapshot as optionals so old JSON decodes. `.widgetURL` fallback = gallery;
  empty state prompts to open a project. Timeline = one entry, `.never` (app pushes reloads).
  `.contentMarginsDisabled()`.
- Locked by `SlateWidgetTests` (store round-trips incl. nil-image-removes-stale for logo AND thumb,
  clear, deep-link round-trip + malformed rejection, router arrival state machine, Project→snapshot
  mapping + name fallback). NOT device-verified: widget appearance, tap targets, App Group
  provisioning on device (owner hit an Xcode account sign-in failure — needs re-auth in
  Xcode Settings → Accounts, then automatic signing registers the group + widget profile).

CAPTURE HEADING FIX — compass referenced to portrait while shooting landscape (~90° off):
- Owner spotted it via the shadow map: the FOV cone direction was wrong. Root cause:
  `Capture.headingDeg` comes from `LocationProvider`'s `CLHeading.trueHeading`, and CoreLocation
  references that to the device top edge named by `manager.headingOrientation` — **default
  `.portrait`**. The viewfinder is landscape-locked, so the reported heading was the SHORT edge's
  bearing, ~90° off the lens direction, everywhere `headingDeg` is consumed (shadow-map cone,
  "43° NE" framing label, PDF).
- Fix (LocationProvider.swift): mirror the real `UIDevice.orientation` into
  `manager.headingOrientation` (orientation-change observer started with heading updates).
  `headingOrientation(for:)` maps 1:1 — **do NOT invert landscape left/right** the way AVFoundation
  capture rotation does; that puts the heading 180° off. Flat/faceUp/faceDown/unknown → keep the
  LAST VALID reference (`lastValidHeadingOrientation`) so laying the phone flat doesn't snap the
  compass back to portrait. Locked by `HeadingOrientationTests`. NOT device-verified — owner should
  re-shoot and check the shadow-map cone; old captures keep their wrong stored heading.
  (`SunTrackerMotionProvider`'s CoreMotion heading was always correct — `.xTrueNorthZVertical` yaw
  is orientation-independent; only the CLHeading path had the bug.)

STARTUP + PERF PASS #3 (launch rotation dance + main-thread render hitches; 505 tests pass):
- **Launch rotation fixed at the root — three compounding causes:** (1) Info.plist listed Portrait, so
  iOS launched the window portrait and then visibly rotated it into the landscape-locked viewfinder
  tab. iPhone `UISupportedInterfaceOrientations` is now LANDSCAPE-ONLY (governs the LAUNCH orientation
  only; the AppDelegate's `supportedInterfaceOrientationsFor` overrides it at runtime, so other tabs
  still rotate to portrait). (2) `CameraPreview` keyed `videoRotationAngle` off the PHYSICAL device
  orientation — at launch you're still holding the phone portrait, so the feed flipped through wrong
  angles inside the already-landscape window. It now ALWAYS follows the window scene's
  `interfaceOrientation` (the layer's actual coordinate space); device-orientation notifications are
  kept ONLY to catch the 180° landscapeLeft↔Right flip (no bounds change → no layoutSubviews), re-read
  one runloop tick later so UIKit has rotated first. (3) `RootView.onChange(of: selectedTab)` never
  fires for the INITIAL tab, so no `requestGeometryUpdate` was issued at launch — `.onAppear` now
  asserts the lock. Also removed the dead iOS<16 KVC-orientation fallback (target is iOS 18).
- **Cold-start warmer priority inversion:** the viewfinder's `onAppear` forces the same
  `LutCatalog`/`LUTLibrary` statics on MAIN (applyDefaultLookOnOpen); statics are dispatch_once, so if
  the `.utility` warmer thread started the build first, main blocked behind a low-priority thread.
  `ColdStartWarmer.warmInBackground()` now runs `.userInitiated`. `PresetLibrary.seedIfNeeded` also
  probes with `fetchLimit = 1` instead of materializing every CameraBody row at launch.
- **Thumbnail cache was NOT size-aware (latent correctness bug):** `CaptureRenderer.thumbCache` keys
  omitted `maxDimension` while callers request 320 (project grid) / 640 (widget) / 1080 (gallery) /
  2048 (review share) — whichever rendered FIRST was returned to everyone (widget 640 → blurry gallery
  rows; a 2048 "full-res" share could get a 640 back). Keys now include the size + a per-capture
  GENERATION (NSCache can't enumerate keys, so `invalidateThumbnail` bumps `thumbGenerations[id]`
  under `thumbGenLock`; stale entries age out via countLimit). `ThumbnailLoader.load` gained
  `allowProxy:`; the gallery SHARE and the capture DETAIL pass `allowProxy: false` so a RAW capture is
  really developed, never the 640 grid proxy.
- **Main-thread render hitches moved off-main** (snapshot-on-main → render-detached, the GalleryView
  pattern): (1) `SlateWidgetBridge` — the widget's last-capture composite (a full develop for RAW) ran
  on the MAIN actor on every project open / viewfinder dismiss / delete / backgrounding; now
  `ThumbnailSnapshot` (Sendable) gathers model fields on main and `thumbnailJPEG(from:)` renders
  through the shared `ThumbnailLoader` off-main. (2) `CaptureDetailView.renderDisplayedImage` — the
  full-res composite (or RAW develop) ran synchronously in `.task` on main, blocking the push
  animation; now async: `ThumbnailLoader` at 2048 (no proxy) + metadata burn + sun-overlay re-render
  all detached (`renderSunOverlay()` folded in). (3) `ProjectCard` decoded the externally-stored logo
  PNG at FULL resolution on every row re-render (fresh UIImage each body eval also defeats CA's
  decoded-image cache); now a row `@State` loaded via `.task(id: productionLogoData)` +
  `preparingThumbnail` at 96px off-main.
- NOT device-verified (sim has no camera): owner should confirm the app now LAUNCHES directly in
  landscape with no preview flip, and that opening a project / capture detail no longer hitches.

COMPANION SYNC — PROJECT FOCUS + iPad ASSET-CACHE MANIFEST (fixes "iPad only follows after
exit/reopen" + re-transfer waste; 557 tests pass):
- ROOT CAUSE (follow bug): the iPad's visible list tracks `activeProjectID`, which was ONLY set by
  `.projectSnapshot` receipt — and EVERY arriving snapshot hijacked it. On (re)connect the camera
  rebroadcasts ALL projects (createdAt desc), so the LAST snapshot won and the iPad parked on the
  OLDEST project until the phone re-sent the current one (by exiting/reopening its detail page).
- FIX: new `.projectFocus` envelope (`CompanionProjectFocus{projectID}`) = "the phone is working in
  project X". `CompanionSyncHub.focus(project:)` (called from `ProjectDetailView.onAppear`, replacing
  the plain broadcast) tracks `focusedProjectID`, sends snapshot + focus; on peer connect the hub
  broadcasts the FOCUSED project FIRST (its assets head the transfer queue), then the rest, then the
  focus envelope. `.projectSnapshot` receipt NO LONGER steals focus (only adopts when active is nil or
  matching); only `.projectFocus` switches the companion's list. Queued focus envelopes dedupe to the
  latest. The companion PERSISTS the focused id (UserDefaults `companionActiveProjectID`) and `seed()`
  prefers it, so a relaunched iPad reopens on the right project from its local cache before any peer
  connects. Also: `ProjectSettingsSheet` dismissal now re-broadcasts the project (title/director/DP
  edits weren't synced; locations already broadcast inline).
- ROOT CAUSE (transfer waste): the iPad already persists every asset to `CaptureStore` (a real disk
  cache), but the camera's `sentAssetNames` dedupe is in-memory — every camera relaunch/reconnect
  re-sent every multi-MB HEIC in every project.
- FIX: the companion's HELLO now carries an asset MANIFEST (`CompanionHello.assetNames` =
  `CompanionSyncService.localAssetManifest()`, the capturesDir listing). CRITICAL ORDERING: the
  camera's full rebroadcast (`onPeerConnected`) now fires on RECEIPT of that hello — not on the raw
  session-connect event — so the manifest is merged into `sentAssetNames[peer]` BEFORE any
  `sendResource` calls; only files the iPad doesn't have cross the wire. `receive(_:from:)` is
  internal (takes the peer) for tests. Protocol version bumped to 2 (same-build peers only).
- Locked by `CompanionFocusTests` (focus switches / snapshots don't steal / persisted seed / manifest
  merge + rebroadcast trigger / manifest listing / queued-focus dedupe) + envelope round-trips. Also
  fixed a STALE pre-existing test: capture snapshots intentionally ship master + sun/stand-in overlay
  PNGs (`assetNames`), the old test expected only the master.
- PHONE→iPad SLATE EDITS (owner-reported follow-up): `CaptureDetailView`'s slate menus (Scene/Shot,
  Int/Ext, Day/Night, Location) saved to SwiftData but never broadcast — iPad→phone worked (the
  companion editor sends patches), phone→iPad silently didn't. Now `saveAndSyncSlate()` (save + full
  `broadcast(capture:project:)` upsert — camera is authoritative, upsert keeps the iPad's "verified"
  status, manifest dedupe means no image bytes resent) backs every slate mutation there.
  `assignToProject` also mirrors a MOVE: broadcasts the shrunk source project's snapshot (purges the
  capture there) then the destination snapshot (or an unfiled upsert for Gallery).
- NOTES in REVIEW (owner request): the phone's Review screen had notes hardcoded to "" ("no longer
  edited in Review") while the iPad editor only passed the existing value through — the patch/
  fingerprint wire format ALWAYS carried notes, but neither side had a field, and a phone review
  save stamped notes to empty. Both slate cards now have a "NOTES" `SlateNoteField` below
  DIRECTOR'S NOTE (phone `ReviewView.slateCard` + iPad `CompanionCaptureEditor.slateCard`), wired
  through the existing live loops: state var + `metadataValues`/`reviewMetadataValues` (autosync
  trigger) + `currentPatch`/`currentReviewPatch` + `resetState`/`applyIncomingMetadata`/
  `applyReviewPatch`. No protocol change needed. Notes remain read-only in the gallery detail.
- NOT device-verified (Multipeer needs two real devices): owner should confirm (1) opening a project
  on the phone switches the iPad immediately, (2) reconnecting mid-project lands the iPad on the
  CURRENT project, (3) second connect of the day transfers only NEW captures (watch the per-row
  progress bars — cached ones should appear instantly), (4) editing Scene/Shot etc. in the phone's
  capture detail updates the iPad row live, (5) NOTES typed on either device's review screen appear
  on the other live and persist through Save.

STAND IN LENS GATE — rethought "lens too wide" handling (owner spec):
- OLD: any lens wider than the AR camera silently DEACTIVATED Stand In with a generic toast.
  NEW: `StandIn/StandInLensGate.swift` (pure, no UIKit/ARKit) owns the math — `isCompatible`
  (the tan-ratio ≥ 0.999 test `arZoomRatio` uses), `incompatible(focals:)`, `nearestCompatible`,
  `minCompatibleFocalMM` (analytic: tan(hfov/2)=C/f, so the zoom floor derives from ONE probe,
  +0.5% margin), and `enableWarningLines` (the composed user-facing text).
- ENABLE-TIME WARNING (one composed toast, 5s): lists the selection's incompatible focals
  ("Too wide for Stand In (disabled): 14mm, 18mm"), a clamped zoom range ("Zoom limited to
  21–100mm"), any auto-switch ("Switched to 25mm"), and — when a grade is active — "LUT still
  records to captures — the live view is ungraded" (true: AR mode stops the AVCapture session so
  the graded live preview is gone, but `postGradeARStandInSnapshot` bakes the LUT into stills).
  The same LUT reminder shows PERSISTENTLY under the STAND IN title (`StandInControlsOverlay.lutNote`).
- CHIP COLOR CODING + BLOCKING: while Stand In is active every lens chip is tinted — green
  (`DVChip.Tint.enabled`) = usable, red (`.blocked`) = too wide; tapping a blocked chip does NOT
  select it, it flashes `StandInLensGate.blockedLensMessage` ("… disable Stand In to use this
  lens"). Both project-mode (grouped) and standard-mode chip rows; the blocked set is computed
  once per row build (`standInBlockedFocalSet`) since per-chip `effectiveLenses` walks would be
  O(n²) SwiftData reads. `scrubFocal` (swipe + volume buttons) skips blocked presets.
- ZOOM LENSES = HARD RANGE RESTRICTION (owner request, not reactive snap-back): `ZoomWheelView`
  gained `restrictedBelowMM` — the too-wide-for-AR segment draws as a RED zone with a divider at
  the floor and the drag clamps at the floor (can't enter it). `standInZoomFloorMM` (nil when off/
  prime/whole range fits) feeds the wheel AND the volume-button step/ramp clamps, so no control can
  reach the blocked range while Stand In is active. The floor is the analytic
  `minCompatibleFocalMM` — updates when the real AR intrinsics arrive.
- NO MORE SILENT DEACTIVATE: `updateStandInFeedMode` now SNAPS to the nearest compatible focal
  (zooms clamp to the analytic floor) instead of shutting off; Stand In only deactivates when NO
  selected lens fits. `.onChange(of: standIn.arCameraHFOVDeg)` re-runs the gate when the REAL AR
  intrinsics arrive (pre-AR estimate is the 68° fallback). `flash()` gained duration + a
  generation counter (an old toast's dismissal can't clear a newer warning early); `DVToast` is
  multi-line now (rounded rect when the message has newlines).
- Locked by `StandInLensGateTests` (threshold, incompatible list, nearest/none, analytic floor
  tight + sample-invariant, real-FOVEngine sanity, warning composition). NOT device-verified
  (sim has no camera/AR): owner should check chip tints, the blocked-tap toast, zoom clamp
  behavior on a zoom lens, and the enable-time composed warning on a real device.

STAND IN FIGURES — 17 REAL silhouettes from the owner's Adobe Stock sheet (final; replaced two
failed generations: the tiny bundled PNGs ("Tech N9ne" 554px / 200px, deleted), then PROCEDURAL
male/female vector figures (owner: "don't look human" even after a Loomis-canon proportion rebuild —
`StandInSilhouettes.swift` was deleted with its tests; lesson: don't hand-draw humans, use real art):
- SOURCE: `AdobeStock_70245256.ai` in the REPO ROOT (owner-provided; licensed, see ATTRIBUTIONS.md;
  NOT bundled — it's outside the app's synchronized group). It's a DOS-binary EPS (PS + TIFF preview),
  not PDF-compatible: macOS lost PostScript rendering, so the pipeline is Ghostscript (brew) EPS→PDF,
  then a scratchpad Swift tool (`extract_figures.swift`, pattern documented here; cubes-not-generators
  convention applies — the PNGs are the committed artifact).
- EXTRACTION (the non-obvious parts, in case figures are ever re-cut):
  (1) the EPS paints an OPAQUE WHITE background rect — alpha can't segment; FLOOD-FILL from the
  borders over transparent/near-white marks true background, enclosed whites (shirts) survive.
  (2) CGContext DATA rows are TOP-DOWN while PDF space is y-up — get this wrong and the floor lands
  in the wrong place while everything still "kind of works" (first attempt silently clipped figures
  to ~3200px). (3) each figure has a MIRROR REFLECTION below the floor whose first rows are nearly
  as black as the shoes — no luma threshold separates them; the working floor detector = per-row
  count of near-black pixels (luma<0.15), floor = last row holding ≥50% of the PEAK count (+1 row
  sole AA). (4) figures whose bboxes overlap are NOT fused — segment by pixel connectivity, no
  bbox merging (that fused neighbours); per-figure re-render is MASKED to its own component
  (dilated, low-res lookup) so an overlapping neighbour's arm doesn't leak into the crop.
  (5) each figure re-rendered from the VECTOR PDF at 4096px height (never-pixelated bar) + a 256px
  `_thumb` sibling; background keyed via the same border flood at high res. (6) ENCLOSED holes
  (arm-on-hip triangles, leg gaps — border flood can't reach them; owner caught this on device):
  the bg rect renders at ~251-254 while white GARMENTS are painted ≤246, so any enclosed opaque
  PURE-white (>250) component is trapped background → cleared (+1px AA-rim dilation); verified by
  compositing over magenta. Locked by `StandInFigureTests.enclosedHolesCleared` (no opaque >250 px).
- BUNDLE: `Resources/StandIns/standin_01…17.png` + thumbs (5.4MB total). `BuiltInSilhouette.all` =
  the 17 ("Figure N", ids 0–16); `image` loads via UIImage(named:) (system-cached, flat-build-safe
  fallback paths), `thumbnail` NEVER decodes the master. `StandInImage` (report-gallery picker) is
  now LAZY (`@autoclosure` image provider + thumbnail closure; rows draw `.thumbnail`) — eager
  mapping would decode 17×4096px on library init. `StandInNodes.applyBodyMaterial` keeps
  `mipFilter = .linear` (4096 textures shimmer with the default nearest mip when minified).
- Locked by `StandInFigureTests` (17 present ≥4000px, thumbs ≤512, transparency + tight-crop +
  opaque-interior spot checks, lazy library mapping). NOT device-verified: owner should place a few
  figures in AR, check the reflections are gone at the feet, and punch in with a long lens.

STAND IN OCCLUSION OVERHAUL (owner: "almost non functional" — all three surfaces were weak):
- LIVE AR (`StandInARView`): **person occlusion added** — `.personSegmentationWithDepth` frame
  semantics (ARSCNView composites people over figures automatically; works without LiDAR). Because
  Apple doesn't publish the 4K-video-format feature matrix, an invalid combination fails the WHOLE
  session (frozen feed) — new `session(_:didFailWithError:)` + `configReductionLevel` ladder retries:
  0 = 4K+person+mesh → 1 = drop 4K → 2 = drop person → 3 = minimal. **Occlusion outranks 4K.** The
  ladder is the pure `StandInCoordinator.ARConfigPlan.plan(level:supports…)`; `makeConfiguration(level:)`
  applies it. LiDAR scene-mesh occluders unchanged (depth-write-only nodes, renderingOrder −10).
- STILL OCCLUSION (`StandInDepthOcclusion` rewritten): (1) **per-figure masking** — new
  `StandInOverlayLayer{image, virtualDepthM}`; `StandInCaptureCoordinator.renderFigureLayers(size:)`
  renders each figure ALONE (isHidden toggles) + its **camera-space z-depth**
  (`cameraSpaceDepth` — depth maps store optical-axis z, NOT euclidean distance; the old single
  nearest-euclidean depth mis-masked every multi-figure scene and wide-lens edges);
  `composite(layers:depth:)` masks each at its own depth then composites far→near. (2) **feathered
  cut** — `visibility()` smoothsteps over [virtual−0.30m, virtual] so depth noise at equal depth
  (figure against a wall) never erases it (old: hard binary at −0.15m). (3) **bilinear depth
  sampling** with invalid-neighbour fallback (old nearest-neighbour printed the low-res depth grid
  into mask edges); aspect-fill `DepthMapping` hoisted out of the per-pixel loop (old code called
  `LiDARFocusMeasurer.depthPixel` 12M times). Invalid/hole depth → keep figure. (4) Capture path
  (`processCapture`) prefers the layers provider; falls back to the flat all-figures render (unmasked)
  and LOGS when the still delivers no depth map (`AppLog.standIn` — the silent-nil-depth case was
  invisible before). Removed: old `apply(to:)`, `overlayVirtualDepthProvider`/`nearestFigureDepth`/
  `standInVirtualDepthM` (dead single-depth path). BONUS FIX: selection rings were baked into still
  overlays — `renderOverlay`/`renderFigureLayers` now hide rings during offscreen renders.
- Locked by `StandInOcclusionTests` (5 suites: visibility ramp incl. equal-depth + invalid-depth
  guarantees, camera-space z vs euclidean, 16:9-over-4:3 middle-band mapping, bilinear + hole
  fallback, per-figure composite with synthetic AVDepthData, config ladder ordering). 600 tests pass.
- NOT device-verified (sim has no camera/LiDAR). On device check: (1) live AR — a person walking in
  front of a figure hides it; furniture/walls occlude after a brief scan; if the feed ever freezes on
  enable, Console `StandIn` category shows the config-ladder retry. (2) wide-lens capture mode —
  a still with a figure behind a real object masks it with a soft edge; multi-figure scenes mask each
  figure at its own distance. (3) Capture-mode LIVE overlay still has NO occlusion (figures draw over
  everything until the still) — deliberate scope cut; option if wanted: reuse the AR session's saved
  scene mesh as occluders in the overlay SCNScene (approximate, drifts with walking).

CAMERA MOVEMENT METADATA + arrow diagrams (new slate field; 636 tests pass):
- `Imaging/CameraMovement.swift`: `enum CameraMovement` (16 cases) whose **rawValue IS the display label**
  ("Dolly In", "Crane / Jib Up", …) so every slate UI stores/shows the string directly and
  `CameraMovement(rawValue:)` maps a stored capture back to its glyph. 10 from the reference sheet + 6 authored
  (Pedestal Up/Down, Truck Left/Right, Dolly Zoom In/Out). `CameraMovementGlyph` draws the white-arrow diagrams
  in pure CoreGraphics (like the scopes/sun graph/slate — no bundled assets), so ONE renderer feeds both the
  picker/preview and the PDF burn-in. NO frame border is drawn (the still/chrome is the frame). Authored-glyph
  design (owner-approved via AskUserQuestion, then iterated on real exports): pedestal = single arrow on a
  post/base bar (vs crane's two solid side arrows); truck = DASHED-shaft arrows top+bottom, `dashedArrow` (dashes
  = the track; pan's arrows are solid — owner spec, replaced the earlier solid-arrow-over-dashed-rail version);
  **dolly in/out = `dollyTrack`, a converging dashed TRAIN TRACK** (owner spec: two dashed rails from the bottom
  centre toward the horizon, rising ~1/3 of the frame height — bottom spread s×0.16 → top s×0.055 — heads on the
  FAR ends for in, NEAR ends for out; replaced a plain bottom arrow, then a dashed-side-verticals version);
  dolly-zoom-in = corner arrows OUT (zoom) + the SAME `dollyTrack` in (the Vertigo counter-motion); dolly-zoom-out
  mirrors (corners IN + track out). The track spans y ≈ 0.67→0.95 of the frame, below the centre-clear band at
  every aspect ratio.
- Stored on `Capture.cameraMovement: String` (defaulted "" — lightweight migration); `capture.cameraMovementValue`
  typed accessor. Chosen on the **slate wherever it appears**: Review (`ReviewView.slateCard`) + iPad companion
  editor (`CompanionCaptureEditor.slateCard`) via a shared `SlateDialogField` (options `CameraMovement.pickerOptions`),
  and gallery detail (`ProjectDetailView.slateSection`) via `slateMenu`. Set in `ReviewView.save()`.
- WIRE FORMAT: `CompanionCaptureSnapshot.cameraMovement` + `CompanionCaptureMetadataPatch.movement` (both
  defaulted "" so labeled call sites/tests compile unchanged) folded into BOTH `metadataFingerprint`s (so a
  movement edit triggers autosync) and the two `CompanionSyncMapping` inits, the hub apply-patch/apply-snapshot,
  and the service apply-patch — so a phone↔iPad slate edit round-trips. ⚠️ NOTE (learned via a failing test):
  Swift's synthesized `Codable` does NOT default a MISSING key (it throws `keyNotFound`) — the field defaults
  only help labeled callers; cross-version decode already relies on protocol v2 = same-build peers (true of every
  defaulted snapshot field), so this is fine.
- PDF (owner: burn-over-still toggle AND always described verbally on the slate): `PDFReporter.slateFields` gains
  a "Movement" row (between Day/Night and Location, em-dash when unset). `LayerState.movementVisible` +
  `GenerateReportView` Step-2 pictogram toggle (icon `arrow.up.and.down.and.arrow.left.and.right`, shown when a
  selected capture has a movement) burns the glyph onto the cinema-cropped still, exactly like the sun/stand-in
  overlays. `ReportGalleryView` mirrors the same toggle + burn for its live preview.
- ⚠️ EXPORT-FEEDBACK FIXES (owner, iterating on real exports):
  (1) OPACITY was uneven because the glyph was rendered at α0.7 PER-STROKE, so the filled arrowhead compounded
  over its shaft (~0.91). Fixed: render the glyph SOLID white, then `compositeOverlay` applies ONE global alpha
  (0.7) over the flattened glyph (`overlay.draw(…, alpha:)`) — uniform everywhere. The `alpha:` param was added
  to BOTH `compositeOverlay`s (default 1 keeps sun/stand-in unchanged).
  (2) Arrows too big / too central → SMALL, thin (lw = s×0.028), SHORT arrows pushed HARD to the frame
      edges/corners (inset 0.03; pan/truck on top+bottom edges, crane on left+right, zoom in the corners,
      dolly/pedestal short against the bottom). Iterated twice: compact-centred (inset 0.20) was still too
      prominent — owner wanted smaller AND pushed to the edges.
  (3) Tilt took SIX passes (owner kept flagging it — worst glyph of the set): backwards → checkmark-like →
      line-through-the-arrow-point → fat-triangle head ("silly" vs the reference) → barbed head (rejected:
      inconsistent with the set) → stroke intersecting the head's SIDE. FINAL (owner spec: "the line connects
      to the very middle of the back of the arrow"): `arcArrow` strokes the FULL arc and anchors the standard
      flat `arrowHead`'s (lw×3.4) **BASE CENTRE exactly on the arc's endpoint**, tip released outward along the
      tangent — no trim heuristics at all. Any approach that puts the TIP on the circle and trims the stroke
      back CANNOT joint cleanly: the arc curves away from the tangent, so the stroke either pokes through the
      point or lands beside the head's base. `tiltArcs` = tight curl (r = s×0.15, 135° sweep, `t0 = π*0.25`,
      capped where the arc would cross the centre band on a 1.00:1 crop), heads straight up/down on the OUTER
      corners. (The earlier `quadArrow` bezier curls were removed.)
  (4) Added Dolly Zoom Out.
  A throwaway XCTest (`CameraMovementGlyph.image` composited at 0.7 over grey) renders a contact sheet for the
  owner to eyeball each pass — pattern only, not committed; the review page is a published Artifact.
- ASPECT-RATIO SAFETY (owner: "test these to make sure they work with every aspect ratio"): the glyph is burned
  over the CAPTURED cinema crop, which ranges 1.00 → 2.76. **Sizes derive from the SHORTER side `s`, and
  edge-anchored elements use ABSOLUTE insets from the edge, not width fractions** — mixing an s-sized arrowhead
  with a width-fraction position let heads bleed off-frame on a square/narrow crop (found by working the math,
  not on device). `tiltArcs`/crane/pedestal are all s-based. Locked by `CameraMovementTests
  .holdsUpAtEveryAspectRatio`, which drives off `AspectRatio.all` (so a new ratio is covered automatically) and
  for all 16 moves × 13 ratios asserts: it draws, no ink on the outermost rows/cols (never clips), and the middle
  30% is empty (edge-anchored). NOTE: kept as ONE render+probe pass — three separate pixel-scanning tests cost
  ~5.5 min; combined + rendered at 260px it's ~29s.
- Report UI: the movement burn-in is a **"Camera Movement" Toggle** in Step 2 (owner preferred a labelled toggle
  like Logo Watermark / Frame Lines over the pictogram button); sun/stand-in remain pictogram buttons.
- Locked by `CameraMovementTests` (15 cases/unique labels, rawValue round-trip, every glyph renders visible
  pixels, opposite moves differ, snapshot mapping + JSON round-trip, fingerprint tracks movement) + updated
  `SlateFieldsTests`/`ImagingHelpersTests`. Built + all tests pass (iPhone 17 Pro sim). NOT device-verified
  (sim has no camera): owner to eyeball the diagrams on a real report export — tilt's rotational curls are the
  most tweakable (small arrowheads); all coordinates are in `CameraMovementGlyph.draw` for easy adjustment.

CAMERA CONTROL LAUNCH — iPhone 16 Camera Control button opens the viewfinder in the last project
(623 tests pass; app + both extensions build/install on iPhone 17 Pro sim):
- Owner goal: pressing the iPhone 16 **Camera Control** side button launches Directors Viewfinder
  straight into the **viewfinder of the last-opened project** — the SAME destination as the Slate
  widget's REC button. The destination was already built (`SlateDeepLink.viewfinder(projectID:)` →
  `SlateDeepLinkRouter` → ProjectListView pushes → ProjectDetailView opens the viewfinder); the
  last-opened project id is already persisted in the App Group (`SlateWidgetStore.lastOpenedProjectKey`).
  So routing is pure REUSE — the only new work was Camera-Control ELIGIBILITY + a launch signal.
- **New ExtensionKit target `CameraCaptureExtension`** (Locked Camera Capture Extension). iOS only
  lists an app in Settings → Camera → Camera Control if it ships this. ⚠️ It is an **ExtensionKit**
  extension, NOT a legacy app-extension (this bit us once): `productType =
  com.apple.product-type.extensionkit-extension`, appex `explicitFileType =
  wrapper.extensionkit-extension`, Info.plist uses `EXAppExtensionAttributes` →
  `EXExtensionPointIdentifier = com.apple.securecapture` (NOT `NSExtension`), and it embeds in
  `Extensions/` via a dedicated **"Embed ExtensionKit Extensions"** copy phase (`dstSubfolderSpec = 16`,
  `dstPath = $(EXTENSIONS_FOLDER_PATH)`) — a legacy `PlugIns/` (spec 13) embed fails to install with
  "extensionDictionary must be set in placeholder attributes". pbxproj hand-edited (ids `A3xxxxxx`),
  mirroring the SlateWidget precedent otherwise. Entitlement `com.apple.developer.locked-camera-capture`
  on BOTH the app (`DirectorsViewfinder.entitlements`) and the extension
  (`CameraCaptureExtension.entitlements`) + the shared App Group.
- **Locked-screen capture is deliberately minimal** (owner choice): `CameraCaptureExtension/` =
  `CameraCaptureExtensionMain.swift` (`@main LockedCameraCaptureExtension` → `LockedCameraCaptureUIScene`)
  + `LockedCaptureView.swift` (AVFoundation preview + shutter; `AVCaptureEventInteraction` — note: in
  **AVKit**, not AVFoundation — wires the hardware button; stills written to `session.sessionContentURL`).
  No SwiftData / App Group / LUT pipeline (all restricted in the locked sandbox). Main-app ingestion of
  locked captures on unlock (`LockedCameraCaptureManager.sessionContentUpdates`) is a deferred follow-up.
- **Shared intent** `CameraControlShared/ViewfinderCaptureIntent.swift` (a new synchronized group in BOTH
  the app + extension targets — the WidgetShared pattern; Apple requires a `CameraCaptureIntent` compiled
  into both or Camera Control won't discover it). Self-contained (the extension can't see app code or
  WidgetShared), so it owns `CameraControlLaunchShared.{appGroupID, launchRequestedKey}` as the single
  source of truth. On the UNLOCKED launch its `perform()` runs in the APP process and sets the one-shot
  App-Group flag.
- **Routing** (`Data/CameraControlLaunch.swift`): `consumePendingLaunch()` — if the flag is set, clears
  it (one-shot) and returns `.viewfinder(projectID:)` for the stored last-opened project (nil if no flag /
  no last project). `RootView` calls it on `.onAppear` AND `scenePhase == .active` (decouples intent-vs-view
  init ordering at cold launch) and feeds the result through the existing `SlateDeepLinkRouter.handle(_:)` +
  `selectedTab = .projects` — identical to the `.onOpenURL` widget path.
- Locked by `CameraControlLaunchTests` (flag+last-project → viewfinder link; one-shot clear; no-flag → nil;
  flag-without-project still clears; shared-key contract). NOT device-verifiable on sim (Camera Control is
  iPhone 16 hardware, no camera/button on sim). ON DEVICE: (1) Settings → Camera → Camera Control → select
  Directors Viewfinder; (2) UNLOCKED press → app opens into the last project's viewfinder; (3) LOCKED press
  → minimal capture extension shows a preview + shutter. ⚠️ `com.apple.developer.locked-camera-capture` is a
  RESTRICTED entitlement — if signing fails on device, add the App Groups + Locked Camera Capture
  capabilities once in Signing & Capabilities (same as the SlateWidget App Group). RISK (documented,
  device-only): the exact in-app hook on the unlocked launch is `CameraCaptureIntent.perform`; the one-shot
  flag decouples timing, and if perform doesn't fire in-app on some iOS build the fallback is to set the
  flag from the extension hand-off / an NSUserActivity (same consume logic, no route changes).
- ⚠️ **CURRENTLY DISABLED for signing (Personal Team).** `com.apple.developer.locked-camera-capture` is a
  RESTRICTED entitlement that only a PAID Apple Developer Program membership can provision — the owner's
  account is a free **Personal Team**, so the capability isn't even in Xcode's list and device signing was
  blocked ("provisioning profile doesn't include the locked-camera-capture entitlement"). To let the rest
  of the app build/run on device, the feature was DETACHED (all source kept on disk, tests still pass):
  (1) the entitlement line is commented out in `DirectorsViewfinder.entitlements`; (2) in `project.pbxproj`
  the `CameraCaptureExtension` target is removed from the app's `dependencies` (dropped `A3000041`) and its
  appex removed from the "Embed ExtensionKit Extensions" phase (dropped `A3000030`) — so the app no longer
  builds/embeds/signs the un-provisionable extension. The routing code + shared intent stay compiled into
  the app (dormant, harmless). **TO RE-ENABLE (after enrolling in the paid program):** uncomment the
  entitlement in `DirectorsViewfinder.entitlements`, re-add `A3000041` to the app target's `dependencies`
  and `A3000030` to the "Embed ExtensionKit Extensions" phase `files` in `project.pbxproj`, then add the
  "Locked Camera Capture" capability to both targets in Signing & Capabilities under the paid team.
  NOTE: **App Groups** (used by the app + SlateWidget) is ALSO a paid-only entitlement, so a pure Personal
  Team will hit the same class of signing error there independently of Camera Control — that's pre-existing
  from the widget work, not changed here.

CAMERA-UNIT FIELD REMOVED (owner: "pointless for this app"): the "CAM" A/B/C/D slate dropdown is gone
everywhere — `Capture.cameraUnit` (SwiftData; dropping a stored property is a lightweight migration),
the Review + iPad companion slate cards, the companion wire format (`CompanionCaptureSnapshot` +
`CompanionCaptureMetadataPatch` + both fingerprints — **protocol version bumped to 3** since removing a
required Codable key breaks decode against old builds), `ContactSheetExporter` (the "CAMERA — X CAM"
row), and `DemoProjectSeeder`. The now-unused `SlateMenuField` component was deleted from
`SlateCardComponents.swift`. It was never on the PDF report or gallery detail. 625 tests pass.

VIEWFINDER SLATE SHEET REBUILD (pre-capture slate == Review slate; 636 tests pass):
- `SlateChipSheet` (SlateView.swift) was a plain non-scrolling VStack that overflowed the short
  landscape sheet. It's now built on the SHARED `SlateCardComponents` (same clapper-stripe card as
  Review) and condensed to fit without scrolling: compact header row (Slate · Clear Scene & Shot ·
  Done — no nav bar), then ONE SlateCard with SCENE|SHOT stepper digit fields, INT/EXT + TIME pill
  rows, and a LOCATION|MOVEMENT dialog row. A ScrollView remains as a safety net only. Production/
  Director/DP were REMOVED from this sheet (owner: not editable here; Project Settings owns them).
  The dead standalone `SlateView` struct was deleted (unreachable); `SlateData` remains (stamps
  production info on gallery-mode captures, editable nowhere now — deliberate).
- NEW per-shot fields wired end-to-end: `slateIntExt`/`slateDayNight`/`slateMovement` @State in
  QuickViewfinderView → stamped in `stampRenderLayers` (stills) + the video Capture + `ReviewPayload.
  slateIntExt/slateDayNight/slateMovement` → ReviewView opens pre-set. From `Capture.intExt/dayNight/
  cameraMovement` everything downstream (gallery, companion sync, contact sheet, PDF slate) works
  unchanged.
- SUN-FINDER AUTO DAY/NIGHT: `slateAutoDayNight` (QuickViewfinderView) = `SolarCalculator` at
  `skyManager.targetDate` → `ReviewView.timeOfDay` — the TIME pill row's first pill reads AUTO
  (label shows "TIME · AUTO DAY") when tracking; explicit pick wins. Resolution is the pure
  `SlateChipSheet.effectiveDayNight(selected:auto:)`, used by both the display and
  `resolvedSlateDayNight` at save, so shown == stamped. Review keeps its own auto-fill for the
  empty case (`initialTimeOfDay`), so slate sheet / Review / capture always agree.
- SHARED COMPONENTS grown (SlateCardComponents.swift): `SlateStepperDigitField` (the big digit box
  + inline −/+ steppers with haptics) REPLACES `SlateDigitField` (deleted) — used by the chip sheet
  AND Review's SCENE/SHOT (owner wanted type + step in both). `SlateCounter` = the pure base-26
  shot / numeric scene stepping math (extracted from QuickViewfinderView, which now delegates).
  `SlateDialogField` gained optional `customTitle`/`onCustom` ("Add New…" for locations; defaulted,
  Review/companion call sites untouched). Companion iPad editor intentionally keeps its dropdown
  scene/shot pickers (picks from already-used values).
- Locked by `SlateDayNightTests` (effective-value resolution, phase→option mapping, SF noon/midnight
  end-to-end, ReviewPayload defaults + hand-off) and `SlateCounterTests` (base-26 advance/decrement
  incl. Z→AA boundary round-trip, scene floor at 1). NOT device-verified: sheet fit in landscape
  without scrolling, AUTO pill width next to MAGIC, stepper feel in Review.

PROJECTS-LIST DELETE FINISHED (multi-select + swipe-to-delete; 648 tests pass):
- BUG: the Select mode's Delete lived in a `ToolbarItem(placement: .bottomBar)` — but RootView uses a
  CUSTOM floating tab bar (ZStack overlay, not TabView), so the system bottom bar rendered UNDERNEATH
  it and was never reachable. Multi-select could select but never delete. FIX: Delete is now a red
  trash button in the TOP bar next to Done (mirrors ProjectDetailView's gallery multi-select, which
  already did it this way for the same reason). Same confirmation dialog as before.
- SWIPE-TO-DELETE: the list is now a real `List` (plain style, clear row backgrounds, hidden
  separators, 6pt row insets ≈ the old 12pt LazyVStack spacing) because `.swipeActions` ONLY works on
  List rows — the old ScrollView+LazyVStack attempt silently installed a swipe recognizer that gated
  row taps (that's why the old code comment banned it). Rows navigate via `path.append` Buttons (a
  bare NavigationLink row in a List would add a second system chevron). ⚠️ The swipe Delete button is
  deliberately NOT `role: .destructive` — a destructive full-swipe animates the row away BEFORE the
  confirm dialog runs (and snaps back on Cancel); a `.tint(.red)` plain button looks identical without
  the auto-remove. Swipe + context-menu delete both route through `pendingDelete` → confirmation
  dialog (project deletion nukes captures irreversibly; the old context-menu delete had NO confirm).
- SHARED DELETER: `Data/ProjectDeleter.swift` — the delete + per-capture file-cleanup
  (invalidateThumbnail + CaptureStore.deleteCapture before the cascade) extracted from the two
  duplicated copies in ProjectListView + ProjectDetailView; both now call it (widget refresh stays at
  the call sites). Locked by `ProjectDeleteTests` (rows + files gone, other projects' files survive,
  multi-delete) — closes the long-standing "test the project-delete file-cleanup path" open item.
- NOT device-verified: List restyle should look identical to the old card list (spacing/tap feel),
  swipe action feel, top-bar trash reachable in Select mode.

## Open / next items

### SESSION HANDOFF (color-accuracy work — read first)
Goal the owner is driving toward: **the live viewfinder accurately previews what each LUT really
looks like (within the iPhone's abilities), and a capture reproduces it** — all derived
MATHEMATICALLY (owner's hard rule: "I can't trust my eyes, no eyeballed/feel values"). All work below
builds + passes (425 tests, iPhone 17 Pro sim). Cubes are committed artifacts; the `/tmp/gen*.swift`
generators are NOT committed (regen patterns are documented inline in the relevant CLAUDE.md sections).

DONE this session (see detailed sections above): Cineon-input fix; LUT-input classifier reads `.cube`
headers; one shared `LutGradePipeline` (live==capture==preview, locked by `captureMatchesPreviewEndToEnd`
+ `PipelineCheckEngine`); Show LUTs (log-domain filmic DRT, opens DR); Signal Check (verified the iPhone
IS clean Apple Log); **gamut management** (Rec.2020→AWG3/Rec.709, ~12% green desat, gray preserved);
**white-patch WB neutralize** ("Neutralize" chip).

NEXT (owner's 3-part "accuracy" plan — ALL 3 done):
- **#3 DONE — Output 709 / Display-P3 toggle.** See "OUTPUT-GAMUT TOGGLE" section above. Viewfinder
  "display" chip flips `ColorPipelineEngine.outputSpace`; `FilmOutputSpace.resolvedVariant` swaps the
  active print/Show look to its `Rec709 `↔`DCI-P3 ` sibling; the stored capture id carries the variant so
  every surface tags correctly. Generated the 6 DCI-P3 Show cubes (DCI gamma-2.6 anchored DRT).
  `OutputSpaceToggleTests` locks it. Also fixed the **Show LUT washout** (mid-slope re-anchor — see Show
  LUTs section). 431 tests pass.
- REMAINING follow-up (owner's "after #3"): generate Show variants for the **Fuji sims** (Eterna/Velvia,
  F-Log2 input) with the same DRT (the generator only does the Kodak/Fuji-3513DI Cineon prints today).
- NOT yet verified on device — owner shoots test frames per principled change (sim has no camera). Expect:
  Show looks no longer washed (mids at standard contrast, richer blacks, sky still held); P3 toggle gives
  wider-gamut output on the prints/Show looks.

ON-DEVICE VERIFY (sim has no camera — owner tests each principled change independently):
- Gamut: greens calmer (confirmed by owner, subtle as predicted).
- WB Neutralize toggle: cream-warm clouds → neutral grey, yellow out of greens, grass NOT de-greened.
  If the white-patch estimate misjudges a scene, tune `WhiteBalanceNeutralizer` sat-cap(0.35)/bright-
  percentile(0.80) — principled knobs, not feel.
- Show LUT highlight shoulder holds the sky (confirmed improved).

KNOWN GAP: WB gains persist only via the baked HEIC (common two-layer path is consistent); a gallery
RE-grade re-renders from clean WITHOUT the gains. Add `Capture.wbGains` (like the removed `colorTrim`
pattern) if that edge case matters.

- **Compile everything in Xcode and run ⌘U** — recent changes are unverified by a build.
- Review the New Project page's live layout on device and refine spacing/order/wording
  (this was the "needs a real screen" item that couldn't be done without Xcode).
- ~~Optional: a test for the project-delete file-cleanup path.~~ DONE — `ProjectDeleteTests` covers
  the shared `ProjectDeleter`.
- Backlog ideas previously floated: dedicated Z-Log2 / KineLOG3 transform LUTs (Z CAM /
  Kinefinity currently approximate with S-Log3 / Log3G10); Panavision Panaflex film bodies;
  project templates / duplicate; grow the film-stock LUT library.
