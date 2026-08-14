//
//  CapturePipelineTests.swift
//  DirectorsViewfinderTests
//
//  Covers the capture → save → report chain that doesn't need a live camera:
//  CaptureStore disk round-trips, CaptureConfig defaults, BarsRenderer geometry,
//  and PDFReporter producing a valid PDF from synthetic project + captures.
//

import Testing
import UIKit
import PDFKit
import Foundation
@testable import DirectorsViewfinder

/// A small solid-colour UIImage for save/render tests.
private func solidImage(_ size: CGSize, color: UIColor = .red) -> UIImage {
    let r = UIGraphicsImageRenderer(size: size)
    return r.image { ctx in
        color.setFill()
        ctx.fill(CGRect(origin: .zero, size: size))
    }
}

@Suite("CaptureStore – disk round-trips")
struct CaptureStoreTests {

    @Test("saveImage writes a JPEG and image(named:) reads it back")
    func saveAndReloadImage() throws {
        let name = try #require(CaptureStore.saveImage(solidImage(CGSize(width: 64, height: 48))))
        #expect(name.hasPrefix("still_"))
        #expect(name.hasSuffix(".jpg"))

        let reloaded = CaptureStore.image(named: name)
        #expect(reloaded != nil)
        // JPEG is lossy; dimensions must survive even if pixels don't exactly.
        #expect(reloaded?.size.width ?? 0 > 0)

        // Cleanup so the test is repeatable.
        try? FileManager.default.removeItem(at: CaptureStore.url(for: name))
    }

    @Test("A custom prefix is honoured in the filename")
    func customPrefix() throws {
        let name = try #require(CaptureStore.saveImage(solidImage(CGSize(width: 8, height: 8)),
                                                       prefix: "ref"))
        #expect(name.hasPrefix("ref_"))
        try? FileManager.default.removeItem(at: CaptureStore.url(for: name))
    }

    @Test("Each save produces a unique filename")
    func uniqueFilenames() throws {
        let img = solidImage(CGSize(width: 8, height: 8))
        let a = try #require(CaptureStore.saveImage(img))
        let b = try #require(CaptureStore.saveImage(img))
        #expect(a != b)
        try? FileManager.default.removeItem(at: CaptureStore.url(for: a))
        try? FileManager.default.removeItem(at: CaptureStore.url(for: b))
    }

    @Test("storeVideo moves a temp file into the Captures folder")
    func storeVideoMovesFile() throws {
        // Create a fake temp "video" file.
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).appendingPathExtension("mov")
        try Data("fake-clip".utf8).write(to: tmp)

        let name = try #require(CaptureStore.storeVideo(from: tmp))
        #expect(name.hasPrefix("clip_"))
        #expect(name.hasSuffix(".mov"))
        // Source moved (no longer at temp), dest exists.
        #expect(!FileManager.default.fileExists(atPath: tmp.path))
        #expect(FileManager.default.fileExists(atPath: CaptureStore.url(for: name).path))

        try? FileManager.default.removeItem(at: CaptureStore.url(for: name))
    }

    @Test("image(named:) returns nil for a missing file")
    func missingImageIsNil() {
        #expect(CaptureStore.image(named: "does_not_exist.jpg") == nil)
    }

    @Test("The Captures directory is created on demand")
    func capturesDirExists() {
        let dir = CaptureStore.capturesDir
        var isDir: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: dir.path, isDirectory: &isDir))
        #expect(isDir.boolValue)
    }
}

@Suite("CaptureConfig defaults")
struct CaptureConfigTests {

    @Test("Default config is reference-still only")
    func defaults() {
        let c = CaptureConfig.default
        #expect(c.referenceStill)
        #expect(!c.metadataOverlay)
        #expect(!c.applyLUT)
        #expect(!c.scopeOverlay)
    }

    @Test("CaptureConfig is Equatable")
    func equatable() {
        #expect(CaptureConfig.default == CaptureConfig())
        var modified = CaptureConfig()
        modified.applyLUT = true
        #expect(modified != CaptureConfig.default)
    }
}

@MainActor
@Suite("BarsRenderer – cinema bar compositing")
struct BarsRendererTests {

    @Test("fovRatio ≤ 1 returns the original image untouched")
    func noBarsWhenRatioLeOne() {
        let img = solidImage(CGSize(width: 100, height: 100))
        let out = BarsRenderer.composite(image: img, fovRatio: 1.0, aspectRatio: .standard)
        #expect(out.size == img.size)
        // Passthrough: identity-ish (same object dimensions, no scaling).
        #expect(out.size.width == 100)
    }

