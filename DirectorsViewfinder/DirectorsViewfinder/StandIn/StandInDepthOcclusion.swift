//
//  StandInDepthOcclusion.swift
//  DirectorsViewfinder
//
//  Depth-mask helper for capture-mode Stand In overlays.
//
//  The captured photo's depth map hides the parts of a rendered figure that
//  sit behind real objects. Each figure is masked at ITS OWN camera depth
//  (one shared depth mis-masks any multi-figure scene), the depth map is
//  sampled bilinearly (nearest-neighbour printed the low-res depth grid into
//  the mask edge), and the cut is FEATHERED over a depth band so stereo/LiDAR
//  noise doesn't punch speckle holes in a figure standing near real geometry.
//
//  Both the overlay renders and the photo depth map come from the same
//  landscape capture, so no orientation rotation is needed here — only the
//  aspect-fill crop (a 16:9 still sees the middle band of the 4:3 depth map).
//

import AVFoundation
import UIKit
import simd

/// One figure rendered alone on a transparent canvas, plus its camera-space
/// z-depth (what the depth map measures — distance along the optical axis).
struct StandInOverlayLayer {
    let image: UIImage
    let virtualDepthM: Float
}

enum StandInDepthOcclusion {

    /// Depth band (m) over which a figure fades out behind a real object.
    static let defaultFeatherM: Float = 0.30

    // MARK: - Pure math (testable)

    /// Visibility of a virtual pixel at `virtualDepthM` given the real scene
    /// depth: 1 = fully visible, 0 = fully occluded, smooth in between.
    /// The ramp spans [virtual − feather, virtual]: only real geometry
    /// decisively CLOSER than the figure occludes it, so depth noise at equal
    /// depth (figure placed against a wall) never erases the figure.
    static func visibility(realDepthM: Float,
                           virtualDepthM: Float,
                           featherM: Float = defaultFeatherM) -> Float {
        guard realDepthM.isFinite, realDepthM > 0.1, realDepthM < 50 else { return 1 }
        guard featherM > 0 else { return realDepthM < virtualDepthM ? 0 : 1 }
        let t = min(max((realDepthM - (virtualDepthM - featherM)) / featherM, 0), 1)
        return t * t * (3 - 2 * t) // smoothstep
    }

    /// Camera-space z-depth of a world point. Depth maps store distance along
    /// the optical axis, NOT euclidean distance — off-centre the two diverge,
    /// which mis-masked wide-lens edges when euclidean distance was used.
    static func cameraSpaceDepth(cameraTransform: simd_float4x4,
                                 worldPoint: SIMD3<Float>) -> Float {
        let p = simd_inverse(cameraTransform) * SIMD4<Float>(worldPoint, 1)
        return -p.z
    }

    /// Aspect-fill mapping from overlay pixel coordinates to depth-map
    /// coordinates (mirrors AVCaptureVideoPreviewLayer.resizeAspectFill, same
    /// as LiDARFocusMeasurer.depthPixel — hoisted out of the per-pixel loop).
    struct DepthMapping: Equatable {
        let invScale: Float
        let originX: Float
        let originY: Float

        func depthX(forOverlayX x: Int) -> Float { (Float(x) - originX) * invScale }
        func depthY(forOverlayY y: Int) -> Float { (Float(y) - originY) * invScale }

        static func aspectFill(overlay: CGSize, depth: CGSize) -> DepthMapping? {
            guard overlay.width > 0, overlay.height > 0,
                  depth.width > 0, depth.height > 0 else { return nil }
            let scale = max(overlay.width / depth.width, overlay.height / depth.height)
            let drawn = CGSize(width: depth.width * scale, height: depth.height * scale)
            return DepthMapping(invScale: Float(1 / scale),
                                originX: Float((overlay.width - drawn.width) * 0.5),
                                originY: Float((overlay.height - drawn.height) * 0.5))
        }
    }

    /// Bilinear depth sample with edge clamping. An invalid neighbour
    /// (NaN / near-zero hole) would poison the interpolation, so those
    /// fall back to the nearest sample.
    static func sampleDepthBilinear(_ base: UnsafePointer<Float32>,
                                    width: Int, height: Int, stride: Int,
                                    x: Float, y: Float) -> Float {
        let cx = min(max(x, 0), Float(width - 1))
        let cy = min(max(y, 0), Float(height - 1))
        let x0 = Int(cx), y0 = Int(cy)
        let x1 = min(x0 + 1, width - 1), y1 = min(y0 + 1, height - 1)
        let fx = cx - Float(x0), fy = cy - Float(y0)
        let d00 = base[y0 * stride + x0], d10 = base[y0 * stride + x1]
        let d01 = base[y1 * stride + x0], d11 = base[y1 * stride + x1]
        func valid(_ d: Float) -> Bool { d.isFinite && d > 0.1 }
        if valid(d00), valid(d10), valid(d01), valid(d11) {
            let top = d00 + (d10 - d00) * fx
            let bot = d01 + (d11 - d01) * fx
            return top + (bot - top) * fy
        }
        return base[(fy < 0.5 ? y0 : y1) * stride + (fx < 0.5 ? x0 : x1)]
    }

