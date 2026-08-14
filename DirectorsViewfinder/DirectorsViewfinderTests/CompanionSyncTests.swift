//
//  CompanionSyncTests.swift
//  DirectorsViewfinderTests
//
//  Guards the camera/iPad companion sync contract.
//

import Foundation
import MultipeerConnectivity
import SwiftData
import Testing
@testable import DirectorsViewfinder

@Suite("Companion sync snapshots")
struct CompanionSyncSnapshotTests {

    @Test("Capture snapshot carries slate metadata and only the assets the companion displays")
    func captureSnapshotMetadataAndAssets() {
        let cap = Capture(originalFilename: "master.dng")
        cap.id = UUID(uuidString: "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA")!
        cap.proxyFilename = "proxy.jpg"
        cap.gradedFilename = "graded.heic"
        cap.logFilename = "log.heic"
        cap.processedFilename = "proxy.jpg"
        cap.standInFilename = "standin.png"
        cap.sunOverlayFilename = "sun.png"
        cap.scene = "12"
        cap.shot = "A"
        cap.intExt = "INT"
        cap.dayNight = "DAY"
        cap.directorNote = "Push in on reveal"
        cap.notes = "Hold for flare"
        cap.lensName = "Cooke 32mm"
        cap.focalLengthMM = 32
        cap.locationName = "Stage 4"

        let snapshot = CompanionCaptureSnapshot(capture: cap, projectID: nil)

        #expect(snapshot.scene == "12")
        #expect(snapshot.shot == "A")
        #expect(snapshot.directorNote == "Push in on reveal")
        #expect(snapshot.notes == "Hold for flare")
        #expect(snapshot.lensName == "Cooke 32mm")
        #expect(snapshot.focalLengthMM == 32)
        #expect(snapshot.locationName == "Stage 4")
        // Master + the separable overlay layers (sun/stand-in) cross the wire.
        #expect(snapshot.assetNames == ["graded.heic", "sun.png", "standin.png"])
    }

    @Test("Capture snapshot falls back to the master when there's no graded layer (RAW/legacy)")
    func captureSnapshotAssetFallsBackToMaster() {
        let cap = Capture(originalFilename: "master.dng")

        let snapshot = CompanionCaptureSnapshot(capture: cap, projectID: nil)

        #expect(snapshot.assetNames == ["master.dng"])
        #expect(snapshot.thumbRequest.sourceName == "master.dng")
        #expect(snapshot.thumbRequest.isRAW)
    }

    @Test("Capture snapshot resolves stale aspect ids from the captured aspect label")
    func captureSnapshotAspectFallbackUsesLabel() {
        let cap = Capture(originalFilename: "master.heic")
        cap.captureAspectRatioID = "1.85"
        cap.ovAspectLabel = "2.67:1"

        let snapshot = CompanionCaptureSnapshot(capture: cap, projectID: nil)

        #expect(abs(snapshot.displayAspectRatio - 2.67) < 0.01)
        #expect(snapshot.thumbRequest.aspectID == "ana2.67")
    }

    @Test("Project snapshot sorts captures newest first")
    func projectSnapshotCaptureSort() {
        let old = Capture(id: UUID(), createdAt: Date(timeIntervalSince1970: 100), originalFilename: "old.jpg")
        let new = Capture(id: UUID(), createdAt: Date(timeIntervalSince1970: 200), originalFilename: "new.jpg")
        let project = Project(name: "Feature", captures: [old, new])

        let snapshot = CompanionProjectSnapshot(project: project)

        #expect(snapshot.captures.map(\.originalFilename) == ["new.jpg", "old.jpg"])
    }

