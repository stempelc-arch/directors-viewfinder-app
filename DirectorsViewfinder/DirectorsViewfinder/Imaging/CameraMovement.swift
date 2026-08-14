//
//  CameraMovement.swift
//  DirectorsViewfinder
//
//  Camera-movement metadata for a capture + the programmatic arrow diagrams
//  that describe each move. The raw value IS the human label, so every slate
//  UI (Review, companion editor, gallery detail) can store/show the string
//  directly, and `CameraMovement(rawValue:)` maps a stored capture back to its
//  glyph for the PDF burn-in. Diagrams are drawn in CoreGraphics (like the
//  scopes / sun graph / slate) so ONE renderer feeds both the picker and the
//  report — no bundled assets.
//

import UIKit

/// A grip/camera movement. `rawValue` doubles as the display label so it can be
/// stored on `Capture.cameraMovement` and shown in a plain-string dropdown.
enum CameraMovement: String, CaseIterable, Identifiable {
    // From the reference sheet.
    case dollyIn      = "Dolly In"
    case dollyOut     = "Dolly Out"
    case zoomIn       = "Zoom In"
    case zoomOut      = "Zoom Out"
    case panRight     = "Pan Right"
    case panLeft      = "Pan Left"
    case tiltUp       = "Tilt Up"
    case tiltDown     = "Tilt Down"
    case craneUp      = "Crane / Jib Up"
    case craneDown    = "Crane / Jib Down"
    // Newly authored diagrams.
    case pedestalUp   = "Pedestal Up"
    case pedestalDown = "Pedestal Down"
    case truckRight   = "Truck Right"
    case truckLeft    = "Truck Left"
    case dollyZoomIn  = "Dolly Zoom In"
    case dollyZoomOut = "Dolly Zoom Out"

    var id: String { rawValue }

    /// Human-readable label (identical to the stored raw value).
    var label: String { rawValue }

    /// The dropdown options, in reference-sheet order (new moves appended).
    static var pickerOptions: [String] { allCases.map(\.rawValue) }
}

// MARK: - Diagram renderer

/// Draws the white-arrow movement diagrams. Pure CoreGraphics so it works in the
/// SwiftUI picker (via `image`) and the CoreGraphics PDF burn-in identically.
enum CameraMovementGlyph {

    /// A transparent diagram image for `movement`, sized `size`, arrows drawn in
    /// `color`. Used for the report burn-in (semi-transparent white) and previews.
    static func image(_ movement: CameraMovement,
                      size: CGSize,
                      color: UIColor = .white) -> UIImage {
        let fmt = UIGraphicsImageRendererFormat.default()
        fmt.opaque = false
        fmt.scale = 0
        return UIGraphicsImageRenderer(size: size, format: fmt).image { rc in
            draw(movement, in: CGRect(origin: .zero, size: size), ctx: rc.cgContext, color: color)
        }
    }

