//
//  ScopePreviews.swift
//  DirectorsViewfinder
//
//  Xcode SwiftUI Previews for the scopes — render the live scope views with
//  synthetic data so the look can be iterated in the canvas without building to
//  a device or exporting a report. The report uses the SAME renderers
//  (WaveformBitmap / VectorscopeView.tintRGB / HistogramMath), so what you see
//  here matches the report scope row.
//
//  Build a synthetic test frame (SMPTE-ish colour bars + a luma ramp) so the
//  scopes show meaningful, recognisable structure: bars land on the vectorscope
//  targets, the ramp sweeps the waveform top→bottom.
//

#if DEBUG
import SwiftUI
import CoreVideo
import CoreImage

enum ScopePreviewData {

    /// A synthetic BGRA buffer: left two-thirds = 75% colour bars, right third =
    /// a black→white luma ramp. Gives the scopes recognisable content.
    static func testBuffer(width: Int = 480, height: Int = 270) -> CVPixelBuffer? {
        var pb: CVPixelBuffer?
        let attrs = [kCVPixelBufferIOSurfacePropertiesKey as String: [:]] as CFDictionary
        guard CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, attrs, &pb)
                == kCVReturnSuccess, let buf = pb else { return nil }
        CVPixelBufferLockBaseAddress(buf, [])
        defer { CVPixelBufferUnlockBaseAddress(buf, []) }
        guard let base = CVPixelBufferGetBaseAddress(buf) else { return nil }
        let bpr = CVPixelBufferGetBytesPerRow(buf)
        let ptr = base.assumingMemoryBound(to: UInt8.self)

        // 75% bars: white, yellow, cyan, green, magenta, red, blue.
        let lvl: UInt8 = 191
        let bars: [(r: UInt8, g: UInt8, b: UInt8)] = [
            (lvl,lvl,lvl), (lvl,lvl,0), (0,lvl,lvl), (0,lvl,0),
            (lvl,0,lvl), (lvl,0,0), (0,0,lvl),
        ]
        let barRegion = width * 2 / 3
        let barW = max(1, barRegion / bars.count)

        for y in 0..<height {
            for x in 0..<width {
                let p = y * bpr + x * 4
                let r: UInt8, g: UInt8, b: UInt8
                if x < barRegion {
                    let c = bars[min(bars.count - 1, x / barW)]
                    r = c.r; g = c.g; b = c.b
                } else {
                    // Luma ramp across the right third.
                    let t = Double(x - barRegion) / Double(max(1, width - barRegion))
                    let v = UInt8(max(0, min(255, t * 255)))
                    r = v; g = v; b = v
                }
                ptr[p] = b; ptr[p+1] = g; ptr[p+2] = r; ptr[p+3] = 255
            }
        }
        return buf
    }

    static var histogram: HistogramData {
        guard let buf = testBuffer() else { return .empty }
        return HistogramCalculator.compute(fromBGRA: buf)
    }
    static var waveform: WaveformData {
        guard let buf = testBuffer() else { return .empty }
        return WaveformCalculator.compute(fromBGRA: buf)
    }
    static var vectorscope: VectorscopeData {
        guard let buf = testBuffer() else { return .empty }
        return VectorscopeCalculator.compute(fromBGRA: buf)
    }
    static var lumaImage: CGImage? {
        WaveformBitmap.image(channels: [(waveform.luma, 1, 1, 1)])
    }
    static var rgbImage: CGImage? {
        WaveformBitmap.image(channels: [
            (waveform.red,   1.0,  0.18, 0.18),
            (waveform.green, 0.18, 1.0,  0.30),
            (waveform.blue,  0.30, 0.45, 1.0),
        ])
    }
}

// A small stateful wrapper so the waveform mode toggle works in the preview.
private struct WaveformPreviewHost: View {
    @State private var mode: WaveformMode = .rgb
    var body: some View {
        WaveformView(lumaImage: ScopePreviewData.lumaImage,
                     rgbImage: ScopePreviewData.rgbImage,
                     mode: $mode)
    }
}

#Preview("Waveform (tap to toggle)") {
    ZStack { Color.black.opacity(0.9); WaveformPreviewHost().padding(20) }
        .frame(width: 520, height: 300)
}

#Preview("Vectorscope") {
    ZStack {
        Color.black.opacity(0.9)
        VectorscopeView(data: ScopePreviewData.vectorscope, colorSpace: .rec709)
    }
    .frame(width: 320, height: 320)
}

#Preview("Histogram") {
    ZStack { Color.black.opacity(0.9); HistogramView(data: ScopePreviewData.histogram).padding(20) }
        .frame(width: 520, height: 280)
}

// The ACTUAL report scope row (PDF chrome: panels, captions, graticule, target
// boxes), rendered from a synthetic frame via the real PDFReporter draw code.
#Preview("Report scope row (PDF)") {
    Image(uiImage: PDFReporter.previewScopeRowImage())
        .resizable().scaledToFit()
        .frame(width: 720)
        .background(Color.white)
}
#endif
