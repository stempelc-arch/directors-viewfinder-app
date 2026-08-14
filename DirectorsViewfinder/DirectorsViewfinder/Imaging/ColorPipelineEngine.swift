//
//  ColorPipelineEngine.swift
//  DirectorsViewfinder
//
//  Full color management chain — mirrors the DaVinci Resolve node approach:
//
//  FILM EMULATION path:
//    iPhone (Apple Log)
//      → [AppleLog → CameraLog]     per selected cinema camera
//      → [CameraLog → Cineon]       per selected cinema camera
//      → [Film Emulation LUT]       Kodak 2383 / Fuji 3513DI
//                                   auto-selected by: stock + white point + output space
//
//  USER LUT path:
//    iPhone (Apple Log)
//      → [AppleLog → CameraLog]     per selected cinema camera
//      → [User LUT]                 user-supplied .cube (expects camera-log input)
//
//  The user selects:
//    • Cinema camera  (drives both transform steps automatically)
//    • Film stock + white point  (the look)
//    • Output color space         (Rec.709 or DCI-P3 — a display/delivery setting)
//    • OR a user LUT file
//
//  Everything else is automated.
//

import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation

// MARK: - Grade model

/// What the user has chosen to apply after the camera-log transform.
enum LUTGrade: Equatable {
    case none
    /// Plain Rec.709 display — Apple Log → Rec.709 gamma, no film character.
    case rec709
    /// User-imported .cube. Receives camera-log signal.
    case userLUT(LUTItem)
    /// A bundled "Film Look" cube (display-referred, applied to the iPhone's processed
    /// video) or a creative look. The engine applies it directly (Rec.709 input).
    case lookLUT(LUTItem)

    var displayName: String {
        switch self {
        case .none:                         return "None"
        case .rec709:                       return "Rec.709"
        case .userLUT(let item):            return item.displayName
        case .lookLUT(let item):            return item.displayName
        }
    }

    var isActive: Bool { self != .none }

    /// Resolve a stored `LUTItem.id` (e.g. a project's defaultLUTID or a capture's
    /// gradeLUTID) into the correct grade case. Film/look cubes conform through the
    /// `.lookLUT` path (they declare their own log input); everything else is a
    /// `.userLUT`. Empty / "None" → `.none`. If the id can't be found in the
    /// library, the grade is `.none` rather than a broken reference.
    static func resolve(fromID id: String) -> LUTGrade {
        let trimmed = id.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, trimmed != LUTLibrary.none.id else { return .none }
        guard let item = LUTLibrary.all().first(where: { $0.id == trimmed }) else { return .none }
        // Bundled looks (film prints, Fuji sims, creative looks) conform through the
        // `.lookLUT` path to the log/display space they expect; user imports are `.userLUT`.
        if FilmEmulationLibrary.isFilmEmulationFilename(item.id)
            || LutCatalog.creativeLookIDs.contains(item.id) {
            return .lookLUT(item)
        }
        return .userLUT(item)
    }
}

// MARK: - Output gamut

enum FilmOutputSpace: String, CaseIterable, Identifiable {
    case rec709 = "Rec.709"
    case dciP3  = "DCI-P3"
    var id: String { rawValue }
    var displayName: String { rawValue }
    /// Folder prefix used in film emulation LUT filenames.
    var lutPrefix: String {
        switch self {
        case .rec709: return "Rec709"
        case .dciP3:  return "DCI-P3"
        }
    }

    /// The bundled print + Show LUTs ship as `Rec709 …` / `DCI-P3 …` sibling files; the
    /// output-gamut toggle flips between them. (filenamePrefix, space) pairs.
    fileprivate static let filenamePrefixes: [(String, FilmOutputSpace)] =
        [("Rec709 ", .rec709), ("DCI-P3 ", .dciP3)]

    /// The output space a grade filename explicitly declares via its prefix, if any.
    /// (`nil` for creative looks / user LUTs / single-space sims — no declared gamut.)
    static func declared(inGradeID id: String) -> FilmOutputSpace? {
        filenamePrefixes.first { id.hasPrefix($0.0) }?.1
    }

    /// Remap a print/Show LUT filename to THIS space's sibling variant when one exists
    /// in the library; otherwise return it unchanged. Looks without a space-prefixed
    /// sibling (creative looks, user LUTs, single-space Fuji sims) pass through, so the
    /// toggle is a no-op for them.
    func resolvedVariant(ofGradeID id: String) -> String {
        guard let cur = Self.filenamePrefixes.first(where: { id.hasPrefix($0.0) })?.0 else { return id }
        let swapped = lutPrefix + " " + id.dropFirst(cur.count)
        guard swapped != id,
              LUTLibrary.all().contains(where: { $0.id == swapped }) else { return id }
        return swapped
    }

