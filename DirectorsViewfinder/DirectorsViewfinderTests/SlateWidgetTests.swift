//
//  SlateWidgetTests.swift
//  DirectorsViewfinderTests
//
//  Locks the SlateWidget's data contract: the snapshot the app writes into the
//  App Group container, the deep links the widget's tap targets emit, and the
//  Project → snapshot mapping. The store is exercised against a temp directory
//  (injectable container) so the tests never touch the real App Group.
//

import Foundation
import Testing
@testable import DirectorsViewfinder

@Suite("Slate widget snapshot store")
struct SlateWidgetStoreTests {

    private func tempContainer() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("slate-widget-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private var sample: SlateWidgetSnapshot {
        SlateWidgetSnapshot(
            projectID: UUID(uuidString: "B3E7A9D2-4C61-4F8E-9A05-1D2E3F405162")!,
            productionTitle: "Midnight Run",
            captureCount: 24,
            scene: "12",
            shot: "A",
            updatedAt: Date(timeIntervalSince1970: 1_750_000_000)
        )
    }

    @Test func snapshotRoundTripsThroughStore() throws {
        let container = try tempContainer()
        defer { try? FileManager.default.removeItem(at: container) }

        SlateWidgetStore.save(sample, logoPNG: nil, in: container)
        let loaded = SlateWidgetStore.load(from: container)
        #expect(loaded == sample)
    }

    @Test func logoRoundTripsAndNilLogoRemovesStaleFile() throws {
        let container = try tempContainer()
        defer { try? FileManager.default.removeItem(at: container) }

        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x01, 0x02])
        SlateWidgetStore.save(sample, logoPNG: png, in: container)
        #expect(SlateWidgetStore.loadLogoPNG(from: container) == png)

        // A later save with no logo must clear the old one, not leave it stale.
        SlateWidgetStore.save(sample, logoPNG: nil, in: container)
        #expect(SlateWidgetStore.loadLogoPNG(from: container) == nil)
    }

    @Test func thumbnailRoundTripsAndNilRemovesStaleFile() throws {
        let container = try tempContainer()
        defer { try? FileManager.default.removeItem(at: container) }

        let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x10, 0x20, 0x30])
        SlateWidgetStore.save(sample, logoPNG: nil, thumbnailJPEG: jpeg, in: container)
        #expect(SlateWidgetStore.loadThumbnailJPEG(from: container) == jpeg)

        // Last capture deleted → next save must clear the stale thumbnail.
        SlateWidgetStore.save(sample, logoPNG: nil, thumbnailJPEG: nil, in: container)
        #expect(SlateWidgetStore.loadThumbnailJPEG(from: container) == nil)
    }

    @Test func clearRemovesSnapshotLogoAndThumbnail() throws {
        let container = try tempContainer()
        defer { try? FileManager.default.removeItem(at: container) }

        SlateWidgetStore.save(sample, logoPNG: Data([1, 2, 3]),
                              thumbnailJPEG: Data([4, 5, 6]), in: container)
        SlateWidgetStore.clear(in: container)
        #expect(SlateWidgetStore.load(from: container) == nil)
        #expect(SlateWidgetStore.loadLogoPNG(from: container) == nil)
        #expect(SlateWidgetStore.loadThumbnailJPEG(from: container) == nil)
    }

    @Test func loadFromEmptyContainerIsNil() throws {
        let container = try tempContainer()
        defer { try? FileManager.default.removeItem(at: container) }
        #expect(SlateWidgetStore.load(from: container) == nil)
    }
}

@Suite("Slate widget deep links")
struct SlateDeepLinkTests {

    @Test func galleryLinkRoundTrips() {
        let id = UUID()
        let link = SlateDeepLink.gallery(projectID: id)
        #expect(SlateDeepLink(url: link.url) == link)
        #expect(link.url.scheme == "dvf")
        #expect(link.projectID == id)
    }

    @Test func viewfinderLinkRoundTrips() {
        let id = UUID()
        let link = SlateDeepLink.viewfinder(projectID: id)
        #expect(SlateDeepLink(url: link.url) == link)
        #expect(link.projectID == id)
    }

