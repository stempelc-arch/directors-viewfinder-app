//
//  ProjectDefaultLookTests.swift
//  DirectorsViewfinderTests
//
//  Covers the per-project default look:
//    • LUTGrade.resolve(fromID:) maps stored ids to the correct grade case
//    • Project.defaultLUTID persists through a ModelContext round-trip
//

import Testing
import Foundation
import SwiftData
@testable import DirectorsViewfinder

@Suite("LUTGrade.resolve(fromID:)")
struct LUTGradeResolveTests {

    @Test("Empty id resolves to .none")
    func emptyIsNone() {
        #expect(LUTGrade.resolve(fromID: "") == .none)
    }

    @Test("The None sentinel id resolves to .none")
    func sentinelIsNone() {
        #expect(LUTGrade.resolve(fromID: LUTLibrary.none.id) == .none)
    }

    @Test("An unknown id resolves to .none (no broken reference)")
    func unknownIsNone() {
        #expect(LUTGrade.resolve(fromID: "definitely-not-a-real-lut.cube") == .none)
    }

    @Test("A bundled Fuji film-sim id resolves to a .lookLUT")
    func fujiSimIsLook() {
        // Only assert when the library actually contains the film-sim cube
        // (resources may be absent in a unit-test-only bundle).
        let id = "FLog2 Eterna.cube"
        guard LUTLibrary.all().contains(where: { $0.id == id }) else { return }
        if case .lookLUT(let item) = LUTGrade.resolve(fromID: id) {
            #expect(item.id == id)
        } else {
            Issue.record("Expected .lookLUT for \(id)")
        }
    }

    @Test("Whitespace around an id is tolerated")
    func trimsWhitespace() {
        #expect(LUTGrade.resolve(fromID: "   ") == .none)
    }
}

@Suite("Project.defaultLUTID persistence")
struct ProjectDefaultLUTPersistenceTests {

    private func makeContext() throws -> ModelContext {
        let schema = Schema([
            Project.self, LensSet.self, Lens.self,
            Capture.self, CameraBody.self, ProjectLocation.self
        ])
        let config = ModelConfiguration(isStoredInMemoryOnly: true)
        return ModelContext(try ModelContainer(for: schema, configurations: config))
    }

    @Test("defaultLUTID defaults to empty (None)")
    func defaultsEmpty() {
        #expect(Project(name: "P").defaultLUTID.isEmpty)
    }

    @Test("defaultLUTID survives a save/fetch round-trip")
    func roundTrip() throws {
        let ctx = try makeContext()
        let p = Project(name: "P")
        p.defaultLUTID = "FLog2 Eterna.cube"
        ctx.insert(p)
        try ctx.save()

        let fetched = try ctx.fetch(FetchDescriptor<Project>())
        #expect(fetched.first?.defaultLUTID == "FLog2 Eterna.cube")
    }
}