    /// Draws `movement`'s diagram into `rect` of `ctx`. Origin top-left, y-down
    /// (UIKit). No frame border is drawn — the still (or picker chrome) is the
    /// frame; only the arrows are painted.
    static func draw(_ movement: CameraMovement, in rect: CGRect, ctx: CGContext, color: UIColor) {
        ctx.saveGState()
        ctx.setStrokeColor(color.cgColor)
        ctx.setFillColor(color.cgColor)

        // Small, edge-anchored arrows: a discreet indicator hugging the frame
        // margins, leaving a large clear centre over the subject. Sizes derive from
        // the SHORTER side (`s`) and positions anchor to the edges, so the diagram
        // keeps its shape and its margins at any aspect ratio (1.33 → 2.76).
        let a = rect.insetBy(dx: rect.width * 0.03, dy: rect.height * 0.03)
        let s = min(a.width, a.height)
        let lw = max(1.2, s * 0.028)
        let cx = a.midX

        func px(_ fx: CGFloat) -> CGFloat { a.minX + fx * a.width }
        func py(_ fy: CGFloat) -> CGFloat { a.minY + fy * a.height }
        func pt(_ fx: CGFloat, _ fy: CGFloat) -> CGPoint { CGPoint(x: px(fx), y: py(fy)) }

        switch movement {
        case .dollyIn:
            // Converging dashed train track from the bottom centre toward the
            // horizon; heads on the FAR ends = pushing in.
            dollyTrack(ctx, in: a, s: s, inward: true, lw: lw)
        case .dollyOut:
            // Heads on the NEAR ends = pulling back toward the viewer.
            dollyTrack(ctx, in: a, s: s, inward: false, lw: lw)

        case .zoomIn:
            cornerArrows(ctx, in: a, inward: true, lw: lw)
        case .zoomOut:
            cornerArrows(ctx, in: a, inward: false, lw: lw)

        case .panRight:
            // Short arrows hugging the top + bottom edges. y is held off the very
            // edge by the head's spread (≈lw×1.9) so it can never clip.
            straightArrow(ctx, from: pt(0.34, 0.06), to: pt(0.66, 0.06), lw: lw)
            straightArrow(ctx, from: pt(0.34, 0.94), to: pt(0.66, 0.94), lw: lw)
        case .panLeft:
            straightArrow(ctx, from: pt(0.66, 0.06), to: pt(0.34, 0.06), lw: lw)
            straightArrow(ctx, from: pt(0.66, 0.94), to: pt(0.34, 0.94), lw: lw)

        case .tiltUp:
            tiltArcs(ctx, in: a, s: s, up: true, lw: lw)
        case .tiltDown:
            tiltArcs(ctx, in: a, s: s, up: false, lw: lw)

        case .craneUp:
            // Vertical arrows against the left + right edges. x is an ABSOLUTE
            // inset from each edge (not a width fraction) so the gap to the edge —
            // and the head's clearance — is identical at every aspect ratio.
            let cl = a.minX + s * 0.07, cr = a.maxX - s * 0.07
            straightArrow(ctx, from: CGPoint(x: cl, y: py(0.74)), to: CGPoint(x: cl, y: py(0.26)), lw: lw)
            straightArrow(ctx, from: CGPoint(x: cr, y: py(0.74)), to: CGPoint(x: cr, y: py(0.26)), lw: lw)
        case .craneDown:
            let dl = a.minX + s * 0.07, dr = a.maxX - s * 0.07
            straightArrow(ctx, from: CGPoint(x: dl, y: py(0.26)), to: CGPoint(x: dl, y: py(0.74)), lw: lw)
            straightArrow(ctx, from: CGPoint(x: dr, y: py(0.26)), to: CGPoint(x: dr, y: py(0.74)), lw: lw)

        case .pedestalUp:
            pedestal(ctx, up: true, cx: cx, area: a, lw: lw)
        case .pedestalDown:
            pedestal(ctx, up: false, cx: cx, area: a, lw: lw)

        case .truckRight:
            // DASHED arrows on the top + bottom edges — the dashed shafts (the
            // dolly track) are what distinguish truck from pan's solid arrows.
            dashedArrow(ctx, from: pt(0.34, 0.06), to: pt(0.66, 0.06), lw: lw)
            dashedArrow(ctx, from: pt(0.34, 0.94), to: pt(0.66, 0.94), lw: lw)
        case .truckLeft:
            dashedArrow(ctx, from: pt(0.66, 0.06), to: pt(0.34, 0.06), lw: lw)
            dashedArrow(ctx, from: pt(0.66, 0.94), to: pt(0.34, 0.94), lw: lw)

        case .dollyZoomIn:
            // Vertigo: frame widens (corner arrows out) while the camera pushes in
            // — the dolly component is the SAME converging track as Dolly In.
            cornerArrows(ctx, in: a, inward: false, lw: lw)
            dollyTrack(ctx, in: a, s: s, inward: true, lw: lw)
        case .dollyZoomOut:
            // Reverse Vertigo: frame tightens (corner arrows in) + pull-back track.
            cornerArrows(ctx, in: a, inward: true, lw: lw)
            dollyTrack(ctx, in: a, s: s, inward: false, lw: lw)
        }
        ctx.restoreGState()
    }

    // MARK: Primitives

    private static func arrowHead(_ ctx: CGContext, tip: CGPoint, angle: CGFloat, size: CGFloat) {
        let spread = size * 0.55
        let base = CGPoint(x: tip.x - cos(angle) * size, y: tip.y - sin(angle) * size)
        let left = CGPoint(x: base.x - sin(angle) * spread, y: base.y + cos(angle) * spread)
        let right = CGPoint(x: base.x + sin(angle) * spread, y: base.y - cos(angle) * spread)
        ctx.move(to: tip); ctx.addLine(to: left); ctx.addLine(to: right)
        ctx.closePath(); ctx.fillPath()
    }

