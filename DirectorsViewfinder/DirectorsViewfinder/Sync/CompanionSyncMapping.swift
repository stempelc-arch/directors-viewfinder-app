//
//  CompanionSyncMapping.swift
//  DirectorsViewfinder
//
//  Snapshot builders for keeping SwiftData models off the wire.
//

import Foundation

extension CompanionProjectSnapshot {
    init(project: Project) {
        let captures = project.captures
            .sorted { $0.createdAt > $1.createdAt }
            .map { CompanionCaptureSnapshot(capture: $0, projectID: project.id) }

        self.init(
            id: project.id,
            name: project.name,
            productionTitle: project.productionTitle,
            director: project.director,
            dp: project.dp,
            updatedAt: .now,
            captures: captures,
            locations: project.locations.sorted { $0.createdAt < $1.createdAt }.map(\.name),
            frameGuideIDs: project.frameGuideIDs.sorted(),
            frameGuideColors: project.frameGuideColors
        )
    }
}

extension CompanionCaptureSnapshot {
    init(capture: Capture, projectID: UUID?, previewJPEG: Data? = nil) {
        // Exactly ONE image file crosses the wire: the pre-baked graded HEIC
        // (the two-layer fast-capture path — the common case) or, failing that,
        // the RAW/legacy master. This is the SAME file `CaptureRenderer` already
        // treats as authoritative on-device (see `thumbRequest` below), so the
        // companion reproduces the exact graded look with no separate proxy
        // transfer and no re-deriving color from a clean layer (which would risk
        // double-transforming a Film Look capture, whose clean layer is sRGB,
        // not Apple Log). The sun/moon and stand-in overlays are small separable
        // PNG layers, so they cross the wire too for exact companion/report parity.
        let masterName = capture.gradedFilename ?? capture.originalFilename
        let assetNames = [masterName, capture.sunOverlayFilename, capture.standInFilename].compactMap { $0 }

        self.init(
            id: capture.id,
            projectID: projectID,
            createdAt: capture.createdAt,
            kind: capture.kind,
            originalFilename: capture.originalFilename,
            proxyFilename: capture.proxyFilename,
            gradedFilename: capture.gradedFilename,
            logFilename: capture.logFilename,
            scene: capture.scene,
            shot: capture.shot,
            intExt: capture.intExt,
            dayNight: capture.dayNight,
            directorNote: capture.directorNote,
            notes: capture.notes,
            cameraMovement: capture.cameraMovement,
            lensName: capture.lensName,
            focalLengthMM: capture.focalLengthMM,
            lensSetName: capture.lensSetName,
            locationName: capture.locationName,
            latitude: capture.latitude,
            longitude: capture.longitude,
            gradeLUTID: capture.gradeLUTID,
            gradeCameraID: capture.gradeCameraID,
            fovRatio: capture.fovRatio,
            captureAspectRatioID: capture.captureAspectRatioID,
            ovCameraName: capture.ovCameraName,
            ovFormatName: capture.ovFormatName,
            ovAspectLabel: capture.ovAspectLabel,
            anamorphicSqueeze: capture.anamorphicSqueeze,
            cameraPitch: capture.cameraPitch,
            cameraRoll: capture.cameraRoll,
            standInFilename: capture.standInFilename,
            colorChainNodes: ColorRecipe.chainNodes(for: capture),
            headingDeg: capture.headingDeg,
            capturedSunHeadingDeg: capture.capturedSunHeadingDeg,
            capturedHFOVDeg: capture.capturedHFOVDeg,
            skyBody: capture.skyBody,
            sunAzimuth: capture.sunAzimuth,
            sunAltitude: capture.sunAltitude,
            sunPhase: capture.sunPhase,
            shadowAzimuth: capture.shadowAzimuth,
            shadowLengthFactor: capture.shadowLengthFactor,
            sunriseTimestamp: capture.sunriseTimestamp,
            sunsetTimestamp: capture.sunsetTimestamp,
            solarNoonTimestamp: capture.solarNoonTimestamp,
            sunFinderTimestamp: capture.sunFinderDate?.timeIntervalSince1970,
            sunOverlayFilename: capture.sunOverlayFilename,
            frameGuideIDs: capture.frameGuideIDs.sorted(),
            frameGuideColors: capture.frameGuideColors,
            assetNames: assetNames,
            previewJPEG: previewJPEG
        )
    }

    init(reviewPayload payload: ReviewPayload,
         project: Project,
         scene: String,
         shot: String,
         intExt: String,
         dayNight: String,
         directorNote: String,
         notes: String,
         locationName: String,
         movement: String,
         sunData: SunData?,
         previewJPEG: Data? = nil) {
        let gradeID = (payload.gradeLUTID?.isEmpty == false && payload.gradeLUTID != LUTLibrary.none.id)
            ? payload.gradeLUTID
            : nil
        let masterName = payload.gradedFilename ?? payload.originalFilename
        let assetNames = [masterName, payload.sunOverlayFilename, payload.standInFilename].compactMap { $0 }
        self.init(
            id: payload.id,
            projectID: project.id,
            createdAt: payload.capturedAt,
            kind: "still",
            originalFilename: payload.originalFilename,
            proxyFilename: nil,
            gradedFilename: payload.gradedFilename,
            logFilename: payload.logFilename,
            scene: scene,
            shot: shot,
            intExt: intExt,
            dayNight: dayNight,
            directorNote: directorNote,
            notes: notes,
            cameraMovement: movement,
            lensName: payload.lens.map(ReviewView.lensLabel) ?? "",
            focalLengthMM: payload.focalLengthMM,
            lensSetName: project.lensSets.first?.name ?? "",
            locationName: locationName,
            latitude: payload.latitude,
            longitude: payload.longitude,
            gradeLUTID: gradeID,
            gradeCameraID: payload.gradeCameraID,
            fovRatio: payload.fovRatio,
            captureAspectRatioID: payload.captureAspectRatioID,
            ovCameraName: payload.ovCameraName,
            ovFormatName: payload.ovFormatName,
            ovAspectLabel: payload.ovAspectLabel,
            anamorphicSqueeze: payload.anamorphicSqueeze,
            cameraPitch: payload.cameraPitch,
            cameraRoll: payload.cameraRoll,
            standInFilename: payload.standInFilename,
            colorChainNodes: ColorRecipe.chainNodes(cameraName: payload.ovCameraName,
                                                    cameraID: payload.gradeCameraID,
                                                    lutID: gradeID),
            headingDeg: payload.headingDeg,
            capturedSunHeadingDeg: payload.capturedSunHeadingDeg,
            capturedHFOVDeg: payload.capturedHFOVDeg,
            skyBody: payload.skyBody,
            sunAzimuth: sunData?.azimuth,
            sunAltitude: sunData?.altitude,
            sunPhase: sunData?.phase,
            shadowAzimuth: sunData?.shadowAzimuth,
            shadowLengthFactor: sunData?.shadowLengthFactor,
            sunriseTimestamp: sunData?.sunriseTime?.timeIntervalSince1970,
            sunsetTimestamp: sunData?.sunsetTime?.timeIntervalSince1970,
            solarNoonTimestamp: sunData?.solarNoonTime?.timeIntervalSince1970,
            sunFinderTimestamp: payload.sunFinderDate?.timeIntervalSince1970,
            sunOverlayFilename: payload.sunOverlayFilename,
            frameGuideIDs: payload.frameGuideIDs.sorted(),
            frameGuideColors: payload.frameGuideColors,
            assetNames: assetNames,
            previewJPEG: previewJPEG
        )
    }
}
