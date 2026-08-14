//
//  CaptureRenderer.swift
//  DirectorsViewfinder
//
//  The single non-destructive composite for a stored Capture. With RAW capture
//  the master is the CLEAN sensor image; every visible layer is re-applied here
//  on demand, in order:
//
//      developed master → grade (LUT) → FOV bars → metadata overlay
//
//  This keeps the DNG untouched while gallery thumbnails, the detail view, the
//  share sheet, and PDF reports all show the same fully-composited frame. Each
//  layer is independently toggleable for callers that want a cleaner variant
//  (e.g. PDF "no overlays").
//

import CoreImage
import UIKit

enum CaptureRenderer {

    /// Context for the RAW grade → UIImage rasterization step. The pipeline
    /// output (log/LUT-encoded) is already display-referred — we treat the values
    /// as-is (no working-space gamma re-management) by tagging output to sRGB
    /// without a linear working space, so what the LUT produced is what we show.
    private static let ciContext = CIContext(options: [
        .cacheIntermediates: false,
        .workingColorSpace: NSNull()
    ])

    /// Rasterizes a CIImage to an upright UIImage, tagged with the grade's output
    /// display space (Rec.709 by default, DCI-P3 for DCI-P3 film variants) so the
    /// already-encoded pixels colour-manage correctly — matching the Luts preview.
    private static func renderUIImage(from ci: CIImage,
                                      colorSpace: CGColorSpace? = CGColorSpace(name: CGColorSpace.itur_709)) -> UIImage? {
        guard let space = colorSpace,
              let cg = ciContext.createCGImage(ci, from: ci.extent,
                                               format: .RGBA8,
                                               colorSpace: space) else { return nil }
        return UIImage(cgImage: cg, scale: 1, orientation: .up)
    }

    // MARK: Cinema-frame cropping
    //
    // The viewfinder always frames to the selected cinema aspect (e.g. 1.85:1).
    // The captured master, however, is the full phone-sensor frame, so the
    // gallery/report must crop it to that same aspect or it shows MORE than the
    // viewfinder did (extra sky/foreground). These are the single source of truth
    // for that crop — PDFReporter forwards to them so every surface agrees.

    /// The centred crop RECT (in the source's point size) that yields `ratio`
    /// (width/height) from a source of `size`. Pure + testable — no drawing.
    /// If the source is already wider than the target it crops the sides; if
    /// taller, it crops top/bottom. Never upscales.
    static func aspectCropRect(for size: CGSize, ratio: Double) -> CGRect {
        guard size.width > 0, size.height > 0, ratio > 0 else {
            return CGRect(origin: .zero, size: size)
        }
        let srcRatio = Double(size.width / size.height)
        if srcRatio > ratio {
            // Source too wide → crop the sides.
            let w = CGFloat(ratio) * size.height
            return CGRect(x: (size.width - w) / 2, y: 0, width: w, height: size.height)
        } else {
            // Source too tall (or equal) → crop top/bottom.
            let h = size.width / CGFloat(ratio)
            return CGRect(x: 0, y: (size.height - h) / 2, width: size.width, height: h)
        }
    }

    /// Returns `image` centre-cropped to the given aspect `ratio` (width/height).
    /// Returns the input unchanged if it's already at that aspect.
    static func cropToAspect(_ image: UIImage, ratio: Double) -> UIImage {
        cropToAspect(image, ratio: ratio, opaque: true)
    }

    /// Same crop as `cropToAspect(_:ratio:)`, with optional alpha preservation for
    /// overlay layers that must stay transparent while matching the base frame.
    static func cropToAspect(_ image: UIImage, ratio: Double, opaque: Bool) -> UIImage {
        let crop = aspectCropRect(for: image.size, ratio: ratio)
        // Already at the target aspect (within a pixel) → no-op.
        if abs(crop.width - image.size.width) < 1, abs(crop.height - image.size.height) < 1 {
            return image
        }
        let fmt = UIGraphicsImageRendererFormat.default()
        fmt.scale = image.scale
        fmt.opaque = opaque
        return UIGraphicsImageRenderer(size: crop.size, format: fmt).image { _ in
            // Draw the full image shifted so the crop rect aligns to the origin.
            image.draw(at: CGPoint(x: -crop.minX, y: -crop.minY))
        }
    }

