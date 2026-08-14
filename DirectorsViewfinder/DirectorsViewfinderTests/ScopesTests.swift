//
//  ScopesTests.swift
//  DirectorsViewfinderTests
//
//  Verifies the waveform and vectorscope calculators against synthetic BGRA
//  pixel buffers whose colour is known exactly. The scopes' job is to bucket
//  pixels by column (waveform) and project them into U/V chroma space
//  (vectorscope) — both are checked here without a camera.
//

import Testing
import CoreVideo
import CoreImage
import Foundation
@testable import DirectorsViewfinder

private func makeBGRA(width: Int, height: Int,
                      r: UInt8, g: UInt8, b: UInt8) -> CVPixelBuffer? {
    var pb: CVPixelBuffer?
    let status = CVPixelBufferCreate(kCFAllocatorDefault, width, height,
                                     kCVPixelFormatType_32BGRA, nil, &pb)
    guard status == kCVReturnSuccess, let buffer = pb else { return nil }
    CVPixelBufferLockBaseAddress(buffer, [])
    defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
    guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
    let bpr = CVPixelBufferGetBytesPerRow(buffer)
    let ptr = base.assumingMemoryBound(to: UInt8.self)
    for y in 0..<height {
        for x in 0..<width {
            let p = y * bpr + x * 4
            ptr[p] = b; ptr[p+1] = g; ptr[p+2] = r; ptr[p+3] = 255
        }
    }
    return buffer
}

@Suite("WaveformCalculator")
struct WaveformTests {

    @Test("Live BGRA path produces 384 columns")
    func liveColumnsCount() throws {
        let buf = try #require(makeBGRA(width: 768, height: 144, r: 128, g: 128, b: 128))
        let wf = WaveformCalculator.compute(fromBGRA: buf)
        #expect(wf.columns == 384)
        #expect(wf.luma.count == 384)
    }

    @Test("A solid mid-grey frame yields uniform luma across columns")
    func solidGreyUniform() throws {
        let buf = try #require(makeBGRA(width: 256, height: 144, r: 119, g: 119, b: 119))
        let wf = WaveformCalculator.compute(fromBGRA: buf)
        // luma of (119,119,119) = 119. Every sampled value should equal 119.
        for col in wf.luma where !col.isEmpty {
            #expect(col.allSatisfy { $0 == 119 })
        }
    }

    @Test("Pure red registers in the red channel, not green/blue")
    func pureRedChannelSeparation() throws {
        let buf = try #require(makeBGRA(width: 128, height: 72, r: 255, g: 0, b: 0))
        let wf = WaveformCalculator.compute(fromBGRA: buf)
        let firstNonEmpty = wf.red.first { !$0.isEmpty }
        #expect(firstNonEmpty?.allSatisfy { $0 == 255 } == true)
        let greenFirst = wf.green.first { !$0.isEmpty }
        #expect(greenFirst?.allSatisfy { $0 == 0 } == true)
    }

    @Test("CGImage full-res path yields 384 columns + populated RGB channels")
    func cgImagePath() throws {
        let buf = try #require(makeBGRA(width: 256, height: 256, r: 50, g: 90, b: 200))
        // Convert to CGImage via CIContext for the full-res path.
        let ci = CIImage(cvPixelBuffer: buf)
        let cg = try #require(CIContext().createCGImage(ci, from: ci.extent))
        let wf = WaveformCalculator.compute(from: cg)
        #expect(wf.columns == 384)
        // The report's RGB waveform relies on per-channel data from this path —
        // each channel must be populated, near the solid input value.
        let r = try #require(wf.red.first { !$0.isEmpty })
        let g = try #require(wf.green.first { !$0.isEmpty })
        let b = try #require(wf.blue.first { !$0.isEmpty })
        #expect(r.allSatisfy { abs(Int($0) - 50)  < 12 })
        #expect(g.allSatisfy { abs(Int($0) - 90)  < 12 })
        #expect(b.allSatisfy { abs(Int($0) - 200) < 12 })
    }

    @Test("Empty waveform constant is well-formed")
    func emptyWaveform() {
        #expect(WaveformData.empty.columns == 0)
        #expect(WaveformData.empty.luma.isEmpty)
    }
}

@Suite("VectorscopeCalculator")
struct VectorscopeTests {

    @Test("Neutral grey collapses to the U/V origin (no chroma)")
    func greyHasNoChroma() throws {
        let buf = try #require(makeBGRA(width: 128, height: 128, r: 128, g: 128, b: 128))
        let vs = VectorscopeCalculator.compute(fromBGRA: buf)
        #expect(!vs.points.isEmpty)
        for pt in vs.points {
            #expect(abs(pt.u) < 0.001)
            #expect(abs(pt.v) < 0.001)
        }
    }

