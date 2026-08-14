//
//  SunTrackerOverlay.swift
//  DirectorsViewfinder
//
//  Draws a photorealistic sun / geometrically-accurate moon + day-arc directly
//  over the live camera feed in the directors viewfinder.
//
//  Components
//  ──────────
//  SunTrackerMotionProvider   Fuses CLHeading + CMMotion → heading/pitch/roll.
//                             Auto-calibrates using CLHeading true north vs CMMotion yaw.
//                             Persists calibration offset to UserDefaults.
//  SunTrackerOverlay          Passthrough Canvas layer (never intercepts touch).
//  SunTrackerHUD              Compact bottom strip: body toggle, az/alt, timeline.
//  SunTrackerCalibrationView  Manual fine-tune dial + auto-calibration status.
//

import SwiftUI
import CoreMotion
import CoreLocation
import Combine

// MARK: - Motion provider

/// Fuses CMDeviceMotion + CLLocationManager to get a stable, drift-free
/// heading + elevation for the camera's optical axis.
///
/// Key design decisions
/// ─────────────────────
/// • CMDeviceMotion (.xTrueNorthZVertical) provides the primary attitude.
/// • Elevation uses atan2 across the full 3D gravity vector, correctly
///   handling all phone orientations (portrait, landscape, rolled).
/// • Auto-calibration: on the first good CLHeading fix, we cross-check
///   CLHeading.trueHeading against CMMotion yaw and store the delta as
///   calibrationOffset. This corrects for local hard-iron interference
///   without the user needing to point at the sun.
/// • The offset is persisted in UserDefaults and reapplied on next launch.
/// • A fine-tune slider (±15°) handles any residual error.
///
final class SunTrackerMotionProvider: NSObject, ObservableObject, CLLocationManagerDelegate {

    /// Screen-roll (degrees) from the device-frame gravity vector's X/Y components.
    /// ±90° at level-landscape, 180°/−180° in portrait. Heading-independent, so it
    /// reflects only the device's roll about its viewing axis. Pure + testable.
    static func screenRollDegrees(gravityX gx: Double, gravityY gy: Double) -> Double {
        atan2(gx, gy) * 180 / .pi
    }


    // Published so Canvas redraws on every update
    @Published var headingDeg: Double = 0    // true-north yaw of device (0–360)
    @Published var elevationDeg: Double = 0  // camera elevation: +90 = straight up, 0 = horizon
    @Published var rollDeg: Double = 0       // device roll (atan2(up.y, up.x); 0 at level-landscape)
    /// Screen-roll derived from gravity (`atan2(g.x, g.y)`): ±90° at level-landscape,
    /// 180° in portrait. Independent of compass heading, so it isolates the device's
    /// roll (the dutch-angle conversion measures its deviation from ±90°). `rollDeg`
    /// is matrix-derived and tracks heading, so it must NOT be used for dutch.
    @Published var screenRollDeg: Double = 0

    // Calibration offset (persisted)
    @Published var calibrationOffset: Double = UserDefaults.standard.double(forKey: "sunTracker.calibrationOffset") {
        didSet { UserDefaults.standard.set(calibrationOffset, forKey: "sunTracker.calibrationOffset") }
    }

    // Status for UI
    @Published var autoCalibrated: Bool = false
    @Published var headingAccuracy: Double = 999  // degrees; < 15° is "good"
    @Published var gpsConnected: Bool = false      // true once we receive any valid CLHeading

    enum CalibrationStatus {
        case waiting           // no CLHeading yet
        case gpsActive         // receiving heading, not yet good enough to calibrate
        case calibrated        // auto-calibration applied
    }
    @Published var calibrationStatus: CalibrationStatus = .waiting

    // Heading the camera is actually aimed at (after offset)
    var effectiveHeading: Double {
        var h = headingDeg + calibrationOffset
        while h <   0 { h += 360 }
        while h >= 360 { h -= 360 }
        return h
    }

    // FOV (landscape). The overlay positions the body against the device's
    // optical FOV (these defaults), independent of the cinema crop — so a
    // re-render of a stored capture must use the SAME constants to land where the
    // baked overlay PNG did.
    static let defaultHFOVDeg = 63.0
    static let defaultVFOVDeg = 49.0
    var hFOVDeg: Double = SunTrackerMotionProvider.defaultHFOVDeg
    var vFOVDeg: Double = SunTrackerMotionProvider.defaultVFOVDeg