    /// The library `LUTItem` for `id` remapped to this output space (the original item
    /// when there is no sibling, `nil` if neither is in the library).
    func resolvedItem(ofGradeID id: String) -> LUTItem? {
        let target = resolvedVariant(ofGradeID: id)
        return LUTLibrary.all().first { $0.id == target }
    }
}

// MARK: - Film look routing

enum FilmEmulationLibrary {
    /// True when a stored `gradeLUTID` is one of our bundled display-referred "Film Look"
    /// cubes. These route through the `.lookLUT` path (applied to the iPhone's processed
    /// display image). The whole bundled film library is now `<…> Look.cube`.
    static func isFilmEmulationFilename(_ filename: String) -> Bool {
        filename.hasSuffix(" Look.cube")
    }
}

// MARK: - Color Pipeline Engine

@MainActor
final class ColorPipelineEngine: ObservableObject {

    // MARK: Published state

    @Published var isEnabled: Bool = false {
        didSet { _isEnabledSnap = isEnabled }
    }

    @Published var activeGrade: LUTGrade = .none {
        didSet {
            _activeGradeSnap = activeGrade
            invalidateGradeCache()
        }
    }

    /// Whether to auto white-balance neutralize the feed (white-patch) so the LUT's own
    /// D55/D60/D65 white-point intention reads accurately on a neutral input.
    @Published var wbNeutralize: Bool = false { didSet { _wbNeutralizeSnap = wbNeutralize } }

    /// Whether to auto-anchor exposure: nudge the metered mid-gray back to scene-linear 0.18
    /// (the level film/look LUTs are authored for) before the LUT. The fix for LUTs reading
    /// crushed/washed indoors, where the iPhone's auto-exposure parks mid-gray off the LUT's
    /// expected level. See `SceneConditioner`.
    @Published var exposureAnchor: Bool = false { didSet { _exposureAnchorSnap = exposureAnchor } }

    /// The current smoothed white-patch gains (for UI display). Updated from `process()`.
    @Published var liveWBGains: WBGains = .identity

    /// The current smoothed exposure-anchor gain (for UI display). Updated from `process()`.
    @Published var liveExposureGain: Float = 1

    /// Whether the sensor is genuinely outputting Apple Log.
    /// When false (32BGRA fallback), skip log transforms — apply grade LUT only.
    @Published var sensorIsAppleLog: Bool = false {
        didSet { _sensorIsAppleLogSnap = sensorIsAppleLog }
    }

    /// Output display color space — determines which film emulation LUT variant is used.
    @Published var outputSpace: FilmOutputSpace = .rec709 {
        didSet {
            _outputSpaceSnap = outputSpace
            invalidateGradeCache()
        }
    }

    /// The cinema camera driving the log transform steps.
    @Published var targetCameraID: String = "alexaminilf" {
        didSet {
            if oldValue != targetCameraID {
                _targetProfileSnap = CameraColorLibrary.profile(for: targetCameraID)
                invalidateTransformCache()
            }
        }
    }


    // MARK: nonisolated(unsafe) snapshots — read by process() on videoDataQueue

    nonisolated(unsafe) private var _isEnabledSnap: Bool = false
    nonisolated(unsafe) private var _sensorIsAppleLogSnap: Bool = false
    nonisolated(unsafe) private var _activeGradeSnap: LUTGrade = .none
    nonisolated(unsafe) private var _wbNeutralizeSnap: Bool = false
    nonisolated(unsafe) private var _wbLiveGains: WBGains = .identity     // smoothed estimate
    nonisolated(unsafe) private var _exposureAnchorSnap: Bool = false
    nonisolated(unsafe) private var _exposureLiveGain: Float = 1          // smoothed estimate
    nonisolated(unsafe) private var _wbFrameTick: Int = 0
    /// Colour-management OFF so WB samples are raw Apple Log code values.
    nonisolated private static let wbSampleContext =
        CIContext(options: [.cacheIntermediates: false, .workingColorSpace: NSNull()])
    nonisolated(unsafe) private var _outputSpaceSnap: FilmOutputSpace = .rec709
    nonisolated(unsafe) private var _targetProfileSnap: CameraColorProfile =
        CameraColorLibrary.profile(for: "alexaminilf")
    // MARK: LUT caches

