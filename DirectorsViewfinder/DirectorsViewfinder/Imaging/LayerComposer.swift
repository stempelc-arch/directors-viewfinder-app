//
//  LayerComposer.swift
//  DirectorsViewfinder
//
//  Composites a base image with optional layers:
//  - Scopes (histogram, waveform, vectorscope)
//  - Frame guides and safe areas
//  - Sun/Moon visualization
//  - Stand-in reference image
//  - Metadata text overlay
//
//  Supports arbitrary resolution for print-quality export (300+ DPI).
//

import UIKit
import CoreImage

enum LayerComposerError: Error {
    case failedToComposite
    case invalidImage
}

// MARK: - Layer Toggle State

struct LayerState: Codable {
    var scopesVisible: Bool = true
    var scopeMode: String = "histogram"  // "histogram", "waveform", "vectorscope"
    var scopePosition: String = "bottomRight"  // "topLeft", "topRight", "bottomLeft", "bottomRight"
    var scopeOpacity: Double = 0.8

    var frameGuidesVisible: Bool = false
    var frameGuideMode: String = "safe"  // "safe", "ruleOfThirds", "centerSpot", "grid"
    var frameGuideOpacity: Double = 0.5

    var sunMoonVisible: Bool = false
    var sunMoonOpacity: Double = 0.7

    var standInVisible: Bool = false
    var standInOpacity: Double = 0.4

    /// Burn the shot's camera-movement arrow diagram onto the still (PDF report
    /// option). Only affects captures that actually have a movement set.
    var movementVisible: Bool = false

    var metadataVisible: Bool = false
    var metadataPosition: String = "bottom"  // "top", "bottom", "overlay"
    var metadataFields: [String] = ["scene", "lens", "location"]  // which fields to show
    var metadataOpacity: Double = 0.9

    /// Human-readable list of enabled layers for display
    var enabledLayerNames: [String] {
        var names: [String] = []
        if scopesVisible { names.append(scopeMode.capitalized) }
        if frameGuidesVisible { names.append("Guides") }
        if sunMoonVisible { names.append("Sun/Moon") }
        if standInVisible { names.append("Stand-In") }
        if movementVisible { names.append("Movement") }
        if metadataVisible { names.append("Metadata") }
        return names
    }
}

/// Metadata to render as text overlay
struct MetadataOverlay: Codable {
    var scene: String?
    var shot: String?
    var lensName: String?
    var focalLength: Double?
    var location: String?
    var heading: Double?
    var timestamp: Date?

    /// Format fields as display strings
    func formatField(_ fieldName: String) -> String? {
        switch fieldName {
        case "scene":
            guard let scene = scene, !scene.isEmpty else { return nil }
            return "Scene: \(scene)"
        case "shot":
            guard let shot = shot, !shot.isEmpty else { return nil }
            return "Shot: \(shot)"
        case "lens":
            guard let name = lensName, !name.isEmpty else { return nil }
            if let focal = focalLength, focal > 0 {
                return "\(name) • \(Int(focal))mm"
            }
            return name
        case "location":
            return location
        case "heading":
            guard let hdg = heading else { return nil }
            let dirs = ["N","NNE","NE","ENE","E","ESE","SE","SSE","S","SSW","SW","WSW","W","WNW","NW","NNW"]
            let idx = Int((hdg / 22.5).rounded()) % 16
            return String(format: "%.0f° %@", hdg, dirs[max(0, min(idx, 15))])
        default:
            return nil
        }
    }
}

// MARK: - Camera-relative sun projection

/// The camera attitude needed to place the sun WHERE IT ACTUALLY WAS in the
/// framed shot — the same projection the live viewfinder's SunTrackerOverlay
/// uses (`screenPoint`). Without this the report fell back to a naive
/// azimuth-across-the-whole-width sky-dome map, so the sun landed in the wrong
/// place or off-screen. Built from the capture's stored heading/pitch + the
/// lens FOV.
struct SunProjection {
    var headingDeg: Double          // camera bearing, true north (0–360)
    var elevationDeg: Double        // camera pitch: +up, 0 = horizon
    var hFOVDeg: Double             // horizontal field of view (landscape)
    var vFOVDeg: Double             // vertical field of view

