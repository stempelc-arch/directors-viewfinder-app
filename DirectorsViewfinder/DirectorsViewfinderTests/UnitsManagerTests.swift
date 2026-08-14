//
//  UnitsManagerTests.swift
//  DirectorsViewfinderTests
//
//  Verifies metric/imperial formatting. UnitsManager reads its mode from
//  UserDefaults, so each test sets the key explicitly and refreshes.
//

import Testing
import Foundation
@testable import DirectorsViewfinder

@MainActor
@Suite("UnitsManager formatting")
struct UnitsManagerTests {

    private func manager(metric: Bool) -> UnitsManager {
        UserDefaults.standard.set(metric ? "metric" : "imperial", forKey: "units_system")
        let m = UnitsManager()
        m.refresh()
        return m
    }

    @Test("Metric distance shows metres with the requested precision")
    func metricDistance() {
        let m = manager(metric: true)
        #expect(m.formatDistance(1.5) == "1.50m")
        #expect(m.formatDistance(1.5, decimals: 1) == "1.5m")
    }

    @Test("Imperial distance converts metres to feet")
    func imperialDistance() {
        let m = manager(metric: false)
        // 1.5 m → 4.92 ft → "4.9ft"
        #expect(m.formatDistance(1.5) == "4.9ft")
    }

    @Test("Weight switches kg ↔ lb")
    func weight() {
        #expect(manager(metric: true).formatWeight(1.2) == "1.2kg")
        // 1.2 kg → 2.6455 lb → "2.6lb"
        #expect(manager(metric: false).formatWeight(1.2) == "2.6lb")
    }

    @Test("Length switches mm ↔ inches")
    func length() {
        #expect(manager(metric: true).formatLength(120) == "120mm")
        // 120 mm → 4.72" → "4.7\""
        #expect(manager(metric: false).formatLength(120) == "4.7\"")
    }

    @Test("Image circle is always millimetres regardless of mode")
    func imageCircleAlwaysMM() {
        let metric = manager(metric: true).formatImageCircle(46.3)
        let imperial = manager(metric: false).formatImageCircle(46.3)
        #expect(metric == imperial)
        #expect(metric.contains("46.3mm"))
    }

    @Test("Unit labels reflect the active system")
    func unitLabels() {
        let m = manager(metric: true)
        #expect(m.distanceUnit == "m")
        #expect(m.weightUnit == "kg")
        let i = manager(metric: false)
        #expect(i.distanceUnit == "ft")
        #expect(i.lengthUnit == "in")
    }
}
