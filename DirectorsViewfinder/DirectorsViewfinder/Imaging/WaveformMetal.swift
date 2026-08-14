//
//  WaveformMetal.swift
//  DirectorsViewfinder
//
//  GPU waveform renderer. Drives Waveform.metal:
//    1. wrap the camera BGRA buffer as an MTLTexture (zero-copy via a texture
//       cache),
//    2. clear a counter buffer and run the accumulate kernel (every pixel
//       scatter-adds into its column/value cell),
//    3. find the peak count, then run the resolve kernel to write a tinted
//       waveform texture,
//    4. read that texture back into a CGImage for the SwiftUI view.
//
//  All the per-pixel work happens on the GPU — no CPU loop over the frame — so
//  it's smooth and lag-free at full input resolution.
//

import Metal
import CoreVideo
import CoreGraphics

final class WaveformMetal {

    enum Mode: UInt32 { case luma = 0, rgb = 1 }

    static let shared = WaveformMetal()

    // Output waveform texture resolution. High enough that it's not upscaled
    // much on screen (so texels don't show as blocks), and the resolve shader
    // also softens vertically.
    private let cols = 960
    private let bins = 540

    private let device: MTLDevice?
    private let queue: MTLCommandQueue?
    private var accumulate: MTLComputePipelineState?
    private var resolve: MTLComputePipelineState?
    private var colmax: MTLComputePipelineState?
    private var textureCache: CVMetalTextureCache?

    // Reused GPU buffers.
    private var countsBuffer: MTLBuffer?
    private var colMaxBuffer: MTLBuffer?
    private var outTexture: MTLTexture?

    private struct WaveParams {
        var cols: UInt32; var bins: UInt32
        var srcW: UInt32; var srcH: UInt32
        var mode: UInt32
    }