    /// Step 1 cache: Apple Log → Camera Log
    nonisolated(unsafe) private var _transformLUT: CubeLUT? = nil
    nonisolated(unsafe) private var _transformKey: String = ""

    /// Step 2 cache: grade (film emulation or user LUT)
    nonisolated(unsafe) private var _gradeLUT: CubeLUT? = nil
    nonisolated(unsafe) private var _gradeKey: String = ""

    // MARK: Public API

    var targetProfile: CameraColorProfile { CameraColorLibrary.profile(for: targetCameraID) }

    /// True when the active grade has a sibling in the opposite output space, i.e. the
    /// Rec.709 ↔ DCI-P3 toggle actually changes the render (prints + Show LUTs do;
    /// creative looks / user LUTs / plain log don't). Drives the HUD chip's visibility.
    var outputSpaceToggleApplies: Bool {
        guard let id = capturedGradeLUTID else { return false }
        let other: FilmOutputSpace = outputSpace == .rec709 ? .dciP3 : .rec709
        return other.resolvedVariant(ofGradeID: id) != id
    }

    /// True when the active grade is a DISPLAY-referred look (Rec.709 input) — our baked
    /// "Film Look" cubes and the bundled creative looks. These sit on the iPhone's PROCESSED
    /// video (the ISP does exposure/WB/tone-mapping) rather than Apple Log, so the look lands
    /// on a clean, well-exposed image — robust on interiors. Drives `CameraManager.setProcessedFeed`.
    /// Log-input prints / Show LUTs / Fuji sims (and plain LOG) stay on Apple Log → false.
    var usesProcessedFeed: Bool {
        guard isEnabled else { return false }
        switch activeGrade {
        case .lookLUT(let item), .userLUT(let item):
            return LUTInputClassifier.appleLogConformLUTName(forFilename: item.id) == "AppleLog_to_Rec709"
        default:
            return false
        }
    }

    /// Whether the processed feed should be Display P3 (a DCI-P3 look is active) rather than
    /// sRGB. Drives `CameraManager.setProcessedFeed(_:wide:)` so the feed gamut matches the look.
    var processedFeedIsP3: Bool {
        usesProcessedFeed && (capturedGradeLUTID ?? "").hasPrefix("DCI-P3 ")
    }

    /// Label shown on the bottom-drawer chip.
    var chipLabel: String {
        guard isEnabled else { return "LUT" }
        switch activeGrade {
        case .none:    return "LOG"
        case .rec709:  return "709"
        // Clean, gamut-agnostic name ("Fuji 3513DI — Warm"); the gamut has its own chip.
        case .userLUT(let item), .lookLUT(let item):
            if item.id == LutCatalog.defaultLookID { return "Rec.709" }
            return LutCatalog.displayLabel(forID: item.id)
        }
    }

    func enable(grade: LUTGrade) {
        // If the picked look declares an explicit output-gamut prefix (a `Rec709 …` /
        // `DCI-P3 …` print or Show LUT), adopt it so the toggle reflects the selection
        // and a later flip swaps to the sibling variant.
        if case .lookLUT(let item) = grade,
           let declared = FilmOutputSpace.declared(inGradeID: item.id) {
            outputSpace = declared
        }
        activeGrade      = grade
        isEnabled        = true
        _activeGradeSnap = grade
        _isEnabledSnap   = true
    }

    /// The `gradeLUTID` to stamp on a Capture so its gallery thumbnail / share /
    /// PDF re-applies the user's currently-selected look non-destructively.
    ///
    /// Returns a `LUTItem.id` (the `.cube` filename) that `GradeRenderer` can
    /// resolve via `LUTLibrary.all()`. Returns `nil` — i.e. "no baked grade,
    /// keep the clean Log thumbnail" — when the pipeline is off, set to None, or
    /// set to plain Rec.709 (a display-gamma transform with no .cube file and no
    /// creative character, so we don't treat it as a stored grade).
    ///
    /// Note: this is the single-LUT approximation of the live multi-step
    /// pipeline (the preview also runs AppleLog→CameraLog before the grade).
    /// For thumbnail/preview fidelity the film-print or user LUT is the
    /// dominant, visually-defining stage, which is what we persist.
    /// Reads the SNAPSHOT mirrors (`_…Snap`), not the @MainActor @Published
    /// props, so it returns the correct id when read off the main actor during
    /// capture (the render path uses the same snapshots). Reading the @Published
    /// values off-main saw the default disabled state → nil → "Grade — None" on
    /// captures that were clearly graded. nonisolated to match the capture path.
    nonisolated var capturedGradeLUTID: String? {
        guard _isEnabledSnap else { return nil }
        switch _activeGradeSnap {
        case .none, .rec709:
            return nil
        case .userLUT(let item):
            return item.id
        case .lookLUT(let item):
            // Stamp the output-gamut variant so the gallery/report re-grade and the
            // baked HEIC's colour-space tag (GradeRenderer keys off the prefix) match
            // the live monitor.
            return _outputSpaceSnap.resolvedVariant(ofGradeID: item.id)
        }
    }

