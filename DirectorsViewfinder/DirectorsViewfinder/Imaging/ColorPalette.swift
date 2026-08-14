//
//  ColorPalette.swift
//  DirectorsViewfinder
//
//  Extracts a frame's dominant colors as ordered swatches. Used by the PDF
//  report's palette strip and (later) the in-app capture palette overlay/data.
//
//  Method: average the color of each cell of a grid laid over the frame, collapse
//  near-duplicate cells, then choose a representative set that balances coverage
//  with perceptual variety. Deterministic and thread-safe (CoreImage, no UIGraphics).
//

import CoreImage
import UIKit

struct PaletteSwatch: Equatable {
    let color: UIColor
    /// 0…1 share of the sampled cells this swatch represents.
    let weight: Double

    /// Uppercase #RRGGBB hex for the swatch (shown under it in the report).
    var hex: String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        let clamp: (CGFloat) -> Int = { Int((max(0, min(1, $0)) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", clamp(r), clamp(g), clamp(b))
    }
}

enum ColorPalette {

    private static let context = CIContext(options: [.cacheIntermediates: false])

    /// Returns up to `count` representative swatches for an image. `gridSize` cells
    /// per axis are averaged; selection keeps dominant colors but penalizes swatches
    /// that are visually too close to colors already chosen.
    static func extract(from image: UIImage, count: Int = 8, gridSize: Int = 12) -> [PaletteSwatch] {
        guard let ci = CIImage(image: image) else { return [] }
        return extract(from: ci, extent: ci.extent, count: count, gridSize: gridSize)
    }

    static func extract(from ci: CIImage, extent: CGRect, count: Int = 8,
                        gridSize: Int = 12) -> [PaletteSwatch] {
        guard extent.width > 0, extent.height > 0, count > 0, gridSize > 0 else { return [] }
        let cellW = extent.width / CGFloat(gridSize)
        let cellH = extent.height / CGFloat(gridSize)

        // Average each grid cell.
        var samples: [(r: Double, g: Double, b: Double)] = []
        samples.reserveCapacity(gridSize * gridSize)
        for gy in 0..<gridSize {
            for gx in 0..<gridSize {
                let rect = CGRect(x: extent.minX + CGFloat(gx) * cellW,
                                  y: extent.minY + CGFloat(gy) * cellH,
                                  width: cellW, height: cellH)
                if let avg = averageColor(of: ci, in: rect) { samples.append(avg) }
            }
        }
        guard !samples.isEmpty else { return [] }

        // Bucket near-duplicate samples (quantize to a coarse grid) and tally
        // coverage before selecting a more varied representative set.
        var buckets: [Int: (sum: (Double, Double, Double), n: Int)] = [:]
        let q = 7.0   // quantization steps per channel
        for s in samples {
            let key = bucketKey(s, q: q)
            var b = buckets[key] ?? ((0, 0, 0), 0)
            b.sum = (b.sum.0 + s.r, b.sum.1 + s.g, b.sum.2 + s.b)
            b.n += 1
            buckets[key] = b
        }
        let total = Double(samples.count)
        let candidates = buckets.values.map { b -> Candidate in
            let n = Double(b.n)
            let rgb = (b.sum.0 / n, b.sum.1 / n, b.sum.2 / n)
            return Candidate(rgb: rgb, weight: n / total)
        }

        return selectVariedSwatches(from: candidates, count: count)
    }

    // MARK: - Helpers

    private struct Candidate {
        let rgb: (r: Double, g: Double, b: Double)
        let weight: Double
    }

    private static func selectVariedSwatches(from candidates: [Candidate], count: Int) -> [PaletteSwatch] {
        var remaining = candidates.sorted {
            if abs($0.weight - $1.weight) > 0.0001 { return $0.weight > $1.weight }
            return bucketKey($0.rgb, q: 255) < bucketKey($1.rgb, q: 255)
        }
        var selected: [Candidate] = []
        selected.reserveCapacity(min(count, remaining.count))

        while selected.count < count, !remaining.isEmpty {
            let bestIndex = remaining.indices.max { lhs, rhs in
                let a = selectionScore(remaining[lhs], selected: selected)
                let b = selectionScore(remaining[rhs], selected: selected)
                if abs(a - b) > 0.000001 { return a < b }
                if abs(remaining[lhs].weight - remaining[rhs].weight) > 0.0001 {
                    return remaining[lhs].weight < remaining[rhs].weight
                }
                return bucketKey(remaining[lhs].rgb, q: 255) > bucketKey(remaining[rhs].rgb, q: 255)
            } ?? remaining.startIndex
            selected.append(remaining.remove(at: bestIndex))
        }

        return selected.map { c in
            PaletteSwatch(
                color: UIColor(red: CGFloat(c.rgb.r), green: CGFloat(c.rgb.g),
                               blue: CGFloat(c.rgb.b), alpha: 1),
                weight: c.weight)
        }
    }

    private static func selectionScore(_ candidate: Candidate, selected: [Candidate]) -> Double {
        let saturation = hsvSaturation(candidate.rgb)
        // Keep coverage important, but not so dominant that beige/off-white variants
        // consume the whole palette. Saturation gives small accent colors a fair shot.
        let base = pow(candidate.weight, 0.72) * (0.72 + 0.55 * saturation)
        guard !selected.isEmpty else { return base }
        let nearest = selected.map { colorDistance(candidate.rgb, $0.rgb) }.min() ?? 1
        let diversity = min(1.0, max(0.0, nearest / 0.42))
        return base * (0.25 + 0.75 * diversity)
    }

    private static func bucketKey(_ s: (r: Double, g: Double, b: Double), q: Double) -> Int {
        let r = Int((s.r * q).rounded()), g = Int((s.g * q).rounded()), b = Int((s.b * q).rounded())
        return (r * 1000) + (g * 100) + b
    }

    private static func hsvSaturation(_ rgb: (r: Double, g: Double, b: Double)) -> Double {
        let maxC = max(rgb.r, rgb.g, rgb.b)
        let minC = min(rgb.r, rgb.g, rgb.b)
        guard maxC > 0 else { return 0 }
        return (maxC - minC) / maxC
    }

    private static func colorDistance(_ a: (r: Double, g: Double, b: Double),
                                      _ b: (r: Double, g: Double, b: Double)) -> Double {
        let dr = a.r - b.r
        let dg = a.g - b.g
        let db = a.b - b.b
        return sqrt(dr * dr + dg * dg + db * db) / sqrt(3)
    }

    /// Average RGB (0…1) of a region via CIAreaAverage. Returns nil on failure.
    private static func averageColor(of image: CIImage, in rect: CGRect) -> (r: Double, g: Double, b: Double)? {
        let f = CIFilter(name: "CIAreaAverage")!
        f.setValue(image, forKey: kCIInputImageKey)
        f.setValue(CIVector(cgRect: rect), forKey: "inputExtent")
        guard let out = f.outputImage else { return nil }
        var px = [UInt8](repeating: 0, count: 4)
        context.render(out, toBitmap: &px, rowBytes: 4,
                       bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                       format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
        return (Double(px[0]) / 255.0, Double(px[1]) / 255.0, Double(px[2]) / 255.0)
    }
}
