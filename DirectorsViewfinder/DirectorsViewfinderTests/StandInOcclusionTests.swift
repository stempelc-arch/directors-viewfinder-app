//
//  StandInOcclusionTests.swift
//  DirectorsViewfinderTests
//
//  Locks the still-capture Stand In occlusion math: the feathered visibility
//  ramp, camera-space depth, the aspect-fill overlay→depth mapping, bilinear
//  depth sampling with invalid-sample fallback, per-figure masking, and the
//  far→near multi-figure composite. Also locks the AR configuration ladder
//  (occlusion features outrank 4K when a session config is rejected).
//

import Testing
import Foundation
import UIKit
import AVFoundation
import ImageIO
import simd
@testable import DirectorsViewfinder

@Suite("Stand In occlusion — visibility ramp")
struct OcclusionVisibilityTests {

    @Test func realGeometryClearlyInFrontOccludes() {
        #expect(StandInDepthOcclusion.visibility(realDepthM: 1.0, virtualDepthM: 4.0) == 0)
    }

    @Test func realGeometryBehindKeepsFigure() {
        #expect(StandInDepthOcclusion.visibility(realDepthM: 8.0, virtualDepthM: 4.0) == 1)
    }

    /// A figure standing against a wall (equal depth) must NOT be erased by
    /// depth noise — the ramp ends AT the virtual depth.
    @Test func equalDepthStaysVisible() {
        #expect(StandInDepthOcclusion.visibility(realDepthM: 4.0, virtualDepthM: 4.0) == 1)
    }

    @Test func rampIsSmoothAndMonotone() {
        let feather: Float = 0.30
        let virtual: Float = 3.0
        var last: Float = -1
        for i in 0...30 {
            let real = virtual - feather + Float(i) / 30 * feather
            let v = StandInDepthOcclusion.visibility(realDepthM: real,
                                                     virtualDepthM: virtual,
                                                     featherM: feather)
            #expect(v >= last)   // monotone non-decreasing across the band
            #expect(v >= 0 && v <= 1)
            last = v
        }
        // Midpoint of a smoothstep is exactly 0.5.
        let mid = StandInDepthOcclusion.visibility(realDepthM: virtual - feather / 2,
                                                   virtualDepthM: virtual,
                                                   featherM: feather)
        #expect(abs(mid - 0.5) < 0.001)
    }

    /// Invalid depth samples (holes, NaN, out-of-range) keep the figure —
    /// missing data must never punch holes in the overlay.
    @Test func invalidDepthKeepsFigure() {
        #expect(StandInDepthOcclusion.visibility(realDepthM: .nan, virtualDepthM: 3) == 1)
        #expect(StandInDepthOcclusion.visibility(realDepthM: 0, virtualDepthM: 3) == 1)
        #expect(StandInDepthOcclusion.visibility(realDepthM: 100, virtualDepthM: 3) == 1)
    }

    @Test func zeroFeatherIsHardStep() {
        #expect(StandInDepthOcclusion.visibility(realDepthM: 2.9, virtualDepthM: 3, featherM: 0) == 0)
        #expect(StandInDepthOcclusion.visibility(realDepthM: 3.1, virtualDepthM: 3, featherM: 0) == 1)
    }
}

@Suite("Stand In occlusion — camera-space depth")
struct OcclusionCameraDepthTests {

    @Test func identityCameraDepthIsNegZ() {
        let d = StandInDepthOcclusion.cameraSpaceDepth(cameraTransform: matrix_identity_float4x4,
                                                       worldPoint: SIMD3<Float>(0, 0, -3))
        #expect(abs(d - 3) < 1e-5)
    }

    /// Off-axis point: z-depth (what depth maps store) is SMALLER than the
    /// euclidean distance — the old code used euclidean and over-masked edges.
    @Test func offAxisZDepthLessThanEuclidean() {
        let p = SIMD3<Float>(2, 0, -3)
        let z = StandInDepthOcclusion.cameraSpaceDepth(cameraTransform: matrix_identity_float4x4,
                                                       worldPoint: p)
        #expect(abs(z - 3) < 1e-5)
        #expect(z < simd_length(p))
    }

    @Test func translatedRotatedCamera() {
        // Camera at (0,0,5) looking down -Z: a point at the origin is 5m deep.
        var t = matrix_identity_float4x4
        t.columns.3 = SIMD4<Float>(0, 0, 5, 1)
        let d = StandInDepthOcclusion.cameraSpaceDepth(cameraTransform: t,
                                                       worldPoint: SIMD3<Float>(0, 0, 0))
        #expect(abs(d - 5) < 1e-5)
    }
}

@Suite("Stand In occlusion — depth mapping + sampling")
struct OcclusionSamplingTests {