    private init() {
        device = MTLCreateSystemDefaultDevice()
        queue = device?.makeCommandQueue()
        guard let device else { return }

        if let lib = device.makeDefaultLibrary() {
            accumulate = Self.pipeline(device, lib, "waveform_accumulate")
            resolve    = Self.pipeline(device, lib, "waveform_resolve")
            colmax     = Self.pipeline(device, lib, "waveform_colmax")
        }

        CVMetalTextureCacheCreate(nil, nil, device, nil, &textureCache)

        let planeCells = cols * bins
        countsBuffer = device.makeBuffer(length: planeCells * 4 * MemoryLayout<UInt32>.stride,
                                         options: .storageModeShared)
        colMaxBuffer = device.makeBuffer(length: cols * MemoryLayout<UInt32>.stride,
                                         options: .storageModeShared)

        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm, width: cols, height: bins, mipmapped: false)
        desc.usage = [.shaderWrite, .shaderRead]
        desc.storageMode = .shared
        outTexture = device.makeTexture(descriptor: desc)
    }

    private static func pipeline(_ device: MTLDevice, _ lib: MTLLibrary,
                                 _ name: String) -> MTLComputePipelineState? {
        guard let fn = lib.makeFunction(name: name) else { return nil }
        return try? device.makeComputePipelineState(function: fn)
    }

    var isAvailable: Bool {
        device != nil && accumulate != nil && resolve != nil && colmax != nil
    }

    /// Renders BOTH waveform images (luma + overlaid RGB) from one BGRA buffer.
    /// The frame is scattered into the counter buffer once, then resolved twice —
    /// avoids redundant per-pixel work. Returns nil if Metal is unavailable.
    func makeImages(from pixelBuffer: CVPixelBuffer) -> (luma: CGImage?, rgb: CGImage?)? {
        guard let queue, let accumulate, let colmax,
              let cache = textureCache,
              let counts = countsBuffer, let colMax = colMaxBuffer else { return nil }
        guard CVPixelBufferGetPixelFormatType(pixelBuffer) == kCVPixelFormatType_32BGRA else { return nil }

        let srcW = CVPixelBufferGetWidth(pixelBuffer)
        let srcH = CVPixelBufferGetHeight(pixelBuffer)
        guard srcW > 0, srcH > 0 else { return nil }

        // Wrap the camera buffer as a Metal texture (BGRA8).
        var cvTexOut: CVMetalTexture?
        let status = CVMetalTextureCacheCreateTextureFromImage(
            nil, cache, pixelBuffer, nil, .bgra8Unorm, srcW, srcH, 0, &cvTexOut)
        guard status == kCVReturnSuccess,
              let cvTex = cvTexOut,
              let srcTex = CVMetalTextureGetTexture(cvTex) else { return nil }

        // mode in the shared params is only read by colmax/resolve; accumulate
        // fills all planes regardless. Use rgb mode for colmax so the peak covers
        // R/G/B (luma peak ≤ rgb peak, so this normalisation works for both).
        var params = WaveParams(cols: UInt32(cols), bins: UInt32(bins),
                                srcW: UInt32(srcW), srcH: UInt32(srcH),
                                mode: Mode.rgb.rawValue)

        memset(counts.contents(), 0, counts.length)

        guard let cmd = queue.makeCommandBuffer() else { return nil }
        if let enc = cmd.makeComputeCommandEncoder() {
            enc.setComputePipelineState(accumulate)
            enc.setTexture(srcTex, index: 0)
            enc.setBuffer(counts, offset: 0, index: 0)
            enc.setBytes(&params, length: MemoryLayout<WaveParams>.stride, index: 1)
            let tg = MTLSize(width: 16, height: 16, depth: 1)
            let grid = MTLSize(width: (srcW + 15) / 16, height: (srcH + 15) / 16, depth: 1)
            enc.dispatchThreadgroups(grid, threadsPerThreadgroup: tg)
            enc.endEncoding()
        }
        if let enc = cmd.makeComputeCommandEncoder() {
            enc.setComputePipelineState(colmax)
            enc.setBuffer(counts, offset: 0, index: 0)
            enc.setBuffer(colMax, offset: 0, index: 1)
            enc.setBytes(&params, length: MemoryLayout<WaveParams>.stride, index: 2)
            let w = min(colmax.maxTotalThreadsPerThreadgroup, 256)
            enc.dispatchThreadgroups(MTLSize(width: (cols + w - 1) / w, height: 1, depth: 1),
                                     threadsPerThreadgroup: MTLSize(width: w, height: 1, depth: 1))
            enc.endEncoding()
        }
        cmd.commit()
        cmd.waitUntilCompleted()

        var peak: Float = 0
        let colPtr = colMax.contents().bindMemory(to: UInt32.self, capacity: cols)
        for i in 0..<cols { peak = max(peak, Float(colPtr[i])) }
        if peak <= 0 { peak = 1 }

        let luma = resolveImage(counts: counts, peak: peak, mode: .luma)
        let rgb  = resolveImage(counts: counts, peak: peak, mode: .rgb)
        return (luma, rgb)
    }

    private func resolveImage(counts: MTLBuffer, peak: Float, mode: Mode) -> CGImage? {
        guard let queue, let resolve, let outTex = outTexture else { return nil }
        var params = WaveParams(cols: UInt32(cols), bins: UInt32(bins),
                                srcW: 0, srcH: 0, mode: mode.rawValue)
        var pk = peak
        guard let cmd = queue.makeCommandBuffer(),
              let enc = cmd.makeComputeCommandEncoder() else { return nil }
        enc.setComputePipelineState(resolve)
        enc.setTexture(outTex, index: 0)
        enc.setBuffer(counts, offset: 0, index: 0)
        enc.setBytes(&params, length: MemoryLayout<WaveParams>.stride, index: 1)
        enc.setBytes(&pk, length: MemoryLayout<Float>.stride, index: 2)
        let tg = MTLSize(width: 16, height: 16, depth: 1)
        let grid = MTLSize(width: (cols + 15) / 16, height: (bins + 15) / 16, depth: 1)
        enc.dispatchThreadgroups(grid, threadsPerThreadgroup: tg)
        enc.endEncoding()
        cmd.commit()
        cmd.waitUntilCompleted()
        return cgImage(from: outTex)
    }

    /// Copies the output texture into a CGImage (premultiplied RGBA8).
    private func cgImage(from tex: MTLTexture) -> CGImage? {
        let w = tex.width, h = tex.height
        let rowBytes = w * 4
        var bytes = [UInt8](repeating: 0, count: rowBytes * h)
        tex.getBytes(&bytes, bytesPerRow: rowBytes,
                     from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        return bytes.withUnsafeMutableBytes { raw -> CGImage? in
            guard let ctx = CGContext(
                data: raw.baseAddress, width: w, height: h,
                bitsPerComponent: 8, bytesPerRow: rowBytes,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return nil }
            return ctx.makeImage()
        }
    }
}
