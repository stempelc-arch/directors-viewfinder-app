//
//  CoverageOverlay.swift
//  DirectorsViewfinder
//
//  Visualizes lens image circle coverage vs active sensor format.
//
//  Layout (all in screen-space, centred on the viewfinder crop rect):
//    • Darkened vignette ring  — area outside the image circle
//    • White dashed circle     — lens image circle boundary
//    • Amber dashed rectangle  — active sensor/format crop
//    • Corner marks            — same style as FramingOverlay
//    • Text badge              — coverage % + lens name
//
//  Coverage % = (format diagonal / image circle diameter) × 100.
//  100 % means the image circle exactly inscribes the format diagonal
//  (no vignetting). < 100 % means vignetting will occur.
//

import SwiftUI

// MARK: - Coverage engine

struct CoverageResult {
    /// Diameter of the lens image circle in mm.
    let imageCircleMM: Double
    /// Diagonal of the active sensor format in mm.
    let formatDiagonalMM: Double
    /// 0–100+. 100 = image circle exactly covers format diagonal. >100 = safe.
    let coveragePct: Double
    /// True when the image circle is smaller than the format diagonal.
    var hasVignetting: Bool { coveragePct < 100 }

    static func compute(imageCircleMM: Double, format: RecordingFormat) -> CoverageResult {
        let diag = (format.activeWidthMM * format.activeWidthMM +
                    format.activeHeightMM * format.activeHeightMM).squareRoot()
        let pct = (imageCircleMM / diag) * 100.0
        return CoverageResult(imageCircleMM: imageCircleMM,
                              formatDiagonalMM: diag,
                              coveragePct: pct)
    }
}

// MARK: - Overlay view

struct CoverageOverlay: View {
    let imageCircleMM: Double       // from selected lens / catalog focal
    let format: RecordingFormat     // currently selected recording format
    let aspectRatio: AspectRatio    // for crop rect positioning
    /// Optional label shown in the badge (e.g. lens name)
    var lensLabel: String = ""
    /// Active anamorphic squeeze (1.0 = spherical). Shown as the desqueeze note.
    var squeeze: Double = 1.0

    private var result: CoverageResult {
        CoverageResult.compute(imageCircleMM: imageCircleMM, format: format)
    }

