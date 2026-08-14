//
//  GradeRendererTests.swift
//  DirectorsViewfinderTests
//
//  Covers the non-destructive grade layer: GradeRenderer's none/missing-grade
//  passthrough and identity behaviour, plus the Capture model storing/clearing
//  the grade id. Captures are saved CLEAN and the LUT is applied on demand, so
//  the contract here is "no grade id ⇒ image is returned unchanged".
//

import Testing
import UIKit
import CoreImage
@testable import DirectorsViewfinder

private func solidImage(_ size: CGSize = CGSize(width: 32, height: 32),
                        color: UIColor = .red) -> UIImage {
    UIGraphicsImageRenderer(size: size).image { ctx in
        color.setFill(); ctx.fill(CGRect(origin: .zero, size: size))
    }
}

@Suite("GradeRenderer – grade presence")
struct GradePresenceTests {

    @Test("nil / empty / none-id all count as NO grade")
    func noGradeCases() {
        #expect(!GradeRenderer.hasGrade(nil))
        #expect(!GradeRenderer.hasGrade(""))
        #expect(!GradeRenderer.hasGrade(LUTLibrary.none.id))
    }

    @Test("A real .cube id counts as a grade")
    func realGrade() {
        #expect(GradeRenderer.hasGrade("Warm_Film.cube"))
    }

    @Test("displayName is 'None' when there's no grade")
    func displayNameNone() {
        #expect(GradeRenderer.displayName(forID: nil) == "None")
        #expect(GradeRenderer.displayName(forID: LUTLibrary.none.id) == "None")
    }
}

@MainActor
@Suite("GradeRenderer – application")
struct GradeApplicationTests {

    @Test("No grade returns the SAME image instance (true passthrough)")
    func passthroughNoGrade() {
        let img = solidImage()
        let out = GradeRenderer.apply(gradeLUTID: nil, to: img)
        #expect(out === img)   // identity — no copy, no work
    }

    @Test("An unresolvable grade id falls back to the original image")
    func unresolvableGradeFallsBack() {
        let img = solidImage()
        let out = GradeRenderer.apply(gradeLUTID: "does_not_exist.cube", to: img)
        // Can't resolve → returns the input unchanged (same instance).
        #expect(out === img)
    }

    @Test("CIImage passthrough leaves the image unchanged when no grade")
    func ciPassthrough() {
        let ci = CIImage(color: .red).cropped(to: CGRect(x: 0, y: 0, width: 10, height: 10))
        let out = GradeRenderer.apply(gradeLUTID: nil, to: ci)
        #expect(out.extent == ci.extent)
    }
}

// MARK: - Conform-by-input-space (live ↔ still parity)
//
// Regression guard for the bug where the still / gallery / PDF path hardcoded
// AppleLog→LogC3 for EVERY film emulation, so a Fuji F-Log2 sim looked right in
// the live viewfinder but wrong once captured. Both paths now derive the conform
// from the LUT's classified input space via `appleLogConformLUTName`.

@Suite("LogInputSpace – Apple Log conform mapping")
struct ConformMappingTests {

    @Test("Each log space maps to its dedicated AppleLog conform LUT")
    func mappingPerSpace() {
        #expect(LogInputSpace.logC3.appleLogConformLUTName   == "AppleLog_to_LogC3")
        #expect(LogInputSpace.fLog2.appleLogConformLUTName   == "AppleLog_to_FLog2")
        #expect(LogInputSpace.sLog3.appleLogConformLUTName   == "AppleLog_to_SLog3")
        #expect(LogInputSpace.log3G10.appleLogConformLUTName == "AppleLog_to_Log3G10")
        #expect(LogInputSpace.vLog.appleLogConformLUTName    == "AppleLog_to_VLog")
        // appleLog has no native conform; it reuses the LogC3 transform to match
        // the live pipeline's historical default for that edge case.
        #expect(LogInputSpace.appleLog.appleLogConformLUTName == "AppleLog_to_LogC3")
    }

    @Test("Film cubes classify to the input space their conform expects")
    func classifierPicksRightSpace() {
        #expect(LUTInputClassifier.inputSpace(forFilename: "ArriLogC3AWG3_Kodak2383.cube") == .logC3)
        #expect(LUTInputClassifier.inputSpace(forFilename: "FLog2 Eterna.cube") == .fLog2)
    }
}

