//
//  PDFReporter.swift
//  DirectorsViewfinder
//

import PDFKit
import SwiftUI
import SwiftData
import CoreGraphics
import UIKit

enum PDFReporter {

    // MARK: - Metadata formatters (testable)

    /// Device pitch → readable tilt. +up / −down / level. (elevationDeg: +90=up.)
    static func formatTilt(_ pitch: Double?) -> String {
        guard let p = pitch else { return "—" }
        let r = Int(p.rounded())
        if abs(r) <= 2 { return "Level" }
        return r > 0 ? "+\(r)° up" : "\(abs(r))° down"
    }

    /// Device roll → dutch angle, labelled by the direction the frame leans.
    /// Positive roll = camera tilted clockwise → frame leans right ("R"); negative
    /// → left ("L"). Within a 2° deadband it reads "Level".
    static func formatRoll(_ roll: Double?) -> String {
        guard let r = roll else { return "—" }
        let d = Int(abs(r).rounded())
        if d <= 2 { return "Level" }
        return r > 0 ? "\(d)° R" : "\(d)° L"
    }

    /// Anamorphic squeeze → "2×" / "1.3×" / "Spherical".
    static func formatSqueeze(_ squeeze: Double) -> String {
        if abs(squeeze - 1.0) < 0.01 { return "Spherical" }
        return String(format: "%.2g×", squeeze)
    }

    /// The slate's label/value rows, in traditional clapper order and with NO
    /// abbreviations. Per-shot slate overrides win; otherwise the project's crew
    /// metadata fills in. Empty fields render as an em dash. Pure + testable.
    static func slateFields(capture: Capture, project: Project) -> [(label: String, value: String)] {
        func dash(_ s: String) -> String {
            let t = s.trimmingCharacters(in: .whitespaces)
            return t.isEmpty ? "—" : t
        }

        let sceneShot: String = {
            let sc = capture.scene.trimmingCharacters(in: .whitespaces)
            let sh = capture.shot.trimmingCharacters(in: .whitespaces)
            switch (sc.isEmpty, sh.isEmpty) {
            case (true, true):   return "—"
            case (false, true):  return sc
            case (true, false):  return sh
            case (false, false): return "\(sc) \(sh)"
            }
        }()

        // Production / Director / Director of Photography are intentionally omitted
        // here — they're already shown in the shot header (and the report cover), so
        // repeating them on every slate is redundant.
        return [
            ("Scene / Shot",             sceneShot),
            ("Interior / Exterior",      dash(capture.intExt)),
            ("Day / Night",              dash(capture.dayNight)),
            ("Location",                 capture.locationDisplay ?? "—"),
            ("Camera Movement",          dash(capture.cameraMovement)),
        ]
    }

    /// Slate box geometry.
    static let slateHeaderH: CGFloat = 18
    static let slateRowH: CGFloat = 16

    /// Maps (azimuth 0–360, altitude −90…90) to a point on a horizon-anchored
    /// sky dome within `rect`. Azimuth spreads across the width (0°/360°=N at the
    /// edges, 180°=S centre); altitude is the height up the dome (0 at horizon,
    /// 90 at apex). Pure + testable. Returns the dot centre.
    static func skyDomePoint(azimuth: Double, altitude: Double, in rect: CGRect) -> CGPoint {
        let az = (azimuth.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
        let fx = CGFloat(az / 360.0)                       // 0…1 across width (N→E→S→W→N)
        let horizonY = rect.maxY - 14                      // leave room for labels
        let domeH = (horizonY - rect.minY) * 0.92          // matches drawSkyGraphic arc

        let x = rect.minX + fx * rect.width
        // The dot sits ON the dome arc at the sun's azimuth — the arc IS the sky
        // path, so its position along the arc shows where the sun is. (Previously
        // the dot used a separate altitude scale and floated on the horizon, off
        // the arc entirely.) Altitude is conveyed by the phase label, not height.
        // `altitude` is unused for placement but kept so below-horizon callers can
        // still decide to show a hollow indicator.
        _ = altitude
        let y = horizonY - sin(fx * .pi) * domeH
        return CGPoint(x: x, y: y)
    }

    /// The date the report should compute the sun position from: the sun-finder
    /// TARGET time if one was scrubbed at capture, otherwise the capture timestamp.
    /// Pure + testable.
    static func sunReferenceDate(for capture: Capture) -> Date {
        capture.sunFinderDate ?? capture.createdAt
    }

    /// The centred crop RECT (in the source's point size) that yields `ratio`
    /// (width/height) from a source of `size`. Shared with the gallery framing via
    /// `CaptureRenderer` so the report and gallery crop identically.
    static func aspectCropRect(for size: CGSize, ratio: Double) -> CGRect {
        CaptureRenderer.aspectCropRect(for: size, ratio: ratio)
    }

    /// Returns `image` centre-cropped to the given aspect `ratio` (width/height).
    /// Used so the report frames the actual cinema aspect (e.g. 1.85:1) instead of
    /// the full 4:3 sensor.
    static func cropToAspect(_ image: UIImage, ratio: Double) -> UIImage {
        CaptureRenderer.cropToAspect(image, ratio: ratio)
    }

    /// The rect that aspect-FITS an image of `imageSize` (centred) inside `box`
    /// without distortion. Used by the shot-index contact sheet so each thumbnail
    /// keeps its true cinema aspect ratio regardless of the fixed cell box. A nil
    /// or empty `imageSize` returns the full box (placeholder fill).
    static func aspectFitRect(imageSize: CGSize?, in box: CGRect) -> CGRect {
        guard let s = imageSize, s.width > 0, s.height > 0 else { return box }
        let scale = min(box.width / s.width, box.height / s.height)
        let w = s.width * scale, h = s.height * scale
        return CGRect(x: box.midX - w / 2, y: box.midY - h / 2, width: w, height: h)
    }

    /// Pre-renders the satellite shadow/sky map for every GPS-tagged capture OFF
    /// the main thread (MapKit's `MKMapSnapshotter` is async, the PDF pass is not).
    /// Call before `generate` and feed the result in via `PDFReportConfig.skyMaps`.
    /// Sequential to avoid hammering MapKit — a report has few captures. Captures
    /// without a GPS fix (or that fail to snapshot, e.g. offline) are simply absent.
    static func prerenderSkyMaps(for captures: [Capture],
                                 size: CGSize = CGSize(width: 600, height: 400),
                                 scale: CGFloat = 2) async -> [PersistentIdentifier: UIImage] {
        var maps: [PersistentIdentifier: UIImage] = [:]
        for capture in captures {
            if let image = await CaptureSkyMapRenderer.image(for: capture, size: size, scale: scale) {
                maps[capture.id] = image
            }
        }
        return maps
    }

    static func generate(config: PDFReportConfig) -> URL? {
        let renderer = PDFPageRenderer(config: config)
        let pdfData = renderer.renderPDF()

        guard let data = pdfData else { return nil }

        let filename = "\(config.project.name)_Report_\(Date().formatted(date: .abbreviated, time: .omitted)).pdf"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(filename)

        do {
            try data.write(to: url)
            return url
        } catch {
            AppLog.data.error("Failed to write PDF: \(error.localizedDescription)")
            return nil
        }
    }

    #if DEBUG
    /// Renders ONLY the report scope row to a UIImage from a synthetic frame, so
    /// the exact report scope chrome (panels, captions, graticule, targets) can
    /// be previewed in Xcode without SwiftData or exporting a PDF.
    static func previewScopeRowImage(width: CGFloat = 720, height: CGFloat = 110) -> UIImage {
        let cg = PDFReporter.previewSyntheticCGImage()
        let project = Project(name: "Preview")
        let config = PDFReportConfig(project: project, captures: [],
                                     orientation: .landscape, capturesPerPage: 1,
                                     layerState: LayerState())
        let renderer = PDFPageRenderer(config: config)
        let fmt = UIGraphicsImageRendererFormat.default()
        return UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: fmt).image { _ in
            UIColor.white.setFill()
            UIBezierPath(rect: CGRect(x: 0, y: 0, width: width, height: height)).fill()
            renderer.drawScopeRow(cg: cg, y: 16, x: 12, width: width - 24)
        }
    }

