//
//  Models.swift
//  DirectorsViewfinder
//
//  SwiftData model layer: Project, LensSet, Lens, Capture, CameraBody.
//

import Foundation
import SwiftData
import UIKit

// MARK: - Camera Body

/// A digital cinema camera definition. Seeded from bundled presets and
/// extendable by the user with custom bodies.
@Model
final class CameraBody {
    var id: UUID
    var name: String
    var manufacturer: String
    /// Native horizontal resolution in pixels.
    var sensorWidthPx: Int
    /// Native vertical resolution in pixels.
    var sensorHeightPx: Int
    /// Physical sensor width in millimeters (for crop / DOF math).
    var sensorWidthMM: Double
    /// Physical sensor height in millimeters.
    var sensorHeightMM: Double
    var notes: String
    var isUserDefined: Bool

    init(
        id: UUID = UUID(),
        name: String,
        manufacturer: String,
        sensorWidthPx: Int,
        sensorHeightPx: Int,
        sensorWidthMM: Double,
        sensorHeightMM: Double,
        notes: String = "",
        isUserDefined: Bool = false
    ) {
        self.id = id
        self.name = name
        self.manufacturer = manufacturer
        self.sensorWidthPx = sensorWidthPx
        self.sensorHeightPx = sensorHeightPx
        self.sensorWidthMM = sensorWidthMM
        self.sensorHeightMM = sensorHeightMM
        self.notes = notes
        self.isUserDefined = isUserDefined
    }

    /// Sensor diagonal in mm.
    var sensorDiagonalMM: Double {
        (sensorWidthMM * sensorWidthMM + sensorHeightMM * sensorHeightMM).squareRoot()
    }
}

// MARK: - Lens

@Model
final class Lens {
    var id: UUID
    var name: String
    var manufacturer: String
    /// Focal length in mm. For zooms, store the active/representative value.
    var focalLengthMM: Double
    /// Widest aperture (smallest f-number), e.g. 1.4
    var maxAperture: Double
    /// Narrowest aperture (largest f-number), e.g. 22
    var minAperture: Double
    var mount: String
    var isAnamorphic: Bool
    /// Squeeze factor for anamorphic (1.0 = spherical, 2.0 = 2x squeeze).
    var anamorphicSqueeze: Double
    var isUserDefined: Bool
    /// Zoom range wide end (nil = prime lens).
    var zoomWideEndMM: Double?
    /// Zoom range tele end (nil = prime lens).
    var zoomTeleEndMM: Double?
    /// Image circle diameter in mm — the coverage the lens projects. Required for
    /// custom lenses (drives sensor-coverage warnings); auto-filled for catalog lenses.
    var imageCircleMM: Double?

    /// True when this is a zoom lens with a valid range stored.
    var isZoom: Bool { zoomWideEndMM != nil && zoomTeleEndMM != nil }

    /// Inverse relationship: which lens sets contain this lens.
    @Relationship(inverse: \LensSet.lenses) var lensSets: [LensSet]?

    init(
        id: UUID = UUID(),
        name: String,
        manufacturer: String,
        focalLengthMM: Double,
        maxAperture: Double,
        minAperture: Double,
        mount: String = "PL",
        isAnamorphic: Bool = false,
        anamorphicSqueeze: Double = 1.0,
        isUserDefined: Bool = false,
        zoomWideEndMM: Double? = nil,
        zoomTeleEndMM: Double? = nil,
        imageCircleMM: Double? = nil
    ) {
        self.id = id
        self.name = name
        self.manufacturer = manufacturer
        self.focalLengthMM = focalLengthMM
        self.maxAperture = maxAperture
        self.minAperture = minAperture
        self.mount = mount
        self.isAnamorphic = isAnamorphic
        self.anamorphicSqueeze = anamorphicSqueeze
        self.isUserDefined = isUserDefined
        self.zoomWideEndMM = zoomWideEndMM
        self.zoomTeleEndMM = zoomTeleEndMM
        self.imageCircleMM = imageCircleMM
    }

    /// Full-stop aperture options between max and min, for the f-stop wheel.
    var apertureStops: [Double] {
        let standard: [Double] = [1.0, 1.4, 2.0, 2.8, 4.0, 5.6, 8.0, 11, 16, 22]
        return standard.filter { $0 >= maxAperture - 0.01 && $0 <= minAperture + 0.01 }
    }
}