    /// Applies the full cinema frame to a developed master: tooWide bars (when the
    /// cinema FOV is wider than the phone could see) then a crop to the recorded
    /// aspect. This is exactly what the live viewfinder displayed, so the gallery
    /// thumbnail/detail matches the framing the operator saw.
    static func cinemaFramed(_ image: UIImage, fovRatio: Double, aspect: AspectRatio) -> UIImage {
        cinemaFramed(image, fovRatio: fovRatio, aspect: aspect, opaque: true)
    }

    /// Applies the same cinema frame while optionally preserving transparency.
    /// Used by Review's sun/moon overlay so the overlay receives the exact same
    /// bars/crop transform as the review image without painting a black backing.
    static func cinemaFramed(_ image: UIImage, fovRatio: Double, aspect: AspectRatio, opaque: Bool) -> UIImage {
        var img = image
        if fovRatio > 1.0 {
            img = opaque
                ? BarsRenderer.composite(image: img, fovRatio: fovRatio, aspectRatio: aspect)
                : transparentFOVComposite(image: img, fovRatio: fovRatio)
        }
        return cropToAspect(img, ratio: aspect.ratio, opaque: opaque)
    }

    private static func transparentFOVComposite(image: UIImage, fovRatio: Double) -> UIImage {
        guard fovRatio > 1.0 else { return image }
        let canvasSize = image.size
        let imgScale = CGFloat(1.0 / fovRatio)
        let destRect = CGRect(
            x: (canvasSize.width - canvasSize.width * imgScale) / 2,
            y: (canvasSize.height - canvasSize.height * imgScale) / 2,
            width: canvasSize.width * imgScale,
            height: canvasSize.height * imgScale
        )
        let fmt = UIGraphicsImageRendererFormat.default()
        fmt.scale = image.scale
        fmt.opaque = false
        return UIGraphicsImageRenderer(size: canvasSize, format: fmt).image { _ in
            image.draw(in: destRect)
        }
    }

    struct Layers {
        var grade = true
        var bars = true
        var metadata = true
        static let all = Layers()
        static let clean = Layers(grade: false, bars: false, metadata: false)
        static let gradedOnly = Layers(grade: true, bars: false, metadata: false)
    }

    // MARK: Thumbnail cache