    @Test("fovRatio > 1 keeps the canvas size but insets the image")
    func barsPreserveCanvasSize() {
        let img = solidImage(CGSize(width: 200, height: 200))
        let out = BarsRenderer.composite(image: img, fovRatio: 2.0, aspectRatio: .standard)
        // Canvas matches source dimensions; the phone image is shrunk inside it.
        #expect(out.size == img.size)
    }

    @Test("Bars render adds black border: corner is dark, centre keeps the image")
    func barsCornerBlackCentreImage() {
        // At fovRatio 4 the red image is inset to ~1/4 width, centred, on black.
        // Corner (2,2) lands in the black border; centre stays red.
        let img = solidImage(CGSize(width: 100, height: 100), color: .red)
        let out = BarsRenderer.composite(image: img, fovRatio: 4.0, aspectRatio: .standard)
        let corner = out.pixelColor(at: CGPoint(x: 2, y: 2))
        let centre = out.pixelColor(at: CGPoint(x: 50, y: 50))
        #expect(corner.r < 0.2)                 // border is black
        #expect(centre.r > 0.6)                 // centre is still red
    }
}

@MainActor
@Suite("PDFReporter – report generation")
struct PDFReporterTests {

    /// Builds an in-memory project + N captures (no ModelContext needed for the
    /// pure render path; PDFReporter only reads properties).
    private func makeProjectAndCaptures(count: Int) -> (Project, [Capture]) {
        let project = Project(name: "Test Production", director: "A. Director", dp: "B. Shooter")
        var caps: [Capture] = []
        for i in 0..<count {
            let c = Capture(originalFilename: "missing_\(i).jpg",  // image absent → text-only block
                            lensName: "50mm", focalLengthMM: 50,
                            sceneLabel: "Scene \(i + 1)",
                            scene: "\(i + 1)", shot: "A")
            caps.append(c)
        }
        return (project, caps)
    }

    @Test("Generates a non-empty, openable PDF")
    func generatesValidPDF() throws {
        let (project, caps) = makeProjectAndCaptures(count: 3)
        let config = PDFReportConfig(project: project, captures: caps,
                                     orientation: .portrait, capturesPerPage: 4,
                                     layerState: LayerState())
        let url = try #require(PDFReporter.generate(config: config))
        defer { try? FileManager.default.removeItem(at: url) }

        #expect(url.pathExtension == "pdf")
        let doc = try #require(PDFDocument(url: url))
        // Cover + table of contents + at least one capture page.
        #expect(doc.pageCount >= 3)

        // PDF metadata carries the project name as title.
        let title = doc.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String
        #expect(title == "Test Production")
    }

    @Test("One-per-page report has at least a page per capture (plus cover + index)")
    func onePerPageGivesAPagePerCapture() throws {
        // The report layout is fixed: landscape, ONE shot per page. So an N-capture
        // report must have AT LEAST N pages, plus the cover + shot-index pages.
        // (A single shot block can spill onto a second physical page when its
        // content is tall, so we assert a lower bound rather than an exact count.)
        let (project, caps) = makeProjectAndCaptures(count: 5)
        let url = try #require(PDFReporter.generate(
            config: PDFReportConfig(project: project, captures: caps,
                                    orientation: .landscape, capturesPerPage: 1,
                                    layerState: LayerState())))
        defer { try? FileManager.default.removeItem(at: url) }
        let pages = PDFDocument(url: url)?.pageCount ?? 0
        // cover (1) + shot index (≥1) + one shot page per capture (≥5) → ≥ 7.
        #expect(pages >= caps.count + 2)
    }

    @Test("An empty capture list still produces a cover + TOC")
    func emptyCapturesStillRenders() throws {
        let project = Project(name: "Empty Reel")
        let url = try #require(PDFReporter.generate(
            config: PDFReportConfig(project: project, captures: [],
                                    orientation: .portrait, capturesPerPage: 4,
                                    layerState: LayerState())))
        defer { try? FileManager.default.removeItem(at: url) }
        let pages = PDFDocument(url: url)?.pageCount ?? 0
        #expect(pages >= 2)   // cover + table of contents
    }

    @Test("Report renders with the grade layer both on and off")
    func gradeLayerOptionRenders() throws {
        let (project, caps) = makeProjectAndCaptures(count: 2)
        // Give a capture a grade id so the applyGrade path executes.
        caps[0].gradeLUTID = "Warm_Film.cube"

        for apply in [true, false] {
            let url = try #require(PDFReporter.generate(
                config: PDFReportConfig(project: project, captures: caps,
                                        orientation: .portrait, capturesPerPage: 4,
                                        layerState: LayerState(), applyGrade: apply)))
            defer { try? FileManager.default.removeItem(at: url) }
            #expect((PDFDocument(url: url)?.pageCount ?? 0) >= 3)
        }
    }
}