// MARK: - Custom lens spec validation

/// Minimum specs a custom lens must have to drive the viewfinder engine. Pure logic so it
/// can be unit-tested without UI: the FOV engine needs a focal length (and an anamorphic
/// squeeze when applicable), and an image circle to reason about sensor coverage.
enum LensSpecValidator {
    /// `true` when the given specs are sufficient to create a usable custom lens.
    static func isValid(focalLengthMM: Double,
                        imageCircleMM: Double?,
                        isAnamorphic: Bool,
                        anamorphicSqueeze: Double) -> Bool {
        guard focalLengthMM > 0 else { return false }
        guard let circle = imageCircleMM, circle > 0 else { return false }
        if isAnamorphic && anamorphicSqueeze < 1.25 { return false }
        return true
    }
}

// MARK: - Lens Set

@Model
final class LensSet {
    var id: UUID
    var name: String
    var createdAt: Date
    @Relationship var lenses: [Lens]

    /// Starred by the user — drives the Lenses → Favorites segment.
    var isFavorite: Bool = false
    /// Provenance. `nil` ⇒ a custom/user-built set; a non-nil `LensFamily.id` ⇒ this set
    /// was materialized (full or partial) from the bundled catalog.
    var catalogFamilyID: String?

    @Relationship(inverse: \Project.lensSets) var projects: [Project]?

    /// A user-built set (not derived from the bundled catalog).
    var isCustom: Bool { catalogFamilyID == nil }

    init(id: UUID = UUID(), name: String, createdAt: Date = .now, lenses: [Lens] = [],
         isFavorite: Bool = false, catalogFamilyID: String? = nil) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
        self.lenses = lenses
        self.isFavorite = isFavorite
        self.catalogFamilyID = catalogFamilyID
    }
}

// MARK: - Project Location

/// A named shooting location belonging to a project (e.g. "Warehouse Interior").
/// Captures reference one by NAME (capture.locationName) so the label survives
/// even if the location is later renamed or deleted.
@Model
final class ProjectLocation {
    var id: UUID
    var name: String
    var createdAt: Date
    @Relationship(inverse: \Project.locations) var project: Project?

    init(id: UUID = UUID(), name: String, createdAt: Date = .now) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
    }
}

// MARK: - Scope Color Space

/// The reference color space used for vectorscope target box positions.
/// Stored as a String in SwiftData; use `ScopeColorSpace(rawValue:)` to decode.
enum ScopeColorSpace: String, CaseIterable, Identifiable {
    case rec709   = "rec709"
    case rec2020  = "rec2020"
    case dciP3    = "dciP3"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .rec709:  return "Rec. 709"
        case .rec2020: return "Rec. 2020"
        case .dciP3:   return "DCI-P3"
        }
    }
}

// MARK: - Project

@Model
final class Project {
    var id: UUID
    var name: String
    var createdAt: Date
    var locationNote: String
    var directorNotes: String

    @Relationship var lensSets: [LensSet]
    @Relationship(deleteRule: .cascade, inverse: \Capture.project) var captures: [Capture]
    /// Named shooting locations for this project. Cascade-deleted with the project.
    @Relationship(deleteRule: .cascade) var locations: [ProjectLocation] = []

    /// Individually-chosen lenses for this project. Lets a project use a SUBSET of
    /// a lens set (e.g. 5 of 8) rather than always the whole set. When empty, the
    /// app falls back to the union of `lensSets` for back-compat with old projects.
    @Relationship var selectedLenses: [Lens] = []

    /// The body assigned to this project (legacy: by CameraBody UUID).
    /// Superseded by `cinemaCameraID`; kept for migration of older projects.
    var cameraBodyID: UUID?

    /// The CinemaLibrary camera id assigned to this project (e.g. "alexaminilf").
    /// This is the SAME source of truth the viewfinder uses, so the project camera
    /// and the live viewfinder camera always match exactly. Empty = none chosen.
    var cinemaCameraID: String = ""