    /// Caches small composited thumbnails so the gallery doesn't re-develop a
    /// full 48MP ProRAW DNG on every scroll/redraw (that caused the lag + the
    /// gesture-gate timeouts). Keyed by capture id + grade + grade-on flag AND
    /// the requested size — different surfaces ask for 320/640/1080/2048, and
    /// without the size in the key whichever rendered first was returned to
    /// everyone (the widget's 640 blurred the gallery's 1080 rows; the Review
    /// full-res share could get a 640 back).
    private static let thumbCache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>(); c.countLimit = 200; return c
    }()

    /// Per-capture cache generation. NSCache can't enumerate keys, so per-size
    /// removal is impossible — invalidation bumps the capture's generation
    /// instead (stale entries age out via the count limit). Lock-guarded: the
    /// loaders run off-main while invalidation happens on main.
    nonisolated(unsafe) private static var thumbGenerations: [UUID: Int] = [:]
    private static let thumbGenLock = NSLock()

    private static func thumbGeneration(for id: UUID) -> Int {
        thumbGenLock.lock(); defer { thumbGenLock.unlock() }
        return thumbGenerations[id] ?? 0
    }

    private static func thumbKey(id: UUID, gradeLUTID: String?, gradeCameraID: String?,
                                 graded: Bool, fovRatio: Double, aspectID: String,
                                 maxDimension: CGFloat) -> NSString {
        "\(id.uuidString)|g\(thumbGeneration(for: id))|\(gradeLUTID ?? "")|\(gradeCameraID ?? "")|\(graded)|f\(fovRatio)|a\(aspectID)|\(Int(maxDimension))" as NSString
    }

    /// A cached, downscaled thumbnail for grids (gallery / project detail).
    /// Develops + grades once, then reuses. `graded` toggles the LUT layer.
    static func thumbnail(for capture: Capture, graded: Bool = true,
                          maxDimension: CGFloat = 320) -> UIImage? {
        let key = thumbKey(id: capture.id, gradeLUTID: capture.gradeLUTID,
                           gradeCameraID: capture.gradeCameraID,
                           graded: graded, fovRatio: capture.fovRatio,
                           aspectID: capture.captureAspectRatioID,
                           maxDimension: maxDimension)
        if let cached = thumbCache.object(forKey: key) { return cached }
        var layers = Layers.all
        layers.grade = graded
        guard let full = render(capture, layers: layers) else { return nil }
        let thumb = downscaled(full, maxDimension: maxDimension)
        thumbCache.setObject(thumb, forKey: key)
        return thumb
    }

    /// Plain-value description of what a thumbnail needs — safe to pass to a
    /// background task (SwiftData models aren't). Build it on the main actor.
    struct ThumbRequest: Sendable {
        let id: UUID
        let sourceName: String
        let proxyName: String?
        let isRAW: Bool
        let gradeLUTID: String?
        let gradeCameraID: String?
        let fovRatio: Double
        let aspectID: String
        /// Two-layer fast capture: graded + log HEIC names (nil for RAW/legacy).
        let gradedName: String?
        let logName: String?
    }

    static func thumbRequest(for capture: Capture) -> ThumbRequest {
        let src = capture.processedFilename ?? capture.originalFilename
        let aspect = aspectRatio(for: capture)
        return ThumbRequest(
            id: capture.id, sourceName: src, proxyName: capture.proxyFilename,
            isRAW: CaptureStore.isRAW(src),
            gradeLUTID: capture.gradeLUTID, gradeCameraID: capture.gradeCameraID,
            fovRatio: capture.fovRatio, aspectID: aspect.id,
            gradedName: capture.gradedFilename, logName: capture.logFilename)
    }

    /// Develops + saves a small graded JPEG proxy for a capture, returns the
    /// proxy filename. Run OFF the main thread shortly after capture so the
    /// gallery can load instantly later without developing the full ProRAW.
    static func generateProxy(for req: ThumbRequest, maxDimension: CGFloat = 640) -> String? {
        guard let thumb = thumbnail(for: req, maxDimension: maxDimension, allowProxy: false) else { return nil }
        return CaptureStore.saveProxy(thumb)
    }

    /// Develops + caches a thumbnail from a plain request. Thread-safe (uses
    /// CoreImage + CGContext, never UIGraphics, so it works off the main thread).
    /// The cinema frame (tooWide bars + aspect crop) is applied so grid thumbnails
    /// match the framing the viewfinder showed and the detail view renders.
    static func thumbnail(for req: ThumbRequest, graded: Bool = true,
                          maxDimension: CGFloat = 320, allowProxy: Bool = true) -> UIImage? {
        let key = thumbKey(id: req.id, gradeLUTID: req.gradeLUTID,
                           gradeCameraID: req.gradeCameraID,
                           graded: graded, fovRatio: req.fovRatio,
                           aspectID: req.aspectID,
                           maxDimension: maxDimension)
        if let cached = thumbCache.object(forKey: key) { return cached }

        // Resolve via the AnamorphicEngine so synthesized native-desqueeze ids
        // ("ana2.66") and other non-standard ratios crop correctly — a plain
        // `AspectRatio.all` lookup misses them and falls back to `.standard`,
        // baking the thumbnail at the wrong aspect (the gallery's view-level
        // `.aspectRatio` container hid this, but the widget's bare image showed it).
        let aspect = AnamorphicEngine.resolveAspect(id: req.aspectID) ?? AspectRatio.standard
        // Crop the (small) thumb to the cinema frame, then cache + return. Crop is
        // idempotent, so re-framing an already-framed proxy is a safe no-op.
        func framedThumb(_ image: UIImage) -> UIImage {
            let framed = cinemaFramed(image, fovRatio: req.fovRatio, aspect: aspect)
            thumbCache.setObject(framed, forKey: key)
            return framed
        }

        // Fastest path: two-layer fast capture stores ready HEICs. Grade-on → the
        // graded layer; grade-off → the log layer. Just load + downscale, no
        // develop or pipeline. (These ARE full-pipeline frames, so no proxy needed.)
        if let gradedName = req.gradedName {
            let pick = graded ? gradedName : (req.logName ?? gradedName)
            if let img = UIImage(contentsOfFile: CaptureStore.url(for: pick).path) {
                return framedThumb(downscaled(img, maxDimension: maxDimension))
            }
        }

        // Fast path: a pre-baked proxy JPEG loads instantly (no ProRAW develop).
        if allowProxy, graded, let proxy = req.proxyName,
           let img = UIImage(contentsOfFile: CaptureStore.url(for: proxy).path) {
            return framedThumb(img)
        }

        // Build a graded CIImage. RAW develops to APPLE LOG → engine-mirroring
        // pipeline (matches the viewfinder); non-RAW loads the JPEG → GradeRenderer.
        let graded2: CIImage?
        if req.isRAW {
            if let sceneLinear = CaptureStore.workingCIImage(named: req.sourceName) {
                graded2 = graded
                    ? LogPipeline.apply(sceneLinear: sceneLinear, gradeLUTID: req.gradeLUTID, cameraID: req.gradeCameraID)
                    : LogPipeline.apply(sceneLinear: sceneLinear, gradeLUTID: nil, cameraID: req.gradeCameraID)
            } else {
                graded2 = nil
            }
        } else if let loaded = CaptureStore.image(named: req.sourceName) {
            let g = graded ? GradeRenderer.apply(gradeLUTID: req.gradeLUTID, to: loaded) : loaded
            graded2 = CIImage(image: g)
        } else {
            graded2 = nil
        }
        guard let ci = graded2 else {
            AppLog.lut.error("[CaptureRenderer] thumbnail develop failed for \(req.sourceName)")
            return nil
        }

        // Downscale in CoreImage (thread-safe) and rasterize via CGContext.
        let extent = ci.extent
        let longest = max(extent.width, extent.height)
        let scale = longest > maxDimension && longest > 0 ? maxDimension / longest : 1
        let scaled = scale < 1 ? ci.transformed(by: CGAffineTransform(scaleX: scale, y: scale)) : ci
        // Tag the grade's actual output space (Rec.709 / DCI-P3) so grid thumbnails
        // colour-manage IDENTICALLY to the gallery detail render — previously this
        // hardcoded sRGB, so thumbnails read slightly differently from the detail.
        let space = GradeRenderer.outputColorSpace(forGradeID: graded ? req.gradeLUTID : nil)
            ?? CGColorSpace(name: CGColorSpace.sRGB)
        guard let cg = ciContext.createCGImage(scaled, from: scaled.extent,
                                               format: .RGBA8, colorSpace: space) else {
            AppLog.lut.error("[CaptureRenderer] thumbnail rasterize failed for \(req.sourceName)")
            return nil
        }
        return framedThumb(UIImage(cgImage: cg, scale: 1, orientation: .up))
    }

    /// Serializes thumbnail develops. Developing many 48MP ProRAW DNGs
    /// concurrently saturates the CIContext/GPU and NONE finish (gallery shows
    /// endless spinners). This actor runs them one at a time, so each completes
    /// quickly and the grid fills in sequentially. Cached results return
    /// immediately without queueing.
    actor ThumbnailLoader {
        static let shared = ThumbnailLoader()

        /// `allowProxy: false` forces a full develop (the detail view — the 640
        /// proxy is grid-quality only).
        func load(_ req: ThumbRequest, maxDimension: CGFloat = 320,
                  allowProxy: Bool = true) -> UIImage? {
            // Cache hit returns without doing work (and without serializing).
            CaptureRenderer.thumbnail(for: req, maxDimension: maxDimension,
                                      allowProxy: allowProxy)
        }
    }

    /// Drops cached thumbnails for a capture (call when deleting/regrading).
    /// Bumps the capture's cache generation so every size/grade variant misses;
    /// the orphaned entries age out of the NSCache via its count limit.
    static func invalidateThumbnail(_ capture: Capture) {
        thumbGenLock.lock(); defer { thumbGenLock.unlock() }
        thumbGenerations[capture.id, default: 0] += 1
    }

    private static func downscaled(_ image: UIImage, maxDimension: CGFloat) -> UIImage {
        let w = image.size.width, h = image.size.height
        let longest = max(w, h)
        guard longest > maxDimension, longest > 0 else { return image }
        let scale = maxDimension / longest
        let newSize = CGSize(width: w * scale, height: h * scale)
        let fmt = UIGraphicsImageRendererFormat.default()
        fmt.scale = 1
        return UIGraphicsImageRenderer(size: newSize, format: fmt).image { _ in
            image.draw(in: CGRect(origin: .zero, size: newSize))
        }
    }

    /// Fully composites a capture for display/export. Returns nil only when the
    /// master can't be loaded/developed.
    static func render(_ capture: Capture, layers: Layers = .all) -> UIImage? {
        // 1. Base master + grade. RAW masters are Apple-Log-encoded, so we run
        //    the full AppleLog→CameraLog→LUT pipeline (camera-aware). Legacy
        //    non-RAW captures are display JPEGs, so they keep the approximate
        //    GradeRenderer path (which prepends LogC3 for film LUTs only).
        let sourceName = capture.processedFilename ?? capture.originalFilename
        var image: UIImage
        // Fast two-layer capture: the film LUT is a stored layer, not a develop.
        // Grade-on → the graded HEIC; grade-off → the log HEIC (falls back to
        // graded if no log layer was saved). The graded layer is returned UNTOUCHED —
        // changing a capture's look RE-BAKES this file (see ProjectSettingsSheet), so
        // the gallery/report never re-grade on the fly. No RAW develop.
        if let graded = capture.gradedFilename {
            let pick = layers.grade ? graded : (capture.logFilename ?? graded)
            guard let base = CaptureStore.image(named: pick) else { return nil }
            image = base
        } else if CaptureStore.isRAW(sourceName) {
            guard let sceneLinear = CaptureStore.workingCIImage(named: sourceName) else { return nil }
            let graded = LogPipeline.apply(sceneLinear: sceneLinear,
                                           gradeLUTID: layers.grade ? capture.gradeLUTID : nil,
                                           cameraID: capture.gradeCameraID)
            let space = GradeRenderer.outputColorSpace(forGradeID: layers.grade ? capture.gradeLUTID : nil)
            guard let ui = renderUIImage(from: graded, colorSpace: space) else { return nil }
            image = ui
        } else {
            guard let base = CaptureStore.image(named: sourceName) else { return nil }
            image = layers.grade
                ? GradeRenderer.apply(gradeLUTID: capture.gradeLUTID, to: base)
                : base
        }

        // 3. Cinema frame — the framing the viewfinder showed. `layers.bars` means
        //    "apply the cinema frame": tooWide bars when the cinema FOV is wider
        //    than the phone (fovRatio > 1), and ALWAYS a crop to the recorded
        //    aspect so the gallery shows the cinema frame (e.g. 1.85:1), not the
        //    full phone-sensor frame. (The PDF crops to aspect itself, so it
        //    requests bars: false.)
        let aspect = aspectRatio(for: capture)
        if layers.bars {
            image = cinemaFramed(image, fovRatio: capture.fovRatio, aspect: aspect)
        }

        // 4. Metadata overlay — burned only when it was enabled at capture.
        if layers.metadata, capture.metadataOverlayEnabled {
            image = MetadataRenderer.burn(onto: image,
                                          info: metadataInfo(for: capture),
                                          aspectRatio: aspect)
        }

        return image
    }

    /// Resolves the capture's stored aspect id back to an AspectRatio. Handles the
    /// synthesized anamorphic native-desqueeze ids (e.g. "ana2.66") via the engine.
    static func aspectRatio(for capture: Capture) -> AspectRatio {
        AnamorphicEngine.resolveCapturedAspect(id: capture.captureAspectRatioID,
                                               label: capture.ovAspectLabel) ?? AspectRatio.standard
    }

    /// Reconstructs the metadata-overlay Info from stored capture fields. Only
    /// the fields MetadataRenderer.burn actually draws are populated; zoom is
    /// interactive-overlay-only and left at a neutral default.
    static func metadataInfo(for capture: Capture) -> ViewfinderMetadataOverlay.Info {
        ViewfinderMetadataOverlay.Info(
            cameraName: capture.ovCameraName,
            formatName: capture.ovFormatName,
            aspectRatio: capture.ovAspectLabel,
            focalLengthMM: capture.focalLengthMM,
            hFOVDeg: 0,
            zoomFactor: 1,
            isZoomClamped: false,
            lensName: capture.lensName,
            slateScene: capture.scene,
            slateShot: capture.shot,
            slateDirector: capture.slateDirector,
            slateDp: capture.slateDp,
            slateProduction: capture.slateProduction
        )
    }
}