    private static func straightArrow(_ ctx: CGContext, from p0: CGPoint, to p1: CGPoint, lw: CGFloat) {
        let angle = atan2(p1.y - p0.y, p1.x - p0.x)
        let head = lw * 3.4
        // Stop the shaft short of the tip so the filled head sits cleanly on it.
        let shaftEnd = CGPoint(x: p1.x - cos(angle) * head * 0.6,
                               y: p1.y - sin(angle) * head * 0.6)
        ctx.setLineWidth(lw); ctx.setLineCap(.round)
        ctx.move(to: p0); ctx.addLine(to: shaftEnd); ctx.strokePath()
        arrowHead(ctx, tip: p1, angle: angle, size: head)
    }

    /// A circular-arc arrow: strokes the FULL arc (center/radius, a0→a1), then
    /// anchors the standard head's BASE CENTRE exactly on the arc's endpoint, tip
    /// extending outward along the tangent there (sampled numerically so it's
    /// correct regardless of sweep direction). The line therefore connects dead
    /// centre to the back of the arrow — no trim heuristics; earlier attempts that
    /// put the TIP on the circle either poked the line through the point or left
    /// it intersecting the head's side (the arc curves away from the tangent).
    private static func arcArrow(_ ctx: CGContext, center: CGPoint, radius: CGFloat,
                                 from a0: CGFloat, to a1: CGFloat, lw: CGFloat) {
        func p(_ t: CGFloat) -> CGPoint { CGPoint(x: center.x + radius * cos(t), y: center.y + radius * sin(t)) }
        let head = lw * 3.4
        let dir: CGFloat = a1 > a0 ? 1 : -1
        ctx.setLineWidth(lw); ctx.setLineCap(.round)
        ctx.addArc(center: center, radius: radius, startAngle: a0, endAngle: a1, clockwise: a1 < a0)
        ctx.strokePath()
        let base = p(a1)
        let before = p(a1 - dir * 0.09)
        let angle = atan2(base.y - before.y, base.x - before.x)
        let tip = CGPoint(x: base.x + cos(angle) * head, y: base.y + sin(angle) * head)
        arrowHead(ctx, tip: tip, angle: angle, size: head)
    }

    /// Tilt: a deep arc curl in each upper (or lower) corner, head pointing
    /// straight up (or down) on the OUTER side — the reference-sheet swoosh.
    /// Anchored to the frame edges with sizes from the shorter side, so it holds
    /// its shape at any aspect ratio; the whole curl stays inside the outer 35%
    /// band even on a square crop (the centre-clear guarantee).
    private static func tiltArcs(_ ctx: CGContext, in a: CGRect, s: CGFloat, up: Bool, lw: CGFloat) {
        // Tight radius + 135° sweep = a pronounced curl; the head's BASE rides the
        // arc's end (see arcArrow), tip released straight up/down past it.
        let r = s * 0.15
        // Clear of the edge by more than the head's half-spread, so the head can
        // never bleed off-frame on a narrow (square) crop.
        let margin = s * 0.06
        let y = up ? a.minY + s * 0.19 : a.maxY - s * 0.19
        let leftC = CGPoint(x: a.minX + margin + r, y: y)
        let rightC = CGPoint(x: a.maxX - margin - r, y: y)
        // Sweep capped where the arc's innermost point would cross into the centre
        // band on a 1.00:1 crop.
        let t0: CGFloat = .pi * 0.25
        if up {
            arcArrow(ctx, center: leftC, radius: r, from: t0, to: .pi, lw: lw)
            arcArrow(ctx, center: rightC, radius: r, from: .pi - t0, to: 0, lw: lw)
        } else {
            arcArrow(ctx, center: leftC, radius: r, from: 2 * .pi - t0, to: .pi, lw: lw)
            arcArrow(ctx, center: rightC, radius: r, from: .pi + t0, to: .pi * 2, lw: lw)
        }
    }

    /// Four diagonal corner arrows, pointing toward the centre (`inward`) or the
    /// corners (`!inward`) — the zoom-in / zoom-out framing.
    private static func cornerArrows(_ ctx: CGContext, in a: CGRect, inward: Bool, lw: CGFloat) {
        // Small arrows tucked right into the corners; large clear centre.
        let outer: CGFloat = 0.01, inner: CGFloat = 0.13
        let corners: [(CGFloat, CGFloat)] = [(0, 0), (1, 0), (0, 1), (1, 1)]
        for (fx, fy) in corners {
            let cornerX = a.minX + (fx == 0 ? outer : 1 - outer) * a.width
            let cornerY = a.minY + (fy == 0 ? outer : 1 - outer) * a.height
            let innerX = a.minX + (fx == 0 ? inner : 1 - inner) * a.width
            let innerY = a.minY + (fy == 0 ? inner : 1 - inner) * a.height
            let cornerP = CGPoint(x: cornerX, y: cornerY)
            let innerP = CGPoint(x: innerX, y: innerY)
            if inward {
                straightArrow(ctx, from: cornerP, to: innerP, lw: lw)
            } else {
                straightArrow(ctx, from: innerP, to: cornerP, lw: lw)
            }
        }
    }