    /// Scales a premultiplied-RGBA8 buffer's pixels by the depth-derived
    /// visibility. Returns true if any pixel was attenuated.
    static func mask(pixels: inout [UInt8], width: Int, height: Int,
                     depthBase: UnsafePointer<Float32>,
                     depthW: Int, depthH: Int, depthStride: Int,
                     mapping: DepthMapping,
                     virtualDepthM: Float,
                     featherM: Float = defaultFeatherM) -> Bool {
        var removedAny = false
        pixels.withUnsafeMutableBufferPointer { buf in
            for y in 0..<height {
                let dy = mapping.depthY(forOverlayY: y)
                let row = y * width * 4
                for x in 0..<width {
                    let i = row + x * 4
                    guard buf[i + 3] > 8 else { continue }
                    let real = sampleDepthBilinear(depthBase,
                                                   width: depthW, height: depthH,
                                                   stride: depthStride,
                                                   x: mapping.depthX(forOverlayX: x), y: dy)
                    let v = visibility(realDepthM: real,
                                       virtualDepthM: virtualDepthM,
                                       featherM: featherM)
                    guard v < 0.999 else { continue }
                    removedAny = true
                    buf[i]     = UInt8(Float(buf[i]) * v)
                    buf[i + 1] = UInt8(Float(buf[i + 1]) * v)
                    buf[i + 2] = UInt8(Float(buf[i + 2]) * v)
                    buf[i + 3] = UInt8(Float(buf[i + 3]) * v)
                }
            }
        }
        return removedAny
    }

    // MARK: - Composite

    /// Masks each figure layer at its own depth, then composites far → near
    /// into one transparent overlay. Returns nil only when nothing renders.
    static func composite(layers: [StandInOverlayLayer],
                          depth: AVDepthData,
                          featherM: Float = defaultFeatherM) -> UIImage? {
        guard let firstCG = layers.first?.image.cgImage else { return nil }
        let width = firstCG.width
        let height = firstCG.height
        guard width > 0, height > 0 else { return nil }

        let converted = depth.converting(toDepthDataType: kCVPixelFormatType_DepthFloat32)
        let depthMap = converted.depthDataMap
        let depthW = CVPixelBufferGetWidth(depthMap)
        let depthH = CVPixelBufferGetHeight(depthMap)
        let mapping = DepthMapping.aspectFill(overlay: CGSize(width: width, height: height),
                                              depth: CGSize(width: depthW, height: depthH))

        CVPixelBufferLockBaseAddress(depthMap, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(depthMap, .readOnly) }
        let depthBase = CVPixelBufferGetBaseAddress(depthMap)?
            .assumingMemoryBound(to: Float32.self)
        let depthStride = CVPixelBufferGetBytesPerRow(depthMap) / MemoryLayout<Float32>.size

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        guard let canvas = CGContext(data: nil, width: width, height: height,
                                     bitsPerComponent: 8, bytesPerRow: width * 4,
                                     space: colorSpace, bitmapInfo: bitmapInfo)
        else { return nil }

        // Far → near so a nearer figure draws over a farther one it overlaps.
        for layer in layers.sorted(by: { $0.virtualDepthM > $1.virtualDepthM }) {
            guard let cg = layer.image.cgImage else { continue }
            var pixels = [UInt8](repeating: 0, count: width * height * 4)
            guard let ctx = CGContext(data: &pixels, width: width, height: height,
                                      bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: colorSpace, bitmapInfo: bitmapInfo)
            else { continue }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))

            if let depthBase, let mapping,
               layer.virtualDepthM.isFinite, layer.virtualDepthM > 0.2 {
                _ = mask(pixels: &pixels, width: width, height: height,
                         depthBase: depthBase,
                         depthW: depthW, depthH: depthH, depthStride: depthStride,
                         mapping: mapping,
                         virtualDepthM: layer.virtualDepthM,
                         featherM: featherM)
            }
            if let masked = ctx.makeImage() {
                canvas.draw(masked, in: CGRect(x: 0, y: 0, width: width, height: height))
            }
        }

        guard let out = canvas.makeImage() else { return nil }
        return UIImage(cgImage: out,
                       scale: layers[0].image.scale,
                       orientation: layers[0].image.imageOrientation)
    }
}
