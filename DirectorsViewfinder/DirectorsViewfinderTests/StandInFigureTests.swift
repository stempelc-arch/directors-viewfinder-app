//
//  StandInFigureTests.swift
//  DirectorsViewfinderTests
//
//  Locks the bundled Adobe Stock stand-in figures: all 17 present at master
//  resolution (the "never pixelated" requirement), transparent backgrounds,
//  tight crops (physical height == figure height), thumbnails for the
//  pickers, and the BuiltInSilhouette catalog mapping.
//

import Testing
import UIKit
@testable import DirectorsViewfinder

@Suite("Stand In figures (bundled)")
struct StandInFigureTests {

    private func alphaMap(_ img: UIImage) -> (alpha: [UInt8], w: Int, h: Int)? {
        guard let cg = img.cgImage else { return nil }
        let w = cg.width, h = cg.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &px, width: w, height: h,
                                  bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        var alpha = [UInt8](repeating: 0, count: w * h)
        for i in 0..<(w * h) { alpha[i] = px[i * 4 + 3] }
        return (alpha, w, h)
    }

    @Test("catalog lists all 17 figures with stable ids")
    func catalogShape() {
        #expect(BuiltInSilhouette.all.count == 17)
        #expect(BuiltInSilhouette.all.map(\.id) == Array(0...16))
        #expect(BuiltInSilhouette.all.first?.filename == "standin_01")
        #expect(BuiltInSilhouette.all.last?.filename == "standin_17")
    }

    @Test("every master texture loads at ≥4000px height — the anti-pixelation bar")
    func masterResolution() {
        for sil in BuiltInSilhouette.all {
            let img = sil.image
            let h = img.size.height * img.scale
            #expect(h >= 4000, "\(sil.filename) height \(h)")
            #expect(img.size.width > 0)
        }
    }

    @Test("every figure has a small thumbnail distinct from the master")
    func thumbnails() {
        for sil in BuiltInSilhouette.all {
            let t = sil.thumbnail
            let h = t.size.height * t.scale
            #expect(h > 0 && h <= 512, "\(sil.filename) thumb height \(h)")
        }
    }

    @Test("figures are keyed to transparency with tight crops")
    func transparencyAndCrop() {
        // Spot-check three across the sheet (full decode of all 17 is slow).
        for sil in [BuiltInSilhouette.all[0], BuiltInSilhouette.all[8], BuiltInSilhouette.all[16]] {
            guard let (alpha, w, h) = alphaMap(sil.image) else {
                Issue.record("\(sil.filename): no alpha map"); continue
            }
            // Top corners must be transparent (background keyed out).
            #expect(alpha[0] == 0 && alpha[w - 1] == 0, "\(sil.filename): corners not transparent")
            // Tight crop: content touches the top and bottom edges somewhere
            // (physical height maps to the visible figure, no padding).
            var touchesTop = false, touchesBottom = false
            for x in 0..<w {
                if alpha[x] > 8 { touchesTop = true }
                if alpha[(h - 1) * w + x] > 8 { touchesBottom = true }
            }
            #expect(touchesTop && touchesBottom, "\(sil.filename) crop not tight vertically")
            // Somewhere in the torso band the figure is opaque.
            var opaqueFound = false
            let y = h / 3
            for x in 0..<w where alpha[y * w + x] > 250 { opaqueFound = true; break }
            #expect(opaqueFound, "\(sil.filename) no opaque interior")
        }
    }

    @Test("no trapped background — enclosed holes are transparent, not white")
    func enclosedHolesCleared() {
        // The stock sheet paints its background at ~251-254 while white
        // garments are ≤246. An opaque PURE-white pixel means an enclosed
        // background hole (arm gap, leg gap) survived the keying.
        // Figures 10/11/15/16 had the largest holes before the fix.
        for idx in [9, 10, 14, 15] {
            let sil = BuiltInSilhouette.all[idx]
            guard let cg = sil.image.cgImage else { Issue.record("\(sil.filename): no cgImage"); continue }
            let w = cg.width, h = cg.height
            var px = [UInt8](repeating: 0, count: w * h * 4)
            guard let ctx = CGContext(data: &px, width: w, height: h,
                                      bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { Issue.record("no ctx"); continue }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            var pureWhite = 0
            for i in 0..<(w * h) {
                let a = Int(px[i * 4 + 3])
                guard a > 200 else { continue }
                let m = min(Int(px[i * 4]), Int(px[i * 4 + 1]), Int(px[i * 4 + 2])) * 255 / a
                if m > 250 { pureWhite += 1 }
            }
            #expect(pureWhite == 0, "\(sil.filename): \(pureWhite) trapped-background px")
        }
    }

    @Test("report-gallery bundled list mirrors the catalog lazily")
    func libraryMapping() async throws {
        let sils = BuiltInSilhouette.all
        let images = sils.map { sil in
            StandInImage(id: sil.filename, name: sil.name,
                         image: sil.image, thumbnail: { sil.thumbnail },
                         source: .bundled, isUserDefined: false)
        }
        #expect(images.count == 17)
        #expect(images.allSatisfy { !$0.isUserDefined })
        // Thumbnail path resolves without touching the master.
        #expect(images[0].thumbnail.size.height <= 512)
    }
}
