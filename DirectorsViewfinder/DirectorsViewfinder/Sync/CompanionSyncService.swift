//
//  CompanionSyncService.swift
//  DirectorsViewfinder
//
//  Multipeer Connectivity transport for ad-hoc camera/companion sync.
//

import Foundation
import MultipeerConnectivity
import UIKit

@MainActor
final class CompanionSyncService: NSObject, ObservableObject {
    @Published private(set) var connectedPeerNames: [String] = []
    @Published private(set) var discoveredPeerNames: [String] = []
    @Published private(set) var receivedProjects: [CompanionProjectSnapshot] = []
    @Published private(set) var receivedCaptures: [CompanionCaptureSnapshot] = []
    @Published private(set) var activeReviewCapture: CompanionCaptureSnapshot?
    @Published private(set) var receivedAssetTick = 0
    @Published private(set) var lastError: String?
    @Published private(set) var queuedEnvelopeCount = 0
    @Published private(set) var pendingMetadataSyncCount = 0
    @Published private(set) var lastVerifiedAt: Date?
    @Published private(set) var lastSyncMismatch: String?
    /// Live fraction-complete (0...1) for each in-flight incoming asset resource,
    /// keyed by filename — drives the sidebar's per-row transfer progress bar.
    /// Absent = nothing currently transferring for that name.
    @Published private(set) var receivingProgress: [String: Double] = [:]

    let role: CompanionSyncRole

    var onPeerConnected: (() -> Void)?
    var onProjectSnapshotReceived: ((CompanionProjectSnapshot) -> Void)?
    var onCaptureSnapshotReceived: ((CompanionCaptureSnapshot) -> Void)?
    var onMetadataPatchReceived: ((CompanionCaptureMetadataPatch) -> Void)?
    var onReviewSnapshotReceived: ((CompanionCaptureSnapshot) -> Void)?
    var onReviewClosed: ((UUID) -> Void)?
    var onReviewSaveRequested: ((UUID) -> Void)?

    private let peerID: MCPeerID
    nonisolated(unsafe) private let session: MCSession
    private var advertiser: MCNearbyServiceAdvertiser?
    private var browser: MCNearbyServiceBrowser?
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private var queuedEnvelopes: [CompanionSyncEnvelope] = []
    private var pendingMetadataFingerprints: [UUID: String] = [:]
    private var activeProjectID: UUID?
    /// Asset filenames the peer is known to already have: seeded from the
    /// companion's hello manifest (its on-disk cache, survives relaunches on
    /// BOTH ends) plus everything handed to `sendResource` this session, so a
    /// reconnect (a dropped Multipeer link mid-shoot is common) doesn't
    /// re-transfer every image in the project's history on top of whatever's
    /// actually new.
    private(set) var sentAssetNames: [MCPeerID: Set<String>] = [:]
    /// The project the camera most recently declared focus on — mirrors
    /// `CompanionProjectFocus`. Persisted so a companion relaunch reopens on
    /// the same project it was following, before any peer reconnects.
    static let activeProjectDefaultsKey = "companionActiveProjectID"
    private var progressObservations: [String: NSKeyValueObservation] = [:]

    init(role: CompanionSyncRole, displayName: String? = nil) {
        self.role = role
        self.peerID = MCPeerID(displayName: displayName ?? UIDevice.current.name)
        self.session = MCSession(peer: peerID, securityIdentity: nil, encryptionPreference: .required)
        super.init()
        session.delegate = self
    }

    func start() {
        switch role {
        case .camera:
            startAdvertising()
        case .companion:
            startBrowsing()
        }
        sendHello()
    }

    func stop() {
        advertiser?.stopAdvertisingPeer()
        browser?.stopBrowsingForPeers()
        session.disconnect()
        connectedPeerNames = []
        discoveredPeerNames = []
        sentAssetNames = [:]
        progressObservations = [:]
        receivingProgress = [:]
    }

    func sendProjectSnapshot(_ project: CompanionProjectSnapshot) {
        send(CompanionSyncEnvelope(kind: .projectSnapshot, project: project))
        sendAssets(for: project.captures)
    }

