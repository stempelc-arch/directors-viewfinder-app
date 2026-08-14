//
//  MoonCalculatorTests.swift
//  DirectorsViewfinderTests
//
//  Verifies the lunar phase classifier, illumination model, and position
//  invariants. The Meeus position is accurate to ~0.3°, so position tests
//  assert physical bounds rather than exact arc-minutes.
//

import Testing
import Foundation
@testable import DirectorsViewfinder

private func utcDate(_ y: Int, _ mo: Int, _ d: Int, _ h: Int = 0, _ min: Int = 0) -> Date {
    var c = DateComponents()
    c.year = y; c.month = mo; c.day = d; c.hour = h; c.minute = min
    c.timeZone = TimeZone(identifier: "UTC")
    return Calendar(identifier: .gregorian).date(from: c)!
}

@Suite("MoonData – phase classification")
struct MoonPhaseTests {

    @Test("Phase label matches the moon's age in days",
          arguments: [
            (0.5,  "New Moon"),
            (4.0,  "Waxing Crescent"),
            (8.0,  "First Quarter"),
            (11.0, "Waxing Gibbous"),
            (15.0, "Full Moon"),
            (19.0, "Waning Gibbous"),
            (23.0, "Last Quarter"),
            (27.0, "Waning Crescent"),
          ])
    func phaseLabels(age: Double, expected: String) {
        let m = MoonData(azimuth: 0, altitude: 0, illumination: 0, agedays: age)
        #expect(m.phaseLabel == expected)
    }

    @Test("Every age has a non-empty phase icon")
    func phaseIconsPresent() {
        for age in stride(from: 0.0, to: 29.5, by: 1.0) {
            let m = MoonData(azimuth: 0, altitude: 0, illumination: 0, agedays: age)
            #expect(!m.phaseIcon.isEmpty)
        }
    }

    @Test("Phase sprite index maps phase → the 0…8 strip (waning…full…waxing)")
    func phaseSpriteIndex() {
        // Full moon → centre sprite, regardless of waxing flag.
        #expect(MoonData(azimuth: 0, altitude: 0, illumination: 1.0, agedays: 14.77).phaseSpriteIndex == 4)
        // Waxing (agedays < 14.77) → right half (5…8) as illumination drops.
        #expect(MoonData(azimuth: 0, altitude: 0, illumination: 0.25, agedays: 6).phaseSpriteIndex == 7)
        #expect(MoonData(azimuth: 0, altitude: 0, illumination: 0.0, agedays: 1).phaseSpriteIndex == 8)
        // Waning (agedays ≥ 14.77) → left half (0…3).
        #expect(MoonData(azimuth: 0, altitude: 0, illumination: 0.25, agedays: 23).phaseSpriteIndex == 1)
        #expect(MoonData(azimuth: 0, altitude: 0, illumination: 0.0, agedays: 28).phaseSpriteIndex == 0)
    }

    @Test("Every age yields a sprite index within 0…8")
    func phaseSpriteIndexBounded() {
        for age in stride(from: 0.0, to: 29.5, by: 0.5) {
            // Approximate the real illumination for this age so the pairing is realistic.
            let illum = (1 - cos(age / 29.530588853 * 2 * .pi)) / 2
            let idx = MoonData(azimuth: 0, altitude: 0, illumination: illum, agedays: age).phaseSpriteIndex
            #expect((0...8).contains(idx))
        }
    }

    @Test("isAboveHorizon respects the refraction threshold")
    func aboveHorizonThreshold() {
        #expect(MoonData(azimuth: 0, altitude: 10, illumination: 0, agedays: 0).isAboveHorizon)
        #expect(!MoonData(azimuth: 0, altitude: -5, illumination: 0, agedays: 0).isAboveHorizon)
        // Just above the -0.567° limb threshold → still up.
        #expect(MoonData(azimuth: 0, altitude: -0.5, illumination: 0, agedays: 0).isAboveHorizon)
    }
}

@Suite("MoonCalculator – illumination & position")
struct MoonComputeTests {

    @Test("Illumination is full (~1.0) near a known full moon")
    func fullMoonIllumination() {
        // 2025-01-13 was a full moon (~22:27 UTC).
        let data = MoonCalculator.compute(latitude: 40, longitude: 0, date: utcDate(2025, 1, 13, 22))
        #expect(data.illumination > 0.97)
    }

    @Test("Illumination is near zero close to a new moon")
    func newMoonIllumination() {
        // 2025-01-29 was a new moon (~12:36 UTC).
        let data = MoonCalculator.compute(latitude: 40, longitude: 0, date: utcDate(2025, 1, 29, 12, 36))
        #expect(data.illumination < 0.05)
    }

    @Test("Illuminated fraction always sits within 0…1")
    func illuminationBounded() {
        for day in stride(from: 1, through: 28, by: 1) {
            let data = MoonCalculator.compute(latitude: 40, longitude: 0, date: utcDate(2025, 1, day))
            #expect(data.illumination >= 0 && data.illumination <= 1)
            #expect(data.agedays >= 0 && data.agedays < 29.6)
        }
    }

    @Test("Azimuth always within 0–360°")
    func azimuthInRange() {
        for hour in stride(from: 0, to: 24, by: 4) {
            let data = MoonCalculator.compute(latitude: 51.5, longitude: -0.13, date: utcDate(2025, 6, 1, hour))
            #expect(data.azimuth >= 0 && data.azimuth <= 360)
        }
    }

    @Test("Altitude stays within the physical −90…90° range")
    func altitudeInRange() {
        for hour in stride(from: 0, to: 24, by: 3) {
            let data = MoonCalculator.compute(latitude: -33.87, longitude: 151.21, date: utcDate(2025, 9, 10, hour))
            #expect(data.altitude >= -90 && data.altitude <= 90)
        }
    }
}

@Suite("Capture – moon data")
struct CaptureMoonDataTests {

    @Test("No coordinates → no moon data")
    func noCoordsNoMoon() {
        let cap = Capture(originalFilename: "a.jpg")
        #expect(cap.moonData == nil)
    }

    @Test("With coordinates → moon matches a direct MoonCalculator call at the same instant")
    func moonMatchesCalculator() {
        let when = utcDate(2025, 1, 13, 22)   // known full moon
        let cap = Capture(createdAt: when, originalFilename: "a.jpg",
                          latitude: 40, longitude: 0)
        let moon = cap.moonData
        #expect(moon != nil)
        let direct = MoonCalculator.compute(latitude: 40, longitude: 0, date: when)
        #expect(moon == direct)
        #expect((moon?.illumination ?? 0) > 0.97)
    }

    @Test("celestialDate prefers the sun-finder target time over capture time")
    func celestialDatePrefersSunFinder() {
        let capTime    = utcDate(2025, 1, 13, 22)
        let plannedTime = utcDate(2025, 1, 29, 12)   // a different night (new moon)
        let cap = Capture(createdAt: capTime, originalFilename: "a.jpg",
                          latitude: 40, longitude: 0)
        cap.sunFinderDate = plannedTime
        #expect(cap.celestialDate == plannedTime)
        // Moon is computed for the planned time, not the capture time.
        #expect((cap.moonData?.illumination ?? 1) < 0.05)
    }
}
