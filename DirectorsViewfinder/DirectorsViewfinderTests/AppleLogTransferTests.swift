//
//  AppleLogTransferTests.swift
//  DirectorsViewfinderTests
//
//  Validates the Apple Log opto-electronic transfer function used to encode a
//  developed RAW (scene-linear) back into Apple Log, so RAW captures reuse the
//  existing AppleLog→CameraLog→LUT pipeline. Also covers the stateless
//  LogPipeline's grade-stage selection.
//

import Testing
import Foundation
import CoreImage
import simd
@testable import DirectorsViewfinder

@Suite("AppleLogTransfer – OETF correctness")
struct AppleLogTransferTests {

    @Test("Encode is monotonic increasing across the signal range")
    func monotonic() {
        var prev = -Float.greatestFiniteMagnitude
        var x: Float = -0.1
        while x <= 4.0 {
            let v = AppleLogTransfer.encode(x)
            #expect(v >= prev - 1e-6)   // non-decreasing
            prev = v
            x += 0.01
        }
    }

    @Test("Below the black point encodes to 0")
    func blackFloor() {
        #expect(AppleLogTransfer.encode(AppleLogTransfer.R0 - 0.01) == 0)
        #expect(AppleLogTransfer.encode(-1) == 0)
    }

    @Test("The quadratic toe meets the log segment continuously at Rt")
    func segmentContinuity() {
        let rt = AppleLogTransfer.Rt
        // Evaluate just below and just above the Rt knot; values must be close.
        let below = AppleLogTransfer.encode(rt - 1e-4)
        let above = AppleLogTransfer.encode(rt + 1e-4)
        #expect(abs(above - below) < 1e-2)
    }

    @Test("encode∘decode round-trips within tolerance in the log region")
    func roundTrip() {
        for L in stride(from: Float(0.05), through: 1.0, by: 0.05) {
            let v = AppleLogTransfer.encode(L)
            let back = AppleLogTransfer.decode(v)
            #expect(abs(back - L) < 1e-3)
        }
    }

    @Test("18% mid-gray lands in a sane log-signal range")
    func midGrayPlausible() {
        // Scene-linear 0.18 should map into the upper-middle of the 0…1 signal,
        // characteristic of a log curve lifting mids. Loose bounds — this guards
        // against a totally wrong curve, not an exact spec value.
        let v = AppleLogTransfer.encode(0.18)
        #expect(v > 0.3 && v < 0.75)
    }

    @Test("Encode kernel compiles")
    func kernelCompiles() {
        #expect(AppleLogTransfer.encodeKernel != nil)
    }
}

@MainActor
@Suite("LogPipeline – camera-emulation grade")
struct LogPipelineTests {

    /// A solid scene-linear patch (0.18 ≈ 18% mid-gray) for the develop input.
    private func solidLinear(_ v: Float = 0.18) -> CIImage {
        CIImage(color: CIColor(red: CGFloat(v), green: CGFloat(v), blue: CGFloat(v)))
            .cropped(to: CGRect(x: 0, y: 0, width: 8, height: 8))
    }

    @Test("No grade returns the LogC3 reference (valid image)")
    func noGradePassesThrough() {
        let out = LogPipeline.apply(sceneLinear: solidLinear(),
                                    gradeLUTID: nil, cameraID: "alexaminilf")
        #expect(out.extent.width == 8)
    }

    @Test("Unknown camera id falls back without crashing")
    func unknownCameraFallback() {
        let out = LogPipeline.apply(sceneLinear: solidLinear(),
                                    gradeLUTID: nil, cameraID: "no_such_camera")
        #expect(out.extent.width == 8)
    }

    @Test("LogC3 encode lifts mid-gray above the linear input (not a passthrough)")
    func logc3LiftsMidGray() {
        // scene-linear 0.18 → LogC3 should land notably higher (~0.39), proving the
        // develop is actually being log-encoded for the film LUT, not passed raw.
        let out = LogPipeline.apply(sceneLinear: solidLinear(0.18),
                                    gradeLUTID: nil, cameraID: "alexaminilf")
        let px = pixel(out)
        // LogC3(0.18) ≈ 0.39 → ~100 in 8-bit; raw 0.18 would be ~46. Expect > 70.
        #expect(px[0] > 70)
    }

    @Test("stages() first stage is the scene-linear develop, non-empty (clean path)")
    func stagesCleanPath() {
        let s = LogPipeline.stages(sceneLinear: solidLinear(),
                                   gradeLUTID: nil, cameraID: "alexaminilf")
        #expect(!s.isEmpty)
        #expect(s.first?.name.contains("Scene-linear") == true)
        // No grade → scene-linear + a single LogC3 reference stage.
        #expect(s.count == 2)
    }

