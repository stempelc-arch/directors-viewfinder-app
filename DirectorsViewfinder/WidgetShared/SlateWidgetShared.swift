//
//  SlateWidgetShared.swift
//  DirectorsViewfinder / SlateWidget
//
//  Shared between the app and the SlateWidget extension (both targets include
//  the WidgetShared folder). Foundation-only: the widget can't import app code,
//  so everything it needs to render lives in this snapshot, written by the app
//  into the App Group container.
//

import Foundation

// MARK: - Snapshot

/// Everything the slate widget renders for the last-opened project. The app
/// writes it whenever a project is opened or its captures change; the widget
/// only ever reads. The logo + last-capture thumbnail ride along as image
/// files next to the JSON (see SlateWidgetStore).
struct SlateWidgetSnapshot: Codable, Equatable {
    var projectID: UUID
    /// Slate PROD row — the production title (doubles as the project name).
    var productionTitle: String
    var captureCount: Int
    /// Newest capture's slate scene number (e.g. "12") — captioned under the
    /// thumbnail. Optional so older snapshots on disk still decode.
    var scene: String?
    /// Newest capture's slate shot letter (e.g. "A").
    var shot: String?
    var updatedAt: Date
}

// MARK: - Store

/// Reads/writes the snapshot + logo PNG in the shared App Group container.
/// The container is injectable so tests can point it at a temp directory.
enum SlateWidgetStore {
    static let appGroupID = "group.com.colby.DirectorsViewfinder"
    /// WidgetKit kind — must match the widget's `StaticConfiguration` kind.
    static let widgetKind = "SlateWidget"
    /// UserDefaults(suiteName: appGroupID) key holding the last-opened project UUID.
    static let lastOpenedProjectKey = "slateWidget.lastOpenedProjectID"

    static let snapshotFilename = "slate-widget-snapshot.json"
    static let logoFilename = "slate-widget-logo.png"
    static let thumbnailFilename = "slate-widget-thumb.jpg"

    static var defaultContainer: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID)
    }

    /// Writes the snapshot plus the logo PNG and last-capture thumbnail JPEG.
    /// A nil image removes any stale file, so the widget never shows a logo or
    /// capture that no longer exists.
    /// Pass `updateThumbnail: false` to update only the JSON/logo and leave the
    /// existing thumbnail file untouched (avoids a flash-of-no-thumbnail during
    /// the two-phase write in SlateWidgetBridge.write).
    static func save(_ snapshot: SlateWidgetSnapshot, logoPNG: Data?,
                     thumbnailJPEG: Data? = nil,
                     updateThumbnail: Bool = true,
                     in container: URL? = defaultContainer) {
        guard let container else { return }
        try? FileManager.default.createDirectory(at: container, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(snapshot) {
            try? data.write(to: container.appendingPathComponent(snapshotFilename), options: .atomic)
        }
        writeOrRemove(logoPNG, at: container.appendingPathComponent(logoFilename))
        if updateThumbnail {
            writeOrRemove(thumbnailJPEG, at: container.appendingPathComponent(thumbnailFilename))
        }
    }

    private static func writeOrRemove(_ data: Data?, at url: URL) {
        if let data {
            try? data.write(to: url, options: .atomic)
        } else {
            try? FileManager.default.removeItem(at: url)
        }
    }

    static func load(from container: URL? = defaultContainer) -> SlateWidgetSnapshot? {
        guard let container,
              let data = try? Data(contentsOf: container.appendingPathComponent(snapshotFilename))
        else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(SlateWidgetSnapshot.self, from: data)
    }

    static func loadLogoPNG(from container: URL? = defaultContainer) -> Data? {
        guard let container else { return nil }
        return try? Data(contentsOf: container.appendingPathComponent(logoFilename))
    }

    static func loadThumbnailJPEG(from container: URL? = defaultContainer) -> Data? {
        guard let container else { return nil }
        return try? Data(contentsOf: container.appendingPathComponent(thumbnailFilename))
    }

    /// Removes the snapshot + images (e.g. the last-opened project was deleted).
    static func clear(in container: URL? = defaultContainer) {
        guard let container else { return }
        try? FileManager.default.removeItem(at: container.appendingPathComponent(snapshotFilename))
        try? FileManager.default.removeItem(at: container.appendingPathComponent(logoFilename))
        try? FileManager.default.removeItem(at: container.appendingPathComponent(thumbnailFilename))
    }
}

// MARK: - Deep links

/// dvf://project/<uuid>/gallery   → open the project's gallery (detail page)
/// dvf://project/<uuid>/viewfinder → open the project's viewfinder
enum SlateDeepLink: Equatable {
    case gallery(projectID: UUID)
    case viewfinder(projectID: UUID)

    static let scheme = "dvf"

    var projectID: UUID {
        switch self {
        case .gallery(let id), .viewfinder(let id): return id
        }
    }

    var url: URL {
        let destination: String
        switch self {
        case .gallery: destination = "gallery"
        case .viewfinder: destination = "viewfinder"
        }
        return URL(string: "\(Self.scheme)://project/\(projectID.uuidString)/\(destination)")!
    }

    init?(url: URL) {
        guard url.scheme?.lowercased() == Self.scheme,
              url.host()?.lowercased() == "project" else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        guard parts.count == 2, let id = UUID(uuidString: parts[0]) else { return nil }
        switch parts[1].lowercased() {
        case "gallery": self = .gallery(projectID: id)
        case "viewfinder": self = .viewfinder(projectID: id)
        default: return nil
        }
    }
}