    private let motion = CMMotionManager()
    private let locationManager = CLLocationManager()

    // We only auto-calibrate once per session (or when user resets)
    private var hasAutoCalibrated = false
    // Latest CLHeading true heading for cross-check
    private var latestTrueHeading: Double? = nil
    // Latest CMMotion yaw for the cross-check sample
    private var latestCMYaw: Double = 0

    override init() {
        super.init()
        locationManager.delegate = self
        locationManager.headingFilter = 1.0   // update every 1°
        locationManager.headingOrientation = .landscapeRight  // match camera orientation
    }

    func start() {
        // Start heading updates
        if CLLocationManager.headingAvailable() {
            locationManager.startUpdatingHeading()
        }

        guard motion.isDeviceMotionAvailable else { return }
        motion.deviceMotionUpdateInterval = 1.0 / 30.0
        motion.startDeviceMotionUpdates(using: .xTrueNorthZVertical, to: .main) { [weak self] data, _ in
            guard let self, let data else { return }

            // ── Heading from yaw ─────────────────────────────────────────
            // xTrueNorthZVertical: yaw=0 when X-axis points true north.
            // CMMotion yaw increases CCW → flip sign for compass (CW positive).
            let yawRad = data.attitude.yaw
            var heading = -yawRad * 180 / .pi
            while heading <   0 { heading += 360 }
            while heading >= 360 { heading -= 360 }
            self.headingDeg = heading
            self.latestCMYaw = heading

            // ── Elevation from rotation matrix ───────────────────────────
            //
            // In the .xTrueNorthZVertical reference frame the rotation matrix R
            // transforms from device space to world space (X=north, Y=east, Z=up).
            //
            // The camera points along the device's -Z axis in device space.
            // To find where that vector points in world space we take column 2 of R
            // (i.e. the third column), which is R applied to (0,0,-1):
            //   world_camera = (-R.m13, -R.m23, -R.m33)
            //
            // Elevation = asin(world_camera.z) = asin(-R.m33)
            //   R.m33 = dot(device-Z, world-Z) = cos(angle from vertical)
            //   asin(-R.m33): camera pointing up → R.m33 negative → positive elev ✓
            //   Camera at horizon → R.m33 ≈ 0 → elev ≈ 0° ✓
            //
            let R = data.attitude.rotationMatrix
            let elev = asin(max(-1, min(1, -R.m33))) * 180 / .pi
            self.elevationDeg = elev

            // ── Roll: from the GRAVITY vector, not the rotation matrix ────
            // The rotation-matrix rows are expressed in the true-north world frame,
            // so atan2 over them tracks the device's COMPASS HEADING, not its roll —
            // panning changed the value while physically rolling the phone did not.
            // gravity is in device coordinates and is independent of heading, so it
            // isolates the screen roll. atan2(g.x, g.y): ±90° at level-landscape,
            // 180° in portrait — exactly the screen-roll the dutch math expects
            // (deviation from ±90° = horizon tilt). Robust to pitch near landscape
            // because g.x stays dominant.
            let g = data.gravity
            self.rollDeg = atan2(R.m32, R.m31) * 180 / .pi   // legacy; unused for dutch
            self.screenRollDeg = Self.screenRollDegrees(gravityX: g.x, gravityY: g.y)

            // ── Auto-calibrate once we have a good CLHeading fix ─────────
            self.attemptAutoCalibration()
        }
    }

    func stop() {
        motion.stopDeviceMotionUpdates()
        locationManager.stopUpdatingHeading()
    }

    // MARK: - CLLocationManagerDelegate