    @Test("stages() final image equals apply() — debug view can't diverge")
    func stagesMatchApply() {
        // The debug screen MUST show the same result the gallery/report produce.
        // Compare the final stage's pixel to apply()'s output for the same input.
        let applied = LogPipeline.apply(sceneLinear: solidLinear(0.18),
                                        gradeLUTID: nil, cameraID: "alexaminilf")
        let staged = LogPipeline.stages(sceneLinear: solidLinear(0.18),
                                        gradeLUTID: nil, cameraID: "alexaminilf")
        guard let last = staged.last else { #expect(Bool(false)); return }
        #expect(pixel(applied) == pixel(last.image))
    }

    @Test("stages() averages are within the valid 0…1 display range")
    func stageAveragesInRange() {
        let s = LogPipeline.stages(sceneLinear: solidLinear(0.18),
                                   gradeLUTID: nil, cameraID: "alexaminilf")
        for stage in s {
            #expect(stage.avg.r >= -0.01 && stage.avg.r <= 1.01)
            #expect(stage.avg.g >= -0.01 && stage.avg.g <= 1.01)
            #expect(stage.avg.b >= -0.01 && stage.avg.b <= 1.01)
        }
    }

    private func pixel(_ ci: CIImage) -> [UInt8] {
        let ctx = CIContext(options: nil)
        var px = [UInt8](repeating: 0, count: 4)
        ctx.render(ci, toBitmap: &px, rowBytes: 4,
                   bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                   format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
        return px
    }
}

@Suite("CameraLogCurves – per-camera OETF")
struct CameraLogCurveTests {

    @Test("All registered curves are monotonic increasing")
    func monotonic() {
        for (_, spec) in CameraLogCurves.specs {
            var prev = -Float.greatestFiniteMagnitude
            var x: Float = 0.0
            while x <= 1.0 {
                let v = spec.encode(x)
                #expect(v >= prev - 1e-5, "curve \(spec.curve) not monotonic at \(x)")
                prev = v; x += 0.02
            }
        }
    }

    @Test("Each verified curve maps 0.18 mid-gray into a sane signal band")
    func midGray() {
        for (_, spec) in CameraLogCurves.specs {
            let v = spec.encode(0.18)
            #expect(v > 0.2 && v < 0.85, "curve \(spec.curve) mid-gray out of band: \(v)")
        }
    }

    @Test("Unverified curve falls back to LogC3 spec")
    func fallback() {
        // C-Log2 isn't in the registry → spec(for:) returns LogC3.
        #expect(CameraLogCurves.spec(for: .cLog2).curve == .logC3)
        #expect(CameraLogCurves.spec(for: .logC3).verified)
    }

    @Test("Kernels compile for every registered curve")
    func kernels() {
        for (curve, _) in CameraLogCurves.specs {
            #expect(CameraLogCurves.kernel(for: curve) != nil)
        }
    }
}

@Suite("CameraGamut – primaries matrices")
struct CameraGamutTests {

    @Test("Verified gamuts resolve a linear sRGB→camera matrix")
    func resolves() {
        #expect(CameraGamut.srgbToCameraRGB(gamutLabel: "ARRI Wide Gamut 3") != nil)
        #expect(CameraGamut.srgbToCameraRGB(gamutLabel: "S-Gamut3.Cine") != nil)
    }

    @Test("Unverified / unknown gamut returns nil (gamut step skipped)")
    func unknownNil() {
        #expect(CameraGamut.srgbToCameraRGB(gamutLabel: "Cinema Gamut") == nil)   // not yet verified
        #expect(CameraGamut.srgbToCameraRGB(gamutLabel: "garbage") == nil)
    }

    @Test("sRGB→XYZ maps the white point near D65 luminance")
    func whitePoint() {
        // White (1,1,1) → XYZ; Y should be ~1.0 (matrix rows sum to D65 Y).
        let m = CameraGamut.srgbToXYZ
        let xyz = m * SIMD3<Float>(1, 1, 1)
        #expect(abs(xyz.y - 1.0) < 0.01)
    }
}

@Suite("Capture – grade camera id")
struct CaptureGradeCameraTests {

    @Test("gradeCameraID defaults nil and round-trips")
    func roundTrip() {
        let a = Capture(originalFilename: "s.dng")
        #expect(a.gradeCameraID == nil)
        let b = Capture(originalFilename: "s.dng", gradeCameraID: "venice2")
        #expect(b.gradeCameraID == "venice2")
    }
}
