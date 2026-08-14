//
//  SlateDayNightTests.swift
//  DirectorsViewfinderTests
//
//  Locks the slate sheet's Int/Ext + Day/Night wiring: the auto (sun-finder)
//  day/night resolution, the solar-phase → slate-option mapping, and the
//  ReviewPayload hand-off that keeps the viewfinder slate and Review agreeing.
//

import Testing
import Foundation
import UIKit
@testable import DirectorsViewfinder

@Suite("Slate Day/Night")
struct SlateDayNightTests {

    // MARK: - Effective value resolution (explicit pick vs sun-finder auto)

    @Test func explicitPickWinsOverAuto() {
        #expect(SlateChipSheet.effectiveDayNight(selected: "NIGHT", auto: "DAY") == "NIGHT")
    }

    @Test func emptyPickFallsBackToAuto() {
        #expect(SlateChipSheet.effectiveDayNight(selected: "", auto: "MAGIC HOUR") == "MAGIC HOUR")
    }

    @Test func bothEmptyStaysEmpty() {
        #expect(SlateChipSheet.effectiveDayNight(selected: "", auto: "").isEmpty)
    }

    // MARK: - Solar phase → slate TIME option (the auto value's vocabulary)

    @Test func phaseMapsToSlateOptions() {
        #expect(ReviewView.timeOfDay(for: .day) == "DAY")
        #expect(ReviewView.timeOfDay(for: .goldenHour) == "MAGIC HOUR")
        #expect(ReviewView.timeOfDay(for: .blueHour) == "MAGIC HOUR")
        #expect(ReviewView.timeOfDay(for: .night) == "NIGHT")
        #expect(ReviewView.timeOfDay(for: .civilTwilight) == "NIGHT")
    }

    /// The auto value composed end-to-end (SolarCalculator → timeOfDay) lands
    /// on DAY at local noon and NIGHT at local midnight — San Francisco,
    /// fixed summer date.
    @Test func autoValueTracksTheSun() {
        let sf = (lat: 37.7749, lon: -122.4194)
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        let noon = cal.date(from: DateComponents(year: 2026, month: 6, day: 21, hour: 12))!
        let midnight = cal.date(from: DateComponents(year: 2026, month: 6, day: 21, hour: 0))!

        let noonPhase = SolarCalculator.compute(latitude: sf.lat, longitude: sf.lon, date: noon).solarPhase
        let midnightPhase = SolarCalculator.compute(latitude: sf.lat, longitude: sf.lon, date: midnight).solarPhase
        #expect(ReviewView.timeOfDay(for: noonPhase) == "DAY")
        #expect(ReviewView.timeOfDay(for: midnightPhase) == "NIGHT")
    }

    // MARK: - ReviewPayload hand-off

    /// An explicit slate-sheet day/night rides the payload; empty means
    /// "let Review auto-fill". New fields default empty so existing
    /// call sites are unaffected.
    @Test func payloadCarriesSlateFields() {
        var payload = ReviewPayload(
            image: UIImage(), originalFilename: "x", lens: nil,
            focalLengthMM: 35, config: .default,
            latitude: nil, longitude: nil, headingDeg: nil
        )
        #expect(payload.slateIntExt.isEmpty)
        #expect(payload.slateDayNight.isEmpty)
        #expect(payload.slateMovement.isEmpty)

        payload.slateIntExt = "INT"
        payload.slateDayNight = "NIGHT"
        payload.slateMovement = "Dolly In"
        #expect(payload.slateIntExt == "INT")
        #expect(payload.slateDayNight == "NIGHT")
        #expect(payload.slateMovement == "Dolly In")
    }

    /// Without GPS + sun-finder date, Review's auto-fill yields empty — so an
    /// unset slate stays unset rather than inventing a value.
    @Test func reviewAutoFillNeedsSunFinderContext() {
        let noContext = ReviewPayload(
            image: UIImage(), originalFilename: "x", lens: nil,
            focalLengthMM: 35, config: .default,
            latitude: nil, longitude: nil, headingDeg: nil
        )
        #expect(ReviewView.initialTimeOfDay(for: noContext).isEmpty)

        let withContext = ReviewPayload(
            image: UIImage(), originalFilename: "x", lens: nil,
            focalLengthMM: 35, config: .default,
            latitude: 37.7749, longitude: -122.4194, headingDeg: nil,
            sunFinderDate: Date(timeIntervalSince1970: 1_782_500_000) // fixed instant
        )
        #expect(!ReviewView.initialTimeOfDay(for: withContext).isEmpty)
    }
}

// MARK: - SlateCounter (shared scene/shot stepping math)

@Suite("Slate counters")
struct SlateCounterTests {

    @Test func shotAdvancesBase26() {
        #expect(SlateCounter.advanceShot("") == "A")
        #expect(SlateCounter.advanceShot("A") == "B")
        #expect(SlateCounter.advanceShot("Z") == "AA")
        #expect(SlateCounter.advanceShot("AA") == "AB")
        #expect(SlateCounter.advanceShot("AZ") == "BA")
        // Lowercase input normalizes
        #expect(SlateCounter.advanceShot("b") == "C")
    }

    @Test func shotDecrementsWithFloorAtA() {
        #expect(SlateCounter.decrementShot("B") == "A")
        #expect(SlateCounter.decrementShot("A") == "A")
        #expect(SlateCounter.decrementShot("AA") == "Z")
        #expect(SlateCounter.decrementShot("BA") == "AZ")
        #expect(SlateCounter.decrementShot("").isEmpty)
    }

    @Test func shotRoundTripsThroughTheZBoundary() {
        // decrement(advance(x)) == x across the rollover
        for shot in ["A", "Z", "AA", "AZ", "ZZ"] {
            #expect(SlateCounter.decrementShot(SlateCounter.advanceShot(shot)) == shot)
        }
    }

    @Test func sceneStepsNumericallyWithFloorAtOne() {
        #expect(SlateCounter.advanceScene("") == "1")
        #expect(SlateCounter.advanceScene("12") == "13")
        #expect(SlateCounter.decrementScene("13") == "12")
        #expect(SlateCounter.decrementScene("1") == "1")
        #expect(SlateCounter.decrementScene("") == "1")
    }
}
