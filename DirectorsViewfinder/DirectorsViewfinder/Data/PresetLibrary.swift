//
//  PresetLibrary.swift
//  DirectorsViewfinder
//
//  Loads bundled camera/lens presets from JSON and seeds SwiftData on first run.
//

import Foundation
import SwiftData

// Decodable mirrors of the JSON payload.
private struct PresetFile: Decodable {
    let cameras: [CameraDTO]
    let lenses: [LensDTO]
}

private struct CameraDTO: Decodable {
    let name: String
    let manufacturer: String
    let sensorWidthPx: Int
    let sensorHeightPx: Int
    let sensorWidthMM: Double
    let sensorHeightMM: Double
    let notes: String?
}

private struct LensDTO: Decodable {
    let name: String
    let manufacturer: String
    let focalLengthMM: Double
    let maxAperture: Double
    let minAperture: Double
    let mount: String?
    let isAnamorphic: Bool?
    let anamorphicSqueeze: Double?
}

enum PresetLibrary {

    /// Seeds the store with bundled cameras and lenses if it's empty.
    @MainActor
    static func seedIfNeeded(_ context: ModelContext) {
        // Emptiness probe only — don't materialize every row on main at launch.
        var probe = FetchDescriptor<CameraBody>()
        probe.fetchLimit = 1
        let existing = (try? context.fetch(probe)) ?? []
        guard existing.isEmpty else { return }

        guard let file = loadFile() else {
            AppLog.data.error("[PresetLibrary] Could not load CameraPresets.json from bundle.")
            return
        }

        for c in file.cameras {
            context.insert(CameraBody(
                name: c.name,
                manufacturer: c.manufacturer,
                sensorWidthPx: c.sensorWidthPx,
                sensorHeightPx: c.sensorHeightPx,
                sensorWidthMM: c.sensorWidthMM,
                sensorHeightMM: c.sensorHeightMM,
                notes: c.notes ?? ""
            ))
        }

        for l in file.lenses {
            context.insert(Lens(
                name: l.name,
                manufacturer: l.manufacturer,
                focalLengthMM: l.focalLengthMM,
                maxAperture: l.maxAperture,
                minAperture: l.minAperture,
                mount: l.mount ?? "PL",
                isAnamorphic: l.isAnamorphic ?? false,
                anamorphicSqueeze: l.anamorphicSqueeze ?? 1.0
            ))
        }

        try? context.save()
        AppLog.data.info("[PresetLibrary] Seeded \(file.cameras.count) cameras, \(file.lenses.count) lenses.")
    }

    private static func loadFile() -> PresetFile? {
        guard let url = Bundle.main.url(forResource: "CameraPresets", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(PresetFile.self, from: data)
    }
}
