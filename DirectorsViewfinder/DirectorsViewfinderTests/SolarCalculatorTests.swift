//
//  SolarCalculatorTests.swift
//  DirectorsViewfinderTests
//
//  Verifies the solar-phase classifier, shadow geometry, and the USNO sun
//  position against physical invariants (sun high near local noon, low/negative
//  at night, azimuth in range). Astronomical algorithms carry tolerance, so the
//  position tests assert bounds rather than exact arc-minutes.
//

import Testing
import Foundation
@testable import DirectorsViewfinder

private func utcDate(_ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ min: Int = 0) -> Date {
    var c = DateComponents()
    c.year = y; c.month = mo; c.day = d; c.hour = h; c.minute = min
    c.timeZone = TimeZone(identifier: "UTC")
    return Calendar(identifier: .gregorian).date(from: c)!
}

@Suite("SolarPhase classification")
struct SolarPhaseTests {

    @Test("Altitude boundaries map to the expected phase",
          arguments: [
            (-30.0, SolarPhase.night),
            (-15.0, .astronomicalTwilight),
            (-9.0,  .nauticalTwilight),
            (-5.0,  .civilTwilight),
            (-2.0,  .blueHour),
            (3.0,   .goldenHour),
            (45.0,  .day),
          ])
    func phaseBoundaries(altitude: Double, expected: SolarPhase) {
        #expect(SolarPhase.from(altitude: altitude) == expected)
    }

    @Test("Exact boundary at 0° is golden hour, not blue hour")
    func zeroIsGolden() {
        #expect(SolarPhase.from(altitude: 0) == .goldenHour)
    }

    @Test("Every phase has a non-empty SF Symbol icon name")
    func everyPhaseHasIcon() {
        for phase in SolarPhase.allCases {
            #expect(!phase.icon.isEmpty)
        }
    }
}

@Suite("SolarCalculator – position invariants")
struct SunPositionTests {

    @Test("Sun is well above the horizon near local solar noon (London, summer)")
    func sunHighAtNoon() {
        // London ~51.5°N, 0°W, summer solstice, ~12:00 UTC ≈ local solar noon.
        let date = utcDate(2025, 6, 21, 12)
        let (az, alt) = SolarCalculator.sunPosition(latitude: 51.5, longitude: -0.13, date: date)
        #expect(alt > 50)               // high summer sun
        #expect(az > 90 && az < 270)    // southerly bearing in N hemisphere
    }

    @Test("Sun is below the horizon at local midnight")
    func sunBelowAtMidnight() {
        let date = utcDate(2025, 6, 21, 0) // ~midnight UTC over London
        let (_, alt) = SolarCalculator.sunPosition(latitude: 51.5, longitude: -0.13, date: date)
        #expect(alt < 0)
    }

    @Test("Azimuth is always within 0–360°")
    func azimuthInRange() {
        for hour in stride(from: 0, to: 24, by: 3) {
            let date = utcDate(2025, 3, 20, hour)
            let (az, _) = SolarCalculator.sunPosition(latitude: 40.7, longitude: -74, date: date)
            #expect(az >= 0 && az <= 360)
        }
    }

    @Test("Southern hemisphere noon sun bears north")
    func southernHemisphereBearsNorth() {
        // Sydney ~ -33.87°, 151°E. Local noon ≈ 02:00 UTC.
        let date = utcDate(2025, 12, 21, 2)
        let (az, alt) = SolarCalculator.sunPosition(latitude: -33.87, longitude: 151.21, date: date)
        #expect(alt > 50)
        // Northerly bearing: near 0/360.
        #expect(az < 90 || az > 270)
    }
}

@Suite("SolarCalculator – compute()")
struct SunDataTests {

    @Test("Shadow azimuth is opposite the sun (180° away, mod 360)")
    func shadowOppositeSun() {
        let date = utcDate(2025, 6, 21, 12)
        let data = SolarCalculator.compute(latitude: 51.5, longitude: -0.13, date: date)
        let diff = abs((data.azimuth - data.shadowAzimuth).truncatingRemainder(dividingBy: 360))
        #expect(abs(diff - 180) < 0.001 || abs(diff - 180) > 359.999)
    }

    @Test("Shadow length is finite & positive when the sun is up, nil when down")
    func shadowLengthBehaviour() {
        let day = SolarCalculator.compute(latitude: 51.5, longitude: -0.13, date: utcDate(2025, 6, 21, 12))
        #expect((day.shadowLengthFactor ?? -1) > 0)

        let night = SolarCalculator.compute(latitude: 51.5, longitude: -0.13, date: utcDate(2025, 6, 21, 0))
        #expect(night.shadowLengthFactor == nil)
    }

    @Test("phase string round-trips through solarPhase")
    func phaseRoundTrips() {
        let data = SolarCalculator.compute(latitude: 51.5, longitude: -0.13, date: utcDate(2025, 6, 21, 12))
        #expect(data.solarPhase.rawValue == data.phase)
    }

    @Test("SunData encodes & decodes losslessly (Codable)")
    func codableRoundTrip() throws {
        let data = SolarCalculator.compute(latitude: 34, longitude: -118, date: utcDate(2025, 9, 1, 20))
        let encoded = try JSONEncoder().encode(data)
        let decoded = try JSONDecoder().decode(SunData.self, from: encoded)
        #expect(decoded == data)
    }
}
