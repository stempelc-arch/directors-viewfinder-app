//
//  Histogram.swift
//  DirectorsViewfinder
//

import CoreImage
import SwiftUI

struct HistogramData {
    var red: [Int]      // 256 bins
    var green: [Int]
    var blue: [Int]
    var luma: [Int]

    static let empty = HistogramData(red: Array(repeating: 0, count: 256),
                                     green: Array(repeating: 0, count: 256),
                                     blue: Array(repeating: 0, count: 256),
                                     luma: Array(repeating: 0, count: 256))
}

enum HistogramCalculator {

    static func compute(from cgImage: CGImage, sample: Int = 128) -> HistogramData {
        let width = sample
        let height = max(1, Int(Double(sample) * Double(cgImage.height) / Double(cgImage.width)))
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: &pixels, width: width, height: height,
                                  bitsPerComponent: 8, bytesPerRow: width * 4, space: cs,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return .empty }
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        return bin(pixels: pixels)
    }

    static func compute(fromBGRA pixelBuffer: CVPixelBuffer, maxSamples: Int = 20_000) -> HistogramData {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        guard CVPixelBufferGetPixelFormatType(pixelBuffer) == kCVPixelFormatType_32BGRA,
              let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return .empty }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let bpr = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let ptr = base.assumingMemoryBound(to: UInt8.self)
        let stride = max(1, (width * height) / maxSamples)
        var r = [Int](repeating: 0, count: 256)
        var g = [Int](repeating: 0, count: 256)
        var b = [Int](repeating: 0, count: 256)
        var l = [Int](repeating: 0, count: 256)
        var idx = 0
        while idx < width * height {
            let x = idx % width; let y = idx / width
            let p = y * bpr + x * 4
            let bb = Int(ptr[p]); let gg = Int(ptr[p+1]); let rr = Int(ptr[p+2])
            r[rr] += 1; g[gg] += 1; b[bb] += 1
            l[min(255, Int(0.2126*Double(rr) + 0.7152*Double(gg) + 0.0722*Double(bb)))] += 1
            idx += stride
        }
        return HistogramData(red: r, green: g, blue: b, luma: l)
    }

    private static func bin(pixels: [UInt8]) -> HistogramData {
        var r = [Int](repeating: 0, count: 256)
        var g = [Int](repeating: 0, count: 256)
        var b = [Int](repeating: 0, count: 256)
        var l = [Int](repeating: 0, count: 256)
        var i = 0
        while i < pixels.count {
            let rr = Int(pixels[i]); let gg = Int(pixels[i+1]); let bb = Int(pixels[i+2])
            r[rr] += 1; g[gg] += 1; b[bb] += 1
            l[min(255, Int(0.2126*Double(rr) + 0.7152*Double(gg) + 0.0722*Double(bb)))] += 1
            i += 4
        }
        return HistogramData(red: r, green: g, blue: b, luma: l)
    }
}

// MARK: - Full-frame histogram overlay

struct HistogramView: View {
    let data: HistogramData
    var showLuma: Bool = false

    private func path(for bins: [Int], in size: CGSize, maxVal: CGFloat) -> Path {
        var p = Path()
        guard maxVal > 0 else { return p }
        let smoothed = HistogramMath.smooth(bins)
        let step = size.width / CGFloat(smoothed.count)
        p.move(to: CGPoint(x: 0, y: size.height))
        for (idx, v) in smoothed.enumerated() {
            let x = CGFloat(idx) * step
            let y = size.height - (v / maxVal) * size.height
            p.addLine(to: CGPoint(x: x, y: y))
        }
        p.addLine(to: CGPoint(x: size.width, y: size.height))
        p.closeSubpath()
        return p
    }