    func sendProjectFocus(_ projectID: UUID) {
        send(CompanionSyncEnvelope(kind: .projectFocus, focus: CompanionProjectFocus(projectID: projectID)))
    }

    func sendCaptureUpsert(_ capture: CompanionCaptureSnapshot) {
        send(CompanionSyncEnvelope(kind: .captureUpsert, capture: capture))
        sendAssets(for: [capture])
    }

    func sendMetadataPatch(_ patch: CompanionCaptureMetadataPatch) {
        apply(patch)
        pendingMetadataFingerprints[patch.captureID] = patch.metadataFingerprint
        pendingMetadataSyncCount = pendingMetadataFingerprints.count
        lastSyncMismatch = nil
        send(CompanionSyncEnvelope(kind: .metadataPatch, patch: patch))
    }

    func sendReviewOpen(_ capture: CompanionCaptureSnapshot) {
        activeReviewCapture = capture
        send(CompanionSyncEnvelope(kind: .reviewOpen, capture: capture))
        sendAssets(for: [capture])
    }

    func sendReviewClose(captureID: UUID) {
        if activeReviewCapture?.id == captureID {
            activeReviewCapture = nil
        }
        let command = CompanionReviewCommand(captureID: captureID)
        send(CompanionSyncEnvelope(kind: .reviewClose, reviewCommand: command))
    }

    func sendReviewSave(_ patch: CompanionCaptureMetadataPatch) {
        apply(patch)
        let command = CompanionReviewCommand(captureID: patch.captureID)
        send(CompanionSyncEnvelope(kind: .reviewSave, patch: patch, reviewCommand: command))
    }

    func seed(projects: [CompanionProjectSnapshot], captures: [CompanionCaptureSnapshot]) {
        receivedProjects = projects.sorted { $0.updatedAt > $1.updatedAt }
        // Reopen on the project the camera last focused (persisted across
        // relaunches), so the companion shows the right project immediately
        // from its local cache instead of an arbitrary one until a peer syncs.
        let persisted = UserDefaults.standard.string(forKey: Self.activeProjectDefaultsKey).flatMap(UUID.init)
        if let persisted, let match = receivedProjects.first(where: { $0.id == persisted }) {
            activeProjectID = match.id
            replaceVisibleCaptures(with: match.captures)
        } else if let activeProject = receivedProjects.first {
            activeProjectID = activeProject.id
            replaceVisibleCaptures(with: activeProject.captures)
        } else {
            activeProjectID = nil
            replaceVisibleCaptures(with: captures.filter { $0.projectID == nil })
        }
    }

    private func startAdvertising() {
        advertiser = MCNearbyServiceAdvertiser(peer: peerID, discoveryInfo: ["role": role.rawValue], serviceType: CompanionSync.serviceType)
        advertiser?.delegate = self
        advertiser?.startAdvertisingPeer()
    }

    private func startBrowsing() {
        browser = MCNearbyServiceBrowser(peer: peerID, serviceType: CompanionSync.serviceType)
        browser?.delegate = self
        browser?.startBrowsingForPeers()
    }

    private func sendHello() {
        // The companion's hello doubles as its asset-cache manifest — the
        // camera must merge it BEFORE it starts blasting `sendResource` calls,
        // which is why the camera's full rebroadcast is triggered by receiving
        // this hello (see `receive`), not by the raw session-connect event.
        let manifest = role == .companion ? Self.localAssetManifest() : nil
        let hello = CompanionHello(role: role,
                                   deviceName: peerID.displayName,
                                   protocolVersion: CompanionSync.appProtocolVersion,
                                   assetNames: manifest)
        send(CompanionSyncEnvelope(kind: .hello, hello: hello))
    }

    /// Every capture asset filename already present in the local store — the
    /// companion's on-disk cache, advertised to the camera so cached files
    /// never re-cross the wire.
    static func localAssetManifest() -> [String] {
        let contents = (try? FileManager.default.contentsOfDirectory(at: CaptureStore.capturesDir,
                                                                     includingPropertiesForKeys: nil)) ?? []
        return contents.map(\.lastPathComponent)
    }