    /// Default aspect ratio for the viewfinder, stored as AspectRatio.id (e.g. "1.85").
    var aspectRatioID: String = "1.85"

    /// Preferred recording format ID — matched against the assigned camera's formats.
    /// Empty string = use camera default (first format).
    var recordingFormatID: String = ""

    /// Default look/grade for the project, stored as a `LUTItem.id` (.cube filename).
    /// The viewfinder opens with this grade pre-applied. Empty = None (clean log).
    var defaultLUTID: String = ""

    /// Project-persistent viewfinder guides. Stored as JSON strings so SwiftData
    /// can migrate existing projects without introducing transformable fields.
    var frameGuideIDsJSON: String = "[]"
    var frameGuideColorsJSON: String = "{}"

    var frameGuideIDs: Set<String> {
        get { Set(Self.decodeStringArray(frameGuideIDsJSON)) }
        set { frameGuideIDsJSON = Self.encode(newValue.sorted()) }
    }

    var frameGuideColors: [String: String] {
        get { Self.decodeStringDictionary(frameGuideColorsJSON) }
        set { frameGuideColorsJSON = Self.encode(newValue) }
    }

    /// Production logo, stored as a rasterized PNG (ready to draw — SVG uploads are
    /// rasterized to PNG at import). Featured large on the report cover, small in
    /// the footer of every other report page, and optionally watermarked over the
    /// report stills. Externally stored so the row stays light. nil = no logo.
    @Attribute(.externalStorage) var productionLogoData: Data?

    /// Raw storage for ScopeColorSpace — SwiftData can't store enums directly.
    var scopeColorSpaceRaw: String

    /// Typed accessor for the scope color space.
    var scopeColorSpace: ScopeColorSpace {
        get { ScopeColorSpace(rawValue: scopeColorSpaceRaw) ?? .rec709 }
        set { scopeColorSpaceRaw = newValue.rawValue }
    }

    // MARK: Crew metadata
    var productionTitle: String
    var productionCompany: String
    var director: String
    var dp: String               // Director of Photography / Cinematographer
    var firstAC: String          // 1st AC / Focus Puller
    var productionDesigner: String
    var artDirector: String
    var gaffer: String
    var keyGrip: String
    var scriptSupervisor: String

    init(
        id: UUID = UUID(),
        name: String,
        createdAt: Date = .now,
        locationNote: String = "",
        directorNotes: String = "",
        lensSets: [LensSet] = [],
        captures: [Capture] = [],
        selectedLenses: [Lens] = [],
        cameraBodyID: UUID? = nil,
        cinemaCameraID: String = "",
        aspectRatioID: String = "1.85",
        scopeColorSpace: ScopeColorSpace = .rec709,
        productionTitle: String = "",
        productionCompany: String = "",
        director: String = "",
        dp: String = "",
        firstAC: String = "",
        productionDesigner: String = "",
        artDirector: String = "",
        gaffer: String = "",
        keyGrip: String = "",
        scriptSupervisor: String = ""
    ) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
        self.locationNote = locationNote
        self.directorNotes = directorNotes
        self.lensSets = lensSets
        self.captures = captures
        self.selectedLenses = selectedLenses
        self.cameraBodyID = cameraBodyID
        self.cinemaCameraID = cinemaCameraID
        self.aspectRatioID = aspectRatioID
        self.scopeColorSpaceRaw = scopeColorSpace.rawValue
        self.productionTitle = productionTitle
        self.productionCompany = productionCompany
        self.director = director
        self.dp = dp
        self.firstAC = firstAC
        self.productionDesigner = productionDesigner
        self.artDirector = artDirector
        self.gaffer = gaffer
        self.keyGrip = keyGrip
        self.scriptSupervisor = scriptSupervisor
    }

    /// The lenses the project should actually offer: the explicitly-chosen
    /// `selectedLenses` when present, otherwise the union of all `lensSets`
    /// (back-compat for projects created before per-lens selection existed).
    /// Sorted by focal length for a predictable viewfinder preset order.
    var effectiveLenses: [Lens] {
        let base = selectedLenses.isEmpty
            ? lensSets.flatMap { $0.lenses }
            : selectedLenses
        // De-dupe (a lens can live in multiple sets) and sort by focal length.
        var seen = Set<UUID>()
        return base.filter { seen.insert($0.id).inserted }
                   .sorted { $0.focalLengthMM < $1.focalLengthMM }
    }

    /// The CinemaLibrary camera resolved from `cinemaCameraID`, falling back to
    /// legacy sensor-size matching against `cameraBodyID` for old projects.
    func resolvedCinemaCamera(bodies: [CameraBody]) -> CinemaCamera? {
        if !cinemaCameraID.isEmpty,
           let cam = CinemaLibrary.all.first(where: { $0.id == cinemaCameraID }) {
            return cam
        }
        if let bodyID = cameraBodyID,
           let body = bodies.first(where: { $0.id == bodyID }) {
            return CinemaLibrary.all.min {
                abs($0.fullSensorWidthMM - body.sensorWidthMM) <
                abs($1.fullSensorWidthMM - body.sensorWidthMM)
            }
        }
        return nil
    }

    private static func encode<T: Encodable>(_ value: T) -> String {
        guard let data = try? JSONEncoder().encode(value) else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }

    private static func decodeStringArray(_ value: String) -> [String] {
        guard let data = value.data(using: .utf8) else { return [] }
        return (try? JSONDecoder().decode([String].self, from: data)) ?? []
    }

    private static func decodeStringDictionary(_ value: String) -> [String: String] {
        guard let data = value.data(using: .utf8) else { return [:] }
        return (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
    }
}

