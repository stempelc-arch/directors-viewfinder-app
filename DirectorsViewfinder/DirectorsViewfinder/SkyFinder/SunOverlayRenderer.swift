//
//  SunOverlayRenderer.swift
//  DirectorsViewfinder
//
//  Renders the active SkyFinder body (sun flare OR moon phase) to a TRANSPARENT
//  image at capture time, placed at the EXACT on-screen position the viewfinder
//  showed (via SunTrackerMotionProvider.screenPoint). The report/gallery then
//  just composite this PNG over the shot — no projection or recompute — so it
//  matches the viewfinder pixel-for-pixel. Uses the same bundled `SunFlare` /
//  `MoonPhase{0…8}` art as the live `SunTrackerOverlay`. Returns nil when the
//  body is off-screen / below the horizon.
//

import UIKit

enum SunOverlayRenderer {

    /// Renders the active body's overlay sized to `size`. nil when the body isn't
    /// on screen. The result is body-agnostic (a transparent PNG), so it flows
    /// through the same `Capture.sunOverlayFilename` path for sun and moon alike.
    static func render(body: SkyBody, sun: SunData?, moon: MoonData?,
                       motion: SunTrackerMotionProvider, size: CGSize) -> UIImage? {
        guard size.width > 1, size.height > 1 else { return nil }
        let fmt = UIGraphicsImageRendererFormat()
        fmt.opaque = false
        fmt.scale = 1
        let rect = CGRect(origin: .zero, size: size)

        switch body {
        case .sun:
            guard let sun, sun.altitude > -0.5,
                  let pt = motion.screenPoint(azimuth: sun.azimuth, altitude: sun.altitude, size: size)
            else { return nil }
            return UIGraphicsImageRenderer(size: size, format: fmt).image { ctx in
                drawSun(at: pt, in: rect, sun: sun, context: ctx.cgContext)
            }

        case .moon:
            guard let moon, moon.isAboveHorizon,
                  let pt = motion.screenPoint(azimuth: moon.azimuth, altitude: moon.altitude, size: size)
            else { return nil }
            return UIGraphicsImageRenderer(size: size, format: fmt).image { ctx in
                drawMoon(at: pt, in: rect, moon: moon, context: ctx.cgContext)
            }
        }
    }

    /// A value snapshot of a capture's framing, gathered on the main actor so the
    /// overlay can be re-rendered OFF the main thread (gallery thumbnails read the
    /// model on-main, then hand this to a background task). nil when the finder
    /// wasn't used (no baked PNG) or there's no stored heading to project against.
    struct Snapshot: Sendable {
        let body: String
        let sun: SunData?
        let moon: MoonData?
        let heading: Double
        let pitch: Double

        init?(_ capture: Capture) {
            guard capture.sunOverlayFilename != nil,
                  let heading = capture.capturedSunHeadingDeg ?? capture.headingDeg
            else { return nil }
            self.body = capture.skyBody
            self.sun = capture.sunData
            self.moon = capture.moonData
            self.heading = heading
            self.pitch = capture.cameraPitch ?? 0
        }

        init?(_ capture: CompanionCaptureSnapshot) {
            guard (capture.sunOverlayFilename != nil || capture.sunFinderTimestamp != nil),
                  let heading = capture.capturedSunHeadingDeg ?? capture.headingDeg
            else { return nil }
            self.body = capture.skyBody
            self.sun = capture.sunData
            self.moon = capture.moonData
            self.heading = heading
            self.pitch = capture.cameraPitch ?? 0
        }
    }