    private func send(_ envelope: CompanionSyncEnvelope) {
        guard !session.connectedPeers.isEmpty else {
            guard envelope.kind != .hello else { return }
            queue(envelope)
            return
        }
        do {
            let data = try encoder.encode(envelope)
            try session.send(data, toPeers: session.connectedPeers, with: .reliable)
        } catch {
            lastError = error.localizedDescription
            queue(envelope)
        }
    }

    private func queue(_ envelope: CompanionSyncEnvelope) {
        if envelope.kind == .metadataPatch, let patch = envelope.patch {
            queuedEnvelopes.removeAll { $0.kind == .metadataPatch && $0.patch?.captureID == patch.captureID }
        }
        if envelope.kind == .projectFocus {
            // Only the latest focus matters — drop any earlier queued one.
            queuedEnvelopes.removeAll { $0.kind == .projectFocus }
        }
        queuedEnvelopes.append(envelope)
        queuedEnvelopeCount = queuedEnvelopes.count
    }

    private func flushQueuedEnvelopes() {
        guard !session.connectedPeers.isEmpty, !queuedEnvelopes.isEmpty else { return }
        let envelopes = queuedEnvelopes
        queuedEnvelopes = []
        queuedEnvelopeCount = 0
        for envelope in envelopes {
            send(envelope)
        }
    }

    private func sendAssets(for captures: [CompanionCaptureSnapshot]) {
        guard !session.connectedPeers.isEmpty else { return }
        for capture in captures {
            for name in capture.assetNames {
                let url = CaptureStore.url(for: name)
                guard FileManager.default.fileExists(atPath: url.path) else { continue }
                for peer in session.connectedPeers {
                    guard !(sentAssetNames[peer]?.contains(name) ?? false) else { continue }
                    sentAssetNames[peer, default: []].insert(name)
                    session.sendResource(at: url, withName: name, toPeer: peer) { [weak self] error in
                        guard let error else { return }
                        Task { @MainActor in
                            self?.lastError = error.localizedDescription
                            self?.sentAssetNames[peer]?.remove(name)
                        }
                    }
                }
            }
        }
    }

    func receive(_ envelope: CompanionSyncEnvelope, from peer: MCPeerID? = nil) {
        switch envelope.kind {
        case .hello:
            guard let hello = envelope.hello else { return }
            // A companion's hello carries its on-disk asset manifest: merge it
            // FIRST so the rebroadcast that follows (hub's onPeerConnected →
            // broadcastAllProjects) skips every file the peer already caches.
            if let peer, let names = hello.assetNames {
                sentAssetNames[peer, default: []].formUnion(names)
            }
            onPeerConnected?()
        case .projectSnapshot:
            guard let project = envelope.project else { return }
            receivedProjects.removeAll { $0.id == project.id }
            receivedProjects.append(project)
            receivedProjects.sort { $0.updatedAt > $1.updatedAt }
            // Snapshots refresh content but do NOT steal focus: on reconnect
            // the camera rebroadcasts EVERY project, and letting each arrival
            // switch the visible list left the companion parked on whichever
            // snapshot landed last. Only `.projectFocus` switches projects.
            if activeProjectID == nil {
                activeProjectID = project.id
            }
            if activeProjectID == project.id {
                replaceVisibleCaptures(with: project.captures)
                persistActiveProject(project.id)
            }
            markAuthoritativeSnapshotVerified()
            onProjectSnapshotReceived?(project)
        case .projectFocus:
            guard let focus = envelope.focus else { return }
            activeProjectID = focus.projectID
            persistActiveProject(focus.projectID)
            if let project = receivedProjects.first(where: { $0.id == focus.projectID }) {
                replaceVisibleCaptures(with: project.captures)
            }
            // No local snapshot yet (first-ever sync of this project): keep the
            // current list; the snapshot for it arrives next and matches
            // `activeProjectID`, which swaps the list then.
        case .captureUpsert:
            guard let capture = envelope.capture else { return }
            if let activeProjectID, capture.projectID != activeProjectID {
                onCaptureSnapshotReceived?(capture)
                return
            }
            merge(captures: [capture])
            verifyPendingMetadataIfNeeded(capture)
            if pendingMetadataFingerprints[capture.id] == nil, lastSyncMismatch == nil {
                markAuthoritativeSnapshotVerified()
            }
            onCaptureSnapshotReceived?(capture)
        case .captureDelete:
            guard let capture = envelope.capture else { return }
            receivedCaptures.removeAll { $0.id == capture.id }
        case .metadataPatch:
            guard let patch = envelope.patch else { return }
            invalidateValidation()
            apply(patch)
            onMetadataPatchReceived?(patch)
        case .reviewOpen:
            guard let capture = envelope.capture else { return }
            activeReviewCapture = capture
            verifyPendingMetadataIfNeeded(capture)
            if pendingMetadataFingerprints[capture.id] == nil, lastSyncMismatch == nil {
                markAuthoritativeSnapshotVerified()
            }
            onReviewSnapshotReceived?(capture)
        case .reviewClose:
            guard let command = envelope.reviewCommand else { return }
            if activeReviewCapture?.id == command.captureID {
                activeReviewCapture = nil
            }
            onReviewClosed?(command.captureID)
        case .reviewSave:
            guard let command = envelope.reviewCommand else { return }
            if let patch = envelope.patch {
                invalidateValidation()
                apply(patch)
                onMetadataPatchReceived?(patch)
            }
            onReviewSaveRequested?(command.captureID)
        }
    }

