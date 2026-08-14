//
//  CompanionSyncHub.swift
//  DirectorsViewfinder
//
//  App-level coordinator that wires SwiftData snapshots to the transport.
//

import Foundation
import SwiftData
import UIKit

@MainActor
final class CompanionSyncHub: ObservableObject {
    static let shared = CompanionSyncHub()

    @Published private(set) var service: CompanionSyncService?
    private var context: ModelContext?
    /// The project the camera is currently working in (last opened project
    /// detail). Re-announced on every peer connect so a companion that joins
    /// mid-session lands on the right project without the phone having to
    /// exit/reopen it.
    private(set) var focusedProjectID: UUID?
    private var reviewMetadataPatchHandler: ((CompanionCaptureMetadataPatch) -> Void)?
    private var reviewCloseHandler: ((UUID) -> Void)?
    private var reviewSaveHandler: ((UUID) -> Void)?

    var role: CompanionSyncRole {
        UIDevice.current.userInterfaceIdiom == .pad ? .companion : .camera
    }

    private init() {}

    func startIfNeeded(context: ModelContext) {
        self.context = context
        if service == nil {
            let sync = CompanionSyncService(role: role)
            sync.onPeerConnected = { [weak self, weak context] in
                guard let self, let context else { return }
                self.broadcastAllProjects(context: context)
                self.broadcastUnfiledCaptures(context: context)
                self.broadcastFocus()
            }
            sync.onProjectSnapshotReceived = { [weak context] project in
                guard let context else { return }
                Self.apply(project, in: context)
            }
            sync.onCaptureSnapshotReceived = { [weak context] capture in
                guard let context else { return }
                Self.apply(capture, in: context)
            }
            sync.onMetadataPatchReceived = { [weak self, weak context] patch in
                guard let context else { return }
                if let capture = Self.capture(id: patch.captureID, in: context) {
                    Self.apply(patch, in: context)
                    if self?.role == .camera {
                        self?.broadcast(capture: capture, project: capture.project)
                    }
                } else {
                    self?.reviewMetadataPatchHandler?(patch)
                }
            }
            sync.onReviewSnapshotReceived = { _ in }
            sync.onReviewClosed = { [weak self] captureID in
                self?.reviewCloseHandler?(captureID)
            }
            sync.onReviewSaveRequested = { [weak self] captureID in
                self?.reviewSaveHandler?(captureID)
            }
            service = sync
            hydrateLocalSnapshots(into: sync, context: context)
            sync.start()
        } else if role == .camera {
            broadcastAllProjects(context: context)
            broadcastUnfiledCaptures(context: context)
            broadcastFocus()
        }
    }

    func broadcast(project: Project) {
        service?.sendProjectSnapshot(CompanionProjectSnapshot(project: project))
    }

    /// Marks `project` as the camera's working project and tells companions to
    /// switch to it. Call whenever the user lands in a project (detail page /
    /// viewfinder), not just when its content changes.
    func focus(project: Project) {
        focusedProjectID = project.id
        broadcast(project: project)
        service?.sendProjectFocus(project.id)
    }

    private func broadcastFocus() {
        guard role == .camera, let focusedProjectID else { return }
        service?.sendProjectFocus(focusedProjectID)
    }

    func broadcast(capture: Capture, project: Project?, previewJPEG: Data? = nil) {
        service?.sendCaptureUpsert(CompanionCaptureSnapshot(capture: capture, projectID: project?.id, previewJPEG: previewJPEG))
    }

    func sendMetadataPatch(_ patch: CompanionCaptureMetadataPatch) {
        if let context {
            Self.apply(patch, in: context)
        }
        service?.sendMetadataPatch(patch)
    }

    func setActiveReviewHandlers(
        metadataPatch: @escaping (CompanionCaptureMetadataPatch) -> Void,
        close: @escaping (UUID) -> Void,
        save: @escaping (UUID) -> Void
    ) {
        reviewMetadataPatchHandler = metadataPatch
        reviewCloseHandler = close
        reviewSaveHandler = save
    }

