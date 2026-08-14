//
//  DemoProjectSeederTests.swift
//  DirectorsViewfinderTests
//
//  Covers the launch-time housekeeping that keeps the project list to a single
//  demo: stable identity (so companion-synced peers dedupe instead of piling up
//  one demo per install), duplicate-demo collapse, per-shot capture dedupe, and
//  the one-time non-demo purge.
//

import Testing
import Foundation
import SwiftData
@testable import DirectorsViewfinder

@MainActor
@Suite("DemoProjectSeeder – project list housekeeping")
struct DemoProjectSeederTests {

    private let purgeFlagKey = "didPurgeNonDemoProjects_v1"

    private func makeContext() throws -> ModelContext {
        let schema = Schema([
            Project.self, LensSet.self, Lens.self,
            Capture.self, CameraBody.self, ProjectLocation.self
        ])
        let config = ModelConfiguration(isStoredInMemoryOnly: true)
        return ModelContext(try ModelContainer(for: schema, configurations: config))
    }

    private func makeDemo(id: UUID = UUID(), captures: [(String, String)]) -> Project {
        let p = Project(id: id, name: DemoProjectSeeder.projectName)
        for (scene, shot) in captures {
            let c = Capture(originalFilename: "demo_\(UUID().uuidString).jpg")
            c.scene = scene
            c.shot = shot
            c.project = p
        }
        return p
    }

    // MARK: - Stable identity

    @Test("stableCaptureID is deterministic per (scene, shot) and distinct across shots")
    func stableCaptureIDDeterministic() {
        let a1 = DemoProjectSeeder.stableCaptureID(scene: "1", shot: "A")
        let a2 = DemoProjectSeeder.stableCaptureID(scene: "1", shot: "A")
        let b  = DemoProjectSeeder.stableCaptureID(scene: "1", shot: "B")
        #expect(a1 == a2)          // same input → same id, on any device
        #expect(a1 != b)
    }

    // MARK: - Duplicate demo collapse

    @Test("maintain collapses duplicate demos to one survivor carrying the stable id")
    func collapsesDuplicateDemos() throws {
        let ctx = try makeContext()
        ctx.insert(makeDemo(captures: [("1", "A"), ("1", "B")]))
        ctx.insert(makeDemo(captures: [("1", "A"), ("1", "B")]))
        ctx.insert(makeDemo(captures: [("1", "A"), ("1", "B")]))
        try ctx.save()

        DemoProjectSeeder.maintain(ctx)

        let demos = try ctx.fetch(FetchDescriptor<Project>(
            predicate: #Predicate { $0.name == "Independence Day (1996)" }))
        #expect(demos.count == 1)
        #expect(demos.first?.id == DemoProjectSeeder.stableProjectID)
    }

    @Test("maintain normalises captures: one per shot, keyed by the stable capture id")
    func normalisesCaptures() throws {
        let ctx = try makeContext()
        // A demo that grew a duplicate shot (e.g. merged from a peer via sync).
        ctx.insert(makeDemo(captures: [("1", "A"), ("1", "B"), ("1", "A")]))
        try ctx.save()

        DemoProjectSeeder.maintain(ctx)

        let demo = try #require(try ctx.fetch(FetchDescriptor<Project>()).first)
        #expect(demo.captures.count == 2)                       // duplicate "1/A" removed
        for cap in demo.captures {
            #expect(cap.id == DemoProjectSeeder.stableCaptureID(scene: cap.scene, shot: cap.shot))
        }
    }

    // MARK: - Reference-safe file reclaim (the "Unavailable" bug guard)

    @Test("orphanedFilenames frees only files no surviving capture references")
    func orphanKeepsSharedFiles() {
        // A duplicate copy and the survivor share the same on-disk asset (sync stores
        // each file once by name); freeing the duplicate must NOT delete the shared file.
        let survivor = Capture(originalFilename: "shared.jpg")
        survivor.gradedFilename = "shared_graded.jpg"
        let candidates: Set<String> = ["shared.jpg", "shared_graded.jpg", "only-duplicate.jpg"]

        let orphans = DemoProjectSeeder.orphanedFilenames(candidates: candidates, survivors: [survivor])

        #expect(orphans == ["only-duplicate.jpg"])
    }

    // MARK: - One-time non-demo purge

    @Test("maintain purges non-demo projects exactly once, then leaves new ones alone")
    func purgesNonDemoOnceOnly() throws {
        UserDefaults.standard.removeObject(forKey: purgeFlagKey)   // simulate first launch
        defer { UserDefaults.standard.removeObject(forKey: purgeFlagKey) }

        let ctx = try makeContext()
        ctx.insert(makeDemo(captures: [("1", "A")]))
        let home = Project(name: "Home"); ctx.insert(home)
        let enstein = Project(name: "Enstein"); ctx.insert(enstein)
        try ctx.save()

        DemoProjectSeeder.maintain(ctx)

        var all = try ctx.fetch(FetchDescriptor<Project>())
        #expect(all.count == 1)
        #expect(all.first?.name == "Independence Day (1996)")

        // A project created AFTER the one-time purge must survive later launches.
        ctx.insert(Project(name: "Real Project"))
        try ctx.save()
        DemoProjectSeeder.maintain(ctx)

        all = try ctx.fetch(FetchDescriptor<Project>())
        #expect(all.contains { $0.name == "Real Project" })
    }
}
