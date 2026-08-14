//
//  ScopeStyle.swift
//  DirectorsViewfinder
//
//  Shared visual language for every scope (live + report) so the waveform,
//  vectorscope and histogram read as one matched toolset — and a small set of
//  pure functions for the density-accumulation that gives the scopes their
//  Resolve-style glow (bright where pixels pile up, dim where they're sparse).
//
//  Keeping the math here (not in the SwiftUI views) means it's unit-testable
//  without a render pass.
//

import SwiftUI

// MARK: - Shared chrome constants

enum ScopeStyle {
    // Graticule / grid lines
    static let gridStrong  = Color.white.opacity(0.18)   // outer frame / axes
    static let gridMedium  = Color.white.opacity(0.12)   // major divisions
    static let gridFaint   = Color.white.opacity(0.08)   // minor divisions

    // Text
    static let labelColor      = Color.white.opacity(0.50)   // scope title
    static let subLabelColor   = Color.white.opacity(0.35)   // sub-title / units
    static let graticuleLabel  = UIColor.white.withAlphaComponent(0.35)

    static func titleFont(_ size: CGFloat = 10) -> Font {
        .system(size: size, weight: .semibold, design: .monospaced)
    }
    static func subFont(_ size: CGFloat = 8) -> Font {
        .system(size: size, weight: .regular, design: .monospaced)
    }
    static func graticuleUIFont(_ size: CGFloat = 9) -> UIFont {
        .monospacedSystemFont(ofSize: size, weight: .regular)
    }

    /// Standard IRE-style levels drawn on luma-axis scopes (0–100).
    static let levels: [(value: CGFloat, label: String)] =
        [(0.0, "0"), (0.25, "25"), (0.5, "50"), (0.75, "75"), (1.0, "100")]

    /// Channel colours used consistently across parade / histogram.
    static let red   = Color(red: 1.0, green: 0.23, blue: 0.19)
    static let green = Color(red: 0.20, green: 0.90, blue: 0.36)
    static let blue  = Color(red: 0.20, green: 0.52, blue: 1.0)

    /// Maps an accumulated density [0,1] to a display brightness using a gentle
    /// gamma so sparse traces stay visible while dense ones bloom toward white —
    /// the core of the Resolve "glow" look.
    static func intensity(forDensity d: CGFloat, gamma: CGFloat = 0.45) -> CGFloat {
        guard d > 0 else { return 0 }
        return min(1, pow(d, gamma))
    }
}

// MARK: - Waveform density accumulation

/// A column-major intensity field for a waveform: `bins` value-rows per column,
/// each holding a normalised density in [0,1] (1 = the busiest cell in the frame).
/// Views map this to brightness; tests assert it directly.
struct WaveformDensityField {
    let columns: Int
    let bins: Int
    /// Flat array, length = columns * bins. Index = col * bins + bin.
    /// bin 0 = code value 0 (bottom of the trace), bin (bins-1) = 255 (top).
    let values: [CGFloat]

    func density(col: Int, bin: Int) -> CGFloat {
        guard col >= 0, col < columns, bin >= 0, bin < bins else { return 0 }
        return values[col * bins + bin]
    }

    static let empty = WaveformDensityField(columns: 0, bins: 0, values: [])
}

// MARK: - Histogram helpers

enum HistogramMath {

    /// 3-tap moving-average smoothing of a 256-bin channel, so the filled curve
    /// reads as a smooth envelope instead of comb teeth. Endpoints are preserved
    /// (no smoothing across 0/255) so clipping spikes stay readable.
    static func smooth(_ bins: [Int]) -> [CGFloat] {
        let n = bins.count
        guard n > 2 else { return bins.map(CGFloat.init) }
        var out = [CGFloat](repeating: 0, count: n)
        out[0] = CGFloat(bins[0])
        out[n - 1] = CGFloat(bins[n - 1])
        for i in 1..<(n - 1) {
            out[i] = (CGFloat(bins[i - 1]) + 2 * CGFloat(bins[i]) + CGFloat(bins[i + 1])) / 4
        }
        return out
    }

    /// Fraction of samples sitting in the lowest `edge`+1 bins (crushed blacks).
    static func shadowClip(_ bins: [Int], edge: Int = 1) -> CGFloat {
        ratio(bins, range: 0...min(edge, bins.count - 1))
    }

    /// Fraction of samples sitting in the highest `edge`+1 bins (blown highlights).
    static func highlightClip(_ bins: [Int], edge: Int = 1) -> CGFloat {
        let hi = bins.count - 1
        return ratio(bins, range: max(0, hi - edge)...hi)
    }

    private static func ratio(_ bins: [Int], range: ClosedRange<Int>) -> CGFloat {
        let total = bins.reduce(0, +)
        guard total > 0 else { return 0 }
        let inRange = range.reduce(0) { $0 + bins[$1] }
        return CGFloat(inRange) / CGFloat(total)
    }

    /// Clip is "significant" (worth a warning marker) above this fraction.
    static let clipThreshold: CGFloat = 0.01
}

enum WaveformDensityBuilder {

