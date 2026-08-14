//
//  CaptureSkyMapRenderer.swift
//  DirectorsViewfinder
//
//  Renders a top-down satellite map of a capture's location with:
//   • hourly shadow-direction arrows across the day (sunrise → sunset), with time
//     labels; sunrise/sunset endpoints highlighted (teal),
//   • a UNIQUE-colour arrow at the exact capture time (or the sun-finder SIMULATED
//     time — see `Capture.celestialDate`),
//   • a FOV cone showing the camera's heading + field of view on the map.
//
//  It defaults to the SUN (arrows = shadow direction). When the capture used the
//  moon finder (`skyBody == "moon"`) it switches to the MOON track (arrows point at
//  the moon, only while it's above the horizon).
//
//  Split in two layers:
//   • `SkyMapModel` — PURE geometry/azimuth math, no MapKit/network, fully unit-
//     testable (locked by CaptureSkyMapTests).
//   • `CaptureSkyMapRenderer` — composites the model over an `MKMapSnapshotter`
//     satellite image. The SAME entry point will feed the PDF report later.
//
//  No geolocation text / address is drawn here (shown elsewhere in the UI/report).
//

import UIKit
import CoreLocation
import MapKit

// MARK: - Pure model (testable, no MapKit)

/// A geometric description of everything drawn over the satellite snapshot, derived
/// purely from a `Capture`'s stored fields + the solar/lunar calculators. Contains
/// NO UIKit drawing — only azimuths, times and vector helpers — so it unit-tests
/// without network or MapKit.
struct SkyMapModel {

    enum Mode: Equatable { case sun, moon }

    /// One arrow around the pin: a compass `azimuth` (degrees, true-north = 0) and
    /// the `time` it represents. `isKeyTime` flags sunrise/sunset (sun) or
    /// moonrise/moonset (moon) for distinct styling. Sun samples also carry the
    /// relative shadow length vs. subject height, used to scale the drawn arrow.
    struct Sample: Equatable {
        var time: Date
        var azimuth: Double
        var shadowLengthFactor: Double?
        var isKeyTime: Bool
    }

    /// FOV cone: the camera `heading` (true north) and the half-angle to each side.
    struct Cone: Equatable {
        var headingDeg: Double
        var halfAngleDeg: Double
    }

    let mode: Mode
    /// Hourly arrows across the body's visible window (above the horizon).
    let hourlySamples: [Sample]
    /// The unique-colour arrow at the capture / simulated time. nil if the body is
    /// below the horizon at that instant (e.g. a daytime moon capture).
    let captureSample: Sample?
    /// Camera FOV cone. nil when heading or HFOV is unknown (legacy capture).
    let cone: Cone?

    /// "Sun Map" / "Moon Map" — the card title.
    var title: String { mode == .moon ? "Moon Map" : "Sun Map" }

    // MARK: Build from a capture

    /// Builds the model for a capture. Returns nil when the capture has no GPS fix
    /// (nothing to centre the map on). All celestial positions are computed at
    /// `capture.celestialDate`, which already resolves the sun-finder SIMULATED time
    /// — so a shot planned for golden hour plots golden-hour geometry.
    static func build(for capture: Capture) -> SkyMapModel? {
        build(latitude: capture.latitude, longitude: capture.longitude, skyBody: capture.skyBody,
              celestialDate: capture.celestialDate, headingDeg: capture.headingDeg,
              capturedSunHeadingDeg: capture.capturedSunHeadingDeg, capturedHFOVDeg: capture.capturedHFOVDeg)
    }

    /// Builds the model from a synced `CompanionCaptureSnapshot` — the iPad companion
    /// receives these plain fields over the peer-to-peer link and runs the SAME
    /// geometry the iPhone does, so it renders a visually identical map from data
    /// alone, with no rendered-image asset transfer needed.
    static func build(for snapshot: CompanionCaptureSnapshot) -> SkyMapModel? {
        build(latitude: snapshot.latitude, longitude: snapshot.longitude, skyBody: snapshot.skyBody,
              celestialDate: snapshot.celestialDate, headingDeg: snapshot.headingDeg,
              capturedSunHeadingDeg: snapshot.capturedSunHeadingDeg, capturedHFOVDeg: snapshot.capturedHFOVDeg ?? 0)
    }