// MARK: - Capture

@Model
final class Capture {
    var id: UUID
    var createdAt: Date
    var kind: String          // "still" | "video"
    /// Relative filename of the original frame/clip in the app Documents folder.
    var originalFilename: String
    /// Optional baked/processed output filename.
    /// NOTE: as of the non-destructive-grade refactor, stills are saved CLEAN
    /// (Apple Log / ungraded) in `originalFilename` and the grade is stored as
    /// `gradeLUTID` to be re-applied on demand. `processedFilename` is retained
    /// for backwards compatibility with already-saved captures.
    var processedFilename: String?
    /// Identifier of the LUT/grade selected at capture time (a `LUTItem.id`,
    /// i.e. the .cube filename). Empty/nil = no grade ("None"). Applied
    /// non-destructively in the gallery/report/share paths via `GradeRenderer`.
    var gradeLUTID: String?
    /// Cinema camera id selected at capture time. Drives the AppleLog→CameraLog
    /// stage when re-applying the grade, so the chain stays correct even if the
    /// live camera selection changes later. nil = use the default (LogC3).
    var gradeCameraID: String?
    /// Small graded JPEG proxy written at capture time for INSTANT gallery/grid
    /// loading (developing the full ProRAW DNG per thumbnail was too slow). The
    /// DNG master stays the source of truth for detail view / export. nil for
    /// older captures with no proxy — those fall back to developing the master.
    var proxyFilename: String?
    /// Optional depth map filename (raw Float32 or image).
    var depthMapFilename: String?

    // Metadata snapshot at capture time.
    var lensName: String
    var focalLengthMM: Double
    var lensSetName: String
    var sceneLabel: String
    var notes: String
    var latitude: Double?
    var longitude: Double?
    /// Named project location assigned to this capture (by name; resilient to the
    /// ProjectLocation being renamed/deleted). When set, the gallery/report show
    /// this instead of raw GPS coordinates. Empty = show coordinates.
    var locationName: String = ""
    /// True north compass heading of the camera at capture time (0–360°). Nil if unavailable.
    var headingDeg: Double?

    // MARK: Sun position at capture time
    var sunAzimuth: Double?
    var sunAltitude: Double?
    var sunPhase: String?
    var shadowAzimuth: Double?
    var shadowLengthFactor: Double?
    var sunriseAzimuth: Double?
    var sunsetAzimuth: Double?
    /// Stored as seconds since epoch for SwiftData compatibility.
    var sunriseTimestamp: Double?
    var sunsetTimestamp: Double?
    var solarNoonTimestamp: Double?
    /// The TRUE-NORTH heading the SunTracker overlay used to frame the sun at
    /// capture (CoreMotion yaw, the source the on-screen sun disc was placed
    /// against). Differs from `headingDeg` (CoreLocation compass), so the report
    /// must project the sun against THIS to match where it was framed. Nil when
    /// the sun finder wasn't used.
    var capturedSunHeadingDeg: Double?
    /// Which SkyFinder body was framed at capture: "sun" or "moon". Defaults to
    /// "sun" so captures made before moon support resolve correctly (they only
    /// ever framed the sun). Drives which art the on-photo overlay re-renders.
    var skyBody: String = "sun"