    /// Normalised (x,y) in [0,1] where the sun falls in the frame, or nil when
    /// it's outside the framed FOV. Mirrors SunTrackerMotionProvider.screenPoint:
    ///   dAz = sunAz − cameraHeading (wrapped to ±180)
    ///   dAlt = sunAlt − cameraElevation
    ///   nx = 0.5 + dAz/hFOV ,  ny = 0.5 − dAlt/vFOV
    /// Gated to the FOV (with the same 0.75 / 0.15-margin tolerances) so it only
    /// appears when it was genuinely in shot.
    func normalizedPoint(azimuth: Double, altitude: Double) -> CGPoint? {
        var dAz = azimuth - headingDeg
        while dAz >  180 { dAz -= 360 }
        while dAz < -180 { dAz += 360 }
        let dAlt = altitude - elevationDeg

        guard abs(dAz) < hFOVDeg * 0.75, abs(dAlt) < vFOVDeg * 0.75 else { return nil }

        let nx = 0.5 + dAz  / hFOVDeg
        let ny = 0.5 - dAlt / vFOVDeg
        let margin = 0.15
        guard nx > -margin, nx < 1 + margin, ny > -margin, ny < 1 + margin else { return nil }
        return CGPoint(x: nx, y: ny)
    }

    /// Horizontal position (0–1) of the sun's BEARING relative to the camera,
    /// clamped to the frame edges — used to point the off-frame indicator toward
    /// where the sun is, like the viewfinder's below-horizon arrow.
    func offFrameBearingX(azimuth: Double) -> CGFloat {
        var dAz = azimuth - headingDeg
        while dAz >  180 { dAz -= 360 }
        while dAz < -180 { dAz += 360 }
        return max(0.06, min(0.94, CGFloat(0.5 + dAz / hFOVDeg)))
    }
}

// MARK: - Composer Output

struct CompositeResult {
    let image: UIImage
    let layerState: LayerState
    let renderDate: Date
    let dpi: Int
}

// MARK: - Layer Composer

enum LayerComposer {