    /// Draws thin warning bars at the edges when blacks are crushed (left, blue)
    /// or highlights are blown (right, red) beyond the clip threshold.
    private func clipMarkers(_ ctx: GraphicsContext, size: CGSize) {
        let bins = showLuma ? data.luma : data.red.indices.map { data.red[$0] + data.green[$0] + data.blue[$0] }
        let shadow = HistogramMath.shadowClip(bins)
        let highlight = HistogramMath.highlightClip(bins)
        let barW: CGFloat = 2.5
        if shadow > HistogramMath.clipThreshold {
            ctx.fill(Path(CGRect(x: 0, y: 0, width: barW, height: size.height)),
                     with: .color(Color(red: 0.3, green: 0.55, blue: 1).opacity(0.7)))
        }
        if highlight > HistogramMath.clipThreshold {
            ctx.fill(Path(CGRect(x: size.width - barW, y: 0, width: barW, height: size.height)),
                     with: .color(Color(red: 1, green: 0.3, blue: 0.25).opacity(0.7)))
        }
    }

    var body: some View {
        GeometryReader { geo in
            let maxVal = CGFloat(max(data.red.max() ?? 1, data.green.max() ?? 1,
                            data.blue.max() ?? 1, 1))
            ZStack {
              ZStack {
                // Graticule
                Canvas { ctx, size in
                    var grid = Path()
                    for pct: CGFloat in [0.25, 0.5, 0.75, 1.0] {
                        let y = size.height * (1 - pct)
                        grid.move(to: CGPoint(x: 0, y: y))
                        grid.addLine(to: CGPoint(x: size.width, y: y))
                    }
                    for pct: CGFloat in [0.25, 0.5, 0.75] {
                        let x = size.width * pct
                        grid.move(to: CGPoint(x: x, y: 0))
                        grid.addLine(to: CGPoint(x: x, y: size.height))
                    }
                    ctx.stroke(grid, with: .color(.white.opacity(0.08)), lineWidth: 0.5)

                    // IRE labels
                    let labelAttrs = AttributeContainer([
                        .font: UIFont.monospacedSystemFont(ofSize: 9, weight: .regular),
                        .foregroundColor: UIColor.white.withAlphaComponent(0.35)
                    ])
                    for (pct, label) in [(0.25, "25"), (0.5, "50"), (0.75, "75"), (1.0, "100")] as [(CGFloat, String)] {
                        let y = size.height * (1 - pct)
                        ctx.draw(Text(AttributedString(label, attributes: labelAttrs)),
                                 at: CGPoint(x: 20, y: y - 6))
                    }
                }

                if showLuma {
                    path(for: data.luma, in: geo.size, maxVal: CGFloat(data.luma.max() ?? 1))
                        .fill(Color.white.opacity(0.45))
                } else {
                    path(for: data.blue, in: geo.size, maxVal: maxVal)
                        .fill(ScopeStyle.blue.opacity(0.40))
                    path(for: data.green, in: geo.size, maxVal: maxVal)
                        .fill(ScopeStyle.green.opacity(0.40))
                    path(for: data.red, in: geo.size, maxVal: maxVal)
                        .fill(ScopeStyle.red.opacity(0.40))
                }

                // Channel outlines (crisper edges)
                if !showLuma {
                    path(for: data.red, in: geo.size, maxVal: maxVal)
                        .stroke(ScopeStyle.red.opacity(0.7), lineWidth: 0.8)
                    path(for: data.green, in: geo.size, maxVal: maxVal)
                        .stroke(ScopeStyle.green.opacity(0.7), lineWidth: 0.8)
                    path(for: data.blue, in: geo.size, maxVal: maxVal)
                        .stroke(ScopeStyle.blue.opacity(0.7), lineWidth: 0.8)
                }
              }
              .blendMode(showLuma ? .normal : .screen)

              // Clip warning bars (over the curves, NOT screen-blended).
              Canvas { ctx, size in clipMarkers(ctx, size: size) }

              // Label
              VStack {
                  HStack {
                      Text(showLuma ? "LUMA" : "RGB")
                          .font(ScopeStyle.titleFont())
                          .foregroundStyle(ScopeStyle.labelColor)
                          .padding(6)
                      Spacer()
                  }
                  Spacer()
              }
            }
        }
    }
}
