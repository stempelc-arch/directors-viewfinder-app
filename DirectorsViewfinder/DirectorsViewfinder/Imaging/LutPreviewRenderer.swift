//
//  LutPreviewRenderer.swift
//  DirectorsViewfinder
//
//  Renders the bundled standardized test frame with any LUT applied, for the Luts
//  tab's preview pane. The frame ships as `LutTestFrame_LogC3.png` — a photographic
//  reference still ("Morning Routine" by Gumilang Aryo Sahadewo, CC BY 2.0; see
//  ATTRIBUTIONS.md) chosen for its skin tones, warm key, smoke highlights and deep
//  shadows. It's stored in NATIVE LogC3 / ARRI Wide Gamut 3 (16-bit): the source sRGB
//  was decoded to linear, rotated Rec.709 → AWG3, and LogC3-encoded, so the shared
//  conform (LogC3 → scene-linear → AWG3→target → OETF) round-trips it exactly.
//
//  Each LUT is authored for a specific log input. Most of the library (print stocks,
//  creative looks) is LogC3 — so it's applied DIRECTLY to the LogC3 frame, pristine.
//  LUTs that want a different log (Fuji sims → F-Log2, …) are conformed the way the
//  live pipeline conforms: decode LogC3 → scene-linear, then re-encode to the target
//  log via the analytic OETFs — NOT through the `AppleLog_to_X` cubes, which compress
//  the signal (lifted blacks) and washed out every print/look in the preview.
//
//  Colour management is disabled on the CIContext (`.workingColorSpace: NSNull()`)
//  and the frame is loaded with no colour space, so the `CIColorCube` lookups index
//  on raw code values. Mirrors `CaptureRenderer.renderUIImage`.
//

import CoreImage
import UIKit

enum LutPreviewRenderer {

    static let testFrameResource = "LutTestFrame_LogC3"

    /// Colour-management OFF — mirrors `CaptureRenderer.ciContext`, so cube lookups
    /// see raw code values (no implicit conversion).
    private static let context = CIContext(options: [
        .cacheIntermediates: false,
        .workingColorSpace: NSNull()
    ])
    /// The display colour space a LUT encodes its output into. Shared with the capture
    /// bake / gallery / report via `GradeRenderer` so every stage tags identically.
    static func outputColorSpace(for item: LUTItem?) -> CGColorSpace? {
        GradeRenderer.outputColorSpace(forGradeID: item?.id)
    }

    /// The clean LogC3 test frame, loaded with colour management OFF so its pixels
    /// stay raw LogC3 code values. `nil` if the asset is missing.
    static let baseImage: CIImage? = {
        guard let url = Bundle.main.url(forResource: testFrameResource, withExtension: "png")
            ?? Bundle.main.url(forResource: testFrameResource, withExtension: "png", subdirectory: "Resources")
        else { return nil }
        return CIImage(contentsOf: url, options: [.colorSpace: NSNull()])
    }()

    private static var cache: [String: UIImage] = [:]
    private static let cacheLock = NSLock()

    /// The test frame graded with `item` (nil → clean LogC3 baseline), as a UIImage.
    /// Cached by LUT id. Safe to call off the main thread.
    static func preview(for item: LUTItem?) -> UIImage? {
        let key = item?.id ?? "__clean__"
        cacheLock.lock()
        let hit = cache[key]
        cacheLock.unlock()
        if let hit { return hit }

        guard let graded = gradedCIImage(for: item),
              let space = outputColorSpace(for: item),
              let cg = context.createCGImage(graded, from: graded.extent,
                                             format: .RGBA8, colorSpace: space)
        else { return nil }
        let img = UIImage(cgImage: cg, scale: 1, orientation: .up)

        cacheLock.lock()
        cache[key] = img
        cacheLock.unlock()
        return img
    }

    /// The test frame graded with `item` (nil → clean base), as a CIImage. Runs the
    /// native LogC3 frame through the SHARED grade engine (`LutGradePipeline`) — the
    /// exact same conform-then-apply the still capture / gallery / report use, only
    /// with a LogC3 source instead of Apple Log. So the preview tile and a real capture
    /// match for the same LUT, by construction. Exposed for tests.
    static func gradedCIImage(for item: LUTItem?) -> CIImage? {
        guard let base = baseImage else { return nil }
        guard let item else { return base }
        return LutGradePipeline.graded(base, sourceLog: .logC3, lut: item)
    }

    /// True for a bundled conform cube (`AppleLog_to_X`, `X_to_Y`) — its input is
    /// Apple Log, not LogC3, so the preview conforms LogC3 → Apple Log before applying.
    static func isTransform(_ id: String) -> Bool {
        id.lowercased().contains("_to_")
    }
}
