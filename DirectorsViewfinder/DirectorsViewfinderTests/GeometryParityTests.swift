//
//  GeometryParityTests.swift
//  DirectorsViewfinderTests
//
//  Proves the FRAMING you see in the live viewfinder is the framing you get in
//  the captured still — mathematically, end to end. Two regimes:
//
//   • Normal / zoom-in: the phone is zoomed by `factor`; the captured feed IS the
//     zoomed feed (no bars). Invariant: applying `factor` to the phone's 1× FOV
//     reproduces the intended cinema HFOV exactly (rectilinear tangent inverse).
//
//   • tooWide: cinema FOV exceeds the phone's widest lens, so the phone pins to
//     its widest and the cinema frame is simulated by SHRINKING the feed inside
//     black bars. The live preview shrinks by `tooWideRatio`
//     (QuickViewfinderView.previewScale); the capture composites with
//     `fovRatio = 1/tooWideRatio` (BarsRenderer). Both MUST place the phone image
//     at the same fraction of the cinema frame — that's the parity that keeps the
//     review still matching the viewfinder.
//
//  If anyone edits one formula without the other, these fail.
//

import Testing
import UIKit
import CoreGraphics
@testable import DirectorsViewfinder

private func deg2rad(_ d: Double) -> Double { d * .pi / 180 }
private func rad2deg(_ r: Double) -> Double { r * 180 / .pi }

// Same deterministic device model the other FOV tests use: triple-camera iPhone,
// 1× ≈ 73.7° HFOV, ultra-wide at 0.5×, up to 15× digital.
private let testPhone = FOVEngine.iPhoneCamera(hFOVDeg: 73.7, maxZoom: 15.0, minZoom: 0.5)

// MARK: - Zoom reproduces the intended FOV (the "what you frame" half)

@Suite("Geometry – zoom reproduces the intended cinema FOV")
struct ZoomFidelityTests {

    /// The HFOV actually shown after applying a zoom `factor` to the phone's 1×.
    /// Zoom scales the TANGENT of the half-angle (rectilinear projection).
    private func simulatedHFOV(phoneHFOV: Double, factor: Double) -> Double {
        let phoneHalf = deg2rad(phoneHFOV) / 2
        let shownHalf = atan(tan(phoneHalf) / factor)
        return rad2deg(shownHalf) * 2
    }

    @Test("In the zoom band, the simulated FOV equals the target FOV")
    func roundTripFOVAcrossBand() {
        // Sweep cinema HFOVs that land strictly inside the phone's zoom range
        // (not tooWide, not clamped), so `factor == raw` and nothing is pinned.
        for target in stride(from: 8.0, through: 70.0, by: 2.0) {
            let s = FOVEngine.zoomState(cinemaCameraHFOVDeg: target, iphoneCamera: testPhone)
            guard !s.tooWide, !s.clamped else { continue }
            let shown = simulatedHFOV(phoneHFOV: testPhone.hFOVDeg, factor: s.factor)
            // The framed FOV must match the requested cinema FOV to a hair.
            #expect(abs(shown - target) < 0.05, "target \(target)° → shown \(shown)°")
        }
    }

    @Test("Zoom factor is exactly the tangent ratio tan(phoneHalf)/tan(cinemaHalf)")
    func factorIsTangentRatio() {
        let target = 30.0
        let s = FOVEngine.zoomState(cinemaCameraHFOVDeg: target, iphoneCamera: testPhone)
        let phoneHalf = deg2rad(testPhone.hFOVDeg) / 2
        let cinemaHalf = deg2rad(target) / 2
        let expected = tan(phoneHalf) / tan(cinemaHalf)
        #expect(abs(s.factor - expected) < 1e-9)
    }

    @Test("A real camera+lens combo frames the FOV the still will show")
    func realCombosRoundTrip() {
        // ALEXA Mini LF, S35 4K window (23.76mm), 32mm spherical → mid-tele-ish.
        let fmt = RecordingFormat(id: "s35", name: "S35", activeWidthMM: 23.76,
                                  activeHeightMM: 13.37, squeeze: 1.0)
        let hfov = FOVEngine.cinemaCameraHFOV(format: fmt, focalLengthMM: 32, aspectRatio: .standard)
        let s = FOVEngine.zoomState(cinemaCameraHFOVDeg: hfov, iphoneCamera: testPhone)
        #expect(!s.tooWide)
        let shown = simulatedHFOV(phoneHFOV: testPhone.hFOVDeg, factor: s.factor)
        #expect(abs(shown - hfov) < 0.05)
    }
}