    /// Loads a bundled transform LUT by name (e.g. "AppleLog_to_LogC3").
    /// Exposed so the non-destructive still path (GradeRenderer) can run the
    /// SAME log transform the live preview applies before a grade. Returns nil
    /// if the LUT isn't bundled.
    nonisolated static func transformLUT(named name: String) -> CubeLUT? {
        let base = name.hasSuffix(".cube") ? String(name.dropLast(5)) : name
        let url = Bundle.main.url(forResource: base, withExtension: "cube", subdirectory: "TransformLUTs")
            ?? Bundle.main.url(forResource: base, withExtension: "cube")
        guard let url else { return nil }
        return LUTLoader.parseCube(at: url)
    }

    func setSensorAppleLog(_ isLog: Bool) {
        sensorIsAppleLog      = isLog
        _sensorIsAppleLogSnap = isLog
    }

    func disablePipeline() {
        isEnabled   = false
        activeGrade = .none
        _isEnabledSnap   = false
        _activeGradeSnap = .none
    }

    // MARK: Process — nonisolated, runs on videoDataQueue

    /// Full pipeline. Safe to call from any queue — reads only snapshots and cached value types.
    /// Minimum device is iPhone 15 Pro / iOS 18, so Apple Log is always active.
    nonisolated func process(_ image: CIImage) -> CIImage {
        process(image, applyGrade: true)
    }

    /// Full pipeline, with the option to STOP before the final film/user LUT.
    /// `applyGrade: false` returns the LOG layer (Apple Log → camera log / LogC3,
    /// i.e. what sits *under* the film LUT); `true` returns the fully graded look.
    ///
    /// This is the single source of truth the capture path uses to save BOTH
    /// layers from one shutter: the graded HEIC (applyGrade:true) and the log HEIC
    /// (applyGrade:false), so the gallery/report can toggle the film LUT on/off
    /// without re-developing or RAW. Same math as the live viewfinder, so the
    /// saved frames match what was on screen.
    nonisolated func process(_ image: CIImage, applyGrade: Bool) -> CIImage {
        guard _isEnabledSnap else { return image }

        var result  = image
        let profile = _targetProfileSnap
        let isLog   = _sensorIsAppleLogSnap

        // Scene conditioning: white-balance neutralize and/or exposure-anchor the feed so
        // the LUT receives the reference input it was authored for (mid-gray 0.18, neutral
        // white). Estimate from the live feed (throttled, ONE sample pass for both), then
        // render the whole look through the SHARED `LutGradePipeline` so the live monitor
        // matches the baked capture exactly. Identity conditioning → fast cube path below.
        if isLog, _wbNeutralizeSnap || _exposureAnchorSnap {
            _wbFrameTick += 1
            if _wbFrameTick % 12 == 0 { updateSceneEstimate(from: image) }
            let cond = liveConditioning()
            if applyGrade, !cond.isIdentity, let item = gradeLUTItem() {
                return LutGradePipeline.graded(result, sourceLog: .appleLog, lut: item, conditioning: cond)
            }
        }

        switch _activeGradeSnap {

        case .none:
            // LOG-only preview: AppleLog → native camera log (for visual reference).
            // Shows what the scene looks like in the selected camera's log space.
            if isLog, let lut = resolveAppleLogToCamera(profile: profile) {
                result = LUTLoader.apply(lut, to: result)
            }

        case .rec709:
            // Plain Rec.709 display — Apple Log → scene linear → Rec.709 gamma.
            // No film character, no camera-specific transform. Clean reference display.
            if isLog, let lut = resolveAppleLogToRec709() {
                result = LUTLoader.apply(lut, to: result)
            }

        case .userLUT(_):
            // User LUT: apply the camera log transform first (if Apple Log active),
            // then the user's LUT. User LUTs are assumed to expect the selected
            // camera's native log signal.
            if isLog, let lut = resolveAppleLogToCamera(profile: profile) {
                result = LUTLoader.apply(lut, to: result)
            }
            // The user LUT is the toggleable grade — skip it for the log layer.
            if applyGrade, let lut = resolveUserLUT() {
                result = LUTLoader.apply(lut, to: result)
            }

        case .lookLUT(let rawItem):
            // Look LUT (Demystify FPE / Fuji Eterna sim …): conform Apple Log → the
            // log the LUT expects, then apply. We pick the bundled transform that
            // matches the LUT's classified input. F-Log2 now has a dedicated
            // AppleLog_to_FLog2 cube (matches the analytic still-path encode), so
            // the live preview is exact for Fuji film-sim LUTs too.
            //
            // Remap to the active output-gamut variant (Rec.709 ↔ DCI-P3) so the live
            // preview matches the toggle and the baked capture (capturedGradeLUTID).
            let item = _outputSpaceSnap.resolvedItem(ofGradeID: rawItem.id) ?? rawItem
            if isLog {
                // Same LUTInputClassifier → conform-LUT mapping the still path
                // (GradeRenderer) uses, via the shared `appleLogConformLUTName`,
                // so live preview and saved/gallery/PDF render identically.
                let transformName = LUTInputClassifier.appleLogConformLUTName(forFilename: item.id)
                // CACHED — previously this re-parsed the .cube every frame, which is
                // what made the Fuji film-sim preview lag (and drop/stale frames).
                let lut = resolveLookConform(named: transformName)
                    ?? resolveAppleLogToLogC3()
                if let lut { result = LUTLoader.apply(lut, to: result) }
            }
            if applyGrade, let lut = resolveLookLUT(item: item) {
                result = LUTLoader.apply(lut, to: result)
            }
        }

        return result
    }

