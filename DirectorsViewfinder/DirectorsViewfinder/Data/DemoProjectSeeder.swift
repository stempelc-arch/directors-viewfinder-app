//
//  DemoProjectSeeder.swift
//  DirectorsViewfinder
//
//  Seeds a full "Independence Day (1996)" demo project — 35 pre-annotated captures
//  across 7 scenes, populating the gallery, shot index, and PDF report.
//  Images are bundled in Resources/DemoAssets/ and copied to Documents/Captures
//  on first load via CaptureStore.saveImage.
//

import Foundation
import SwiftData
import UIKit
import CryptoKit

// MARK: - Shot metadata (value type, implicitly Sendable)

private struct ShotMeta {
    let filename: String       // asset name in Resources/DemoAssets/
    let scene: String
    let shot: String
    let intExt: String         // "INT" | "EXT"
    let dayNight: String       // "DAY" | "NIGHT"
    let focalLengthMM: Double
    let locationName: String
    let latitude: Double?
    let longitude: Double?
    let headingDeg: Double?
    let notes: String
    let directorNote: String
    let daysFromJuly2: Double  // 0 = July 2 1996, 1 = July 3, 2 = July 4
}

// File + metadata returned from the background save pass.
private struct SavedCapture {
    let filename: String
    let meta: ShotMeta
}

// MARK: - Seeder

enum DemoProjectSeeder {

    static let projectName = "Independence Day (1996)"

    /// STABLE identity for the demo project. Every install seeds the demo under this
    /// same UUID, so when two companion-synced peers each seed their own demo the sync
    /// layer (`CompanionSyncHub.apply` upserts by `Project.id`) recognises them as the
    /// SAME project and merges them — instead of accumulating one distinct "Independence
    /// Day (1996)" copy per install. This is the root-cause fix for duplicate demos.
    static let stableProjectID = UUID(uuidString: "1D960704-0000-0000-0000-000000000001")!