    /// Reconstructed SunData from stored fields; nil if no sun data was captured.
    var sunData: SunData? {
        guard let az = sunAzimuth, let alt = sunAltitude, let phase = sunPhase,
              let shadowAz = shadowAzimuth else { return nil }
        return SunData(
            azimuth: az,
            altitude: alt,
            phase: phase,
            shadowAzimuth: shadowAz,
            shadowLengthFactor: shadowLengthFactor,
            sunriseAzimuth: sunriseAzimuth,
            sunsetAzimuth: sunsetAzimuth,
            sunriseTime: sunriseTimestamp.map { Date(timeIntervalSince1970: $0) },
            sunsetTime:  sunsetTimestamp.map  { Date(timeIntervalSince1970: $0) },
            solarNoonTime: solarNoonTimestamp.map { Date(timeIntervalSince1970: $0) }
        )
    }

    /// Reference date for celestial (sun/moon) positions: the sun-finder target
    /// time when one was set, else the capture time. Mirrors
    /// `PDFReporter.sunReferenceDate` so the gallery, report, and overlay all
    /// plot the sky for the same instant.
    var celestialDate: Date { sunFinderDate ?? createdAt }

    /// Moon position + phase at the capture's location and `celestialDate`.
    /// Computed (not stored), so it works for captures taken before moon
    /// tracking existed. Nil when the capture has no GPS coordinates.
    var moonData: MoonData? {
        guard let lat = latitude, let lon = longitude else { return nil }
        return MoonCalculator.compute(latitude: lat, longitude: lon, date: celestialDate)
    }

    /// Human-readable location for display in the gallery/report. An assigned
    /// named location takes precedence over raw GPS; if neither is present this
    /// returns `nil` (caller decides whether to render a placeholder). GPS coords
    /// are always retained on the model regardless of what's displayed.
    var locationDisplay: String? {
        if !locationName.isEmpty { return locationName }
        if let lat = latitude, let lon = longitude {
            return String(format: "%.4f, %.4f", lat, lon)
        }
        return nil
    }

    /// Typed accessor for the stored camera movement; nil when none is set.
    var cameraMovementValue: CameraMovement? {
        cameraMovement.isEmpty ? nil : CameraMovement(rawValue: cameraMovement)
    }

    func applySunData(_ sun: SunData) {
        sunAzimuth           = sun.azimuth
        sunAltitude          = sun.altitude
        sunPhase             = sun.phase
        shadowAzimuth        = sun.shadowAzimuth
        shadowLengthFactor   = sun.shadowLengthFactor
        sunriseAzimuth       = sun.sunriseAzimuth
        sunsetAzimuth        = sun.sunsetAzimuth
        sunriseTimestamp     = sun.sunriseTime?.timeIntervalSince1970
        sunsetTimestamp      = sun.sunsetTime?.timeIntervalSince1970
        solarNoonTimestamp   = sun.solarNoonTime?.timeIntervalSince1970
    }

    // MARK: Slate fields
    /// Scene number, e.g. "12"
    var scene: String
    /// Shot letter, e.g. "A"
    var shot: String
    /// "INT", "EXT", or "INT/EXT"
    var intExt: String
    /// "DAY", "NIGHT", or "MAGIC HOUR"
    var dayNight: String
    /// Director's note on this frame.
    var directorNote: String
    // Slate — production-level fields from SlateData
    var slateProduction: String = ""
    var slateDirector: String   = ""
    var slateDp: String         = ""
    /// Camera movement described for this shot, stored as a `CameraMovement.rawValue`
    /// (which is also its display label). Empty = none. Chosen on the slate in
    /// Review / the companion editor / gallery detail; described on the PDF slate
    /// and, when the report toggle is on, burned onto the still as an arrow diagram.
    var cameraMovement: String = ""