    private static func build(latitude: Double?, longitude: Double?, skyBody: String, celestialDate: Date,
                              headingDeg: Double?, capturedSunHeadingDeg: Double?, capturedHFOVDeg: Double) -> SkyMapModel? {
        guard let lat = latitude, let lon = longitude else { return nil }
        let mode: Mode = skyBody == "moon" ? .moon : .sun
        let refDate = celestialDate

        let rawHourly: [Sample]
        let captureSample: Sample?
        switch mode {
        case .sun:  (rawHourly, captureSample) = sunSamples(lat: lat, lon: lon, refDate: refDate)
        case .moon: (rawHourly, captureSample) = moonSamples(lat: lat, lon: lon, refDate: refDate)
        }

        // Drop the hourly arrow nearest the capture time so the unique capture arrow
        // doesn't stack on top of an identical predefined-hour arrow. Key endpoints
        // (sunrise/sunset) are never dropped.
        let hourly: [Sample]
        if let cap = captureSample {
            hourly = rawHourly.filter { $0.isKeyTime || abs($0.time.timeIntervalSince(cap.time)) > captureSuppressWindow }
        } else {
            hourly = rawHourly
        }

        let cone: Cone?
        // Use the CoreLocation compass `headingDeg` — the true-north bearing shown in
        // the Framing section ("Heading 43° NE") — so the cone on this north-up map
        // agrees with that label. `capturedSunHeadingDeg` (CoreMotion yaw) is only a
        // fallback; it can diverge from the compass and rotated the cone wrongly.
        if let heading = headingDeg ?? capturedSunHeadingDeg, capturedHFOVDeg > 0 {
            cone = Cone(headingDeg: heading, halfAngleDeg: capturedHFOVDeg / 2)
        } else {
            cone = nil
        }

        return SkyMapModel(mode: mode, hourlySamples: hourly, captureSample: captureSample, cone: cone)
    }

    // MARK: Sun

    /// Shadow azimuth for a sun azimuth: the shadow falls OPPOSITE the sun.
    static func shadowAzimuth(forSun az: Double) -> Double {
        (az + 180).truncatingRemainder(dividingBy: 360)
    }

    /// Atmospheric-refraction-corrected horizon (degrees). A body is "up" above this.
    static let horizonAltitude = -0.833

    /// An hourly arrow within this many seconds of the capture time is dropped, so the
    /// unique capture arrow stands alone (30 min — half the spacing between hours).
    static let captureSuppressWindow: TimeInterval = 30 * 60

    /// A whole-hour arrow within this many seconds of the precise sunrise/sunset
    /// endpoint is dropped, so the teal rise/set marker isn't stacked on a near-
    /// identical hour (e.g. a 5:55 sunrise sitting on top of the 6:00 arrow).
    static let keyTimeSuppressWindow: TimeInterval = 22 * 60

    private static func sunSamples(lat: Double, lon: Double, refDate: Date)
        -> (hourly: [Sample], capture: Sample?)
    {
        // Marker azimuth = the SUN's azimuth (its path across the sky: morning → east,
        // noon → south, evening → west). The arrow then points INWARD toward the
        // subject, which is exactly the direction the shadow falls (opposite the sun).
        let hourly = trackSamples(refDate: refDate,
                                  shadowLength: sunShadowLengthFactor(altitude:)) { date in
            SolarCalculator.sunPosition(latitude: lat, longitude: lon, date: date)
        }
        let cap = SolarCalculator.sunPosition(latitude: lat, longitude: lon, date: refDate)
        let capSample = cap.altitude > horizonAltitude
            ? Sample(time: refDate,
                     azimuth: cap.azimuth,
                     shadowLengthFactor: sunShadowLengthFactor(altitude: cap.altitude),
                     isKeyTime: false)
            : nil
        return (hourly, capSample)
    }

