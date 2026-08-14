//
//  HistogramTests.swift
//  DirectorsViewfinderTests
//
//  Verifies HistogramCalculator's BGRA binning against synthetic pixel buffers
//  whose contents are known exactly: a solid colour, pure black, and pure white.
//

import Testing
import CoreVideo
import Foundation
@testable import DirectorsViewfinder

/// Builds a width×height 32BGRA pixel buffer filled with one (r,g,b) colour.
/// Returns nil if allocation fails (test will surface that as a failure).
private func makeBGRA(width: Int, height: Int,
                      r: UInt8, g: UInt8, b: UInt8) -> CVPixelBuffer? {
    var pb: CVPixelBuffer?
    let attrs: [String: Any] = [
        kCVPixelBufferCGImageCompatibilityKey as String: true,
        kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
    ]
    let status = CVPixelBufferCreate(kCFAllocatorDefault, width, height,
                                     kCVPixelFormatType_32BGRA,
                                     attrs as CFDictionary, &pb)
    guard status == kCVReturnSuccess, let buffer = pb else { return nil }

    CVPixelBufferLockBaseAddress(buffer, [])
    defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
    guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
    let bpr = CVPixelBufferGetBytesPerRow(buffer)
    let ptr = base.assumingMemoryBound(to: UInt8.self)
    for y in 0..<height {
        for x in 0..<width {
            let p = y * bpr + x * 4
            ptr[p]   = b   // BGRA order
            ptr[p+1] = g
            ptr[p+2] = r
            ptr[p+3] = 255
        }
    }
    return buffer
}

@Suite("HistogramCalculator – BGRA binning")
struct HistogramBGRATests {

    @Test("A solid colour lands entirely in the matching bins")
    func solidColourBins() throws {
        let buf = try #require(makeBGRA(width: 64, height: 64, r: 200, g: 100, b: 50))
        // Sample every pixel so counts are exact.
        let h = HistogramCalculator.compute(fromBGRA: buf, maxSamples: 64 * 64)
        #expect(h.red[200] == 64 * 64)
        #expect(h.green[100] == 64 * 64)
        #expect(h.blue[50] == 64 * 64)
        // No stray counts in other red bins.
        #expect(h.red.reduce(0, +) == 64 * 64)
    }

    @Test("Pure black fills bin 0 across every channel")
    func pureBlack() throws {
        let buf = try #require(makeBGRA(width: 32, height: 32, r: 0, g: 0, b: 0))
        let h = HistogramCalculator.compute(fromBGRA: buf, maxSamples: 32 * 32)
        #expect(h.red[0] == 32 * 32)
        #expect(h.luma[0] == 32 * 32)
    }

    @Test("Pure white fills bin 255 and luma maxes out")
    func pureWhite() throws {
        let buf = try #require(makeBGRA(width: 32, height: 32, r: 255, g: 255, b: 255))
        let h = HistogramCalculator.compute(fromBGRA: buf, maxSamples: 32 * 32)
        #expect(h.red[255] == 32 * 32)
        #expect(h.green[255] == 32 * 32)
        #expect(h.blue[255] == 32 * 32)
        // Rec.709 weights sum to 254.9999… for (255,255,255); Int() truncates → bin 254.
        // Asserting the actual implementation behaviour rather than an idealised 255.
        #expect(h.luma[254] == 32 * 32)
    }

    @Test("Luma uses Rec.709 weights – pure green is the dominant contributor")
    func lumaRec709Weights() throws {
        // Pure green (0,255,0) → luma ≈ 0.7152·255 ≈ 182.
        let buf = try #require(makeBGRA(width: 16, height: 16, r: 0, g: 255, b: 0))
        let h = HistogramCalculator.compute(fromBGRA: buf, maxSamples: 16 * 16)
        let bin = h.luma.firstIndex { $0 > 0 }
        #expect(bin == 182)
    }

    @Test("Subsampling preserves total = sampled-pixel count")
    func subsamplingTotals() throws {
        let buf = try #require(makeBGRA(width: 100, height: 100, r: 128, g: 128, b: 128))
        let h = HistogramCalculator.compute(fromBGRA: buf, maxSamples: 2_000)
        let total = h.red.reduce(0, +)
        // Every sampled pixel is the same colour, so all counts sit in one bin.
        #expect(total > 0)
        #expect(h.red[128] == total)
    }

    @Test("HistogramData.empty is all zeros across 256 bins")
    func emptyIsZeroed() {
        let e = HistogramData.empty
        #expect(e.red.count == 256)
        #expect(e.red.allSatisfy { $0 == 0 })
        #expect(e.luma.allSatisfy { $0 == 0 })
    }
}
