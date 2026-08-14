//
//  VectorscopeView.swift
//  DirectorsViewfinder
//
//  Pro-grade vectorscope: U/V chroma dot cloud, graticule rings, skin-tone I-line,
//  and six color target boxes (R / G / B / Cy / Mg / Yl) at 75% saturation.
//
//  Target box positions are gamut-aware: each color space has different primary
//  chromaticities, which map to different Cb/Cr coordinates.
//
//  Coordinate derivation:
//    For each gamut primary (e.g. Red = [1,0,0] at 75% → [0.75, 0, 0]):
//      Y  =  0.299R + 0.587G + 0.114B
//      Cb = -0.168736R - 0.331264G + 0.500B      (U, horizontal)
//      Cr =  0.500R    - 0.418688G - 0.081312B   (V, vertical)
//    The BT.601 matrix is used for the scope's own Y'CbCr encoding (the camera
//    output is BGRA from AVFoundation, so we're always working in that space).
//    What changes per gamut is where the *display primaries* fall in that space.
//
//  U (Cb) is the horizontal axis, V (Cr) the vertical. Both in [-0.5, 0.5].
//

import SwiftUI

struct VectorscopeView: View {
    let data: VectorscopeData
    var colorSpace: ScopeColorSpace = .rec709

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                Canvas { ctx, size in
                    // Use the largest square that fits, centred
                    let s = min(size.width, size.height) * 0.92
                    let center = CGPoint(x: size.width / 2, y: size.height / 2)
                    let radius = s / 2

                    drawGraticule(ctx: ctx, center: center, radius: radius)
                    drawSkinToneLine(ctx: ctx, center: center, radius: radius)
                    drawColorTargets(ctx: ctx, center: center, radius: radius)
                    drawDots(ctx: ctx, center: center, radius: radius)
                }

