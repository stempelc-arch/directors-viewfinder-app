//
//  CompanionSyncProtocol.swift
//  DirectorsViewfinder
//
//  Wire format for the iPad companion link.
//

import Foundation

enum CompanionSync {
    static let serviceType = "dvf-sync"
    // v3: removed the capture cameraUnit slate field from the wire format.
    static let appProtocolVersion = 3
}

/// Remembers asset filenames whose full-quality develop failed (typically
/// because the Multipeer transfer never finished/dropped, so the master file
/// genuinely isn't on disk yet). Without this, `CompanionCaptureThumbnail`
/// re-attempts — and `CaptureRenderer` re-logs — the SAME failing develop
/// every time its view remounts (e.g. the sidebar-toggle tap rebuilds the
/// whole detail pane), even though nothing about the missing file changed.
/// `clear(_:)` is called once a resource with that name actually finishes
/// downloading, so a later successful re-transfer gets a fresh attempt.
enum CompanionAssetFailureTracker {
    nonisolated(unsafe) private static var failedNames: Set<String> = []
    private static let lock = NSLock()

    static func hasFailed(_ name: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return failedNames.contains(name)
    }

    static func markFailed(_ name: String) {
        lock.lock(); defer { lock.unlock() }
        failedNames.insert(name)
    }

    static func clear(_ name: String) {
        lock.lock(); defer { lock.unlock() }
        failedNames.remove(name)
    }
}

enum CompanionSyncRole: String, Codable {
    case camera
    case companion
}

enum CompanionSyncEnvelopeKind: String, Codable {
    case hello
    case projectSnapshot
    case captureUpsert
    case captureDelete
    case metadataPatch
    case reviewOpen
    case reviewClose
    case reviewSave
    case projectFocus
}

struct CompanionSyncEnvelope: Codable {
    var id: UUID = UUID()
    var kind: CompanionSyncEnvelopeKind
    var sentAt: Date = .now
    var project: CompanionProjectSnapshot?
    var capture: CompanionCaptureSnapshot?
    var patch: CompanionCaptureMetadataPatch?
    var reviewCommand: CompanionReviewCommand?
    var hello: CompanionHello?
    var focus: CompanionProjectFocus?
}

struct CompanionHello: Codable {
    var role: CompanionSyncRole
    var deviceName: String
    var protocolVersion: Int
    /// Companion → camera only: every asset filename the companion already has
    /// in its on-disk capture store. The camera seeds its per-peer "already
    /// sent" set from this, so a reconnect (or a camera-app relaunch, which
    /// wipes the in-memory set) never re-transfers multi-MB masters the iPad
    /// is already caching. nil from cameras and protocol-v1 peers.
    var assetNames: [String]? = nil
}

/// Camera → companion: "this is the project I'm working in right now."
/// Snapshots alone can't carry that signal — a reconnect rebroadcasts EVERY
/// project, so whichever snapshot lands last would win. The companion switches
/// its visible capture list on this envelope and on nothing else.
struct CompanionProjectFocus: Codable, Equatable {
    var projectID: UUID
}

struct CompanionProjectSnapshot: Codable, Identifiable, Equatable {
    var id: UUID
    var name: String
    var productionTitle: String
    var director: String
    var dp: String
    var updatedAt: Date
    var captures: [CompanionCaptureSnapshot]
    /// Named locations set up on the project, oldest first — feeds the
    /// companion's LOCATION dropdown so it lists the same options as the
    /// camera app instead of accepting free text.
    var locations: [String] = []
    var frameGuideIDs: [String] = []
    var frameGuideColors: [String: String] = [:]
}

struct CompanionCaptureSnapshot: Codable, Identifiable, Equatable {
    var id: UUID
    var projectID: UUID?
    var createdAt: Date
    var kind: String
    var originalFilename: String
    var proxyFilename: String?
    var gradedFilename: String?
    var logFilename: String?
    var scene: String
    var shot: String
    var intExt: String
    var dayNight: String
    var directorNote: String
    var notes: String
    /// Camera movement label (`CameraMovement.rawValue`). Empty = none. The
    /// default lets labeled callers omit it; cross-version decode is not a concern
    /// (protocol v2 = same-build peers, so the key is always present on the wire).
    var cameraMovement: String = ""
    var lensName: String
    var focalLengthMM: Double
    var lensSetName: String
    var locationName: String
    var latitude: Double?
    var longitude: Double?
    var gradeLUTID: String?
    var gradeCameraID: String?
    /// FOV/aspect the shot was framed at — needed to reproduce the SAME cinema
    /// crop (`CaptureRenderer.cinemaFramed`) the camera applied, since the
    /// companion only receives the full-sensor master, not a pre-cropped image.
    var fovRatio: Double = 1.0
    var captureAspectRatioID: String = "1.85"
    /// Display strings for the companion's Technical Information card — the
    /// same snapshot fields the camera's own gallery detail shows (`Capture.
    /// ovCameraName/ovFormatName/ovAspectLabel`). Defaulted for older peers.
    var ovCameraName: String = ""
    var ovFormatName: String = ""
    var ovAspectLabel: String = ""
    var anamorphicSqueeze: Double = 1.0
    var cameraPitch: Double?
    var cameraRoll: Double?
    var standInFilename: String?
    /// The Color Pipeline chain, PRE-RESOLVED on the phone (`ColorRecipe.
    /// chainNodes(for:)`) rather than re-derived on the companion: a user-
    /// uploaded LUT's file only exists on the phone's local disk, so the
    /// companion can't classify/name it itself. Empty for older peers, which
    /// falls back to a local (possibly-inaccurate) re-derivation.
    var colorChainNodes: [ColorRecipe.ChainNode] = []
    var headingDeg: Double?
    var capturedSunHeadingDeg: Double?
    var capturedHFOVDeg: Double?
    var skyBody: String = "sun"
    var sunAzimuth: Double?
    var sunAltitude: Double?
    var sunPhase: String?
    var shadowAzimuth: Double?
    var shadowLengthFactor: Double?
    var sunriseTimestamp: Double?
    var sunsetTimestamp: Double?
    var solarNoonTimestamp: Double?
    var sunFinderTimestamp: Double?
    var sunOverlayFilename: String?
    var frameGuideIDs: [String] = []
    var frameGuideColors: [String: String] = [:]
    var assetNames: [String]
    /// A tiny, heavily-compressed JPEG (~160px, low quality) carried INLINE in
    /// the metadata envelope, not as a separate `sendResource` transfer. The
    /// full master can be multiple MB and take real time over Multipeer; this
    /// rides along with the (already fast) metadata send so the companion has
    /// something to show the instant a capture arrives, then swaps to full
    /// quality once the real asset lands. nil for older peers/protocol versions.
    var previewJPEG: Data? = nil
}

