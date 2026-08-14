//
//  CameraMovementTests.swift
//  DirectorsViewfinderTests
//
//  Locks the camera-movement metadata: the enum/labels, the programmatic arrow
//  diagrams (each renders visible pixels; opposite moves differ), and that the
//  movement rides the companion wire format (snapshot round-trip, patch
//  fingerprint) so a phone↔iPad edit stays in sync.
//

import Testing
import Foundation
import UIKit
@testable import DirectorsViewfinder

@Suite("Camera movement")
struct CameraMovementTests {

    // MARK: Enum

    @Test("All 16 reference + authored movements are present with unique labels")
    func allCasesPresent() {
        #expect(CameraMovement.allCases.count == 16)
        let labels = CameraMovement.pickerOptions
        #expect(labels.count == 16)
        #expect(Set(labels).count == 16)                    // no duplicate labels
        // The newly-authored moves are included.
        for m in [CameraMovement.pedestalUp, .pedestalDown, .truckRight, .truckLeft,
                  .dollyZoomIn, .dollyZoomOut] {
            #expect(labels.contains(m.rawValue))
        }
    }

    @Test("Raw value is the human label and round-trips")
    func rawValueIsLabel() {
        #expect(CameraMovement.dollyIn.label == "Dolly In")
        #expect(CameraMovement(rawValue: "Dolly In") == .dollyIn)
        #expect(CameraMovement(rawValue: "Crane / Jib Up") == .craneUp)
    }

    // MARK: Diagram rendering

