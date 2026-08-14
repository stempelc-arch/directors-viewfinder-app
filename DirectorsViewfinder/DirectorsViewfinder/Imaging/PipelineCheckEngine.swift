//
//  PipelineCheckEngine.swift
//  DirectorsViewfinder
//
//  The OBJECTIVE pipeline-parity check that backs the in-app "Pipeline Check" screen.
//  It feeds ONE standardized input — the LogC3 Lut test frame, re-encoded to Apple Log
//  the way a real capture stores it — through BOTH the still CAPTURE grade path
//  (`GradeRenderer`) and the Luts library PREVIEW (`LutPreviewRenderer`), then measures
//  the per-pixel RGB difference. Same input → if the two paths agree, the number is ~0;
//  any drift shows up as a measurable Δ. This is the "prove it, don't eyeball it" tool:
//  on a real scene the capture can't look like the test chart, but on identical input
//  the two paths MUST match (they share `LutGradePipeline`).
//

import CoreImage
import UIKit

enum PipelineCheckEngine {

    /// One LUT's parity result: the input log it conforms to, the measured preview-vs-
    /// capture delta, and both rendered thumbnails for side-by-side inspection.
    struct Result: Identifiable {
        let id: String
        let name: String
        let inputSpace: String     // "Cineon" / "LogC3" / "F-Log2" / "Rec.709" …
        let meanDelta: Double      // mean |ΔRGB|, 0…255, preview vs capture
        let maxDelta: Int          // worst single-channel |Δ|
        let previewImage: UIImage?
        let captureImage: UIImage?
        /// Treat ≤ 3/255 as a match (round-trip / cube-interp noise floor).
        var matches: Bool { maxDelta <= 3 }
    }

    /// The clean Apple-Log version of the LogC3 test frame — i.e. what a real capture of
    /// the test chart would store before grading. The chart is native LogC3/AWG3; a real
    /// iPhone capture is Rec.2020, so we rotate AWG3 → Rec.2020 before Apple-Log encoding.
    /// The capture path then rotates Rec.2020 → AWG3 back, recovering the chart — so the
    /// gamut-rotating conform round-trips and capture == preview holds. Built once.
    static let appleLogTestFrame: CIImage? = {
        guard let base = LutPreviewRenderer.baseImage else { return nil }
        var linear = LogC3Transfer.decodeToLinear(base)                 // AWG3 scene-linear
        if let m = CameraGamut.matrix(fromGamut: "ARRI Wide Gamut 3", toGamut: "Rec.2020") {
            linear = CameraGamut.apply(m, to: linear)                   // → Rec.2020 (iPhone primaries)
        }
        return AppleLogTransfer.encodeToAppleLog(linear)
    }()

    /// Colour management OFF so both renders index raw code values identically — same as
    /// `GradeRenderer` / `LutPreviewRenderer`, so the delta is apples-to-apples.
    private static let ctx = CIContext(options: [
        .cacheIntermediates: false, .workingColorSpace: NSNull()
    ])

    /// Parity result for every catalog LUT.
    static func results() -> [Result] { LutCatalog.allLUTs.map(result(for:)) }

    /// The worst (largest-Δ) LUT, for a one-line summary.
    static func summary() -> (worst: Result?, allMatch: Bool) {
        let all = results()
        let worst = all.max { $0.maxDelta < $1.maxDelta }
        return (worst, all.allSatisfy(\.matches))
    }

    static func result(for item: LUTItem) -> Result {
        let preview = LutPreviewRenderer.gradedCIImage(for: item)
        let capture = appleLogTestFrame.map { GradeRenderer.apply(gradeLUTID: item.id, to: $0) }
        let (mean, mx): (Double, Int) = {
            guard let p = preview, let c = capture else { return (999, 999) }
            return delta(p, c)
        }()
        return Result(
            id: item.id, name: item.displayName,
            inputSpace: LUTInputClassifier.conformDisplayName(forFilename: item.id),
            meanDelta: mean, maxDelta: mx,
            previewImage: preview.flatMap { render($0, for: item) },
            captureImage: capture.flatMap { render($0, for: item) })
    }

    // MARK: - Pixels

    private static func delta(_ a: CIImage, _ b: CIImage) -> (Double, Int) {
        let e = a.extent
        let w = Int(e.width), h = Int(e.height)
        guard w > 0, h > 0 else { return (999, 999) }
        let space = CGColorSpace(name: CGColorSpace.sRGB)
        var pa = [UInt8](repeating: 0, count: w * h * 4); var pb = pa
        ctx.render(a, toBitmap: &pa, rowBytes: w * 4, bounds: e, format: .RGBA8, colorSpace: space)
        ctx.render(b, toBitmap: &pb, rowBytes: w * 4, bounds: e, format: .RGBA8, colorSpace: space)
        var sum = 0, mx = 0
        for i in 0..<pa.count where i % 4 != 3 {            // RGB only, skip alpha
            let d = abs(Int(pa[i]) - Int(pb[i]))
            sum += d; if d > mx { mx = d }
        }
        return (Double(sum) / Double(pa.count / 4 * 3), mx)
    }

    /// Render a graded CIImage to a display UIImage, tagged with the grade's output
    /// colour space (so the thumbnails colour-manage to screen like the gallery).
    private static func render(_ ci: CIImage, for item: LUTItem) -> UIImage? {
        guard let space = GradeRenderer.outputColorSpace(forGradeID: item.id),
              let cg = ctx.createCGImage(ci, from: ci.extent, format: .RGBA8, colorSpace: space)
        else { return nil }
        return UIImage(cgImage: cg)
    }
}
