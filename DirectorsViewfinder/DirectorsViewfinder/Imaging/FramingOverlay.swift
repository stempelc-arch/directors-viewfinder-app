//
//  FramingOverlay.swift
//  DirectorsViewfinder
//

import SwiftUI

enum ZoomMode {
    case normal
    case tooWide
    case clamped
}

struct FramingOverlay: View {
    let aspectRatio: AspectRatio
    let showSafeArea: Bool
    var zoomMode: ZoomMode = .normal
    var tooWideRatio: Double = 1.0    // < 1.0 when tooWide: required/1x zoom
    var overscaleRatio: Double = 1.0  // > 1.0 when clamped: required/maxZoom
    var showAspectLabel: Bool = true

    var body: some View {
        Canvas { ctx, size in
            // Everything computed from a single size source — no mismatch possible
            let cinemaFrame = computeCinemaFrame(size: size)
            drawOverlay(ctx: ctx, size: size, frame: cinemaFrame)
            drawCorners(ctx: ctx, size: size, frame: cinemaFrame)
            if showSafeArea && zoomMode == .normal {
                drawSafeArea(ctx: ctx, frame: cinemaFrame)
            }
            drawBadge(ctx: ctx, size: size, frame: cinemaFrame)
        }
        .ignoresSafeArea()
        // Ratio label as SwiftUI overlay so it can use Text properly
        .overlay(alignment: .bottomLeading) { ratioLabel }
    }

    // MARK: - Cinema frame geometry

    private func computeCinemaFrame(size: CGSize) -> CGRect {
        let base = FOVEngine.cropRect(for: aspectRatio, in: size)
        switch zoomMode {
        case .normal:
            return base
        case .tooWide:
            // The live feed is scaled down (in QuickViewfinderView) by tooWideRatio so it
            // fills only a centered sub-window. Return that inner window so the bars black
            // out everything around it on all four sides. Corner marks are drawn separately
            // at the full cinema frame boundary (base).
            let r = CGFloat(tooWideRatio)
            return CGRect(
                x: base.midX - base.width  * r / 2,
                y: base.midY - base.height * r / 2,
                width:  base.width  * r,
                height: base.height * r
            )
        case .clamped:
            let s = CGFloat(overscaleRatio)
            return CGRect(x: (size.width  - base.width  * s) / 2,
                          y: (size.height - base.height * s) / 2,
                          width:  base.width  * s,
                          height: base.height * s)
        }
    }

    // MARK: - Draw overlay / bars

    private func drawOverlay(ctx: GraphicsContext, size: CGSize, frame: CGRect) {
        switch zoomMode {
        case .normal:
            var p = Path(); p.addRect(CGRect(origin: .zero, size: size)); p.addRect(frame)
            ctx.fill(p, with: .color(.black), style: FillStyle(eoFill: true))

        case .tooWide:
            // EO fill: black everything outside the inner window (frame = base × tooWideRatio)
            // on all four sides. This is the standard letterbox PLUS the missing-FOV margin
            // the phone can't reach. The scaled-down live feed fills the inner window.
            var p = Path(); p.addRect(CGRect(origin: .zero, size: size)); p.addRect(frame)
            ctx.fill(p, with: .color(.black), style: FillStyle(eoFill: true))

        case .clamped:
            break
        }
    }

    // MARK: - Draw corner marks