struct CompanionCaptureMetadataPatch: Codable, Equatable {
    var captureID: UUID
    var projectID: UUID?
    var scene: String
    var shot: String
    var intExt: String
    var dayNight: String
    var directorNote: String
    var notes: String
    var locationName: String
    /// Camera movement label (`CameraMovement.rawValue`). Defaulted so existing
    /// labeled call sites and older peers keep working.
    var movement: String = ""
    var modifiedAt: Date = .now
}

struct CompanionReviewCommand: Codable, Equatable {
    var captureID: UUID
}

extension CompanionCaptureSnapshot {
    var displayAspectRatio: Double {
        (AnamorphicEngine.resolveCapturedAspect(id: captureAspectRatioID,
                                                label: ovAspectLabel) ?? AspectRatio.standard).ratio
    }

    var sunData: SunData? {
        if let sunAzimuth, let sunAltitude, let sunPhase, let shadowAzimuth {
            return SunData(
                azimuth: sunAzimuth,
                altitude: sunAltitude,
                phase: sunPhase,
                shadowAzimuth: shadowAzimuth,
                shadowLengthFactor: shadowLengthFactor,
                sunriseAzimuth: nil,
                sunsetAzimuth: nil,
                sunriseTime: sunriseTimestamp.map { Date(timeIntervalSince1970: $0) },
                sunsetTime: sunsetTimestamp.map { Date(timeIntervalSince1970: $0) },
                solarNoonTime: solarNoonTimestamp.map { Date(timeIntervalSince1970: $0) }
            )
        }

        guard let latitude, let longitude else { return nil }
        return SolarCalculator.compute(latitude: latitude, longitude: longitude, date: celestialDate)
    }

    var celestialDate: Date {
        sunFinderTimestamp.map { Date(timeIntervalSince1970: $0) } ?? createdAt
    }

    /// Moon position + phase at the capture's location and `celestialDate`. Mirrors
    /// `Capture.moonData` so the iPad companion can render the same "Sky" data + the
    /// shadow-map moon track from the synced snapshot alone, no extra sync needed.
    var moonData: MoonData? {
        guard let latitude, let longitude else { return nil }
        return MoonCalculator.compute(latitude: latitude, longitude: longitude, date: celestialDate)
    }

    var metadataFingerprint: String {
        [
            scene,
            shot,
            intExt,
            dayNight,
            directorNote,
            notes,
            locationName,
            cameraMovement
        ]
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .joined(separator: "\u{1F}")
    }

    /// The ONE file the companion needs on disk to render this capture at full
    /// quality: the pre-baked graded HEIC when the camera used the two-layer
    /// fast-capture path, else the RAW/legacy master. This mirrors exactly the
    /// precedence `CaptureRenderer.render`/`thumbnail(for:)` already use for
    /// on-device captures, so re-deriving color on the iPad is never needed —
    /// only the crop (`fovRatio`/`captureAspectRatioID`) is reprocessed locally.
    var thumbRequest: CaptureRenderer.ThumbRequest {
        let source = gradedFilename ?? originalFilename
        let aspect = AnamorphicEngine.resolveCapturedAspect(id: captureAspectRatioID,
                                                            label: ovAspectLabel) ?? AspectRatio.standard
        return CaptureRenderer.ThumbRequest(
            id: id,
            sourceName: source,
            proxyName: nil,
            isRAW: CaptureStore.isRAW(source),
            gradeLUTID: gradeLUTID,
            gradeCameraID: gradeCameraID,
            fovRatio: fovRatio,
            aspectID: aspect.id,
            gradedName: gradedFilename,
            logName: nil
        )
    }

    var metadataPatch: CompanionCaptureMetadataPatch {
        CompanionCaptureMetadataPatch(
            captureID: id,
            projectID: projectID,
            scene: scene,
            shot: shot,
            intExt: intExt,
            dayNight: dayNight,
            directorNote: directorNote,
            notes: notes,
            locationName: locationName,
            movement: cameraMovement
        )
    }
}

extension CompanionCaptureMetadataPatch {
    var metadataFingerprint: String {
        [
            scene,
            shot,
            intExt,
            dayNight,
            directorNote,
            notes,
            locationName,
            movement
        ]
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .joined(separator: "\u{1F}")
    }
}
