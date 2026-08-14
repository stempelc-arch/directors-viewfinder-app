//
//  SunDayCurveTests.swift
//  DirectorsViewfinderTests
//
//  Locks the pure `SunDayCurve` model behind the sun/moon ELEVATION graph (shared by
//  the gallery `SunArcWidget` and the PDF `drawSunGraph`): symmetric altitude domain
//  (horizon at mid-height), axis mapping, peak-driven scaling, and the marker time.
//

import Testing
import Foundation
import CoreGraphics
@testable import DirectorsViewfinder

@Suite("SunDayCurve – elevation graph model")
struct SunDayCurveTests {

    private func utcDate(_ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ mi: Int = 0) -> Date {
        var c = DateComponents()
        c.year = y; c.month = mo; c.day = d; c.hour = h; c.minute = mi
        c.timeZone = TimeZone(identifier: "UTC")
        return Calendar(identifier: .gregorian).date(from: c)!
    }

    /// A synthetic altitude function: a clean cosine day peaking at `peak` at local
    /// noon, dipping to −peak at midnight. Lets us assert geometry exactly.
    private func synthetic(peak: Double, start: Date) -> (Date) -> Double {
        { date in
            let frac = date.timeIntervalSince(start) / (24 * 3600)
            return -peak * cos(frac * 2 * .pi)   // midnight −peak, noon +peak
        }
    }

    @Test("Domain is symmetric and derived from the day's peak (+headroom)")
    func domainFromPeak() {
        let start = Calendar(identifier: .gregorian).startOfDay(for: utcDate(2025, 6, 21, 12))
        let noon = start.addingTimeInterval(12 * 3600)
        let c = SunDayCurve.build(date: noon, altitudeAt: synthetic(peak: 60, start: start))
        // peak 60 + 12% headroom = 67.2.
        #expect(abs(c.domainTop - 67.2) < 0.5)
    }

    @Test("Axis mapping: +domainTop→top, 0→mid (horizon), −domainTop→bottom")
    func axisMapping() {
        let start = Calendar(identifier: .gregorian).startOfDay(for: utcDate(2025, 6, 21, 12))
        let noon = start.addingTimeInterval(12 * 3600)
        let c = SunDayCurve.build(date: noon, altitudeAt: synthetic(peak: 50, start: start))
        let h: CGFloat = 100
        #expect(abs(c.y(forAltitude: c.domainTop, height: h) - 0) < 0.01)     // top
        #expect(abs(c.y(forAltitude: 0, height: h) - 50) < 0.01)              // horizon = mid
        #expect(abs(c.y(forAltitude: -c.domainTop, height: h) - 100) < 0.01)  // bottom
        #expect(abs(c.horizonY(height: h) - 50) < 0.01)
    }

    @Test("X mapping spans the day; time labels land at quarter widths")
    func xMapping() {
        let start = Calendar(identifier: .gregorian).startOfDay(for: utcDate(2025, 6, 21, 12))
        let noon = start.addingTimeInterval(12 * 3600)
        let c = SunDayCurve.build(date: noon, altitudeAt: synthetic(peak: 40, start: start))
        let w: CGFloat = 200
        #expect(abs(c.x(forT: 0, width: w) - 0) < 0.01)
        #expect(abs(c.x(forT: 0.5, width: w) - 100) < 0.01)
        #expect(abs(c.x(forT: 1, width: w) - 200) < 0.01)
    }

    @Test("Marker sits at the reference time's day fraction and altitude")
    func marker() {
        let start = Calendar(identifier: .gregorian).startOfDay(for: utcDate(2025, 6, 21, 0))
        let f = synthetic(peak: 70, start: start)
        let at6pm = start.addingTimeInterval(18 * 3600)
        let c = SunDayCurve.build(date: at6pm, altitudeAt: f)
        #expect(abs(c.markerT - 0.75) < 1e-6)            // 18:00 → ¾ of the day
        #expect(abs(c.markerAltitude - f(at6pm)) < 1e-9)  // 6pm altitude (=0 for a cosine day)
    }

    @Test("Real solar data: a summer day peaks above the horizon")
    func realSun() {
        let lat = 37.7749, lon = -122.4194
        let noon = utcDate(2025, 6, 21, 20)   // ~13:00 PDT
        let c = SunDayCurve.build(date: noon) {
            SolarCalculator.sunPosition(latitude: lat, longitude: lon, date: $0).altitude
        }
        #expect(c.samples.count == SunDayCurve.sampleCount + 1)
        #expect(c.domainTop > 30)                         // SF summer sun is high
        #expect(c.samples.contains { $0.altitude > 0 })   // sun is up part of the day
        #expect(c.samples.contains { $0.altitude < 0 })   // and down part of the day
    }
}
