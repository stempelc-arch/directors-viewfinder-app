//
//  CaptureSkyMapTests.swift
//  DirectorsViewfinderTests
//
//  Locks the PURE geometry/model layer of the capture sun/moon map
//  (`SkyMapModel`) — no MapKit / no network. Covers: azimuth→screen mapping,
//  sun shadow arrows (sunrise→sunset, key endpoints), moon-track selection,
//  the sun-finder SIMULATED-time integration, and the FOV cone derivation.
//

import Testing
import Foundation
import CoreGraphics
@testable import DirectorsViewfinder

@Suite("SkyMapModel – capture sun/moon map geometry")
struct CaptureSkyMapTests {

    // SF; deterministic location for the solar/lunar math.
    private let lat = 37.7749
    private let lon = -122.4194

    private func utcDate(_ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ mi: Int = 0) -> Date {
        var c = DateComponents()
        c.year = y; c.month = mo; c.day = d; c.hour = h; c.minute = mi
        c.timeZone = TimeZone(identifier: "UTC")
        return Calendar(identifier: .gregorian).date(from: c)!
    }

    /// A daytime sun capture at SF on the summer solstice (sun well above horizon).
    private func sunCapture(at date: Date) -> Capture {
        let sun = SolarCalculator.compute(latitude: lat, longitude: lon, date: date)
        let cap = Capture(createdAt: date, originalFilename: "a.heic",
                          latitude: lat, longitude: lon, headingDeg: 90)
        cap.applySunData(sun)
        cap.capturedSunHeadingDeg = 120
        cap.capturedHFOVDeg = 40
        cap.skyBody = "sun"
        return cap
    }

    // MARK: - Geometry

    @Test("azimuthToUnitVector maps north-up: 0→up, 90→right, 180→down, 270→left")
    func unitVectors() {
        let up    = SkyMapModel.azimuthToUnitVector(0)
        let right = SkyMapModel.azimuthToUnitVector(90)
        let down  = SkyMapModel.azimuthToUnitVector(180)
        let left  = SkyMapModel.azimuthToUnitVector(270)
        #expect(abs(up.x) < 1e-9 && abs(up.y - (-1)) < 1e-9)
        #expect(abs(right.x - 1) < 1e-9 && abs(right.y) < 1e-9)
        #expect(abs(down.x) < 1e-9 && abs(down.y - 1) < 1e-9)
        #expect(abs(left.x - (-1)) < 1e-9 && abs(left.y) < 1e-9)
    }

    @Test("point() offsets from centre along the azimuth")
    func pointOffset() {
        let c = CGPoint(x: 100, y: 100)
        let p = SkyMapModel.point(from: c, azimuthDeg: 90, radius: 50)
        #expect(abs(p.x - 150) < 1e-6 && abs(p.y - 100) < 1e-6)
    }

    @Test("shadowAzimuth is opposite the sun, wrapped to 0..360")
    func shadow() {
        #expect(abs(SkyMapModel.shadowAzimuth(forSun: 90) - 270) < 1e-9)
        #expect(abs(SkyMapModel.shadowAzimuth(forSun: 200) - 20) < 1e-9)
    }

    // MARK: - Sun mode

    @Test("Sun mode: arrows span sunrise→sunset with key endpoints flagged")
    func sunWindow() throws {
        let date = utcDate(2025, 6, 21, 19)   // ~noon local PDT
        let model = try #require(SkyMapModel.build(for: sunCapture(at: date)))
        #expect(model.mode == .sun)

        let samples = model.hourlySamples
        #expect(samples.count >= 3)
        // Exactly the first and last are key (sunrise/sunset); the interior hours are not.
        #expect(samples.first?.isKeyTime == true)
        #expect(samples.last?.isKeyTime == true)
        #expect(samples.dropFirst().dropLast().allSatisfy { !$0.isKeyTime })
        // Monotonic in time.
        #expect(zip(samples, samples.dropFirst()).allSatisfy { $0.time < $1.time })
    }

