//
//  RAWCaptureTests.swift
//  DirectorsViewfinderTests
//
//  Covers v1 RAW capture: DNG-master detection, graceful RAW development of bad
//  data, the render-time layer fields on Capture (bars + metadata stored, not
//  baked), and CaptureRenderer's layer/aspect/metadata reconstruction.
//

import Testing
import UIKit
import CoreImage
@testable import DirectorsViewfinder

private func rawTestImage(_ size: CGSize = CGSize(width: 400, height: 300),
                          color: UIColor = .red) -> UIImage {
    UIGraphicsImageRenderer(size: size).image { ctx in
        color.setFill()
        ctx.fill(CGRect(origin: .zero, size: size))
    }
}

// MARK: - RAW master detection

@Suite("CaptureStore – RAW detection")
struct RAWDetectionTests {

    @Test("DNG filenames are recognized as RAW")
    func dngIsRaw() {
        #expect(CaptureStore.isRAW("still_ABC.dng"))
        #expect(CaptureStore.isRAW("STILL.DNG"))   // case-insensitive
    }

    @Test("JPEG / nil are not RAW")
    func othersNotRaw() {
        #expect(!CaptureStore.isRAW("still_ABC.jpg"))
        #expect(!CaptureStore.isRAW(nil))
        #expect(!CaptureStore.isRAW(""))
    }
}

// MARK: - RAW development robustness

@Suite("RAWDeveloper – bad input")
struct RAWDeveloperTests {

    /// Garbage produces nothing USABLE: CIRAWFilter may hand back a non-nil
    /// CIImage with an EMPTY extent rather than nil, but it can never be
    /// rasterized to a UIImage. Assert "no usable image", not strictly nil.
    private func isUnusable(_ ci: CIImage?) -> Bool {
        guard let ci else { return true }
        return ci.extent.isEmpty || ci.extent.isInfinite || ci.extent.width == 0
    }

    @Test("Garbage bytes don't crash and produce no usable image")
    func garbageReturnsNil() {
        let junk = Data([0x00, 0x01, 0x02, 0x03, 0x04, 0x05])
        #expect(isUnusable(RAWDeveloper.developCIImage(from: junk)))
        #expect(RAWDeveloper.developUIImage(from: junk) == nil)
    }

    @Test("Empty data returns nil")
    func emptyReturnsNil() {
        #expect(RAWDeveloper.developUIImage(from: Data()) == nil)
    }

    @Test("Develop accepts a white-balance kelvin without crashing (bad input → no usable image)")
    func acceptsWhiteBalance() {
        let junk = Data([0x00, 0x01, 0x02, 0x03])
        // The WB-aware overloads must exist and degrade gracefully on bad data.
        #expect(isUnusable(RAWDeveloper.developCIImage(from: junk, whiteBalanceKelvin: 5600)))
        #expect(isUnusable(RAWDeveloper.developCIImage(from: junk, whiteBalanceKelvin: nil)))
        #expect(RAWDeveloper.developUIImage(from: junk, whiteBalanceKelvin: 3200) == nil)
    }
}

// MARK: - Render-time layer fields on Capture

@Suite("Capture – render-time layers")
struct CaptureRenderLayerTests {

    @Test("Defaults are no-bars, no-metadata (pre-RAW captures unchanged)")
    func sensibleDefaults() {
        let cap = Capture(originalFilename: "shot.dng")
        #expect(cap.fovRatio == 1.0)
        #expect(cap.metadataOverlayEnabled == false)
        #expect(cap.captureAspectRatioID == "1.85")
    }

    @Test("Stored render-layer fields round-trip")
    func roundTrip() {
        let cap = Capture(originalFilename: "shot.dng")
        cap.fovRatio = 1.6
        cap.captureAspectRatioID = "2.39"
        cap.metadataOverlayEnabled = true
        cap.ovCameraName = "ARRI ALEXA Mini LF"
        cap.ovFormatName = "LF Open Gate"
        cap.ovAspectLabel = "2.39:1"
        #expect(cap.fovRatio == 1.6)
        #expect(cap.captureAspectRatioID == "2.39")
        #expect(cap.metadataOverlayEnabled)
        #expect(cap.ovCameraName == "ARRI ALEXA Mini LF")
    }
}

// MARK: - CaptureRenderer layer logic

@MainActor
@Suite("CaptureRenderer – layers & reconstruction")
struct CaptureRendererTests {

    @Test("Aspect id resolves back to the right AspectRatio (fallback to standard)")
    func aspectResolution() {
        let cap = Capture(originalFilename: "s.dng")
        cap.captureAspectRatioID = "2.39"
        #expect(CaptureRenderer.aspectRatio(for: cap).id == "2.39")

        cap.captureAspectRatioID = "nonexistent"
        #expect(CaptureRenderer.aspectRatio(for: cap).id == AspectRatio.standard.id)
    }

    @Test("metadataInfo reconstructs the burned fields from the capture")
    func metadataReconstruction() {
        let cap = Capture(originalFilename: "s.dng",
                          lensName: "50mm",
                          focalLengthMM: 50,
                          scene: "12", shot: "A",
                          slateProduction: "My Film",
                          slateDirector: "Jane", slateDp: "Sam")
        cap.ovCameraName = "VENICE 2"
        cap.ovFormatName = "6K 3:2"
        cap.ovAspectLabel = "1.85:1"

        let info = CaptureRenderer.metadataInfo(for: cap)
        #expect(info.cameraName == "VENICE 2")
        #expect(info.formatName == "6K 3:2")
        #expect(info.aspectRatio == "1.85:1")
        #expect(info.focalLengthMM == 50)
        #expect(info.lensName == "50mm")
        #expect(info.slateScene == "12")
        #expect(info.slateProduction == "My Film")
        #expect(info.slateDirector == "Jane")
    }

