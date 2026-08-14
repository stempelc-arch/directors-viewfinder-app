//
//  Scopes.swift
//  DirectorsViewfinder
//
//  Waveform and vectorscope calculators.
//  Architecture mirrors HistogramCalculator: two compute paths —
//    • compute(fromBGRA:) — cheap, strided, for the live preview tap
//    • compute(from:CGImage) — full-res, for ReviewView on-load
//

import CoreImage
import UIKit

// MARK: - Waveform

/// One column of the waveform: an array of luma (or channel) values in [0,255]
/// for every sampled pixel in that horizontal slice.
struct WaveformData {
    /// Number of horizontal columns (matches the width we sampled at).
    let columns: Int
    /// Luma values per column — each element is an array of brightness values [0,255].
    let luma: [[UInt8]]
    /// Red values per column
    let red: [[UInt8]]
    /// Green values per column
    let green: [[UInt8]]
    /// Blue values per column
    let blue: [[UInt8]]

    static let empty = WaveformData(columns: 0, luma: [], red: [], green: [], blue: [])
}

enum WaveformCalculator {

    // Number of horizontal columns we quantise the image into. Higher = finer
    // trace (less blocky) at a modest per-frame cost. 192 balances a smooth
    // trace against the Canvas redraw cost (columns × bins rects per frame).
    private static let targetColumns = 384

    /// Live path: read directly from a BGRA CVPixelBuffer.
    /// Strides rows so we cap total work; keeps columns at targetColumns.
    static func compute(fromBGRA pixelBuffer: CVPixelBuffer, maxRows: Int = 260) -> WaveformData {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        guard CVPixelBufferGetPixelFormatType(pixelBuffer) == kCVPixelFormatType_32BGRA,
              let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return .empty }

        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let ptr = base.assumingMemoryBound(to: UInt8.self)

        let cols = targetColumns
        let rowStride = max(1, height / maxRows)

        // Preallocate column buckets AND reserve each column's capacity up front.
        // We sample ~maxRows rows and one pixel per column-step, so each column
        // collects ≈ (sampled rows) values. Reserving avoids the geometric
        // reallocations that .append would otherwise trigger every frame.
        // Scan EVERY pixel in each sampled row (not one-per-column-step) so each
        // column accumulates many samples → a dense, continuous trace instead of
        // a sparse blocky one. Reserve generously: ~(width/cols) × sampledRows.
        let sampledRows = (height + rowStride - 1) / rowStride
        let perCol = max(4, (width / cols) * sampledRows)
        var lumaCol  = Array(repeating: [UInt8](), count: cols)
        var redCol   = Array(repeating: [UInt8](), count: cols)
        var greenCol = Array(repeating: [UInt8](), count: cols)
        var blueCol  = Array(repeating: [UInt8](), count: cols)
        for i in 0..<cols {
            lumaCol[i].reserveCapacity(perCol)
            redCol[i].reserveCapacity(perCol)
            greenCol[i].reserveCapacity(perCol)
            blueCol[i].reserveCapacity(perCol)
        }

        var row = 0
        while row < height {
            let rowBase = row * bytesPerRow
            var x = 0
            while x < width {
                let col = x * cols / width        // map pixel x → column bucket
                let p = rowBase + x * 4
                let b = ptr[p]; let g = ptr[p+1]; let r = ptr[p+2]
                let luma = UInt8(min(255, Int(0.2126*Double(r) + 0.7152*Double(g) + 0.0722*Double(b))))
                lumaCol[col].append(luma)
                redCol[col].append(r)
                greenCol[col].append(g)
                blueCol[col].append(b)
                x += 1                            // every pixel — dense trace
            }
            row += rowStride
        }