    // MARK: Moon

    private static func moonSamples(lat: Double, lon: Double, refDate: Date)
        -> (hourly: [Sample], capture: Sample?)
    {
        // Same sampler; arrow azimuth points AT the moon (its track across the sky).
        let hourly = trackSamples(refDate: refDate, shadowLength: nil) { date in
            let p = MoonCalculator.moonPosition(lat: lat, lon: lon, date: date)
            return (azimuth: p.azimuth, altitude: p.altitude)
        }
        let cap = MoonCalculator.moonPosition(lat: lat, lon: lon, date: refDate)
        let capSample = cap.altitude > horizonAltitude
            ? Sample(time: refDate, azimuth: cap.azimuth, shadowLengthFactor: nil, isKeyTime: false)
            : nil
        return (hourly, capSample)
    }

    /// Builds the arrow samples for the body's visible window: the PRECISE rise and
    /// set times as the key (teal) endpoints, plus the whole hours strictly between
    /// them. Whole hours too close to rise/set are dropped so the endpoints stand
    /// alone. Rise/set are found by detecting the horizon crossings between hourly
    /// altitude samples and refining each to the second with a binary search — so the
    /// clock starts at true sunrise and ends at true sunset, not a rounded hour.
    /// `position` returns the arrow azimuth + altitude at a given time.
    private static func trackSamples(refDate: Date,
                                     shadowLength: ((Double) -> Double?)?,
                                     position: (Date) -> (azimuth: Double, altitude: Double)) -> [Sample] {
        let cal = Calendar(identifier: .gregorian)
        let startOfDay = cal.startOfDay(for: refDate)
        let hourTimes: [Date] = (0...24).compactMap { cal.date(byAdding: .hour, value: $0, to: startOfDay) }
        let alts = hourTimes.map { position($0).altitude }

        // First up-crossing (rise) and last down-crossing (set) of the horizon.
        var rise: Date?
        var set: Date?
        for i in 0..<(hourTimes.count - 1) {
            if alts[i] <= horizonAltitude, alts[i + 1] > horizonAltitude {
                let t = refineCrossing(from: hourTimes[i], to: hourTimes[i + 1], position: position)
                if rise == nil { rise = t }
            }
            if alts[i] > horizonAltitude, alts[i + 1] <= horizonAltitude {
                set = refineCrossing(from: hourTimes[i], to: hourTimes[i + 1], position: position)
            }
        }

        var samples: [Sample] = []
        if let rise {
            let p = position(rise)
            samples.append(Sample(time: rise,
                                  azimuth: p.azimuth,
                                  shadowLengthFactor: shadowLength?(p.altitude),
                                  isKeyTime: true))
        }
        for h in 0..<24 {
            guard let t = cal.date(byAdding: .hour, value: h, to: startOfDay) else { continue }
            let p = position(t)
            guard p.altitude > horizonAltitude else { continue }
            if let rise, abs(t.timeIntervalSince(rise)) < keyTimeSuppressWindow { continue }
            if let set, abs(t.timeIntervalSince(set)) < keyTimeSuppressWindow { continue }
            samples.append(Sample(time: t,
                                  azimuth: p.azimuth,
                                  shadowLengthFactor: shadowLength?(p.altitude),
                                  isKeyTime: false))
        }
        if let set {
            let p = position(set)
            samples.append(Sample(time: set,
                                  azimuth: p.azimuth,
                                  shadowLengthFactor: shadowLength?(p.altitude),
                                  isKeyTime: true))
        }

        // Body never crosses the horizon this day (up all day / polar night): fall
        // back to flagging the first/last visible whole hour as the key endpoints.
        if rise == nil, set == nil, !samples.isEmpty {
            samples[0].isKeyTime = true
            samples[samples.count - 1].isKeyTime = true
        }
        return samples
    }