    @Test("Layers presets express the intended on/off combinations")
    func layerPresets() {
        #expect(CaptureRenderer.Layers.all.grade)
        #expect(CaptureRenderer.Layers.all.bars)
        #expect(CaptureRenderer.Layers.all.metadata)

        #expect(!CaptureRenderer.Layers.clean.grade)
        #expect(!CaptureRenderer.Layers.clean.bars)
        #expect(!CaptureRenderer.Layers.clean.metadata)

        #expect(CaptureRenderer.Layers.gradedOnly.grade)
        #expect(!CaptureRenderer.Layers.gradedOnly.bars)
        #expect(!CaptureRenderer.Layers.gradedOnly.metadata)
    }

    @Test("render returns nil when the master file is missing")
    func missingMasterIsNil() {
        let cap = Capture(originalFilename: "does_not_exist_on_disk.dng")
        #expect(CaptureRenderer.render(cap) == nil)
    }

    @Test("render always applies the stored cinema aspect")
    func renderAppliesStoredCinemaAspect() throws {
        let source = rawTestImage(CGSize(width: 400, height: 300), color: .red)
        let name = try #require(CaptureStore.saveImage(source, prefix: "aspect"))
        defer { try? FileManager.default.removeItem(at: CaptureStore.url(for: name)) }

        let cap = Capture(originalFilename: name)
        cap.captureAspectRatioID = "2.39"

        let rendered = try #require(CaptureRenderer.render(cap))

        #expect(abs(Double(rendered.size.width / rendered.size.height) - 2.39) < 0.01)
    }

    @Test("render uses the captured aspect label when the stored id is stale")
    func renderFallsBackToCapturedAspectLabel() throws {
        let source = rawTestImage(CGSize(width: 400, height: 300), color: .red)
        let name = try #require(CaptureStore.saveImage(source, prefix: "aspect_label"))
        defer { try? FileManager.default.removeItem(at: CaptureStore.url(for: name)) }

        let cap = Capture(originalFilename: name)
        cap.captureAspectRatioID = "1.85"
        cap.ovAspectLabel = "2.67:1"

        let rendered = try #require(CaptureRenderer.render(cap))

        #expect(abs(Double(rendered.size.width / rendered.size.height) - 2.67) < 0.01)
        #expect(CaptureRenderer.thumbRequest(for: cap).aspectID == "ana2.67")
    }

    @Test("thumbnail cache keys include framing metadata")
    func thumbnailCacheIncludesFramingMetadata() throws {
        let source = rawTestImage(CGSize(width: 400, height: 300), color: .red)
        let name = try #require(CaptureStore.saveImage(source, prefix: "thumb_aspect"))
        defer { try? FileManager.default.removeItem(at: CaptureStore.url(for: name)) }

        let cap = Capture(originalFilename: name)
        cap.captureAspectRatioID = "2.39"
        let first = try #require(CaptureRenderer.thumbnail(for: cap, maxDimension: 400))

        cap.captureAspectRatioID = "1.85"
        let second = try #require(CaptureRenderer.thumbnail(for: cap, maxDimension: 400))

        #expect(abs(Double(first.size.width / first.size.height) - 2.39) < 0.01)
        #expect(abs(Double(second.size.width / second.size.height) - 1.85) < 0.01)
    }

    @Test("thumb request carries FOV and aspect for every async thumbnail surface")
    func thumbRequestCarriesFraming() {
        let cap = Capture(originalFilename: "shot.jpg")
        cap.fovRatio = 1.75
        cap.captureAspectRatioID = "2.39"

        let req = CaptureRenderer.thumbRequest(for: cap)

        #expect(req.fovRatio == 1.75)
        #expect(req.aspectID == "2.39")
    }
}

// MARK: - Capture rotation angle (orientation fix)

@Suite("CameraManager – capture rotation angle")
struct CaptureRotationTests {

    @Test("Each device orientation maps to the AVFoundation angle the preview uses")
    func mapping() {
        #expect(CameraManager.rotationAngle(for: .portrait) == 90)
        #expect(CameraManager.rotationAngle(for: .portraitUpsideDown) == 270)
        #expect(CameraManager.rotationAngle(for: .landscapeLeft) == 0)
        #expect(CameraManager.rotationAngle(for: .landscapeRight) == 180)
    }

    @Test("The two landscape orientations differ (the bug: both were forced to 90)")
    func landscapesDiffer() {
        // Previously the capture hardcoded 90 regardless of how the phone was
        // held, so landscapeLeft and landscapeRight came out rotated relative to
        // each other. They must map to distinct angles.
        #expect(CameraManager.rotationAngle(for: .landscapeLeft)
                != CameraManager.rotationAngle(for: .landscapeRight))
    }

    @Test("Flat / unknown falls back to a valid landscape angle")
    func flatFallback() {
        #expect(CameraManager.rotationAngle(for: .faceUp) == 0)
        #expect(CameraManager.rotationAngle(for: .unknown) == 0)
    }
}