    /// 16:9 overlay over a 4:3 depth map: aspect-fill sees the middle band.
    @Test func sixteenNineOverFourThreeMapsMiddleBand() throws {
        let mapping = try #require(StandInDepthOcclusion.DepthMapping.aspectFill(
            overlay: CGSize(width: 3840, height: 2160),
            depth: CGSize(width: 640, height: 480)))
        // scale = max(3840/640, 2160/480) = 6 → drawn 3840×2880, originY = -360
        #expect(abs(mapping.depthX(forOverlayX: 1920) - 320) < 0.001)  // centre → centre
        #expect(abs(mapping.depthY(forOverlayY: 1080) - 240) < 0.001)
        #expect(abs(mapping.depthY(forOverlayY: 0) - 60) < 0.001)      // top row → row 60
    }

    @Test func matchingAspectIsDirectScale() throws {
        let mapping = try #require(StandInDepthOcclusion.DepthMapping.aspectFill(
            overlay: CGSize(width: 1920, height: 1080),
            depth: CGSize(width: 480, height: 270)))
        #expect(abs(mapping.depthX(forOverlayX: 0)) < 0.001)
        #expect(abs(mapping.depthX(forOverlayX: 1920) - 480) < 0.001)
        #expect(abs(mapping.depthY(forOverlayY: 540) - 135) < 0.001)
    }

    @Test func bilinearInterpolatesBetweenSamples() {
        let depths: [Float32] = [1, 2,
                                 3, 4]
        depths.withUnsafeBufferPointer { buf in
            let base = buf.baseAddress!
            #expect(abs(StandInDepthOcclusion.sampleDepthBilinear(
                base, width: 2, height: 2, stride: 2, x: 0.5, y: 0.5) - 2.5) < 1e-5)
            #expect(abs(StandInDepthOcclusion.sampleDepthBilinear(
                base, width: 2, height: 2, stride: 2, x: 0, y: 0) - 1) < 1e-5)
            #expect(abs(StandInDepthOcclusion.sampleDepthBilinear(
                base, width: 2, height: 2, stride: 2, x: 1, y: 1) - 4) < 1e-5)
            // Out-of-range coordinates clamp to the edge.
            #expect(abs(StandInDepthOcclusion.sampleDepthBilinear(
                base, width: 2, height: 2, stride: 2, x: -5, y: -5) - 1) < 1e-5)
        }
    }

    /// A depth hole (0 / NaN) must not be interpolated into its neighbours —
    /// the sampler falls back to the nearest raw sample.
    @Test func invalidNeighbourFallsBackToNearest() {
        let depths: [Float32] = [0, 2,
                                 3, 4]
        depths.withUnsafeBufferPointer { buf in
            let base = buf.baseAddress!
            let nearHole = StandInDepthOcclusion.sampleDepthBilinear(
                base, width: 2, height: 2, stride: 2, x: 0.1, y: 0.1)
            #expect(nearHole == 0)   // nearest is the hole itself → invalid → visible
            let nearValid = StandInDepthOcclusion.sampleDepthBilinear(
                base, width: 2, height: 2, stride: 2, x: 0.9, y: 0.1)
            #expect(nearValid == 2)
        }
    }
}

@Suite("Stand In occlusion — masking + composite")
struct OcclusionCompositeTests {

    /// Depth buffer: left half `nearM`, right half `farM`.
    private func makeDepthBuffer(width: Int, height: Int,
                                 nearM: Float, farM: Float) -> CVPixelBuffer {
        var buf: CVPixelBuffer?
        CVPixelBufferCreate(kCFAllocatorDefault, width, height,
                            kCVPixelFormatType_DepthFloat32, nil, &buf)
        let b = buf!
        CVPixelBufferLockBaseAddress(b, [])
        let stride = CVPixelBufferGetBytesPerRow(b) / MemoryLayout<Float32>.size
        let base = CVPixelBufferGetBaseAddress(b)!.assumingMemoryBound(to: Float32.self)
        for y in 0..<height {
            for x in 0..<width {
                base[y * stride + x] = x < width / 2 ? nearM : farM
            }
        }
        CVPixelBufferUnlockBaseAddress(b, [])
        return b
    }

    private func makeDepthData(width: Int, height: Int,
                               nearM: Float, farM: Float) throws -> AVDepthData {
        let buffer = makeDepthBuffer(width: width, height: height, nearM: nearM, farM: farM)
        let description: [String: Any] = [
            "Width": width,
            "Height": height,
            "BytesPerRow": CVPixelBufferGetBytesPerRow(buffer),
            "PixelFormat": Int(kCVPixelFormatType_DepthFloat32),
        ]
        let representation: [AnyHashable: Any] = [
            kCGImageAuxiliaryDataInfoDataDescription: description,
            kCGImageAuxiliaryDataInfoData: pixelData(of: buffer) as CFData,
        ]
        return try AVDepthData(fromDictionaryRepresentation: representation)
    }

    private func pixelData(of buffer: CVPixelBuffer) -> Data {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let bpr = CVPixelBufferGetBytesPerRow(buffer)
        let h = CVPixelBufferGetHeight(buffer)
        return Data(bytes: CVPixelBufferGetBaseAddress(buffer)!, count: bpr * h)
    }

    /// Solid-colour opaque square.
    private func solidImage(_ color: UIColor, size: CGSize) -> UIImage {
        UIGraphicsImageRenderer(size: size, format: {
            let f = UIGraphicsImageRendererFormat()
            f.scale = 1
            return f
        }()).image { ctx in
            color.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
        }
    }