    /// Composites a base image with selected layers at a specified resolution/DPI.
    ///
    /// - Parameters:
    ///   - baseImage: The primary photo/frame
    ///   - histogramData: Live histogram data (optional)
    ///   - waveformData: Live waveform data (optional)
    ///   - vectorscopeData: Live vectorscope data (optional)
    ///   - sunData: Sun position data (optional)
    ///   - standInImage: Reference stand-in image (optional)
    ///   - frameGuideAspectRatio: Cinema aspect ratio for frame guides
    ///   - metadataOverlay: Metadata to render as text overlay (optional)
    ///   - layerState: Which layers to render and their properties
    ///   - outputWidth: Desired output width in pixels (0 = preserve base size)
    ///   - dpi: Target DPI (default 300 for print)
    /// - Returns: A composite UIImage with selected layers rendered
    static func composite(
        baseImage: UIImage,
        histogramData: HistogramData? = nil,
        waveformData: WaveformData? = nil,
        vectorscopeData: VectorscopeData? = nil,
        sunData: SunData? = nil,
        sunProjection: SunProjection? = nil,
        standInImage: UIImage? = nil,
        frameGuideAspectRatio: Double = 1.85,
        frameGuides: [FrameGuide] = [],
        frameGuideColors: [String: String] = [:],
        metadataOverlay: MetadataOverlay? = nil,
        layerState: LayerState,
        outputWidth: CGFloat = 0,
        dpi: Int = 300,
        // When true, draw the sun ONLY if it falls within the frame — no off-frame
        // direction badge. The report uses this so the on-image sun only appears
        // where it was actually framed; the live viewfinder keeps the badge.
        sunOnlyWhenInFrame: Bool = false
    ) -> UIImage? {

        // If no output width specified, use base image width (preserve resolution)
        let targetWidth = outputWidth > 0 ? outputWidth : baseImage.size.width
        let scaledImage = scaleImage(baseImage, toWidth: targetWidth)

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0  // We handle scaling ourselves
        let renderer = UIGraphicsImageRenderer(size: scaledImage.size, format: format)

        return renderer.image { ctx in
            let cgCtx = ctx.cgContext

            // Background (black)
            UIColor.black.setFill()
            cgCtx.fill(CGRect(origin: .zero, size: scaledImage.size))

            // Draw base image
            scaledImage.draw(at: .zero)

            // Draw frame guides
            if layerState.frameGuidesVisible {
                let frame = CGRect(origin: .zero, size: scaledImage.size)
                if frameGuides.isEmpty {
                    drawFrameGuides(
                        in: frame,
                        mode: layerState.frameGuideMode,
                        aspectRatio: frameGuideAspectRatio,
                        opacity: layerState.frameGuideOpacity,
                        context: cgCtx
                    )
                } else {
                    FrameGuideRasterRenderer.draw(guides: frameGuides,
                                                  colors: frameGuideColors,
                                                  in: frame, context: cgCtx)
                }
            }

            // Draw sun/moon
            if layerState.sunMoonVisible, let sun = sunData {
                drawSunMoonOverlay(
                    in: CGRect(origin: .zero, size: scaledImage.size),
                    sunData: sun,
                    projection: sunProjection,
                    opacity: layerState.sunMoonOpacity,
                    onlyWhenInFrame: sunOnlyWhenInFrame,
                    context: cgCtx
                )
            }

            // Draw stand-in with opacity
            if layerState.standInVisible, let standIn = standInImage {
                drawStandIn(
                    standIn,
                    in: CGRect(origin: .zero, size: scaledImage.size),
                    opacity: layerState.standInOpacity,
                    context: cgCtx
                )
            }

            // Draw scopes in corner
            if layerState.scopesVisible {
                drawScopeOverlay(
                    in: CGRect(origin: .zero, size: scaledImage.size),
                    mode: layerState.scopeMode,
                    position: layerState.scopePosition,
                    histogramData: histogramData,
                    waveformData: waveformData,
                    vectorscopeData: vectorscopeData,
                    opacity: layerState.scopeOpacity,
                    context: cgCtx
                )
            }

            // Draw metadata text overlay
            if layerState.metadataVisible, let metadata = metadataOverlay {
                drawMetadataOverlay(
                    in: CGRect(origin: .zero, size: scaledImage.size),
                    metadata: metadata,
                    position: layerState.metadataPosition,
                    fields: layerState.metadataFields,
                    opacity: layerState.metadataOpacity,
                    context: cgCtx
                )
            }
        }
    }

    // MARK: - Private: Frame Guides

    private static func drawFrameGuides(
        in rect: CGRect,
        mode: String,
        aspectRatio: Double,
        opacity: Double,
        context: CGContext
    ) {
        UIColor(white: 1.0, alpha: opacity * 0.3).setStroke()
        context.setLineWidth(1.0)

        switch mode {
        case "safe":
            drawSafeAreaGuide(in: rect, aspectRatio: aspectRatio, context: context)
        case "ruleOfThirds":
            drawRuleOfThirdsGuide(in: rect, context: context)
        case "centerSpot":
            drawCenterSpot(in: rect, context: context)
        case "grid":
            drawGrid(in: rect, context: context)
        default:
            break
        }
    }

    private static func drawSafeAreaGuide(
        in rect: CGRect,
        aspectRatio: Double,
        context: CGContext
    ) {
        let inset: CGFloat = rect.width * 0.05
        let safeRect = rect.insetBy(dx: inset, dy: inset)
        context.stroke(safeRect, width: 1.0)
    }