    @Test("Pure red has positive V (Cr) — the classic vectorscope red lobe")
    func redHasPositiveCr() throws {
        let buf = try #require(makeBGRA(width: 64, height: 64, r: 255, g: 0, b: 0))
        let vs = VectorscopeCalculator.compute(fromBGRA: buf)
        let pt = try #require(vs.points.first)
        // BT.601: Cr(red) = 0.5 → positive V
        #expect(pt.v > 0.4)
    }

    @Test("Pure blue has positive U (Cb)")
    func blueHasPositiveCb() throws {
        let buf = try #require(makeBGRA(width: 64, height: 64, r: 0, g: 0, b: 255))
        let vs = VectorscopeCalculator.compute(fromBGRA: buf)
        let pt = try #require(vs.points.first)
        #expect(pt.u > 0.4)
    }

    @Test("U and V stay within the [-0.5, 0.5] plane for any colour")
    func uvWithinPlane() throws {
        for (r, g, b) in [(255, 0, 0), (0, 255, 0), (0, 0, 255), (255, 255, 0), (0, 255, 255)] {
            let buf = try #require(makeBGRA(width: 32, height: 32, r: UInt8(r), g: UInt8(g), b: UInt8(b)))
            let vs = VectorscopeCalculator.compute(fromBGRA: buf)
            for pt in vs.points {
                #expect(pt.u >= -0.5 && pt.u <= 0.5)
                #expect(pt.v >= -0.5 && pt.v <= 0.5)
            }
        }
    }

    @Test("75% SMPTE bars land on their vectorscope target boxes")
    func smpteBarsHitTargets() throws {
        // Each 75% bar, fed as RGB, must project to the same (U,V) as the drawn
        // target box (both come from VectorscopeCalculator's BT.601 encoding).
        let bars: [(name: String, r: UInt8, g: UInt8, b: UInt8)] = [
            ("R",  191, 0,   0),    // 0.75 * 255 ≈ 191
            ("G",  0,   191, 0),
            ("B",  0,   0,   191),
            ("Cy", 0,   191, 191),
            ("Mg", 191, 0,   191),
            ("Yl", 191, 191, 0),
        ]
        for bar in bars {
            let buf = try #require(makeBGRA(width: 16, height: 16, r: bar.r, g: bar.g, b: bar.b))
            let vs = VectorscopeCalculator.compute(fromBGRA: buf)
            let pt = try #require(vs.points.first)
            // The target box for this bar's pure color at 75%.
            let target = VectorscopeCalculator.barTarget(
                r: bar.r == 0 ? 0 : 1, g: bar.g == 0 ? 0 : 1, b: bar.b == 0 ? 0 : 1)
            // 191/255 ≈ 0.749, so allow a small rounding tolerance.
            #expect(abs(CGFloat(pt.u) - target.u) < 0.01, "\(bar.name) U off")
            #expect(abs(CGFloat(pt.v) - target.v) < 0.01, "\(bar.name) V off")
        }
    }

    @Test("Vectorscope dot tint matches the colour at that position")
    func tintMatchesPosition() {
        // The tint at a target's (U,V) must be that primary's hue — not rotated.
        // Red target → red-dominant, Green → green, Blue → blue.
        let r = VectorscopeCalculator.barTarget(r: 1, g: 0, b: 0)
        let rt = VectorscopeView.tintRGB(cb: r.u, cr: r.v)
        #expect(rt.r > 0.8 && rt.g < 0.3 && rt.b < 0.3)

        let g = VectorscopeCalculator.barTarget(r: 0, g: 1, b: 0)
        let gt = VectorscopeView.tintRGB(cb: g.u, cr: g.v)
        #expect(gt.g > 0.8 && gt.r < 0.4 && gt.b < 0.4)

        let b = VectorscopeCalculator.barTarget(r: 0, g: 0, b: 1)
        let bt = VectorscopeView.tintRGB(cb: b.u, cr: b.v)
        #expect(bt.b > 0.8 && bt.r < 0.3 && bt.g < 0.3)
    }

    @Test("Vectorscope targets are non-degenerate and within plane")
    func targetsSane() {
        for (r, g, b) in [(Float(1),Float(0),Float(0)), (0,1,0), (0,0,1)] {
            let tgt = VectorscopeCalculator.barTarget(r: r, g: g, b: b)
            #expect(tgt.u >= -0.5 && tgt.u <= 0.5)
            #expect(tgt.v >= -0.5 && tgt.v <= 0.5)
            #expect(abs(tgt.u) + abs(tgt.v) > 0.1)   // not collapsed at origin
        }
    }

    @Test("Point count is bounded (subsampling) for large frames")
    func subsamplingCap() throws {
        // Stride = max(1, total / maxPoints) is an INTEGER, so the realised
        // count = ceil(total / stride) can exceed maxPoints when total isn't a
        // clean multiple. For 200×200 (40k px), stride = 40000/12000 = 3 →
        // ~13,334 points. The contract is "meaningfully strided below the raw
        // pixel count", not a hard ≤ maxPoints.
        let buf = try #require(makeBGRA(width: 200, height: 200, r: 10, g: 20, b: 30))
        let vs = VectorscopeCalculator.compute(fromBGRA: buf)
        #expect(vs.points.count < 200 * 200)   // genuinely subsampled
        #expect(vs.points.count <= 14_000)     // ~ceil(40k / 3) with margin
    }
}