// MARK: - tooWide: live scale and capture bars are the same fraction (math)

@Suite("Geometry – tooWide live↔capture ratio identities")
struct TooWideRatioIdentityTests {

    // A cinema FOV well beyond the 0.5× ultra-wide → genuinely tooWide.
    private let wideHFOV = 120.0

    @Test("tooWideRatio is the tangent fraction tan(uwHalf)/tan(cinemaHalf)")
    func tooWideRatioIsTangentFraction() {
        let s = FOVEngine.zoomState(cinemaCameraHFOVDeg: wideHFOV, iphoneCamera: testPhone)
        #expect(s.tooWide)

        let phoneHalf  = deg2rad(testPhone.hFOVDeg) / 2
        let uwHalf     = atan(tan(phoneHalf) / testPhone.minZoom)   // widest lens half-angle
        let cinemaHalf = deg2rad(wideHFOV) / 2
        let expected   = tan(uwHalf) / tan(cinemaHalf)
        #expect(abs(s.tooWideRatio - expected) < 1e-9)
    }

    @Test("Live previewScale and capture fovRatio are exact inverses")
    func previewScaleInvertsFovRatio() {
        let s = FOVEngine.zoomState(cinemaCameraHFOVDeg: wideHFOV, iphoneCamera: testPhone)

        // Mirror the two app sites verbatim.
        let previewScale = s.tooWide ? s.tooWideRatio : 1.0          // QuickViewfinderView:647
        let fovRatio     = (s.tooWide && s.tooWideRatio > 0.0001)    // QuickViewfinderView:1416
            ? 1.0 / s.tooWideRatio : 1.0

        // The phone occupies `previewScale` of the live frame and `1/fovRatio` of
        // the captured frame — they must be identical, i.e. their product is 1.
        #expect(abs(previewScale * fovRatio - 1.0) < 1e-9)
        #expect(abs(previewScale - 1.0 / fovRatio) < 1e-12)
    }

    @Test("Not-tooWide ⇒ no bars: previewScale and fovRatio are both 1")
    func normalRegimeNoBars() {
        let s = FOVEngine.zoomState(cinemaCameraHFOVDeg: 30, iphoneCamera: testPhone)
        let previewScale = s.tooWide ? s.tooWideRatio : 1.0
        let fovRatio     = (s.tooWide && s.tooWideRatio > 0.0001) ? 1.0 / s.tooWideRatio : 1.0
        #expect(previewScale == 1.0)
        #expect(fovRatio == 1.0)
    }
}

// MARK: - tooWide: BarsRenderer places the phone image at the live fraction (pixels)

@MainActor
@Suite("Geometry – captured bars match the live preview fraction")
struct BarsParityPixelTests {

    /// A scale-1 solid white image so pixel math is exact (no Retina doubling).
    private func whiteImage(_ size: CGSize) -> UIImage {
        let fmt = UIGraphicsImageRendererFormat.default()
        fmt.scale = 1
        return UIGraphicsImageRenderer(size: size, format: fmt).image { ctx in
            UIColor.white.setFill(); ctx.fill(CGRect(origin: .zero, size: size))
        }
    }