    /// Alpha grid for pixel probing: (width, height, alpha bytes row-major, total inked).
    private func alphaGrid(_ image: UIImage) -> (w: Int, h: Int, a: [UInt8], total: Int) {
        guard let cg = image.cgImage else { return (0, 0, [], 0) }
        let w = cg.width, h = cg.height
        var data = [UInt8](repeating: 0, count: w * h * 4)
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: &data, width: w, height: h,
                                  bitsPerComponent: 8, bytesPerRow: w * 4, space: cs,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            return (0, 0, [], 0)
        }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        var alpha = [UInt8](repeating: 0, count: w * h)
        var total = 0
        for i in 0..<(w * h) {
            let v = data[i * 4 + 3]
            alpha[i] = v
            if v > 0 { total += 1 }
        }
        return (w, h, alpha, total)
    }

    /// Count of inked pixels inside a fractional sub-rect of the image.
    private func ink(_ g: (w: Int, h: Int, a: [UInt8], total: Int),
                     x0: Double, y0: Double, x1: Double, y1: Double) -> Int {
        guard g.w > 0 else { return 0 }
        let cx0 = Int(Double(g.w) * x0), cx1 = Int(Double(g.w) * x1)
        let cy0 = Int(Double(g.h) * y0), cy1 = Int(Double(g.h) * y1)
        var n = 0
        for y in max(0, cy0)..<min(g.h, cy1) {
            for x in max(0, cx0)..<min(g.w, cx1) where g.a[y * g.w + x] > 0 { n += 1 }
        }
        return n
    }

    // MARK: Aspect ratios
    //
    // The glyph is burned over the CAPTURED cinema crop, so it must hold up from
    // 1.00:1 (square — the tight case, where a head sized off the short side can
    // bleed past an edge) all the way to 2.76:1. Driven off `AspectRatio.all` so a
    // newly-added ratio is covered automatically.

    /// One render per (ratio × movement) covering all three guarantees — renders,
    /// never clips, centre clear. Kept as a single pass because probing pixels for
    /// 16 movements × every ratio three separate times dominated the suite runtime.
    @Test("Every movement renders, stays in frame, and keeps the centre clear at every aspect ratio")
    func holdsUpAtEveryAspectRatio() {
        for aspect in AspectRatio.all {
            let size = CGSize(width: 260, height: 260 / aspect.ratio)
            for movement in CameraMovement.allCases {
                let g = alphaGrid(CameraMovementGlyph.image(movement, size: size))
                let where_ = "\(movement.rawValue) @ \(aspect.id)"

                // 1. It actually draws.
                #expect(g.total > 20, "blank — \(where_)")

                // 2. Nothing ran off-frame: ink on the outermost row/column means clipped.
                let edge = ink(g, x0: 0, y0: 0, x1: 1, y1: 0.008)
                    + ink(g, x0: 0, y0: 0.992, x1: 1, y1: 1)
                    + ink(g, x0: 0, y0: 0, x1: 0.008, y1: 1)
                    + ink(g, x0: 0.992, y0: 0, x1: 1, y1: 1)
                #expect(edge == 0, "clips off-frame — \(where_)")

                // 3. Edge-anchored: the middle 30% stays free for the subject.
                #expect(ink(g, x0: 0.35, y0: 0.35, x1: 0.65, y1: 0.65) == 0,
                        "intrudes on the centre — \(where_)")
            }
        }
    }

    @Test("Opposite movements produce distinct diagrams")
    func oppositesDiffer() {
        let size = CGSize(width: 120, height: 90)
        func png(_ m: CameraMovement) -> Data? {
            CameraMovementGlyph.image(m, size: size).pngData()
        }
        #expect(png(.pedestalUp) != png(.pedestalDown))
        #expect(png(.truckRight) != png(.truckLeft))
        #expect(png(.dollyIn) != png(.dollyOut))
        #expect(png(.zoomIn) != png(.zoomOut))
        #expect(png(.tiltUp) != png(.tiltDown))
        #expect(png(.dollyZoomIn) != png(.dollyZoomOut))
    }

    // MARK: Wire format

    @Test("Movement rides the capture→snapshot mapping and JSON round-trips")
    func snapshotCarriesMovement() throws {
        let cap = Capture(originalFilename: "a.heic")
        cap.cameraMovement = CameraMovement.truckLeft.rawValue
        let snapshot = CompanionCaptureSnapshot(capture: cap, projectID: UUID())
        #expect(snapshot.cameraMovement == "Truck Left")
        #expect(snapshot.metadataPatch.movement == "Truck Left")

        let data = try JSONEncoder().encode(snapshot)
        let decoded = try JSONDecoder().decode(CompanionCaptureSnapshot.self, from: data)
        #expect(decoded.cameraMovement == "Truck Left")
    }

    @Test("A capture with no movement maps to an empty label")
    func emptyMovementMapsToEmpty() {
        let cap = Capture(originalFilename: "a.heic")   // no movement set
        #expect(cap.cameraMovementValue == nil)
        let snapshot = CompanionCaptureSnapshot(capture: cap, projectID: UUID())
        #expect(snapshot.cameraMovement == "")
    }

    @Test("The metadata patch defaults movement to empty for labeled callers")
    func patchDefaultsMovementWhenOmitted() {
        // Existing sync call sites construct the patch without a movement arg;
        // the default keeps them compiling and yields an empty movement.
        let patch = CompanionCaptureMetadataPatch(
            captureID: UUID(), projectID: nil,
            scene: "", shot: "", intExt: "", dayNight: "",
            directorNote: "", notes: "", locationName: "")
        #expect(patch.movement == "")
    }

    @Test("Movement changes the metadata fingerprint so an edit syncs")
    func fingerprintTracksMovement() {
        func patch(_ movement: String) -> CompanionCaptureMetadataPatch {
            CompanionCaptureMetadataPatch(
                captureID: UUID(), projectID: nil,
                scene: "1", shot: "A", intExt: "INT", dayNight: "DAY",
                directorNote: "", notes: "", locationName: "",
                movement: movement
            )
        }
        #expect(patch("Dolly In").metadataFingerprint != patch("").metadataFingerprint)
        #expect(patch("Dolly In").metadataFingerprint == patch("Dolly In").metadataFingerprint)
    }
}
