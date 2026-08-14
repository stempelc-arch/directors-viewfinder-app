//
//  ColorPaletteTests.swift
//  DirectorsViewfinderTests
//
//  Covers the frame palette extractor used by the PDF report (and the future
//  capture palette overlay).
//

import Testing
import UIKit
import CoreImage
@testable import DirectorsViewfinder

private func solid(_ color: UIColor, _ size: CGSize = CGSize(width: 64, height: 64)) -> UIImage {
    UIGraphicsImageRenderer(size: size).image { ctx in
        color.setFill(); ctx.fill(CGRect(origin: .zero, size: size))
    }
}

/// A vertical split: left half red, right half blue.
private func twoTone() -> UIImage {
    let size = CGSize(width: 64, height: 64)
    return UIGraphicsImageRenderer(size: size).image { ctx in
        UIColor.red.setFill();  ctx.fill(CGRect(x: 0, y: 0, width: 32, height: 64))
        UIColor.blue.setFill(); ctx.fill(CGRect(x: 32, y: 0, width: 32, height: 64))
    }
}

private func neutralFieldWithAccents() -> UIImage {
    let size = CGSize(width: 120, height: 120)
    let neutrals: [UIColor] = [
        UIColor(red: 0.78, green: 0.70, blue: 0.61, alpha: 1),
        UIColor(red: 0.84, green: 0.78, blue: 0.69, alpha: 1),
        UIColor(red: 0.70, green: 0.62, blue: 0.54, alpha: 1),
        UIColor(red: 0.76, green: 0.68, blue: 0.59, alpha: 1)
    ]
    return UIGraphicsImageRenderer(size: size).image { ctx in
        for x in 0..<9 {
            neutrals[x % neutrals.count].setFill()
            ctx.fill(CGRect(x: CGFloat(x) * 10, y: 0, width: 10, height: 120))
        }
        UIColor(red: 0.86, green: 0.05, blue: 0.07, alpha: 1).setFill()
        ctx.fill(CGRect(x: 90, y: 0, width: 30, height: 40))
        UIColor(red: 0.05, green: 0.45, blue: 0.12, alpha: 1).setFill()
        ctx.fill(CGRect(x: 90, y: 40, width: 30, height: 40))
        UIColor(red: 0.05, green: 0.12, blue: 0.62, alpha: 1).setFill()
        ctx.fill(CGRect(x: 90, y: 80, width: 30, height: 40))
    }
}

@MainActor
@Suite("ColorPalette – extraction")
struct ColorPaletteTests {

    @Test("Returns no more than the requested swatch count")
    func respectsCount() {
        let p = ColorPalette.extract(from: twoTone(), count: 3)
        #expect(p.count <= 3)
        #expect(!p.isEmpty)
    }

    @Test("A solid image yields one dominant swatch near that color")
    func solidColor() {
        let p = ColorPalette.extract(from: solid(.red), count: 6)
        #expect(!p.isEmpty)
        let c = p[0].color
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        c.getRed(&r, green: &g, blue: &b, alpha: &a)
        #expect(r > 0.8 && g < 0.3 && b < 0.3)
        // The dominant swatch should cover most of the frame.
        #expect(p[0].weight > 0.8)
    }

    @Test("A two-tone image surfaces both colors")
    func twoTonePresent() {
        let p = ColorPalette.extract(from: twoTone(), count: 6)
        func near(_ c: UIColor, r: CGFloat, g: CGFloat, b: CGFloat) -> Bool {
            var cr: CGFloat = 0, cg: CGFloat = 0, cb: CGFloat = 0, a: CGFloat = 0
            c.getRed(&cr, green: &cg, blue: &cb, alpha: &a)
            return abs(cr - r) < 0.35 && abs(cg - g) < 0.35 && abs(cb - b) < 0.35
        }
        let hasRed  = p.contains { near($0.color, r: 1, g: 0, b: 0) }
        let hasBlue = p.contains { near($0.color, r: 0, g: 0, b: 1) }
        #expect(hasRed && hasBlue)
    }

    @Test("Small saturated accents survive a dominant neutral field")
    func accentsSurviveNeutralField() {
        let p = ColorPalette.extract(from: neutralFieldWithAccents(), count: 5, gridSize: 12)
        func isRed(_ c: UIColor) -> Bool {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            c.getRed(&r, green: &g, blue: &b, alpha: &a)
            return r > 0.55 && g < 0.30 && b < 0.30
        }
        func isGreen(_ c: UIColor) -> Bool {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            c.getRed(&r, green: &g, blue: &b, alpha: &a)
            return g > 0.35 && r < 0.30 && b < 0.30
        }
        func isBlue(_ c: UIColor) -> Bool {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            c.getRed(&r, green: &g, blue: &b, alpha: &a)
            return b > 0.45 && r < 0.30 && g < 0.30
        }

        #expect(p.contains { isRed($0.color) })
        #expect(p.contains { isGreen($0.color) })
        #expect(p.contains { isBlue($0.color) })
    }

    @Test("Deterministic — same input gives the same set of swatches")
    func deterministic() {
        let img = twoTone()
        let a = ColorPalette.extract(from: img, count: 4)
        let b = ColorPalette.extract(from: img, count: 4)
        // Same swatches must come back, but ties in weight (e.g. a 50/50 two-tone)
        // can legitimately order equal-weight swatches differently. Compare the
        // CONTENT order-independently: same count + same {hex:weight} multiset.
        #expect(a.count == b.count)
        let sa = a.map { "\($0.hex):\(String(format: "%.3f", $0.weight))" }.sorted()
        let sb = b.map { "\($0.hex):\(String(format: "%.3f", $0.weight))" }.sorted()
        #expect(sa == sb)
    }

    @Test("Empty/zero-extent input returns no swatches")
    func emptyExtent() {
        let ci = CIImage(color: .red)   // infinite extent → cropped to zero
        let p = ColorPalette.extract(from: ci, extent: .zero)
        #expect(p.isEmpty)
    }

    @Test("Swatch hex is uppercase #RRGGBB")
    func hexFormat() {
        #expect(PaletteSwatch(color: .red, weight: 1).hex == "#FF0000")
        #expect(PaletteSwatch(color: .green, weight: 1).hex == "#00FF00")
        #expect(PaletteSwatch(color: .blue, weight: 1).hex == "#0000FF")
        #expect(PaletteSwatch(color: .black, weight: 1).hex == "#000000")
        #expect(PaletteSwatch(color: .white, weight: 1).hex == "#FFFFFF")
    }

    @Test("Hex clamps out-of-range components")
    func hexClamps() {
        // A color built in extended range shouldn't produce invalid hex.
        let c = UIColor(red: 1.5, green: -0.2, blue: 0.5, alpha: 1)
        let h = PaletteSwatch(color: c, weight: 1).hex
        #expect(h.count == 7 && h.hasPrefix("#"))
    }
}