    @Test("Envelope round-trips through JSON")
    func envelopeCodableRoundTrip() throws {
        let capture = CompanionCaptureSnapshot(
            id: UUID(),
            projectID: UUID(),
            createdAt: Date(timeIntervalSince1970: 1_800_000_000),
            kind: "still",
            originalFilename: "still.dng",
            proxyFilename: "proxy.jpg",
            gradedFilename: nil,
            logFilename: nil,
            scene: "9",
            shot: "C",
            intExt: "EXT",
            dayNight: "NIGHT",
            directorNote: "Rain gag",
            notes: "Protect lens",
            lensName: "Zeiss 50mm",
            focalLengthMM: 50,
            lensSetName: "Supers",
            locationName: "Alley",
            latitude: 34.0,
            longitude: -118.0,
            gradeLUTID: "look.cube",
            gradeCameraID: "alexaminilf",
            assetNames: ["proxy.jpg", "still.dng"]
        )
        let envelope = CompanionSyncEnvelope(kind: .captureUpsert, capture: capture)

        let data = try JSONEncoder().encode(envelope)
        let decoded = try JSONDecoder().decode(CompanionSyncEnvelope.self, from: data)

        #expect(decoded.kind == .captureUpsert)
        #expect(decoded.capture == capture)
    }

    @Test("Focus and hello-manifest envelopes round-trip through JSON")
    func focusAndHelloRoundTrip() throws {
        let projectID = UUID()
        let focusEnvelope = CompanionSyncEnvelope(kind: .projectFocus,
                                                  focus: CompanionProjectFocus(projectID: projectID))
        let decodedFocus = try JSONDecoder().decode(CompanionSyncEnvelope.self,
                                                    from: JSONEncoder().encode(focusEnvelope))
        #expect(decodedFocus.kind == .projectFocus)
        #expect(decodedFocus.focus?.projectID == projectID)

        let hello = CompanionHello(role: .companion, deviceName: "Pad",
                                   protocolVersion: CompanionSync.appProtocolVersion,
                                   assetNames: ["a.heic", "b.png"])
        let helloEnvelope = CompanionSyncEnvelope(kind: .hello, hello: hello)
        let decodedHello = try JSONDecoder().decode(CompanionSyncEnvelope.self,
                                                    from: JSONEncoder().encode(helloEnvelope))
        #expect(decodedHello.hello?.assetNames == ["a.heic", "b.png"])
    }
}

@MainActor
@Suite("Companion focus & asset cache", .serialized)
struct CompanionFocusTests {

    private func makeCapture(id: UUID = UUID(), projectID: UUID?, name: String,
                             createdAt: Date = .now) -> CompanionCaptureSnapshot {
        CompanionCaptureSnapshot(
            id: id, projectID: projectID, createdAt: createdAt, kind: "still",
            originalFilename: name, proxyFilename: nil, gradedFilename: nil, logFilename: nil,
            scene: "", shot: "", intExt: "", dayNight: "",
            directorNote: "", notes: "", lensName: "", focalLengthMM: 32,
            lensSetName: "", locationName: "", latitude: nil, longitude: nil,
            gradeLUTID: nil, gradeCameraID: nil, assetNames: [name]
        )
    }

    private func makeProject(id: UUID = UUID(), name: String, updatedAt: Date,
                             captureNames: [String]) -> CompanionProjectSnapshot {
        CompanionProjectSnapshot(
            id: id, name: name, productionTitle: name, director: "", dp: "",
            updatedAt: updatedAt,
            captures: captureNames.map { makeCapture(projectID: id, name: $0) }
        )
    }

    private func clearPersistedFocus() {
        UserDefaults.standard.removeObject(forKey: CompanionSyncService.activeProjectDefaultsKey)
    }