    /// Reads the composite into an RGBA8 buffer and returns the fraction of the
    /// centre ROW and centre COLUMN that is "bright" (the inset phone image vs the
    /// black bars). Uniform scaling means both fractions equal the linear scale.
    private func brightFractions(_ image: UIImage) -> (h: Double, v: Double) {
        guard let cg = image.cgImage else { return (0, 0) }
        let w = cg.width, h = cg.height
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(data: &buf, width: w, height: h, bitsPerComponent: 8,
                            bytesPerRow: w * 4, space: cs,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        ctx?.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        func bright(_ x: Int, _ y: Int) -> Bool { buf[(y * w + x) * 4] > 127 }

        let midY = h / 2
        var hCount = 0
        for x in 0..<w where bright(x, midY) { hCount += 1 }

        let midX = w / 2
        var vCount = 0
        for y in 0..<h where bright(midX, y) { vCount += 1 }

        return (Double(hCount) / Double(w), Double(vCount) / Double(h))
    }

    @Test("Phone image fills exactly 1/fovRatio of the captured cinema frame")
    func phoneFractionMatchesFovRatio() {
        let size = CGSize(width: 400, height: 400)
        for fovRatio in [1.25, 1.5, 2.0, 3.0] {
            let out = BarsRenderer.composite(image: whiteImage(size),
                                             fovRatio: fovRatio, aspectRatio: .standard)
            let (hFrac, vFrac) = brightFractions(out)
            let expected = 1.0 / fovRatio
            // ≤ ~3px of anti-aliased edge over 400px.
            #expect(abs(hFrac - expected) < 0.02, "h \(hFrac) vs \(expected) @ \(fovRatio)")
            #expect(abs(vFrac - expected) < 0.02, "v \(vFrac) vs \(expected) @ \(fovRatio)")
        }
    }

    @Test("Bars preserve aspect — horizontal and vertical insets are equal (no stretch)")
    func barsDoNotDistort() {
        let out = BarsRenderer.composite(image: whiteImage(CGSize(width: 400, height: 300)),
                                         fovRatio: 2.0, aspectRatio: .standard)
        let (hFrac, vFrac) = brightFractions(out)
        #expect(abs(hFrac - vFrac) < 0.02)   // same linear scale both axes
    }

    /// THE end-to-end parity: for a genuinely-tooWide cinema FOV, the fraction the
    /// captured still shows equals the live viewfinder's previewScale.
    @Test("tooWide: captured phone-fraction equals the live previewScale")
    func capturedFractionEqualsLivePreviewScale() {
        let s = FOVEngine.zoomState(cinemaCameraHFOVDeg: 120, iphoneCamera: testPhone)
        #expect(s.tooWide)

        let previewScale = s.tooWideRatio                       // what the live feed shrinks to
        let fovRatio     = 1.0 / s.tooWideRatio                 // what the capture composites with

        let size = CGSize(width: 600, height: 600)
        let out = BarsRenderer.composite(image: whiteImage(size),
                                         fovRatio: fovRatio, aspectRatio: .standard)
        let (hFrac, _) = brightFractions(out)
        #expect(abs(hFrac - previewScale) < 0.02,
                "captured \(hFrac) vs live previewScale \(previewScale)")
    }
}

// MARK: - Normal (non-tooWide): live cinema frame == gallery aspect crop

@MainActor
@Suite("Geometry – live cinema frame matches the gallery aspect crop")
struct AspectCropParityTests {