    /// A synthetic frame (75% bars + luma ramp) for previews/tests.
    static func previewSyntheticCGImage(side: Int = 256) -> CGImage {
        let w = side, h = side * 9 / 16
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let lvl: UInt8 = 191
        let bars: [(UInt8,UInt8,UInt8)] = [
            (lvl,lvl,lvl),(lvl,lvl,0),(0,lvl,lvl),(0,lvl,0),(lvl,0,lvl),(lvl,0,0),(0,0,lvl)]
        let barRegion = w * 2 / 3, barW = max(1, barRegion / bars.count)
        for y in 0..<h {
            for x in 0..<w {
                let p = (y * w + x) * 4
                let r: UInt8, g: UInt8, b: UInt8
                if x < barRegion { let c = bars[min(bars.count-1, x/barW)]; r=c.0; g=c.1; b=c.2 }
                else { let v = UInt8(Double(x-barRegion)/Double(max(1,w-barRegion))*255); r=v; g=v; b=v }
                px[p]=r; px[p+1]=g; px[p+2]=b; px[p+3]=255
            }
        }
        return px.withUnsafeMutableBytes { raw in
            CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8,
                      bytesPerRow: w*4, space: CGColorSpaceCreateDeviceRGB(),
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.makeImage()!
        }
    }
    #endif
}

// MARK: - PDF Rendering Engine

private class PDFPageRenderer {
    let config: PDFReportConfig
    let pageSize: CGSize
    let pageMargin: CGFloat = 40
    let contentMargin: CGFloat = 16
    var currentPageNumber: Int = 0

    /// Records where a fillable Director's-Note text field should be added after
    /// the raster pass. `rect` is in UIKit (top-left origin) page coordinates; the
    /// post-pass flips it into PDF space and drops an editable widget annotation.
    private struct NoteFieldSpec {
        let pageIndex: Int      // 0-based PDF page index
        let rect: CGRect        // interior text rect, UIKit coords
        let text: String        // existing note, prefilled as the field's value
        let name: String        // unique AcroForm field name
    }
    private var noteFields: [NoteFieldSpec] = []

    init(config: PDFReportConfig) {
        self.config = config
        self.pageSize = config.orientation == .portrait
            ? CGSize(width: 8.5 * 72, height: 11 * 72)  // Letter
            : CGSize(width: 11 * 72, height: 8.5 * 72)  // Landscape Letter
    }

    /// Captures ordered by scene (numeric when possible) then shot — the order the
    /// shot index and capture pages are both rendered in.
    private lazy var orderedCaptures: [Capture] = {
        config.captures.sorted { a, b in
            let sa = a.scene.trimmingCharacters(in: .whitespaces)
            let sb = b.scene.trimmingCharacters(in: .whitespaces)
            if let na = Int(sa), let nb = Int(sb), na != nb { return na < nb }
            if sa != sb { return sa.localizedStandardCompare(sb) == .orderedAscending }
            let ha = a.shot.trimmingCharacters(in: .whitespaces)
            let hb = b.shot.trimmingCharacters(in: .whitespaces)
            return ha.localizedStandardCompare(hb) == .orderedAscending
        }
    }()