    func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
        guard newHeading.headingAccuracy >= 0 else { return }   // negative = invalid
        headingAccuracy = newHeading.headingAccuracy
        latestTrueHeading = newHeading.trueHeading
        gpsConnected = true
        if calibrationStatus == .waiting {
            calibrationStatus = .gpsActive
        }
        // Attempt calibration whenever we get a good heading
        attemptAutoCalibration()
    }

    // MARK: - Auto-calibration

    /// Cross-checks CLHeading.trueHeading against CMMotion yaw.
    /// Only fires once per session (until the user resets).
    /// Requires heading accuracy < 15° so we don't calibrate from a bad fix.
    private func attemptAutoCalibration() {
        guard !hasAutoCalibrated,
              headingAccuracy < 15.0,
              let clTrue = latestTrueHeading else { return }

        // The difference between CLHeading true north and CMMotion true north
        // is caused by local magnetic interference (hard iron) that CLHeading
        // has compensated for via Apple's magnetometer calibration, but
        // CMMotion xTrueNorthZVertical may not fully match.
        var delta = clTrue - latestCMYaw
        while delta >  180 { delta -= 360 }
        while delta < -180 { delta += 360 }

        // Only apply if the difference is meaningful but not absurd
        // (> 1° to avoid micro-corrections, < 45° since bigger suggests bad data)
        guard abs(delta) > 1.0 && abs(delta) < 45.0 else {
            // If delta is tiny (<1°) the sensors already agree — mark as calibrated with 0 offset
            if abs(delta) <= 1.0 {
                hasAutoCalibrated = true
                DispatchQueue.main.async {
                    self.autoCalibrated = true
                    self.calibrationStatus = .calibrated
                }
            }
            return
        }

        calibrationOffset = delta
        hasAutoCalibrated = true
        DispatchQueue.main.async {
            self.autoCalibrated = true
            self.calibrationStatus = .calibrated
        }
    }

    /// Manually retrigger auto-calibration (called from UI reset button).
    func resetCalibration() {
        calibrationOffset = 0
        hasAutoCalibrated = false
        autoCalibrated = false
        calibrationStatus = gpsConnected ? .gpsActive : .waiting
    }

    /// Manual override: snaps calibrationOffset so `knownAzimuth` maps to screen centre.
    func manualCalibrate(knownAzimuth: Double) {
        var offset = knownAzimuth - headingDeg
        while offset >  180 { offset -= 360 }
        while offset < -180 { offset += 360 }
        calibrationOffset = max(-45, min(45, offset))
        hasAutoCalibrated = true
        autoCalibrated = true
    }

    // MARK: - Sky → screen projection

    func screenPoint(azimuth: Double, altitude: Double, size: CGSize) -> CGPoint? {
        var dAz = azimuth - effectiveHeading
        while dAz >  180 { dAz -= 360 }
        while dAz < -180 { dAz += 360 }

        let dAlt = altitude - elevationDeg

        guard abs(dAz) < hFOVDeg * 0.75 && abs(dAlt) < vFOVDeg * 0.75 else { return nil }

        let nx = 0.5 + dAz  / hFOVDeg
        let ny = 0.5 - dAlt / vFOVDeg

        let margin = 0.15
        guard nx > -margin && nx < 1 + margin &&
              ny > -margin && ny < 1 + margin else { return nil }

        return CGPoint(x: nx * size.width, y: ny * size.height)
    }

    // MARK: - Horizon Y on screen

    /// Y coordinate of the horizon line for a given screen height.
    /// Uses the atan2-derived elevationDeg so it stays locked to the real horizon.
    func horizonY(size: CGSize) -> CGFloat {
        // Horizon = 0° altitude.
        // dAlt from camera centre = 0 - elevationDeg = -elevationDeg
        // ny = 0.5 - dAlt/vFOV = 0.5 - (-elevationDeg)/vFOV = 0.5 + elevationDeg/vFOV
        // Camera tilted up (elevationDeg > 0) → horizon below centre → larger ny ✓
        let ny = 0.5 + elevationDeg / vFOVDeg
        return CGFloat(ny) * size.height
    }
}

// MARK: - Sun Tracker Overlay (Canvas)

struct SunTrackerOverlay: View {
    @ObservedObject var skyManager: SkyFinderManager
    @ObservedObject var motion: SunTrackerMotionProvider

    var body: some View {
        TimelineView(.animation(minimumInterval: 1/30)) { tl in
            GeometryReader { _ in
                // The sun/moon discs are bundled photographic PNGs resolved
                // directly from the asset catalog via `ctx.resolve(Image(...))`,
                // so no Canvas `symbols:` closure is needed.
                Canvas { (ctx: inout GraphicsContext, size: CGSize) in
                    let t = tl.date
                    drawHorizonAndCompass(ctx: &ctx, size: size)
                    drawArc(ctx: &ctx, size: size)
                    if skyManager.body == .sun {
                        drawSun(ctx: &ctx, size: size, time: t)
                    } else {
                        drawMoon(ctx: &ctx, size: size)
                    }
                    drawBelowHorizonArrow(ctx: &ctx, size: size)
                }
                .ignoresSafeArea()
            }
        }
        .allowsHitTesting(false)
    }

