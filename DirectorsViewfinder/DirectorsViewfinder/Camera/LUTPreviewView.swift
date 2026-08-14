//
//  LUTPreviewView.swift
//  DirectorsViewfinder
//
//  Metal-backed overlay that renders CIImage frames processed by
//  ColorPipelineEngine on top of the native AVCaptureVideoPreviewLayer.
//
//  Rotation: videoDataOutput delivers frames in the sensor's native landscape
//  orientation. We apply the same 90° portrait rotation that
//  AVCaptureVideoPreviewLayer does automatically, so the graded image aligns
//  perfectly with the native preview.
//

import MetalKit
import CoreImage
import SwiftUI

// MARK: - SwiftUI wrapper

struct LUTPreviewView: UIViewRepresentable {
    let latestFrame: CIImage?
    /// The display colour space the processed frame is encoded in (Rec.709 / DCI-P3 for a
    /// graded look). `nil` for the flat log view → raw passthrough. Tagging the drawable
    /// stops the iPhone's P3 display from re-interpreting Rec.709 values as P3 (which
    /// over-saturated the live grade).
    var outputColorSpace: CGColorSpace? = nil

    func makeUIView(context: Context) -> LUTMTKView {
        LUTMTKView()
    }

    func updateUIView(_ uiView: LUTMTKView, context: Context) {
        uiView.contentColorSpace = outputColorSpace   // draw() applies it to layer + destination
        if let frame = latestFrame {
            uiView.render(frame)
        }
    }
}

// MARK: - Metal view

final class LUTMTKView: MTKView {

    private let ciContext: CIContext
    /// Reused across frames — a command queue is expensive to build and is meant to be
    /// long-lived. Allocating one per `draw()` (per frame) stuttered the graded preview.
    private let commandQueue: MTLCommandQueue?
    private var currentImage: CIImage?
    /// Display colour space for the drawable contents (set per frame by the wrapper).
    /// `nil` → leave the drawable's default (raw passthrough, for the flat log view).
    var contentColorSpace: CGColorSpace?

    override init(frame: CGRect, device: MTLDevice?) {
        let gpu = device ?? MTLCreateSystemDefaultDevice()!
        // Working space NSNull so the CIColorCube lookups index on raw code values
        // (the graded CIImage carries no colour-space tag). Output is tagged PER FRAME
        // via the render destination's colour space — mirroring the capture path's
        // `createCGImage(colorSpace:)` — so the live monitor colour-matches the capture.
        ciContext = CIContext(mtlDevice: gpu, options: [
            .workingColorSpace: NSNull()
        ])
        commandQueue = gpu.makeCommandQueue()
        super.init(frame: frame, device: gpu)
        commonInit()
    }

    required init(coder: NSCoder) {
        let gpu = MTLCreateSystemDefaultDevice()!
        ciContext = CIContext(mtlDevice: gpu)
        commandQueue = gpu.makeCommandQueue()
        super.init(coder: coder)
        commonInit()
    }

    private func commonInit() {
        framebufferOnly       = false
        enableSetNeedsDisplay = true
        isPaused              = true
        clearColor            = MTLClearColorMake(0, 0, 0, 1)
        colorPixelFormat      = .bgra8Unorm
        isOpaque              = true
        autoResizeDrawable    = true   // drawable tracks view bounds × screen scale
        autoresizingMask      = [.flexibleWidth, .flexibleHeight]
    }

    func render(_ image: CIImage) {
        currentImage = image
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        // The content's display colour space (Rec.709 / DCI-P3 for a graded look; sRGB
        // as a flat default for the log view). We tag BOTH the layer (so the compositor
        // interprets the drawable correctly) AND the render destination below (so Core
        // Image tags the output exactly like the capture's `createCGImage(colorSpace:)`),
        // making the live monitor colour-match the capture instead of expanding Rec.709
        // into the display's P3.
        let displaySpace = contentColorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)
        (layer as? CAMetalLayer)?.colorspace = displaySpace

        guard let raw = currentImage,
              let drawable = currentDrawable,
              let commandBuffer = commandQueue?.makeCommandBuffer()
        else { return }

        // ── Orientation ──────────────────────────────────────────────────────
        // Rotation is applied upstream in LUTOutputDelegate via .oriented(.left)
        // before the frame is published. By the time it arrives here the image is
        // already portrait — just scale to fill the drawable.
        //
        // CIImage origin is bottom-left; MTKView drawable origin is also
        // bottom-left, so they match without any Y-flip.

        // ── Normalise extent to origin (0,0) ────────────────────────────────
        // CIColorCube and other CI filters can produce images with non-zero
        // extent origins. Translate to (0,0) before scaling or the image
        // will be offset/rotated on screen.
        let normalised = raw.transformed(by: CGAffineTransform(
            translationX: -raw.extent.origin.x,
            y:            -raw.extent.origin.y))

        // ── Scale to fill drawable (matches AVCaptureVideoPreviewLayer .resizeAspectFill) ─
        let dw = CGFloat(drawableSize.width)
        let dh = CGFloat(drawableSize.height)
        let iw = normalised.extent.width
        let ih = normalised.extent.height

        let s  = max(dw / iw, dh / ih)
        let tx = (dw - iw * s) / 2
        let ty = (dh - ih * s) / 2

        let scaled = normalised
            .transformed(by: CGAffineTransform(scaleX: s, y: s))
            .transformed(by: CGAffineTransform(translationX: tx, y: ty))

        // ── Render to Metal drawable ─────────────────────────────────────────
        let destination = CIRenderDestination(
            width:       Int(drawableSize.width),
            height:      Int(drawableSize.height),
            pixelFormat: .bgra8Unorm,
            commandBuffer: commandBuffer,
            mtlTextureProvider: { [weak drawable] () -> MTLTexture in
                drawable!.texture
            }
        )
        // Tag the output the same way the capture's createCGImage does. With the
        // context's working space NSNull this performs NO conversion of the raw cube
        // values — it just labels them — so the compositor (layer colour space above)
        // maps them to the panel identically to the captured still.
        destination.colorSpace = displaySpace

        _ = try? ciContext.startTask(toRender: scaled, to: destination)
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }
}
