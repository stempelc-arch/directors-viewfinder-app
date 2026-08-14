//
//  ReviewParityTests.swift
//  DirectorsViewfinderTests
//
//  Locks the "same image everywhere" invariant: the frame the Review page shows
//  after a capture must match what the live viewfinder framed AND what the
//  gallery / PDF later render. The regression these guard against is a DOUBLE
//  GRADE — Review re-applying the film LUT to an image that already had the grade
//  baked in by the two-layer fast capture, which made Review look washed/shifted
//  versus the viewfinder.
//
//  Two layers of defence:
//   1. ReviewView.needsGradeReapply — the pure decision of WHETHER to re-grade.
//   2. CaptureRenderer — the gallery/PDF path returns the stored graded layer
//      AS-IS (no second LUT), so a Review that also shows it raw stays in sync.
//

import Testing
import UIKit
import CoreImage
import Foundation
@testable import DirectorsViewfinder

private func solidImage(_ size: CGSize = CGSize(width: 24, height: 24),
                        color: UIColor) -> UIImage {
    UIGraphicsImageRenderer(size: size).image { ctx in
        color.setFill(); ctx.fill(CGRect(origin: .zero, size: size))
    }
}

private func alphaValue(in image: UIImage, x: Int, y: Int) -> UInt8? {
    guard let cg = image.cgImage, x >= 0, y >= 0, x < cg.width, y < cg.height else { return nil }
    var buf = [UInt8](repeating: 0, count: cg.width * cg.height * 4)
    let cs = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(data: &buf, width: cg.width, height: cg.height,
                              bitsPerComponent: 8, bytesPerRow: cg.width * 4,
                              space: cs,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
        return nil
    }
    ctx.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
    return buf[(y * cg.width + x) * 4 + 3]
}

private func rgbaValue(in image: UIImage, x: Int, y: Int) -> (UInt8, UInt8, UInt8, UInt8)? {
    guard let cg = image.cgImage, x >= 0, y >= 0, x < cg.width, y < cg.height else { return nil }
    var buf = [UInt8](repeating: 0, count: cg.width * cg.height * 4)
    let cs = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(data: &buf, width: cg.width, height: cg.height,
                              bitsPerComponent: 8, bytesPerRow: cg.width * 4,
                              space: cs,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
        return nil
    }
    ctx.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
    let i = (y * cg.width + x) * 4
    return (buf[i], buf[i + 1], buf[i + 2], buf[i + 3])
}

// MARK: - Review: whether to re-apply the grade

@Suite("ReviewView – grade re-apply decision")
struct ReviewGradeDecisionTests {

    /// A two-layer fast capture carries the BAKED graded layer in `image`, so
    /// Review must NOT grade it again (that was the double-grade bug).
    @Test("Pre-graded (two-layer) payload is shown as-is — no re-grade")
    func preGradedPayloadIsNotRegraded() {
        let payload = ReviewPayload(
            image: solidImage(color: .red),
            originalFilename: "graded_x.jpg",
            lens: nil, focalLengthMM: 35, config: .default,
            latitude: nil, longitude: nil, headingDeg: nil,
            gradeLUTID: "ArriLogC3AWG3_Kodak2383.cube",
            gradedFilename: "graded_x.jpg",          // ← already-baked layer
            logFilename: "log_x.jpg"
        )
        #expect(ReviewView.needsGradeReapply(payload) == false)
    }

    /// A legacy / RAW capture hands Review the CLEAN master, so the stored grade
    /// must be applied for the on-screen preview.
    @Test("Legacy/RAW payload with a grade DOES re-apply for display")
    func cleanMasterWithGradeReapplies() {
        let payload = ReviewPayload(
            image: solidImage(color: .red),
            originalFilename: "clean.jpg",
            lens: nil, focalLengthMM: 35, config: .default,
            latitude: nil, longitude: nil, headingDeg: nil,
            gradeLUTID: "ArriLogC3AWG3_Kodak2383.cube",
            gradedFilename: nil                       // ← clean master
        )
        #expect(ReviewView.needsGradeReapply(payload) == true)
    }

    @Test("No grade never re-applies (clean or pre-graded)")
    func noGradeNeverReapplies() {
        let clean = ReviewPayload(
            image: solidImage(color: .red), originalFilename: "clean.jpg",
            lens: nil, focalLengthMM: 35, config: .default,
            latitude: nil, longitude: nil, headingDeg: nil,
            gradeLUTID: nil, gradedFilename: nil)
        #expect(ReviewView.needsGradeReapply(clean) == false)

        // none-id and empty are also "no grade".
        let noneID = ReviewPayload(
            image: solidImage(color: .red), originalFilename: "clean.jpg",
            lens: nil, focalLengthMM: 35, config: .default,
            latitude: nil, longitude: nil, headingDeg: nil,
            gradeLUTID: LUTLibrary.none.id, gradedFilename: nil)
        #expect(ReviewView.needsGradeReapply(noneID) == false)
    }
}