    var body: some View {
        GeometryReader { geo in
            let screen = geo.size
            // Use same crop rect as FramingOverlay so everything aligns
            let cropRect = FOVEngine.cropRect(for: aspectRatio, in: screen)
            let center = CGPoint(x: cropRect.midX, y: cropRect.midY)

            // Scale factor: map mm to screen pixels
            // The crop rect width represents format.activeWidthMM
            let pxPerMM = cropRect.width / format.activeWidthMM

            // Image circle radius in screen pixels
            let circleRadiusPx = CGFloat(imageCircleMM / 2.0) * pxPerMM

            ZStack {
                // ── Vignette ring — darkened area outside image circle ──
                if result.hasVignetting {
                    VignetteRing(center: center,
                                 circleRadius: circleRadiusPx,
                                 cropRect: cropRect)
                }

                Canvas { ctx, size in
                    // ── Image circle — white dashed ──────────────────────
                    let circleRect = CGRect(
                        x: center.x - circleRadiusPx,
                        y: center.y - circleRadiusPx,
                        width: circleRadiusPx * 2,
                        height: circleRadiusPx * 2
                    )
                    ctx.stroke(
                        Path(ellipseIn: circleRect),
                        with: .color(.white.opacity(0.7)),
                        style: StrokeStyle(lineWidth: 1.0, dash: [6, 4])
                    )

                    // ── Format rectangle — amber dashed ──────────────────
                    let formatW = cropRect.width
                    let formatH = CGFloat(format.activeHeightMM) * pxPerMM
                    let formatRect = CGRect(
                        x: center.x - formatW / 2,
                        y: center.y - formatH / 2,
                        width: formatW,
                        height: formatH
                    )
                    ctx.stroke(
                        Path(formatRect),
                        with: .color(Color(red: 1, green: 0.62, blue: 0.1).opacity(0.85)),
                        style: StrokeStyle(lineWidth: 1.2, dash: [5, 3])
                    )

                    // ── Corner marks on format rect ───────────────────────
                    drawCorners(ctx: ctx, rect: formatRect, color: Color(red: 1, green: 0.62, blue: 0.1))

                    // ── Diagonal lines (show extent of format diagonal) ───
                    let halfDiag = CGFloat(result.formatDiagonalMM / 2.0) * pxPerMM
                    let diagAlpha = result.hasVignetting ? 0.35 : 0.2
                    var diagPath = Path()
                    let corners: [(CGFloat, CGFloat)] = [(-1,-1),(1,-1),(1,1),(-1,1)]
                    for (dx, dy) in corners {
                        let angle: CGFloat = atan2(dy * formatRect.height / 2,
                                                   dx * formatRect.width / 2)
                        let ex = center.x + CGFloat(Foundation.cos(Double(angle))) * halfDiag
                        let ey = center.y + CGFloat(Foundation.sin(Double(angle))) * halfDiag
                        diagPath.move(to: center)
                        diagPath.addLine(to: CGPoint(x: ex, y: ey))
                    }
                    ctx.stroke(diagPath,
                               with: .color(.white.opacity(diagAlpha)),
                               style: StrokeStyle(lineWidth: 0.5, dash: [3, 5]))
                }

                // ── Coverage badge ────────────────────────────────────────
                VStack(spacing: 0) {
                    Spacer()
                    HStack {
                        coverageBadge
                            .padding(.leading, cropRect.minX + 8)
                            .padding(.bottom, screen.height - cropRect.maxY + 8)
                        Spacer()
                    }
                }
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }

    // MARK: - Badge

    private var coverageBadge: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Image(systemName: result.hasVignetting ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(result.hasVignetting ? .red : .green)
                Text(String(format: "%.0f%% coverage", result.coveragePct))
                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white)
            }
            Text(String(format: "⌀ %.1fmm  ·  diag %.1fmm",
                        imageCircleMM, result.formatDiagonalMM))
                .font(.system(size: 9).monospacedDigit())
                .foregroundStyle(.white.opacity(0.6))
            if squeeze > 1.0 {
                let desq = (format.activeWidthMM / max(format.activeHeightMM, 0.0001)) * squeeze
                Text(String(format: "%.2g× anamorphic  ·  → %.2f:1", squeeze, desq))
                    .font(.system(size: 9, weight: .medium).monospacedDigit())
                    .foregroundStyle(Color(red: 1, green: 0.62, blue: 0.1).opacity(0.9))
            }
            if !lensLabel.isEmpty {
                Text(lensLabel)
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(.white.opacity(0.55))
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(.black.opacity(0.6))
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    // MARK: - Corner marks helper

    private func drawCorners(ctx: GraphicsContext, rect: CGRect, color: Color) {
        let len: CGFloat = 10
        let lw: CGFloat = 1.0
        let c = color.opacity(0.85)
        func corner(_ x: CGFloat, _ y: CGFloat, _ hd: CGFloat, _ vd: CGFloat) {
            var h = Path(); h.move(to: .init(x: x, y: y)); h.addLine(to: .init(x: x + hd * len, y: y))
            var v = Path(); v.move(to: .init(x: x, y: y)); v.addLine(to: .init(x: x, y: y + vd * len))
            ctx.stroke(h, with: .color(c), lineWidth: lw)
            ctx.stroke(v, with: .color(c), lineWidth: lw)
        }
        corner(rect.minX, rect.minY,  1,  1)
        corner(rect.maxX, rect.minY, -1,  1)
        corner(rect.minX, rect.maxY,  1, -1)
        corner(rect.maxX, rect.maxY, -1, -1)
    }
}

// MARK: - Vignette ring

/// Darkens the area inside the crop rect but outside the image circle.
private struct VignetteRing: View {
    let center: CGPoint
    let circleRadius: CGFloat
    let cropRect: CGRect

    var body: some View {
        Canvas { ctx, size in
            // Crop rect filled dark
            var outside = Path()
            outside.addRect(cropRect)
            outside.addEllipse(in: CGRect(
                x: center.x - circleRadius,
                y: center.y - circleRadius,
                width: circleRadius * 2,
                height: circleRadius * 2
            ))
            ctx.fill(outside, with: .color(.black.opacity(0.55)),
                     style: FillStyle(eoFill: true))
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}