    /// Relative shadow length vs. subject height, with very low sun clamped to a
    /// finite value so horizon endpoints can draw as "long" instead of exploding.
    static func sunShadowLengthFactor(altitude: Double) -> Double? {
        guard altitude > horizonAltitude else { return nil }
        let effectiveAltitude = max(0.5, altitude)
        return 1.0 / tan(effectiveAltitude * .pi / 180)
    }

    /// Binary-searches the horizon-crossing instant between `from` and `to` (one side
    /// below the horizon, the other above) to ~sub-second precision.
    private static func refineCrossing(from: Date, to: Date,
                                       position: (Date) -> (azimuth: Double, altitude: Double)) -> Date {
        var lo = from.timeIntervalSince1970
        var hi = to.timeIntervalSince1970
        let loAbove = position(from).altitude > horizonAltitude
        for _ in 0..<24 {
            let mid = (lo + hi) / 2
            let midAbove = position(Date(timeIntervalSince1970: mid)).altitude > horizonAltitude
            if midAbove == loAbove { lo = mid } else { hi = mid }
        }
        return Date(timeIntervalSince1970: (lo + hi) / 2)
    }

    // MARK: - Geometry helpers (north-up map)

    /// Unit vector for a compass azimuth on a north-up map: 0°→up (0,−1),
    /// 90°→right (1,0), 180°→down (0,1), 270°→left (−1,0).
    static func azimuthToUnitVector(_ azimuthDeg: Double) -> CGPoint {
        let r = azimuthDeg * .pi / 180
        return CGPoint(x: sin(r), y: -cos(r))
    }

    /// A point at `radius` from `center` along `azimuthDeg`.
    static func point(from center: CGPoint, azimuthDeg: Double, radius: CGFloat) -> CGPoint {
        let v = azimuthToUnitVector(azimuthDeg)
        return CGPoint(x: center.x + v.x * radius, y: center.y + v.y * radius)
    }

    /// The two outer edge points of the FOV wedge (left/right) at `radius`.
    static func coneEdgePoints(center: CGPoint, cone: Cone, radius: CGFloat) -> (left: CGPoint, right: CGPoint) {
        let l = point(from: center, azimuthDeg: cone.headingDeg - cone.halfAngleDeg, radius: radius)
        let r = point(from: center, azimuthDeg: cone.headingDeg + cone.halfAngleDeg, radius: radius)
        return (l, r)
    }
}

// MARK: - MapKit compositor

enum CaptureSkyMapRenderer {

    /// Renders the full satellite map + overlays for a capture. Returns nil when the
    /// capture has no GPS, or the snapshot fails (e.g. offline). Safe to call off the
    /// main thread; the `MKMapSnapshotter` work hops to its own queue internally.
    ///
    /// The graphic is always centered and scaled to the SHORTER side of `size` (see
    /// `draw`), so a caller with a resizable box (e.g. the companion tile) should
    /// render at the box's actual size and display 1:1 — never render at one fixed
    /// size and crop, which cuts arrows/chips off.
    ///
    /// `bleed` extends the SATELLITE canvas by that many points on every side while
    /// the graphic stays sized/centered for `size` — for a resizable box, display the
    /// result at native scale center-cropped, and a resize becomes a pure reveal of
    /// already-rendered margin instead of a rescale. `metersPerPoint` pins the map
    /// scale absolutely (nil = the legacy 180 m square region, whose scale varies
    /// with `size`); pass a constant so renders at different sizes stay pixel-aligned
    /// where they overlap.
    static func image(for capture: Capture,
                      size: CGSize,
                      bleed: CGFloat = 0,
                      metersPerPoint: CGFloat? = nil,
                      scale: CGFloat = 0) async -> UIImage? {
        guard let lat = capture.latitude, let lon = capture.longitude else { return nil }
        return await image(latitude: lat, longitude: lon, model: SkyMapModel.build(for: capture),
                           size: size, bleed: bleed, metersPerPoint: metersPerPoint, scale: scale)
    }

