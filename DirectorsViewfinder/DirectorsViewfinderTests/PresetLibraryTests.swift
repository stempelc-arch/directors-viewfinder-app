//
//  PresetLibraryTests.swift
//  DirectorsViewfinderTests
//
//  Covers first-run seeding of bundled camera/lens presets into SwiftData.
//

import Testing
import Foundation
import SwiftData
@testable import DirectorsViewfinder

@MainActor
@Suite("PresetLibrary – bundled seed data")
struct PresetLibraryTests {

    @Test("seedIfNeeded populates an empty store with bundled cameras and lenses")
    func seedsEmptyStore() throws {
        let context = try makePresetContext()

        PresetLibrary.seedIfNeeded(context)

        let cameras = try context.fetch(FetchDescriptor<CameraBody>())
        let lenses = try context.fetch(FetchDescriptor<Lens>())

        #expect(cameras.count == 15)
        #expect(lenses.count == 18)
        #expect(cameras.contains { $0.name == "ARRI Alexa 35" && $0.manufacturer == "ARRI" })
        #expect(lenses.contains { $0.name == "Cooke Anamorphic/i 50mm" && $0.isAnamorphic && $0.anamorphicSqueeze == 2.0 })
        #expect(lenses.contains { $0.name == "ARRI Signature Prime 47mm" && $0.mount == "LPL" })
    }

    @Test("seedIfNeeded is idempotent once any camera already exists")
    func doesNotSeedTwice() throws {
        let context = try makePresetContext()

        PresetLibrary.seedIfNeeded(context)
        PresetLibrary.seedIfNeeded(context)

        #expect(try context.fetchCount(FetchDescriptor<CameraBody>()) == 15)
        #expect(try context.fetchCount(FetchDescriptor<Lens>()) == 18)
    }

    @Test("existing camera data prevents preset insertion")
    func existingCameraSkipsSeed() throws {
        let context = try makePresetContext()
        context.insert(CameraBody(
            name: "User Camera",
            manufacturer: "Custom",
            sensorWidthPx: 1000,
            sensorHeightPx: 1000,
            sensorWidthMM: 24,
            sensorHeightMM: 18
        ))
        try context.save()

        PresetLibrary.seedIfNeeded(context)

        let cameras = try context.fetch(FetchDescriptor<CameraBody>())
        let lenses = try context.fetch(FetchDescriptor<Lens>())
        #expect(cameras.count == 1)
        #expect(cameras.first?.name == "User Camera")
        #expect(lenses.isEmpty)
    }

    private func makePresetContext() throws -> ModelContext {
        let schema = Schema([
            Project.self,
            LensSet.self,
            Lens.self,
            Capture.self,
            CameraBody.self,
            ProjectLocation.self
        ])
        let config = ModelConfiguration(isStoredInMemoryOnly: true)
        return ModelContext(try ModelContainer(for: schema, configurations: config))
    }
}
