//
//  FOVEngineTests.swift
//  DirectorsViewfinderTests
//
//  Verifies the field-of-view math: cinema HFOV, the iPhone zoom-factor
//  derivation (tooWide / clamped / normal), anamorphic squeeze, the on-screen
//  crop rect, and the integrity of the bundled camera library.
//

import Testing
import CoreGraphics
@testable import DirectorsViewfinder

private func deg2rad(_ d: Double) -> Double { d * .pi / 180 }

// A deterministic stand-in for the real device camera so tests never touch
// AVCaptureDevice. Models a typical triple-camera iPhone:
//   • 1× wide ≈ 73.7° HFOV
//   • ultra-wide reachable at 0.5× (minZoom)
//   • up to 15× digital zoom (maxZoom)
private let testPhone = FOVEngine.iPhoneCamera(hFOVDeg: 73.7, maxZoom: 15.0, minZoom: 0.5)

@Suite("FOVEngine – cinema HFOV")
struct CinemaHFOVTests {

    private func format(width: Double, height: Double = 13.37, squeeze: Double = 1.0) -> RecordingFormat {
        RecordingFormat(id: "test", name: "Test", activeWidthMM: width,
                        activeHeightMM: height, squeeze: squeeze)
    }

    @Test("A 50mm on a 24.89mm-wide S35 window is ~28°")
    func standardLens() {
        let fmt = format(width: 24.89)
        let hfov = FOVEngine.cinemaCameraHFOV(format: fmt, focalLengthMM: 50, aspectRatio: .standard)
        // 2·atan(24.89 / (2·50)) = 27.95°
        #expect(abs(hfov - 27.95) < 0.05)
    }

    @Test("Wider sensor → wider FOV at the same focal length")
    func widerSensorWidensFOV() {
        let narrow = FOVEngine.cinemaCameraHFOV(format: format(width: 24.89), focalLengthMM: 35, aspectRatio: .standard)
        let wide   = FOVEngine.cinemaCameraHFOV(format: format(width: 36.70), focalLengthMM: 35, aspectRatio: .standard)
        #expect(wide > narrow)
    }

    @Test("Longer focal length → narrower FOV")
    func longerLensNarrowsFOV() {
        let fmt = format(width: 24.89)
        let wide   = FOVEngine.cinemaCameraHFOV(format: fmt, focalLengthMM: 18, aspectRatio: .standard)
        let narrow = FOVEngine.cinemaCameraHFOV(format: fmt, focalLengthMM: 135, aspectRatio: .standard)
        #expect(wide > narrow)
    }

    @Test("Anamorphic squeeze widens horizontal FOV vs spherical")
    func anamorphicSqueezeWidens() {
        let spherical = FOVEngine.cinemaCameraHFOV(format: format(width: 24.89, squeeze: 1.0), focalLengthMM: 40, aspectRatio: .standard)
        let ana2x     = FOVEngine.cinemaCameraHFOV(format: format(width: 24.89, squeeze: 2.0), focalLengthMM: 40, aspectRatio: .standard)
        #expect(ana2x > spherical)
        // 2× squeeze should behave like a 2× wider effective sensor.
        let doubleWidth = FOVEngine.cinemaCameraHFOV(format: format(width: 49.78, squeeze: 1.0), focalLengthMM: 40, aspectRatio: .standard)
        #expect(abs(ana2x - doubleWidth) < 0.001)
    }
}

@Suite("FOVEngine – zoom state")
struct ZoomStateTests {

    @Test("A narrow cinema FOV needs zoom-in (factor > 1, not tooWide)")
    func narrowFOVZoomsIn() {
        // Cinema HFOV of 20° is narrower than the phone's 73.7° → must zoom in.
        let s = FOVEngine.zoomState(cinemaCameraHFOVDeg: 20, iphoneCamera: testPhone)
        #expect(s.factor > 1.0)
        #expect(!s.tooWide)
        #expect(!s.clamped)
    }

    @Test("Matching FOV yields ~1× factor")
    func matchingFOVisUnity() {
        let s = FOVEngine.zoomState(cinemaCameraHFOVDeg: 73.7, iphoneCamera: testPhone)
        #expect(abs(s.factor - 1.0) < 0.02)
        #expect(!s.tooWide)
        #expect(!s.clamped)
    }

    @Test("FOV wider than the ultra-wide lens flags tooWide")
    func ultraWideFOVisTooWide() {
        // 120° cinema FOV exceeds even the 0.5× ultra-wide → tooWide.
        let s = FOVEngine.zoomState(cinemaCameraHFOVDeg: 120, iphoneCamera: testPhone)
        #expect(s.tooWide)
        #expect(s.factor == testPhone.minZoom)   // clamped to widest the phone can do
    }