// MARK: - Test helpers

private extension UIImage {
    /// Samples the colour at a point (in points). Returns (r,g,b,a) in 0…1.
    func pixelColor(at point: CGPoint) -> (r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat) {
        guard let cg = cgImage else { return (0, 0, 0, 0) }
        let px = Int(point.x * scale)
        let py = Int(point.y * scale)
        guard px >= 0, py >= 0, px < cg.width, py < cg.height else { return (0, 0, 0, 0) }
        var pixel: [UInt8] = [0, 0, 0, 0]
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8,
                                  bytesPerRow: 4, space: cs,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            return (0, 0, 0, 0)
        }
        ctx.draw(cg, in: CGRect(x: -CGFloat(px), y: -CGFloat(cg.height - 1 - py),
                                width: CGFloat(cg.width), height: CGFloat(cg.height)))
        return (CGFloat(pixel[0]) / 255, CGFloat(pixel[1]) / 255,
                CGFloat(pixel[2]) / 255, CGFloat(pixel[3]) / 255)
    }
}

// MARK: - Sky-position graphic mapping

@Suite("PDFReporter – sky dome point mapping")
struct SkyDomeTests {

    private let rect = CGRect(x: 0, y: 0, width: 200, height: 100)

    @Test("Azimuth spreads across the width (N=left edge, S=centre, W=3/4)")
    func azimuthAcrossWidth() {
        let n = PDFReporter.skyDomePoint(azimuth: 0,   altitude: 0, in: rect)
        let s = PDFReporter.skyDomePoint(azimuth: 180, altitude: 0, in: rect)
        let w = PDFReporter.skyDomePoint(azimuth: 270, altitude: 0, in: rect)
        #expect(abs(n.x - 0) < 0.5)
        #expect(abs(s.x - 100) < 0.5)
        #expect(abs(w.x - 150) < 0.5)
    }

    @Test("The dot rides the dome ARC: peaks toward S (az 180), low at the ends")
    func dotOnArc() {
        // The dot's height now follows the arc by AZIMUTH (the arc is the sky
        // path), peaking at azimuth 180° (S, mid-width) and near the horizon at
        // the N/edge ends — not on a separate altitude scale.
        let s    = PDFReporter.skyDomePoint(azimuth: 180, altitude: 5, in: rect)  // mid-width, arc peak
        let east = PDFReporter.skyDomePoint(azimuth: 90,  altitude: 5, in: rect)  // quarter-width
        let near = PDFReporter.skyDomePoint(azimuth: 10,  altitude: 5, in: rect)  // near N end
        #expect(s.y < east.y)        // S is higher up the arc than E
        #expect(east.y < near.y)     // E higher than the near-N end
        #expect(s.y >= rect.minY)    // stays within the rect
    }

    @Test("Azimuth at the ends sits near the horizon line")
    func endsNearHorizon() {
        let horizonY = rect.maxY - 14
        let n = PDFReporter.skyDomePoint(azimuth: 0, altitude: 0, in: rect)
        #expect(abs(n.y - horizonY) < 1)   // arc meets the horizon at the N end
    }

    @Test("Azimuth wraps (360° == 0°, negatives normalized)")
    func azimuthWraps() {
        let a = PDFReporter.skyDomePoint(azimuth: 360, altitude: 0, in: rect)
        let b = PDFReporter.skyDomePoint(azimuth: 0,   altitude: 0, in: rect)
        #expect(abs(a.x - b.x) < 0.5)
        let neg = PDFReporter.skyDomePoint(azimuth: -90, altitude: 0, in: rect)
        let pos = PDFReporter.skyDomePoint(azimuth: 270, altitude: 0, in: rect)
        #expect(abs(neg.x - pos.x) < 0.5)
    }
}

// MARK: - Report metadata formatters

@Suite("PDFReporter – tilt / roll / squeeze formatting")
struct ReportMetaFormatTests {