    private static func drawRuleOfThirdsGuide(in rect: CGRect, context: CGContext) {
        let w = rect.width / 3
        let h = rect.height / 3

        // Vertical lines
        context.move(to: CGPoint(x: rect.minX + w, y: rect.minY))
        context.addLine(to: CGPoint(x: rect.minX + w, y: rect.maxY))
        context.move(to: CGPoint(x: rect.minX + w * 2, y: rect.minY))
        context.addLine(to: CGPoint(x: rect.minX + w * 2, y: rect.maxY))

        // Horizontal lines
        context.move(to: CGPoint(x: rect.minX, y: rect.minY + h))
        context.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + h))
        context.move(to: CGPoint(x: rect.minX, y: rect.minY + h * 2))
        context.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + h * 2))

        context.strokePath()
    }

    private static func drawCenterSpot(in rect: CGRect, context: CGContext) {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let radius: CGFloat = 20

        context.addEllipse(in: CGRect(
            x: center.x - radius,
            y: center.y - radius,
            width: radius * 2,
            height: radius * 2
        ))
        context.strokePath()
    }

    private static func drawGrid(in rect: CGRect, context: CGContext) {
        let cols = 8
        let rows = 8
        let w = rect.width / CGFloat(cols)
        let h = rect.height / CGFloat(rows)

        // Vertical
        for i in 1..<cols {
            context.move(to: CGPoint(x: rect.minX + w * CGFloat(i), y: rect.minY))
            context.addLine(to: CGPoint(x: rect.minX + w * CGFloat(i), y: rect.maxY))
        }

        // Horizontal
        for i in 1..<rows {
            context.move(to: CGPoint(x: rect.minX, y: rect.minY + h * CGFloat(i)))
            context.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + h * CGFloat(i)))
        }

        context.strokePath()
    }

    // MARK: - Private: Sun/Moon Overlay

    private static func drawSunMoonOverlay(
        in rect: CGRect,
        sunData: SunData,
        projection: SunProjection?,
        opacity: Double,
        onlyWhenInFrame: Bool = false,
        context: CGContext
    ) {
        let aboveHorizon = sunData.altitude > -0.5

        // Camera-relative projection (matches the live viewfinder). Falls back to
        // the off-frame indicator when the sun wasn't in the framed FOV. When no
        // projection is supplied (legacy captures with no heading/pitch), we can't
        // know where the sun was in frame — draw only the off-frame bearing badge.
        if let proj = projection, aboveHorizon,
           let n = proj.normalizedPoint(azimuth: sunData.azimuth, altitude: sunData.altitude) {
            let sunX = rect.minX + n.x * rect.width
            let sunY = rect.minY + n.y * rect.height
            drawSunDisc(at: CGPoint(x: sunX, y: sunY), in: rect,
                        sunData: sunData, opacity: opacity, context: context)
        } else {
            // Sun isn't in the framed FOV. The report (onlyWhenInFrame) draws
            // NOTHING — the on-image sun should only show where it was framed.
            guard !onlyWhenInFrame else { return }
            // Live viewfinder: an informative direction badge so the toggle always
            // produces something useful — sun glyph, bearing arrow, status label.
            let bx: CGFloat = projection?.offFrameBearingX(azimuth: sunData.azimuth) ?? 0.5
            drawSunDirectionBadge(atFractionX: bx, sunData: sunData,
                                  aboveHorizon: aboveHorizon,
                                  in: rect, opacity: opacity, context: context)
        }
    }

    /// Compass point for a bearing (8-point).
    private static func compass8(_ deg: Double) -> String {
        let d = ["N","NE","E","SE","S","SW","W","NW"]
        let i = Int((deg.truncatingRemainder(dividingBy: 360) / 45).rounded()) % 8
        return d[(i + 8) % 8]
    }

    /// The in-frame sun — the sun disc + glow + corona RAYS, marking where the
    /// sun sat in the frame. NO shadow line, NO path / timeline. Altitude drives
    /// the tint (low = warm orange, high = yellow-white).
    private static func drawSunDisc(
        at pt: CGPoint, in rect: CGRect,
        sunData: SunData, opacity: Double, context: CGContext
    ) {
        let t = max(0, min(1, sunData.altitude / 60.0))
        let tint = UIColor(red: 1.0, green: CGFloat(0.72 + 0.23 * t),
                           blue: CGFloat(0.18 + 0.55 * t), alpha: 1)
        let corona = UIColor(red: 1.0, green: CGFloat(0.65 + 0.20 * t),
                             blue: CGFloat(0.05 + 0.30 * t), alpha: 1)
        let R = max(8, min(rect.width, rect.height) * 0.035)

        // Soft glow halo.
        for (mult, op): (CGFloat, CGFloat) in [(2.6, 0.08), (1.7, 0.16)] {
            let r = R * mult
            corona.withAlphaComponent(op * CGFloat(opacity)).setFill()
            context.fillEllipse(in: CGRect(x: pt.x - r, y: pt.y - r, width: r*2, height: r*2))
        }

        // Corona rays (the sun's defining spikes).
        drawCoronaRays(center: pt, rotation: 0, numRays: 12,
                       innerR: R * 1.05, outerR: R * 2.4, width: 2.5,
                       color: corona.withAlphaComponent(0.55 * CGFloat(opacity)), context: context)
        drawCoronaRays(center: pt, rotation: .pi / 12, numRays: 8,
                       innerR: R * 1.05, outerR: R * 1.7, width: 1.5,
                       color: UIColor.white.withAlphaComponent(0.40 * CGFloat(opacity)), context: context)

        // Disc with a hotter, whiter core.
        tint.withAlphaComponent(CGFloat(opacity)).setFill()
        context.fillEllipse(in: CGRect(x: pt.x - R, y: pt.y - R, width: R*2, height: R*2))
        UIColor.white.withAlphaComponent(0.85 * CGFloat(opacity)).setFill()
        let cr = R * 0.55
        context.fillEllipse(in: CGRect(x: pt.x - cr, y: pt.y - cr, width: cr*2, height: cr*2))
    }

    /// Triangular corona rays radiating from `center` — ported from
    /// SunTrackerOverlay.drawCoronaRays (SwiftUI Canvas) to CoreGraphics.
    private static func drawCoronaRays(center: CGPoint, rotation: CGFloat,
                                       numRays: Int, innerR: CGFloat, outerR: CGFloat,
                                       width: CGFloat, color: UIColor, context: CGContext) {
        color.setFill()
        for i in 0..<numRays {
            let angle = rotation + CGFloat(i) * .pi * 2 / CGFloat(numRays)
            let perp = angle + .pi / 2
            let halfW = width / 2
            let ix = center.x + cos(angle) * innerR
            let iy = center.y + sin(angle) * innerR
            let ox = center.x + cos(angle) * outerR
            let oy = center.y + sin(angle) * outerR
            let p = UIBezierPath()
            p.move(to: CGPoint(x: ix + cos(perp) * halfW, y: iy + sin(perp) * halfW))
            p.addLine(to: CGPoint(x: ix - cos(perp) * halfW, y: iy - sin(perp) * halfW))
            p.addLine(to: CGPoint(x: ox, y: oy))
            p.close()
            p.fill()
        }
    }

    /// An informative sun-direction badge for when the sun isn't in the framed
    /// shot. Drawn along the bottom of the image: a small sun glyph, an arrow that
    /// points left/right toward the sun's bearing, and a label with the compass
    /// bearing + status ("below horizon" / "off frame"). Always visible, so the
    /// Sun Finder toggle never produces a near-invisible result.
    private static func drawSunDirectionBadge(
        atFractionX fx: CGFloat, sunData: SunData, aboveHorizon: Bool,
        in rect: CGRect, opacity: Double, context: CGContext
    ) {
        let pad = rect.width * 0.025
        let badgeH = max(22, rect.height * 0.10)
        let cy = rect.maxY - pad - badgeH / 2
        let sunColor = UIColor(red: 1.0, green: 0.78, blue: 0.20, alpha: opacity)

        // Bearing label + status.
        let bearingTxt = String(format: "%.0f° %@", sunData.azimuth, compass8(sunData.azimuth))
        let status = aboveHorizon ? "sun off frame" : "sun below horizon"
        let label = "\(bearingTxt) · \(status)"
        let font = UIFont.systemFont(ofSize: max(9, rect.height * 0.022), weight: .semibold)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: UIColor(white: 1, alpha: opacity)
        ]
        let textSize = (label as NSString).size(withAttributes: attrs)

        // Glyph + arrow geometry.
        let glyphR = badgeH * 0.30
        let arrowW = badgeH * 0.55
        let gap = badgeH * 0.22
        let contentW = glyphR * 2 + gap + arrowW + gap + textSize.width
        let bx = rect.minX + fx * rect.width
        // Centre the badge on the bearing x, clamped inside the frame.
        var startX = bx - contentW / 2
        startX = max(rect.minX + pad, min(rect.maxX - pad - contentW, startX))

        // Pill background for legibility over any image.
        let pillRect = CGRect(x: startX - gap, y: cy - badgeH / 2,
                              width: contentW + gap * 2, height: badgeH)
        UIColor(white: 0, alpha: opacity * 0.45).setFill()
        UIBezierPath(roundedRect: pillRect, cornerRadius: badgeH / 2).fill()

        // Sun glyph (disc + short rays).
        let gx = startX + glyphR
        sunColor.setFill()
        context.fillEllipse(in: CGRect(x: gx - glyphR, y: cy - glyphR,
                                       width: glyphR * 2, height: glyphR * 2))
        sunColor.setStroke(); context.setLineWidth(max(1, glyphR * 0.18))
        for i in 0..<8 {
            let a = CGFloat(i) * .pi / 4
            context.move(to: CGPoint(x: gx + cos(a) * glyphR * 1.3,
                                     y: cy + sin(a) * glyphR * 1.3))
            context.addLine(to: CGPoint(x: gx + cos(a) * glyphR * 1.7,
                                        y: cy + sin(a) * glyphR * 1.7))
        }
        context.strokePath()

        // Direction arrow: points left if the sun bearing is left of centre, else
        // right. (fx < 0.5 → sun is to camera-left.)
        let pointsLeft = fx < 0.5
        let aStart = gx + glyphR + gap
        let aEnd = aStart + arrowW
        sunColor.setFill()
        let arrow = UIBezierPath()
        let headW = badgeH * 0.30
        if pointsLeft {
            arrow.move(to: CGPoint(x: aStart, y: cy))
            arrow.addLine(to: CGPoint(x: aStart + headW, y: cy - headW))
            arrow.addLine(to: CGPoint(x: aStart + headW, y: cy + headW))
        } else {
            arrow.move(to: CGPoint(x: aEnd, y: cy))
            arrow.addLine(to: CGPoint(x: aEnd - headW, y: cy - headW))
            arrow.addLine(to: CGPoint(x: aEnd - headW, y: cy + headW))
        }
        arrow.close(); arrow.fill()
        sunColor.setStroke(); context.setLineWidth(max(1.5, badgeH * 0.06))
        context.move(to: CGPoint(x: aStart, y: cy))
        context.addLine(to: CGPoint(x: aEnd, y: cy))
        context.strokePath()

        // Label.
        (label as NSString).draw(
            at: CGPoint(x: aEnd + gap, y: cy - textSize.height / 2), withAttributes: attrs)
    }

    // MARK: - Private: Stand-in

    private static func drawStandIn(
        _ standInImage: UIImage,
        in rect: CGRect,
        opacity: Double,
        context: CGContext
    ) {
        context.setAlpha(CGFloat(opacity))
        standInImage.draw(in: rect)
        context.setAlpha(1.0)
    }

    // MARK: - Private: Scope Overlay

    private static func drawScopeOverlay(
        in rect: CGRect,
        mode: String,
        position: String,
        histogramData: HistogramData?,
        waveformData: WaveformData?,
        vectorscopeData: VectorscopeData?,
        opacity: Double,
        context: CGContext
    ) {
        let scopeSize: CGFloat = min(rect.width, rect.height) * 0.25
        let padding: CGFloat = 12

        let scopeRect = positionRect(
            size: CGSize(width: scopeSize, height: scopeSize),
            in: rect,
            position: position,
            padding: padding
        )

        // Draw scope background
        UIColor(white: 0, alpha: opacity * 0.6).setFill()
        context.fill(scopeRect)

        // Draw border
        UIColor(white: 0.5, alpha: opacity).setStroke()
        context.stroke(scopeRect, width: 1.0)

        // Draw scope content (simplified — full rendering would use HistogramView, etc.)
        switch mode {
        case "histogram":
            drawHistogramInRect(scopeRect, data: histogramData, opacity: opacity, context: context)
        case "waveform":
            drawWaveformInRect(scopeRect, data: waveformData, opacity: opacity, context: context)
        case "vectorscope":
            drawVectorscopeInRect(scopeRect, data: vectorscopeData, opacity: opacity, context: context)
        default:
            break
        }
    }

    private static func drawHistogramInRect(
        _ rect: CGRect,
        data: HistogramData?,
        opacity: Double,
        context: CGContext
    ) {
        guard let data = data else { return }

        let barWidth = rect.width / CGFloat(data.luma.count)
        let maxValue = data.luma.max() ?? 1

        UIColor(red: 0.8, green: 0.8, blue: 0.8, alpha: opacity).setFill()

        for (i, value) in data.luma.enumerated() {
            let normalized = CGFloat(value) / CGFloat(maxValue)
            let barHeight = rect.height * normalized
            let barRect = CGRect(
                x: rect.minX + barWidth * CGFloat(i),
                y: rect.maxY - barHeight,
                width: barWidth,
                height: barHeight
            )
            context.fill(barRect)
        }
    }

    private static func drawWaveformInRect(
        _ rect: CGRect,
        data: WaveformData?,
        opacity: Double,
        context: CGContext
    ) {
        // Placeholder: draw a simple waveform outline from first luma column
        guard let data = data, !data.luma.isEmpty else { return }

        UIColor(white: 0.7, alpha: opacity).setStroke()
        context.setLineWidth(1.0)

        let firstColumn = data.luma[0]
        guard !firstColumn.isEmpty else { return }

        let step = rect.width / CGFloat(firstColumn.count)
        var first = true
        for (i, sample) in firstColumn.enumerated() {
            let x = rect.minX + step * CGFloat(i)
            let normalized = CGFloat(sample) / 255.0
            let y = rect.maxY - rect.height * normalized
            if first {
                context.move(to: CGPoint(x: x, y: y))
                first = false
            } else {
                context.addLine(to: CGPoint(x: x, y: y))
            }
        }
        context.strokePath()
    }

    private static func drawVectorscopeInRect(
        _ rect: CGRect,
        data: VectorscopeData?,
        opacity: Double,
        context: CGContext
    ) {
        // Draw vectorscope circle outline
        UIColor(white: 0.5, alpha: opacity).setStroke()
        context.setLineWidth(1.0)

        let center = CGPoint(x: rect.midX, y: rect.midY)
        let radius = min(rect.width, rect.height) * 0.4

        context.addEllipse(in: CGRect(
            x: center.x - radius,
            y: center.y - radius,
            width: radius * 2,
            height: radius * 2
        ))
        context.strokePath()

        // Plot sample points if available
        guard let data = data, !data.points.isEmpty else { return }

        UIColor(red: 0.0, green: 1.0, blue: 0.5, alpha: opacity).setFill()

        for point in data.points {
            let uNorm = CGFloat(point.u + 0.5) * radius  // Normalize [-0.5, 0.5] to screen
            let vNorm = CGFloat(point.v + 0.5) * radius
            let dotPos = CGPoint(x: center.x + uNorm, y: center.y + vNorm)
            let dotSize: CGFloat = 2
            context.fillEllipse(in: CGRect(
                x: dotPos.x - dotSize,
                y: dotPos.y - dotSize,
                width: dotSize * 2,
                height: dotSize * 2
            ))
        }
    }

    private static func positionRect(
        size: CGSize,
        in container: CGRect,
        position: String,
        padding: CGFloat
    ) -> CGRect {
        switch position {
        case "topLeft":
            return CGRect(x: container.minX + padding, y: container.minY + padding,
                         width: size.width, height: size.height)
        case "topRight":
            return CGRect(x: container.maxX - size.width - padding, y: container.minY + padding,
                         width: size.width, height: size.height)
        case "bottomLeft":
            return CGRect(x: container.minX + padding, y: container.maxY - size.height - padding,
                         width: size.width, height: size.height)
        case "bottomRight":
            return CGRect(x: container.maxX - size.width - padding, y: container.maxY - size.height - padding,
                         width: size.width, height: size.height)
        default:
            return CGRect(x: container.maxX - size.width - padding, y: container.maxY - size.height - padding,
                         width: size.width, height: size.height)
        }
    }

    // MARK: - Private: Metadata Overlay

    private static func drawMetadataOverlay(
        in rect: CGRect,
        metadata: MetadataOverlay,
        position: String,
        fields: [String],
        opacity: Double,
        context: CGContext
    ) {
        // Collect formatted lines
        var lines: [String] = []
        for field in fields {
            if let formatted = metadata.formatField(field) {
                lines.append(formatted)
            }
        }

        guard !lines.isEmpty else { return }

        // Font setup
        let fontSize = max(14, rect.width * 0.018)
        let font = UIFont.monospacedSystemFont(ofSize: fontSize, weight: .medium)
        let textColor = UIColor(white: 0.95, alpha: opacity)

        let lineHeight = fontSize * 1.4
        let padding: CGFloat = 16
        let textWidth = rect.width - padding * 2

        // Calculate bounding box
        let totalHeight = CGFloat(lines.count) * lineHeight + padding * 2
        let boxWidth = textWidth + padding * 2

        // Position the overlay
        let overlayRect: CGRect
        switch position {
        case "top":
            overlayRect = CGRect(
                x: rect.minX + padding,
                y: rect.minY + padding,
                width: boxWidth,
                height: totalHeight
            )
        case "overlay":
            overlayRect = CGRect(
                x: rect.minX + padding,
                y: rect.midY - totalHeight / 2,
                width: boxWidth,
                height: totalHeight
            )
        default:  // "bottom"
            overlayRect = CGRect(
                x: rect.minX + padding,
                y: rect.maxY - totalHeight - padding,
                width: boxWidth,
                height: totalHeight
            )
        }

        // Draw semi-transparent background
        UIColor(white: 0, alpha: opacity * 0.5).setFill()
        context.fill(overlayRect)

        // Draw border
        UIColor(white: 0.5, alpha: opacity * 0.7).setStroke()
        context.setLineWidth(0.5)
        context.stroke(overlayRect)

        // Draw text lines
        var y = overlayRect.minY + padding
        for line in lines {
            drawText(
                line,
                at: CGPoint(x: overlayRect.minX + padding, y: y),
                font: font,
                color: textColor,
                maxWidth: textWidth,
                ctx: context
            )
            y += lineHeight
        }
    }

    // MARK: - Utility: Text Drawing

    private static func drawText(
        _ text: String,
        at origin: CGPoint,
        font: UIFont,
        color: UIColor,
        maxWidth: CGFloat = .infinity,
        ctx: CGContext
    ) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color
        ]
        let str = NSAttributedString(string: text, attributes: attrs)
        let boundingW = maxWidth == .infinity ? 2000 : maxWidth
        let bounds = str.boundingRect(
            with: CGSize(width: boundingW, height: 1000),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            context: nil)

        // UIKit text draws in flipped coords; we push/pop a transform.
        ctx.saveGState()
        ctx.translateBy(x: origin.x, y: origin.y + bounds.height)
        ctx.scaleBy(x: 1, y: -1)
        str.draw(with: CGRect(origin: .zero, size: CGSize(width: boundingW, height: bounds.height + 4)),
                 options: [.usesLineFragmentOrigin, .usesFontLeading],
                 context: nil)
        ctx.restoreGState()
    }

    // MARK: - Utility: Image Scaling

    private static func scaleImage(_ image: UIImage, toWidth width: CGFloat) -> UIImage {
        guard image.size.width != width else { return image }

        let scale = width / image.size.width
        let newHeight = image.size.height * scale
        let newSize = CGSize(width: width, height: newHeight)

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        let renderer = UIGraphicsImageRenderer(size: newSize, format: format)

        return renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: newSize))
        }
    }
}