    @Test("Sun mode: the clock starts at true sunrise and ends at true sunset")
    func keyEndpointsAtHorizon() throws {
        let date = utcDate(2025, 6, 21, 19)
        let model = try #require(SkyMapModel.build(for: sunCapture(at: date)))
        let first = try #require(model.hourlySamples.first)
        let last  = try #require(model.hourlySamples.last)

        // The teal endpoints are the precise horizon crossings — the sun's altitude
        // at those instants is ≈ the refraction-corrected horizon (−0.833°), NOT a
        // rounded whole hour sitting a few degrees up.
        let riseAlt = SolarCalculator.sunPosition(latitude: lat, longitude: lon, date: first.time).altitude
        let setAlt  = SolarCalculator.sunPosition(latitude: lat, longitude: lon, date: last.time).altitude
        #expect(abs(riseAlt - SkyMapModel.horizonAltitude) < 0.1)
        #expect(abs(setAlt  - SkyMapModel.horizonAltitude) < 0.1)
        #expect(first.isKeyTime && last.isKeyTime)

        // Sunrise/sunset are generally NOT on the hour (proves we refined, not rounded).
        let cal = Calendar(identifier: .gregorian)
        #expect(cal.component(.minute, from: first.time) != 0
                || cal.component(.minute, from: last.time) != 0)

