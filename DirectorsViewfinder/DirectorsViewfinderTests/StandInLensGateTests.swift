//
//  StandInLensGateTests.swift
//  DirectorsViewfinderTests
//
//  Locks the Stand In lens-compatibility gate: which lenses are blocked while
//  Stand In is active, the analytic zoom floor, and the warning composition.
//

import Testing
import Foundation
@testable import DirectorsViewfinder

@Suite("Stand In lens gate")
struct StandInLensGateTests {

    /// Thin-lens HFOV for a Super-35-ish 24.9mm-wide sensor — exactly the
    /// tan(hfov/2) = C/focal form the gate's analytic floor assumes.
    private func hfov(_ focal: Double) -> Double {
        2 * atan(24.9 / (2 * focal)) * 180 / .pi
    }
    private let arHFOV = 68.0

    @Test func compatibilityThreshold() {
        #expect(StandInLensGate.isCompatible(cinemaHFOVDeg: 60, arHFOVDeg: arHFOV))
        #expect(StandInLensGate.isCompatible(cinemaHFOVDeg: 68, arHFOVDeg: arHFOV))
        #expect(!StandInLensGate.isCompatible(cinemaHFOVDeg: 80, arHFOVDeg: arHFOV))
    }

    @Test func incompatibleListsOnlyTooWideFocals() {
        // 68° AR camera on this sensor: boundary focal ≈ 18.4mm.
        let focals: [Double] = [14, 18, 25, 35, 50, 85]
        let bad = StandInLensGate.incompatible(focals: focals, arHFOVDeg: arHFOV, hfovDeg: hfov)
        #expect(bad == [14, 18])
    }

    @Test func nearestCompatiblePrefersClosestUsableFocal() {
        let focals: [Double] = [14, 18, 25, 35, 50]
        let snap = StandInLensGate.nearestCompatible(to: 14, in: focals,
                                                     arHFOVDeg: arHFOV, hfovDeg: hfov)
        #expect(snap == 25)
        // No compatible focal at all → nil (Stand In must shut off).
        #expect(StandInLensGate.nearestCompatible(to: 14, in: [14, 18],
                                                  arHFOVDeg: arHFOV, hfovDeg: hfov) == nil)
    }

    @Test func minCompatibleFocalSitsJustInsideTheBoundary() {
        let minF = StandInLensGate.minCompatibleFocalMM(sampleFocalMM: 35,
                                                        sampleHFOVDeg: hfov(35),
                                                        arHFOVDeg: arHFOV)
        // The derived floor itself must be compatible…
        #expect(StandInLensGate.isCompatible(cinemaHFOVDeg: hfov(minF), arHFOVDeg: arHFOV))
        // …and tight against the boundary (2% wider is already blocked).
        #expect(!StandInLensGate.isCompatible(cinemaHFOVDeg: hfov(minF * 0.98), arHFOVDeg: arHFOV))
    }

    @Test func minCompatibleFocalIsSampleInvariant() {
        // The floor is a property of format/aspect/squeeze, not of which focal
        // was used to probe the HFOV curve.
        let a = StandInLensGate.minCompatibleFocalMM(sampleFocalMM: 20,
                                                     sampleHFOVDeg: hfov(20), arHFOVDeg: arHFOV)
        let b = StandInLensGate.minCompatibleFocalMM(sampleFocalMM: 85,
                                                     sampleHFOVDeg: hfov(85), arHFOVDeg: arHFOV)
        #expect(abs(a - b) < 0.01)
    }

    @Test func realFOVEngineFocalsGate() {
        // Sanity against the real FOV math (ALEXA Mini LF, first format):
        // a 12mm frames far wider than a 68° AR camera; a 50mm fits; and the
        // analytic floor derived from a 35mm probe is itself compatible.
        let cam = CinemaLibrary.all.first { $0.id == "alexaminilf" }!
        let fmt = cam.formats[0]
        func realHFOV(_ f: Double) -> Double {
            FOVEngine.cinemaCameraHFOV(format: fmt, focalLengthMM: f, aspectRatio: .standard)
        }
        #expect(!StandInLensGate.isCompatible(cinemaHFOVDeg: realHFOV(12), arHFOVDeg: arHFOV))
        #expect(StandInLensGate.isCompatible(cinemaHFOVDeg: realHFOV(50), arHFOVDeg: arHFOV))
        let minF = StandInLensGate.minCompatibleFocalMM(sampleFocalMM: 35,
                                                        sampleHFOVDeg: realHFOV(35),
                                                        arHFOVDeg: arHFOV)
        #expect(StandInLensGate.isCompatible(cinemaHFOVDeg: realHFOV(minF), arHFOVDeg: arHFOV))
    }

    @Test func warningLinesComposition() {
        let lines = StandInLensGate.enableWarningLines(incompatibleMM: [14, 18],
                                                       snappedToMM: 25,
                                                       lutActive: true)
        #expect(lines.count == 3)
        #expect(lines[0].contains("14mm, 18mm"))
        #expect(lines[1].contains("25mm"))
        #expect(lines[2].lowercased().contains("lut"))
    }

    @Test func warningLinesEmptyWhenNothingToSay() {
        #expect(StandInLensGate.enableWarningLines(incompatibleMM: [], lutActive: false).isEmpty)
    }

    @Test func warningLinesZoomClamp() {
        let lines = StandInLensGate.enableWarningLines(incompatibleMM: [],
                                                       zoomFloorMM: 21.3,
                                                       zoomTeleMM: 100,
                                                       lutActive: false)
        #expect(lines.count == 1)
        #expect(lines[0].contains("21–100mm"))
    }

    @Test func blockedLensMessageTellsUserHowToUnblock() {
        #expect(StandInLensGate.blockedLensMessage.lowercased().contains("disable stand in"))
    }
}
