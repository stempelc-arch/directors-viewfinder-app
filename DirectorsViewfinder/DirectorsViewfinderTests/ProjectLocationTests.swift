//
//  ProjectLocationTests.swift
//  DirectorsViewfinderTests
//
//  Covers the named-location feature:
//    • Capture.locationDisplay precedence (named > GPS > nil)
//    • ProjectLocation model + Project relationship + cascade delete
//    • Coordinates are retained even when a name is displayed
//

import Testing
import Foundation
import SwiftData
@testable import DirectorsViewfinder

@Suite("Capture.locationDisplay")
struct CaptureLocationDisplayTests {

    @Test("An assigned name replaces the GPS readout")
    func nameTakesPrecedence() {
        let cap = Capture(originalFilename: "f.jpg")
        cap.latitude = 34.0928
        cap.longitude = -118.3287
        cap.locationName = "Stage 7"
        #expect(cap.locationDisplay == "Stage 7")
    }

    @Test("With no name, coordinates are shown formatted to 4 dp")
    func coordsWhenNoName() {
        let cap = Capture(originalFilename: "f.jpg")
        cap.latitude = 34.0928
        cap.longitude = -118.3287
        #expect(cap.locationDisplay == "34.0928, -118.3287")
    }

    @Test("With neither name nor coords, display is nil")
    func nilWhenNothing() {
        let cap = Capture(originalFilename: "f.jpg")
        #expect(cap.locationDisplay == nil)
    }

    @Test("A name with only one coord still shows the name")
    func nameWithPartialCoords() {
        let cap = Capture(originalFilename: "f.jpg")
        cap.latitude = 34.0
        cap.locationName = "Backlot"
        #expect(cap.locationDisplay == "Backlot")
    }

    @Test("Displaying a name does NOT clear the stored coordinates")
    func coordsRetainedUnderName() {
        let cap = Capture(originalFilename: "f.jpg")
        cap.latitude = 51.5
        cap.longitude = -0.12
        cap.locationName = "Pinewood"
        #expect(cap.locationDisplay == "Pinewood")
        // Coords remain on the model for EXIF export / re-deriving sun position.
        #expect(cap.latitude == 51.5)
        #expect(cap.longitude == -0.12)
    }

    @Test("Empty locationName falls through to coordinates")
    func emptyNameFallsThrough() {
        let cap = Capture(originalFilename: "f.jpg")
        cap.latitude = 1.0
        cap.longitude = 2.0
        cap.locationName = ""
        #expect(cap.locationDisplay == "1.0000, 2.0000")
    }
}

@Suite("ProjectLocation model & relationship")
struct ProjectLocationModelTests {

    /// Fresh in-memory container with the full schema the app uses.
    private func makeContext() throws -> ModelContext {
        let schema = Schema([
            Project.self, LensSet.self, Lens.self,
            Capture.self, CameraBody.self, ProjectLocation.self
        ])
        let config = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: config)
        return ModelContext(container)
    }

    @Test("A location added to a project is reachable from the project")
    func addLocationToProject() throws {
        let ctx = try makeContext()
        let p = Project(name: "Feature")
        ctx.insert(p)
        let loc = ProjectLocation(name: "Stage 7")
        p.locations.append(loc)
        ctx.insert(loc)
        try ctx.save()

        #expect(p.locations.count == 1)
        #expect(p.locations.first?.name == "Stage 7")
        #expect(loc.project?.id == p.id)
    }

    @Test("Deleting a project cascades to its locations")
    func cascadeDelete() throws {
        let ctx = try makeContext()
        let p = Project(name: "Feature")
        ctx.insert(p)
        for name in ["Stage 7", "Backlot", "Pier"] {
            let loc = ProjectLocation(name: name)
            p.locations.append(loc)
            ctx.insert(loc)
        }
        try ctx.save()

        var fetched = try ctx.fetch(FetchDescriptor<ProjectLocation>())
        #expect(fetched.count == 3)

        ctx.delete(p)
        try ctx.save()

        fetched = try ctx.fetch(FetchDescriptor<ProjectLocation>())
        #expect(fetched.isEmpty)
    }

    @Test("Multiple projects keep separate location lists")
    func separateLists() throws {
        let ctx = try makeContext()
        let a = Project(name: "A"); ctx.insert(a)
        let b = Project(name: "B"); ctx.insert(b)
        let la = ProjectLocation(name: "A-loc"); a.locations.append(la); ctx.insert(la)
        let lb = ProjectLocation(name: "B-loc"); b.locations.append(lb); ctx.insert(lb)
        try ctx.save()

        #expect(a.locations.map(\.name) == ["A-loc"])
        #expect(b.locations.map(\.name) == ["B-loc"])
    }

    @Test("A capture's locationName survives a location rename (decoupled by value)")
    func nameDecoupledFromRename() throws {
        let ctx = try makeContext()
        let p = Project(name: "P"); ctx.insert(p)
        let loc = ProjectLocation(name: "Old Name"); p.locations.append(loc); ctx.insert(loc)
        let cap = Capture(originalFilename: "f.jpg")
        cap.locationName = "Old Name"
        cap.project = p
        ctx.insert(cap)
        try ctx.save()

        // Renaming the ProjectLocation does not retroactively change the capture's
        // stored name — assignment is captured by value at slate time.
        loc.name = "New Name"
        try ctx.save()
        #expect(cap.locationName == "Old Name")
    }
}
