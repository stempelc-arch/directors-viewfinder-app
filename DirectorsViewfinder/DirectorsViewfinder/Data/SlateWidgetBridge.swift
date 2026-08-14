//
//  SlateWidgetBridge.swift
//  DirectorsViewfinder
//
//  App side of the SlateWidget: tracks the last-opened project, writes the
//  widget's snapshot (+ logo) into the App Group container, and routes the
//  widget's deep links (dvf://project/<uuid>/gallery|viewfinder) into the
//  projects navigation stack.
//

import Foundation
import SwiftData
import SwiftUI
import WidgetKit

// MARK: - Snapshot writer

enum SlateWidgetBridge {

    /// Records `project` as the widget's "last opened" project and refreshes
    /// the widget. Call whenever a project page or its viewfinder is opened.
    @MainActor
    static func projectOpened(_ project: Project) {
        UserDefaults(suiteName: SlateWidgetStore.appGroupID)?
            .set(project.id.uuidString, forKey: SlateWidgetStore.lastOpenedProjectKey)
        write(project)
    }

    /// Re-snapshots the tracked project (capture counts change without the
    /// project page reappearing — viewfinder sessions, deletes, backgrounding).
    /// Clears the widget if the tracked project no longer exists.
    @MainActor
    static func refresh(using context: ModelContext) {
        guard let idString = UserDefaults(suiteName: SlateWidgetStore.appGroupID)?
                .string(forKey: SlateWidgetStore.lastOpenedProjectKey),
              let projectID = UUID(uuidString: idString)
        else { return }

        var descriptor = FetchDescriptor<Project>(predicate: #Predicate { $0.id == projectID })
        descriptor.fetchLimit = 1
        if let project = try? context.fetch(descriptor).first {
            write(project)
        } else {
            SlateWidgetStore.clear()
            WidgetCenter.shared.reloadAllTimelines()
        }
    }

    /// Pure snapshot mapping — kept separate so tests can pin it.
    static func snapshot(for project: Project) -> SlateWidgetSnapshot {
        let newest = project.captures.max { $0.createdAt < $1.createdAt }
        return SlateWidgetSnapshot(
            projectID: project.id,
            productionTitle: project.productionTitle.isEmpty ? project.name : project.productionTitle,
            captureCount: project.captures.count,
            scene: newest?.scene,
            shot: newest?.shot,
            updatedAt: .now
        )
    }

    /// Everything the off-main thumbnail render needs, snapshotted from the
    /// capture on the main actor (SwiftData models aren't Sendable).
    struct ThumbnailSnapshot: Sendable {
        let request: CaptureRenderer.ThumbRequest
        let fovRatio: Double
        let sunOverlayFilename: String?
        let standInFilename: String?
        let sky: SunOverlayRenderer.Snapshot?

        @MainActor
        init(_ capture: Capture) {
            request            = CaptureRenderer.thumbRequest(for: capture)
            fovRatio           = capture.fovRatio
            sunOverlayFilename = capture.sunOverlayFilename
            standInFilename    = capture.standInFilename
            sky                = SunOverlayRenderer.Snapshot(capture)
        }
    }

    /// The widget's last-capture image: the SAME composite the gallery detail
    /// shows — graded cinema frame + sun/moon overlay + stand-in. Runs OFF the
    /// main actor from a plain snapshot: an uncached base render can be a full
    /// capture develop, which used to hitch project navigation when it ran on
    /// main. Serialized through the gallery's ThumbnailLoader so it never
    /// competes with a burst of gallery develops.
    static func thumbnailJPEG(from snap: ThumbnailSnapshot,
                              maxDimension: CGFloat = 640) async -> Data? {
        guard var image = await CaptureRenderer.ThumbnailLoader.shared
            .load(snap.request, maxDimension: maxDimension) else { return nil }

        // Overlays are stored/re-rendered full-frame; crop to the cinema aspect so
        // they align with the framed base (mirrors CaptureDetailView/PDFReporter).
        // Resolve from the request's aspect id — the SAME fully-resolved id the base
        // was cropped to — so anamorphic/native-desqueeze overlays land on the base.
        var overlays: [(UIImage, CGFloat)] = []
        let aspect = AnamorphicEngine.resolveAspect(id: snap.request.aspectID) ?? AspectRatio.standard
        if let raw = CaptureStore.overlayImage(named: snap.sunOverlayFilename) {
            let full = snap.sky.flatMap { SunOverlayRenderer.render(snapshot: $0, size: raw.size) } ?? raw
            overlays.append((CaptureRenderer.cinemaFramed(full, fovRatio: snap.fovRatio,
                                                          aspect: aspect, opaque: false), 1.0))
        }
        if let standIn = CaptureStore.overlayImage(named: snap.standInFilename) {
            // Same default opacity LayerComposer uses for the stand-in layer.
            overlays.append((CaptureRenderer.cinemaFramed(standIn, fovRatio: snap.fovRatio,
                                                          aspect: aspect, opaque: false), 0.4))
        }
        if !overlays.isEmpty {
            let fmt = UIGraphicsImageRendererFormat.default()
            fmt.scale = 1
            let base = image
            image = UIGraphicsImageRenderer(size: base.size, format: fmt).image { _ in
                let rect = CGRect(origin: .zero, size: base.size)
                base.draw(in: rect)
                for (layer, alpha) in overlays {
                    layer.draw(in: rect, blendMode: .normal, alpha: alpha)
                }
            }
        }
        return image.jpegData(compressionQuality: 0.85)
    }

    /// Writes the snapshot + logo synchronously (tiny JSON — negligible on main),
    /// then develops the thumbnail off-main and reloads the widget a second time.
    ///
    /// Phase 1 is on the main actor so it isn't delayed by background thumbnail
    /// work from a prior write — the widget's title/count/scene update immediately.
    /// Phase 2 follows once the image render completes.
    @MainActor
    private static func write(_ project: Project) {
        let snap = snapshot(for: project)
        let logo = project.productionLogoData
        let newest = project.captures.max { $0.createdAt < $1.createdAt }
        let thumbSnap = newest.map(ThumbnailSnapshot.init)

        // Phase 1: write text + logo right now on main.
        // On a project switch, remove the stale thumbnail so the widget doesn't
        // show the old project's frame under the new project's title.
        // On a same-project update (count change), leave the existing thumbnail.
        let isSwitch = SlateWidgetStore.load()?.projectID != snap.projectID
        SlateWidgetStore.save(snap, logoPNG: logo, updateThumbnail: isSwitch)
        WidgetCenter.shared.reloadAllTimelines()

        // Phase 2: render the thumbnail off-main, then overwrite + reload again.
        guard let thumbSnap else { return }
        Task.detached(priority: .userInitiated) {
            let jpeg = await thumbnailJPEG(from: thumbSnap)
            SlateWidgetStore.save(snap, logoPNG: logo, thumbnailJPEG: jpeg)
            WidgetCenter.shared.reloadAllTimelines()
        }
    }
}

// MARK: - Deep-link router

/// Hands a widget deep link from `onOpenURL` (RootView) to the projects stack.
/// `ProjectListView` consumes `pendingProjectID` by pushing the project;
/// `ProjectDetailView` consumes `openViewfinderOnArrival` on appear.
@MainActor
final class SlateDeepLinkRouter: ObservableObject {
    static let shared = SlateDeepLinkRouter()

    @Published var pendingProjectID: UUID?
    var openViewfinderOnArrival = false

    /// Returns true when the URL was a slate deep link and is now pending.
    @discardableResult
    func handle(_ url: URL) -> Bool {
        guard let link = SlateDeepLink(url: url) else { return false }
        if case .viewfinder = link { openViewfinderOnArrival = true }
        else { openViewfinderOnArrival = false }
        pendingProjectID = link.projectID
        return true
    }

    /// What a consumed deep link asked the project page to do.
    enum Arrival { case gallery, viewfinder }

    /// Called by ProjectDetailView once it's showing the linked project.
    /// Returns the link's destination (nil = the link wasn't for this project)
    /// and clears the pending state.
    func consumeArrival(at projectID: UUID) -> Arrival? {
        guard pendingProjectID == projectID else { return nil }
        let arrival: Arrival = openViewfinderOnArrival ? .viewfinder : .gallery
        pendingProjectID = nil
        openViewfinderOnArrival = false
        return arrival
    }
}