                VStack(alignment: .leading, spacing: 1) {
                    Text("VECTORSCOPE")
                        .font(ScopeStyle.titleFont())
                        .foregroundStyle(ScopeStyle.labelColor)
                    Text(colorSpace.displayName)
                        .font(ScopeStyle.subFont())
                        .foregroundStyle(ScopeStyle.subLabelColor)
                }
                .padding(8)
            }
        }
    }

    // MARK: - Target tables

    /// (U,V) target boxes for the six 75% color bars. Derived from the SAME
    /// BT.601 encoding the plotted dots use (VectorscopeCalculator.barTarget), so
    /// a bar signal lands exactly on its box. The scope re-encodes whatever RGB
    /// it's fed in BT.601, so the standard SMPTE bar positions are independent of
    /// the working gamut label — `colorSpace` only changes the sub-title text.
    private var colorTargets: [(label: String, u: CGFloat, v: CGFloat, color: Color)] {
        func t(_ r: Float, _ g: Float, _ b: Float) -> (CGFloat, CGFloat) {
            VectorscopeCalculator.barTarget(r: r, g: g, b: b)
        }
        let r  = t(1, 0, 0); let g  = t(0, 1, 0); let b  = t(0, 0, 1)
        let cy = t(0, 1, 1); let mg = t(1, 0, 1); let yl = t(1, 1, 0)
        return [
            ("R",  r.0,  r.1,  .red),
            ("G",  g.0,  g.1,  .green),
            ("B",  b.0,  b.1,  .blue),
            ("Cy", cy.0, cy.1, Color(red: 0, green: 1, blue: 1)),
            ("Mg", mg.0, mg.1, Color(red: 1, green: 0, blue: 1)),
            ("Yl", yl.0, yl.1, Color(red: 1, green: 1, blue: 0)),
        ]
    }

    // MARK: - Canvas helpers

    /// Map U/V [-0.5,0.5] → canvas point. U→x, V→y (inverted so +V is up).
    private func point(u: CGFloat, v: CGFloat, center: CGPoint, radius: CGFloat) -> CGPoint {
        CGPoint(x: center.x + u * radius * 2,
                y: center.y - v * radius * 2)
    }

    private func drawGraticule(ctx: GraphicsContext, center: CGPoint, radius: CGFloat) {
        let outerRect = CGRect(x: center.x - radius, y: center.y - radius,
                               width: radius * 2, height: radius * 2)
        ctx.stroke(Path(ellipseIn: outerRect),
                   with: .color(.white.opacity(0.18)), lineWidth: 0.5)

        for pct: CGFloat in [0.25, 0.5, 0.75] {
            let r = radius * pct
            let ringRect = CGRect(x: center.x - r, y: center.y - r, width: r*2, height: r*2)
            ctx.stroke(Path(ellipseIn: ringRect),
                       with: .color(.white.opacity(0.12)), lineWidth: 0.5)
        }

        var axes = Path()
        axes.move(to: CGPoint(x: center.x - radius, y: center.y))
        axes.addLine(to: CGPoint(x: center.x + radius, y: center.y))
        axes.move(to: CGPoint(x: center.x, y: center.y - radius))
        axes.addLine(to: CGPoint(x: center.x, y: center.y + radius))
        ctx.stroke(axes, with: .color(.white.opacity(0.14)), lineWidth: 0.5)
    }

    /// Skin-tone I-line (~123° from center). This is a camera/scene reference,
    /// not tied to the display gamut, so it stays fixed across color spaces.
    private func drawSkinToneLine(ctx: GraphicsContext, center: CGPoint, radius: CGFloat) {
        let angle: CGFloat = 123 * .pi / 180
        let endPt = point(u: cos(angle) * 0.5, v: sin(angle) * 0.5,
                          center: center, radius: radius)
        var line = Path()
        line.move(to: center)
        line.addLine(to: endPt)
        ctx.stroke(line,
                   with: .color(Color(hue: 0.08, saturation: 0.9, brightness: 0.85).opacity(0.7)),
                   lineWidth: 1.0)
    }

    private func drawColorTargets(ctx: GraphicsContext, center: CGPoint, radius: CGFloat) {
        let boxSize: CGFloat = 10
        let labelAttrs = AttributeContainer([
            .font: UIFont.monospacedSystemFont(ofSize: 7, weight: .medium),
            .foregroundColor: UIColor.white.withAlphaComponent(0.85)
        ])

        for t in colorTargets {
            let pt = point(u: t.u, v: t.v, center: center, radius: radius)
            let box = CGRect(x: pt.x - boxSize/2, y: pt.y - boxSize/2,
                             width: boxSize, height: boxSize)
            ctx.stroke(Path(box), with: .color(t.color.opacity(0.85)), lineWidth: 1.5)
            ctx.draw(Text(AttributedString(t.label, attributes: labelAttrs)),
                     at: CGPoint(x: pt.x, y: pt.y - boxSize))
        }
    }

    private func drawDots(ctx: GraphicsContext, center: CGPoint, radius: CGFloat) {
        guard !data.points.isEmpty else { return }

        // Accumulate the chroma cloud into a square density grid so brightness
        // tracks how many pixels share each (U,V) cell — the Resolve "phosphor"
        // build-up, where common skin/sky chroma blooms and rare colours stay
        // faint. We still tint each cell by its angular hue.
        let grid = 150                     // cells per axis across the scope
        let side = radius * 2
        let originX = center.x - radius
        let originY = center.y - radius
        let cell = side / CGFloat(grid)

        var counts = [Int](repeating: 0, count: grid * grid)
        var peak = 0

        for pt in data.points {
            let cp = point(u: CGFloat(pt.u), v: CGFloat(pt.v),
                           center: center, radius: radius)
            guard cp.x.isFinite, cp.y.isFinite else { continue }
            let gx = Int((cp.x - originX) / cell)
            let gy = Int((cp.y - originY) / cell)
            guard gx >= 0, gx < grid, gy >= 0, gy < grid else { continue }
            let i = gy * grid + gx
            counts[i] += 1
            if counts[i] > peak { peak = counts[i] }
        }
        guard peak > 0 else { return }

        // Two additive passes: a soft wide glow underneath, a crisp core on top.
        var glow = ctx
        glow.blendMode = .plusLighter
        glow.addFilter(.blur(radius: 3.5))
        var core = ctx
        core.blendMode = .plusLighter
        core.addFilter(.blur(radius: 1.0))   // soften cell edges → no grid look

        let invPeak = 1.0 / CGFloat(peak)
        for gy in 0..<grid {
            for gx in 0..<grid {
                let n = counts[gy * grid + gx]
                if n == 0 { continue }
                let d = CGFloat(n) * invPeak
                let alpha = ScopeStyle.intensity(forDensity: d)
                // Tint each cell with the ACTUAL colour at its (U,V) position —
                // recover RGB from Cb/Cr (at mid luma) — so a point in the red
                // lobe reads red, skin reads skin-toned, etc. (A raw atan2→hue
                // mapping is rotated relative to the scope's targets and painted
                // red-region dots green.)
                let u = (((CGFloat(gx) + 0.5) * cell + originX) - center.x) / (radius * 2)
                let v = (center.y - ((CGFloat(gy) + 0.5) * cell + originY)) / (radius * 2)
                let tint = Self.colorFor(cb: u, cr: v)
                let r = CGRect(x: originX + CGFloat(gx) * cell,
                               y: originY + CGFloat(gy) * cell,
                               width: cell + 0.5, height: cell + 0.5)
                glow.fill(Path(r), with: .color(tint.opacity(Double(alpha) * 0.35)))
                core.fill(Path(r), with: .color(tint.opacity(Double(alpha) * 0.7)))
            }
        }
    }

    /// Recovers a display colour from a Cb/Cr (U/V) coordinate at a fixed mid
    /// luma, then normalises to full saturation/brightness for a vivid tint that
    /// matches where the cell sits on the scope (BT.601 inverse).
    /// Testable RGB recovery (0…1 per channel) used by `colorFor`.
    static func tintRGB(cb: CGFloat, cr: CGFloat) -> (r: CGFloat, g: CGFloat, b: CGFloat) {
        let y: CGFloat = 0.5
        var r = y + 1.402   * cr
        var g = y - 0.344136 * cb - 0.714136 * cr
        var b = y + 1.772   * cb
        let lo = min(r, min(g, b))
        r -= lo; g -= lo; b -= lo
        let hi = max(r, max(g, b))
        if hi > 0.0001 { r /= hi; g /= hi; b /= hi } else { return (1, 1, 1) }
        return (r, g, b)
    }

    private static func colorFor(cb: CGFloat, cr: CGFloat) -> Color {
        let c = tintRGB(cb: cb, cr: cr)
        return Color(red: Double(c.r), green: Double(c.g), blue: Double(c.b))
    }
}