    private func merge(captures: [CompanionCaptureSnapshot]) {
        for capture in captures {
            receivedCaptures.removeAll { $0.id == capture.id }
            receivedCaptures.append(capture)
        }
        receivedCaptures.sort { $0.createdAt > $1.createdAt }
    }

    private func replaceVisibleCaptures(with captures: [CompanionCaptureSnapshot]) {
        receivedCaptures = captures.sorted { $0.createdAt > $1.createdAt }
    }

    private func apply(_ patch: CompanionCaptureMetadataPatch) {
        if activeReviewCapture?.id == patch.captureID {
            activeReviewCapture?.scene = patch.scene
            activeReviewCapture?.shot = patch.shot
            activeReviewCapture?.intExt = patch.intExt
            activeReviewCapture?.dayNight = patch.dayNight
            activeReviewCapture?.directorNote = patch.directorNote
            activeReviewCapture?.notes = patch.notes
            activeReviewCapture?.locationName = patch.locationName
            activeReviewCapture?.cameraMovement = patch.movement
        }
        guard let index = receivedCaptures.firstIndex(where: { $0.id == patch.captureID }) else { return }
        receivedCaptures[index].scene = patch.scene
        receivedCaptures[index].shot = patch.shot
        receivedCaptures[index].intExt = patch.intExt
        receivedCaptures[index].dayNight = patch.dayNight
        receivedCaptures[index].directorNote = patch.directorNote
        receivedCaptures[index].notes = patch.notes
        receivedCaptures[index].locationName = patch.locationName
        receivedCaptures[index].cameraMovement = patch.movement
    }

    private func verifyPendingMetadataIfNeeded(_ capture: CompanionCaptureSnapshot) {
        guard let expected = pendingMetadataFingerprints[capture.id] else { return }
        if capture.metadataFingerprint == expected {
            pendingMetadataFingerprints.removeValue(forKey: capture.id)
            pendingMetadataSyncCount = pendingMetadataFingerprints.count
            lastSyncMismatch = nil
        } else {
            lastSyncMismatch = "Metadata mismatch on Scene \(capture.scene.isEmpty ? "-" : capture.scene) / Shot \(capture.shot.isEmpty ? "-" : capture.shot)"
        }
    }

    private func persistActiveProject(_ id: UUID) {
        guard role == .companion else { return }
        UserDefaults.standard.set(id.uuidString, forKey: Self.activeProjectDefaultsKey)
    }

    private func invalidateValidation() {
        lastVerifiedAt = nil
        lastSyncMismatch = nil
    }