    func clearActiveReviewHandlers() {
        reviewMetadataPatchHandler = nil
        reviewCloseHandler = nil
        reviewSaveHandler = nil
    }

    func broadcastReviewOpen(_ capture: CompanionCaptureSnapshot) {
        service?.sendReviewOpen(capture)
    }

    func broadcastReviewClose(captureID: UUID) {
        service?.sendReviewClose(captureID: captureID)
    }

    func requestReviewSave(_ patch: CompanionCaptureMetadataPatch) {
        service?.sendReviewSave(patch)
    }

    private func broadcastAllProjects(context: ModelContext) {
        guard role == .camera else { return }
        let descriptor = FetchDescriptor<Project>(sortBy: [SortDescriptor(\.createdAt, order: .reverse)])
        guard var projects = try? context.fetch(descriptor) else { return }
        // The working project goes first so its assets head the transfer
        // queue — history from other projects shouldn't delay what the
        // companion is about to look at.
        if let index = projects.firstIndex(where: { $0.id == focusedProjectID }) {
            projects.insert(projects.remove(at: index), at: 0)
        }
        for project in projects {
            broadcast(project: project)
        }
    }

    private func broadcastUnfiledCaptures(context: ModelContext) {
        guard role == .camera else { return }
        let descriptor = FetchDescriptor<Capture>(sortBy: [SortDescriptor(\.createdAt, order: .reverse)])
        guard let captures = try? context.fetch(descriptor) else { return }
        for capture in captures where capture.project == nil {
            broadcast(capture: capture, project: nil)
        }
    }

    private func hydrateLocalSnapshots(into sync: CompanionSyncService, context: ModelContext) {
        let projectDescriptor = FetchDescriptor<Project>(sortBy: [SortDescriptor(\.createdAt, order: .reverse)])
        let captureDescriptor = FetchDescriptor<Capture>(sortBy: [SortDescriptor(\.createdAt, order: .reverse)])
        let projects = (try? context.fetch(projectDescriptor).map(CompanionProjectSnapshot.init(project:))) ?? []
        let captures = (try? context.fetch(captureDescriptor).map { capture in
            CompanionCaptureSnapshot(capture: capture, projectID: capture.project?.id)
        }) ?? []
        sync.seed(projects: projects, captures: captures)
    }

    static func apply(_ patch: CompanionCaptureMetadataPatch, in context: ModelContext) {
        guard let capture = capture(id: patch.captureID, in: context) else { return }
        capture.scene = patch.scene
        capture.shot = patch.shot
        capture.intExt = patch.intExt
        capture.dayNight = patch.dayNight
        capture.directorNote = patch.directorNote
        capture.notes = patch.notes
        capture.locationName = patch.locationName
        capture.cameraMovement = patch.movement
        try? context.save()
    }