// MARK: - Density-glow waveform field

@Suite("WaveformDensityBuilder")
struct WaveformDensityTests {

    @Test("Empty input yields an empty field")
    func emptyInput() {
        let f = WaveformDensityBuilder.build(channel: [])
        #expect(f.columns == 0)
        #expect(f.values.isEmpty)
    }

    @Test("Field is normalised — the busiest cell reaches 1.0")
    func normalisedToPeak() {
        // One column, many pixels all at value 200 → that bin is the peak.
        let col = [UInt8](repeating: 200, count: 50)
        let f = WaveformDensityBuilder.build(channel: [col], bins: 64)
        #expect(f.columns == 1)
        #expect(abs((f.values.max() ?? 0) - 1.0) < 0.0001)
    }

    @Test("A bright value lands in a high bin, a dark value in a low bin")
    func valueMapsToBin() {
        let bins = 64
        // Column A all white (255), column B all black (0).
        let white = [UInt8](repeating: 255, count: 20)
        let black = [UInt8](repeating: 0, count: 20)
        let f = WaveformDensityBuilder.build(channel: [white, black], bins: bins)
        // White column: density concentrated at the top bin.
        #expect(f.density(col: 0, bin: bins - 1) > 0.5)
        #expect(f.density(col: 0, bin: 0) < 0.01)
        // Black column: density concentrated at the bottom bin.
        #expect(f.density(col: 1, bin: 0) > 0.5)
        #expect(f.density(col: 1, bin: bins - 1) < 0.01)
    }

    @Test("Bitmap renderer produces an image sized columns × bins")
    func bitmapSize() throws {
        let white = [UInt8](repeating: 200, count: 30)
        let columns = Array(repeating: white, count: 64)
        let img = try #require(WaveformBitmap.image(channels: [(columns, 1, 1, 1)]))
        #expect(img.width == 64)
        #expect(img.height == WaveformBitmap.bins)
    }

    @Test("Bitmap hStack concatenates panels left-to-right")
    func bitmapHStack() throws {
        let col = [UInt8](repeating: 128, count: 20)
        let cols = Array(repeating: col, count: 40)
        let one = try #require(WaveformBitmap.image(channels: [(cols, 1, 0, 0)]))
        let three = try #require(WaveformBitmap.hStack([one, one, one]))
        #expect(three.width == one.width * 3)
        #expect(three.height == one.height)
    }

    @Test("Density→intensity is monotonic and bounded")
    func intensityCurve() {
        #expect(ScopeStyle.intensity(forDensity: 0) == 0)
        #expect(ScopeStyle.intensity(forDensity: 1) == 1)
        // A gamma < 1 lifts mid densities above the linear value.
        #expect(ScopeStyle.intensity(forDensity: 0.25) > 0.25)
        // Monotonic.
        #expect(ScopeStyle.intensity(forDensity: 0.6) > ScopeStyle.intensity(forDensity: 0.3))
    }
}

// MARK: - Histogram math

@Suite("HistogramMath")
struct HistogramMathTests {

    @Test("Smoothing preserves length and endpoints")
    func smoothShape() {
        var bins = [Int](repeating: 0, count: 256)
        bins[0] = 100; bins[255] = 80; bins[128] = 40
        let s = HistogramMath.smooth(bins)
        #expect(s.count == 256)
        #expect(s[0] == 100)        // endpoint preserved
        #expect(s[255] == 80)       // endpoint preserved
        // The isolated spike at 128 is spread into neighbours.
        #expect(s[127] > 0 && s[129] > 0)
        #expect(s[128] < 40)        // peak reduced by averaging
    }

    @Test("Shadow clip detects crushed blacks")
    func shadowClipDetected() {
        var bins = [Int](repeating: 1, count: 256)
        bins[0] = 1000   // big pile-up at black
        #expect(HistogramMath.shadowClip(bins) > HistogramMath.clipThreshold)
        #expect(HistogramMath.highlightClip(bins) < HistogramMath.clipThreshold)
    }

    @Test("Highlight clip detects blown highlights")
    func highlightClipDetected() {
        var bins = [Int](repeating: 1, count: 256)
        bins[255] = 1000
        #expect(HistogramMath.highlightClip(bins) > HistogramMath.clipThreshold)
        #expect(HistogramMath.shadowClip(bins) < HistogramMath.clipThreshold)
    }

    @Test("A clean mid-tone frame trips neither clip")
    func noFalseClip() {
        var bins = [Int](repeating: 0, count: 256)
        for i in 100...150 { bins[i] = 500 }
        #expect(HistogramMath.shadowClip(bins) < HistogramMath.clipThreshold)
        #expect(HistogramMath.highlightClip(bins) < HistogramMath.clipThreshold)
    }
}