    private func markAuthoritativeSnapshotVerified() {
        guard queuedEnvelopeCount == 0, pendingMetadataSyncCount == 0, lastSyncMismatch == nil else { return }
        lastVerifiedAt = .now
    }
}

extension CompanionSyncService: MCSessionDelegate {
    nonisolated func session(_ session: MCSession, peer peerID: MCPeerID, didChange state: MCSessionState) {
        Task { @MainActor in
            connectedPeerNames = session.connectedPeers.map(\.displayName).sorted()
            if state == .connected {
                sendHello()
                flushQueuedEnvelopes()
                // The full rebroadcast (onPeerConnected) fires when the peer's
                // hello arrives, so the camera has the companion's asset-cache
                // manifest before deciding which files to transfer.
            }
        }
    }

    nonisolated func session(_ session: MCSession, didReceive data: Data, fromPeer peerID: MCPeerID) {
        Task { @MainActor in
            do {
                let envelope = try decoder.decode(CompanionSyncEnvelope.self, from: data)
                receive(envelope, from: peerID)
            } catch {
                lastError = error.localizedDescription
            }
        }
    }

    nonisolated func session(_ session: MCSession, didReceive stream: InputStream, withName streamName: String, fromPeer peerID: MCPeerID) {}

    nonisolated func session(_ session: MCSession, didStartReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, with progress: Progress) {
        Task { @MainActor in
            self.receivingProgress[resourceName] = progress.fractionCompleted
            // `Progress.fractionCompleted` is KVO-compliant; MultipeerConnectivity
            // updates it on a background queue as bytes arrive, so hop back to
            // MainActor before touching the @Published dictionary.
            let observation = progress.observe(\.fractionCompleted, options: [.new]) { [weak self] observedProgress, _ in
                Task { @MainActor in
                    self?.receivingProgress[resourceName] = observedProgress.fractionCompleted
                }
            }
            self.progressObservations[resourceName] = observation
        }
    }

    nonisolated func session(_ session: MCSession, didFinishReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, at localURL: URL?, withError error: Error?) {
        Task { @MainActor in
            self.progressObservations.removeValue(forKey: resourceName)
            self.receivingProgress.removeValue(forKey: resourceName)
            if let error {
                lastError = error.localizedDescription
                return
            }
            guard let localURL else { return }
            let destination = CaptureStore.url(for: resourceName)
            try? FileManager.default.removeItem(at: destination)
            do {
                try FileManager.default.copyItem(at: localURL, to: destination)
                CompanionAssetFailureTracker.clear(resourceName)
                receivedAssetTick &+= 1
            } catch {
                lastError = error.localizedDescription
            }
        }
    }
}

extension CompanionSyncService: MCNearbyServiceAdvertiserDelegate {
    nonisolated func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didReceiveInvitationFromPeer peerID: MCPeerID, withContext context: Data?, invitationHandler: @escaping (Bool, MCSession?) -> Void) {
        invitationHandler(true, session)
    }

    nonisolated func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didNotStartAdvertisingPeer error: Error) {
        Task { @MainActor in lastError = error.localizedDescription }
    }
}

extension CompanionSyncService: MCNearbyServiceBrowserDelegate {
    nonisolated func browser(_ browser: MCNearbyServiceBrowser, foundPeer peerID: MCPeerID, withDiscoveryInfo info: [String: String]?) {
        Task { @MainActor in
            if !discoveredPeerNames.contains(peerID.displayName) {
                discoveredPeerNames.append(peerID.displayName)
                discoveredPeerNames.sort()
            }
            browser.invitePeer(peerID, to: session, withContext: nil, timeout: 10)
        }
    }

    nonisolated func browser(_ browser: MCNearbyServiceBrowser, lostPeer peerID: MCPeerID) {
        Task { @MainActor in discoveredPeerNames.removeAll { $0 == peerID.displayName } }
    }

    nonisolated func browser(_ browser: MCNearbyServiceBrowser, didNotStartBrowsingForPeers error: Error) {
        Task { @MainActor in lastError = error.localizedDescription }
    }
}
