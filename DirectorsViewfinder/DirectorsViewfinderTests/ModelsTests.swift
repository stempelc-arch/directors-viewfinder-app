//
//  ModelsTests.swift
//  DirectorsViewfinderTests
//
//  Verifies the pure logic on the SwiftData models — computed properties and
//  value round-trips that don't require a ModelContext: sensor geometry, lens
//  aperture stops, project enum storage, capture↔SunData round-trip, and the
//  live-scope mode cycle.
//

import Testing
import Foundation
@testable import DirectorsViewfinder

@Suite("CameraBody – sensor geometry")
struct CameraBodyTests {

    @Test("Sensor diagonal is the hypotenuse of width × height")
    func sensorDiagonal() {
        let body = CameraBody(name: "Test", manufacturer: "T",
                              sensorWidthPx: 4096, sensorHeightPx: 2160,
                              sensorWidthMM: 36, sensorHeightMM: 24)
        // √(36² + 24²) = √(1296+576) = √1872 = 43.27
        #expect(abs(body.sensorDiagonalMM - 43.267) < 0.01)
    }
}

@Suite("Lens – apertures & zoom")
struct LensTests {

    @Test("apertureStops covers only full stops within the lens range")
    func apertureStopsWithinRange() {
        let lens = Lens(name: "50", manufacturer: "T", focalLengthMM: 50,
                        maxAperture: 2.0, minAperture: 16)
        let stops = lens.apertureStops
        #expect(stops.first == 2.0)
        #expect(stops.last == 16.0)
        #expect(!stops.contains(1.4))   // wider than maxAperture → excluded
        #expect(!stops.contains(22.0))  // narrower than minAperture → excluded
        #expect(stops.contains(5.6))
    }

    @Test("A prime lens is not a zoom")
    func primeIsNotZoom() {
        let prime = Lens(name: "85", manufacturer: "T", focalLengthMM: 85,
                         maxAperture: 1.4, minAperture: 16)
        #expect(!prime.isZoom)
    }

    @Test("A lens with both zoom ends set is a zoom")
    func zoomDetection() {
        let zoom = Lens(name: "24-70", manufacturer: "T", focalLengthMM: 24,
                        maxAperture: 2.8, minAperture: 22,
                        zoomWideEndMM: 24, zoomTeleEndMM: 70)
        #expect(zoom.isZoom)
    }

    @Test("Default lens is spherical with 1.0 squeeze")
    func defaultSpherical() {
        let lens = Lens(name: "35", manufacturer: "T", focalLengthMM: 35,
                        maxAperture: 2, minAperture: 16)
        #expect(!lens.isAnamorphic)
        #expect(lens.anamorphicSqueeze == 1.0)
    }
}

@Suite("Project – scope color space storage")
struct ProjectTests {

    @Test("scopeColorSpace getter decodes the raw string")
    func scopeColorSpaceGet() {
        let p = Project(name: "P", scopeColorSpace: .dciP3)
        #expect(p.scopeColorSpace == .dciP3)
        #expect(p.scopeColorSpaceRaw == "dciP3")
    }

    @Test("scopeColorSpace setter writes the raw string")
    func scopeColorSpaceSet() {
        let p = Project(name: "P")
        p.scopeColorSpace = .rec2020
        #expect(p.scopeColorSpaceRaw == "rec2020")
    }

    @Test("An unknown raw value falls back to Rec.709")
    func unknownRawFallsBack() {
        let p = Project(name: "P")
        p.scopeColorSpaceRaw = "garbage"
        #expect(p.scopeColorSpace == .rec709)
    }

    @Test("Default aspect ratio is 1.85")
    func defaultAspect() {
        #expect(Project(name: "P").aspectRatioID == "1.85")
    }
}

@Suite("Capture ↔ SunData round-trip")
struct CaptureSunDataTests {

    @Test("applySunData then sunData reproduces the original values")
    func roundTrip() {
        let rise = Date(timeIntervalSince1970: 1_700_000_000)
        let sun = SunData(azimuth: 135, altitude: 22, phase: SolarPhase.goldenHour.rawValue,
                          shadowAzimuth: 315, shadowLengthFactor: 2.4,
                          sunriseAzimuth: 70, sunsetAzimuth: 290,
                          sunriseTime: rise, sunsetTime: nil, solarNoonTime: nil)
        let cap = Capture(originalFilename: "f.jpg")
        cap.applySunData(sun)
        let restored = cap.sunData
        #expect(restored != nil)
        #expect(restored?.azimuth == 135)
        #expect(restored?.altitude == 22)
        #expect(restored?.shadowAzimuth == 315)
        #expect(restored?.shadowLengthFactor == 2.4)
        #expect(restored?.sunriseTime == rise)
    }

    @Test("A capture with no sun fields returns nil sunData")
    func noSunDataIsNil() {
        let cap = Capture(originalFilename: "f.jpg")
        #expect(cap.sunData == nil)
    }

    @Test("Initializing a Capture with SunData stamps the fields")
    func initWithSunData() {
        let cap = Capture(originalFilename: "f.jpg", sunData: .placeholder)
        #expect(cap.sunAzimuth == SunData.placeholder.azimuth)
        #expect(cap.sunData != nil)
    }
}

@Suite("LiveScopeMode cycle")
struct LiveScopeModeTests {

    @Test("next() cycles off → histogram → waveform → vectorscope → off")
    func cycleOrder() {
        #expect(LiveScopeMode.off.next() == .histogram)
        #expect(LiveScopeMode.histogram.next() == .waveform)
        #expect(LiveScopeMode.waveform.next() == .vectorscope)
        #expect(LiveScopeMode.vectorscope.next() == .off)
    }

    @Test("Four next() calls return to the starting mode")
    func fullCycleReturns() {
        var mode = LiveScopeMode.off
        for _ in 0..<4 { mode = mode.next() }
        #expect(mode == .off)
    }

    @Test("Every mode exposes a non-empty icon name")
    func iconsPresent() {
        for mode in [LiveScopeMode.off, .histogram, .waveform, .vectorscope] {
            #expect(!mode.iconName.isEmpty)
        }
    }
}