    // MARK: Cache invalidation

    private func invalidateTransformCache() {
        _transformLUT = nil; _transformKey = ""
    }

    private func invalidateGradeCache() {
        _gradeLUT = nil; _gradeKey = ""
    }

    // MARK: LUT resolution helpers

    /// The active live scene conditioning (smoothed estimates, gated by their toggles).
    /// WB only when `wbNeutralize`, exposure only when `exposureAnchor` — so one can run
    /// without the other.
    nonisolated private func liveConditioning() -> SceneConditioning {
        SceneConditioning(exposureGain: _exposureAnchorSnap ? _exposureLiveGain : 1,
                          wb: _wbNeutralizeSnap ? _wbLiveGains : .identity)
    }

    /// Estimate the scene conditioning from a downscaled sample of the Apple Log frame:
    /// render to a small RGBAf bitmap (raw code values), decode each to scene-linear, then
    /// derive BOTH the white-patch WB gains (`WhiteBalanceNeutralizer`) and the exposure
    /// anchor gain (`SceneConditioner`) from the SAME samples, and smooth toward each (no
    /// per-frame flicker). Publishes to `liveWBGains` / `liveExposureGain` for the UI. Runs
    /// throttled, on the video-data queue.
    nonisolated private func updateSceneEstimate(from image: CIImage) {
        let w = 40, h = 22
        let e = image.extent
        guard e.width > 1, e.height > 1 else { return }
        let scaled = image.transformed(by: CGAffineTransform(scaleX: CGFloat(w) / e.width,
                                                             y: CGFloat(h) / e.height))
        var px = [Float](repeating: 0, count: w * h * 4)
        Self.wbSampleContext.render(scaled, toBitmap: &px, rowBytes: w * 4 * MemoryLayout<Float>.size,
                                    bounds: CGRect(x: e.minX, y: e.minY, width: CGFloat(w), height: CGFloat(h)),
                                    format: .RGBAf, colorSpace: nil)
        var samples: [SIMD3<Float>] = []
        samples.reserveCapacity(w * h)
        for i in stride(from: 0, to: px.count, by: 4) {
            samples.append(SIMD3(AppleLogTransfer.decode(px[i]),
                                 AppleLogTransfer.decode(px[i + 1]),
                                 AppleLogTransfer.decode(px[i + 2])))
        }

        if _wbNeutralizeSnap {
            let target = WhiteBalanceNeutralizer.estimate(linearSamples: samples)
            _wbLiveGains = WhiteBalanceNeutralizer.smoothed(_wbLiveGains, toward: target)
        }
        if _exposureAnchorSnap {
            let target = SceneConditioner.estimateExposureGain(linearSamples: samples)
            _exposureLiveGain = SceneConditioner.smoothedGain(_exposureLiveGain, toward: target)
        }
        let wbSnap = _wbLiveGains, expSnap = _exposureLiveGain
        Task { @MainActor in
            self.liveWBGains = wbSnap
            self.liveExposureGain = expSnap
        }
    }