    // MARK: - Sun (photographic flare PNG)

    private func drawSun(ctx: inout GraphicsContext, size: CGSize, time: Date) {
        let az  = skyManager.currentAzimuth
        let alt = skyManager.currentAltitude
        guard skyManager.isAboveHorizon,
              let pt = motion.screenPoint(azimuth: az, altitude: alt, size: size) else { return }

        // Altitude-based tint: near horizon = warm orange, high = cooler near-white.
        // Applied as a colorMultiply over the (already warm) flare, so it shifts
        // hue with elevation without washing the bright core out.
        let t = max(0, min(1, alt / 60.0))
        let tintColor = Color(red: 1.0, green: 0.78 + 0.20 * t, blue: 0.45 + 0.50 * t)
        let labelColor = Color(red: 1.0, green: 0.72 + 0.18 * t, blue: 0.20 + 0.30 * t)

        // The bundled SunFlare PNG is a transparent-background anamorphic flare.
        // Size it by its bright core; the feathered rays extend past `flareW`.
        // Use the asset's intrinsic aspect so it never stretches.
        let flare = ctx.resolve(Image("SunFlare"))
        let flareW: CGFloat = 300
        let aspect = flare.size.width > 0 ? flare.size.height / flare.size.width : 0.66
        let flareH = flareW * aspect
        let flareRect = CGRect(x: pt.x - flareW / 2, y: pt.y - flareH / 2,
                               width: flareW, height: flareH)
        var tinted = ctx
        tinted.addFilter(.colorMultiply(tintColor))
        tinted.draw(flare, in: flareRect)

        let phaseText = skyManager.sunData?.solarPhase.rawValue ?? ""
        drawLabel(ctx: &ctx, pt: CGPoint(x: pt.x, y: pt.y + flareH / 2 + 6),
                  text: phaseText.isEmpty ? "Sun" : phaseText,
                  color: labelColor, size: 11)
    }

    // MARK: - Moon

    private func drawMoon(ctx: inout GraphicsContext, size: CGSize) {
        let az  = skyManager.currentAzimuth
        let alt = skyManager.currentAltitude
        guard skyManager.isAboveHorizon,
              let pt = motion.screenPoint(azimuth: az, altitude: alt, size: size) else { return }

        let R: CGFloat = 36
        let moonColor = Color(red: 0.93, green: 0.93, blue: 0.82)

        // Photographic phase sprite (disc-centred in its square canvas, so the
        // computed sky point lands on the moon's centre regardless of phase).
        // The sprite already carries the correct lit side for waxing/waning.
        let spriteName = skyManager.moonData?.phaseSpriteName ?? "MoonPhase4"
        let discRect = CGRect(x: pt.x - R, y: pt.y - R, width: R*2, height: R*2)
        ctx.draw(Image(spriteName), in: discRect)

        let label = skyManager.moonData?.phaseLabel ?? "Moon"
        drawLabel(ctx: &ctx, pt: CGPoint(x: pt.x, y: pt.y + R + 10),
                  text: label, color: moonColor, size: 11)
    }

    // MARK: - Arc path

    private func drawArc(ctx: inout GraphicsContext, size: CGSize) {
        let calendar = Calendar.current
        let baseDate = skyManager.targetDate
        let isSun = skyManager.body == .sun
        let arcColor = isSun
            ? Color(red: 1, green: 0.82, blue: 0.15).opacity(0.6)
            : Color(red: 0.7, green: 0.82, blue: 1.0).opacity(0.55)

        var pts: [(pt: CGPoint, alt: Double, t: Date)] = []
        for step in 0..<72 {
            let t = calendar.date(byAdding: .minute, value: step*20 - 12*60, to: baseDate) ?? baseDate
            let pos: (azimuth: Double, altitude: Double)
            switch skyManager.body {
            case .sun:  pos = SolarCalculator.sunPosition(latitude: skyManager.latitude,
                                                          longitude: skyManager.longitude, date: t)
            case .moon: pos = MoonCalculator.moonPosition(lat: skyManager.latitude,
                                                          lon: skyManager.longitude, date: t)
            }
            if pos.altitude > 0,
               let pt = motion.screenPoint(azimuth: pos.azimuth, altitude: pos.altitude, size: size) {
                pts.append((pt: pt, alt: pos.altitude, t: t))
            }
        }
        guard pts.count > 1 else { return }

        var path = Path()
        path.move(to: pts[0].pt)
        for i in 1..<pts.count {
            let dx = pts[i].pt.x - pts[i-1].pt.x
            let dy = pts[i].pt.y - pts[i-1].pt.y
            if sqrt(dx*dx + dy*dy) > size.width * 0.3 {
                path.move(to: pts[i].pt)
            } else {
                path.addLine(to: pts[i].pt)
            }
        }
        ctx.stroke(path, with: .color(arcColor),
                   style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [6, 5]))