    /// Renders the map from a synced `CompanionCaptureSnapshot` — the iPad companion's
    /// own build of the same graphic the iPhone shows, from data alone. Needs the
    /// iPad's OWN internet connection for the satellite tiles (the peer-to-peer sync
    /// link does not proxy internet access); returns nil when that fails, same as the
    /// iPhone-offline case above. See `bleed`/`metersPerPoint` above.
    static func image(for snapshot: CompanionCaptureSnapshot,
                      size: CGSize,
                      bleed: CGFloat = 0,
                      metersPerPoint: CGFloat? = nil,
                      scale: CGFloat = 0) async -> UIImage? {
        guard let lat = snapshot.latitude, let lon = snapshot.longitude else { return nil }
        return await image(latitude: lat, longitude: lon, model: SkyMapModel.build(for: snapshot),
                           size: size, bleed: bleed, metersPerPoint: metersPerPoint, scale: scale)
    }

    private static func image(latitude lat: Double, longitude lon: Double, model: SkyMapModel?,
                              size: CGSize, bleed: CGFloat, metersPerPoint: CGFloat?,
                              scale: CGFloat) async -> UIImage? {
        guard let model, size.width > 1, size.height > 1 else { return nil }
        // A 0 sentinel (the callers' default) means "use the main screen scale";
        // read it on the main actor since UIScreen is main-actor-isolated.
        let renderScale = scale > 0 ? scale : await MainActor.run { UIScreen.main.scale }
        let canvas = CGSize(width: size.width + bleed * 2, height: size.height + bleed * 2)

        let options = MKMapSnapshotter.Options()
        if let mpp = metersPerPoint {
            // Absolute scale: the region is exactly proportional to the canvas, so
            // two renders at different sizes show the SAME ground per point and
            // align pixel-for-pixel around the shared center.
            options.region = MKCoordinateRegion(
                center: CLLocationCoordinate2D(latitude: lat, longitude: lon),
                latitudinalMeters: canvas.height * mpp, longitudinalMeters: canvas.width * mpp)
        } else {
            options.region = MKCoordinateRegion(
                center: CLLocationCoordinate2D(latitude: lat, longitude: lon),
                latitudinalMeters: 180, longitudinalMeters: 180)
        }
        options.size = canvas
        options.scale = renderScale
        options.mapType = .satellite
        options.pointOfInterestFilter = .excludingAll
        // North-up: no camera heading, so compass azimuths map straight to screen.

        let snapshotter = MKMapSnapshotter(options: options)
        let snapshot: MKMapSnapshotter.Snapshot
        do {
            snapshot = try await snapshotter.start()
        } catch {
            return nil
        }

        let format = UIGraphicsImageRendererFormat()
        format.scale = renderScale
        return UIGraphicsImageRenderer(size: canvas, format: format).image { ctx in
            snapshot.image.draw(in: CGRect(origin: .zero, size: canvas))
            draw(model: model, in: ctx.cgContext, canvas: canvas, content: size)
        }
    }

    // MARK: Drawing

    /// Colours.
    private static let arrowColor   = UIColor.white.withAlphaComponent(0.92)
    private static let keyTimeColor = UIColor(red: 0.45, green: 0.85, blue: 0.85, alpha: 1)   // teal
    private static let captureColor = UIColor(red: 1.0,  green: 0.2,  blue: 0.7,  alpha: 1)   // magenta
    private static let coneColor    = UIColor(red: 1.0,  green: 0.62, blue: 0.1,  alpha: 1)   // amber