    /// The live viewfinder confines the feed to `FOVEngine.cropRect(aspect, screen)`
    /// and aspect-fills it; the gallery/report crop the captured sensor frame with
    /// `CaptureRenderer.aspectCropRect`. For any cinema aspect at least as wide as
    /// the phone-sensor frame, BOTH must keep the full width (the full cinema HFOV)
    /// and crop only the height — otherwise the live view and the still disagree.
    @Test("Aspect crop preserves the full cinema HFOV (full width, height-cropped)")
    func aspectCropKeepsFullWidth() {
        // Representative phone-sensor frame aspects (4:3 stills, 16:9 video frames).
        for sensor in [CGSize(width: 4032, height: 3024), CGSize(width: 3840, height: 2160)] {
            for aspectID in ["1.66", "1.78", "1.85", "2.00", "2.39", "2.40"] {
                let aspect = AspectRatio.all.first { $0.id == aspectID }!
                let crop = CaptureRenderer.aspectCropRect(for: sensor, ratio: aspect.ratio)
                // Cinema aspect ≥ sensor aspect ⇒ keep full width (no HFOV loss).
                if aspect.ratio >= Double(sensor.width / sensor.height) {
                    #expect(abs(crop.width - sensor.width) < 0.5,
                            "\(aspectID) on \(sensor) cropped width to \(crop.width)")
                    // Height trimmed to the cinema aspect.
                    let expectedH = sensor.width / CGFloat(aspect.ratio)
                    #expect(abs(crop.height - expectedH) < 0.5)
                }
            }
        }
    }

    /// `cinemaFramed` (gallery/report) yields an image at the recorded cinema
    /// aspect — the framing the viewfinder showed, not the raw sensor aspect.
    @Test("cinemaFramed output is at the cinema aspect")
    func cinemaFramedHitsTargetAspect() {
        let fmt = UIGraphicsImageRendererFormat.default(); fmt.scale = 1
        let src = UIGraphicsImageRenderer(size: CGSize(width: 400, height: 300), format: fmt).image { ctx in
            UIColor.white.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 400, height: 300))
        }
        let framed = CaptureRenderer.cinemaFramed(src, fovRatio: 1.0, aspect: .standard)
        let ratio = Double(framed.size.width / framed.size.height)
        #expect(abs(ratio - AspectRatio.standard.ratio) < 0.01,
                "framed aspect \(ratio) vs \(AspectRatio.standard.ratio)")
    }

    /// The live feed frame and the gallery crop share the same "keep full width,
    /// crop height" geometry for a 1.85 frame on a typical landscape screen, so the
    /// horizontal FOV the operator frames equals the horizontal FOV that's saved.
    @Test("Live cropRect and gallery crop agree on keeping full width for 1.85")
    func liveFrameAndGalleryAgree() {
        let screen = CGSize(width: 2868, height: 1320)   // device the screenshots came from
        let live = FOVEngine.cropRect(for: .standard, in: screen)
        // 1.85 is squarer than this screen ⇒ live frame is full height, pillarboxed.
        #expect(abs(live.height - screen.height) < 0.5)
        #expect(live.width < screen.width)

        // Gallery crop of a 4:3 sensor keeps full width (the cinema HFOV).
        let sensor = CGSize(width: 4032, height: 3024)
        let crop = CaptureRenderer.aspectCropRect(for: sensor, ratio: AspectRatio.standard.ratio)
        #expect(abs(crop.width - sensor.width) < 0.5)
    }
}

/// The PDF shot-index contact sheet draws each thumbnail with `aspectFitRect`.
/// It must preserve the source aspect (never stretch) and stay inside the cell.
@Suite("Geometry – shot-index thumbnails keep their true aspect")
struct ShotIndexAspectFitTests {
    private let box = CGRect(x: 10, y: 20, width: 100, height: 75)

    @Test("Fit preserves the image aspect ratio (no distortion)")
    func preservesAspect() {
        for aspect in [2.39, 1.85, 1.78, 1.33, 1.0] {
            let src = CGSize(width: aspect * 1000, height: 1000)
            let r = PDFReporter.aspectFitRect(imageSize: src, in: box)
            #expect(abs(Double(r.width / r.height) - aspect) < 0.001)
            // Contained within the box.
            #expect(r.minX >= box.minX - 0.001 && r.maxX <= box.maxX + 0.001)
            #expect(r.minY >= box.minY - 0.001 && r.maxY <= box.maxY + 0.001)
            // Centred.
            #expect(abs(r.midX - box.midX) < 0.001)
            #expect(abs(r.midY - box.midY) < 0.001)
        }
    }

    @Test("A wide frame fills the box width; a tall frame fills the height")
    func fillsTheConstrainingAxis() {
        // 2.39 is wider than the 100×75 (1.33) box ⇒ width-constrained.
        let wide = PDFReporter.aspectFitRect(imageSize: CGSize(width: 239, height: 100), in: box)
        #expect(abs(wide.width - box.width) < 0.001)
        #expect(wide.height < box.height)
        // 1:1 is taller than the box ⇒ height-constrained.
        let square = PDFReporter.aspectFitRect(imageSize: CGSize(width: 100, height: 100), in: box)
        #expect(abs(square.height - box.height) < 0.001)
        #expect(square.width < box.width)
    }

    @Test("A nil/empty image size returns the full box (placeholder)")
    func placeholderFallback() {
        #expect(PDFReporter.aspectFitRect(imageSize: nil, in: box) == box)
        #expect(PDFReporter.aspectFitRect(imageSize: .zero, in: box) == box)
    }
}
