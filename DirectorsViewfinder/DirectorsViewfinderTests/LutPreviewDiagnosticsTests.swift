//
//  LutPreviewDiagnosticsTests.swift
//  DirectorsViewfinderTests
//
//  Two things the Luts-tab preview must get right, each covered below:
//
//  1. COLOUR MANAGEMENT — a plain `CIColorCube` (LUTLoader) indexes the cube with the
//     raw input code values. The preview's CIContext must DISABLE colour management
//     (`.workingColorSpace: NSNull()`) and load the frame with no colour space, else
//     Core Image silently re-maps the Apple-Log code values before the cube lookup and
//     the grade lands wrong (washed / shifted). Mirrors `CaptureRenderer`.
//
//  2. PER-LUT INPUT CONFORM — every LUT is authored for a specific log input (print
//     stocks → LogC3, Fuji sims → F-Log2, …). Like the live viewfinder / gallery, the
//     preview conforms Apple Log → the log space each LUT expects (via the shared
//     `LUTInputClassifier` + `AppleLog_to_X` conform cubes) BEFORE applying the LUT.
//     Transform cubes (`AppleLog_to_X`) already take Apple Log in → applied directly.
//

import Testing
import CoreImage
import UIKit
@testable import DirectorsViewfinder

@MainActor
@Suite("Luts preview – colour pipeline diagnostics")
struct LutPreviewDiagnosticsTests {

    /// The BUGGY configuration — a default working colour space.
    private static let ctxManaged = CIContext(options: [.cacheIntermediates: false])
    /// The CANONICAL configuration — matches `CaptureRenderer.ciContext`.
    private static let ctxRaw = CIContext(options: [
        .cacheIntermediates: false, .workingColorSpace: NSNull()
    ])

    private let sampleRect = CGRect(x: 200, y: 200, width: 24, height: 24)

    private func bytes(_ image: CIImage, _ ctx: CIContext, _ rect: CGRect) -> [UInt8] {
        let w = Int(rect.width), h = Int(rect.height)
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        ctx.render(image, toBitmap: &buf, rowBytes: w * 4, bounds: rect,
                   format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        return buf
    }

    private func maxDiff(_ a: [UInt8], _ b: [UInt8]) -> Int {
        zip(a, b).map { abs(Int($0) - Int($1)) }.max() ?? 0
    }

    private func meanRGB(_ image: CIImage, _ ctx: CIContext) -> (Double, Double, Double) {
        // Whole-frame average — orientation-independent, survives a UIImage Y-flip.
        let px = bytes(image, ctx, image.extent)
        var r = 0.0, g = 0.0, b = 0.0; let n = px.count / 4
        for i in stride(from: 0, to: px.count, by: 4) {
            r += Double(px[i]); g += Double(px[i+1]); b += Double(px[i+2])
        }
        return (r / Double(n), g / Double(n), b / Double(n))
    }

    private func meanDelta(_ x: (Double, Double, Double), _ y: (Double, Double, Double)) -> Double {
        max(abs(x.0 - y.0), abs(x.1 - y.1), abs(x.2 - y.2))
    }

    // MARK: catalog pickers

    private func firstLUT(in category: String) throws -> LUTItem {
        try #require(LutCatalog.sections.first { $0.category == category }?.luts.first,
                     "a \(category) LUT must exist")
    }

    // MARK: - 1. Colour management (the cause)

    @Test("CAUSE: a managed working space changes the LUT cube result")
    func managedWorkingSpaceCorruptsLookup() throws {
        let graded = try #require(LutPreviewRenderer.gradedCIImage(for: firstLUT(in: LutCatalog.categoryStocks)))
        let managed = bytes(graded, Self.ctxManaged, sampleRect)
        let raw     = bytes(graded, Self.ctxRaw, sampleRect)
        // Same CIImage, two contexts: any meaningful difference proves the working
        // space silently colour-manages the raw code values — the preview bug.
        #expect(maxDiff(managed, raw) > 4)
    }

