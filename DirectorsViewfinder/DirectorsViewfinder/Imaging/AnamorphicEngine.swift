//
//  AnamorphicEngine.swift
//  DirectorsViewfinder
//
//  Pure, UI-free logic that ties an anamorphic LENS (the physical source of the
//  optical squeeze) to the cinema camera's recording modes and the achievable
//  desqueezed aspect ratios. Keeping it pure mirrors `LensSpecValidator` and
//  `CoverageResult.compute` so it can be unit-tested without a running app.
//
//  Model
//  -----
//  • An anamorphic lens of squeeze S optically compresses the horizontal axis by
//    S onto a (taller) sensor capture area. The LENS owns S — not the recording
//    format. The camera must be set to a mode built for that squeeze.
//  • The captured frame is desqueezed by S in post, so the final aspect ratio is
//    (activeWidth / activeHeight) · S.
//  • A (camera, lens) pair is shootable iff the camera has a recording format
//    whose declared `squeeze` matches the lens squeeze (within a small tolerance
//    that absorbs 1.3 vs 1.33 labeling). The format's `squeeze` field is thus the
//    "this mode supports S×" tag; the lens is the gate. No camera-library data
//    migration is needed.
//

import Foundation

enum AnamorphicEngine {

    /// Tolerance for matching a lens squeeze to a recording-format squeeze.
    /// Wide enough to treat 1.3 and 1.33 (or 1.8 / 1.79) as the same mode.
    static let squeezeTolerance = 0.05

    // MARK: - Squeeze source of truth (the lens)

    /// The optical squeeze contributed by a lens. Spherical lenses (and `nil`) → 1.0.
    static func effectiveSqueeze(lens: Lens?) -> Double {
        guard let lens, lens.isAnamorphic, lens.anamorphicSqueeze > 1.0 else { return 1.0 }
        return lens.anamorphicSqueeze
    }

    /// True when two squeeze factors describe the same anamorphic mode.
    static func squeezeMatches(_ a: Double, _ b: Double) -> Bool {
        abs(a - b) <= squeezeTolerance
    }

    /// The squeeze a whole project (a set of lenses) should constrain to. Returns
    /// the shared squeeze when every anamorphic lens in the set agrees on one (the
    /// common case — you shoot a project in a single squeeze). Returns 1.0 when
    /// there are no anamorphic lenses, or when anamorphic lenses disagree (a mixed
    /// set is left unconstrained at the project level; the viewfinder still enforces
    /// the lock per active lens at shoot time).
    static func projectSqueeze(lenses: [Lens]) -> Double {
        let squeezes = Set(lenses
            .filter { $0.isAnamorphic && $0.anamorphicSqueeze > 1.0 }
            .map { ($0.anamorphicSqueeze * 100).rounded() / 100 })
        return squeezes.count == 1 ? (squeezes.first ?? 1.0) : 1.0
    }

    // MARK: - Camera ↔ lens compatibility (the hard lock)

    /// Recording formats on `camera` that can shoot a lens of the given squeeze.
    /// Spherical (1.0) returns every non-anamorphic format.
    static func compatibleFormats(camera: CinemaCamera, squeeze: Double) -> [RecordingFormat] {
        camera.formats.filter { squeezeMatches($0.squeeze, squeeze) }
    }

    /// Whether `camera` has any recording mode for the given squeeze.
    static func cameraSupports(_ camera: CinemaCamera, squeeze: Double) -> Bool {
        !compatibleFormats(camera: camera, squeeze: squeeze).isEmpty
    }

    /// Keeps the current format if it's still compatible, otherwise picks the
    /// first compatible format (mirrors `QuickViewfinderView.resolvedFormat`).
    /// Returns `nil` only when the camera has no compatible mode at all.
    static func bestFormat(camera: CinemaCamera,
                           squeeze: Double,
                           keeping current: RecordingFormat?) -> RecordingFormat? {
        if let current, squeezeMatches(current.squeeze, squeeze) { return current }
        return compatibleFormats(camera: camera, squeeze: squeeze).first
    }

    // MARK: - Desqueezed aspect ratio

    /// Final desqueezed aspect ratio = (active width / active height) · squeeze.
    static func desqueezedRatio(format: RecordingFormat, squeeze: Double) -> Double {
        guard format.activeHeightMM > 0 else { return 0 }
        return (format.activeWidthMM / format.activeHeightMM) * squeeze
    }

    /// A synthesized `AspectRatio` for the exact native desqueeze. The id is
    /// round-trippable (`resolveAspect(id:)`) so it survives being stored in
    /// `Project.aspectRatioID` / `Capture.captureAspectRatioID`.
    static func nativeAspect(_ desqueeze: Double) -> AspectRatio {
        let r = (desqueeze * 100).rounded() / 100
        return AspectRatio(id: "ana\(r)",
                           name: String(format: "%.2f:1  (Native desqueeze)", r),
                           width: r, height: 1)
    }

    /// Resolves an aspect id back to an `AspectRatio`, including the synthesized
    /// native-desqueeze ids. Use this anywhere a persisted `aspectRatioID` is read.
    static func resolveAspect(id: String) -> AspectRatio? {
        if let found = AspectRatio.all.first(where: { $0.id == id }) { return found }
        if id.hasPrefix("ana"), let r = Double(id.dropFirst(3)) {
            return nativeAspect(r)
        }
        return nil
    }

    /// Resolves the aspect that should drive a rendered capture. The id is the
    /// canonical source, but older live-review/companion payloads can carry a
    /// stale default id while the display label has the real captured ratio
    /// (for example "2.67:1"). When those disagree, prefer the label so the
    /// visible still matches the metadata the operator saw at capture.
    static func resolveCapturedAspect(id: String, label: String) -> AspectRatio? {
        let idAspect = resolveAspect(id: id)
        guard let labelAspect = aspect(fromLabel: label) else { return idAspect }
        guard let idAspect else { return labelAspect }
        return abs(idAspect.ratio - labelAspect.ratio) > 0.03 ? labelAspect : idAspect
    }

    static func aspect(fromLabel label: String) -> AspectRatio? {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let token = trimmed.split(separator: ":").first
            ?? trimmed.split(separator: " ").first
        guard let token, let ratio = Double(token), ratio > 0 else { return nil }
        if let standard = AspectRatio.all.first(where: { abs($0.ratio - ratio) <= 0.03 }) {
            return standard
        }
        return nativeAspect(ratio)
    }

    /// The aspect ratios a DP can realistically frame for a given native
    /// desqueeze: every standard ratio no wider than the desqueeze, plus the
    /// exact native desqueeze itself. Returned widest-first, so `.first` is the
    /// native (the recommended default). You can crop tighter/taller within the
    /// captured frame, but never wider than what the lens + sensor delivers.
    static func validAspectRatios(forDesqueeze desqueeze: Double) -> [AspectRatio] {
        let tol = 0.03
        var result = AspectRatio.all.filter { $0.ratio <= desqueeze + tol }
        if !result.contains(where: { abs($0.ratio - desqueeze) <= tol }) {
            result.append(nativeAspect(desqueeze))
        }
        return result.sorted { $0.ratio > $1.ratio }
    }
}