@MainActor
@Suite("GradeRenderer – conform matches the LUT's input space")
struct GradeConformTests {

    private static let ctx = CIContext(options: [.cacheIntermediates: false])

    /// Render an 8×8 region to raw RGBA8 bytes for pixel comparison.
    private func pixels(_ image: CIImage) -> [UInt8] {
        let rect = CGRect(x: 0, y: 0, width: 8, height: 8)
        var buf = [UInt8](repeating: 0, count: 8 * 8 * 4)
        Self.ctx.render(image, toBitmap: &buf, rowBytes: 8 * 4,
                        bounds: rect, format: .RGBA8,
                        colorSpace: CGColorSpaceCreateDeviceRGB())
        return buf
    }

    private func maxDiff(_ a: [UInt8], _ b: [UInt8]) -> Int {
        zip(a, b).map { abs(Int($0) - Int($1)) }.max() ?? 0
    }

    /// A mid-tone with distinct channels so the LogC3 vs F-Log2 encodings diverge.
    private var probe: CIImage {
        CIImage(color: CIColor(red: 0.55, green: 0.40, blue: 0.25))
            .cropped(to: CGRect(x: 0, y: 0, width: 8, height: 8))
    }

    /// The exact conform `GradeRenderer` uses (Apple Log → scene-linear → gamut-rotate
    /// Rec.2020 → target gamut → target log), via the shared engine. Using the real
    /// function keeps these tests correct as the conform evolves (e.g. gamut rotation).
    private func appleLogConform(_ image: CIImage, to space: LogInputSpace) -> CIImage {
        LutGradePipeline.conform(image, from: .appleLog, to: space)
    }

    @Test("A film-stock Look conforms via Rec.709 (display-referred), not a scene log")
    func filmLookUsesRec709Conform() throws {
        let lookID = "DCI-P3 Kodak 2383 D65 Look.cube"
        let look = try #require(GradeRenderer.lutItem(forID: lookID),
                                "DCI-P3 Kodak 2383 D65 Look.cube must be bundled for this test")
        #expect(LUTInputClassifier.inputSpace(forFilename: lookID) == .rec709)

        let actual      = pixels(GradeRenderer.apply(gradeLUTID: lookID, to: probe))
        let viaRec709   = pixels(LUTLibrary.apply(look, to: appleLogConform(probe, to: .rec709)))
        let wrongCineon = pixels(LUTLibrary.apply(look, to: appleLogConform(probe, to: .cineon)))
        #expect(maxDiff(actual, viaRec709) <= 1)    // conforms via Rec.709…
        #expect(maxDiff(actual, wrongCineon) > 2)    // …not a scene log.
    }

    @Test("A Fuji-sim Look also conforms via Rec.709")
    func fujiSimLookUsesRec709Conform() throws {
        let lookID = "Eterna Look.cube"
        let look = try #require(GradeRenderer.lutItem(forID: lookID),
                                "Eterna Look.cube must be bundled for this test")
        #expect(LUTInputClassifier.inputSpace(forFilename: lookID) == .rec709)
        let actual    = pixels(GradeRenderer.apply(gradeLUTID: lookID, to: probe))
        let viaRec709 = pixels(LUTLibrary.apply(look, to: appleLogConform(probe, to: .rec709)))
        #expect(maxDiff(actual, viaRec709) <= 1)
    }
}

@Suite("Capture – grade metadata")
struct CaptureGradeTests {

    @Test("gradeLUTID defaults to nil (clean capture, no baked grade)")
    func defaultsNil() {
        let cap = Capture(originalFilename: "shot.jpg")
        #expect(cap.gradeLUTID == nil)
    }

    @Test("A stored grade id round-trips on the model")
    func storesGradeID() {
        let cap = Capture(originalFilename: "shot.jpg", gradeLUTID: "Warm_Film.cube")
        #expect(cap.gradeLUTID == "Warm_Film.cube")
        #expect(GradeRenderer.hasGrade(cap.gradeLUTID))
    }

    @Test("originalFilename stays the clean master regardless of grade")
    func originalUntouchedByGrade() {
        let cap = Capture(originalFilename: "clean_log.jpg", gradeLUTID: "Cool_Teal.cube")
        // The grade is metadata only — the saved file reference is unchanged.
        #expect(cap.originalFilename == "clean_log.jpg")
    }
}