    /// `canvas` is the full image (satellite, possibly with bleed margin); `content`
    /// is the box the graphic is designed for. Both share one center.
    private static func draw(model: SkyMapModel, in ctx: CGContext, canvas: CGSize, content: CGSize) {
        let center = CGPoint(x: canvas.width / 2, y: canvas.height / 2)
        let radius = min(content.width, content.height) / 2 - 34   // leave room for the chips

        // 1. FOV cone (under the arrows so arrows read on top).
        if let cone = model.cone {
            drawCone(cone, center: center, radius: radius, in: ctx)
        }

        // 2. Hourly arrows + time chips.
        for sample in model.hourlySamples {
            let color = sample.isKeyTime ? keyTimeColor : arrowColor
            drawArrow(azimuth: sample.azimuth, center: center, radius: radius,
                      shadowLengthFactor: sample.shadowLengthFactor,
                      color: color, lineWidth: sample.isKeyTime ? 3 : 2, in: ctx)
            drawChip(text: timeLabel(sample.time), azimuth: sample.azimuth,
                     center: center, radius: radius + 16,
                     textColor: sample.isKeyTime ? keyTimeColor : .white, in: ctx)
        }

        // 3. Capture-time arrow — unique colour, drawn last (on top).
        if let cap = model.captureSample {
            drawArrow(azimuth: cap.azimuth, center: center, radius: radius,
                      shadowLengthFactor: cap.shadowLengthFactor,
                      color: captureColor, lineWidth: 4, in: ctx)
            drawChip(text: timeLabel(cap.time), azimuth: cap.azimuth,
                     center: center, radius: radius + 16, textColor: captureColor, in: ctx)
        }

        // 4. Centre marker — a small subject dot at the pin (no focus box; the red
        // box was removed by request). A thin white ring keeps it legible on any tile.
        let dot = CGRect(x: center.x - 3.5, y: center.y - 3.5, width: 7, height: 7)
        ctx.setFillColor(UIColor.black.cgColor)
        ctx.fillEllipse(in: dot)
        ctx.setStrokeColor(UIColor.white.withAlphaComponent(0.9).cgColor)
        ctx.setLineWidth(1.5)
        ctx.strokeEllipse(in: dot)
    }

    /// An arrow pointing INWARD toward the pin, with its chip at the perimeter in the
    /// sample's azimuth direction (matches the reference layout).
    private static func drawArrow(azimuth: Double, center: CGPoint, radius: CGFloat,
                                  shadowLengthFactor: Double?,
                                  color: UIColor, lineWidth: CGFloat, in ctx: CGContext) {
        let headRadius = radius * arrowHeadRadiusRatio
        let tailRadius = radius * arrowTailRadiusRatio(shadowLengthFactor: shadowLengthFactor)
        let guideStart = SkyMapModel.point(from: center, azimuthDeg: azimuth, radius: radius * 0.98)
        let outer = SkyMapModel.point(from: center, azimuthDeg: azimuth, radius: tailRadius)
        let inner = SkyMapModel.point(from: center, azimuthDeg: azimuth, radius: headRadius)

        // Arrowhead geometry first: the shaft/guide must stop at the head's BASE, not
        // run through to the tip — a thick round-capped stroke ending at the tip point
        // bulges past the triangle and blunts it. Head scales with the line width so
        // the emphasized (teal/magenta) arrows keep a proportionally sharp point.
        let v = SkyMapModel.azimuthToUnitVector(azimuth)              // outward direction
        let back = CGPoint(x: -v.x, y: -v.y)                          // points inward
        let headLen: CGFloat = max(9, lineWidth * 3.2)
        let headW: CGFloat = max(5, lineWidth * 1.7)
        let perp = CGPoint(x: -back.y, y: back.x)
        let baseP = CGPoint(x: inner.x - back.x * headLen, y: inner.y - back.y * headLen)

        // A subtle full guide keeps each time chip visually attached to its arrow,
        // even when the actual shadow tail is very short near solar noon.
        ctx.setStrokeColor(color.withAlphaComponent(0.26).cgColor)
        ctx.setLineWidth(max(1, lineWidth * 0.45))
        ctx.setLineCap(.round)
        ctx.beginPath()
        ctx.move(to: guideStart)
        ctx.addLine(to: baseP)
        ctx.strokePath()

        // Shaft — only when the tail actually extends beyond the head's base
        // (near solar noon the tail collapses onto the head circle).
        if tailRadius > headRadius + headLen {
            ctx.setStrokeColor(color.cgColor)
            ctx.setLineWidth(lineWidth)
            ctx.setLineCap(.round)
            ctx.beginPath()
            ctx.move(to: outer)
            ctx.addLine(to: baseP)
            ctx.strokePath()
        }

        // Arrowhead at the inner (toward-pin) end, tip kept clear of any stroke.
        ctx.setFillColor(color.cgColor)
        ctx.beginPath()
        ctx.move(to: inner)
        ctx.addLine(to: CGPoint(x: baseP.x + perp.x * headW, y: baseP.y + perp.y * headW))
        ctx.addLine(to: CGPoint(x: baseP.x - perp.x * headW, y: baseP.y - perp.y * headW))
        ctx.closePath()
        ctx.fillPath()
    }