    // MARK: Render-time layers (non-destructive)
    // With RAW capture the saved master is the CLEAN sensor image. The FOV bars
    // and metadata burn-in are no longer baked into pixels — they're stored here
    // and re-composited at display/export time (like the grade). Defaults keep
    // already-saved (pre-RAW) captures rendering unchanged.
    /// Cinema/phone FOV ratio at capture; >1 means letterbox bars are drawn.
    var fovRatio: Double = 1.0
    /// Aspect ratio id for the bars/frame (mirrors AspectRatio.id). Defaults to
    /// the standard flat ratio for pre-RAW captures that never stored one.
    var captureAspectRatioID: String = "1.85"
    /// Snapshot of the project/session frame guides at shutter time. Captures own
    /// this copy so later project changes do not alter historical gallery/report frames.
    var frameGuideIDsJSON: String = "[]"
    var frameGuideColorsJSON: String = "{}"

    var frameGuideIDs: Set<String> {
        get { Set(Self.decodeStringArray(frameGuideIDsJSON)) }
        set { frameGuideIDsJSON = Self.encode(newValue.sorted()) }
    }

    var frameGuideColors: [String: String] {
        get { Self.decodeStringDictionary(frameGuideColorsJSON) }
        set { frameGuideColorsJSON = Self.encode(newValue) }
    }
    /// Whether the metadata overlay should be burned in at render time.
    var metadataOverlayEnabled: Bool = false
    // Metadata-overlay reconstruction fields (snapshot of viewfinder state so the
    // overlay can be re-composited over the clean RAW at render/export time).
    // Only the fields MetadataRenderer.burn actually draws are persisted; DOF /
    // zoom live only in the interactive overlay, not the burned still.
    var ovCameraName: String = ""
    var ovFormatName: String = ""
    var ovAspectLabel: String = ""

    // MARK: Camera attitude (CoreMotion at shutter) + lens squeeze
    /// Device pitch in degrees: + = tilted up, − = tilted down, 0 = level.
    var cameraPitch: Double?
    /// Device roll in degrees: magnitude = dutch/level tilt sideways.
    var cameraRoll: Double?
    /// Anamorphic desqueeze factor from the lens (1.0 = spherical).
    var anamorphicSqueeze: Double = 1.0
    /// Horizontal field of view (degrees) of the FRAMED cinema shot at capture —
    /// the same `cinemaCameraHFOV` the viewfinder used. Stored so the report can
    /// project the sun where it actually was in frame (camera-relative), matching
    /// the live SunTracker overlay. 0 = unknown (legacy capture).
    var capturedHFOVDeg: Double = 0

    // MARK: Two-layer capture (fast HEIC, no RAW) — film LUT as a toggleable layer
    /// Filename of the GRADED HEIC (full live pipeline incl. film/user LUT) — the
    /// look the viewfinder showed. Default display in gallery/report.
    var gradedFilename: String?
    /// Filename of the LOG HEIC (live pipeline up to but NOT including the film/
    /// user LUT — i.e. the log layer under the grade). Shown when the film-LUT
    /// toggle is OFF, so the user can view the log under the LUT without RAW.
    var logFilename: String?

    /// The sun-finder TARGET time scrubbed at capture (when the sun finder was
    /// active). The report's sun overlay + sky graphic compute the sun position
    /// from THIS time, not the capture timestamp — so a shot planned for golden
    /// hour shows the golden-hour sun. nil = use the capture timestamp.
    var sunFinderDate: Date?

    /// Filename of the virtual stand-in overlay PNG (transparent) captured when
    /// the stand-in was active. Stored as a SEPARATE layer (not baked into the
    /// master) so the report / gallery can composite it on demand and toggle it
    /// on/off. nil = no stand-in was used for this capture.
    var standInFilename: String?
    /// Stand-in silhouette height assumed at capture, in centimetres.
    /// 0 = no captured stand-in height (legacy / no stand-in layer).
    var standInHeightCM: Double = 0

    /// Transparent PNG of the SunTracker sun overlay, captured at shutter at the
    /// EXACT on-screen position the viewfinder showed. Stored as a separate layer
    /// so the report just composites it over the image — no projection/recompute.
    /// nil when the sun finder wasn't used or the sun was off-screen.
    var sunOverlayFilename: String?

