//
//  LUTLoader.swift
//  DirectorsViewfinder
//
//  Parses .cube 3D LUT files into a CIColorCube filter.
//

import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation

struct CubeLUT {
    let dimension: Int
    /// RGBA float data, length = dimension^3 * 4, premultiplied alpha (alpha = 1).
    let data: Data
}

enum LUTLoader {

    /// Parses a .cube file at `url`. Supports LUT_3D_SIZE cubes (the common case).
    static func parseCube(at url: URL) -> CubeLUT? {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return parseCube(text: text)
    }

    static func parseCube(text: String) -> CubeLUT? {
        var size = 0
        var entries: [SIMD3<Float>] = []   // mutable: downsampled below if > maxGridSize

        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if line.uppercased().hasPrefix("LUT_3D_SIZE") {
                size = Int(line.split(separator: " ").last ?? "") ?? 0
                entries.reserveCapacity(size * size * size)
                continue
            }
            if line.uppercased().hasPrefix("LUT_1D_SIZE") { return nil } // unsupported here
            if line.uppercased().hasPrefix("TITLE") || line.uppercased().hasPrefix("DOMAIN") { continue }

            let comps = line.split(separator: " ").compactMap { Float($0) }
            if comps.count == 3 {
                entries.append(SIMD3(comps[0], comps[1], comps[2]))
            }
        }

        guard size > 1, entries.count == size * size * size else { return nil }

        // Cap the grid for performance: a 65³ cube is ~8× the data of a 33³ and
        // is too heavy to apply to the live video feed every frame (caused the
        // Eterna preview lag). 33³ is visually indistinguishable for a viewfinder
        // reference, so we trilinearly downsample anything larger.
        if size > maxGridSize {
            entries = downsample(entries, from: size, to: maxGridSize)
            size = maxGridSize
        }

        // CIColorCube expects data ordered with R fastest, then G, then B,
        // which matches .cube ordering. Append alpha = 1 per entry.
        var floats = [Float]()
        floats.reserveCapacity(entries.count * 4)
        for e in entries {
            floats.append(e.x); floats.append(e.y); floats.append(e.z); floats.append(1.0)
        }
        let data = floats.withUnsafeBufferPointer { Data(buffer: $0) }
        return CubeLUT(dimension: size, data: data)
    }

    /// Largest cube grid we keep. 33³ is the cinema-standard preview size and
    /// applies smoothly to the live feed; bigger cubes are downsampled to this.
    static let maxGridSize = 33

    /// Trilinearly resamples a cube from `srcSize`³ to `dstSize`³. Index order is
    /// R fastest, then G, then B (the .cube convention), matching how `entries`
    /// were read and how the data is later packed for CIColorCube.
    private static func downsample(_ src: [SIMD3<Float>], from srcSize: Int, to dstSize: Int) -> [SIMD3<Float>] {
        func sample(_ r: Int, _ g: Int, _ b: Int) -> SIMD3<Float> {
            src[r + g * srcSize + b * srcSize * srcSize]
        }
        var out = [SIMD3<Float>](); out.reserveCapacity(dstSize * dstSize * dstSize)
        let scale = Float(srcSize - 1) / Float(dstSize - 1)
        for bi in 0..<dstSize {
            for gi in 0..<dstSize {
                for ri in 0..<dstSize {
                    // Map dst index → fractional src coordinate, trilinear blend.
                    func lerpAxis(_ i: Int) -> (Int, Int, Float) {
                        let f = Float(i) * scale
                        let lo = Int(f); let hi = min(lo + 1, srcSize - 1)
                        return (lo, hi, f - Float(lo))
                    }
                    let (r0, r1, rf) = lerpAxis(ri)
                    let (g0, g1, gf) = lerpAxis(gi)
                    let (b0, b1, bf) = lerpAxis(bi)
                    func mix(_ a: SIMD3<Float>, _ c: SIMD3<Float>, _ t: Float) -> SIMD3<Float> { a + (c - a) * t }
                    let c00 = mix(sample(r0,g0,b0), sample(r1,g0,b0), rf)
                    let c10 = mix(sample(r0,g1,b0), sample(r1,g1,b0), rf)
                    let c01 = mix(sample(r0,g0,b1), sample(r1,g0,b1), rf)
                    let c11 = mix(sample(r0,g1,b1), sample(r1,g1,b1), rf)
                    let c0 = mix(c00, c10, gf)
                    let c1 = mix(c01, c11, gf)
                    out.append(mix(c0, c1, bf))
                }
            }
        }
        return out
    }

    /// Applies a LUT treating input as raw 0–1 float code values.
    ///
    /// Uses plain CIColorCube (NOT CIColorCubeWithColorSpace).
    ///
    /// CIColorCubeWithColorSpace converts input values *from* the named space
    /// into the context's working space before the cube lookup — which is wrong
    /// for log transforms where we need raw code values to index the cube directly.
    ///
    /// Plain CIColorCube performs no color space conversion at any stage.
    /// The caller must ensure the input CIImage has no color space tag
    /// (created with [.colorSpace: NSNull()]) so CI doesn't insert an implicit
    /// conversion before the filter either.
    static func apply(_ lut: CubeLUT, to image: CIImage) -> CIImage {
        let f = CIFilter.colorCube()
        f.cubeDimension = Float(lut.dimension)
        f.cubeData      = lut.data
        f.inputImage    = image
        return (f.outputImage ?? image).cropped(to: image.extent)
    }
}