    @Test("A projectFocus envelope switches the visible captures; snapshots alone don't steal focus")
    func focusSwitchesAndSnapshotsDoNot() {
        clearPersistedFocus()
        defer { clearPersistedFocus() }
        let service = CompanionSyncService(role: .companion, displayName: "TestPad")
        let a = makeProject(name: "A", updatedAt: Date(timeIntervalSince1970: 2_000), captureNames: ["a1.heic"])
        let b = makeProject(name: "B", updatedAt: Date(timeIntervalSince1970: 1_000), captureNames: ["b1.heic"])
        service.seed(projects: [a, b], captures: [])
        #expect(service.receivedCaptures.map(\.originalFilename) == ["a1.heic"])

        // A rebroadcast of project B (e.g. on reconnect) must NOT switch the view.
        var b2 = b
        b2.captures = [makeCapture(projectID: b.id, name: "b2.heic")]
        service.receive(CompanionSyncEnvelope(kind: .projectSnapshot, project: b2))
        #expect(service.receivedCaptures.map(\.originalFilename) == ["a1.heic"])

        // The camera declaring focus on B is what switches — using the stored snapshot.
        service.receive(CompanionSyncEnvelope(kind: .projectFocus,
                                              focus: CompanionProjectFocus(projectID: b.id)))
        #expect(service.receivedCaptures.map(\.originalFilename) == ["b2.heic"])
        #expect(UserDefaults.standard.string(forKey: CompanionSyncService.activeProjectDefaultsKey) == b.id.uuidString)

        // Once B is focused, B's snapshots refresh the visible list again.
        var b3 = b
        b3.captures = [makeCapture(projectID: b.id, name: "b3.heic")]
        service.receive(CompanionSyncEnvelope(kind: .projectSnapshot, project: b3))
        #expect(service.receivedCaptures.map(\.originalFilename) == ["b3.heic"])
    }

    @Test("Seeding prefers the persisted focused project over recency order")
    func seedPrefersPersistedFocus() {
        clearPersistedFocus()
        defer { clearPersistedFocus() }
        let service = CompanionSyncService(role: .companion, displayName: "TestPad")
        let a = makeProject(name: "A", updatedAt: Date(timeIntervalSince1970: 2_000), captureNames: ["a1.heic"])
        let b = makeProject(name: "B", updatedAt: Date(timeIntervalSince1970: 1_000), captureNames: ["b1.heic"])
        UserDefaults.standard.set(b.id.uuidString, forKey: CompanionSyncService.activeProjectDefaultsKey)

        service.seed(projects: [a, b], captures: [])

        #expect(service.receivedCaptures.map(\.originalFilename) == ["b1.heic"])
    }

    @Test("A companion hello manifest marks those assets as already on the peer and triggers the rebroadcast")
    func helloManifestSeedsSentAssets() {
        let service = CompanionSyncService(role: .camera, displayName: "TestPhone")
        var connectedFired = false
        service.onPeerConnected = { connectedFired = true }
        let peer = MCPeerID(displayName: "TestPad")
        let hello = CompanionHello(role: .companion, deviceName: "TestPad",
                                   protocolVersion: CompanionSync.appProtocolVersion,
                                   assetNames: ["cached1.heic", "cached2.png"])

        service.receive(CompanionSyncEnvelope(kind: .hello, hello: hello), from: peer)

        #expect(service.sentAssetNames[peer] == ["cached1.heic", "cached2.png"])
        #expect(connectedFired)
    }

    @Test("Local asset manifest lists files in the capture store")
    func localManifestListsStoreFiles() throws {
        let name = "manifest-test-\(UUID().uuidString).dat"
        let url = CaptureStore.url(for: name)
        try Data([0x1]).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        #expect(CompanionSyncService.localAssetManifest().contains(name))
    }

    @Test("Only the latest focus is kept while disconnected")
    func queuedFocusDeduplicates() {
        let service = CompanionSyncService(role: .camera, displayName: "TestPhone")
        service.sendProjectFocus(UUID())
        service.sendProjectFocus(UUID())
        #expect(service.queuedEnvelopeCount == 1)
    }
}

@MainActor
@Suite("Companion sync persistence")
struct CompanionSyncPersistenceTests {