        drawHourMarkers(ctx: &ctx, size: size, baseDate: baseDate, isSun: isSun)
        if isSun { drawGoldenHourMarkers(ctx: &ctx, size: size, baseDate: baseDate) }
    }

    private func drawHourMarkers(ctx: inout GraphicsContext, size: CGSize, baseDate: Date, isSun: Bool) {
        let calendar = Calendar.current
        let startOfDay = calendar.startOfDay(for: baseDate)
        for hour in 0..<24 {
            guard let t = calendar.date(byAdding: .hour, value: hour, to: startOfDay) else { continue }
            let pos: (azimuth: Double, altitude: Double)
            switch skyManager.body {
            case .sun:  pos = SolarCalculator.sunPosition(latitude: skyManager.latitude,
                                                          longitude: skyManager.longitude, date: t)
            case .moon: pos = MoonCalculator.moonPosition(lat: skyManager.latitude,
                                                          lon: skyManager.longitude, date: t)
            }
            guard pos.altitude > 0.5,
                  let pt = motion.screenPoint(azimuth: pos.azimuth, altitude: pos.altitude, size: size) else { continue }

            let r: CGFloat = hour % 6 == 0 ? 4 : 2.5
            let color: Color = isSun ? Color(red: 1, green: 0.82, blue: 0.15) : Color(red: 0.8, green: 0.88, blue: 1.0)
            ctx.fill(Path(ellipseIn: CGRect(x: pt.x-r, y: pt.y-r, width: r*2, height: r*2)),
                     with: .color(color.opacity(hour % 6 == 0 ? 0.9 : 0.5)))
            if hour % 6 == 0 {
                let fmt = DateFormatter()
                fmt.dateFormat = "ha"
                drawLabel(ctx: &ctx, pt: CGPoint(x: pt.x, y: pt.y - 14),
                          text: fmt.string(from: t).lowercased(),
                          color: color.opacity(0.85), size: 9)
            }
        }
    }

    private func drawGoldenHourMarkers(ctx: inout GraphicsContext, size: CGSize, baseDate: Date) {
        let calendar = Calendar.current
        for step in 0..<144 {
            let t = calendar.date(byAdding: .minute, value: step*10 - 12*60, to: baseDate) ?? baseDate
            let pos = SolarCalculator.sunPosition(latitude: skyManager.latitude,
                                                  longitude: skyManager.longitude, date: t)
            guard let pt = motion.screenPoint(azimuth: pos.azimuth, altitude: pos.altitude, size: size) else { continue }
            if pos.altitude >= 0 && pos.altitude <= 6 {
                ctx.fill(Path(ellipseIn: CGRect(x: pt.x-3, y: pt.y-3, width: 6, height: 6)),
                         with: .color(Color.dvAmber.opacity(0.9)))
            } else if pos.altitude > -6 && pos.altitude < 0 {
                ctx.fill(Path(ellipseIn: CGRect(x: pt.x-2.5, y: pt.y-2.5, width: 5, height: 5)),
                         with: .color(Color(red: 0.4, green: 0.6, blue: 1.0).opacity(0.9)))
            }
        }
    }

    // MARK: - Horizon + compass

    private func drawHorizonAndCompass(ctx: inout GraphicsContext, size: CGSize) {
        let hY = motion.horizonY(size: size)
        let hYClamped = max(0, min(size.height, hY))

        if hY > -20 && hY < size.height + 20 {
            var hLine = Path()
            hLine.move(to:    CGPoint(x: 0,          y: hYClamped))
            hLine.addLine(to: CGPoint(x: size.width, y: hYClamped))
            ctx.stroke(hLine, with: .color(.white.opacity(0.30)),
                       style: StrokeStyle(lineWidth: 1.0, dash: [6, 10]))
        }

        let dirs: [(az: Double, label: String)] = [
            (0,"N"),(45,"NE"),(90,"E"),(135,"SE"),(180,"S"),(225,"SW"),(270,"W"),(315,"NW")
        ]
        for dir in dirs {
            var dAz = dir.az - motion.effectiveHeading
            while dAz >  180 { dAz -= 360 }
            while dAz < -180 { dAz += 360 }
            guard abs(dAz) < motion.hFOVDeg * 0.6 else { continue }
            let x = size.width * CGFloat(0.5 + dAz / motion.hFOVDeg)
            let isCardinal = dir.label.count == 1
            let tickH: CGFloat = isCardinal ? 18 : 10
            let col = Color.white.opacity(isCardinal ? 0.85 : 0.45)
            var tick = Path()
            tick.move(to:    CGPoint(x: x, y: hYClamped - tickH / 2))
            tick.addLine(to: CGPoint(x: x, y: hYClamped + tickH / 2))
            ctx.stroke(tick, with: .color(col), lineWidth: isCardinal ? 2 : 1.2)
            drawLabel(ctx: &ctx, pt: CGPoint(x: x, y: hYClamped + tickH / 2 + 6),
                      text: dir.label, color: col, size: isCardinal ? 12 : 9)
        }
    }

    // MARK: - Below-horizon arrow

    private func drawBelowHorizonArrow(ctx: inout GraphicsContext, size: CGSize) {
        guard !skyManager.isAboveHorizon else { return }
        let az = skyManager.currentAzimuth
        var dAz = az - motion.effectiveHeading
        while dAz >  180 { dAz -= 360 }
        while dAz < -180 { dAz += 360 }
        let x = max(50, min(size.width - 50, size.width * (0.5 + CGFloat(dAz / motion.hFOVDeg))))
        let y = size.height - 90
        let color: Color = skyManager.body == .sun
            ? Color(red: 1, green: 0.75, blue: 0.15)
            : Color(red: 0.85, green: 0.9, blue: 1.0)

        var p = Path()
        p.move(to:    CGPoint(x: x,     y: y + 20))
        p.addLine(to: CGPoint(x: x - 9, y: y + 2))
        p.addLine(to: CGPoint(x: x - 3, y: y + 2))
        p.addLine(to: CGPoint(x: x - 3, y: y - 16))
        p.addLine(to: CGPoint(x: x + 3, y: y - 16))
        p.addLine(to: CGPoint(x: x + 3, y: y + 2))
        p.addLine(to: CGPoint(x: x + 9, y: y + 2))
        p.closeSubpath()
        ctx.fill(p, with: .color(color.opacity(0.88)))
        drawLabel(ctx: &ctx, pt: CGPoint(x: x, y: y - 26),
                  text: "\(skyManager.body.rawValue) below horizon",
                  color: color.opacity(0.9), size: 10)
    }

    // MARK: - Label helper

    private func drawLabel(ctx: inout GraphicsContext, pt: CGPoint,
                           text: String, color: Color, size: CGFloat = 11) {
        let offsets: [(CGFloat, CGFloat)] = [(-1,-1),(1,-1),(-1,1),(1,1),(0,1),(0,-1)]
        for (dx, dy) in offsets {
            ctx.draw(
                Text(text).font(.system(size: size, weight: .semibold))
                    .foregroundStyle(Color.black.opacity(0.7)),
                at: CGPoint(x: pt.x + dx, y: pt.y + dy), anchor: .top
            )
        }
        ctx.draw(
            Text(text).font(.system(size: size, weight: .semibold))
                .foregroundStyle(color),
            at: pt, anchor: .top
        )
    }
}

