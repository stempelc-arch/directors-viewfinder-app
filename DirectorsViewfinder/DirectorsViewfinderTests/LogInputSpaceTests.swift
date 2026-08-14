//
//  LogInputSpaceTests.swift
//  DirectorsViewfinderTests
//
//  Covers the LUT input-space model: F-Log2 OETF correctness and the filename
//  classifier that decides which log a look LUT expects (so the pipeline conforms
//  the signal correctly — print film → LogC3, Fuji film-sim → F-Log2, etc.).
//

import Testing
import Foundation
import CoreImage
@testable import DirectorsViewfinder

@Suite("FLog2Transfer – OETF correctness")
struct FLog2TransferTests {

    @Test("Monotonic increasing across the signal range")
    func monotonic() {
        var prev = -Float.greatestFiniteMagnitude
        var x: Float = 0.0
        while x <= 4.0 {
            let v = FLog2Transfer.encode(x)
            #expect(v >= prev - 1e-6)
            prev = v; x += 0.01
        }
    }

    @Test("encode∘decode round-trips within tolerance in the log region")
    func roundTrip() {
        for L in stride(from: Float(0.02), through: 1.0, by: 0.05) {
            let back = FLog2Transfer.decode(FLog2Transfer.encode(L))
            #expect(abs(back - L) < 1e-3)
        }
    }

    @Test("18% mid-gray lands in a sane F-Log2 signal band")
    func midGray() {
        // F-Log2 mid-gray (0.18) sits around ~0.38–0.39 signal.
        let v = FLog2Transfer.encode(0.18)
        #expect(v > 0.30 && v < 0.48)
    }

    @Test("Encode kernel compiles")
    func kernelCompiles() {
        #expect(FLog2Transfer.encodeKernel != nil)
    }
}

