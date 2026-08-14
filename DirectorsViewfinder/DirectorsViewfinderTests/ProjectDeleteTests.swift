//
//  ProjectDeleteTests.swift
//  DirectorsViewfinderTests
//
//  Covers ProjectDeleter — the shared delete path behind the projects list's
//  multi-select / swipe delete and the detail page's Delete Project:
//    • SwiftData rows go away (project + cascaded captures)
//    • each capture's on-disk files are removed (the cascade alone never
//      touches the files CaptureStore wrote)
//    • unrelated projects and their files survive
//

import Testing
import Foundation
import SwiftData
@testable import DirectorsViewfinder

@Suite("ProjectDeleter")
struct ProjectDeleteTests {

    private func makeContext() throws -> ModelContext {
        let schema = Schema([
            Project.self, LensSet.self, Lens.self,
            Capture.self, CameraBody.self, ProjectLocation.self
        ])
        let config = ModelConfiguration(isStoredInMemoryOnly: true)
        return ModelContext(try ModelContainer(for: schema, configurations: config))
    }

    /// Writes a small placeholder file into the real captures directory and
    /// returns its relative filename (the form Capture stores).
    private func writeCaptureFile(prefix: String) throws -> String {
        let name = "\(prefix)_test_\(UUID().uuidString).jpg"
        try Data([0xFF, 0xD8]).write(to: CaptureStore.capturesDir.appendingPathComponent(name))
        return name
    }

    private func fileExists(_ name: String) -> Bool {
        FileManager.default.fileExists(
            atPath: CaptureStore.capturesDir.appendingPathComponent(name).path)
    }

    @Test("Deleting a project removes its rows and every capture file on disk")
    func deleteRemovesRowsAndFiles() throws {
        let context = try makeContext()

        let original = try writeCaptureFile(prefix: "still")
        let graded = try writeCaptureFile(prefix: "graded")
        let overlay = try writeCaptureFile(prefix: "standin")

        let capture = Capture(originalFilename: original)
        capture.gradedFilename = graded
        capture.standInFilename = overlay

        let project = Project(name: "Doomed", captures: [capture])
        context.insert(project)
        try context.save()

        ProjectDeleter.delete([project], context: context)

        #expect(try context.fetch(FetchDescriptor<Project>()).isEmpty)
        #expect(try context.fetch(FetchDescriptor<Capture>()).isEmpty)
        #expect(!fileExists(original))
        #expect(!fileExists(graded))
        #expect(!fileExists(overlay))
    }

    @Test("Deleting one project leaves other projects and their files alone")
    func deleteLeavesOthersAlone() throws {
        let context = try makeContext()

        let doomedFile = try writeCaptureFile(prefix: "still")
        let survivorFile = try writeCaptureFile(prefix: "still")
        defer { try? FileManager.default.removeItem(
            at: CaptureStore.capturesDir.appendingPathComponent(survivorFile)) }

        let doomed = Project(name: "Doomed",
                             captures: [Capture(originalFilename: doomedFile)])
        let survivor = Project(name: "Survivor",
                               captures: [Capture(originalFilename: survivorFile)])
        context.insert(doomed)
        context.insert(survivor)
        try context.save()

        ProjectDeleter.delete([doomed], context: context)

        let projects = try context.fetch(FetchDescriptor<Project>())
        #expect(projects.map(\.name) == ["Survivor"])
        #expect(try context.fetch(FetchDescriptor<Capture>()).count == 1)
        #expect(!fileExists(doomedFile))
        #expect(fileExists(survivorFile))
    }

    @Test("Multi-delete removes several projects in one call")
    func multiDelete() throws {
        let context = try makeContext()

        let fileA = try writeCaptureFile(prefix: "still")
        let fileB = try writeCaptureFile(prefix: "still")
        let a = Project(name: "A", captures: [Capture(originalFilename: fileA)])
        let b = Project(name: "B", captures: [Capture(originalFilename: fileB)])
        context.insert(a)
        context.insert(b)
        try context.save()

        ProjectDeleter.delete([a, b], context: context)

        #expect(try context.fetch(FetchDescriptor<Project>()).isEmpty)
        #expect(!fileExists(fileA))
        #expect(!fileExists(fileB))
    }
}