    @Test("18–28mm range that needs 0.5–0.9× is NOT tooWide (ultra-wide covers it)")
    func moderatelyWideNotTooWide() {
        // Choose a cinema HFOV that lands between 1× and the 0.5× ultra-wide.
        // tan(half)/tan(cinemaHalf) ≈ 0.7 → not below minZoom 0.5 → not tooWide.
        let phoneHalf = deg2rad(73.7) / 2
        // pick cinemaHalf so raw == 0.7
        let cinemaHalf = atan(tan(phoneHalf) / 0.7)
        let cinemaHFOV = cinemaHalf * 2 * 180 / .pi
        let s = FOVEngine.zoomState(cinemaCameraHFOVDeg: cinemaHFOV, iphoneCamera: testPhone)
        #expect(!s.tooWide)
        #expect(abs(s.factor - 0.7) < 0.02)
    }

    @Test("Extremely narrow FOV is clamped to maxZoom with overscale > 1")
    func veryNarrowIsClamped() {
        // 1° cinema FOV would need a huge zoom → clamp at 15×.
        let s = FOVEngine.zoomState(cinemaCameraHFOVDeg: 1.0, iphoneCamera: testPhone)
        #expect(s.clamped)
        #expect(s.factor == testPhone.maxZoom)
        #expect(s.overscaleRatio > 1.0)
    }

    @Test("Legacy tuple API agrees with zoomState")
    func legacyTupleMatches() {
        let s = FOVEngine.zoomState(cinemaCameraHFOVDeg: 30, iphoneCamera: testPhone)
        let t = FOVEngine.requiredZoomFactor(cinemaCameraHFOVDeg: 30, iphoneCamera: testPhone)
        #expect(s.factor == t.factor)
        #expect(s.tooWide == t.tooWide)
        #expect(s.clamped == t.clamped)
    }
}

@Suite("FOVEngine – crop rect")
struct CropRectTests {

    @Test("Cinema ratio wider than screen → letterbox (bars top & bottom)")
    func widerThanScreenLetterboxes() {
        let screen = CGSize(width: 800, height: 600) // 1.33 screen
        let scope = AspectRatio.all.first { $0.id == "2.39" }!
        let rect = FOVEngine.cropRect(for: scope, in: screen)
        #expect(rect.width == 800)               // fills width
        #expect(rect.height < 600)               // shorter than screen
        #expect(rect.minY > 0)                   // pushed down → bars top/bottom
        #expect(abs(rect.width / rect.height - scope.ratio) < 0.01)
    }

    @Test("Cinema ratio narrower than screen → pillarbox (bars left & right)")
    func narrowerThanScreenPillarboxes() {
        let screen = CGSize(width: 1000, height: 400) // 2.5 screen
        let academy = AspectRatio.all.first { $0.id == "1.33" }!
        let rect = FOVEngine.cropRect(for: academy, in: screen)
        #expect(rect.height == 400)              // fills height
        #expect(rect.width < 1000)               // narrower than screen
        #expect(rect.minX > 0)                   // bars left/right
    }

    @Test("Near-matching ratios fill the whole screen")
    func matchingRatioFillsScreen() {
        let screen = CGSize(width: 1920, height: 1080) // 1.78
        let hd = AspectRatio.all.first { $0.id == "1.78" }!
        let rect = FOVEngine.cropRect(for: hd, in: screen)
        #expect(rect == CGRect(origin: .zero, size: screen))
    }

    @Test("Zero-size screen is handled gracefully")
    func zeroScreenIsSafe() {
        let rect = FOVEngine.cropRect(for: .standard, in: .zero)
        #expect(rect.width == 0)
        #expect(rect.height == 0)
    }
}

@Suite("Camera library integrity")
struct CameraLibraryTests {

    @Test("Library is non-empty and IDs are unique")
    func uniqueCameraIDs() {
        let all = CinemaLibrary.all
        #expect(!all.isEmpty)
        let ids = all.map(\.id)
        #expect(Set(ids).count == ids.count)
    }

    @Test("Every camera has at least one recording format")
    func everyCameraHasFormats() {
        for cam in CinemaLibrary.all {
            #expect(!cam.formats.isEmpty, "\(cam.displayName) has no formats")
        }
    }

    @Test("All sensor + active-area dimensions are positive")
    func positiveDimensions() {
        for cam in CinemaLibrary.all {
            #expect(cam.fullSensorWidthMM > 0)
            #expect(cam.fullSensorHeightMM > 0)
            for fmt in cam.formats {
                #expect(fmt.activeWidthMM > 0, "\(cam.displayName)/\(fmt.name) width")
                #expect(fmt.activeHeightMM > 0, "\(cam.displayName)/\(fmt.name) height")
                #expect(fmt.squeeze >= 1.0, "\(cam.displayName)/\(fmt.name) squeeze")
            }
        }
    }

    @Test("nativeFormat never crashes and returns a real format")
    func nativeFormatResolves() {
        for cam in CinemaLibrary.all {
            let native = cam.nativeFormat
            #expect(cam.formats.contains(where: { $0.id == native.id }))
        }
    }

    @Test("Aspect ratios expose a positive ratio and a category")
    func aspectRatiosWellFormed() {
        for ar in AspectRatio.all {
            #expect(ar.ratio > 0)
            #expect(!ar.category.isEmpty)
        }
    }
}
