//
//  ProjectCameraLensTests.swift
//  DirectorsViewfinderTests
//
//  Covers the New Project redesign model logic:
//    • cinemaCameraID resolves against CinemaLibrary (with legacy fallback)
//    • effectiveLenses = selectedLenses, or union-of-sets when none chosen
//    • effectiveLenses de-dupes across sets and sorts by focal length
//    • selectedLenses relationship round-trips through a ModelContext
//

import Testing
import Foundation
import SwiftData
@testable import DirectorsViewfinder

@Suite("Project.resolvedCinemaCamera")
struct ProjectCameraResolutionTests {

    @Test("An exact cinemaCameraID resolves to that CinemaLibrary camera")
    func exactID() {
        let target = CinemaLibrary.all.first { $0.id == "alexa35" }
        #expect(target != nil)
        let p = Project(name: "P", cinemaCameraID: "alexa35")
        #expect(p.resolvedCinemaCamera(bodies: [])?.id == "alexa35")
    }

    @Test("An empty cinemaCameraID with no legacy body resolves to nil")
    func emptyResolvesNil() {
        let p = Project(name: "P")
        #expect(p.resolvedCinemaCamera(bodies: []) == nil)
    }

    @Test("A garbage cinemaCameraID falls through to nil (no legacy body)")
    func garbageID() {
        let p = Project(name: "P", cinemaCameraID: "not-a-real-camera")
        #expect(p.resolvedCinemaCamera(bodies: []) == nil)
    }

    @Test("Legacy cameraBodyID falls back to nearest-sensor CinemaLibrary match")
    func legacyFallback() {
        // A full-frame-ish body should match a large-sensor cinema camera.
        let body = CameraBody(name: "Legacy FF", manufacturer: "X",
                              sensorWidthPx: 1, sensorHeightPx: 1,
                              sensorWidthMM: 36.0, sensorHeightMM: 24.0)
        let p = Project(name: "P", cameraBodyID: body.id)   // no cinemaCameraID
        let resolved = p.resolvedCinemaCamera(bodies: [body])
        #expect(resolved != nil)
        // The match should be a sensible nearest by width (within a few mm).
        if let r = resolved {
            #expect(abs(r.fullSensorWidthMM - 36.0) < 6.0)
        }
    }

    @Test("cinemaCameraID takes precedence over a legacy body")
    func idBeatsLegacy() {
        let body = CameraBody(name: "Legacy", manufacturer: "X",
                              sensorWidthPx: 1, sensorHeightPx: 1,
                              sensorWidthMM: 54.0, sensorHeightMM: 25.0) // 65mm-ish
        let p = Project(name: "P", cameraBodyID: body.id, cinemaCameraID: "alexa35")
        #expect(p.resolvedCinemaCamera(bodies: [body])?.id == "alexa35")
    }
}

@Suite("Project.effectiveLenses")
struct ProjectEffectiveLensesTests {

    private func lens(_ name: String, _ focal: Double) -> Lens {
        Lens(name: name, manufacturer: "T", focalLengthMM: focal,
             maxAperture: 2.0, minAperture: 16)
    }

    @Test("With explicit selectedLenses, those are returned (sorted by focal)")
    func explicitSelection() {
        let l50 = lens("50", 50), l25 = lens("25", 25), l85 = lens("85", 85)
        let p = Project(name: "P", selectedLenses: [l50, l85, l25])
        #expect(p.effectiveLenses.map { Int($0.focalLengthMM) } == [25, 50, 85])
    }

    @Test("With no selection, falls back to the union of lens sets")
    func unionFallback() {
        let setA = LensSet(name: "A", lenses: [lens("18", 18), lens("35", 35)])
        let setB = LensSet(name: "B", lenses: [lens("75", 75)])
        let p = Project(name: "P", lensSets: [setA, setB])
        #expect(p.effectiveLenses.map { Int($0.focalLengthMM) } == [18, 35, 75])
    }

    @Test("A subset of a set is honored (5 of 8 scenario)")
    func subsetOfSet() {
        let all = (1...8).map { lens("\($0 * 10)", Double($0 * 10)) }
        let set = LensSet(name: "Set", lenses: all)
        // Choose lenses 1,2,4,6,8 (5 of 8)
        let chosen = [all[0], all[1], all[3], all[5], all[7]]
        let p = Project(name: "P", lensSets: [set], selectedLenses: chosen)
        #expect(p.effectiveLenses.count == 5)
        #expect(p.effectiveLenses.map { Int($0.focalLengthMM) } == [10, 20, 40, 60, 80])
    }

    @Test("A lens appearing in two sets is de-duped in the union fallback")
    func dedupeAcrossSets() {
        let shared = lens("50", 50)
        let setA = LensSet(name: "A", lenses: [shared, lens("24", 24)])
        let setB = LensSet(name: "B", lenses: [shared, lens("85", 85)])
        let p = Project(name: "P", lensSets: [setA, setB])
        #expect(p.effectiveLenses.count == 3)   // 24, 50, 85 — 50 not doubled
    }
}

@Suite("Project ↔ selectedLenses persistence")
struct ProjectSelectedLensesPersistenceTests {

    private func makeContext() throws -> ModelContext {
        let schema = Schema([
            Project.self, LensSet.self, Lens.self,
            Capture.self, CameraBody.self, ProjectLocation.self
        ])
        let config = ModelConfiguration(isStoredInMemoryOnly: true)
        return ModelContext(try ModelContainer(for: schema, configurations: config))
    }

    @Test("selectedLenses survives a save/fetch round-trip")
    func roundTrip() throws {
        let ctx = try makeContext()
        let l1 = Lens(name: "32", manufacturer: "T", focalLengthMM: 32, maxAperture: 2, minAperture: 16)
        let l2 = Lens(name: "50", manufacturer: "T", focalLengthMM: 50, maxAperture: 2, minAperture: 16)
        let set = LensSet(name: "Primes", lenses: [l1, l2])
        ctx.insert(set)
        let p = Project(name: "P", lensSets: [set], selectedLenses: [l1], cinemaCameraID: "alexa35")
        ctx.insert(p)
        try ctx.save()

        let fetched = try ctx.fetch(FetchDescriptor<Project>())
        #expect(fetched.count == 1)
        #expect(fetched.first?.selectedLenses.count == 1)
        #expect(fetched.first?.selectedLenses.first?.focalLengthMM == 32)
        #expect(fetched.first?.cinemaCameraID == "alexa35")
    }
}
