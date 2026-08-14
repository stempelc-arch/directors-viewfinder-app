//
//  LogoImporterTests.swift
//  DirectorsViewfinderTests
//
//  Verifies that uploading an SVG production logo produces real, non-blank PNG
//  pixels. Regression guard for the bug where the WKWebView snapshot path
//  silently stored a fully transparent image, so logos/watermarks never appeared
//  in PDF reports. The importer now rasterizes via an HTML <canvas> read-back.
//

import Testing
import UIKit
@testable import DirectorsViewfinder

@MainActor
@Suite("Production logo import (SVG rasterization)")
struct LogoImporterTests {

    /// A trivial 200×100 SVG: a solid red rectangle. Has an explicit viewBox AND
    /// width/height, so it exercises the common, well-formed case.
    private var redRectSVG: Data {
        let svg = """
        <svg xmlns="http://www.w3.org/2000/svg" width="200" height="100" viewBox="0 0 200 100">
          <rect x="0" y="0" width="200" height="100" fill="#ff0000"/>
        </svg>
        """
        return Data(svg.utf8)
    }

    /// Counts pixels with non-zero alpha and pixels that are red-ish, by drawing
    /// the PNG into a known RGBA8 buffer.
    private func pixelStats(_ png: Data) -> (opaque: Int, red: Int, width: Int, height: Int)? {
        guard let image = UIImage(data: png), let cg = image.cgImage else { return nil }
        let w = cg.width, h = cg.height
        guard w > 0, h > 0 else { return nil }
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &buf, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))

        var opaque = 0, red = 0
        for i in stride(from: 0, to: buf.count, by: 4) {
            let r = buf[i], g = buf[i + 1], b = buf[i + 2], a = buf[i + 3]
            if a > 16 { opaque += 1 }
            if a > 16 && r > 120 && g < 100 && b < 100 { red += 1 }
        }
        return (opaque, red, w, h)
    }

    @Test("SVG logo rasterizes to non-blank, correctly-colored pixels")
    func rasterizesNonBlank() async throws {
        let png = try #require(await LogoImporter.rasterizedPNGForTesting(svg: redRectSVG),
                               "rasterizeSVG returned nil — the SVG failed to render")
        let stats = try #require(pixelStats(png), "couldn't decode the produced PNG")

        // The whole rect is filled, so the vast majority of pixels must be opaque
        // and red. A blank/transparent result (the original bug) would be 0 here.
        let total = stats.width * stats.height
        #expect(stats.opaque > total / 2, "image is mostly transparent — blank logo bug")
        #expect(stats.red > total / 2, "image isn't red — content didn't paint")
    }

    @Test("Rasterized logo preserves the SVG's 2:1 aspect ratio")
    func preservesAspect() async throws {
        let png = try #require(await LogoImporter.rasterizedPNGForTesting(svg: redRectSVG))
        let stats = try #require(pixelStats(png))
        // 200×100 source → width should be ~2× height.
        let ratio = Double(stats.width) / Double(stats.height)
        #expect(ratio > 1.8 && ratio < 2.2, "aspect ratio drifted: \(ratio)")
    }
}
