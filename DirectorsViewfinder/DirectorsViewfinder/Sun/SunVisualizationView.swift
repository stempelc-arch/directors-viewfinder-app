//
//  SunVisualizationView.swift
//  DirectorsViewfinder
//
//  Selectable sun position visualizations for the still detail / review screen.
//  Styles: arc+compass (default), arc only, compass only, horizon strip.
//  The user's choice is persisted to UserDefaults.
//

import SwiftUI

// MARK: - Style Enum

enum SunVizStyle: String, CaseIterable, Identifiable {
    case arcAndCompass = "Arc + Compass"
    case arcOnly       = "Arc"
    case compassOnly   = "Compass"
    case horizonStrip  = "Horizon"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .arcAndCompass: return "sun.horizon"
        case .arcOnly:       return "chart.line.uptrend.xyaxis"
        case .compassOnly:   return "safari"
        case .horizonStrip:  return "rectangle.split.2x1"
        }
    }
}

// MARK: - Container

struct SunVisualizationView: View {
    let sun: SunData
    let captureDate: Date
    var cameraHeadingDeg: Double? = nil

    @AppStorage("sunVizStyle") private var styleRaw: String = SunVizStyle.arcAndCompass.rawValue

    private var style: SunVizStyle {
        SunVizStyle(rawValue: styleRaw) ?? .arcAndCompass
    }