        // No whole-hour arrow crowds either teal endpoint.
        for s in model.hourlySamples where !s.isKeyTime {
            #expect(abs(s.time.timeIntervalSince(first.time)) > SkyMapModel.keyTimeSuppressWindow)
            #expect(abs(s.time.timeIntervalSince(last.time))  > SkyMapModel.keyTimeSuppressWindow)
        }
    }

    @Test("Sun mode: each marker sits at the SUN's azimuth (inward arrow = shadow)")
    func sunMarkersAtSunAzimuth() throws {
        let date = utcDate(2025, 6, 21, 19)
        let model = try #require(SkyMapModel.build(for: sunCapture(at: date)))
        for s in model.hourlySamples {
            let sunAz = SolarCalculator.sunPosition(latitude: lat, longitude: lon, date: s.time).azimuth
            #expect(abs(s.azimuth - sunAz) < 1e-6)
        }
    }

    @Test("Sun mode: arrow samples carry longer shadow factors when the sun is low")
    func sunShadowLengthsTrackAltitude() throws {
        let date = utcDate(2025, 6, 21, 19)
        let model = try #require(SkyMapModel.build(for: sunCapture(at: date)))
        let first = try #require(model.hourlySamples.first)
        let highestSun = try #require(model.hourlySamples.max { lhs, rhs in
            let lhsAlt = SolarCalculator.sunPosition(latitude: lat, longitude: lon, date: lhs.time).altitude
            let rhsAlt = SolarCalculator.sunPosition(latitude: lat, longitude: lon, date: rhs.time).altitude
            return lhsAlt < rhsAlt
        })

        let lowSunLength = try #require(first.shadowLengthFactor)
        let highSunLength = try #require(highestSun.shadowLengthFactor)
        #expect(lowSunLength > highSunLength)
    }

    @Test("Sun mode: capture marker exists during the day at the sun's azimuth")
    func sunCaptureArrow() throws {
        let date = utcDate(2025, 6, 21, 19)
        let model = try #require(SkyMapModel.build(for: sunCapture(at: date)))
        let cap = try #require(model.captureSample)
        let sunAz = SolarCalculator.sunPosition(latitude: lat, longitude: lon, date: date).azimuth
        #expect(abs(cap.azimuth - sunAz) < 1e-6)
        #expect(cap.time == date)
    }

    @Test("No non-key hourly arrow sits within the suppression window of the capture arrow")
    func captureArrowHasNoDuplicateHour() throws {
        // Capture at exactly 19:00 UTC coincides with an hourly sample; it must be
        // dropped so the magenta capture arrow doesn't stack on a white hour arrow.
        let date = utcDate(2025, 6, 21, 19)
        let model = try #require(SkyMapModel.build(for: sunCapture(at: date)))
        let cap = try #require(model.captureSample)
        for s in model.hourlySamples where !s.isKeyTime {
            #expect(abs(s.time.timeIntervalSince(cap.time)) > SkyMapModel.captureSuppressWindow)
        }
    }

    // MARK: - Sun-finder simulated-time integration

    @Test("Capture arrow follows the sun-finder SIMULATED time, not createdAt")
    func simulatedTimeDrivesCaptureArrow() throws {
        let captured  = utcDate(2025, 6, 21, 19)   // ~noon local
        let simulated = utcDate(2025, 6, 22, 3)    // ~evening local (golden hour)
        let cap = sunCapture(at: captured)
        cap.sunFinderDate = simulated               // sun finder targeted a later time
        let model = try #require(SkyMapModel.build(for: cap))
        let arrow = try #require(model.captureSample)

        #expect(arrow.time == simulated)
        let simSunAz = SolarCalculator.sunPosition(latitude: lat, longitude: lon, date: simulated).azimuth
        #expect(abs(arrow.azimuth - simSunAz) < 1e-6)

        // …and the simulated geometry actually differs from the capture-time geometry.
        let capSunAz = SolarCalculator.sunPosition(latitude: lat, longitude: lon, date: captured).azimuth
        #expect(abs(arrow.azimuth - capSunAz) > 1)
    }

    // MARK: - Moon mode

    @Test("Moon mode: switches on skyBody and keeps only above-horizon hours, pointing at the moon")
    func moonTrack() throws {
        let date = utcDate(2025, 6, 21, 19)
        let cap = sunCapture(at: date)
        cap.skyBody = "moon"
        let model = try #require(SkyMapModel.build(for: cap))
        #expect(model.mode == .moon)
        #expect(model.title == "Moon Map")
        #expect(!model.hourlySamples.isEmpty)   // moon is up for part of essentially any day

        for s in model.hourlySamples {
            let pos = MoonCalculator.moonPosition(lat: lat, lon: lon, date: s.time)
            // Interior hours are strictly up; the key rise/set endpoints sit ≈ on the
            // horizon (the precise crossing), so allow a hair of slack for all samples.
            #expect(pos.altitude > SkyMapModel.horizonAltitude - 0.2)
            #expect(abs(s.azimuth - pos.azimuth) < 1e-6)          // arrow points at the moon
            #expect(s.shadowLengthFactor == nil)
        }
        #expect(model.hourlySamples.first?.isKeyTime == true)
        #expect(model.hourlySamples.last?.isKeyTime == true)
    }

    // MARK: - FOV cone

    @Test("Cone half-angle is HFOV/2 and heading uses the compass heading (matches Framing)")
    func coneDerivation() throws {
        let model = try #require(SkyMapModel.build(for: sunCapture(at: utcDate(2025, 6, 21, 19))))
        let cone = try #require(model.cone)
        #expect(abs(cone.halfAngleDeg - 20) < 1e-9)          // capturedHFOVDeg 40 → 20
        #expect(abs(cone.headingDeg - 90) < 1e-9)            // headingDeg (compass) wins over capturedSunHeadingDeg
    }

    @Test("Cone angular width tracks the lens HFOV: a long lens draws a narrower cone")
    func coneWidthTracksHFOV() throws {
        let wide = sunCapture(at: utcDate(2025, 6, 21, 19))
        wide.capturedHFOVDeg = 90                            // wide lens
        let tele = sunCapture(at: utcDate(2025, 6, 21, 19))
        tele.capturedHFOVDeg = 12                            // long lens
        let wideCone = try #require(SkyMapModel.build(for: wide)?.cone)
        let teleCone = try #require(SkyMapModel.build(for: tele)?.cone)
        #expect(abs(wideCone.halfAngleDeg - 45) < 1e-9)      // exactly HFOV/2, in real degrees
        #expect(abs(teleCone.halfAngleDeg - 6) < 1e-9)
        #expect(teleCone.halfAngleDeg < wideCone.halfAngleDeg)
    }

    @Test("Cone falls back to the sun-tracker heading when no compass heading")
    func coneHeadingFallback() throws {
        let cap = sunCapture(at: utcDate(2025, 6, 21, 19))
        cap.headingDeg = nil                                 // no compass bearing
        let model = try #require(SkyMapModel.build(for: cap))
        #expect(abs((model.cone?.headingDeg ?? -1) - 120) < 1e-9)   // capturedSunHeadingDeg
    }

    @Test("No cone when HFOV is unknown (legacy capture)")
    func noConeWithoutHFOV() throws {
        let cap = sunCapture(at: utcDate(2025, 6, 21, 19))
        cap.capturedHFOVDeg = 0
        let model = try #require(SkyMapModel.build(for: cap))
        #expect(model.cone == nil)
    }

    // MARK: - Guard

    @Test("No model without a GPS fix")
    func requiresGPS() {
        let cap = Capture(originalFilename: "a.heic")   // no lat/lon
        #expect(SkyMapModel.build(for: cap) == nil)
    }
}