    /// Accumulates one channel's per-column samples into a normalised density
    /// field. Each pixel deposits energy into its (column, value-bin) cell, with
    /// a little spread into neighbouring bins so a thin trace still glows.
    static func build(channel columns: [[UInt8]], bins: Int = 64) -> WaveformDensityField {
        let colCount = columns.count
        guard colCount > 0, bins > 1 else { return .empty }

        var grid = [CGFloat](repeating: 0, count: colCount * bins)
        let scale = CGFloat(bins - 1) / 255.0

        for c in 0..<colCount {
            let base = c * bins
            for v in columns[c] {
                let b = Int((CGFloat(v) * scale).rounded())
                // Soft vertical Gaussian-ish spread (±2 bins) — a low-pass on the
                // trace, like Resolve's "Low Pass Filter / High" — so it reads as
                // smooth threads rather than hard dots.
                grid[base + b] += 1.0
                if b > 0        { grid[base + b - 1] += 0.6 }
                if b < bins - 1 { grid[base + b + 1] += 0.6 }
                if b > 1        { grid[base + b - 2] += 0.25 }
                if b < bins - 2 { grid[base + b + 2] += 0.25 }
            }
        }

        // Normalise by the busiest cell so the brightest pixel pile-up → 1.0.
        let peak = grid.max() ?? 0
        if peak > 0 {
            let inv = 1.0 / peak
            for i in grid.indices { grid[i] *= inv }
        }
        return WaveformDensityField(columns: colCount, bins: bins, values: grid)
    }
}

// MARK: - GPU-friendly waveform bitmap

/// Builds the waveform as a single RGBA bitmap (one per channel tint, additively
/// composited) so the view draws ONE image instead of thousands of Canvas cells.
/// The image is rendered small (columns × bins) and the view scales it up — GPU
/// bilinear filtering dissolves the grid into a smooth trace, and the whole
/// thing is a single blit per frame, which is what fixes the lag + pixelation.
enum WaveformBitmap {

    /// Vertical resolution of the bitmap. Higher = smoother trace; the image is
    /// tiny so this is cheap. The width is the column count of the field.
    static let bins = 384

    /// Renders the given channels into one RGBA8 CGImage. Each channel is tinted
    /// (r,g,b in 0…1) and its density added into the buffer (additive, so where
    /// channels overlap they build toward white — the Resolve parade look).
    /// `width` lets parade callers render each channel into its own horizontal
    /// third by passing pre-split columns with the right column count.
    static func image(channels: [(columns: [[UInt8]], r: Float, g: Float, b: Float)]) -> CGImage? {
        guard let first = channels.first else { return nil }
        let w = first.columns.count
        guard w > 0 else { return nil }
        let h = bins

        var rgba = [UInt8](repeating: 0, count: w * h * 4)

        for ch in channels {
            let field = WaveformDensityBuilder.build(channel: ch.columns, bins: h)
            guard field.columns == w else { continue }
            for x in 0..<w {
                for yBin in 0..<h {
                    let d = field.density(col: x, bin: yBin)
                    if d <= 0.0 { continue }
                    // Resolve-style brightness: even a single sample leaves a
                    // visible thread (lifted floor), and dense pile-ups bloom to
                    // white. A steep curve with a floor gives the fine-trace look
                    // rather than the dim scatter a plain gamma produced.
                    let i = traceIntensity(Float(d))
                    // Row 0 of the image is the TOP; high code value = top of trace.
                    let yPix = (h - 1 - yBin)
                    let p = (yPix * w + x) * 4
                    rgba[p]   = clampAdd(rgba[p],   i * ch.r)
                    rgba[p+1] = clampAdd(rgba[p+1], i * ch.g)
                    rgba[p+2] = clampAdd(rgba[p+2], i * ch.b)
                    rgba[p+3] = clampAdd(rgba[p+3], i)   // alpha = coverage
                }
            }
        }

        return rgba.withUnsafeMutableBytes { raw -> CGImage? in
            guard let ctx = CGContext(
                data: raw.baseAddress, width: w, height: h,
                bitsPerComponent: 8, bytesPerRow: w * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return nil }
            return ctx.makeImage()
        }
    }

    /// Maps normalised density (0…1) to trace brightness. Matches the Metal
    /// `traceCurve` in Waveform.metal so the report (CPU bitmap) and live
    /// (GPU) waveforms read identically: gentle gamma, slight gain, sparse stays
    /// faint while dense columns bloom toward white.
    private static func traceIntensity(_ d: Float) -> Float {
        min(1.0, powf(d, 0.65) * 1.4)
    }

    private static func clampAdd(_ a: UInt8, _ add: Float) -> UInt8 {
        UInt8(min(255, Int(a) + Int(add * 255)))
    }

    /// Composites images left-to-right into one (equal-width panels) for RGB
    /// parade. Skips nil panels. Heights are assumed equal (all use `bins`).
    static func hStack(_ images: [CGImage?]) -> CGImage? {
        let imgs = images.compactMap { $0 }
        guard let first = imgs.first else { return nil }
        let panelW = first.width
        let h = first.height
        let totalW = panelW * imgs.count
        guard totalW > 0, h > 0 else { return nil }

        var rgba = [UInt8](repeating: 0, count: totalW * h * 4)
        let ok = rgba.withUnsafeMutableBytes { raw -> CGImage? in
            guard let ctx = CGContext(
                data: raw.baseAddress, width: totalW, height: h,
                bitsPerComponent: 8, bytesPerRow: totalW * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return nil }
            for (i, img) in imgs.enumerated() {
                ctx.draw(img, in: CGRect(x: i * panelW, y: 0, width: panelW, height: h))
            }
            return ctx.makeImage()
        }
        return ok
    }
}