        return WaveformData(columns: cols,
                            luma: lumaCol, red: redCol, green: greenCol, blue: blueCol)
    }

    /// Full-res path: draw the image into a small bitmap, then build the waveform.
    static func compute(from cgImage: CGImage) -> WaveformData {
        let cols = targetColumns
        let rows = 128
        var pixels = [UInt8](repeating: 0, count: cols * rows * 4)
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &pixels, width: cols, height: rows,
            bitsPerComponent: 8, bytesPerRow: cols * 4, space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return .empty }
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: cols, height: rows))

        var lumaCol  = Array(repeating: [UInt8](), count: cols)
        var redCol   = Array(repeating: [UInt8](), count: cols)
        var greenCol = Array(repeating: [UInt8](), count: cols)
        var blueCol  = Array(repeating: [UInt8](), count: cols)
        for i in 0..<cols {
            lumaCol[i].reserveCapacity(rows)
            redCol[i].reserveCapacity(rows)
            greenCol[i].reserveCapacity(rows)
            blueCol[i].reserveCapacity(rows)
        }

        for row in 0..<rows {
            for col in 0..<cols {
                let p = (row * cols + col) * 4
                let r = pixels[p]; let g = pixels[p+1]; let b = pixels[p+2]
                let luma = UInt8(min(255, Int(0.2126*Double(r) + 0.7152*Double(g) + 0.0722*Double(b))))
                lumaCol[col].append(luma)
                redCol[col].append(r)
                greenCol[col].append(g)
                blueCol[col].append(b)
            }
        }

        return WaveformData(columns: cols,
                            luma: lumaCol, red: redCol, green: greenCol, blue: blueCol)
    }
}

// MARK: - Vectorscope

/// A 2-D chroma dot cloud in U/V space, ready for Canvas rendering.
/// U and V are in [-0.5, 0.5].
struct VectorscopeData {
    struct Point {
        let u: Float   // Cb-like, [-0.5, 0.5]
        let v: Float   // Cr-like, [-0.5, 0.5]
        let luma: Float
    }
    let points: [Point]

    static let empty = VectorscopeData(points: [])
}

enum VectorscopeCalculator {

    private static let maxPoints = 12_000

    /// Live path — BGRA pixel buffer.
    static func compute(fromBGRA pixelBuffer: CVPixelBuffer) -> VectorscopeData {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        guard CVPixelBufferGetPixelFormatType(pixelBuffer) == kCVPixelFormatType_32BGRA,
              let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return .empty }

        let width  = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let bpr    = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let ptr    = base.assumingMemoryBound(to: UInt8.self)

        let total  = width * height
        let stride = max(1, total / maxPoints)

        var pts: [VectorscopeData.Point] = []
        pts.reserveCapacity(maxPoints)

        var idx = 0
        while idx < total {
            let x = idx % width
            let y = idx / width
            let p = y * bpr + x * 4
            let b = Float(ptr[p]) / 255
            let g = Float(ptr[p+1]) / 255
            let r = Float(ptr[p+2]) / 255
            let (u, v, luma) = rgbToYUV(r: r, g: g, b: b)
            pts.append(.init(u: u, v: v, luma: luma))
            idx += stride
        }
        return VectorscopeData(points: pts)
    }

    /// Full-res path — CGImage.
    static func compute(from cgImage: CGImage) -> VectorscopeData {
        let side = 128
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &pixels, width: side, height: side,
            bitsPerComponent: 8, bytesPerRow: side * 4, space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return .empty }
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: side, height: side))

        var pts: [VectorscopeData.Point] = []
        pts.reserveCapacity(side * side)

        var i = 0
        while i < pixels.count {
            let r = Float(pixels[i]) / 255
            let g = Float(pixels[i+1]) / 255
            let b = Float(pixels[i+2]) / 255
            let (u, v, luma) = rgbToYUV(r: r, g: g, b: b)
            pts.append(.init(u: u, v: v, luma: luma))
            i += 4
        }
        return VectorscopeData(points: pts)
    }

    // BT.601 RGB → Y, Cb (U), Cr (V) where U/V are in [-0.5, 0.5].
    // Exposed so the vectorscope's target boxes are derived from the SAME math
    // the plotted dots use — guaranteeing a 75% bar lands exactly on its box.
    static func rgbToYUV(r: Float, g: Float, b: Float) -> (u: Float, v: Float, luma: Float) {
        let y: Float =  0.299 * r + 0.587 * g + 0.114 * b
        let u: Float = -0.168736 * r - 0.331264 * g + 0.5 * b       // Cb
        let v: Float =  0.5 * r - 0.418688 * g - 0.081312 * b       // Cr
        return (u, v, y)
    }

    /// (U,V) target for a 75%-saturation bar of the given pure color, using the
    /// scope's own encoding. Used to draw the vectorscope graticule boxes.
    static func barTarget(r: Float, g: Float, b: Float, level: Float = 0.75)
        -> (u: CGFloat, v: CGFloat) {
        let (u, v, _) = rgbToYUV(r: r * level, g: g * level, b: b * level)
        return (CGFloat(u), CGFloat(v))
    }
}