// MARK: - Review: aspect framing parity

@Suite("Review live image aspect framing")
struct ReviewAspectFramingTests {

    @Test("iPhone review image is cropped to the captured cinema aspect")
    func iphoneReviewImageUsesCapturedAspect() {
        let payload = ReviewPayload(
            image: solidImage(CGSize(width: 400, height: 300), color: .red),
            originalFilename: "graded.jpg",
            lens: nil, focalLengthMM: 35, config: .default,
            latitude: nil, longitude: nil, headingDeg: nil,
            gradedFilename: "graded.jpg",
            fovRatio: 1.0,
            captureAspectRatioID: "2.39"
        )

        let framed = ReviewView.framedReviewImage(payload.image, payload: payload)

        #expect(abs(Double(framed.size.width / framed.size.height) - 2.39) < 0.01)
        #expect(abs(ReviewView.reviewAspectRatio(for: payload) - 2.39) < 0.01)
    }

    @Test("Review trusts the captured aspect label when an older payload carries a stale default id")
    func reviewAspectFallsBackToLabelWhenIDIsStale() {
        let payload = ReviewPayload(
            image: solidImage(CGSize(width: 400, height: 300), color: .red),
            originalFilename: "graded.jpg",
            lens: nil, focalLengthMM: 35, config: .default,
            latitude: nil, longitude: nil, headingDeg: nil,
            gradedFilename: "graded.jpg",
            ovAspectLabel: "2.67:1",
            fovRatio: 1.0,
            captureAspectRatioID: "1.85"
        )

        let framed = ReviewView.framedReviewImage(payload.image, payload: payload)

        #expect(abs(ReviewView.reviewAspectRatio(for: payload) - 2.67) < 0.01)
        #expect(abs(Double(framed.size.width / framed.size.height) - 2.67) < 0.01)
    }

    @Test("Review overlay framing preserves transparent margins")
    func reviewOverlayFramingPreservesAlpha() throws {
        let overlay = solidImage(CGSize(width: 400, height: 300), color: .white)
        let payload = ReviewPayload(
            image: overlay,
            originalFilename: "graded.jpg",
            lens: nil, focalLengthMM: 35, config: .default,
            latitude: nil, longitude: nil, headingDeg: nil,
            gradedFilename: "graded.jpg",
            fovRatio: 2.0,
            captureAspectRatioID: "1.85"
        )

        let framed = ReviewView.framedReviewOverlay(overlay, payload: payload)
        let alphaAtLeftEdge = try #require(alphaValue(in: framed, x: 0, y: Int(framed.size.height / 2)))

        #expect(alphaAtLeftEdge == 0)
        #expect(abs(Double(framed.size.width / framed.size.height) - 1.85) < 0.01)
    }

    @Test("Review composite includes captured sun and stand-in overlays")
    func reviewCompositeDrawsMultipleCapturedOverlays() throws {
        let payload = ReviewPayload(
            image: solidImage(CGSize(width: 400, height: 300), color: .black),
            originalFilename: "graded.jpg",
            lens: nil, focalLengthMM: 35, config: .default,
            latitude: nil, longitude: nil, headingDeg: nil,
            gradedFilename: "graded.jpg",
            fovRatio: 1.0,
            captureAspectRatioID: "1.85"
        )

        let composite = ReviewView.framedReviewComposite(
            payload.image,
            overlays: [
                solidImage(CGSize(width: 400, height: 300), color: .red),
                solidImage(CGSize(width: 400, height: 300), color: .green)
            ],
            payload: payload
        )
        let center = try #require(rgbaValue(in: composite,
                                            x: Int(composite.size.width / 2),
                                            y: Int(composite.size.height / 2)))

        #expect(center.1 > 200)
        #expect(center.0 < 80)
        #expect(center.3 == 255)
    }

    @Test("iPad live review uses the same aspect resolver, including native anamorphic ids")
    func companionReviewAspectUsesAnamorphicResolver() {
        let capture = CompanionCaptureSnapshot(
            id: UUID(),
            projectID: UUID(),
            createdAt: Date(timeIntervalSince1970: 1_800_000_000),
            kind: "still",
            originalFilename: "still.heic",
            proxyFilename: nil,
            gradedFilename: "graded.heic",
            logFilename: nil,
            scene: "",
            shot: "",
            intExt: "",
            dayNight: "",
            directorNote: "",
            notes: "",
            lensName: "50mm",
            focalLengthMM: 50,
            lensSetName: "",
            locationName: "",
            latitude: nil,
            longitude: nil,
            gradeLUTID: nil,
            gradeCameraID: nil,
            captureAspectRatioID: "ana2.66",
            assetNames: ["graded.heic"]
        )
        let payload = ReviewPayload(
            image: solidImage(color: .red),
            originalFilename: "graded.heic",
            lens: nil, focalLengthMM: 50, config: .default,
            latitude: nil, longitude: nil, headingDeg: nil,
            captureAspectRatioID: "ana2.66"
        )

        #expect(abs(capture.displayAspectRatio - 2.66) < 0.01)
        #expect(abs(ReviewView.reviewAspectRatio(for: payload) - capture.displayAspectRatio) < 0.001)
    }
}