    static func capture(id: UUID, in context: ModelContext) -> Capture? {
        let descriptor = FetchDescriptor<Capture>(predicate: #Predicate { $0.id == id })
        return try? context.fetch(descriptor).first
    }

    static func apply(_ snapshot: CompanionProjectSnapshot, in context: ModelContext) {
        let id = snapshot.id
        let descriptor = FetchDescriptor<Project>(predicate: #Predicate { $0.id == id })
        let project: Project
        if let existing = try? context.fetch(descriptor).first {
            project = existing
        } else {
            project = Project(id: snapshot.id, name: snapshot.name)
            context.insert(project)
        }

        project.name = snapshot.name
        project.productionTitle = snapshot.productionTitle
        project.director = snapshot.director
        project.dp = snapshot.dp
        project.frameGuideIDs = Set(snapshot.frameGuideIDs)
        project.frameGuideColors = snapshot.frameGuideColors

        // Mirror the project's named locations so the companion's LOCATION
        // dropdown (sourced from this local Project, same as the camera app)
        // lists the same options. Additive by name — matches new locations,
        // never removes a name the mirror already has.
        for name in snapshot.locations {
            let exists = project.locations.contains {
                $0.name.caseInsensitiveCompare(name) == .orderedSame
            }
            if !exists {
                let loc = ProjectLocation(name: name)
                project.locations.append(loc)
                context.insert(loc)
            }
        }

        let snapshotCaptureIDs = Set(snapshot.captures.map(\.id))
        let staleCaptures = project.captures.filter { !snapshotCaptureIDs.contains($0.id) }
        for capture in staleCaptures {
            project.captures.removeAll { $0.id == capture.id }
            context.delete(capture)
        }

        for capture in snapshot.captures {
            apply(capture, in: context, fallbackProject: project)
        }
        try? context.save()
    }

    static func apply(_ snapshot: CompanionCaptureSnapshot, in context: ModelContext) {
        let project: Project? = {
            guard let projectID = snapshot.projectID else { return nil }
            let descriptor = FetchDescriptor<Project>(predicate: #Predicate { $0.id == projectID })
            return try? context.fetch(descriptor).first
        }()
        apply(snapshot, in: context, fallbackProject: project)
        try? context.save()
    }

    private static func apply(_ snapshot: CompanionCaptureSnapshot, in context: ModelContext, fallbackProject: Project?) {
        let id = snapshot.id
        let descriptor = FetchDescriptor<Capture>(predicate: #Predicate { $0.id == id })
        let capture: Capture
        if let existing = try? context.fetch(descriptor).first {
            capture = existing
        } else {
            capture = Capture(
                id: snapshot.id,
                createdAt: snapshot.createdAt,
                kind: snapshot.kind,
                originalFilename: snapshot.originalFilename
            )
            context.insert(capture)
        }

        capture.createdAt = snapshot.createdAt
        capture.kind = snapshot.kind
        capture.originalFilename = snapshot.originalFilename
        capture.proxyFilename = snapshot.proxyFilename
        capture.gradedFilename = snapshot.gradedFilename
        capture.logFilename = snapshot.logFilename
        capture.scene = snapshot.scene
        capture.shot = snapshot.shot
        capture.intExt = snapshot.intExt
        capture.dayNight = snapshot.dayNight
        capture.directorNote = snapshot.directorNote
        capture.notes = snapshot.notes
        capture.cameraMovement = snapshot.cameraMovement
        capture.lensName = snapshot.lensName
        capture.focalLengthMM = snapshot.focalLengthMM
        capture.lensSetName = snapshot.lensSetName
        capture.locationName = snapshot.locationName
        capture.latitude = snapshot.latitude
        capture.longitude = snapshot.longitude
        capture.gradeLUTID = snapshot.gradeLUTID
        capture.gradeCameraID = snapshot.gradeCameraID
        capture.headingDeg = snapshot.headingDeg
        capture.capturedSunHeadingDeg = snapshot.capturedSunHeadingDeg
        capture.capturedHFOVDeg = snapshot.capturedHFOVDeg ?? capture.capturedHFOVDeg
        capture.skyBody = snapshot.skyBody
        capture.sunAzimuth = snapshot.sunAzimuth
        capture.sunAltitude = snapshot.sunAltitude
        capture.sunPhase = snapshot.sunPhase
        capture.shadowAzimuth = snapshot.shadowAzimuth
        capture.shadowLengthFactor = snapshot.shadowLengthFactor
        capture.sunriseTimestamp = snapshot.sunriseTimestamp
        capture.sunsetTimestamp = snapshot.sunsetTimestamp
        capture.solarNoonTimestamp = snapshot.solarNoonTimestamp
        capture.sunFinderDate = snapshot.sunFinderTimestamp.map { Date(timeIntervalSince1970: $0) }
        capture.sunOverlayFilename = snapshot.sunOverlayFilename
        capture.standInFilename = snapshot.standInFilename
        capture.frameGuideIDs = Set(snapshot.frameGuideIDs)
        capture.frameGuideColors = snapshot.frameGuideColors

        if let project = fallbackProject {
            capture.project = project
            if !project.captures.contains(where: { $0.id == capture.id }) {
                project.captures.append(capture)
            }
        }
    }
}