    var project: Project?

    init(
        id: UUID = UUID(),
        createdAt: Date = .now,
        kind: String = "still",
        originalFilename: String,
        processedFilename: String? = nil,
        gradeLUTID: String? = nil,
        gradeCameraID: String? = nil,
        proxyFilename: String? = nil,
        depthMapFilename: String? = nil,
        lensName: String = "",
        focalLengthMM: Double = 0,
        lensSetName: String = "",
        sceneLabel: String = "",
        notes: String = "",
        latitude: Double? = nil,
        longitude: Double? = nil,
        headingDeg: Double? = nil,
        cameraPitch: Double? = nil,
        cameraRoll: Double? = nil,
        anamorphicSqueeze: Double = 1.0,
        scene: String = "",
        shot: String = "",
        intExt: String = "",
        dayNight: String = "",
        directorNote: String = "",
        slateProduction: String = "",
        slateDirector: String = "",
        slateDp: String = "",
        sunData: SunData? = nil
    ) {
        self.id = id
        self.createdAt = createdAt
        self.kind = kind
        self.originalFilename = originalFilename
        self.processedFilename = processedFilename
        self.gradeLUTID = gradeLUTID
        self.gradeCameraID = gradeCameraID
        self.proxyFilename = proxyFilename
        self.depthMapFilename = depthMapFilename
        self.lensName = lensName
        self.focalLengthMM = focalLengthMM
        self.lensSetName = lensSetName
        self.sceneLabel = sceneLabel
        self.notes = notes
        self.latitude = latitude
        self.longitude = longitude
        self.headingDeg = headingDeg
        self.cameraPitch = cameraPitch
        self.cameraRoll = cameraRoll
        self.anamorphicSqueeze = anamorphicSqueeze
        self.scene = scene
        self.shot = shot
        self.intExt = intExt
        self.dayNight = dayNight
        self.directorNote = directorNote
        self.slateProduction = slateProduction
        self.slateDirector = slateDirector
        self.slateDp = slateDp
        if let sun = sunData { self.applySunData(sun) }
    }

    private static func encode<T: Encodable>(_ value: T) -> String {
        guard let data = try? JSONEncoder().encode(value) else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }

    private static func decodeStringArray(_ value: String) -> [String] {
        guard let data = value.data(using: .utf8) else { return [] }
        return (try? JSONDecoder().decode([String].self, from: data)) ?? []
    }

    private static func decodeStringDictionary(_ value: String) -> [String: String] {
        guard let data = value.data(using: .utf8) else { return [:] }
        return (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
    }

    /// The single "Director's Notes" value. The slate used to carry two separate
    /// note fields (a director's note + general shot notes); they were merged into
    /// one. This folds any legacy `notes` content into `directorNote` (newline-joined
    /// when both hold text) so no note is lost when the second field retires.
    static func mergeNotes(_ directorNote: String, _ legacy: String) -> String {
        if legacy.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return directorNote }
        if directorNote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return legacy }
        return directorNote + "\n" + legacy
    }

    /// One-time migration for a stored capture: fold any legacy `notes` into
    /// `directorNote` and clear it, collapsing the two note fields to one.
    /// No-op once `notes` is empty. Returns true if it changed anything.
    @discardableResult
    func consolidateLegacyNotes() -> Bool {
        guard !notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        directorNote = Capture.mergeNotes(directorNote, notes)
        notes = ""
        return true
    }
}

// MARK: - ReviewPayload
// Transient value passed from the viewfinder capture path into ReviewView.