    @Test("Tilt: up / down / level / nil")
    func tilt() {
        #expect(PDFReporter.formatTilt(nil) == "—")
        #expect(PDFReporter.formatTilt(0) == "Level")
        #expect(PDFReporter.formatTilt(1) == "Level")        // within 2° deadband
        #expect(PDFReporter.formatTilt(12) == "+12° up")
        #expect(PDFReporter.formatTilt(-8) == "8° down")
    }

    @Test("Dutch roll: level / L / R / nil")
    func roll() {
        #expect(PDFReporter.formatRoll(nil) == "—")
        #expect(PDFReporter.formatRoll(1) == "Level")
        #expect(PDFReporter.formatRoll(-2) == "Level")
        // Positive roll = clockwise tilt → frame leans right (R); negative → left (L).
        #expect(PDFReporter.formatRoll(5) == "5° R")
        #expect(PDFReporter.formatRoll(-7) == "7° L")
    }

    @Test("Squeeze: spherical vs anamorphic factors")
    func squeeze() {
        #expect(PDFReporter.formatSqueeze(1.0) == "Spherical")
        #expect(PDFReporter.formatSqueeze(2.0) == "2×")
        #expect(PDFReporter.formatSqueeze(1.33) == "1.3×")
    }
}

@Suite("PDFReporter – sun reference date")
struct SunReferenceDateTests {

    @Test("Uses the sun-finder target time when set")
    func usesTargetTime() {
        let planned = Date(timeIntervalSince1970: 1_700_000_000)   // some golden hour
        let c = Capture(originalFilename: "s.jpg")
        c.sunFinderDate = planned
        #expect(PDFReporter.sunReferenceDate(for: c) == planned)
    }

    @Test("Falls back to the capture timestamp when no target time")
    func fallsBackToCreatedAt() {
        let shot = Date(timeIntervalSince1970: 1_699_000_000)
        let c = Capture(createdAt: shot, originalFilename: "s.jpg")
        #expect(c.sunFinderDate == nil)
        #expect(PDFReporter.sunReferenceDate(for: c) == shot)
    }
}

@Suite("PDFReporter – report image aspect crop")
struct AspectCropTests {

    /// A 4:3 sensor (4032×3024) cropped to 1.85:1 should crop the TOP/BOTTOM
    /// (source is taller than target), keep full width, and be centred.
    @Test("4:3 sensor → 1.85:1 crops top/bottom, keeps width, centred")
    func sensorToFlat() {
        let size = CGSize(width: 4032, height: 3024)
        let r = PDFReporter.aspectCropRect(for: size, ratio: 1.85)
        #expect(r.width == 4032)                          // full width kept
        let expectedH = 4032.0 / 1.85                      // ≈ 2179.5
        #expect(abs(Double(r.height) - expectedH) < 1)
        #expect(abs(r.minX) < 0.5)                         // x unchanged
        #expect(abs(Double(r.minY) - (3024 - expectedH) / 2) < 1)  // vertically centred
        // Result aspect matches the target.
        #expect(abs(Double(r.width / r.height) - 1.85) < 0.01)
    }

    /// A source WIDER than the target (e.g. an already-2.39 image asked for 1.85)
    /// crops the SIDES instead.
    @Test("Wider-than-target crops the sides, keeps height")
    func widerCropsSides() {
        let size = CGSize(width: 2390, height: 1000)       // 2.39:1
        let r = PDFReporter.aspectCropRect(for: size, ratio: 1.85)
        #expect(r.height == 1000)                          // full height kept
        let expectedW = 1.85 * 1000.0
        #expect(abs(Double(r.width) - expectedW) < 1)
        #expect(abs(Double(r.minX) - (2390 - expectedW) / 2) < 1)  // horizontally centred
        #expect(abs(r.minY) < 0.5)
    }

    @Test("Already-target aspect is a near no-op (full frame)")
    func alreadyTarget() {
        let size = CGSize(width: 1850, height: 1000)       // exactly 1.85:1
        let r = PDFReporter.aspectCropRect(for: size, ratio: 1.85)
        #expect(abs(r.width - 1850) < 1)
        #expect(abs(r.height - 1000) < 1)
    }

    @Test("Degenerate input returns the source rect unchanged")
    func degenerate() {
        let zero = PDFReporter.aspectCropRect(for: .zero, ratio: 1.85)
        #expect(zero.width == 0 && zero.height == 0)
        let badRatio = PDFReporter.aspectCropRect(for: CGSize(width: 100, height: 100), ratio: 0)
        #expect(badRatio.width == 100 && badRatio.height == 100)
    }
}