    @Test("REGRESSION: preview bakes the canonical NSNull-working-space render")
    func previewMatchesCanonical() throws {
        let item = try firstLUT(in: LutCatalog.categoryStocks)
        let expected = meanRGB(try #require(LutPreviewRenderer.gradedCIImage(for: item)), Self.ctxRaw)

        let previewUI = try #require(LutPreviewRenderer.preview(for: item))
        let previewCI = try #require(CIImage(image: previewUI, options: [.colorSpace: NSNull()]))
        #expect(meanDelta(expected, meanRGB(previewCI, Self.ctxRaw)) <= 2)
    }

    @Test("Each LUT's output is tagged with the colour space it actually encodes")
    func outputColorSpacePerLUT() {
        // DCI-P3 film prints encode DCI-P3 (gamma 2.6); everything else encodes Rec.709.
        if let dci = LutCatalog.allLUTs.first(where: { $0.id.lowercased().hasPrefix("dci-p3") }) {
            #expect((LutPreviewRenderer.outputColorSpace(for: dci)?.name as String?)
                    == (CGColorSpace.dcip3 as String))
        }
        if let rec = LutCatalog.allLUTs.first(where: { $0.id.lowercased().hasPrefix("rec709") }) {
            #expect((LutPreviewRenderer.outputColorSpace(for: rec)?.name as String?)
                    == (CGColorSpace.itur_709 as String))
        }
        // Clean baseline / non-P3 looks tag Rec.709.
        #expect((LutPreviewRenderer.outputColorSpace(for: nil)?.name as String?)
                == (CGColorSpace.itur_709 as String))
    }

    @Test("A LUT visibly changes the frame vs the clean baseline")
    func lutActuallyApplies() throws {
        let cleanUI  = try #require(LutPreviewRenderer.preview(for: nil))
        let gradedUI = try #require(LutPreviewRenderer.preview(for: firstLUT(in: LutCatalog.categoryStocks)))
        let clean  = try #require(CIImage(image: cleanUI,  options: [.colorSpace: NSNull()]))
        let graded = try #require(CIImage(image: gradedUI, options: [.colorSpace: NSNull()]))
        #expect(meanDelta(meanRGB(clean, Self.ctxRaw), meanRGB(graded, Self.ctxRaw)) > 3)
    }
}

@Suite("PipelineCheckEngine – in-app parity diagnostic")
struct PipelineCheckEngineTests {

    @Test("Every catalog LUT reports a capture-vs-preview match")
    func everyLUTMatches() {
        let results = PipelineCheckEngine.results()
        #expect(!results.isEmpty)
        for r in results {
            #expect(r.matches, "\(r.name): Δmax \(r.maxDelta) (input \(r.inputSpace))")
            #expect(r.previewImage != nil && r.captureImage != nil, "\(r.name): missing render")
        }
    }

    @Test("Summary reports all-match")
    func summaryAllMatch() {
        let (worst, allMatch) = PipelineCheckEngine.summary()
        #expect(allMatch)
        #expect(worst != nil)
    }
}

@MainActor
@Suite("Luts preview – per-LUT input conform")
struct LutPreviewConformTests {

    private static let ctx = CIContext(options: [
        .cacheIntermediates: false, .workingColorSpace: NSNull()
    ])
    private let rect = CGRect(x: 150, y: 120, width: 16, height: 16)