    @Test func rejectsForeignAndMalformedURLs() {
        let bad = [
            "https://project/\(UUID().uuidString)/gallery",   // wrong scheme
            "dvf://capture/\(UUID().uuidString)/gallery",     // wrong host
            "dvf://project/not-a-uuid/gallery",               // bad UUID
            "dvf://project/\(UUID().uuidString)/settings",    // unknown destination
            "dvf://project/\(UUID().uuidString)",             // missing destination
        ]
        for string in bad {
            let url = URL(string: string)
            #expect(url.flatMap(SlateDeepLink.init(url:)) == nil, "should reject \(string)")
        }
    }
}

@Suite("Slate deep-link router")
@MainActor
struct SlateDeepLinkRouterTests {

    @Test func recLinkArrivesAsViewfinderOnceForItsProjectOnly() {
        let router = SlateDeepLinkRouter()
        let id = UUID()
        #expect(router.handle(SlateDeepLink.viewfinder(projectID: id).url))

        #expect(router.consumeArrival(at: UUID()) == nil)          // someone else's page
        #expect(router.consumeArrival(at: id) == .viewfinder)      // the linked page
        #expect(router.consumeArrival(at: id) == nil)              // consumed — no re-fire
    }

    @Test func galleryLinkArrivesAsGallery() {
        let router = SlateDeepLinkRouter()
        let id = UUID()
        #expect(router.handle(SlateDeepLink.gallery(projectID: id).url))
        #expect(router.consumeArrival(at: id) == .gallery)
    }

    @Test func nonSlateURLIsIgnored() {
        let router = SlateDeepLinkRouter()
        #expect(!router.handle(URL(string: "https://example.com/project")!))
        #expect(router.pendingProjectID == nil)
    }
}

@Suite("Slate widget bridge mapping")
@MainActor
struct SlateWidgetBridgeTests {

    @Test func snapshotMapsTitleAndCaptureCount() {
        let project = Project(name: "Fallback Name")
        project.productionTitle = "Midnight Run"

        let snap = SlateWidgetBridge.snapshot(for: project)
        #expect(snap.projectID == project.id)
        #expect(snap.productionTitle == "Midnight Run")
        #expect(snap.captureCount == 0)
        #expect(snap.scene == nil)
        #expect(snap.shot == nil)
    }

    @Test func snapshotTakesSceneAndShotFromNewestCapture() {
        let project = Project(name: "Scout Day")
        let older = Capture(createdAt: Date(timeIntervalSince1970: 1_000),
                            kind: "photo", originalFilename: "old.heic",
                            scene: "3", shot: "B")
        let newer = Capture(createdAt: Date(timeIntervalSince1970: 2_000),
                            kind: "photo", originalFilename: "new.heic",
                            scene: "12", shot: "A")
        project.captures = [older, newer]

        let snap = SlateWidgetBridge.snapshot(for: project)
        #expect(snap.captureCount == 2)
        #expect(snap.scene == "12")
        #expect(snap.shot == "A")
    }

    @Test func emptyProductionTitleFallsBackToProjectName() {
        let project = Project(name: "Scout Day")
        project.productionTitle = ""
        let snap = SlateWidgetBridge.snapshot(for: project)
        #expect(snap.productionTitle == "Scout Day")
    }

    @Test func thumbnailSnapshotCarriesFramingFields() {
        let capture = Capture(originalFilename: "latest.heic")
        capture.fovRatio = 1.8
        capture.captureAspectRatioID = "2.39"

        let snap = SlateWidgetBridge.ThumbnailSnapshot(capture)

        #expect(snap.fovRatio == 1.8)
        #expect(snap.request.fovRatio == 1.8)
        #expect(snap.request.aspectID == "2.39")
    }

    /// The widget crops base + overlays to the aspect resolved from the request id.
    /// A synthesized native-desqueeze id ("ana2.66") must resolve to its real ratio,
    /// not fall back to a standard aspect — the cause of the wrong-aspect widget
    /// thumbnail for anamorphic captures.
    @Test func anamorphicAspectIDResolvesToNativeRatio() {
        let capture = Capture(originalFilename: "ana.heic")
        capture.captureAspectRatioID = "ana2.66"

        let snap = SlateWidgetBridge.ThumbnailSnapshot(capture)
        #expect(snap.request.aspectID == "ana2.66")

        let resolved = AnamorphicEngine.resolveAspect(id: snap.request.aspectID)
        #expect(resolved != nil)
        #expect(abs((resolved?.ratio ?? 0) - 2.66) < 0.001)
    }
}