    /// A vertical arrow on a pedestal column + ground bar (rise / lower).
    private static func pedestal(_ ctx: CGContext, up: Bool, cx: CGFloat, area a: CGRect, lw: CGFloat) {
        // The ground bar sits on the bottom edge; the arrow stays in the lower
        // band so the pedestal reads as a vertical lift without crossing the frame.
        // Sized from the shorter side so the bar/column keep their proportions at
        // any aspect ratio (a width-based bar balloons on a 2.39 frame).
        let s = min(a.width, a.height)
        let baseY = a.maxY - s * 0.02
        let halfBar = s * 0.16
        ctx.setLineWidth(lw); ctx.setLineCap(.round)
        ctx.move(to: CGPoint(x: cx - halfBar, y: baseY))
        ctx.addLine(to: CGPoint(x: cx + halfBar, y: baseY))
        ctx.strokePath()
        // Short column stub from the bar up to the arrow tail.
        let columnTop = baseY - s * 0.06
        ctx.move(to: CGPoint(x: cx, y: baseY))
        ctx.addLine(to: CGPoint(x: cx, y: columnTop))
        ctx.strokePath()
        // Keep the whole gesture in the lower band near the bottom edge.
        let arrowTop = a.maxY - a.height * 0.26
        if up {
            straightArrow(ctx, from: CGPoint(x: cx, y: columnTop),
                          to: CGPoint(x: cx, y: arrowTop), lw: lw * 1.3)
        } else {
            straightArrow(ctx, from: CGPoint(x: cx, y: arrowTop),
                          to: CGPoint(x: cx, y: columnTop), lw: lw * 1.3)
        }
    }

    /// Converging dashed "train track" rising from the bottom centre toward the
    /// horizon — the dolly gesture. Two dashed rails converge in perspective,
    /// rising ~1/3 of the frame height; heads sit on the FAR (top) ends for
    /// dolly in, on the NEAR (bottom) ends for dolly out. Bottom-anchored and
    /// s-sized so it never enters the frame's centre band at any aspect ratio.
    private static func dollyTrack(_ ctx: CGContext, in a: CGRect, s: CGFloat, inward: Bool, lw: CGFloat) {
        let cx = a.midX
        let bottomY = a.maxY - s * 0.02
        let topY = bottomY - a.height * 0.30
        let bottomSpread = s * 0.16
        let topSpread = s * 0.055
        let bl = CGPoint(x: cx - bottomSpread, y: bottomY)
        let br = CGPoint(x: cx + bottomSpread, y: bottomY)
        let tl = CGPoint(x: cx - topSpread, y: topY)
        let tr = CGPoint(x: cx + topSpread, y: topY)
        if inward {
            dashedArrow(ctx, from: bl, to: tl, lw: lw)
            dashedArrow(ctx, from: br, to: tr, lw: lw)
        } else {
            dashedArrow(ctx, from: tl, to: bl, lw: lw)
            dashedArrow(ctx, from: tr, to: br, lw: lw)
        }
    }

    /// A straight arrow whose shaft is DASHED (the dolly-track look) — truck's
    /// differentiator vs pan's solid arrows. Same head + joint as `straightArrow`.
    private static func dashedArrow(_ ctx: CGContext, from p0: CGPoint, to p1: CGPoint, lw: CGFloat) {
        let angle = atan2(p1.y - p0.y, p1.x - p0.x)
        let head = lw * 3.4
        let shaftEnd = CGPoint(x: p1.x - cos(angle) * head * 0.6,
                               y: p1.y - sin(angle) * head * 0.6)
        ctx.saveGState()
        ctx.setLineWidth(lw); ctx.setLineCap(.butt)
        ctx.setLineDash(phase: 0, lengths: [lw * 2.4, lw * 2.0])
        ctx.move(to: p0); ctx.addLine(to: shaftEnd); ctx.strokePath()
        ctx.restoreGState()
        arrowHead(ctx, tip: p1, angle: angle, size: head)
    }
}