    func renderPDF() -> Data? {
        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = [
            String(kCGPDFContextTitle): config.project.name,
            String(kCGPDFContextCreator): "DirectorsViewfinder"
        ]

        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: pageSize), format: format)

        let data = renderer.pdfData { context in
            renderCoverPage(context)
            renderTableOfContents(context)
            renderCapturePages(context)
        }
        return addNoteFormFields(to: data)
    }

    /// Loads the freshly-rendered PDF and adds an editable, multiline AcroForm text
    /// field over each capture page's Director's-Note box (prefilled with the stored
    /// note), so the exported report is fillable in Preview/Acrobat/etc. Returns the
    /// re-serialized data; falls back to the raster data if anything fails.
    private func addNoteFormFields(to data: Data) -> Data {
        guard !noteFields.isEmpty, let doc = PDFDocument(data: data) else { return data }

        for spec in noteFields {
            guard let page = doc.page(at: spec.pageIndex) else { continue }
            // Flip UIKit (top-left) → PDF (bottom-left) coordinates.
            let pageH = page.bounds(for: .mediaBox).height
            let bounds = CGRect(x: spec.rect.minX,
                                y: pageH - spec.rect.maxY,
                                width: spec.rect.width,
                                height: spec.rect.height)

            let field = PDFAnnotation(bounds: bounds, forType: .widget, withProperties: nil)
            field.widgetFieldType = .text
            field.isMultiline = true
            field.fieldName = spec.name
            field.font = UIFont.systemFont(ofSize: 9, weight: .regular)
            field.fontColor = inkColor
            field.backgroundColor = .clear
            // The box border is already drawn on the page raster; keep the widget
            // borderless so it doesn't double up.
            let noBorder = PDFBorder(); noBorder.lineWidth = 0
            field.border = noBorder
            field.widgetStringValue = spec.text
            page.addAnnotation(field)
        }

        return doc.dataRepresentation() ?? data
    }

    // MARK: - Cover Page

    private func renderCoverPage(_ context: UIGraphicsPDFRendererContext) {
        context.beginPage()
        currentPageNumber += 1
        let area = pageArea()

        // Background
        UIColor.white.setFill()
        UIBezierPath(rect: area).fill()

        let left = pageMargin
        let contentW = area.width - 2 * pageMargin

        // Kicker
        let kicker = NSAttributedString(string: "DIRECTOR’S VIEWFINDER  ·  SHOT REPORT", attributes: [
            .font: UIFont.systemFont(ofSize: 9, weight: .semibold),
            .foregroundColor: inkColor, .kern: 1.5
        ])
        kicker.draw(at: CGPoint(x: left, y: area.minY + pageMargin + 50))

        // Rule — stretches the full width of the kicker text above it.
        inkColor.setFill()
        UIBezierPath(rect: CGRect(x: left, y: area.minY + pageMargin + 70, width: kicker.size().width, height: 2)).fill()

        // Credits block (the production title doubles as the project name, so the
        // large standalone title was dropped as redundant with the Production credit).
        var y = area.minY + pageMargin + 90
        func credit(_ k: String, _ rawValue: String) {
            // Trim stray leading/trailing whitespace in the stored metadata so the
            // value's left edge lines up with its label (and the other credits)
            // instead of indenting from an accidental leading space.
            let v = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !v.isEmpty else { return }
            NSAttributedString(string: k.uppercased(), attributes: [
                .font: UIFont.systemFont(ofSize: 7.5, weight: .semibold),
                .foregroundColor: mutedColor, .kern: 0.5
            ]).draw(at: CGPoint(x: left, y: y))
            NSAttributedString(string: v, attributes: [
                .font: UIFont.systemFont(ofSize: 12, weight: .medium),
                .foregroundColor: inkColor
            ]).draw(at: CGPoint(x: left, y: y + 11))
            y += 34
        }
        credit("Production", config.project.productionTitle)
        credit("Director", config.project.director)
        credit("Director of Photography", config.project.dp)

        // Footer summary at bottom.
        let footY = area.maxY - pageMargin - 24

        // Production logo — featured LARGE, centered in the open space between the
        // credits block and the footer.
        if let logo = logoImage {
            let regionTop = y + 24
            let regionBottom = footY - 24
            let regionH = regionBottom - regionTop
            if regionH > 60 {
                let maxW = contentW * 0.7
                let maxH = regionH * 0.85
                let aspect = logo.size.width > 0 ? logo.size.height / logo.size.width : 1
                var w = maxW
                var h = w * aspect
                if h > maxH { h = maxH; w = h / aspect }
                let logoRect = CGRect(x: left + (contentW - w) / 2,
                                      y: regionTop + (regionH - h) / 2,
                                      width: w, height: h)
                logo.draw(in: logoRect)
            }
        }

        hairColor.setFill()
        UIBezierPath(rect: CGRect(x: left, y: footY, width: contentW, height: 0.5)).fill()
        NSAttributedString(
            string: captureSummaryLine(),
            attributes: [.font: UIFont.systemFont(ofSize: 10, weight: .medium), .foregroundColor: inkColor]
        ).draw(at: CGPoint(x: left, y: footY + 8))
        let dateStr = NSAttributedString(
            string: Date().formatted(date: .long, time: .omitted),
            attributes: [.font: UIFont.systemFont(ofSize: 10, weight: .regular), .foregroundColor: mutedColor]
        )
        dateStr.draw(at: CGPoint(x: left + contentW - dateStr.size().width, y: footY + 8))
    }

    // MARK: - Shot Index (contact sheet, replaces the dot-leader TOC)

    private func renderTableOfContents(_ context: UIGraphicsPDFRendererContext) {
        context.beginPage()
        currentPageNumber += 1
        let area = pageArea()
        let left = pageMargin
        let contentW = area.width - 2 * pageMargin
        var y = area.minY + pageMargin

        // Heading + rule.
        NSAttributedString(string: "SHOT INDEX", attributes: [
            .font: UIFont.systemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: inkColor, .kern: 0.5
        ]).draw(at: CGPoint(x: left, y: y))
        y += 22
        inkColor.setFill()
        UIBezierPath(rect: CGRect(x: left, y: y, width: contentW, height: 1.5)).fill()
        y += 18

        // Contact-sheet grid. Landscape Letter fits ~5 columns comfortably.
        // Each cell is a fixed box; the thumbnail is the cinema-framed capture
        // (aspect crop + FOV bars — the SAME frame as the gallery/report page),
        // aspect-FIT inside the box so it's never stretched. `slotH` caps the
        // box so rows stay aligned across mixed aspect ratios.
        let cols = 5
        let cellGap: CGFloat = 14
        let cellW = (contentW - CGFloat(cols - 1) * cellGap) / CGFloat(cols)
        let slotH = cellW * 0.75      // fits up to 4:3; wider frames letterbox
        let captionH: CGFloat = 26
        let rowH = slotH + captionH + 12

        // First shot page number: cover(1) + index(2) → page 3.
        var pageNum = 3
        for (idx, capture) in orderedCaptures.enumerated() {
            let col = idx % cols
            let cellX = left + CGFloat(col) * (cellW + cellGap)
            if col == 0 && y + rowH > area.maxY - pageMargin {
                // (Rare for typical shot counts; keep on one index page.)
                break
            }

            // Cinema-framed thumbnail (bars: true → aspect crop + FOV bars), then
            // aspect-fit within the cell box so the thumbnail always shows the
            // correct aspect ratio and FOV — matching every other surface.
            let img = CaptureRenderer.render(capture,
                    layers: CaptureRenderer.Layers(grade: config.applyGrade, bars: true, metadata: false))?
                .withFixedOrientation()
            let thumbRect = PDFReporter.aspectFitRect(imageSize: img?.size,
                                               in: CGRect(x: cellX, y: y, width: cellW, height: slotH))
            if let img {
                img.draw(in: thumbRect)
            } else {
                UIColor(white: 0.92, alpha: 1).setFill()
                UIBezierPath(rect: thumbRect).fill()
            }
            hairColor.setStroke()
            let fp = UIBezierPath(rect: thumbRect)
            fp.lineWidth = 0.5; fp.stroke()

            // Caption: scene + shot code (amber) + page on one line.
            let code = capture.scene + capture.shot
            let sceneShot = code.isEmpty ? "—" : code
            NSAttributedString(string: sceneShot, attributes: [
                .font: UIFont.systemFont(ofSize: 8.5, weight: .semibold), .foregroundColor: amberColor
            ]).draw(at: CGPoint(x: cellX, y: y + slotH + 4))
            let pg = NSAttributedString(string: "p.\(pageNum)", attributes: [
                .font: UIFont.systemFont(ofSize: 7.5, weight: .regular), .foregroundColor: mutedColor
            ])
            pg.draw(at: CGPoint(x: cellX + cellW - pg.size().width, y: y + slotH + 5))

            if config.capturesPerPage == 1 || (idx + 1) % config.capturesPerPage == 0 {
                pageNum += 1
            }
            if col == cols - 1 { y += rowH }
        }

        drawFooterLogo(in: area)
    }

    // MARK: - Capture Pages

    private func renderCapturePages(_ context: UIGraphicsPDFRendererContext) {
        var pageCaptures: [Capture] = []
        let ordered = orderedCaptures

        for (idx, capture) in ordered.enumerated() {
            pageCaptures.append(capture)

            if pageCaptures.count == config.capturesPerPage || idx == ordered.count - 1 {
                context.beginPage()
                currentPageNumber += 1
                renderCapturePage(context, captures: pageCaptures)
                pageCaptures.removeAll()
            }
        }
    }

    private func renderCapturePage(_ context: UIGraphicsPDFRendererContext, captures: [Capture]) {
        let area = pageArea()
        var y = area.minY + pageMargin

        for (captureIdx, capture) in captures.enumerated() {
            if captureIdx > 0 {
                y += contentMargin
            }

            // Render capture with image and metadata
            let captureHeight = renderCaptureBlock(context, capture: capture, y: y, width: area.width - 2 * pageMargin)
            y += captureHeight

            if captureIdx < captures.count - 1 {
                y += contentMargin
            }
        }

        // Page number footer
        let pageNumAttrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 9, weight: .regular),
            .foregroundColor: UIColor.lightGray
        ]
        let pageNum = NSAttributedString(string: "—  \(currentPageNumber)  —", attributes: pageNumAttrs)
        pageNum.draw(at: CGPoint(x: area.midX - 20, y: area.maxY - pageMargin + 8))
        drawFooterLogo(in: area)
    }

    // Pro report palette.
    private let inkColor   = UIColor(white: 0.10, alpha: 1)
    private let mutedColor = UIColor(white: 0.45, alpha: 1)
    private let hairColor  = UIColor(white: 0.88, alpha: 1)
    private let amberColor = UIColor(red: 0.71, green: 0.47, blue: 0.10, alpha: 1)

    /// The project's production logo, decoded once. nil when none was uploaded.
    private lazy var logoImage: UIImage? =
        config.project.productionLogoData.flatMap { UIImage(data: $0) }

    // The rendered report image for the current shot block — used by the scope
    // row (scopes are generated on the fly from this).
    private var reportImage: UIImage?
    private var reportImageRect: CGRect = .zero

    private func renderCaptureBlock(_ context: UIGraphicsPDFRendererContext, capture: Capture, y: CGFloat, width: CGFloat) -> CGFloat {
        var currentY = y

        // ── Shot header bar ───────────────────────────────────────────────
        currentY = renderShotHeader(capture: capture, y: currentY, width: width)
        currentY += 16

        // ── Portrait layout: full-width image on top, metadata below ──────
        // The image is sized to the full content width and aspect-fit to its own
        // ratio, so ANY frame size / aspect fits without cropping. Capped at a
        // max height so wide-but-short or tall frames both leave room for the
        // metadata section beneath.
        let baseLayers = CaptureRenderer.Layers(grade: config.applyGrade,
                                                bars: true, metadata: false)
        if var baseImage = CaptureRenderer.render(capture, layers: baseLayers) {
            baseImage = baseImage.withFixedOrientation()

            // Full-frame size BEFORE the aspect crop — the coordinate space the
            // sun/moon overlay is rendered in (then cropped to match the image).
            let fullFrameSize = baseImage.size

            // Crop to the CAPTURED aspect ratio (e.g. 1.85:1) so the report shows
            // the actual cinema frame the viewfinder framed — not the full sensor.
            let aspect = CaptureRenderer.aspectRatio(for: capture)
            let targetAspect = aspect.ratio
            baseImage = CaptureRenderer.cinemaFramed(baseImage,
                                                     fovRatio: capture.fovRatio,
                                                     aspect: aspect)

            // Optional IMAGE overlays.
            //
            // SUN/MOON: re-render the framed body from the capture's stored framing
            // data using the CURRENT art (sun flare / moon phase), so older captures
            // update too. Falls back to the baked PNG for captures missing framing
            // data. Cropped to the report aspect so it stays aligned. Only when the
            // toggle is on AND a body was on-screen at capture.
            let guideAspect = targetAspect
            if config.layerState.sunMoonVisible,
               let rawSun = SunOverlayRenderer.render(for: capture, size: fullFrameSize)
                            ?? CaptureStore.overlayImage(named: capture.sunOverlayFilename) {
                let sunLayer = CaptureRenderer.cinemaFramed(rawSun,
                                                            fovRatio: capture.fovRatio,
                                                            aspect: aspect,
                                                            opaque: false)
                baseImage = compositeOverlay(sunLayer, onto: baseImage)
            }

            if config.layerState.standInVisible,
               let rawStandIn = CaptureStore.overlayImage(named: capture.standInFilename) {
                let standInLayer = CaptureRenderer.cinemaFramed(rawStandIn,
                                                                fovRatio: capture.fovRatio,
                                                                aspect: aspect,
                                                                opaque: false)
                baseImage = compositeOverlay(standInLayer, onto: baseImage)
            }

            // MOVEMENT: the shot's camera-movement arrow diagram, drawn directly
            // onto the (already cinema-cropped) still at ~70% white — no framing
            // transform needed since the glyph is generated at the still's size.
            if config.layerState.movementVisible, let movement = capture.cameraMovementValue {
                let glyph = CameraMovementGlyph.image(movement, size: baseImage.size, color: .white)
                baseImage = compositeOverlay(glyph, onto: baseImage, alpha: 0.7)
            }

            // FRAME LINES / STAND-IN still go through LayerComposer.
            if config.layerState.frameGuidesVisible || config.layerState.standInVisible {
                var metadata = MetadataOverlay()
                metadata.scene = capture.sceneLabel
                metadata.shot = capture.shot
                metadata.lensName = capture.lensName
                metadata.focalLength = capture.focalLengthMM
                metadata.heading = capture.headingDeg
                metadata.timestamp = capture.createdAt
                var imageLayers = config.layerState
                imageLayers.scopesVisible = false
                imageLayers.sunMoonVisible = false   // sun handled above as a PNG
                imageLayers.standInVisible = false   // captured stand-in handled above as a PNG
                // The report-wide toggle must not invent a generic safe-area guide
                // on captures that had no viewfinder guides at shutter time.
                imageLayers.frameGuidesVisible = imageLayers.frameGuidesVisible
                    && !capture.frameGuideIDs.isEmpty
                if let composited = LayerComposer.composite(
                    baseImage: baseImage, histogramData: nil, waveformData: nil,
                    vectorscopeData: nil, sunData: nil, sunProjection: nil,
                    standInImage: nil,
                    frameGuideAspectRatio: guideAspect,
                    frameGuides: FrameGuide.all.filter { capture.frameGuideIDs.contains($0.id) },
                    frameGuideColors: capture.frameGuideColors,
                    metadataOverlay: metadata,
                    layerState: imageLayers, outputWidth: 0, dpi: 300) {
                    baseImage = composited
                }
            }

            // Production-logo watermark: single, centered, scaled-to-fit, semi-
            // transparent. Burned in last so it sits over every other layer.
            if config.logoWatermark, let logo = logoImage {
                baseImage = watermarked(baseImage, logo: logo)
            }

            // Full-width, aspect-fit. Cap the height to ~36% of the page so the
            // two metadata columns AND the notes box below always fit on one page
            // regardless of frame aspect; a very wide frame (short) is naturally
            // limited by width instead.
            let imgAspect = baseImage.size.width > 0 ? baseImage.size.height / baseImage.size.width : 0.5625
            let area = pageArea()
            let maxImgH = area.height * 0.36
            var imgW = width
            var imgH = imgW * imgAspect
            if imgH > maxImgH { imgH = maxImgH; imgW = imgH / imgAspect }
            // Centre horizontally within the content width.
            let imgX = pageMargin + (width - imgW) / 2
            let imageRect = CGRect(x: imgX, y: currentY, width: imgW, height: imgH)
            baseImage.draw(in: imageRect)
            reportImageRect = imageRect
            reportImage = baseImage
            hairColor.setStroke()
            let framePath = UIBezierPath(rect: imageRect); framePath.lineWidth = 0.5; framePath.stroke()
            currentY += imgH + 12

            // Frame palette strip, full content width under the image.
            let paletteSwatches = ColorPalette.extract(from: baseImage, count: 8)
            if !paletteSwatches.isEmpty {
                NSAttributedString(string: "FRAME PALETTE", attributes: [
                    .font: UIFont.systemFont(ofSize: 7, weight: .semibold),
                    .foregroundColor: mutedColor, .kern: 0.6
                ]).draw(at: CGPoint(x: pageMargin, y: currentY))
                currentY += 12
                let stripH: CGFloat = 18
                let cellW = width / CGFloat(paletteSwatches.count)
                var sx = pageMargin
                for sw_ in paletteSwatches {
                    sw_.color.setFill()
                    UIBezierPath(rect: CGRect(x: sx, y: currentY, width: cellW - 3, height: stripH)).fill()
                    let hex = NSAttributedString(string: sw_.hex, attributes: [
                        .font: UIFont.monospacedSystemFont(ofSize: 6, weight: .regular),
                        .foregroundColor: inkColor
                    ])
                    let hw = hex.size().width
                    hex.draw(at: CGPoint(x: sx + ((cellW - 3) - hw) / 2, y: currentY + stripH + 3))
                    sx += cellW
                }
                // Hex labels sit ~9pt below the strip; add a clear gap so the
                // spec table / sun column below don't crowd the palette.
                currentY += stripH + 20
            }
        }

        // ── Metadata in two columns below the image ───────────────────────
        let columnsBottom = renderMetadataColumns(capture: capture, y: currentY, x: pageMargin, width: width)

        // ── Notes box spanning below both columns ─────────────────────────
        let bottom = drawNotesBox(capture: capture, x: pageMargin, y: columnsBottom + 12, width: width)

        return bottom - y + 8
    }

    /// Draws histogram + waveform + vectorscope in a full-width row.
    fileprivate func drawScopeRow(cg: CGImage, y: CGFloat, x: CGFloat, width: CGFloat) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }

        NSAttributedString(string: "SCOPES", attributes: [
            .font: UIFont.systemFont(ofSize: 7, weight: .semibold),
            .foregroundColor: mutedColor, .kern: 0.5
        ]).draw(at: CGPoint(x: x, y: y))
        hairColor.setFill()
        UIBezierPath(rect: CGRect(x: x, y: y - 6, width: width, height: 0.5)).fill()

        let top = y + 12
        let h: CGFloat = 52
        let gap: CGFloat = 14
        let vecW = h                                   // square vectorscope
        let remaining = width - vecW - 2 * gap
        let histW = remaining * 0.36
        let waveW = remaining * 0.64

        let histRect = CGRect(x: x, y: top, width: histW, height: h)
        let waveRect = CGRect(x: histRect.maxX + gap, y: top, width: waveW, height: h)
        let vecRect  = CGRect(x: waveRect.maxX + gap, y: top, width: vecW, height: h)

        // Backgrounds.
        for r in [histRect, waveRect] {
            UIColor(white: 0.07, alpha: 1).setFill()
            UIBezierPath(rect: r).fill()
        }
        UIColor(white: 0.07, alpha: 1).setFill()
        UIBezierPath(ovalIn: vecRect).fill()

        drawHistogram(HistogramCalculator.compute(from: cg), in: histRect, ctx: ctx)
        drawWaveform(WaveformCalculator.compute(from: cg), in: waveRect, ctx: ctx)
        drawVectorscope(VectorscopeCalculator.compute(from: cg), in: vecRect, ctx: ctx)

        // Captions.
        let cap: (String, CGRect) -> Void = { label, r in
            NSAttributedString(string: label, attributes: [
                .font: UIFont.systemFont(ofSize: 6, weight: .semibold),
                .foregroundColor: self.mutedColor, .kern: 0.4
            ]).draw(at: CGPoint(x: r.minX, y: r.maxY + 3))
        }
        cap("HISTOGRAM", histRect); cap("WAVEFORM", waveRect); cap("VECTORSCOPE", vecRect)
    }

    /// RGB histogram matching the viewfinder's HistogramView: faint graticule,
    /// per-channel filled curves (R/G/B, screen-blended) with crisper outlines.
    private func drawHistogram(_ data: HistogramData, in rect: CGRect, ctx: CGContext) {
        ctx.saveGState(); ctx.clip(to: rect)

        // Graticule (quarter lines), like the viewfinder.
        UIColor(white: 1, alpha: 0.08).setStroke()
        let grid = UIBezierPath(); grid.lineWidth = 0.5
        for pct: CGFloat in [0.25, 0.5, 0.75] {
            let gy = rect.maxY - pct * rect.height
            grid.move(to: CGPoint(x: rect.minX, y: gy)); grid.addLine(to: CGPoint(x: rect.maxX, y: gy))
            let gx = rect.minX + pct * rect.width
            grid.move(to: CGPoint(x: gx, y: rect.minY)); grid.addLine(to: CGPoint(x: gx, y: rect.maxY))
        }
        grid.stroke()

        // Shared max across channels so relative heights match the viewfinder.
        let maxV = CGFloat(max(data.red.max() ?? 1, data.green.max() ?? 1, data.blue.max() ?? 1, 1))

        func channelPath(_ bins: [Int]) -> UIBezierPath {
            let p = UIBezierPath()
            let smoothed = HistogramMath.smooth(bins)
            let step = rect.width / CGFloat(smoothed.count)
            p.move(to: CGPoint(x: rect.minX, y: rect.maxY))
            for (i, v) in smoothed.enumerated() {
                let x = rect.minX + CGFloat(i) * step
                let y = rect.maxY - (v / maxV) * rect.height
                p.addLine(to: CGPoint(x: x, y: y))
            }
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            p.close()
            return p
        }

        // Filled curves (B, then G, then R — same order as the viewfinder).
        ctx.setBlendMode(.screen)
        for (bins, color) in [(data.blue, UIColor.blue), (data.green, UIColor.green), (data.red, UIColor.red)] {
            color.withAlphaComponent(0.45).setFill()
            channelPath(bins).fill()
        }
        ctx.setBlendMode(.normal)
        // Crisper outlines.
        for (bins, color) in [(data.red, UIColor.red), (data.green, UIColor.green), (data.blue, UIColor.blue)] {
            color.withAlphaComponent(0.7).setStroke()
            let p = channelPath(bins); p.lineWidth = 0.6; p.stroke()
        }

        // Clip warning bars: crushed blacks (left/blue), blown highlights (right/red).
        let combined = data.red.indices.map { data.red[$0] + data.green[$0] + data.blue[$0] }
        if HistogramMath.shadowClip(combined) > HistogramMath.clipThreshold {
            UIColor(red: 0.3, green: 0.55, blue: 1, alpha: 0.7).setFill()
            ctx.fill(CGRect(x: rect.minX, y: rect.minY, width: 2, height: rect.height))
        }
        if HistogramMath.highlightClip(combined) > HistogramMath.clipThreshold {
            UIColor(red: 1, green: 0.3, blue: 0.25, alpha: 0.7).setFill()
            ctx.fill(CGRect(x: rect.maxX - 2, y: rect.minY, width: 2, height: rect.height))
        }
        ctx.restoreGState()
    }

    /// DaVinci-Resolve-style OVERLAID RGB waveform: all three channels plotted in
    /// the same column space with low-opacity additive blending, so they build up
    /// to white where they overlap (the fine multicolored-threads look). Graticule
    /// with code-value labels on a near-black field.
    private func drawWaveform(_ data: WaveformData, in rect: CGRect, ctx: CGContext) {
        guard data.columns > 0 else { return }
        ctx.saveGState(); ctx.clip(to: rect)

        // Graticule — horizontal lines at quarter steps with IRE labels, matching
        // the live viewfinder waveform (0 / 25 / 50 / 75 / 100).
        UIColor(white: 1, alpha: 0.10).setStroke()
        let grid = UIBezierPath(); grid.lineWidth = 0.5
        let levels: [(CGFloat, String)] = [(0, "0"), (0.25, "25"), (0.5, "50"), (0.75, "75"), (1.0, "100")]
        for (lvl, label) in levels {
            let gy = rect.maxY - lvl * rect.height
            grid.move(to: CGPoint(x: rect.minX, y: gy)); grid.addLine(to: CGPoint(x: rect.maxX, y: gy))
            NSAttributedString(string: label, attributes: [
                .font: UIFont.monospacedSystemFont(ofSize: 5, weight: .regular),
                .foregroundColor: UIColor(white: 1, alpha: 0.30)
            ]).draw(at: CGPoint(x: rect.minX + 1, y: max(rect.minY, gy - 6)))
        }
        grid.stroke()

        // Overlaid additive RGB trace, built as a single bitmap (same renderer as
        // the live viewfinder) and drawn once — smooth, no visible cell grid.
        // All three channels accumulate into one image so they build toward white
        // where they overlap (the fine multicolored-threads look).
        if let img = WaveformBitmap.image(channels: [
            (data.red,   1.0,  0.18, 0.18),
            (data.green, 0.18, 1.0,  0.30),
            (data.blue,  0.30, 0.45, 1.0),
        ]) {
            ctx.saveGState()
            // Core Graphics draws images bottom-up; flip within the rect so the
            // bitmap's top row (high code value) stays at the top of the scope.
            ctx.translateBy(x: 0, y: rect.maxY)
            ctx.scaleBy(x: 1, y: -1)
            ctx.interpolationQuality = .high
            ctx.setBlendMode(.plusLighter)
            ctx.draw(img, in: CGRect(x: rect.minX, y: 0, width: rect.width, height: rect.height))
            ctx.restoreGState()
        }
        ctx.setBlendMode(.normal)
        ctx.restoreGState()
    }

    /// Resolve-style vectorscope: graticule ring + center cross + a skin-tone
    /// (I-line) reference, with the trace plotted as additive green points so
    /// dense chroma builds up brightly — the classic green vectorscope glow.
    private func drawVectorscope(_ data: VectorscopeData, in rect: CGRect, ctx: CGContext) {
        ctx.saveGState()
        UIBezierPath(ovalIn: rect).addClip()
        let cx = rect.midX, cy = rect.midY
        let radius = rect.width / 2

        // Graticule: outer + a mid ring, faint cross.
        UIColor(white: 1, alpha: 0.15).setStroke()
        let ring = UIBezierPath(ovalIn: rect.insetBy(dx: rect.width * 0.18, dy: rect.height * 0.18))
        ring.lineWidth = 0.5; ring.stroke()
        let cross = UIBezierPath(); cross.lineWidth = 0.4
        UIColor(white: 1, alpha: 0.10).setStroke()
        cross.move(to: CGPoint(x: rect.minX, y: cy)); cross.addLine(to: CGPoint(x: rect.maxX, y: cy))
        cross.move(to: CGPoint(x: cx, y: rect.minY)); cross.addLine(to: CGPoint(x: cx, y: rect.maxY))
        cross.stroke()
        // Skin-tone line (~ +33° I-axis) — the reference colorists check against.
        let skin = UIBezierPath(); skin.lineWidth = 0.4
        UIColor(white: 1, alpha: 0.22).setStroke()
        let ang: CGFloat = 123 * .pi / 180   // I-line direction in U/V
        skin.move(to: CGPoint(x: cx, y: cy))
        skin.addLine(to: CGPoint(x: cx + cos(ang) * radius, y: cy - sin(ang) * radius))
        skin.stroke()

        // SMPTE 75% target boxes — derived from the SAME math the dots use, so a
        // bar lands on its box (matches the live vectorscope).
        let boxColors: [(rgb: (r: Float, g: Float, b: Float), color: UIColor)] = [
            ((1,0,0), .red), ((0,1,0), .green), ((0,0,1), .systemBlue),
            ((0,1,1), .cyan), ((1,0,1), .magenta), ((1,1,0), .yellow),
        ]
        let boxSize: CGFloat = max(3, radius * 0.06)
        for (rgb, color) in boxColors {
            let t = VectorscopeCalculator.barTarget(r: rgb.r, g: rgb.g, b: rgb.b)
            let bx = cx + t.u * 2 * radius
            let by = cy - t.v * 2 * radius
            color.withAlphaComponent(0.85).setStroke()
            let box = UIBezierPath(rect: CGRect(x: bx - boxSize/2, y: by - boxSize/2,
                                                width: boxSize, height: boxSize))
            box.lineWidth = 0.8; box.stroke()
        }

        // Density-weighted trace, tinted by the ACTUAL colour at each (U,V) — same
        // as the live vectorscope (a raw angle→hue mapping painted red dots green).
        ctx.setBlendMode(.plusLighter)
        let grid = 120
        let originX = cx - radius, originY = cy - radius
        let side = radius * 2
        let cell = side / CGFloat(grid)
        var counts = [Int](repeating: 0, count: grid * grid)
        var peak = 0
        for p in data.points {
            let px = cx + CGFloat(p.u) * 2 * radius
            let py = cy - CGFloat(p.v) * 2 * radius
            let gx = Int((px - originX) / cell), gy = Int((py - originY) / cell)
            guard gx >= 0, gx < grid, gy >= 0, gy < grid else { continue }
            let i = gy * grid + gx
            counts[i] += 1
            if counts[i] > peak { peak = counts[i] }
        }
        if peak > 0 {
            let invPeak = 1.0 / CGFloat(peak)
            for gy in 0..<grid {
                for gx in 0..<grid {
                    let n = counts[gy * grid + gx]
                    if n == 0 { continue }
                    let alpha = ScopeStyle.intensity(forDensity: CGFloat(n) * invPeak)
                    // Recover the cell's (U,V) and tint with its true colour.
                    let u = (((CGFloat(gx) + 0.5) * cell + originX) - cx) / (radius * 2)
                    let v = (cy - ((CGFloat(gy) + 0.5) * cell + originY)) / (radius * 2)
                    let tint = VectorscopeView.tintRGB(cb: u, cr: v)
                    UIColor(red: tint.r, green: tint.g, blue: tint.b, alpha: alpha).setFill()
                    ctx.fill(CGRect(x: originX + CGFloat(gx) * cell,
                                    y: originY + CGFloat(gy) * cell,
                                    width: cell + 0.4, height: cell + 0.4))
                }
            }
        }
        ctx.setBlendMode(.normal)
        ctx.restoreGState()
    }

    /// Scene/shot header: production line on the left, large scene + shot on the
    /// right, with a rule under it.
    private func renderShotHeader(capture: Capture, y: CGFloat, width: CGFloat) -> CGFloat {
        let left = pageMargin
        let right = pageMargin + width

        let prodTitle = capture.slateProduction.isEmpty
            ? config.project.name : capture.slateProduction
        NSAttributedString(string: prodTitle.uppercased(), attributes: [
            .font: UIFont.systemFont(ofSize: 12, weight: .semibold),
            .foregroundColor: inkColor, .kern: 0.5
        ]).draw(at: CGPoint(x: left, y: y))

        var credit: [String] = []
        if !capture.slateDirector.isEmpty { credit.append("Dir. \(capture.slateDirector)") }
        if !capture.slateDp.isEmpty { credit.append("DP. \(capture.slateDp)") }
        if !credit.isEmpty {
            NSAttributedString(string: credit.joined(separator: "  ·  "), attributes: [
                .font: UIFont.systemFont(ofSize: 8.5, weight: .regular),
                .foregroundColor: mutedColor
            ]).draw(at: CGPoint(x: left, y: y + 16))
        }

        // Right: scene + shot as a bare "3D" code (no labels)
        let code = capture.scene + capture.shot
        let sceneStr = code.isEmpty ? "—" : code
        let sceneAttr = NSAttributedString(string: sceneStr, attributes: [
            .font: UIFont.systemFont(ofSize: 15, weight: .semibold),
            .foregroundColor: amberColor
        ])
        let sceneSize = sceneAttr.size()
        sceneAttr.draw(at: CGPoint(x: right - sceneSize.width, y: y))

        // Rule
        let ruleY = y + 32
        inkColor.setFill()
        UIBezierPath(rect: CGRect(x: left, y: ruleY, width: width, height: 1)).fill()
        return ruleY + 1
    }

    /// Two-column metadata block beneath the full-width image.
    /// LEFT — the production slate on top, then a "Technical Data" spec table with
    /// the colour-pipeline graphic in place of the old "Grade" line.
    /// RIGHT — the satellite shadow/sky map on top, then the sun-azimuth dome.
    /// Returns the lower of the two columns' bottoms.
    private func renderMetadataColumns(capture: Capture, y: CGFloat, x: CGFloat, width: CGFloat) -> CGFloat {
        let gutter: CGFloat = 28
        let colW = (width - gutter) / 2
        let leftX = x
        let rightX = x + colW + gutter

        let leftBottom  = renderTechnicalData(capture: capture, y: y, x: leftX, width: colW)
        let rightBottom = renderSkyColumn(capture: capture, y: y, x: rightX, width: colW)
        return max(leftBottom, rightBottom)
    }

    /// LEFT column: the production slate on top, then the "Technical Data" table
    /// (lens, camera, format, aspect, desqueeze, heading, tilt/dutch). The old
    /// "Grade" text row is replaced by the colour-pipeline chain graphic below the
    /// table. Int/Ext · Day/Night · Location live in the slate. Returns the bottom.
    private func renderTechnicalData(capture: Capture, y: CGFloat, x: CGFloat, width: CGFloat) -> CGFloat {
        var ry = y

        // Production slate — moved up here, above the technical data table.
        ry = drawSlate(capture: capture, x: x, y: ry, width: width)
        ry += 16

        // Section header + underline.
        NSAttributedString(string: "TECHNICAL DATA", attributes: [
            .font: UIFont.systemFont(ofSize: 8, weight: .bold),
            .foregroundColor: inkColor, .kern: 1.2
        ]).draw(at: CGPoint(x: x, y: ry))
        ry += 13
        inkColor.setFill()
        UIBezierPath(rect: CGRect(x: x, y: ry, width: width, height: 0.8)).fill()
        ry += 6

        let headingStr = capture.headingDeg.map { String(format: "%.0f°", $0) } ?? "—"
        let cameraStr = capture.ovCameraName.isEmpty ? "—" : capture.ovCameraName
        let formatStr = capture.ovFormatName.isEmpty ? "—" : capture.ovFormatName
        let aspectStr = capture.ovAspectLabel.isEmpty ? "—" : capture.ovAspectLabel
        let lensFull = capture.lensName.isEmpty ? "\(Int(capture.focalLengthMM))mm" : capture.lensName

        // The applied look is shown as a plain "LUT" value row (its display name)
        // rather than a colour-pipeline chain. Camera leads (it's the primary
        // spec); Desqueeze is dropped as redundant with Format (which already
        // carries the "… Ana 2×" squeeze).
        let lutStr = GradeRenderer.hasGrade(capture.gradeLUTID)
            ? LutCatalog.displayLabel(forID: capture.gradeLUTID!) : "None"
        let fields: [(String, String)] = [
            ("Camera", cameraStr),
            ("Lens", lensFull),
            ("Format", formatStr),
            ("Aspect ratio", aspectStr),
            ("Heading", headingStr),
            ("Tilt", PDFReporter.formatTilt(capture.cameraPitch)),
            ("Dutch", PDFReporter.formatRoll(capture.cameraRoll)),
            ("LUT", lutStr),
        ]

        let rowH: CGFloat = 22
        for (k, v) in fields {
            NSAttributedString(string: k.uppercased(), attributes: [
                .font: UIFont.systemFont(ofSize: 7, weight: .semibold),
                .foregroundColor: mutedColor, .kern: 0.4
            ]).draw(at: CGPoint(x: x, y: ry + 4))
            let vAttr = NSAttributedString(string: v, attributes: [
                .font: UIFont.systemFont(ofSize: 9.5, weight: .medium),
                .foregroundColor: inkColor
            ])
            vAttr.draw(at: CGPoint(x: x + width - vAttr.size().width, y: ry + 3))
            ry += rowH
            hairColor.setFill()
            UIBezierPath(rect: CGRect(x: x, y: ry - 5, width: width, height: 0.5)).fill()
        }

        return ry
    }

    /// RIGHT column: the capture's satellite shadow/sky map on top (pre-rendered
    /// into `config.skyMaps`; only GPS-tagged captures have one), then the compact
    /// sun-azimuth dome beneath it, captioned with the capture (or sun-finder
    /// simulated) time. Returns the bottom.
    private func renderSkyColumn(capture: Capture, y: CGFloat, x: CGFloat, width: CGFloat) -> CGFloat {
        var bottom = y

        // Satellite shadow map — drawn at the column width, native 3:2 aspect.
        if let map = config.skyMaps[capture.id], map.size.width > 0 {
            let mapH = width * (map.size.height / map.size.width)
            map.draw(in: CGRect(x: x, y: bottom, width: width, height: mapH))
            bottom += mapH + 12
        }

        // Sun-altitude graph — ALWAYS shown. The day's sun elevation curve with the
        // sun disc at the capture (or sun-finder simulated) time. Caption = that time.
        let (timeLabel, timeValue) = timeField(for: capture)
        let timeLabelAttr = NSAttributedString(string: timeLabel.uppercased(), attributes: [
            .font: UIFont.systemFont(ofSize: 7, weight: .semibold),
            .foregroundColor: mutedColor, .kern: 0.4
        ])
        timeLabelAttr.draw(at: CGPoint(x: x, y: bottom))
        NSAttributedString(string: timeValue, attributes: [
            .font: UIFont.systemFont(ofSize: 9, weight: .medium), .foregroundColor: inkColor
        ]).draw(at: CGPoint(x: x + timeLabelAttr.size().width + 6, y: bottom - 1))
        bottom += 14
        let graphRect = CGRect(x: x, y: bottom, width: width, height: 78)
        drawSunGraph(capture: capture, moon: capture.moonData, in: graphRect)
        bottom += 78 + 6
        return bottom
    }

    /// Full-width notes box that sits below both metadata columns. Always drawn
    /// (even when empty) so every shot page has a consistent footer block for the
    /// director's note. Its bottom is clamped to stay clear of the page footer.
    private func drawNotesBox(capture: Capture, x: CGFloat, y: CGFloat, width: CGFloat) -> CGFloat {
        let area = pageArea()
        let maxBottom = area.maxY - pageMargin - 8   // keep clear of page number + footer logo
        let minH: CGFloat = 48
        // Grow the box to fill the space below the columns down to the footer,
        // never shorter than the minimum header+line height.
        let top = min(y, maxBottom - minH)
        let boxBottom = maxBottom

        // Hairline bordered box.
        hairColor.setStroke()
        let box = UIBezierPath(rect: CGRect(x: x, y: top, width: width, height: boxBottom - top))
        box.lineWidth = 0.5
        box.stroke()

        let pad: CGFloat = 8
        NSAttributedString(string: "DIRECTOR’S NOTE", attributes: [
            .font: UIFont.systemFont(ofSize: 7, weight: .semibold),
            .foregroundColor: mutedColor, .kern: 0.4
        ]).draw(at: CGPoint(x: x + pad, y: top + 6))

        // Body — the director's note (with any general notes appended) is NOT drawn
        // as static text; instead its rect is recorded so the post-raster pass drops
        // an EDITABLE AcroForm text field here, prefilled with the existing note, so
        // a reviewer can type notes right in a PDF viewer. See addNoteFormFields().
        let parts = [capture.directorNote, capture.notes]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let body = parts.joined(separator: "  ·  ")
        let fieldRect = CGRect(x: x + pad, y: top + 18, width: width - pad * 2,
                               height: boxBottom - top - 22)
        noteFields.append(NoteFieldSpec(pageIndex: currentPageNumber - 1,
                                        rect: fieldRect, text: body,
                                        name: "directorNote_\(noteFields.count)"))
        return boxBottom
    }

    /// Draws a clean production slate: an ink header band ("SLATE") over a
    /// label/value grid (Scene / Shot, Interior / Exterior, Day / Night, Location)
    /// with a divider and row separators. Styled to match the rest of the report.
    /// Returns the box's bottom Y.
    private func drawSlate(capture: Capture, x: CGFloat, y: CGFloat, width: CGFloat) -> CGFloat {
        let fields = PDFReporter.slateFields(capture: capture, project: config.project)
        let headerH = PDFReporter.slateHeaderH
        let rowH = PDFReporter.slateRowH
        let box = CGRect(x: x, y: y, width: width, height: headerH + CGFloat(fields.count) * rowH)
        let labelColW = width * 0.48
        let dividerX = x + labelColW

        // Header band.
        inkColor.setFill()
        UIBezierPath(rect: CGRect(x: x, y: y, width: width, height: headerH)).fill()
        NSAttributedString(string: "SLATE", attributes: [
            .font: UIFont.systemFont(ofSize: 8, weight: .bold),
            .foregroundColor: UIColor.white, .kern: 1.4
        ]).draw(at: CGPoint(x: x + 8, y: y + 5))

        // Rows.
        var ry = y + headerH
        for (label, value) in fields {
            NSAttributedString(string: label, attributes: [
                .font: UIFont.systemFont(ofSize: 7, weight: .semibold),
                .foregroundColor: mutedColor, .kern: 0.3
            ]).draw(in: CGRect(x: x + 8, y: ry + 4.5, width: labelColW - 12, height: rowH))
            let valAttr = NSAttributedString(string: value, attributes: [
                .font: UIFont.systemFont(ofSize: 9, weight: .medium),
                .foregroundColor: inkColor
            ])
            valAttr.draw(in: CGRect(x: dividerX + 8, y: ry + 3.5,
                                    width: width - labelColW - 14, height: rowH))
            ry += rowH
            if ry < box.maxY - 0.5 {
                hairColor.setFill()
                UIBezierPath(rect: CGRect(x: x, y: ry, width: width, height: 0.5)).fill()
            }
        }

        // Vertical divider between label / value columns (below the header band).
        hairColor.setStroke()
        let divider = UIBezierPath()
        divider.move(to: CGPoint(x: dividerX, y: y + headerH))
        divider.addLine(to: CGPoint(x: dividerX, y: box.maxY))
        divider.lineWidth = 0.5
        divider.stroke()

        // Outer border.
        inkColor.setStroke()
        let border = UIBezierPath(rect: box)
        border.lineWidth = 0.8
        border.stroke()

        return box.maxY
    }

    /// Draws a transparent overlay (sun PNG) over the base image at the SAME
    /// size, returning the composite. Both are already cropped to the report
    /// aspect, so they align pixel-for-pixel.
    private func compositeOverlay(_ overlay: UIImage, onto base: UIImage, alpha: CGFloat = 1) -> UIImage {
        let fmt = UIGraphicsImageRendererFormat.default()
        fmt.scale = base.scale
        fmt.opaque = true
        return UIGraphicsImageRenderer(size: base.size, format: fmt).image { _ in
            base.draw(in: CGRect(origin: .zero, size: base.size))
            // A single global alpha over the (solid) overlay keeps opacity uniform;
            // baking alpha per-stroke compounds where a filled head meets its shaft.
            overlay.draw(in: CGRect(origin: .zero, size: base.size), blendMode: .normal, alpha: alpha)
        }
    }

    /// Returns `base` with `logo` drawn once, centered, scaled to fit within the
    /// frame (≈55% of the shorter side, never exceeding 60% of either dimension),
    /// at a low opacity so the image stays readable underneath.
    private func watermarked(_ base: UIImage, logo: UIImage) -> UIImage {
        let fmt = UIGraphicsImageRendererFormat.default()
        fmt.scale = base.scale
        fmt.opaque = true
        return UIGraphicsImageRenderer(size: base.size, format: fmt).image { _ in
            base.draw(in: CGRect(origin: .zero, size: base.size))
            let aspect = logo.size.width > 0 ? logo.size.height / logo.size.width : 1
            var w = min(base.size.width, base.size.height) * 0.55
            var h = w * aspect
            if w > base.size.width * 0.6 { w = base.size.width * 0.6; h = w * aspect }
            if h > base.size.height * 0.6 { h = base.size.height * 0.6; w = h / max(aspect, 0.0001) }
            let rect = CGRect(x: (base.size.width - w) / 2,
                              y: (base.size.height - h) / 2, width: w, height: h)
            // Use the explicit alpha-draw API — `cgContext.setAlpha` is not reliably
            // honored by `UIImage.draw(in:)`, which was rendering the logo fully
            // opaque. This applies a true semi-transparent watermark.
            logo.draw(in: rect, blendMode: .normal, alpha: 0.15)
        }
    }

    private func pageArea() -> CGRect {
        CGRect(x: 0, y: 0, width: pageSize.width, height: pageSize.height)
    }

    /// Draws the production logo small at the RIGHT of the page footer (every
    /// report page except the cover). No-op when the project has no logo.
    private func drawFooterLogo(in area: CGRect) {
        guard let logo = logoImage else { return }
        let maxH: CGFloat = 16
        let maxW: CGFloat = 110
        let aspect = logo.size.width > 0 ? logo.size.height / logo.size.width : 1
        var h = maxH
        var w = h / max(aspect, 0.0001)
        if w > maxW { w = maxW; h = w * aspect }
        let x = area.maxX - pageMargin - w
        // Vertically center the logo on the footer baseline (page number sits at
        // area.maxY - pageMargin + 8 with a ~9pt cap height).
        let y = (area.maxY - pageMargin + 8) - (h - 9) / 2
        logo.draw(in: CGRect(x: x, y: y, width: w, height: h))
    }

    /// "N capture(s) · scenes X–Y" for the cover footer (correct pluralization).
    private func captureSummaryLine() -> String {
        let n = config.captures.count
        var line = "\(n) \(n == 1 ? "capture" : "captures")"
        let scenes = config.captures.compactMap { Int($0.scene) }.sorted()
        if let lo = scenes.first, let hi = scenes.last {
            line += lo == hi ? " · scene \(lo)" : " · scenes \(lo)–\(hi)"
        }
        return line
    }

    /// Sun data for a capture that didn't store it — recompute from location +
    /// timestamp when both are present (the "data from a different source" path).
    private func recomputedSun(for capture: Capture) -> SunData? {
        guard let lat = capture.latitude, let lon = capture.longitude else { return nil }
        return SolarCalculator.compute(latitude: lat, longitude: lon,
                                       date: PDFReporter.sunReferenceDate(for: capture))
    }

    /// The sun data the report should draw. When a sun-finder TARGET time was set,
    /// recompute from that time (the stored sunData was captured at shutter time
    /// and would be wrong for a planned time). Otherwise use stored sunData, then
    /// fall back to recomputing from the capture timestamp.
    private func sunForReport(_ capture: Capture) -> SunData? {
        if capture.sunFinderDate != nil { return recomputedSun(for: capture) }
        return capture.sunData ?? recomputedSun(for: capture)
    }

    /// The time row for the spec column. Labeled "Simulated" with the sun-finder
    /// target time when one was set (the sun overlay + sky widget reflect it too),
    /// otherwise "Capture Time" with the real shutter timestamp.
    private func timeField(for capture: Capture) -> (String, String) {
        if let simulated = capture.sunFinderDate {
            return ("Simulated Time", simulated.formatted(date: .abbreviated, time: .shortened))
        }
        return ("Capture Time", capture.createdAt.formatted(date: .abbreviated, time: .shortened))
    }

    /// Builds the camera-relative sun projection from a capture's stored framing,
    /// so the report places the sun where it actually was in the shot (matching
    /// the viewfinder). Returns nil when the capture lacks heading or a framed FOV
    /// (legacy capture) — the overlay then falls back to the off-frame badge.
    /// vFOV is derived from hFOV and the framed aspect (vFOV = hFOV / aspect).
    private func sunProjection(for capture: Capture, aspect: Double) -> SunProjection? {
        // Prefer the SunTracker overlay's framing heading (CoreMotion yaw) — that's
        // what the on-screen sun disc was placed against. Fall back to the compass
        // heading for captures that predate the stored value.
        guard let heading = capture.capturedSunHeadingDeg ?? capture.headingDeg,
              capture.capturedHFOVDeg > 0 else { return nil }
        let hFOV = capture.capturedHFOVDeg
        let vFOV = aspect > 0 ? hFOV / aspect : hFOV * 0.5625
        return SunProjection(headingDeg: heading,
                             elevationDeg: capture.cameraPitch ?? 0,
                             hFOVDeg: hFOV, vFOVDeg: vFOV)
    }


    /// Draws the PhotoPills-style sun ELEVATION graph: the day's sun-altitude curve
    /// (time on X, altitude on Y) with a horizon line at 0°, a light sky band above /
    /// dark ground below, 6-hour gridlines + 12AM/6AM/12PM/6PM labels, and the sun
    /// disc at the capture (or sun-finder simulated) time. The moon disc is plotted at
    /// the same instant when above the horizon. Shares the `SunDayCurve` model with
    /// the gallery's `SunArcWidget`, so the report and the detail view agree.
    private func drawSunGraph(capture: Capture, moon: MoonData? = nil, in rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }

        // No location → keep the frame but say so rather than leaving a blank gap.
        guard let lat = capture.latitude, let lon = capture.longitude else {
            UIColor(white: 0.96, alpha: 1).setFill(); UIBezierPath(rect: rect).fill()
            hairColor.setStroke(); let b = UIBezierPath(rect: rect); b.lineWidth = 0.5; b.stroke()
            let note = NSAttributedString(string: "No location data", attributes: [
                .font: UIFont.systemFont(ofSize: 7.5, weight: .regular), .foregroundColor: mutedColor
            ])
            note.draw(at: CGPoint(x: rect.midX - note.size().width / 2, y: rect.midY - 5))
            return
        }

        let curve = SunDayCurve.build(date: capture.celestialDate) {
            SolarCalculator.sunPosition(latitude: lat, longitude: lon, date: $0).altitude
        }
        let h = rect.height, w = rect.width
        let horizonY = rect.minY + curve.horizonY(height: h)
        func px(_ t: Double) -> CGFloat { rect.minX + curve.x(forT: t, width: w) }
        func py(_ alt: Double) -> CGFloat { rect.minY + curve.y(forAltitude: alt, height: h) }

        ctx.saveGState()
        UIBezierPath(rect: rect).addClip()   // keep deep-night dips inside the frame

        // Sky band (above horizon) + dark ground (below).
        UIColor(red: 0.26, green: 0.37, blue: 0.54, alpha: 1).setFill()
        UIBezierPath(rect: CGRect(x: rect.minX, y: rect.minY, width: w, height: horizonY - rect.minY)).fill()
        UIColor(white: 0.10, alpha: 1).setFill()
        UIBezierPath(rect: CGRect(x: rect.minX, y: horizonY, width: w, height: rect.maxY - horizonY)).fill()

        // 6-hour gridlines (dashed).
        UIColor(white: 1, alpha: 0.18).setStroke()
        for t in [0.25, 0.5, 0.75] {
            let g = UIBezierPath()
            g.move(to: CGPoint(x: px(t), y: rect.minY)); g.addLine(to: CGPoint(x: px(t), y: rect.maxY))
            g.lineWidth = 0.5; g.setLineDash([2, 2], count: 2, phase: 0); g.stroke()
        }

        // Horizon line.
        UIColor(white: 1, alpha: 0.5).setStroke()
        let hl = UIBezierPath()
        hl.move(to: CGPoint(x: rect.minX, y: horizonY)); hl.addLine(to: CGPoint(x: rect.maxX, y: horizonY))
        hl.lineWidth = 0.7; hl.stroke()

        // Moon track — secondary curve plotted on the same Y axis as the sun so
        // the horizon is shared. Drawn before the sun curve so the sun reads on top.
        if moon != nil {
            let cal = Calendar(identifier: .gregorian)
            let start = cal.startOfDay(for: capture.celestialDate)
            let dayLen: TimeInterval = 24 * 3600
            let moonTrack = UIBezierPath()
            for i in 0...SunDayCurve.sampleCount {
                let t = Double(i) / Double(SunDayCurve.sampleCount)
                let alt = MoonCalculator.moonPosition(lat: lat, lon: lon,
                    date: start.addingTimeInterval(t * dayLen)).altitude
                let pt = CGPoint(x: px(t), y: py(alt))
                if i == 0 { moonTrack.move(to: pt) } else { moonTrack.addLine(to: pt) }
            }
            UIColor(white: 1, alpha: 0.18).setStroke(); moonTrack.lineWidth = 1; moonTrack.stroke()
            ctx.saveGState()
            UIBezierPath(rect: CGRect(x: rect.minX, y: rect.minY, width: w, height: horizonY - rect.minY)).addClip()
            UIColor(white: 1, alpha: 0.60).setStroke(); moonTrack.lineWidth = 1; moonTrack.stroke()
            ctx.restoreGState()
        }

        // Sun curve: a dim full track, then the above-horizon portion bright.
        let track = UIBezierPath()
        for (i, s) in curve.samples.enumerated() {
            let p = CGPoint(x: px(s.t), y: py(s.altitude))
            if i == 0 { track.move(to: p) } else { track.addLine(to: p) }
        }
        UIColor(white: 1, alpha: 0.30).setStroke(); track.lineWidth = 1.5; track.stroke()
        ctx.saveGState()
        UIBezierPath(rect: CGRect(x: rect.minX, y: rect.minY, width: w, height: horizonY - rect.minY)).addClip()
        UIColor(white: 1, alpha: 0.92).setStroke(); track.lineWidth = 1.5; track.stroke()
        ctx.restoreGState()

        // Moon disc at the reference instant (its own altitude), when up.
        if let moon, moon.isAboveHorizon {
            let mr: CGFloat = 7
            let c = CGPoint(x: px(curve.markerT), y: py(moon.altitude))
            let mrect = CGRect(x: c.x - mr, y: c.y - mr, width: 2 * mr, height: 2 * mr)
            if let sprite = UIImage(named: moon.phaseSpriteName) { sprite.draw(in: mrect) }
            else { UIColor(red: 0.82, green: 0.85, blue: 0.92, alpha: 1).setFill(); UIBezierPath(ovalIn: mrect).fill() }
        }

        // Sun disc — flare when up; a small dim marker on the curve when below.
        let sc = CGPoint(x: px(curve.markerT), y: py(curve.markerAltitude))
        if curve.markerAltitude >= SkyMapModel.horizonAltitude {
            let fr: CGFloat = 13
            let frect = CGRect(x: sc.x - fr, y: sc.y - fr, width: 2 * fr, height: 2 * fr)
            if let flare = UIImage(named: "SunFlare") { flare.draw(in: frect) }
            else { amberColor.setFill(); UIBezierPath(ovalIn: CGRect(x: sc.x - 5, y: sc.y - 5, width: 10, height: 10)).fill() }
        } else {
            UIColor(white: 1, alpha: 0.5).setFill()
            UIBezierPath(ovalIn: CGRect(x: sc.x - 3, y: sc.y - 3, width: 6, height: 6)).fill()
        }

        // Time-of-day labels along the bottom.
        for (label, t) in [("12AM", 0.0), ("6AM", 0.25), ("12PM", 0.5), ("6PM", 0.75)] {
            let a = NSAttributedString(string: label, attributes: [
                .font: UIFont.systemFont(ofSize: 6, weight: .medium), .foregroundColor: UIColor(white: 1, alpha: 0.7)
            ])
            let lx = min(max(px(t) - a.size().width / 2, rect.minX + 1), rect.maxX - a.size().width - 1)
            a.draw(at: CGPoint(x: lx, y: rect.maxY - 9))
        }

        ctx.restoreGState()

        // Thin frame border.
        hairColor.setStroke()
        let border = UIBezierPath(rect: rect); border.lineWidth = 0.5; border.stroke()
    }


    private func formatFocus(_ metres: Double) -> String {
        if metres < 0.01 {
            return "∞"
        } else if metres < 1 {
            return String(format: "%.2fm", metres)
        } else {
            return String(format: "%.1fm", metres)
        }
    }
}

// MARK: - UIImage Extension for Orientation Fix

extension UIImage {
    func withFixedOrientation() -> UIImage {
        if imageOrientation == .up {
            return self
        }

        let rect = CGRect(origin: .zero, size: size)
        UIGraphicsBeginImageContextWithOptions(size, false, scale)
        draw(in: rect)
        let normalizedImage = UIGraphicsGetImageFromCurrentImageContext()
        UIGraphicsEndImageContext()
        return normalizedImage ?? self
    }
}