    var body: some View {
        VStack(spacing: 12) {
            // Style picker
            HStack {
                Text("Sun Position").font(.headline)
                Spacer()
                Menu {
                    ForEach(SunVizStyle.allCases) { s in
                        Button {
                            styleRaw = s.rawValue
                        } label: {
                            Label(s.rawValue, systemImage: s.icon)
                        }
                    }
                } label: {
                    Label(style.rawValue, systemImage: style.icon)
                        .font(.caption)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.gray.opacity(0.15))
                        .clipShape(Capsule())
                }
            }

            // Visualization
            Group {
                switch style {
                case .arcAndCompass:
                    VStack(spacing: 16) {
                        SunArcView(sun: sun, captureDate: captureDate)
                            .frame(height: 160)
                        SunCompassView(sun: sun, cameraHeadingDeg: cameraHeadingDeg)
                            .frame(height: 160)
                    }
                case .arcOnly:
                    SunArcView(sun: sun, captureDate: captureDate)
                        .frame(height: 180)
                case .compassOnly:
                    SunCompassView(sun: sun, cameraHeadingDeg: cameraHeadingDeg)
                        .frame(height: 200)
                case .horizonStrip:
                    SunHorizonStripView(sun: sun)
                        .frame(height: 120)
                }
            }
            .animation(.easeInOut(duration: 0.25), value: styleRaw)

            // Metadata rows
            sunMetadataRows
        }
        .padding()
        .background(Color.gray.opacity(0.08))
        .cornerRadius(12)
    }

    private var sunMetadataRows: some View {
        VStack(alignment: .leading, spacing: 4) {
            metaRow("Phase",    sun.solarPhase.rawValue)
            metaRow("Azimuth",  String(format: "%.1f°", sun.azimuth) + " (\(compassPoint(sun.azimuth)))")
            metaRow("Altitude", String(format: "%.1f°", sun.altitude))
            metaRow("Shadow",   String(format: "%.1f°", sun.shadowAzimuth) + " (\(compassPoint(sun.shadowAzimuth)))")
            if let sl = sun.shadowLengthFactor {
                metaRow("Shadow length", String(format: "%.1f× height", sl))
            }
            if let rise = sun.sunriseTime {
                metaRow("Sunrise", timeString(rise))
            }
            if let set = sun.sunsetTime {
                metaRow("Sunset", timeString(set))
            }
            if let noon = sun.solarNoonTime {
                metaRow("Solar noon", timeString(noon))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func metaRow(_ k: String, _ v: String) -> some View {
        HStack {
            Text(k).foregroundStyle(.secondary)
            Spacer()
            Text(v)
        }
        .font(.subheadline)
    }

    private func compassPoint(_ az: Double) -> String {
        let dirs = ["N","NNE","NE","ENE","E","ESE","SE","SSE",
                    "S","SSW","SW","WSW","W","WNW","NW","NNW"]
        let index = Int((az + 11.25) / 22.5) % 16
        return dirs[index]
    }

    private func timeString(_ date: Date) -> String {
        let f = DateFormatter()
        f.timeStyle = .short
        f.dateStyle = .none
        return f.string(from: date)
    }
}

// MARK: - Arc View

/// Semicircular sun-path arc showing the sun's journey from sunrise to sunset
/// with a dot marker at the capture-time position.
struct SunArcView: View {
    let sun: SunData
    let captureDate: Date

    var body: some View {
        GeometryReader { geo in
            Canvas { ctx, size in
                drawArc(ctx: ctx, size: size)
            }
        }
    }

    private func drawArc(ctx: GraphicsContext, size: CGSize) {
        let cx   = size.width / 2
        let cy   = size.height - 20          // horizon sits near bottom
        let rMax = min(size.width, size.height) * 0.85

        // Horizon line
        var horizonPath = Path()
        horizonPath.move(to:    CGPoint(x: 10,          y: cy))
        horizonPath.addLine(to: CGPoint(x: size.width - 10, y: cy))
        ctx.stroke(horizonPath, with: .color(.gray.opacity(0.5)), lineWidth: 1)

        // Cardinal labels
        ctx.draw(Text("E").font(.system(size: 10)).foregroundStyle(.secondary),
                 at: CGPoint(x: 16, y: cy + 10))
        ctx.draw(Text("W").font(.system(size: 10)).foregroundStyle(.secondary),
                 at: CGPoint(x: size.width - 16, y: cy + 10))
        ctx.draw(Text("S").font(.system(size: 10)).foregroundStyle(.secondary),
                 at: CGPoint(x: cx, y: cy + 10))

        // Rise / set azimuth → screen X
        let riseAz  = sun.sunriseAzimuth ?? 90
        let setAz   = sun.sunsetAzimuth  ?? 270
        let riseX   = azimuthToX(riseAz,  width: size.width)
        let setX    = azimuthToX(setAz,   width: size.width)

        // Sun arc: a quadratic curve from riseX to setX, apex at solar noon
        let apexX   = azimuthToX(180, width: size.width)  // approx south at noon
        let maxAlt  = sun.altitude > 0 ? min(sun.altitude + 30, 80) : 50
        let apexY   = cy - rMax * CGFloat(maxAlt / 90)

        var arcPath = Path()
        arcPath.move(to: CGPoint(x: riseX, y: cy))
        arcPath.addQuadCurve(
            to:           CGPoint(x: setX,   y: cy),
            control:      CGPoint(x: apexX,  y: apexY)
        )
        ctx.stroke(arcPath, with: .color(.orange.opacity(0.7)), lineWidth: 2)

        // Sun dot on arc at capture-time position
        let t = progressAlongArc()
        let dotX = quadBezierX(t: t, p0: riseX, p1: apexX, p2: setX)
        let altFraction = CGFloat(max(0, sun.altitude) / 90)
        let dotY = cy - rMax * altFraction

        // Glow
        ctx.fill(
            Circle().path(in: CGRect(x: dotX - 10, y: dotY - 10, width: 20, height: 20)),
            with: .color(.yellow.opacity(0.25))
        )
        // Core dot
        ctx.fill(
            Circle().path(in: CGRect(x: dotX - 6, y: dotY - 6, width: 12, height: 12)),
            with: .color(.yellow)
        )

        // Altitude label next to dot
        ctx.draw(
            Text(String(format: "%.0f°", sun.altitude)).font(.system(size: 11)).foregroundStyle(.primary),
            at: CGPoint(x: dotX + 16, y: dotY)
        )

        // Phase label
        ctx.draw(
            Text(sun.phase).font(.system(size: 10, weight: .semibold)).foregroundStyle(.orange),
            at: CGPoint(x: cx, y: 12)
        )
    }

    /// Maps a compass azimuth to screen X, treating E=left, W=right.
    private func azimuthToX(_ az: Double, width: CGFloat) -> CGFloat {
        // Normalise so east(90°)→left edge, south(180°)→centre, west(270°)→right
        let norm = (az - 90).truncatingRemainder(dividingBy: 360)
        let frac = (norm < 0 ? norm + 360 : norm) / 180.0   // 0..1 for the E→W half
        return CGFloat(min(frac, 1)) * (width - 20) + 10
    }

    /// Fraction (0..1) of how far through the day this capture is, used to place
    /// the sun dot along the arc.
    private func progressAlongArc() -> Double {
        guard let rise = sun.sunriseTime, let set = sun.sunsetTime else {
            return 0.5
        }
        let total = set.timeIntervalSince(rise)
        guard total > 0 else { return 0.5 }
        let elapsed = captureDate.timeIntervalSince(rise)
        return max(0, min(1, elapsed / total))
    }

    private func quadBezierX(t: Double, p0: CGFloat, p1: CGFloat, p2: CGFloat) -> CGFloat {
        let ct = CGFloat(t)
        return (1 - ct) * (1 - ct) * p0 + 2 * (1 - ct) * ct * p1 + ct * ct * p2
    }
}

// MARK: - Compass View

/// Circular compass showing sun azimuth (yellow), shadow direction (dashed),
/// and optional camera heading (amber arrow).
struct SunCompassView: View {
    let sun: SunData
    /// True-north heading of the camera at capture time. Nil = not shown.
    var cameraHeadingDeg: Double? = nil

    var body: some View {
        GeometryReader { geo in
            Canvas { ctx, size in
                drawCompass(ctx: ctx, size: size)
            }
        }
    }

    private func drawCompass(ctx: GraphicsContext, size: CGSize) {
        let cx = size.width / 2
        let cy = size.height / 2
        let r  = min(cx, cy) - 16

        // Outer ring
        ctx.stroke(
            Circle().path(in: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2)),
            with: .color(.gray.opacity(0.4)),
            lineWidth: 1.5
        )

        // Tick marks and cardinals
        for deg in stride(from: 0, to: 360, by: 10) {
            let isMajor = deg % 90 == 0
            let inner   = isMajor ? r - 12 : r - 6
            let angle   = CGFloat(deg) * .pi / 180 - .pi / 2
            ctx.stroke(
                Path { p in
                    p.move(to:    CGPoint(x: cx + cos(angle) * inner, y: cy + sin(angle) * inner))
                    p.addLine(to: CGPoint(x: cx + cos(angle) * r,     y: cy + sin(angle) * r))
                },
                with: .color(isMajor ? .primary : .gray.opacity(0.4)),
                lineWidth: isMajor ? 1.5 : 0.5
            )
        }

        let cardinals = ["N": 0.0, "E": 90.0, "S": 180.0, "W": 270.0]
        for (label, deg) in cardinals {
            let angle = CGFloat(deg) * .pi / 180 - .pi / 2
            ctx.draw(
                Text(label).font(.system(size: 11, weight: .semibold)).foregroundStyle(.primary),
                at: CGPoint(x: cx + cos(angle) * (r - 22), y: cy + sin(angle) * (r - 22))
            )
        }

        // Shadow direction (dashed line)
        drawNeedle(ctx: ctx, cx: cx, cy: cy, r: r - 4,
                   azimuth: sun.shadowAzimuth, color: .gray.opacity(0.6), lineWidth: 2, dashed: true)

        // Sun direction arrow
        drawNeedle(ctx: ctx, cx: cx, cy: cy, r: r - 4,
                   azimuth: sun.azimuth, color: .yellow, lineWidth: 3, dashed: false)

        // Sun dot at tip
        let sunAngle = CGFloat(sun.azimuth) * .pi / 180 - .pi / 2
        let tipX = cx + cos(sunAngle) * (r - 4)
        let tipY = cy + sin(sunAngle) * (r - 4)
        ctx.fill(
            Circle().path(in: CGRect(x: tipX - 7, y: tipY - 7, width: 14, height: 14)),
            with: .color(.yellow)
        )

        // Camera heading needle (amber) — shorter, with viewfinder icon feel
        if let hdg = cameraHeadingDeg {
            let camAngle = CGFloat(hdg) * .pi / 180 - .pi / 2
            let needleR = r * 0.55
            let amber = Color(red: 1.0, green: 0.62, blue: 0.1)
            ctx.stroke(
                Path { p in
                    p.move(to: CGPoint(x: cx, y: cy))
                    p.addLine(to: CGPoint(x: cx + cos(camAngle) * needleR,
                                          y: cy + sin(camAngle) * needleR))
                },
                with: .color(amber),
                style: StrokeStyle(lineWidth: 2.5, lineCap: .round)
            )
            // Small arrowhead
            let tipCX = cx + cos(camAngle) * needleR
            let tipCY = cy + sin(camAngle) * needleR
            ctx.fill(
                Circle().path(in: CGRect(x: tipCX - 4, y: tipCY - 4, width: 8, height: 8)),
                with: .color(amber)
            )
        }

        // Centre: altitude + phase icon label
        ctx.draw(
            Text(String(format: "%.0f°", sun.altitude))
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(.primary),
            at: CGPoint(x: cx, y: cy - 8)
        )
        ctx.draw(
            Text("altitude").font(.system(size: 9)).foregroundStyle(.secondary),
            at: CGPoint(x: cx, y: cy + 8)
        )

        // Legend: sun icon and shadow icon
        ctx.draw(
            Text("— shadow").font(.system(size: 9)).foregroundStyle(.secondary),
            at: CGPoint(x: cx, y: size.height - 6)
        )
    }

    private func drawNeedle(ctx: GraphicsContext, cx: CGFloat, cy: CGFloat,
                             r: CGFloat, azimuth: Double, color: Color,
                             lineWidth: CGFloat, dashed: Bool)
    {
        let angle = CGFloat(azimuth) * .pi / 180 - .pi / 2
        var path = Path()
        path.move(to:    CGPoint(x: cx, y: cy))
        path.addLine(to: CGPoint(x: cx + cos(angle) * r, y: cy + sin(angle) * r))
        var style = StrokeStyle(lineWidth: lineWidth)
        if dashed { style.dash = [6, 4] }
        ctx.stroke(path, with: .color(color), style: style)
    }
}

// MARK: - Horizon Strip View

/// 360° panoramic horizon strip with sun plotted at its azimuth and altitude.
struct SunHorizonStripView: View {
    let sun: SunData

    var body: some View {
        GeometryReader { geo in
            Canvas { ctx, size in
                drawStrip(ctx: ctx, size: size)
            }
        }
    }

    private func drawStrip(ctx: GraphicsContext, size: CGSize) {
        let horizon = size.height * 0.65
        let maxH    = horizon - 8   // maximum height a sun dot can reach

        // Background gradient (sky)
        ctx.fill(
            Rectangle().path(in: CGRect(origin: .zero, size: size)),
            with: .color(Color(white: 0.1))
        )

        // Horizon line
        var h = Path()
        h.move(to:    CGPoint(x: 0,          y: horizon))
        h.addLine(to: CGPoint(x: size.width, y: horizon))
        ctx.stroke(h, with: .color(.gray.opacity(0.5)), lineWidth: 1)

        // Cardinal labels at top
        for (label, deg) in [("N", 0.0), ("E", 90.0), ("S", 180.0), ("W", 270.0), ("N", 360.0)] {
            let x = CGFloat(deg / 360) * size.width
            ctx.draw(
                Text(label).font(.system(size: 9)).foregroundStyle(.gray),
                at: CGPoint(x: x, y: size.height - 6)
            )
            // Tick
            var t = Path()
            t.move(to:    CGPoint(x: x, y: horizon - 6))
            t.addLine(to: CGPoint(x: x, y: horizon + 4))
            ctx.stroke(t, with: .color(.gray.opacity(0.4)), lineWidth: 1)
        }

        // Sunrise / sunset markers
        if let rAz = sun.sunriseAzimuth {
            let rx = CGFloat(rAz / 360) * size.width
            ctx.draw(Text("↑").font(.system(size: 10)).foregroundStyle(.orange.opacity(0.7)),
                     at: CGPoint(x: rx, y: horizon - 14))
        }
        if let sAz = sun.sunsetAzimuth {
            let sx = CGFloat(sAz / 360) * size.width
            ctx.draw(Text("↓").font(.system(size: 10)).foregroundStyle(.orange.opacity(0.7)),
                     at: CGPoint(x: sx, y: horizon - 14))
        }

        // Sun dot
        let sunX  = CGFloat(sun.azimuth / 360) * size.width
        let altFr = CGFloat(max(0, min(90, sun.altitude)) / 90)
        let sunY  = sun.altitude >= 0 ? horizon - altFr * maxH : horizon + 8

        // Glow
        ctx.fill(
            Circle().path(in: CGRect(x: sunX - 11, y: sunY - 11, width: 22, height: 22)),
            with: .color(.yellow.opacity(0.25))
        )
        ctx.fill(
            Circle().path(in: CGRect(x: sunX - 7, y: sunY - 7, width: 14, height: 14)),
            with: .color(sun.altitude >= 0 ? .yellow : .gray)
        )

        // Altitude label
        ctx.draw(
            Text(String(format: "%.0f°", sun.altitude)).font(.system(size: 9)).foregroundStyle(.white),
            at: CGPoint(x: sunX, y: sunY - 16)
        )
    }
}