    private func drawCorners(ctx: GraphicsContext, size: CGSize, frame: CGRect) {
        switch zoomMode {
        case .normal:
            let len: CGFloat = 22; let t: CGFloat = 1.5
            let c = Color.white.opacity(0.88)
            corner(ctx, frame.minX, frame.minY,  1,  1, len, t, c)
            corner(ctx, frame.maxX, frame.minY, -1,  1, len, t, c)
            corner(ctx, frame.minX, frame.maxY,  1, -1, len, t, c)
            corner(ctx, frame.maxX, frame.maxY, -1, -1, len, t, c)

        case .tooWide:
            // Corners mark the full cinema frame boundary (base), not the inner window.
            let cineBase = FOVEngine.cropRect(for: aspectRatio, in: size)
            let len: CGFloat = 22; let t: CGFloat = 1.5
            let c = Color.white.opacity(0.88)
            corner(ctx, cineBase.minX, cineBase.minY,  1,  1, len, t, c)
            corner(ctx, cineBase.maxX, cineBase.minY, -1,  1, len, t, c)
            corner(ctx, cineBase.minX, cineBase.maxY,  1, -1, len, t, c)
            corner(ctx, cineBase.maxX, cineBase.maxY, -1, -1, len, t, c)

        case .clamped:
            let len: CGFloat = 48; let t: CGFloat = 2.0
            let c = Color.dvAmber.opacity(0.9)
            let pad: CGFloat = 3
            let lx = min(frame.minX, -pad)
            let rx = max(frame.maxX, size.width  + pad)
            let ty = min(frame.minY, -pad)
            let by = max(frame.maxY, size.height + pad)
            corner(ctx, lx, ty,  1,  1, len, t, c)
            corner(ctx, rx, ty, -1,  1, len, t, c)
            corner(ctx, lx, by,  1, -1, len, t, c)
            corner(ctx, rx, by, -1, -1, len, t, c)
            ctx.stroke(Path(CGRect(origin: .zero, size: size).insetBy(dx: 1, dy: 1)),
                       with: .color(c.opacity(0.3)),
                       style: StrokeStyle(lineWidth: 1.5, dash: [8, 7]))
        }
    }

    // Corner mark: L-shape pointing inward from (x,y)
    private func corner(_ ctx: GraphicsContext,
                        _ x: CGFloat, _ y: CGFloat,
                        _ hd: CGFloat, _ vd: CGFloat,
                        _ len: CGFloat, _ t: CGFloat, _ c: Color) {
        var h = Path()
        h.move(to: .init(x: x, y: y)); h.addLine(to: .init(x: x + hd*len, y: y))
        ctx.stroke(h, with: .color(c), lineWidth: t)
        var v = Path()
        v.move(to: .init(x: x, y: y)); v.addLine(to: .init(x: x, y: y + vd*len))
        ctx.stroke(v, with: .color(c), lineWidth: t)
    }

    // Two-arm mark: draws from a corner point to explicit h and v endpoints
    private func twoArm(_ ctx: GraphicsContext,
                        from origin: CGPoint, h: CGPoint, v: CGPoint,
                        t: CGFloat, c: Color) {
        var hp = Path(); hp.move(to: origin); hp.addLine(to: h)
        ctx.stroke(hp, with: .color(c), lineWidth: t)
        var vp = Path(); vp.move(to: origin); vp.addLine(to: v)
        ctx.stroke(vp, with: .color(c), lineWidth: t)
    }

    // MARK: - Safe area guides

    private func drawSafeArea(ctx: GraphicsContext, frame: CGRect) {
        for (inset, op): (CGFloat, Double) in
            [(frame.width*0.05, 0.35), (frame.width*0.10, 0.25)] {
            let r = frame.insetBy(dx: inset, dy: inset * frame.height / frame.width)
            ctx.stroke(Path(r), with: .color(.white.opacity(op)),
                       style: StrokeStyle(lineWidth: 0.5, dash: [4, 4]))
        }
    }

    // MARK: - Badge (drawn in Canvas so it's always visible)

    private func drawBadge(ctx: GraphicsContext, size: CGSize, frame: CGRect) {
        // Ratio label — hidden when info overlay is active
        if showAspectLabel {
            let labelX = max(frame.minX, 0) + 6
            let labelY = min(frame.maxY, size.height) - 6
            ctx.draw(
                Text(aspectRatio.name)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.65)),
                at: CGPoint(x: labelX, y: labelY),
                anchor: .bottomLeading
            )
        }

        // Status badge — centered at top, only for non-normal modes
        guard zoomMode != .normal else { return }
        let badgeLabel = zoomMode == .tooWide ? "⚠ Wider than camera" : "⚠ Max zoom reached"
        ctx.draw(
            Text(badgeLabel)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color.dvAmber),
            at: CGPoint(x: size.width / 2, y: 12),
            anchor: .top
        )
    }

    private var ratioLabel: some View { EmptyView() }
}