    private func px(_ image: CIImage) -> [UInt8] {
        let w = Int(rect.width), h = Int(rect.height)
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        Self.ctx.render(image, toBitmap: &buf, rowBytes: w * 4, bounds: rect,
                        format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        return buf
    }
    private func maxDiff(_ a: [UInt8], _ b: [UInt8]) -> Int {
        zip(a, b).map { abs(Int($0) - Int($1)) }.max() ?? 0
    }
    /// Mean absolute byte difference over the WHOLE frame (robust to local patches
    /// where two encodings happen to coincide).
    private func meanAbsDiffFull(_ a: CIImage, _ b: CIImage) -> Double {
        let e = a.extent
        let w = Int(e.width), h = Int(e.height)
        var pa = [UInt8](repeating: 0, count: w * h * 4)
        var pb = pa
        Self.ctx.render(a, toBitmap: &pa, rowBytes: w * 4, bounds: e, format: .RGBA8,
                        colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        Self.ctx.render(b, toBitmap: &pb, rowBytes: w * 4, bounds: e, format: .RGBA8,
                        colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        return Double(zip(pa, pb).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }) / Double(pa.count)
    }
    /// Apply `item` directly to the native LogC3 base — no conform.
    private func directApply(_ item: LUTItem) throws -> CIImage {
        LUTLibrary.apply(item, to: try #require(LutPreviewRenderer.baseImage))
    }
    /// Apply `item` to the base conformed from the native-LogC3 frame → `space`, via the
    /// REAL shared conform (LogC3 → scene-linear → gamut-rotate → target OETF). Using the
    /// actual function keeps these in sync as the conform evolves (gamut rotation).
    private func conformApply(_ item: LUTItem, _ space: LogInputSpace) throws -> CIImage {
        let conformed = LutGradePipeline.conform(try #require(LutPreviewRenderer.baseImage),
                                                 from: .logC3, to: space)
        return LUTLibrary.apply(item, to: conformed)
    }
    private func lut(in category: String) -> LUTItem? {
        LutCatalog.sections.first { $0.category == category }?.luts.first
    }

    @Test("A Fuji-sim Look's preview matches the analytic LogC3 → Rec.709 conform")
    func fujiConformsViaRec709() throws {
        guard let fuji = lut(in: LutCatalog.categorySims) else { return } // skip if none bundled
        // Film Looks are display-referred (Rec.709 input): the preview decodes the LogC3
        // test frame → scene-linear → re-encodes Rec.709 before applying the Look.
        let actual    = px(try #require(LutPreviewRenderer.gradedCIImage(for: fuji)))
        let viaRec709 = px(try conformApply(fuji, .rec709))
        #expect(maxDiff(actual, viaRec709) <= 2)
    }

    @Test("A film-stock Look is conformed LogC3 → Rec.709 (its input), not applied raw")
    func printConformsToRec709() throws {
        let print = try #require(lut(in: LutCatalog.categoryStocks))
        // The whole library is now display-referred "Look" cubes (Rec.709 input).
        #expect(LUTInputClassifier.inputSpace(forFilename: print.id) == .rec709)
        let gradedCI = try #require(LutPreviewRenderer.gradedCIImage(for: print))
        let viaRec709 = px(try conformApply(print, .rec709))
        #expect(maxDiff(px(gradedCI), viaRec709) <= 2)                  // conformed to Rec.709…
        #expect(meanAbsDiffFull(gradedCI, try directApply(print)) > 4)  // …not applied raw.
    }

    @Test("REGRESSION: a film print strongly transforms the flat LogC3 base")
    func printStronglyTransformsBase() throws {
        // Guards the original bug: the washed Apple-Log round-trip made prints barely
        // change the frame. A real print → Rec.709 is a large, full-frame change.
        let base = try #require(LutPreviewRenderer.baseImage)
        let print = try #require(lut(in: LutCatalog.categoryStocks))
        let graded = try #require(LutPreviewRenderer.gradedCIImage(for: print))
        // A real print → Rec.709 moves the frame substantially; the washed round-trip
        // bug left it near-identical (mean diff ≈ noise).
        #expect(meanAbsDiffFull(graded, base) > 4)
    }

    @Test("A creative look is conformed LogC3 → Rec.709 (its authored input), not applied raw")
    func creativeConformsToRec709() throws {
        guard let look = lut(in: LutCatalog.categoryCreative) else { return }
        let gradedCI = try #require(LutPreviewRenderer.gradedCIImage(for: look))
        let viaRec709 = px(try conformApply(look, .rec709))
        #expect(maxDiff(px(gradedCI), viaRec709) <= 2)              // conformed to Rec.709…
        #expect(meanAbsDiffFull(gradedCI, try directApply(look)) > 4)  // …not applied to raw LogC3.
    }

    @Test("PARITY PROOF: the capture grade path == the Luts preview, on identical input, for EVERY catalog LUT")
    func captureMatchesPreviewEndToEnd() throws {
        // The objective proof that "the viewfinder/capture matches the library preview":
        // take the SAME scene, encode it the two ways the two paths receive it — native
        // LogC3 (the preview test frame) and a clean Apple-Log still (a real capture) —
        // run each through its REAL entry point, and require pixel parity. Both call the
        // shared `LutGradePipeline`, so this holds by construction; the test guards it.
        let base = try #require(LutPreviewRenderer.baseImage)                 // native LogC3 (AWG3)
        // A real iPhone capture is Rec.2020, and the conform rotates Rec.2020 → the LUT's
        // gamut. So synthesize the Apple-Log frame by rotating the AWG3 chart → Rec.2020
        // first; the capture path rotates it back, recovering the chart → parity holds.
        var sceneLinear = LogC3Transfer.decodeToLinear(base)
        if let m = CameraGamut.matrix(fromGamut: "ARRI Wide Gamut 3", toGamut: "Rec.2020") {
            sceneLinear = CameraGamut.apply(m, to: sceneLinear)
        }
        let appleLog = AppleLogTransfer.encodeToAppleLog(sceneLinear)
        for item in LutCatalog.allLUTs {
            let preview = try #require(LutPreviewRenderer.gradedCIImage(for: item),
                                       "\(item.displayName): no preview")
            let capture = GradeRenderer.apply(gradeLUTID: item.id, to: appleLog)  // real capture path
            // Identical transform on identical input → identical output (±round-trip noise).
            #expect(meanAbsDiffFull(preview, capture) <= 2,
                    "\(item.displayName): capture vs preview mean Δ too high")
            // And the grade actually did something (guards a silently-unresolved id).
            #expect(meanAbsDiffFull(capture, appleLog) > 1, "\(item.displayName): capture was a no-op")
        }
    }

    @Test("A transform cube is conformed LogC3 → Apple Log before applying")
    func transformConformsToAppleLog() throws {
        // Transforms aren't surfaced in the catalog, but a user could import a `_to_`
        // cube — it expects Apple Log, so the preview conforms LogC3 → Apple Log first.
        let url = try #require(
            Bundle.main.url(forResource: "AppleLog_to_LogC3", withExtension: "cube", subdirectory: "TransformLUTs")
            ?? Bundle.main.url(forResource: "AppleLog_to_LogC3", withExtension: "cube"),
            "AppleLog_to_LogC3.cube must be bundled")
        let xform = LUTItem(id: url.lastPathComponent, displayName: "AppleLog → LogC3",
                            url: url, isUserImported: false)
        #expect(LutPreviewRenderer.isTransform(xform.id))
        let actual = px(try #require(LutPreviewRenderer.gradedCIImage(for: xform)))
        let viaAppleLog = px(try conformApply(xform, .appleLog))
        #expect(maxDiff(actual, viaAppleLog) <= 2)
    }
}