// MARK: - Sun Tracker HUD

struct SunTrackerHUD: View {
    @ObservedObject var skyManager: SkyFinderManager
    @ObservedObject var motion: SunTrackerMotionProvider

    @State private var showCalibration = false
    @State private var showDatePicker  = false

    var body: some View {
        VStack(spacing: 6) {
            // ── Top row: body toggle + readout + calibration ─
            HStack(spacing: 10) {
                HStack(spacing: 0) {
                    ForEach(SkyBody.allCases, id: \.self) { b in
                        Button { withAnimation { skyManager.body = b } } label: {
                            Image(systemName: b.icon)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(skyManager.body == b ? .black : .white)
                                .padding(.horizontal, 10).padding(.vertical, 5)
                                .background(skyManager.body == b ? skyManager.body.color : .clear)
                                .clipShape(Capsule())
                        }
                    }
                }
                .background(.ultraThinMaterial)
                .clipShape(Capsule())

                Spacer()

                VStack(alignment: .trailing, spacing: 1) {
                    Text(String(format: "%.0f° %@",
                                skyManager.currentAzimuth,
                                compassPoint(skyManager.currentAzimuth)))
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .foregroundStyle(skyManager.body.color)
                    Text(String(format: "%.1f° alt", skyManager.currentAltitude))
                        .font(.system(size: 10).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.55))
                }

                if skyManager.body == .moon, let moon = skyManager.moonData {
                    HStack(spacing: 4) {
                        Image(systemName: moon.phaseIcon)
                        Text(String(format: "%.0f%%", moon.illumination * 100))
                    }
                    .font(.system(size: 11))
                    .foregroundStyle(SkyBody.moon.color.opacity(0.9))
                } else if skyManager.body == .sun, let sun = skyManager.sunData {
                    Text(sun.solarPhase.rawValue)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(SkyBody.sun.color.opacity(0.85))
                }

                // NOTE: the on/off power toggle lives on the right-side button
                // column (the `sun.and.horizon.fill` button), mirroring the
                // stand-in button. This HUD only appears while the overlay is on.

                // Calibration button — shows accuracy indicator
                Button {
                    showCalibration = true
                } label: {
                    ZStack {
                        Image(systemName: motion.autoCalibrated ? "scope" : "dot.scope")
                            .font(.system(size: 14))
                            .foregroundStyle(calibrationIconColor)
                        // Accuracy dot: green = good, yellow = marginal
                        if motion.headingAccuracy < 999 {
                            Circle()
                                .fill(motion.headingAccuracy < 15 ? Color.green : Color.dvAmber)
                                .frame(width: 6, height: 6)
                                .offset(x: 8, y: -8)
                        }
                    }
                    .padding(7)
                    .background(.ultraThinMaterial)
                    .clipShape(Circle())
                }
            }

            // ── Timeline row ──────────────────────────────────────────
            HStack(spacing: 8) {
                Button { showDatePicker = true } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "calendar")
                            .font(.system(size: 10, weight: .semibold))
                        Text(skyManager.targetDate.formatted(
                            .dateTime.day().month(.abbreviated)))
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Color.dvAmber.opacity(0.22))
                    .clipShape(Capsule())
                }

                TimeScrubWheel(date: $skyManager.targetDate)
                    .frame(height: 28)

                Text(skyManager.targetDate.formatted(.dateTime.hour().minute()))
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(skyManager.body.color)
                    .padding(.horizontal, 8).padding(.vertical, 5)
                    .background(.ultraThinMaterial)
                    .clipShape(Capsule())
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(Color.black.opacity(0.5))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .sheet(isPresented: $showDatePicker) {
            NavigationStack {
                DatePicker("Select Date",
                           selection: $skyManager.targetDate,
                           displayedComponents: [.date])
                    .datePickerStyle(.graphical)
                    .padding()
                    .navigationTitle("Select Date")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { showDatePicker = false }
                        }
                    }
            }
            .preferredColorScheme(.dark)
        }
        .sheet(isPresented: $showCalibration) {
            SunTrackerCalibrationView(motion: motion, skyManager: skyManager)
        }
    }

    private var calibrationIconColor: Color {
        if motion.calibrationOffset != 0 { return Color.dvAmber }
        return .white.opacity(0.6)
    }

    private func compassPoint(_ deg: Double) -> String {
        let d = ["N","NNE","NE","ENE","E","ESE","SE","SSE",
                 "S","SSW","SW","WSW","W","WNW","NW","NNW"]
        return d[max(0, min(Int((deg / 22.5).rounded()) % 16, 15))]
    }
}