    /// Re-renders a stored capture's on-photo overlay from its framing data using
    /// the CURRENT art, so older captures (whose baked PNG holds the old graphic)
    /// show the up-to-date sun flare / moon phase. Returns nil when the capture
    /// lacks framing data or the body is off-frame — the caller then falls back to
    /// the baked `sunOverlayFilename` PNG.
    ///
    /// - Parameter size: the base image size to render into (pre-crop, i.e. the
    ///   full stored frame), matching how the baked PNG was rendered. The caller
    ///   crops the result to the report/gallery aspect afterwards, like the PNG.
    static func render(for capture: Capture, size: CGSize) -> UIImage? {
        guard let snap = Snapshot(capture) else { return nil }
        return render(snapshot: snap, size: size)
    }

    /// Off-main-safe render from a value `Snapshot`. Uses the SunTracker's device
    /// FOV constants — the same ones the live overlay/baked PNG used — so the
    /// re-render lands where the PNG did.
    static func render(snapshot s: Snapshot, size: CGSize) -> UIImage? {
        guard size.width > 1, size.height > 1 else { return nil }
        let proj = SunProjection(headingDeg: s.heading, elevationDeg: s.pitch,
                                 hFOVDeg: SunTrackerMotionProvider.defaultHFOVDeg,
                                 vFOVDeg: SunTrackerMotionProvider.defaultVFOVDeg)
        let fmt = UIGraphicsImageRendererFormat()
        fmt.opaque = false
        fmt.scale = 1
        let rect = CGRect(origin: .zero, size: size)

        if s.body == "moon" {
            guard let moon = s.moon, moon.isAboveHorizon,
                  let n = proj.normalizedPoint(azimuth: moon.azimuth, altitude: moon.altitude)
            else { return nil }
            let pt = CGPoint(x: n.x * size.width, y: n.y * size.height)
            return UIGraphicsImageRenderer(size: size, format: fmt).image { ctx in
                drawMoon(at: pt, in: rect, moon: moon, context: ctx.cgContext)
            }
        } else {
            guard let sun = s.sun, sun.altitude > -0.5,
                  let n = proj.normalizedPoint(azimuth: sun.azimuth, altitude: sun.altitude)
            else { return nil }
            let pt = CGPoint(x: n.x * size.width, y: n.y * size.height)
            return UIGraphicsImageRenderer(size: size, format: fmt).image { ctx in
                drawSun(at: pt, in: rect, sun: sun, context: ctx.cgContext)
            }
        }
    }

    // MARK: - Sun (photographic flare)

    private static func drawSun(at pt: CGPoint, in rect: CGRect,
                                sun: SunData, context: CGContext) {
        guard let flare = UIImage(named: "SunFlare") else { return }
        // Size the flare so its bright core ≈ the live overlay's (the feathered
        // rays extend past `flareW`). Proportional to the frame, like the live view.
        let base = min(rect.width, rect.height)
        let flareW = base * 0.36
        let aspect = flare.size.width > 0 ? flare.size.height / flare.size.width : 0.66
        let flareH = flareW * aspect
        let r = CGRect(x: pt.x - flareW / 2, y: pt.y - flareH / 2, width: flareW, height: flareH)

        // Altitude tint (warm near horizon → near-white high), applied only within
        // the flare's own alpha via .sourceAtop so transparency is preserved.
        let t = max(0, min(1, sun.altitude / 60.0))
        let tint = UIColor(red: 1.0, green: CGFloat(0.78 + 0.20 * t),
                           blue: CGFloat(0.45 + 0.50 * t), alpha: 0.35)
        flare.draw(in: r)
        context.saveGState()
        context.setBlendMode(.sourceAtop)
        tint.setFill()
        context.fill(r)
        context.restoreGState()
    }

    // MARK: - Moon (photographic phase sprite)

    private static func drawMoon(at pt: CGPoint, in rect: CGRect,
                                 moon: MoonData, context: CGContext) {
        guard let sprite = UIImage(named: moon.phaseSpriteName) else { return }
        // Disc diameter proportional to the frame, matching the live overlay.
        let r = max(10, min(rect.width, rect.height) * 0.045)
        sprite.draw(in: CGRect(x: pt.x - r, y: pt.y - r, width: r * 2, height: r * 2))
    }
}
