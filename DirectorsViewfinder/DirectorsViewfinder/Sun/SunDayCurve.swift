//
//  SunDayCurve.swift
//  DirectorsViewfinder
//
//  Pure model for the PhotoPills-style "altitude across the day" elevation graph:
//  TIME on the X axis (local midnight → next midnight), ALTITUDE on the Y axis, a
//  horizon line at 0°, sky above and ground below. Computed from a location + a
//  reference instant (the capture / sun-finder simulated time) for any body via an
//  `altitudeAt(date)` closure — so the same model serves the sun and the moon.
//
//  No UIKit/SwiftUI drawing here — only samples + axis mapping — so it unit-tests
//  without a view (locked by SunDayCurveTests). The SwiftUI `SunArcWidget` and the
//  PDF `drawSunGraph` both render from this, keeping the detail view and the report
//  in parity.
//

import Foundation
import CoreGraphics

struct SunDayCurve: Equatable {

    /// One point on the curve: `t` is the fraction of the local day (0 = local
    /// midnight … 1 = the next midnight); `altitude` is degrees above/below horizon.
    struct Point: Equatable { var t: Double; var altitude: Double }

    /// The sampled curve across the whole local day.
    let samples: [Point]
    /// Symmetric altitude half-range: the graph spans [−domainTop, +domainTop], so the
    /// horizon (0°) sits exactly at mid-height. Derived from the day's PEAK altitude
    /// (plus headroom) — no eyeballed constant.
    let domainTop: Double
    /// The reference body position (capture / simulated time), marked with a disc.
    let markerT: Double
    let markerAltitude: Double

    /// 10-minute resolution across 24h.
    static let sampleCount = 144

    /// Builds the curve for `date`'s local day at a location. `altitudeAt` returns the
    /// body's altitude (degrees) at a given instant.
    static func build(date: Date, altitudeAt: (Date) -> Double) -> SunDayCurve {
        let cal = Calendar(identifier: .gregorian)
        let start = cal.startOfDay(for: date)
        let dayLength: TimeInterval = 24 * 3600

        var samples: [Point] = []
        samples.reserveCapacity(sampleCount + 1)
        var peak = -90.0
        for i in 0...sampleCount {
            let t = Double(i) / Double(sampleCount)
            let alt = altitudeAt(start.addingTimeInterval(t * dayLength))
            peak = max(peak, alt)
            samples.append(Point(t: t, altitude: alt))
        }

        // Headroom keeps the peak off the top edge; the domain is symmetric so the
        // horizon lands at the vertical centre. Floored so a low-sun winter day still
        // gives a legible graph.
        let headroom = max(5.0, peak * 0.12)
        let domainTop = max(15.0, peak + headroom)

        let markerT = max(0, min(1, date.timeIntervalSince(start) / dayLength))
        let markerAlt = altitudeAt(date)

        return SunDayCurve(samples: samples, domainTop: domainTop,
                           markerT: markerT, markerAltitude: markerAlt)
    }

    // MARK: - Axis mapping

    /// X for a day fraction within a graph of `width`.
    func x(forT t: Double, width: CGFloat) -> CGFloat { CGFloat(t) * width }

    /// Y for an altitude within a graph of `height` (y grows downward; 0 = top).
    /// Altitude `+domainTop` → top, `0` → centre (horizon), `−domainTop` → bottom.
    /// Not clamped — deep-night dips fall below the frame and are clipped by the
    /// caller, matching the reference where the curve runs off the bottom.
    func y(forAltitude alt: Double, height: CGFloat) -> CGFloat {
        CGFloat((domainTop - alt) / (2 * domainTop)) * height
    }

    /// The horizon line's Y (altitude 0) — always the vertical centre.
    func horizonY(height: CGFloat) -> CGFloat { height / 2 }
}