    private func rgba(of image: UIImage, x: Int, y: Int) -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
        let cg = image.cgImage!
        var pixels = [UInt8](repeating: 0, count: cg.width * cg.height * 4)
        let ctx = CGContext(data: &pixels, width: cg.width, height: cg.height,
                            bitsPerComponent: 8, bytesPerRow: cg.width * 4,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        let i = (y * cg.width + x) * 4
        return (pixels[i], pixels[i + 1], pixels[i + 2], pixels[i + 3])
    }

    @Test func maskHidesOnlyOccludedHalf() {
        let w = 32, h = 32
        var pixels = [UInt8](repeating: 255, count: w * h * 4)   // opaque white
        let depthBuffer = makeDepthBuffer(width: 16, height: 16, nearM: 1.0, farM: 10.0)
        CVPixelBufferLockBaseAddress(depthBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(depthBuffer, .readOnly) }
        let stride = CVPixelBufferGetBytesPerRow(depthBuffer) / MemoryLayout<Float32>.size
        let base = CVPixelBufferGetBaseAddress(depthBuffer)!.assumingMemoryBound(to: Float32.self)
        let mapping = StandInDepthOcclusion.DepthMapping.aspectFill(
            overlay: CGSize(width: w, height: h), depth: CGSize(width: 16, height: 16))!

        let removed = StandInDepthOcclusion.mask(
            pixels: &pixels, width: w, height: h,
            depthBase: base, depthW: 16, depthH: 16, depthStride: stride,
            mapping: mapping, virtualDepthM: 5.0)

        #expect(removed)
        #expect(pixels[(16 * w + 2) * 4 + 3] == 0)        // left: real 1m < 5m → hidden
        #expect(pixels[(16 * w + (w - 2)) * 4 + 3] == 255) // right: real 10m > 5m → kept
    }

    @Test func compositeMasksEachFigureAtItsOwnDepth() throws {
        let size = CGSize(width: 32, height: 32)
        // Real scene: left half at 3m, right half at 30m (open).
        let depth = try makeDepthData(width: 16, height: 16, nearM: 3.0, farM: 30.0)
        // Near figure (1.5m) is IN FRONT of the 3m wall — must survive everywhere.
        // Far figure (5m) is BEHIND the 3m wall on the left — hidden there only.
        let near = StandInOverlayLayer(image: solidImage(.red, size: size), virtualDepthM: 1.5)
        let far  = StandInOverlayLayer(image: solidImage(.blue, size: size), virtualDepthM: 5.0)

        let outNearOnly = try #require(StandInDepthOcclusion.composite(layers: [near], depth: depth))
        #expect(rgba(of: outNearOnly, x: 2, y: 16).a == 255)   // near figure never masked

        let outFarOnly = try #require(StandInDepthOcclusion.composite(layers: [far], depth: depth))
        #expect(rgba(of: outFarOnly, x: 2, y: 16).a == 0)      // behind the 3m wall
        #expect(rgba(of: outFarOnly, x: 29, y: 16).a == 255)   // open on the right

        // Together (input deliberately near-first): near draws OVER far.
        let out = try #require(StandInDepthOcclusion.composite(layers: [near, far], depth: depth))
        let left = rgba(of: out, x: 2, y: 16)
        #expect(left.a == 255)
        #expect(left.r > 200 && left.b < 60)                   // red (near) won the overlap
    }

    @Test func compositeWithEmptyLayersIsNil() throws {
        let depth = try makeDepthData(width: 8, height: 8, nearM: 1, farM: 10)
        #expect(StandInDepthOcclusion.composite(layers: [], depth: depth) == nil)
    }
}

@Suite("Stand In AR config ladder")
struct StandInARConfigLadderTests {

    typealias Plan = StandInCoordinator.ARConfigPlan

    @Test func fullSupportLadderDrops4KFirstOcclusionLast() {
        let l0 = Plan.plan(level: 0, supports4K: true, supportsPersonOcclusion: true, supportsMesh: true)
        #expect(l0 == Plan(use4K: true, personOcclusion: true, sceneMesh: true))
        let l1 = Plan.plan(level: 1, supports4K: true, supportsPersonOcclusion: true, supportsMesh: true)
        #expect(l1 == Plan(use4K: false, personOcclusion: true, sceneMesh: true))
        let l2 = Plan.plan(level: 2, supports4K: true, supportsPersonOcclusion: true, supportsMesh: true)
        #expect(l2 == Plan(use4K: false, personOcclusion: false, sceneMesh: true))
        let l3 = Plan.plan(level: 3, supports4K: true, supportsPersonOcclusion: true, supportsMesh: true)
        #expect(l3 == Plan(use4K: false, personOcclusion: false, sceneMesh: false))
    }

    @Test func unsupportedFeaturesNeverEnabled() {
        let p = Plan.plan(level: 0, supports4K: false, supportsPersonOcclusion: false, supportsMesh: false)
        #expect(p == Plan(use4K: false, personOcclusion: false, sceneMesh: false))
    }
}