@Suite("LayerComposer – camera-relative sun projection")
struct SunProjectionTests {

    // A typical landscape framing: 50° hFOV, 28° vFOV, level, facing due south.
    private var proj: SunProjection {
        SunProjection(headingDeg: 180, elevationDeg: 0, hFOVDeg: 50, vFOVDeg: 28)
    }

    @Test("Sun dead-ahead at horizon maps to frame centre")
    func centre() {
        let p = proj.normalizedPoint(azimuth: 180, altitude: 0)
        #expect(p != nil)
        #expect(abs((p?.x ?? 0) - 0.5) < 0.001)
        #expect(abs((p?.y ?? 0) - 0.5) < 0.001)
    }

    @Test("Sun to camera-right lands right of centre; higher lands above")
    func offsets() {
        // +10° azimuth (to the right) → nx = 0.5 + 10/50 = 0.7
        let right = proj.normalizedPoint(azimuth: 190, altitude: 0)
        #expect(abs((right?.x ?? 0) - 0.7) < 0.001)
        // +7° altitude → ny = 0.5 - 7/28 = 0.25 (higher in frame = smaller y)
        let high = proj.normalizedPoint(azimuth: 180, altitude: 7)
        #expect(abs((high?.y ?? 0) - 0.25) < 0.001)
    }

    @Test("Sun well outside the FOV returns nil (off-frame)")
    func outsideFOV() {
        // 90° to the side is far beyond half the 50° FOV.
        #expect(proj.normalizedPoint(azimuth: 270, altitude: 0) == nil)
        // Far below the frame.
        #expect(proj.normalizedPoint(azimuth: 180, altitude: -40) == nil)
    }

    @Test("Azimuth wrap handled across the 0/360 seam")
    func wrap() {
        // Camera facing due north (0°); sun at 350° is 10° to the LEFT.
        let north = SunProjection(headingDeg: 0, elevationDeg: 0, hFOVDeg: 50, vFOVDeg: 28)
        let p = north.normalizedPoint(azimuth: 350, altitude: 0)
        #expect(p != nil)
        #expect(abs((p?.x ?? 0) - 0.3) < 0.001)   // 0.5 + (-10)/50
    }

    @Test("Off-frame bearing X clamps to the frame edges")
    func offFrameBearing() {
        // Sun far to the right → clamped near the right edge, not past it.
        let x = proj.offFrameBearingX(azimuth: 300)
        #expect(x <= 0.94 && x >= 0.06)
    }
}

@Suite("Capture – attitude + squeeze fields")
struct CaptureAttitudeTests {

    @Test("cameraPitch / cameraRoll / anamorphicSqueeze round-trip")
    func roundTrip() {
        let c = Capture(originalFilename: "s.dng",
                        cameraPitch: 12.0, cameraRoll: -3.0, anamorphicSqueeze: 2.0)
        #expect(c.cameraPitch == 12.0)
        #expect(c.cameraRoll == -3.0)
        #expect(c.anamorphicSqueeze == 2.0)
    }

    @Test("Defaults: pitch/roll nil, squeeze 1.0 (spherical)")
    func defaults() {
        let c = Capture(originalFilename: "s.dng")
        #expect(c.cameraPitch == nil)
        #expect(c.cameraRoll == nil)
        #expect(c.anamorphicSqueeze == 1.0)
    }

    @Test("capturedHFOVDeg defaults to 0 (unknown) and is assignable")
    func capturedHFOV() {
        let c = Capture(originalFilename: "s.dng")
        #expect(c.capturedHFOVDeg == 0)        // legacy / unknown
        c.capturedHFOVDeg = 47.5
        #expect(c.capturedHFOVDeg == 47.5)
    }

    @Test("standInFilename defaults nil and round-trips (separate toggle layer)")
    func standInLayer() {
        let c = Capture(originalFilename: "s.dng")
        #expect(c.standInFilename == nil)      // no stand-in used
        c.standInFilename = "standin_abc.png"
        #expect(c.standInFilename == "standin_abc.png")
    }

    @Test("graded + log layer filenames default nil and round-trip (fast capture)")
    func twoLayerFilenames() {
        let c = Capture(originalFilename: "graded_x.jpg")
        #expect(c.gradedFilename == nil)
        #expect(c.logFilename == nil)
        c.gradedFilename = "graded_x.jpg"
        c.logFilename = "log_x.jpg"
        #expect(c.gradedFilename == "graded_x.jpg")
        #expect(c.logFilename == "log_x.jpg")
    }
}