struct ReviewPayload: Identifiable {
    let id = UUID()
    var capturedAt: Date = .now
    let image: UIImage
    let originalFilename: String
    let lens: Lens?
    let focalLengthMM: Double
    let config: CaptureConfig
    let latitude: Double?
    let longitude: Double?
    let headingDeg: Double?
    /// The grade selected live in the viewfinder (a `LUTItem.id`), so Review
    /// opens pre-set to the look the user was framing with. nil = no grade.
    var gradeLUTID: String? = nil
    /// Cinema camera id at capture — drives the AppleLog→CameraLog grade stage.
    var gradeCameraID: String? = nil
    /// Two-layer fast-capture HEIC filenames (graded + log), when captured that way.
    var gradedFilename: String? = nil
    var logFilename: String? = nil
    /// Sun-finder target time scrubbed at capture (nil if sun finder was off).
    var sunFinderDate: Date? = nil
    /// Framed cinema HFOV + the SunTracker overlay's framing heading at capture,
    /// so the report can project the sun camera-relative (where it was framed).
    var capturedHFOVDeg: Double = 0
    var capturedSunHeadingDeg: Double? = nil
    /// Transparent sun overlay PNG captured at shutter (the report just layers it).
    var sunOverlayFilename: String? = nil
    /// Which SkyFinder body was framed ("sun" or "moon") — so the on-photo overlay
    /// re-renders the right art. Defaults to "sun".
    var skyBody: String = "sun"
    // Render-layer + spec snapshot (mirrors QuickViewfinderView.stampRenderLayers)
    // so the Review save path produces an identical Capture to the direct-save
    // path. Without these the report's Camera/Format/Aspect/Tilt/Dutch rows — and
    // the image's bars/crop — fall back to empty defaults.
    var ovCameraName: String = ""
    var ovFormatName: String = ""
    var ovAspectLabel: String = ""
    var cameraPitch: Double? = nil
    var cameraRoll: Double? = nil
    var anamorphicSqueeze: Double = 1.0
    var fovRatio: Double = 1.0
    var captureAspectRatioID: String = "1.85"
    var metadataOverlayEnabled: Bool = false
    var frameGuideIDs: Set<String> = []
    var frameGuideColors: [String: String] = [:]
    var standInFilename: String? = nil
    var standInHeightCM: Double = 0
    /// Named project location chosen in the slate (empty = none / show coords).
    var locationName: String = ""
    // Slate — production info
    var slateProduction: String = ""
    var slateDirector: String   = ""
    var slateDp: String         = ""
    // Slate — scene/shot (ephemeral per session)
    var slateScene: String = ""
    var slateShot: String  = ""
    // Slate — Int/Ext + Day/Night + Movement chosen in the viewfinder slate
    // sheet. Review opens pre-set to these; an empty day/night lets Review's
    // sun-finder auto-fill run instead.
    var slateIntExt: String = ""
    var slateDayNight: String = ""
    var slateMovement: String = ""

    /// Copies the camera/format/aspect + attitude + render-layer snapshot onto a
    /// `Capture`. Mirrors `QuickViewfinderView.stampRenderLayers`; the Review save
    /// path and the direct-save path MUST stamp the same fields or project
    /// captures lose their report spec rows (Camera / Format / Aspect / Tilt /
    /// Dutch) and bars/crop. Pure + testable.
    func stampSpec(onto cap: Capture) {
        cap.ovCameraName = ovCameraName
        cap.ovFormatName = ovFormatName
        cap.ovAspectLabel = ovAspectLabel
        cap.cameraPitch = cameraPitch
        cap.cameraRoll = cameraRoll
        cap.anamorphicSqueeze = anamorphicSqueeze
        cap.fovRatio = fovRatio
        cap.captureAspectRatioID = captureAspectRatioID
        cap.metadataOverlayEnabled = metadataOverlayEnabled
        cap.frameGuideIDs = frameGuideIDs
        cap.frameGuideColors = frameGuideColors
        cap.standInFilename = standInFilename
        cap.standInHeightCM = standInHeightCM
    }
}

// MARK: - LiveScopeMode
// Which live video scope (if any) is overlaid on the viewfinder.

enum LiveScopeMode: Equatable {
    case off
    case histogram
    case waveform
    case vectorscope

    var iconName: String {
        switch self {
        case .off:         return "waveform.path.ecg"
        case .histogram:   return "chart.bar.fill"
        case .waveform:    return "waveform"
        case .vectorscope: return "circle.grid.cross.fill"
        }
    }

    /// Cycles: off → histogram → waveform → vectorscope → off
    func next() -> LiveScopeMode {
        switch self {
        case .off:         return .histogram
        case .histogram:   return .waveform
        case .waveform:    return .vectorscope
        case .vectorscope: return .off
        }
    }
}