    /// Deterministic UUID for a string — same input always yields the same id, on any
    /// device. Used to give the demo's captures STABLE ids keyed by (scene, shot) so the
    /// same shot seeded on two peers is recognised as one capture by sync (which upserts
    /// by `Capture.id`), instead of piling up a duplicate per install.
    static func stableID(_ string: String) -> UUID {
        let b = Array(Insecure.MD5.hash(data: Data(string.utf8)))   // 16 bytes
        return UUID(uuid: (b[0], b[1], b[2],  b[3],  b[4],  b[5],  b[6],  b[7],
                           b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]))
    }

    /// Stable capture id for a demo shot, keyed by its unique (scene, shot) pair.
    static func stableCaptureID(scene: String, shot: String) -> UUID {
        stableID("demo-capture|\(scene)|\(shot)")
    }

    /// Housekeeping that runs on EVERY launch (call before `seed(_:)`):
    ///   1. Collapses duplicate demo copies down to a single survivor and forces the
    ///      survivor's id to `stableProjectID` — self-healing, so demos that re-synced
    ///      from a not-yet-updated peer get cleaned up again next launch until every
    ///      device shares the stable id and sync stops duplicating them.
    ///   2. ONE-TIME (persisted flag): deletes every NON-demo project — the owner's
    ///      "purge everything except one demo" request. This runs once so real projects
    ///      created afterward are never touched. Project deletions don't propagate over
    ///      companion sync (no projectDelete envelope), so each device self-cleans when
    ///      it first launches this build.
    /// On-disk capture files are freed only when NO surviving capture still references
    /// them — companion-synced duplicate copies share the same asset files (stored once
    /// by name), so a blind per-row delete would orphan the survivor's images.
    @MainActor
    static func maintain(_ context: ModelContext) {
        let all = (try? context.fetch(FetchDescriptor<Project>())) ?? []
        // Filenames whose owning rows we remove — freed at the end ONLY if no surviving
        // capture still points at them (the shared-asset "Unavailable" bug guard).
        var freedCandidates = Set<String>()

        // (1) Collapse duplicate demos every launch, then normalise the survivor's
        //     identity (project id + per-shot capture ids) so companion-synced peers
        //     converge on ONE demo with ONE capture per shot.
        let demos = all.filter { $0.name == projectName }
        if let survivor = demos.first(where: { $0.id == stableProjectID }) ?? demos.first {
            survivor.id = stableProjectID          // adopt the canonical id (peers dedupe)
            for dup in demos where dup !== survivor { deleteProjectRows(dup, into: &freedCandidates, context) }
            normalizeDemoCaptureRows(survivor, into: &freedCandidates, context)
        }

        // (2) One-time purge of every non-demo project.
        let flagKey = "didPurgeNonDemoProjects_v1"
        if !UserDefaults.standard.bool(forKey: flagKey) {
            // Persist BEFORE mutating so a mid-purge crash can't re-fire the wipe on a
            // later launch and clobber projects created in the meantime.
            UserDefaults.standard.set(true, forKey: flagKey)
            for project in all where project.name != projectName {
                deleteProjectRows(project, into: &freedCandidates, context)
            }
        }

        try? context.save()

        // Reclaim disk, skipping any file a remaining capture still references.
        let survivors = (try? context.fetch(FetchDescriptor<Capture>())) ?? []
        for name in orphanedFilenames(candidates: freedCandidates, survivors: survivors) {
            CaptureStore.deleteFile(named: name)
        }
    }

    /// The subset of `candidates` that no surviving capture references — safe to delete.
    static func orphanedFilenames(candidates: Set<String>, survivors: [Capture]) -> Set<String> {
        guard !candidates.isEmpty else { return [] }
        var referenced = Set<String>()
        for capture in survivors { referenced.formUnion(filenames(of: capture)) }
        return candidates.subtracting(referenced)
    }

    /// All on-disk asset filenames a capture references (mirrors `CaptureStore.deleteCapture`).
    static func filenames(of capture: Capture) -> Set<String> {
        Set([capture.originalFilename, capture.processedFilename, capture.proxyFilename,
             capture.depthMapFilename, capture.standInFilename, capture.sunOverlayFilename,
             capture.gradedFilename, capture.logFilename].compactMap { $0 }.filter { !$0.isEmpty })
    }

    /// Re-stamps a demo's captures with deterministic ids keyed by (scene, shot) and
    /// removes duplicate shots — so a demo that grew extra copies via sync, or whose
    /// captures still carry random per-install ids, converges to exactly one capture
    /// per shot that every peer agrees on. Deletes ROWS only; freed files are collected
    /// for a reference-safe reclaim. Iterates a snapshot since it mutates the set.
    @MainActor
    private static func normalizeDemoCaptureRows(_ project: Project, into freed: inout Set<String>, _ context: ModelContext) {
        var seen = Set<UUID>()
        for capture in Array(project.captures) {
            let stable = stableCaptureID(scene: capture.scene, shot: capture.shot)
            if seen.contains(stable) {
                CaptureRenderer.invalidateThumbnail(capture)
                freed.formUnion(filenames(of: capture))
                context.delete(capture)
            } else {
                seen.insert(stable)
                if capture.id != stable { capture.id = stable }
            }
        }
    }

    /// Deletes a project's rows, collecting its captures' filenames for a later
    /// reference-safe reclaim (does NOT delete files inline — they may be shared).
    @MainActor
    private static func deleteProjectRows(_ project: Project, into freed: inout Set<String>, _ context: ModelContext) {
        for capture in project.captures {
            CaptureRenderer.invalidateThumbnail(capture)
            freed.formUnion(filenames(of: capture))
        }
        context.delete(project)
    }

    @MainActor
    static func seed(_ context: ModelContext) {
        let target = projectName
        var d = FetchDescriptor<Project>()
        d.predicate = #Predicate { $0.name == target }
        d.fetchLimit = 1
        let existing = (try? context.fetch(d))?.first

        if let project = existing {
            // Re-seed when captures are missing, HFOV was unset, OR timestamps are
            // stale. Old seeds used integer daysFromJuly2 (0,1,2) so all captures
            // fall on UTC days 2,3,4 only. New seeds include late-night Jul 4 PDT
            // shots that cross into Jul 5 UTC — so 4 distinct UTC days is the
            // fingerprint of a correctly-seeded project.
            var utcCal = Calendar(identifier: .gregorian)
            utcCal.timeZone = TimeZone(identifier: "UTC")!
            let utcDays = Set(project.captures.map { utcCal.component(.day, from: $0.createdAt) })
            // Recover a demo whose image files went missing (e.g. a shared asset was
            // freed when a duplicate copy was removed) by re-seeding from the bundle.
            let filesMissing = project.captures.contains { cap in
                let name = (cap.gradedFilename?.isEmpty == false) ? cap.gradedFilename! : cap.originalFilename
                return !FileManager.default.fileExists(atPath: CaptureStore.url(for: name).path)
            }
            let stale = project.captures.isEmpty ||
                        filesMissing ||
                        project.captures.contains { $0.capturedHFOVDeg == 0 } ||
                        utcDays.count < 4
            guard stale else { return }
            for cap in project.captures { context.delete(cap) }
            let saved = saveImages()
            let base = Self.july2_1996
            for item in saved {
                let cap = makeCapture(item: item, base: base)
                context.insert(cap)
                cap.project = project
            }
            try? context.save()
            return
        }

        // Build the lens set and project on main (SwiftData).
        let lenses = makeLenses()
        lenses.forEach { context.insert($0) }
        let lensSet = LensSet(
            name: "Panavision E-Series Anamorphic",
            lenses: lenses,
            catalogFamilyID: "panavision-anamorphic-e"
        )
        context.insert(lensSet)

        let project = Project(
            id: stableProjectID,
            name: projectName,
            lensSets: [lensSet],
            selectedLenses: lenses,
            cinemaCameraID: "pana_dxl2",
            aspectRatioID: "2.39",
            productionTitle: "Independence Day",
            productionCompany: "Centropolis Entertainment / 20th Century Fox",
            director: "Roland Emmerich",
            dp: "Karl Walter Lindenlaub ASC BVK",
            firstAC: "Peter Hallberg",
            productionDesigner: "Oliver Scholl",
            artDirector: "Gordon White",
            gaffer: "Henry Lux",
            keyGrip: "Grady Martin",
            scriptSupervisor: "Ana Maria Quintana"
        )
        context.insert(project)

        for name in locationNames {
            let loc = ProjectLocation(name: name)
            context.insert(loc)
            project.locations.append(loc)
        }

        // Copy the 35 bundle JPEGs to Documents/Captures/ and insert Capture rows.
        // This runs synchronously — it happens once on first install, takes < 1s.
        let saved = saveImages()
        let base = Self.july2_1996
        for item in saved {
            let cap = makeCapture(item: item, base: base)
            context.insert(cap)
            cap.project = project
        }
        try? context.save()
    }

    // MARK: - Private

    private static let july2_1996: Date =
        ISO8601DateFormatter().date(from: "1996-07-02T00:00:00Z")
        ?? Date(timeIntervalSince1970: 836330400)

    private static let locationNames = [
        "SETI Observatory, Socorro, NM",
        "Pentagon, Arlington, VA",
        "White House, Washington, D.C.",
        "MCAS El Toro, Orange County, CA",
        "Area 51, Nevada",
        "New York City",
        "Ruins of Los Angeles, CA",
    ]

    private static func makeLenses() -> [Lens] {
        let specs: [(Double, String)] = [
            (24,  "E-Series 24mm T2.3"),
            (35,  "E-Series 35mm T2.3"),
            (50,  "E-Series 50mm T2.3"),
            (75,  "E-Series 75mm T2.3"),
            (100, "E-Series 100mm T2.3"),
        ]
        return specs.map { fl, name in
            Lens(
                name: name,
                manufacturer: "Panavision",
                focalLengthMM: fl,
                maxAperture: 2.3,
                minAperture: 22,
                mount: "PV",
                isAnamorphic: true,
                anamorphicSqueeze: 2.0,
                imageCircleMM: 31.4
            )
        }
    }

    private static func saveImages() -> [SavedCapture] {
        var result: [SavedCapture] = []
        for meta in shots {
            guard let img = bundleImage(meta.filename),
                  let filename = CaptureStore.saveImage(img, prefix: "demo")
            else {
                AppLog.data.warning("[DemoSeeder] Missing or unloadable asset: \(meta.filename)")
                continue
            }
            result.append(SavedCapture(filename: filename, meta: meta))
        }
        return result
    }

    /// Loads a JPEG from the bundle, trying the DemoAssets subdirectory first then
    /// falling back to the bundle root — mirrors LUTLibrary's flat-build fallback pattern
    /// (in a synchronized-group flat build the subdirectory scan returns empty).
    private static func bundleImage(_ filename: String) -> UIImage? {
        let ns = filename as NSString
        let name = ns.deletingPathExtension
        let ext  = ns.pathExtension
        if let url = Bundle.main.url(forResource: name, withExtension: ext,
                                     subdirectory: "DemoAssets"),
           let img = UIImage(contentsOfFile: url.path) { return img }
        if let url = Bundle.main.url(forResource: name, withExtension: ext),
           let img = UIImage(contentsOfFile: url.path) { return img }
        return nil
    }

    private static func makeCapture(item: SavedCapture, base: Date) -> Capture {
        let m = item.meta
        // Each shot encodes its local shoot time as a UTC day fraction in daysFromJuly2.
        let timestamp = base.addingTimeInterval(m.daysFromJuly2 * 86_400)

        let cap = Capture(
            id: stableCaptureID(scene: m.scene, shot: m.shot),
            createdAt: timestamp,
            originalFilename: item.filename,
            lensName: "Panavision E-Series \(Int(m.focalLengthMM))mm T2.3",
            focalLengthMM: m.focalLengthMM,
            lensSetName: "Panavision E-Series Anamorphic",
            sceneLabel: "Scene \(m.scene)",
            notes: m.notes,
            latitude: m.latitude,
            longitude: m.longitude,
            headingDeg: m.headingDeg,
            anamorphicSqueeze: 2.0,
            scene: m.scene,
            shot: m.shot,
            intExt: m.intExt,
            dayNight: m.dayNight,
            directorNote: m.directorNote,
            slateProduction: "Independence Day",
            slateDirector: "Roland Emmerich",
            slateDp: "K.W. Lindenlaub ASC BVK"
        )
        // gradedFilename = the saved JPEG → gallery loads it directly without re-grading.
        cap.gradedFilename       = item.filename
        cap.locationName         = m.locationName
        cap.ovCameraName         = "Panavision Millennium DXL2"
        cap.ovFormatName         = "8K Ana 2× (6:5)"
        cap.ovAspectLabel        = "2.39:1"
        cap.captureAspectRatioID = "2.39"
        cap.fovRatio             = 1.0
        // Accurate HFOV: DXL2 ana format activeWidthMM 24.58 × 2× squeeze ÷ focal length.
        cap.capturedHFOVDeg      = dxl2AnaHFOV(focalLengthMM: m.focalLengthMM)
        return cap
    }

    /// HFOV for the DXL2 in 8K Ana 2× (6:5) mode with 2× E-Series anamorphic glass.
    /// Formula: 2 × atan(activeWidth × squeeze / (2 × f)) × 180/π
    /// activeWidthMM = 24.58, squeeze = 2.0 → effectiveWidth = 49.16mm
    private static func dxl2AnaHFOV(focalLengthMM f: Double) -> Double {
        let effectiveWidthMM = 24.58 * 2.0  // 49.16mm
        return 2 * atan(effectiveWidthMM / (2 * f)) * 180 / .pi
    }

    // MARK: - Shot list  (35 captures · 7 scenes · 5 shots each)

    // swiftlint:disable line_length
    private static let shots: [ShotMeta] = [

        // ─────────────────────────────────────────────────────────────────────
        // SCENE 1  "First Contact — Signal Detection"
        // SETI Observatory NM · Pentagon VA · White House DC
        // July 2, 1996  —  NIGHT / DAY
        // ─────────────────────────────────────────────────────────────────────

        // INT/NIGHT shots on a DC stage — shot 2–3 AM EDT = 6–7 UTC
        ShotMeta(filename: "frame_300.jpg",
                 scene: "1", shot: "A", intExt: "INT", dayNight: "NIGHT",
                 focalLengthMM: 35,
                 locationName: "SETI Observatory, Socorro, NM",
                 latitude: 34.0784, longitude: -107.6183, headingDeg: 270,
                 notes: "SETI technician detects first signal anomaly. Excited, disbelieving.",
                 directorNote: "Push slowly to CU on his face. Complicit disbelief before the fear hits.",
                 daysFromJuly2: 0.250),   // 2:00 AM EDT → 06:00 UTC

        ShotMeta(filename: "frame_450.jpg",
                 scene: "1", shot: "B", intExt: "INT", dayNight: "NIGHT",
                 focalLengthMM: 24,
                 locationName: "Pentagon, Arlington, VA",
                 latitude: 38.8719, longitude: -77.0563, headingDeg: 180,
                 notes: "Pentagon radar display — three massive objects converging on CONUS. VFX insert required.",
                 directorNote: "Shoot a clean plate, locked off tripod. VFX will add alien radar signatures.",
                 daysFromJuly2: 0.271),   // 2:30 AM EDT → 06:30 UTC

        ShotMeta(filename: "frame_600.jpg",
                 scene: "1", shot: "C", intExt: "INT", dayNight: "NIGHT",
                 focalLengthMM: 75,
                 locationName: "White House, Washington, D.C.",
                 latitude: 38.8977, longitude: -77.0365, headingDeg: 270,
                 notes: "Patricia Whitmore wakes to the phone — bedcovers, single practical lamp.",
                 directorNote: "Soft. Keep it quiet — contrast with the chaos building outside.",
                 daysFromJuly2: 0.292),   // 3:00 AM EDT → 07:00 UTC

        // INT/DAY shots — shot 8–10 AM EDT = 12–14 UTC
        ShotMeta(filename: "frame_750.jpg",
                 scene: "1", shot: "D", intExt: "INT", dayNight: "DAY",
                 focalLengthMM: 50,
                 locationName: "White House, Washington, D.C.",
                 latitude: 38.8977, longitude: -77.0365, headingDeg: 90,
                 notes: "President Whitmore in robe — first morning of the invasion, not yet in command mode.",
                 directorNote: "We meet him before he's 'the president.' He's just a dad waking up.",
                 daysFromJuly2: 0.500),   // 8:00 AM EDT → 12:00 UTC

        ShotMeta(filename: "frame_2150.jpg",
                 scene: "1", shot: "E", intExt: "INT", dayNight: "DAY",
                 focalLengthMM: 35,
                 locationName: "Pentagon, Arlington, VA",
                 latitude: 38.8719, longitude: -77.0563, headingDeg: 0,
                 notes: "General Grey + senior brass on the phone — orders being issued across NORAD.",
                 directorNote: "Two-shot. Urgency without panic. These are the men who've trained for this.",
                 daysFromJuly2: 0.583),   // 10:00 AM EDT → 14:00 UTC

        // ─────────────────────────────────────────────────────────────────────
        // SCENE 2  "The Countdown — David Levinson"
        // CityTV Satellite HQ, Midtown Manhattan · NYC streets
        // July 2, 1996  —  DAY / NIGHT
        // ─────────────────────────────────────────────────────────────────────

        // INT/DAY — NYC stage, midday 11 AM–1 PM EDT = 15–17 UTC
        ShotMeta(filename: "frame_1100.jpg",
                 scene: "2", shot: "A", intExt: "INT", dayNight: "DAY",
                 focalLengthMM: 24,
                 locationName: "New York City",
                 latitude: 40.7589, longitude: -73.9851, headingDeg: 180,
                 notes: "CityTV office in chaos — David Levinson at the monitors, staff running around him.",
                 directorNote: "Wide to sell the madness. Everyone running except David. He's the eye of the storm.",
                 daysFromJuly2: 0.625),   // 11:00 AM EDT → 15:00 UTC

        ShotMeta(filename: "frame_1700.jpg",
                 scene: "2", shot: "B", intExt: "INT", dayNight: "DAY",
                 focalLengthMM: 35,
                 locationName: "New York City",
                 latitude: 40.7589, longitude: -73.9851, headingDeg: 270,
                 notes: "David at his workstation — the encrypted countdown inside the signal becomes clear.",
                 directorNote: "Tight on the monitor first, then pull back to include Marty standing over him.",
                 daysFromJuly2: 0.646),   // 11:30 AM EDT → 15:30 UTC

        ShotMeta(filename: "frame_2900.jpg",
                 scene: "2", shot: "C", intExt: "INT", dayNight: "DAY",
                 focalLengthMM: 50,
                 locationName: "New York City",
                 latitude: 40.7282, longitude: -73.7949, headingDeg: 45,
                 notes: "David arrives to warn Connie — teal Art Deco door, breathless, laptop under arm.",
                 directorNote: "Film the door first so the audience waits with him. Then reveal Connie.",
                 daysFromJuly2: 0.688),   // 12:30 PM EDT → 16:30 UTC

        ShotMeta(filename: "frame_3400.jpg",
                 scene: "2", shot: "D", intExt: "INT", dayNight: "DAY",
                 focalLengthMM: 24,
                 locationName: "New York City",
                 latitude: 40.7589, longitude: -73.9851, headingDeg: 135,
                 notes: "David races down the CityTV stairwell to evacuate.",
                 directorNote: "Handheld. Urgency. He's the only person in the building who knows what's coming.",
                 daysFromJuly2: 0.708),   // 1:00 PM EDT → 17:00 UTC

        // EXT/NIGHT — shot after dark, 8:30 PM EDT = 00:30 UTC July 3
        ShotMeta(filename: "frame_3100.jpg",
                 scene: "2", shot: "E", intExt: "EXT", dayNight: "NIGHT",
                 focalLengthMM: 24,
                 locationName: "New York City",
                 latitude: 40.7484, longitude: -73.9967, headingDeg: 180,
                 notes: "Alien city destroyer eclipses the Empire State Building — street-level upshot.",
                 directorNote: "THE shot. Wide lens, canted Dutch, deep up-angle. The score starts here.",
                 daysFromJuly2: 1.021),   // 8:30 PM EDT → 00:30 UTC Jul 3

        // ─────────────────────────────────────────────────────────────────────
        // SCENE 3  "The Cassis & El Toro"
        // New Mexico Desert · MCAS El Toro, CA
        // July 2–3, 1996  —  DAY / NIGHT
        // ─────────────────────────────────────────────────────────────────────

        // EXT/DAY — NM desert, 9:45 AM MDT = 15:45 UTC
        ShotMeta(filename: "frame_1400.jpg",
                 scene: "3", shot: "A", intExt: "EXT", dayNight: "DAY",
                 focalLengthMM: 50,
                 locationName: "SETI Observatory, Socorro, NM",
                 latitude: 34.7637, longitude: -106.0553, headingDeg: 270,
                 notes: "Russell Casse in leather cap and goggles beside his red biplane.",
                 directorNote: "His beat-up plane is his dignity. Frame him heroic even here.",
                 daysFromJuly2: 0.656),   // 9:45 AM MDT → 15:45 UTC

        ShotMeta(filename: "frame_2700.jpg",
                 scene: "3", shot: "B", intExt: "EXT", dayNight: "DAY",
                 focalLengthMM: 35,
                 locationName: "SETI Observatory, Socorro, NM",
                 latitude: 34.0617, longitude: -107.1839, headingDeg: 90,
                 notes: "Casse family — Miguel, Alicia, Troy — at roadside, watching the sky in silence.",
                 directorNote: "Three-shot. Everyone looking up. Leave sky open in frame. No music cue here.",
                 daysFromJuly2: 0.792),   // 1:00 PM MDT → 19:00 UTC

        // EXT/NIGHT — NM RV park, 8:30 PM MDT = 02:30 UTC July 3
        ShotMeta(filename: "frame_4300.jpg",
                 scene: "3", shot: "C", intExt: "EXT", dayNight: "NIGHT",
                 focalLengthMM: 35,
                 locationName: "SETI Observatory, Socorro, NM",
                 latitude: 34.5, longitude: -106.65, headingDeg: 315,
                 notes: "Casse kids at RV park watching breaking news — images of worldwide destruction on TV.",
                 directorNote: "TV light only on their faces. No dialogue — let them absorb it.",
                 daysFromJuly2: 1.104),   // 8:30 PM MDT → 02:30 UTC Jul 3

        // EXT+INT/DAY — El Toro CA, 7:30–8:00 AM PDT = 14:30–15:00 UTC July 3
        ShotMeta(filename: "frame_4000.jpg",
                 scene: "3", shot: "D", intExt: "EXT", dayNight: "DAY",
                 focalLengthMM: 75,
                 locationName: "MCAS El Toro, Orange County, CA",
                 latitude: 33.7104, longitude: -117.7326, headingDeg: 180,
                 notes: "Hiller says goodbye to Jasmine — two-shot, flight line in background.",
                 directorNote: "It has to feel final. Don't rush it. Plane noise bleeds in under dialogue.",
                 daysFromJuly2: 1.604),   // 7:30 AM PDT Jul 3 → 14:30 UTC

        ShotMeta(filename: "frame_4700.jpg",
                 scene: "3", shot: "E", intExt: "INT", dayNight: "DAY",
                 focalLengthMM: 50,
                 locationName: "MCAS El Toro, Orange County, CA",
                 latitude: 33.7104, longitude: -117.7326, headingDeg: 225,
                 notes: "Capt. Hiller reads scramble orders — flight suit, Black Knights VMFA-314 patch.",
                 directorNote: "Hold on the patch. Then tilt slowly to face — he's been waiting for this.",
                 daysFromJuly2: 1.625),   // 8:00 AM PDT Jul 3 → 15:00 UTC

        // ─────────────────────────────────────────────────────────────────────
        // SCENE 4  "The White House — Plans and Evacuation"
        // White House DC · NYC roads · NM desert · Area 51 NV
        // July 2, 1996  —  DAY / NIGHT
        // ─────────────────────────────────────────────────────────────────────

        // INT/DAY — DC stage, 9 AM and 11:15 AM EDT = 13:00 and 15:15 UTC
        ShotMeta(filename: "frame_2000.jpg",
                 scene: "4", shot: "A", intExt: "INT", dayNight: "DAY",
                 focalLengthMM: 35,
                 locationName: "White House, Washington, D.C.",
                 latitude: 38.8977, longitude: -77.0365, headingDeg: 0,
                 notes: "Oval Office — President meets grim-faced advisors and Air Force brass.",
                 directorNote: "Still camera. Let the silence fill it. They all know something's wrong.",
                 daysFromJuly2: 0.542),   // 9:00 AM EDT → 13:00 UTC

        ShotMeta(filename: "frame_5700.jpg",
                 scene: "4", shot: "B", intExt: "INT", dayNight: "DAY",
                 focalLengthMM: 50,
                 locationName: "White House, Washington, D.C.",
                 latitude: 38.8977, longitude: -77.0365, headingDeg: 45,
                 notes: "David presents his theory to Connie across the President's desk.",
                 directorNote: "Dolly in on his urgency. She doesn't want to believe him — but she does.",
                 daysFromJuly2: 0.635),   // 11:15 AM EDT → 15:15 UTC

        // INT/NIGHT — NYC car mount, 9:00 PM EDT = 01:00 UTC July 3
        ShotMeta(filename: "frame_5200.jpg",
                 scene: "4", shot: "C", intExt: "INT", dayNight: "NIGHT",
                 focalLengthMM: 75,
                 locationName: "New York City",
                 latitude: 40.7128, longitude: -74.006, headingDeg: 90,
                 notes: "Julius Levinson drives through heavy rain — evacuating the city alone.",
                 directorNote: "Car mount. Rain on the windshield. He's alone and scared and won't admit it.",
                 daysFromJuly2: 1.042),   // 9:00 PM EDT → 01:00 UTC Jul 3

        // INT/DAY — NM RV interior, 3:00 PM MDT Jul 3 = 21:00 UTC
        ShotMeta(filename: "frame_8700.jpg",
                 scene: "4", shot: "D", intExt: "INT", dayNight: "DAY",
                 focalLengthMM: 75,
                 locationName: "SETI Observatory, Socorro, NM",
                 latitude: 34.5, longitude: -106.65, headingDeg: 180,
                 notes: "Alicia Casse inside the RV — concerned about her father Russell.",
                 directorNote: "Shallow depth. Her worry should feel intimate, not dramatic.",
                 daysFromJuly2: 1.875),   // 3:00 PM MDT Jul 3 → 21:00 UTC

        // INT/NIGHT — Area 51 NV, 11:30 PM PDT Jul 3 = 06:30 UTC Jul 4
        ShotMeta(filename: "frame_15000.jpg",
                 scene: "4", shot: "E", intExt: "INT", dayNight: "NIGHT",
                 focalLengthMM: 100,
                 locationName: "Area 51, Nevada",
                 latitude: 37.2350, longitude: -115.8111, headingDeg: 270,
                 notes: "President Whitmore alone in corridor — pensive, no aides, no noise.",
                 directorNote: "He's alone for the first time in days. Let him breathe. Single backlight.",
                 daysFromJuly2: 2.271),   // 11:30 PM PDT Jul 3 → 06:30 UTC Jul 4

        // ─────────────────────────────────────────────────────────────────────
        // SCENE 5  "Area 51 — The Hangar"
        // Sector 16, Groom Lake, Nevada · Los Angeles aftermath
        // July 3, 1996  —  DAY / NIGHT
        // ─────────────────────────────────────────────────────────────────────

        // INT/DAY — Area 51 NV, 10 AM and noon PDT Jul 3 = 17:00 and 19:00 UTC
        ShotMeta(filename: "frame_6700.jpg",
                 scene: "5", shot: "A", intExt: "INT", dayNight: "DAY",
                 focalLengthMM: 24,
                 locationName: "Area 51, Nevada",
                 latitude: 37.2350, longitude: -115.8111, headingDeg: 180,
                 notes: "Gen. Grey + Dr. Okun in corridor — the ensemble arrives at Area 51.",
                 directorNote: "Hold it wide. Establish geography. The audience needs to feel the scale.",
                 daysFromJuly2: 1.708),   // 10:00 AM PDT Jul 3 → 17:00 UTC

        ShotMeta(filename: "frame_9800.jpg",
                 scene: "5", shot: "B", intExt: "INT", dayNight: "DAY",
                 focalLengthMM: 35,
                 locationName: "Area 51, Nevada",
                 latitude: 37.2350, longitude: -115.8111, headingDeg: 270,
                 notes: "Full ensemble — generals, scientists, civilians — seeing the hangar for the first time.",
                 directorNote: "Everyone reacts differently. Sell the wonder before the dread sets in.",
                 daysFromJuly2: 1.792),   // 12:00 PM PDT Jul 3 → 19:00 UTC

        // EXT/NIGHT — LA aerial, 10:30 PM PDT Jul 3 = 05:30 UTC Jul 4
        ShotMeta(filename: "frame_6200.jpg",
                 scene: "5", shot: "C", intExt: "EXT", dayNight: "NIGHT",
                 focalLengthMM: 100,
                 locationName: "Ruins of Los Angeles, CA",
                 latitude: 34.0522, longitude: -118.2437, headingDeg: 315,
                 notes: "Military helicopter sweeps city with searchlight — aerial survey post-attack.",
                 directorNote: "Practical light only. The beam + bokeh city grid is the composition.",
                 daysFromJuly2: 2.229),   // 10:30 PM PDT Jul 3 → 05:30 UTC Jul 4

        // INT/NIGHT — Area 51 stage, 11:00 PM and 11:45 PM PDT Jul 3 = 06:00/06:45 UTC Jul 4
        ShotMeta(filename: "frame_8200.jpg",
                 scene: "5", shot: "D", intExt: "INT", dayNight: "NIGHT",
                 focalLengthMM: 35,
                 locationName: "Area 51, Nevada",
                 latitude: 37.2350, longitude: -115.8111, headingDeg: 90,
                 notes: "Alien computer panel — bioluminescent green glyphs, deep foreground.",
                 directorNote: "VFX pass required. Shoot clean plate, locked off tripod. Note: deep stop.",
                 daysFromJuly2: 2.250),   // 11:00 PM PDT Jul 3 → 06:00 UTC Jul 4

        ShotMeta(filename: "frame_10500.jpg",
                 scene: "5", shot: "E", intExt: "INT", dayNight: "NIGHT",
                 focalLengthMM: 50,
                 locationName: "Area 51, Nevada",
                 latitude: 37.2350, longitude: -115.8111, headingDeg: 0,
                 notes: "David uploads computer virus to alien ship — his hand on alien interface.",
                 directorNote: "CU hands first. Intercut with David's face. The fate of the world in a keystroke.",
                 daysFromJuly2: 2.281),   // 11:45 PM PDT Jul 3 → 06:45 UTC Jul 4

        // ─────────────────────────────────────────────────────────────────────
        // SCENE 6  "July 4 — The Plan"
        // Area 51 Computer Lab / Hangar / Command Center · LA ruins
        // July 4, 1996  —  DAY / NIGHT
        // ─────────────────────────────────────────────────────────────────────

        // INT/NIGHT — pre-dawn computer work, 4:00 AM PDT Jul 4 = 11:00 UTC
        ShotMeta(filename: "frame_3700.jpg",
                 scene: "6", shot: "A", intExt: "INT", dayNight: "NIGHT",
                 focalLengthMM: 35,
                 locationName: "Area 51, Nevada",
                 latitude: 37.2350, longitude: -115.8111, headingDeg: 180,
                 notes: "David at keyboard — finalising the virus code. Clock is running.",
                 directorNote: "Lean in tight. He's the only light source in frame. Clock sound under.",
                 daysFromJuly2: 2.458),   // 4:00 AM PDT Jul 4 → 11:00 UTC

        // INT/DAY — flight suits, 8 AM PDT = 15:00 UTC
        ShotMeta(filename: "frame_14000.jpg",
                 scene: "6", shot: "B", intExt: "INT", dayNight: "DAY",
                 focalLengthMM: 50,
                 locationName: "Area 51, Nevada",
                 latitude: 37.2350, longitude: -115.8111, headingDeg: 90,
                 notes: "Hiller and David side by side in flight suits — ready to board the alien fighter.",
                 directorNote: "The odd couple going to save the world. Give them their beat before the launch.",
                 daysFromJuly2: 2.625),   // 8:00 AM PDT Jul 4 → 15:00 UTC

        // EXT/DAY — LA rubble, 9 AM PDT = 16:00 UTC
        ShotMeta(filename: "frame_9300.jpg",
                 scene: "6", shot: "D", intExt: "EXT", dayNight: "DAY",
                 focalLengthMM: 50,
                 locationName: "Ruins of Los Angeles, CA",
                 latitude: 34.0522, longitude: -118.2437, headingDeg: 270,
                 notes: "Constance Spano emerges from rubble — disoriented, dust-covered.",
                 directorNote: "Don't clean her up. She's been through it. Light should be ashen and flat.",
                 daysFromJuly2: 2.667),   // 9:00 AM PDT Jul 4 → 16:00 UTC

        // INT/DAY — cockpit POV, 10 AM PDT = 17:00 UTC
        ShotMeta(filename: "frame_7800.jpg",
                 scene: "6", shot: "E", intExt: "INT", dayNight: "DAY",
                 focalLengthMM: 24,
                 locationName: "Area 51, Nevada",
                 latitude: 37.5, longitude: -116.0, headingDeg: 0,
                 notes: "Alien fighter cockpit POV — HUD display during pre-launch test sequence.",
                 directorNote: "VFX heavy. Lock off cockpit camera. Foreground blur communicates speed.",
                 daysFromJuly2: 2.708),   // 10:00 AM PDT Jul 4 → 17:00 UTC

        // INT/NIGHT — command post, 10 PM PDT = 05:00 UTC Jul 5
        ShotMeta(filename: "frame_16500.jpg",
                 scene: "6", shot: "C", intExt: "INT", dayNight: "NIGHT",
                 focalLengthMM: 50,
                 locationName: "Area 51, Nevada",
                 latitude: 37.2350, longitude: -115.8111, headingDeg: 270,
                 notes: "General Grey at command post — directing global counterattack via headset.",
                 directorNote: "Authority in his silence. He's commanding the whole planet right now.",
                 daysFromJuly2: 3.208),   // 10:00 PM PDT Jul 4 → 05:00 UTC Jul 5

        // ─────────────────────────────────────────────────────────────────────
        // SCENE 7  "Independence Day — The Battle"
        // Nevada Airspace · Earth Orbit · Area 51 Infirmary · New York
        // July 4, 1996  —  DAY / NIGHT
        // ─────────────────────────────────────────────────────────────────────

        // EXT/DAY — LA rubble, 11 AM PDT = 18:00 UTC
        ShotMeta(filename: "frame_7200.jpg",
                 scene: "7", shot: "B", intExt: "EXT", dayNight: "DAY",
                 focalLengthMM: 35,
                 locationName: "Ruins of Los Angeles, CA",
                 latitude: 34.0522, longitude: -118.2437, headingDeg: 90,
                 notes: "Survivor crawls through rubble — aftermath of alien weapon discharge.",
                 directorNote: "Wide lens low to ground. Feel the weight of the destruction. No score here.",
                 daysFromJuly2: 2.750),   // 11:00 AM PDT Jul 4 → 18:00 UTC

        // EXT/DAY — NYC exterior, 4:30 PM EDT = 20:30 UTC
        ShotMeta(filename: "frame_900.jpg",
                 scene: "7", shot: "E", intExt: "EXT", dayNight: "DAY",
                 focalLengthMM: 100,
                 locationName: "New York City",
                 latitude: 40.6892, longitude: -74.0445, headingDeg: 45,
                 notes: "Statue of Liberty — end card. Symbol of survival. Still standing.",
                 directorNote: "Same lens as the opening arrival shot. Mirror the framing exactly.",
                 daysFromJuly2: 2.854),   // 4:30 PM EDT Jul 4 → 20:30 UTC

        // EXT/NIGHT — destroyer exterior, 8:00 PM PDT = 03:00 UTC Jul 5
        ShotMeta(filename: "frame_18000.jpg",
                 scene: "7", shot: "D", intExt: "EXT", dayNight: "NIGHT",
                 focalLengthMM: 50,
                 locationName: "Area 51, Nevada",
                 latitude: 37.5, longitude: -116.0, headingDeg: 90,
                 notes: "Alien city destroyer underbelly — weapon bay open, final moments before destruction.",
                 directorNote: "The last thing we see before it's over. Operatic scale. Let it fill the frame.",
                 daysFromJuly2: 3.125),   // 8:00 PM PDT Jul 4 → 03:00 UTC Jul 5

        // INT/NIGHT — Area 51 infirmary, 9:00 PM PDT = 04:00 UTC Jul 5
        ShotMeta(filename: "frame_13000.jpg",
                 scene: "7", shot: "C", intExt: "INT", dayNight: "NIGHT",
                 focalLengthMM: 75,
                 locationName: "Area 51, Nevada",
                 latitude: 37.2350, longitude: -115.8111, headingDeg: 270,
                 notes: "Whitmore at Marilyn's bedside — Area 51 infirmary, quiet and intimate.",
                 directorNote: "He's the most powerful person on Earth and he can't save her. Don't undercut it.",
                 daysFromJuly2: 3.167),   // 9:00 PM PDT Jul 4 → 04:00 UTC Jul 5

        // INT/NIGHT — VFX reference plate, 11:00 PM PDT = 06:00 UTC Jul 5
        ShotMeta(filename: "frame_12500.jpg",
                 scene: "7", shot: "A", intExt: "INT", dayNight: "NIGHT",
                 focalLengthMM: 35,
                 locationName: "Area 51, Nevada",
                 latitude: nil, longitude: nil, headingDeg: 0,
                 notes: "Alien mothership inner hull — oval porthole, weapon charging sequence. VFX reference.",
                 directorNote: "Pure VFX reference plate. Lock off, no camera move. Comp team will handle.",
                 daysFromJuly2: 3.250),   // 11:00 PM PDT Jul 4 → 06:00 UTC Jul 5
    ]
    // swiftlint:enable line_length
}