@Suite("SLog3Transfer – OETF correctness")
struct SLog3TransferTests {
    @Test("Monotonic increasing")
    func monotonic() {
        var prev = -Float.greatestFiniteMagnitude
        var x: Float = 0.0
        while x <= 4.0 { let v = SLog3Transfer.encode(x); #expect(v >= prev - 1e-6); prev = v; x += 0.01 }
    }
    @Test("encode∘decode round-trips")
    func roundTrip() {
        for L in stride(from: Float(0.02), through: 1.0, by: 0.05) {
            #expect(abs(SLog3Transfer.decode(SLog3Transfer.encode(L)) - L) < 2e-3)
        }
    }
    @Test("18% mid-gray ≈ 0.41 (S-Log3 spec)")
    func midGray() {
        let v = SLog3Transfer.encode(0.18)
        #expect(v > 0.38 && v < 0.44)
    }
    @Test("Encode kernel compiles") func kernel() { #expect(SLog3Transfer.encodeKernel != nil) }
}

@Suite("Log3G10Transfer – OETF correctness")
struct Log3G10TransferTests {
    @Test("Monotonic increasing")
    func monotonic() {
        var prev = -Float.greatestFiniteMagnitude
        var x: Float = -0.005
        while x <= 4.0 { let v = Log3G10Transfer.encode(x); #expect(v >= prev - 1e-6); prev = v; x += 0.01 }
    }
    @Test("encode∘decode round-trips")
    func roundTrip() {
        for L in stride(from: Float(0.02), through: 1.0, by: 0.05) {
            #expect(abs(Log3G10Transfer.decode(Log3G10Transfer.encode(L)) - L) < 2e-3)
        }
    }
    @Test("18% mid-gray ≈ 0.33 (Log3G10 spec)")
    func midGray() {
        let v = Log3G10Transfer.encode(0.18)
        #expect(v > 0.30 && v < 0.37)
    }
    @Test("Encode kernel compiles") func kernel() { #expect(Log3G10Transfer.encodeKernel != nil) }
}

@Suite("VLogTransfer – OETF correctness")
struct VLogTransferTests {
    @Test("Monotonic increasing")
    func monotonic() {
        var prev = -Float.greatestFiniteMagnitude
        var x: Float = 0.0
        while x <= 4.0 { let v = VLogTransfer.encode(x); #expect(v >= prev - 1e-6); prev = v; x += 0.01 }
    }
    @Test("encode∘decode round-trips")
    func roundTrip() {
        for L in stride(from: Float(0.02), through: 1.0, by: 0.05) {
            #expect(abs(VLogTransfer.decode(VLogTransfer.encode(L)) - L) < 2e-3)
        }
    }
    @Test("18% mid-gray ≈ 0.42 (V-Log spec)")
    func midGray() {
        let v = VLogTransfer.encode(0.18)
        #expect(v > 0.39 && v < 0.45)
    }
    @Test("Encode kernel compiles") func kernel() { #expect(VLogTransfer.encodeKernel != nil) }
}

@Suite("LUTInputClassifier – per-LUT input space")
struct LUTInputClassifierTests {

    @Test("Print-film stock names → LogC3")
    func printStocksLogC3() {
        for name in ["Kodak 2383 D65.cube", "Fujifilm 3513DI.cube",
                     "Kodak2393.cube", "Agfa CP-30.cube"] {
            #expect(LUTInputClassifier.inputSpace(forFilename: name) == .logC3)
        }
    }

    @Test("Fuji film-simulation names → F-Log2")
    func fujiSimsFLog2() {
        for name in ["GFX_Eterna.cube", "Classic Chrome.cube",
                     "Velvia.cube", "Nostalgic Neg.cube", "Reala Ace.cube"] {
            #expect(LUTInputClassifier.inputSpace(forFilename: name) == .fLog2)
        }
    }

    @Test("Explicit log tokens in the name win")
    func explicitTokens() {
        #expect(LUTInputClassifier.inputSpace(forFilename: "MyLook_SLog3.cube") == .sLog3)
        #expect(LUTInputClassifier.inputSpace(forFilename: "Look_VLog.cube") == .vLog)
        #expect(LUTInputClassifier.inputSpace(forFilename: "RED_Log3G10_look.cube") == .log3G10)
        #expect(LUTInputClassifier.inputSpace(forFilename: "Eterna_FLog2.cube") == .fLog2)
    }

    @Test("Unknown names default to LogC3 (our validated path)")
    func unknownDefault() {
        #expect(LUTInputClassifier.inputSpace(forFilename: "mystery_look.cube") == .logC3)
    }

    @Test("Each input space exposes display + Resolve names")
    func displayNames() {
        for s in LogInputSpace.allCases {
            #expect(!s.displayName.isEmpty)
            #expect(!s.resolveColorSpace.isEmpty)
        }
    }
}

@Suite("LogPipeline – conform to LUT input space")
struct LogPipelineConformTests {

    private func solid(_ v: Float) -> CIImage {
        CIImage(color: CIColor(red: CGFloat(v), green: CGFloat(v), blue: CGFloat(v)))
            .cropped(to: CGRect(x: 0, y: 0, width: 8, height: 8))
    }
    private func pixel(_ ci: CIImage) -> [UInt8] {
        let ctx = CIContext(options: nil)
        var px = [UInt8](repeating: 0, count: 4)
        ctx.render(ci, toBitmap: &px, rowBytes: 4,
                   bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                   format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
        return px
    }

    @Test("encode(to:) — LogC3 vs F-Log2 produce different code values")
    func differentSpacesDiffer() {
        let src = solid(0.18)
        let logc3 = LogPipeline.encode(src, to: .logC3)
        let flog2 = LogPipeline.encode(src, to: .fLog2)
        #expect(pixel(logc3) != pixel(flog2))
    }

    @Test("S-Log3 / Log3G10 / V-Log have their OWN encoders (no LogC3 fallback)")
    func cameraLogsDistinct() {
        let src = solid(0.18)
        let logc3 = pixel(LogPipeline.encode(src, to: .logC3))
        #expect(pixel(LogPipeline.encode(src, to: .sLog3))   != logc3)
        #expect(pixel(LogPipeline.encode(src, to: .log3G10)) != logc3)
        #expect(pixel(LogPipeline.encode(src, to: .vLog))    != logc3)
    }

    @Test("No-grade conform yields a valid LogC3 reference image")
    func noGradeIsLogC3() {
        let out = LogPipeline.apply(sceneLinear: solid(0.18),
                                    gradeLUTID: nil, cameraID: "alexaminilf")
        #expect(out.extent.width == 8)
        // Matches a direct LogC3 encode (no LUT bundled in tests to apply).
        #expect(pixel(out) == pixel(LogPipeline.encode(solid(0.18), to: .logC3)))
    }
}

@Suite("ColorRecipe – pipeline string + Resolve steps")
struct ColorRecipeTests {

    // The recipe is the REAL cinema-camera workflow (the app is a simulator): grade the chosen
    // camera's footage → conform to the film stock's true scene-referred input → apply the
    // actual film LUT → output gamut. No iPhone/Apple Log.

    @Test("A Kodak 2383 print → CINEON conform on the user's camera")
    func printFilmRecipe() {
        let r = ColorRecipe.make(cameraName: "ARRI ALEXA Mini LF",
                                 lutDisplayName: "Kodak 2383",
                                 lutFilename: "Kodak 2383 D65.cube")
        #expect(r.lutInputSpace == .cineon)   // the real "Resolve Film Look" print input
        #expect(r.pipeline == "ARRI ALEXA Mini LF → Cineon → Kodak 2383 → Rec.709")
        #expect(!r.pipeline.contains("Apple Log"))
        #expect(r.resolveSteps.contains { $0.contains("Cineon") })
        #expect(r.resolveSteps.contains { $0.contains("Kodak 2383") })
    }

    @Test("A wide film-stock Look → real Cineon recipe on the camera, DCI-P3 output")
    func filmStockLookRecipe() {
        // The app is a simulator; the recipe must describe the REAL stock (Cineon-input Kodak
        // 2383) applied to the user's camera — NOT the iPhone display bake / 'conform to Rec.709'.
        let id = "DCI-P3 Kodak 2383 D65 Look.cube"
        let r = ColorRecipe.make(cameraName: "ARRI ALEXA Mini LF",
                                 lutDisplayName: "Kodak 2383 — Daylight", lutFilename: id)
        #expect(r.lutInputSpace == .cineon)
        #expect(!r.pipeline.contains("Apple Log"))
        #expect(r.pipeline.contains("ARRI ALEXA Mini LF"))
        #expect(r.pipeline.contains("Cineon"))
        #expect(r.pipeline.contains("Kodak 2383 — Daylight"))
        #expect(r.pipeline.contains("DCI-P3"))   // wide delivery gamut
        #expect(r.resolveSteps.contains { $0.contains("DCI-P3") })
    }

    @Test("Fuji film-sim Look → F-Log2 conform on the camera")
    func fujiSimRecipe() {
        let r = ColorRecipe.make(cameraName: "Fujifilm GFX Eterna",
                                 lutDisplayName: "Eterna",
                                 lutFilename: "GFX_Eterna.cube")
        #expect(r.lutInputSpace == .fLog2)
        #expect(r.pipeline.contains("→ F-Log2 → Eterna"))
        #expect(r.resolveSteps.contains { $0.contains("F-Log2") })
    }

    @Test("No grade → camera → clean Rec.709 (no LUT step)")
    func noGradeRecipe() {
        let r = ColorRecipe.make(cameraName: "ARRI ALEXA Mini LF",
                                 lutDisplayName: nil, lutFilename: nil)
        #expect(r.pipeline == "ARRI ALEXA Mini LF → Rec.709")
        #expect(!r.resolveSteps.contains { $0.contains("Apply LUT") })
    }

    @Test("No camera name → 'your camera' placeholder")
    func noCameraRecipe() {
        let r = ColorRecipe.make(cameraName: nil,
                                 lutDisplayName: "Kodak 2383",
                                 lutFilename: "Kodak 2383.cube")
        #expect(r.pipeline == "your camera → Cineon → Kodak 2383 → Rec.709")
    }
}

/// Guards the report/detail color-chain conform logic. The bug: the conform node
/// was decided by comparing two DIFFERENT enums' display strings
/// (`CameraLogCurve` "ARRI LogC3" vs `LogInputSpace` "LogC3"), so an ARRI body
/// into a LogC3 print LUT (and every matched camera) got a bogus extra conform
/// hop. The fix compares log IDENTITY via `CameraLogCurve.lutInputSpace`.
@Suite("CameraLogCurve – look-LUT input identity (conform detection)")
struct CameraLogCurveInputIdentityTests {

    @Test("Matched cameras map to their LogInputSpace despite different display names")
    func matchedIdentities() {
        #expect(CameraLogCurve.logC3.lutInputSpace   == .logC3)
        #expect(CameraLogCurve.sLog3.lutInputSpace   == .sLog3)
        #expect(CameraLogCurve.log3G10.lutInputSpace == .log3G10)
        #expect(CameraLogCurve.vLog.lutInputSpace    == .vLog)
        #expect(CameraLogCurve.fLog2.lutInputSpace   == .fLog2)
        #expect(CameraLogCurve.appleLog.lutInputSpace == .appleLog)
    }

    @Test("LogC4 and Cineon collapse to LogC3 (engine treats them the same)")
    func logC4AndCineonAreLogC3() {
        #expect(CameraLogCurve.logC4.lutInputSpace  == .logC3)
        #expect(CameraLogCurve.cineon.lutInputSpace == .logC3)
    }

    @Test("Curves with no LogInputSpace equivalent always conform (nil)")
    func unmatchedAlwaysConform() {
        #expect(CameraLogCurve.cLog2.lutInputSpace == nil)
        #expect(CameraLogCurve.bmFilmGen5.lutInputSpace == nil)
        // nil compared against any concrete input space differs → conform fires.
        #expect(CameraLogCurve.cLog2.lutInputSpace != LogInputSpace.logC3)
    }

    @Test("Display strings DID differ — proves identity comparison is required")
    func displayStringsDiffer() {
        // This mismatch is exactly what produced the spurious ARRI conform node.
        #expect(CameraLogCurve.logC3.displayName != LogInputSpace.logC3.displayName)
        #expect(CameraLogCurve.fLog2.displayName != LogInputSpace.fLog2.displayName)
        // But identity matches, so NO conform should be inserted.
        #expect(CameraLogCurve.logC3.lutInputSpace == .logC3)
        #expect(CameraLogCurve.fLog2.lutInputSpace == .fLog2)
    }
}

/// The capture color recipe builds a camera-log conform chain from the stored grade.
@Suite("Capture color recipe")
struct CaptureRecipeTests {

    @Test("Capture produces the camera-log chain from its native log")
    func cameraLogChain() {
        let cap = Capture(originalFilename: "shot.heic", gradeCameraID: "alexa65")
        cap.ovCameraName = "ARRI ALEXA 65"

        let nodes = ColorRecipe.chainNodes(for: cap)
        // ARRI body → first node is its native log.
        #expect(nodes.first?.label == CameraLogCurve.logC3.displayName)
    }
}