// MARK: - Calibration sheet

/// Shows auto-calibration status and allows fine-tuning.
/// The primary calibration now happens automatically via CLHeading cross-check —
/// no need to point the phone at the sun.
///
struct SunTrackerCalibrationView: View {
    @ObservedObject var motion: SunTrackerMotionProvider
    @ObservedObject var skyManager: SkyFinderManager
    @Environment(\.dismiss) private var dismiss

    @State private var fineOffset: Double = 0

    var body: some View {
        NavigationStack {
            VStack(spacing: 28) {

                // ── Status ────────────────────────────────────────────
                VStack(spacing: 4) {
                    HStack(spacing: 8) {
                        switch motion.calibrationStatus {
                        case .waiting:
                            Image(systemName: "antenna.radiowaves.left.and.right.slash")
                                .font(.system(size: 15))
                                .foregroundStyle(.white.opacity(0.4))
                        case .gpsActive:
                            // Pulsing dot to show live signal
                            Circle()
                                .fill(Color.dvAmber)
                                .frame(width: 8, height: 8)
                                .opacity(1.0)
                        case .calibrated:
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 15))
                                .foregroundStyle(Color.green)
                        }
                        Text({
                            switch motion.calibrationStatus {
                            case .waiting:    return "No GPS signal"
                            case .gpsActive:  return "GPS connected"
                            case .calibrated: return "Calibrated"
                            }
                        }())
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(statusTextColor)
                    }
                    Text({
                        switch motion.calibrationStatus {
                        case .waiting:    return "Move outdoors for best results"
                        case .gpsActive:  return "Compass accuracy ±\(Int(motion.headingAccuracy))° — improving…"
                        case .calibrated: return "Compass correction applied"
                        }
                    }())
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.4))
                    .multilineTextAlignment(.center)
                    .contentTransition(.numericText())
                    .animation(.easeInOut(duration: 0.3), value: motion.headingAccuracy)
                }
                .padding(.bottom, 4)

                // Live readout grid
                VStack(spacing: 6) {
                    HStack(spacing: 20) {
                        statLabel("Camera heading", value: String(format: "%.1f°", motion.headingDeg))
                        statLabel("Body azimuth",   value: String(format: "%.1f°", skyManager.currentAzimuth))
                    }
                    HStack(spacing: 20) {
                        statLabel("Offset applied",  value: String(format: "%+.1f°", motion.calibrationOffset))
                        statLabel("Compass accuracy", value: motion.headingAccuracy < 999
                                  ? String(format: "±%.0f°", motion.headingAccuracy) : "–")
                    }
                    HStack(spacing: 20) {
                        statLabel("Elevation", value: String(format: "%.1f°", motion.elevationDeg))
                        statLabel("Effective heading", value: String(format: "%.1f°", motion.effectiveHeading))
                    }
                }
                .padding(14)
                .background(.ultraThinMaterial)
                .clipShape(RoundedRectangle(cornerRadius: 12))

                // ── Fine-tune slider ──────────────────────────────────
                VStack(spacing: 8) {
                    Text("Fine-tune: \(String(format: "%+.1f°", fineOffset))")
                        .font(.system(size: 12, weight: .medium).monospacedDigit())
                        .foregroundStyle(Color.dvAmber)
                    Slider(value: $fineOffset, in: -15...15, step: 0.5) { _ in
                        motion.calibrationOffset = fineOffset
                    }
                    .tint(Color.dvAmber)
                    .padding(.horizontal, 24)
                    Text("Nudge if the overlay is slightly off after auto-calibration")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.4))
                        .multilineTextAlignment(.center)
                }

                // ── Reset ─────────────────────────────────────────────
                Button {
                    motion.resetCalibration()
                    fineOffset = 0
                } label: {
                    Label("Reset & Re-calibrate", systemImage: "arrow.clockwise")
                        .font(.callout)
                        .foregroundStyle(.white.opacity(0.5))
                }

                Spacer()
            }
            .padding(.horizontal, 20)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(Color(red: 0.07, green: 0.07, blue: 0.09))
            .preferredColorScheme(.dark)
            .onAppear { fineOffset = motion.calibrationOffset }
            .navigationTitle("Calibration")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .foregroundStyle(Color.dvAmber)
                }
            }
        }
        .background(Color(red: 0.07, green: 0.07, blue: 0.09).ignoresSafeArea())
    }

    private var statusTextColor: Color {
        switch motion.calibrationStatus {
        case .waiting:    return .white.opacity(0.4)
        case .gpsActive:  return Color.dvAmber
        case .calibrated: return Color.green
        }
    }

    private func statLabel(_ title: String, value: String) -> some View {
        VStack(spacing: 2) {
            Text(title)
                .font(.system(size: 10))
                .foregroundStyle(.white.opacity(0.45))
            Text(value)
                .font(.system(size: 14, weight: .semibold).monospacedDigit())
                .foregroundStyle(.white)
        }
        .frame(minWidth: 100)
    }
}