    /// All arrowheads land on this shared inner circle so the map reads cleanly.
    private static let arrowHeadRadiusRatio: CGFloat = 0.40

    /// Maps physical shadow-length multiples into readable tail positions. The
    /// arrowhead circle stays fixed; longer shadows push the tail farther outward.
    /// Uses log compression because sunrise/sunset shadows tend toward infinity.
    private static func arrowTailRadiusRatio(shadowLengthFactor: Double?) -> CGFloat {
        guard let shadowLengthFactor, shadowLengthFactor.isFinite, shadowLengthFactor > 0 else {
            return 0.86
        }
        let noTailThreshold = 0.35
        guard shadowLengthFactor > noTailThreshold else {
            return arrowHeadRadiusRatio
        }
        let maxFactor = 18.0
        let clamped = min(shadowLengthFactor, maxFactor)
        let normalized = log1p(clamped - noTailThreshold) / log1p(maxFactor - noTailThreshold)
        return arrowHeadRadiusRatio + CGFloat(normalized) * (0.96 - arrowHeadRadiusRatio)
    }

    private static func drawCone(_ cone: SkyMapModel.Cone, center: CGPoint,
                                 radius: CGFloat, in ctx: CGContext) {
        let edges = SkyMapModel.coneEdgePoints(center: center, cone: cone, radius: radius)
        ctx.beginPath()
        ctx.move(to: center)
        ctx.addLine(to: edges.left)
        // Arc along the rim from left edge to right edge through the heading.
        let start = (cone.headingDeg - cone.halfAngleDeg - 90) * .pi / 180
        let end   = (cone.headingDeg + cone.halfAngleDeg - 90) * .pi / 180
        ctx.addArc(center: center, radius: radius, startAngle: start, endAngle: end, clockwise: false)
        ctx.closePath()
        ctx.setFillColor(coneColor.withAlphaComponent(0.18).cgColor)
        ctx.fillPath()

        ctx.beginPath()
        ctx.move(to: edges.left)
        ctx.addLine(to: center)
        ctx.addLine(to: edges.right)
        ctx.setStrokeColor(coneColor.cgColor)
        ctx.setLineWidth(2)
        ctx.setLineJoin(.round)
        ctx.strokePath()
    }

    private static func drawChip(text: String, azimuth: Double, center: CGPoint,
                                 radius: CGFloat, textColor: UIColor, in ctx: CGContext) {
        let pt = SkyMapModel.point(from: center, azimuthDeg: azimuth, radius: radius)
        let font = UIFont.systemFont(ofSize: 11, weight: .semibold)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: textColor]
        let textSize = (text as NSString).size(withAttributes: attrs)
        let pad: CGFloat = 5
        let chip = CGRect(x: pt.x - textSize.width / 2 - pad,
                          y: pt.y - textSize.height / 2 - pad / 2,
                          width: textSize.width + pad * 2,
                          height: textSize.height + pad)
        let path = UIBezierPath(roundedRect: chip, cornerRadius: 5)
        ctx.setFillColor(UIColor.black.withAlphaComponent(0.7).cgColor)
        ctx.addPath(path.cgPath)
        ctx.fillPath()
        (text as NSString).draw(at: CGPoint(x: chip.minX + pad, y: chip.minY + pad / 2), withAttributes: attrs)
    }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "H:mm"
        return f
    }()

    private static func timeLabel(_ date: Date) -> String { timeFormatter.string(from: date) }
}