    /// The `LUTItem` for the active grade, for the shared `LutGradePipeline` (WB path).
    /// `nil` for non-LUT grades (none / plain Rec.709), which the WB path skips.
    nonisolated private func gradeLUTItem() -> LUTItem? {
        switch _activeGradeSnap {
        case .none, .rec709:           return nil
        case .userLUT(let item):       return item
        case .lookLUT(let item):       return _outputSpaceSnap.resolvedItem(ofGradeID: item.id) ?? item
        }
    }

    nonisolated private func resolveAppleLogToCamera(profile: CameraColorProfile) -> CubeLUT? {
        guard let name = profile.logCurve.appleLogTransformLUTName else { return nil }
        let key = name
        if _transformKey == key, let c = _transformLUT { return c }
        guard let url = bundleURL(name, in: "TransformLUTs"),
              let lut = LUTLoader.parseCube(at: url) else { return nil }
        _transformLUT = lut; _transformKey = key
        return lut
    }

    /// Always returns the AppleLog → LogC3 transform, regardless of camera selection.
    /// Used by the film emulation path — all print emulation LUTs expect LogC3 input.
    nonisolated private func resolveAppleLogToLogC3() -> CubeLUT? {
        let key = "AppleLog_to_LogC3"
        if _transformKey == key, let c = _transformLUT { return c }
        guard let url = bundleURL("AppleLog_to_LogC3", in: "TransformLUTs"),
              let lut = LUTLoader.parseCube(at: url) else { return nil }
        _transformLUT = lut; _transformKey = key
        return lut
    }

    /// AppleLog → Rec.709 display gamma. No film emulation character.
    nonisolated private func resolveAppleLogToRec709() -> CubeLUT? {
        let key = "AppleLog_to_Rec709"
        if _transformKey == key, let c = _transformLUT { return c }
        guard let url = bundleURL("AppleLog_to_Rec709", in: "TransformLUTs"),
              let lut = LUTLoader.parseCube(at: url) else { return nil }
        _transformLUT = lut; _transformKey = key
        return lut
    }

    nonisolated private func resolveUserLUT() -> CubeLUT? {
        guard case .userLUT(let item) = _activeGradeSnap else { return nil }
        let key = item.id
        if _gradeKey == key, let c = _gradeLUT { return c }
        guard let lut = LUTLoader.parseCube(at: item.url) else { return nil }
        _gradeLUT = lut; _gradeKey = key
        return lut
    }

    /// AppleLog → look-LUT-input conform (F-Log2 / S-Log3 / …) for the `.lookLUT`
    /// path, cached in the shared transform slot. The key check reloads correctly
    /// when switching between looks that need different input logs.
    nonisolated private func resolveLookConform(named name: String) -> CubeLUT? {
        if _transformKey == name, let c = _transformLUT { return c }
        guard let lut = ColorPipelineEngine.transformLUT(named: name) else { return nil }
        _transformLUT = lut; _transformKey = name
        return lut
    }

    /// The look LUT itself (Demystify FPE / Fuji film-sim cube), cached in the grade
    /// slot. Preserves the original resolution order (bundle-name lookup, then the
    /// item URL) but parses ONCE per look instead of every frame.
    nonisolated private func resolveLookLUT(item: LUTItem) -> CubeLUT? {
        let key = item.id
        if _gradeKey == key, let c = _gradeLUT { return c }
        guard let lut = ColorPipelineEngine.transformLUT(named: item.id)
            ?? LUTLoader.parseCube(at: item.url) else { return nil }
        _gradeLUT = lut; _gradeKey = key
        return lut
    }

    nonisolated private func bundleURL(_ filename: String, in subdir: String) -> URL? {
        let base = filename.hasSuffix(".cube") ? String(filename.dropLast(5)) : filename
        // Try the subdirectory path first (folder-reference Xcode build),
        // then fall back to the bundle root (synchronized-group build where
        // Xcode copies all files flat).
        return Bundle.main.url(forResource: base, withExtension: "cube", subdirectory: subdir)
            ?? Bundle.main.url(forResource: base, withExtension: "cube")
    }
}