// MARK: - Gallery/PDF: the stored graded layer is final (no second grade)

@MainActor
@Suite("CaptureRenderer – two-layer graded layer is shown as-is")
struct CaptureRendererLayerParityTests {

    /// Renders a UIImage to raw RGBA8 bytes for exact pixel comparison.
    private func pixels(_ image: UIImage, _ size: CGSize) -> [UInt8] {
        let w = Int(size.width), h = Int(size.height)
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(data: &buf, width: w, height: h, bitsPerComponent: 8,
                            bytesPerRow: w * 4, space: cs,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        if let cg = image.cgImage {
            ctx?.draw(cg, in: CGRect(origin: .zero, size: size))
        }
        return buf
    }

    private func maxDiff(_ a: [UInt8], _ b: [UInt8]) -> Int {
        zip(a, b).map { abs(Int($0) - Int($1)) }.max() ?? 0
    }

    /// The crux: with a grade id present, CaptureRenderer must return the stored
    /// GRADED layer untouched — NOT run the film LUT over it again. If it ever
    /// re-grades, the bytes diverge from the source file and this fails.
    @Test("Grade-on returns the stored graded layer, not a re-graded one")
    func gradeOnReturnsStoredLayerUntouched() throws {
        let size = CGSize(width: 24, height: 24)
        // A mid-grey graded layer: a LUT applied on top would visibly move it.
        let gradedSource = solidImage(size, color: UIColor(white: 0.5, alpha: 1))
        let gradedName = try #require(CaptureStore.saveImage(gradedSource, prefix: "graded"))
        defer { try? FileManager.default.removeItem(at: CaptureStore.url(for: gradedName)) }

        let cap = Capture(originalFilename: gradedName,
                          gradeLUTID: "ArriLogC3AWG3_Kodak2383.cube")
        cap.gradedFilename = gradedName     // two-layer fast capture marker

        let rendered = try #require(CaptureRenderer.render(cap, layers: .all))
        // JPEG is lossy, so allow a small tolerance — but a re-applied film LUT
        // would move a mid-grey by far more than this.
        #expect(maxDiff(pixels(rendered, size), pixels(gradedSource, size)) <= 12)
    }

    /// Grade-off must surface the LOG layer (the under-the-LUT reference), proving
    /// the two layers are independently selectable — same toggle the gallery uses.
    @Test("Grade-off returns the stored log layer")
    func gradeOffReturnsLogLayer() throws {
        let size = CGSize(width: 24, height: 24)
        let gradedSource = solidImage(size, color: .red)
        let logSource    = solidImage(size, color: .blue)
        let gradedName = try #require(CaptureStore.saveImage(gradedSource, prefix: "graded"))
        let logName    = try #require(CaptureStore.saveImage(logSource, prefix: "log"))
        defer {
            try? FileManager.default.removeItem(at: CaptureStore.url(for: gradedName))
            try? FileManager.default.removeItem(at: CaptureStore.url(for: logName))
        }

        let cap = Capture(originalFilename: gradedName,
                          gradeLUTID: "ArriLogC3AWG3_Kodak2383.cube")
        cap.gradedFilename = gradedName
        cap.logFilename = logName

        let on  = try #require(CaptureRenderer.render(cap, layers: .all))
        let off = try #require(CaptureRenderer.render(cap, layers: .clean))
        // Grade-on ≈ red graded layer; grade-off ≈ blue log layer. They differ.
        #expect(maxDiff(pixels(on, size), pixels(gradedSource, size)) <= 12)
        #expect(maxDiff(pixels(off, size), pixels(logSource, size)) <= 12)
        #expect(maxDiff(pixels(on, size), pixels(off, size)) > 50)
    }
}