    private func makeContext() throws -> ModelContext {
        let schema = Schema([
            Project.self, LensSet.self, Lens.self,
            Capture.self, CameraBody.self, ProjectLocation.self
        ])
        let config = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: config)
        return ModelContext(container)
    }

    @Test("Applying a project snapshot creates project and captures")
    func applyProjectSnapshot() throws {
        let context = try makeContext()
        let projectID = UUID()
        let captureID = UUID()
        let capture = CompanionCaptureSnapshot(
            id: captureID,
            projectID: projectID,
            createdAt: Date(timeIntervalSince1970: 2_000),
            kind: "still",
            originalFilename: "still.dng",
            proxyFilename: "proxy.jpg",
            gradedFilename: "graded.heic",
            logFilename: "log.heic",
            scene: "3",
            shot: "B",
            intExt: "INT",
            dayNight: "MAGIC HOUR",
            directorNote: "Catch reflection",
            notes: "Dim practicals",
            lensName: "Leitz 40mm",
            focalLengthMM: 40,
            lensSetName: "Primes",
            locationName: "Kitchen",
            latitude: 40.7,
            longitude: -74.0,
            gradeLUTID: "print.cube",
            gradeCameraID: "venice2",
            assetNames: ["proxy.jpg", "still.dng"]
        )
        let project = CompanionProjectSnapshot(
            id: projectID,
            name: "Scout",
            productionTitle: "Night Moves",
            director: "A. Director",
            dp: "D. P.",
            updatedAt: Date(timeIntervalSince1970: 3_000),
            captures: [capture]
        )

        CompanionSyncHub.apply(project, in: context)

        let projects = try context.fetch(FetchDescriptor<Project>())
        let captures = try context.fetch(FetchDescriptor<Capture>())
        #expect(projects.count == 1)
        #expect(projects.first?.id == projectID)
        #expect(projects.first?.productionTitle == "Night Moves")
        #expect(captures.count == 1)
        #expect(captures.first?.id == captureID)
        #expect(captures.first?.project?.id == projectID)
        #expect(captures.first?.scene == "3")
        #expect(captures.first?.directorNote == "Catch reflection")
        #expect(captures.first?.proxyFilename == "proxy.jpg")
    }

    @Test("Applying a project snapshot purges captures no longer in that project")
    func applyProjectSnapshotPurgesStaleCaptures() throws {
        let context = try makeContext()
        let projectID = UUID()
        let stale = Capture(
            id: UUID(),
            createdAt: Date(timeIntervalSince1970: 1_000),
            originalFilename: "stale.dng"
        )
        let freshID = UUID()
        let project = Project(id: projectID, name: "Current", captures: [stale])
        stale.project = project
        context.insert(project)
        context.insert(stale)
        try context.save()

        let fresh = CompanionCaptureSnapshot(
            id: freshID,
            projectID: projectID,
            createdAt: Date(timeIntervalSince1970: 2_000),
            kind: "still",
            originalFilename: "fresh.dng",
            proxyFilename: nil,
            gradedFilename: nil,
            logFilename: nil,
            scene: "8",
            shot: "A",
            intExt: "INT",
            dayNight: "DAY",
            directorNote: "",
            notes: "",
            lensName: "32mm",
            focalLengthMM: 32,
            lensSetName: "",
            locationName: "",
            latitude: nil,
            longitude: nil,
            gradeLUTID: nil,
            gradeCameraID: nil,
            assetNames: ["fresh.dng"]
        )
        let snapshot = CompanionProjectSnapshot(
            id: projectID,
            name: "Current",
            productionTitle: "Current",
            director: "",
            dp: "",
            updatedAt: Date(timeIntervalSince1970: 3_000),
            captures: [fresh]
        )

        CompanionSyncHub.apply(snapshot, in: context)

        let captures = try context.fetch(FetchDescriptor<Capture>())
        #expect(captures.map(\.id) == [freshID])
        #expect(project.captures.map(\.id) == [freshID])
    }

    @Test("Applying a metadata patch updates an existing capture")
    func applyMetadataPatch() throws {
        let context = try makeContext()
        let cap = Capture(originalFilename: "still.dng")
        context.insert(cap)
        try context.save()

        let patch = CompanionCaptureMetadataPatch(
            captureID: cap.id,
            projectID: nil,
            scene: "21",
            shot: "D",
            intExt: "EXT",
            dayNight: "NIGHT",
            directorNote: "Hold after action",
            notes: "Smoke pass",
            locationName: "Rooftop"
        )

        CompanionSyncHub.apply(patch, in: context)

        #expect(cap.scene == "21")
        #expect(cap.shot == "D")
        #expect(cap.intExt == "EXT")
        #expect(cap.dayNight == "NIGHT")
        #expect(cap.directorNote == "Hold after action")
        #expect(cap.notes == "Smoke pass")
        #expect(cap.locationName == "Rooftop")
    }
}
