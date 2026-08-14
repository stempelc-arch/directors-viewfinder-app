//
//  CompanionDashboardView.swift
//  DirectorsViewfinder
//
//  iPad companion surface for reviewing synced captures and editing slate metadata.
//

import SwiftUI

struct CompanionDashboardView: View {
    @ObservedObject var sync: CompanionSyncService
    @State private var selection: CompanionCaptureSnapshot.ID?
    @AppStorage("companionJumpToNewest") private var jumpToNewest = true
    @AppStorage("companionSidebarVisible") private var sidebarVisible = true
    @AppStorage("companionGalleryArrangeOrder") private var arrangeOrder = GalleryArrangeOrder.scene

    private var isConnected: Bool {
        !sync.connectedPeerNames.isEmpty
    }

    private var selectedCapture: CompanionCaptureSnapshot? {
        guard let selection else { return displayCaptures.first }
        return displayCaptures.first { $0.id == selection }
    }

    private var selectedProject: CompanionProjectSnapshot? {
        guard let projectID = selectedCapture?.projectID else { return nil }
        return sync.receivedProjects.first { $0.id == projectID }
    }

    private var displayCaptures: [CompanionCaptureSnapshot] {
        let captures: [CompanionCaptureSnapshot]
        if let active = sync.activeReviewCapture {
            captures = [active] + sync.receivedCaptures.filter { $0.id != active.id }
        } else {
            captures = sync.receivedCaptures
        }
        return arrangeOrder.sorted(
            captures,
            scene: { $0.scene }, shot: { $0.shot },
            createdAt: { $0.createdAt }, id: { $0.id }
        )
    }

    private var newestCapture: CompanionCaptureSnapshot? {
        displayCaptures.max { $0.createdAt < $1.createdAt }
    }

    var body: some View {
        GeometryReader { proxy in
            if proxy.size.width >= 820 {
                HStack(spacing: 0) {
                    if sidebarVisible {
                        captureSidebar
                            .frame(width: min(340, max(280, proxy.size.width * 0.28)))
                            .transition(.move(edge: .leading))

                        Divider()
                            .overlay(Color.white.opacity(0.08))
                            .transition(.opacity)
                    }

                    detailPane
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(width: proxy.size.width, height: proxy.size.height)
            } else {
                NavigationStack {
                    captureList
                        .navigationTitle("Tether")
                        .toolbar {
                            ToolbarItem(placement: .topBarTrailing) {
                                HStack(spacing: 10) {
                                    DVArrangeByMenu(selection: $arrangeOrder, iconOnly: true)
                                    captureFollowModeButton
                                    connectionBadge
                                }
                            }
                        }
                }
            }
        }
        .background(Color.dvBg.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .onAppear {
            if selection == nil {
                selection = displayCaptures.first?.id
            }
        }
        .onChange(of: sync.receivedCaptures) { oldCaptures, captures in
            let visible = displayCaptures
            if selection == nil || !visible.contains(where: { $0.id == selection }) {
                selection = jumpToNewest ? newestCapture?.id : visible.first?.id
            } else if jumpToNewest, oldCaptures.first?.id != captures.first?.id {
                selection = newestCapture?.id
            }
        }
        .onChange(of: sync.activeReviewCapture) { _, review in
            if jumpToNewest, let review {
                selection = review.id
            } else if selection == review?.id {
                selection = jumpToNewest ? newestCapture?.id : displayCaptures.first?.id
            }
        }
    }

    private var captureSidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                sidebarSyncStatus
                captureFollowModeButton
            }
            .padding(.horizontal, 18)
            .padding(.top, 16)

            HStack {
                Text("ARRANGE BY")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color.dvMuted)
                    .kerning(1)
                Spacer()
                DVArrangeByMenu(selection: $arrangeOrder)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 10)

            captureList
        }
        .background(Color.black.opacity(0.24))
    }

    private var captureList: some View {
        List(displayCaptures, selection: $selection) { capture in
            CompanionCaptureRow(
                capture: capture,
                isReviewSession: sync.activeReviewCapture?.id == capture.id,
                assetTick: sync.receivedAssetTick,
                transferFraction: sync.receivingProgress[capture.assetNames.first ?? ""]
            )
            .tag(capture.id)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Color.clear)
    }

    private var detailPane: some View {
        Group {
            if let selectedCapture {
                CompanionCaptureEditor(
                    capture: selectedCapture,
                    project: selectedProject,
                    sync: sync,
                    isReviewSession: sync.activeReviewCapture?.id == selectedCapture.id,
                    onPreviewTap: {
                        withAnimation(.easeInOut(duration: 0.25)) { sidebarVisible.toggle() }
                    },
                    onCommitSave: { patch in
                        CompanionSyncHub.shared.requestReviewSave(patch)
                    },
                    onRetake: { captureID in
                        CompanionSyncHub.shared.broadcastReviewClose(captureID: captureID)
                    }
                ) { patch in
                    CompanionSyncHub.shared.sendMetadataPatch(patch)
                }
            } else {
                DVEmptyState(
                    icon: "ipad.and.iphone",
                    title: "Waiting for Camera",
                    subtitle: "Open Directors Viewfinder on the camera device. Captures appear here as they sync."
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private var connectionBadge: some View {
        Label(isConnected ? "Connected" : "Searching", systemImage: isConnected ? "antenna.radiowaves.left.and.right" : "antenna.radiowaves.left.and.right.slash")
            .labelStyle(.iconOnly)
            .foregroundStyle(isConnected ? Color.dvAmber : .secondary)
            .font(.system(size: 17, weight: .semibold))
            .frame(width: 36, height: 36)
            .background(Color.white.opacity(0.08))
            .clipShape(Circle())
    }

    private var sidebarSyncStatus: some View {
        HStack(spacing: 8) {
            Image(systemName: sidebarSyncStatusIcon)
                .font(.system(size: 13, weight: .bold))
                .frame(width: 16)
            VStack(alignment: .trailing, spacing: 2) {
                Text(sidebarSyncStatusTitle)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.78)
                    .allowsTightening(true)
                Text(sidebarSyncStatusSubtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.78)
                    .allowsTightening(true)
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .foregroundStyle(sidebarSyncStatusColor)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, minHeight: 44)
        .background(Color.white.opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .layoutPriority(1)
    }

    private var sidebarSyncStatusIcon: String {
        if sync.lastSyncMismatch != nil { return "exclamationmark.triangle.fill" }
        if sync.pendingMetadataSyncCount > 0 || sync.queuedEnvelopeCount > 0 { return "arrow.triangle.2.circlepath" }
        if sync.connectedPeerNames.isEmpty { return "wifi.slash" }
        if sync.lastVerifiedAt == nil { return "checkmark.seal" }
        return "checkmark.seal.fill"
    }

    private var sidebarSyncStatusTitle: String {
        if let mismatch = sync.lastSyncMismatch { return mismatch }
        if sync.pendingMetadataSyncCount > 0 { return "Verifying edits" }
        if sync.queuedEnvelopeCount > 0 { return "Queued for reconnect" }
        if sync.connectedPeerNames.isEmpty { return "Waiting for camera" }
        if sync.lastVerifiedAt == nil { return "Awaiting validation" }
        return "Verified sync"
    }

    private var sidebarSyncStatusSubtitle: String {
        if sync.connectedPeerNames.isEmpty { return "Connect before validation" }
        if let verified = sync.lastVerifiedAt {
            return "Validated \(verified.formatted(date: .omitted, time: .shortened))"
        }
        return "No confirmed camera snapshot yet"
    }

    private var sidebarSyncStatusColor: Color {
        if sync.lastSyncMismatch != nil { return .red }
        if sync.pendingMetadataSyncCount > 0 || sync.queuedEnvelopeCount > 0 { return Color.dvAmber }
        if sync.connectedPeerNames.isEmpty { return .secondary }
        if sync.lastVerifiedAt == nil { return Color.dvAmber }
        return .green
    }

    private var captureFollowModeButton: some View {
        Button {
            jumpToNewest.toggle()
            if jumpToNewest {
                selection = newestCapture?.id
            }
        } label: {
            Label(jumpToNewest ? "Latest" : "Stay", systemImage: jumpToNewest ? "forward.end.fill" : "pin.fill")
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
                .frame(minWidth: 74, minHeight: 32)
        }
        .buttonStyle(.bordered)
        .tint(jumpToNewest ? Color.dvAmber : .secondary)
        .help(jumpToNewest ? "Always show the latest capture" : "Stay on the selected capture")
    }
}

private struct CompanionCaptureRow: View {
    let capture: CompanionCaptureSnapshot
    var isReviewSession = false
    let assetTick: Int
    /// Fraction complete (0...1) of the master file's Multipeer transfer, from
    /// `CompanionSyncService.receivingProgress`. nil once it finishes (or if it
    /// was already fully synced before this row ever appeared).
    var transferFraction: Double?

    var body: some View {
        HStack(spacing: 12) {
            ZStack(alignment: .bottom) {
                CompanionCaptureThumbnail(capture: capture,
                                          assetTick: assetTick,
                                          maxDimension: 200,
                                          preferPreviewJPEG: isReviewSession)
                if let transferFraction, transferFraction < 1 {
                    transferProgressBar(transferFraction)
                }
            }
            .frame(width: 64, height: 42)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 3) {
                Text(slateTitle)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(capture.lensName.isEmpty ? "No lens metadata" : capture.lensName)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            if isReviewSession {
                Text("REVIEW")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(Color.dvAmber)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
            }
        }
        .padding(.vertical, 4)
    }

    private var slateTitle: String {
        let scene = capture.scene.isEmpty ? "-" : capture.scene
        let shot = capture.shot.isEmpty ? "-" : capture.shot
        return "Scene \(scene) / Shot \(shot)"
    }

    private func transferProgressBar(_ fraction: Double) -> some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Color.black.opacity(0.45)
                Color.dvAmber
                    .frame(width: proxy.size.width * max(0, min(1, fraction)))
            }
        }
        .frame(height: 3)
    }
}

/// Renders a synced capture through the SAME `CaptureRenderer` pipeline the
/// camera app itself uses for the gallery/PDF/widget — the wire only carries
/// ONE master file (`CompanionCaptureSnapshot.thumbRequest`), so the graded
/// look was already baked on the phone; this just reproduces the cinema crop
/// (fovRatio/aspect) locally. Runs off-main via `ThumbnailLoader` (RAW develops
/// aren't free), so this is an async image, not a synchronous disk read.
private struct CompanionCaptureThumbnail: View {
    let capture: CompanionCaptureSnapshot
    var assetTick: Int = 0
    var maxDimension: CGFloat = 200
    /// `.fill` is used when the caller provides an explicit cinema-aspect frame:
    /// any stale inline preview raster is cropped to that frame while the full
    /// renderer catches up.
    var contentMode: ContentMode = .fill
    var showsSkyOverlay = true
    var showsStandInOverlay = true
    var preferPreviewJPEG = false

    @State private var image: UIImage?
    @State private var skyOverlayImage: UIImage?
    @State private var standInOverlayImage: UIImage?

    /// The tiny inline preview carried with the metadata envelope — decodes
    /// instantly (no disk I/O, no develop), so it's shown the moment the
    /// capture syncs, before `image` finishes loading from the (possibly still
    /// mid-transfer) master file.
    private var placeholder: UIImage? {
        capture.previewJPEG.flatMap(UIImage.init(data:))
    }

    var body: some View {
        Group {
            if let shown = authoritativePreview ?? image ?? placeholder {
                Image(uiImage: shown)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
                    .overlay {
                        if authoritativePreview == nil, image != nil, showsSkyOverlay, let skyOverlayImage {
                            Image(uiImage: skyOverlayImage)
                                .resizable()
                                .aspectRatio(contentMode: contentMode)
                        }
                        if authoritativePreview == nil, image != nil, showsStandInOverlay, let standInOverlayImage {
                            Image(uiImage: standInOverlayImage)
                                .resizable()
                                .aspectRatio(contentMode: contentMode)
                        }
                    }
            } else {
                Rectangle()
                    .fill(Color.white.opacity(0.08))
                    .overlay(Image(systemName: "photo").foregroundStyle(.secondary))
            }
        }
        // Keyed on assetTick too: the master may still be mid-transfer when this
        // view first appears (e.g. jumping straight to a brand-new "Latest"
        // capture), so a later-arriving asset needs to re-trigger the render.
        .task(id: thumbnailTaskKey) {
            if preferPreviewJPEG, placeholder != nil {
                image = nil
                skyOverlayImage = nil
                standInOverlayImage = nil
                return
            }
            let sourceName = capture.thumbRequest.sourceName
            // A known-missing master (dropped mid-transfer) will fail again
            // every time — don't re-develop/re-log until the tracker is
            // cleared by that asset actually finishing.
            guard !CompanionAssetFailureTracker.hasFailed(sourceName) else { return }
            if let loaded = await CaptureRenderer.ThumbnailLoader.shared.load(capture.thumbRequest, maxDimension: maxDimension) {
                image = loaded
                skyOverlayImage = Self.skyOverlay(for: capture)
                standInOverlayImage = Self.standInOverlay(for: capture)
            } else {
                CompanionAssetFailureTracker.markFailed(sourceName)
            }
        }
    }

    private var authoritativePreview: UIImage? {
        preferPreviewJPEG ? placeholder : nil
    }

    private var thumbnailTaskKey: String {
        var parts: [String] = []
        parts.append(capture.id.uuidString)
        parts.append(String(assetTick))
        parts.append(String(Int(maxDimension)))
        parts.append(preferPreviewJPEG ? "preview" : "render")
        parts.append(capture.sunOverlayFilename ?? "")
        parts.append(capture.skyBody)
        parts.append(capture.sunFinderTimestamp.map { String($0) } ?? "")
        parts.append(capture.standInFilename ?? "")
        parts.append(capture.sunAzimuth.map { String($0) } ?? "")
        parts.append(capture.sunAltitude.map { String($0) } ?? "")
        parts.append(capture.capturedSunHeadingDeg.map { String($0) } ?? "")
        parts.append(capture.headingDeg.map { String($0) } ?? "")
        parts.append(capture.cameraPitch.map { String($0) } ?? "")
        return parts.joined(separator: "|")
    }

    private static func skyOverlay(for capture: CompanionCaptureSnapshot) -> UIImage? {
        guard let baked = CaptureStore.overlayImage(named: capture.sunOverlayFilename) else { return nil }
        let aspect = AnamorphicEngine.resolveCapturedAspect(id: capture.captureAspectRatioID,
                                                            label: capture.ovAspectLabel) ?? AspectRatio.standard
        return CaptureRenderer.cinemaFramed(baked, fovRatio: capture.fovRatio, aspect: aspect, opaque: false)
    }

    private static func standInOverlay(for capture: CompanionCaptureSnapshot) -> UIImage? {
        guard let raw = CaptureStore.overlayImage(named: capture.standInFilename) else { return nil }
        let aspect = AnamorphicEngine.resolveCapturedAspect(id: capture.captureAspectRatioID,
                                                            label: capture.ovAspectLabel) ?? AspectRatio.standard
        return CaptureRenderer.cinemaFramed(raw, fovRatio: capture.fovRatio, aspect: aspect, opaque: false)
    }
}

/// Plain-header sibling of `SlateCard` (SlateCardComponents.swift) — identical
/// dark rounded chrome, but a plain uppercase caption title instead of clapper
/// stripes (those are the slate's own visual identity, not a generic "section"
/// marker). Used for Technical Information / Shadow Map / Sun Azimuth so all
/// four capture-detail sections read as one matched family of equally-styled
/// cards.
private struct SectionCard<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title.uppercased())
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .kerning(0.5)
            content
        }
        .padding(18)
        // maxHeight lets the chrome stretch when a matched row proposes its
        // shared (taller) height — see the `.fixedSize` rows in
        // `CompanionCaptureEditor` — while leaving the card's own ideal
        // height at its natural content size.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(white: 0.10))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .stroke(Color.white.opacity(0.12), lineWidth: 1))
    }
}

private struct CompanionCaptureEditor: View {
    let capture: CompanionCaptureSnapshot
    let project: CompanionProjectSnapshot?
    @ObservedObject var sync: CompanionSyncService
    let isReviewSession: Bool
    let onPreviewTap: () -> Void
    let onCommitSave: (CompanionCaptureMetadataPatch) -> Void
    let onRetake: (CompanionCaptureSnapshot.ID) -> Void
    let onSave: (CompanionCaptureMetadataPatch) -> Void

    @State private var scene: String
    @State private var shot: String
    @State private var intExt: String
    @State private var dayNight: String
    @State private var directorNote: String
    @State private var notes: String
    @State private var locationName: String
    @State private var movement: String
    @State private var autosyncTask: Task<Void, Never>?
    @State private var autosyncMessage = "Auto sync ready"
    @State private var lastSentFingerprint: String
    @State private var suppressAutosync = false
    @State private var skyMapImage: UIImage?
    @State private var skyMapLoaded = false
    /// The `skyMapTaskKey` the current `skyMapImage` was rendered from — lets a
    /// size-only re-render (sidebar toggle) keep showing the old image while the
    /// new one loads, while a genuine geometry change clears it immediately.
    @State private var renderedSkyMapGeometry = ""
    /// The map tile's settled on-screen size (reported by `skyMapSection`); the
    /// render task draws the snapshot at exactly this size.
    @State private var skyMapTileSize: CGSize = .zero
    /// The outgoing render, held fully opaque BENEATH `skyMapImage` while the new
    /// one fades in (see `crossfadeSkyMap`). A plain symmetric crossfade dips both
    /// images to half-opacity at the midpoint, flashing the dark tile backing.
    @State private var skyMapUnderlay: UIImage?
    /// Finished renders keyed by `skyMapRenderKey` — toggling the sidebar back to
    /// a size that's already been rendered swaps instantly instead of re-fetching
    /// satellite tiles (which left the old-size render crop-filled on screen for
    /// the whole network round-trip). Cleared when the capture changes.
    @State private var skyMapCache: [String: UIImage] = [:]
    @AppStorage("companionReview.showSkyOverlay") private var showSkyOverlay = true
    @AppStorage("companionReview.showStandInOverlay") private var showStandInOverlay = true

    init(
        capture: CompanionCaptureSnapshot,
        project: CompanionProjectSnapshot?,
        sync: CompanionSyncService,
        isReviewSession: Bool,
        onPreviewTap: @escaping () -> Void,
        onCommitSave: @escaping (CompanionCaptureMetadataPatch) -> Void,
        onRetake: @escaping (CompanionCaptureSnapshot.ID) -> Void,
        onSave: @escaping (CompanionCaptureMetadataPatch) -> Void
    ) {
        self.capture = capture
        self.project = project
        self.sync = sync
        self.isReviewSession = isReviewSession
        self.onPreviewTap = onPreviewTap
        self.onCommitSave = onCommitSave
        self.onRetake = onRetake
        self.onSave = onSave
        _scene = State(initialValue: capture.scene)
        _shot = State(initialValue: capture.shot)
        _intExt = State(initialValue: capture.intExt)
        _dayNight = State(initialValue: capture.dayNight)
        // The two note fields were merged into one "Director's Notes"; fold any
        // legacy `notes` content into the director's note and retire the field.
        _directorNote = State(initialValue: Capture.mergeNotes(capture.directorNote, capture.notes))
        _notes = State(initialValue: "")
        _locationName = State(initialValue: capture.locationName)
        _movement = State(initialValue: capture.cameraMovement)
        _lastSentFingerprint = State(initialValue: capture.metadataFingerprint)
    }

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if isReviewSession {
                        reviewActionBar
                            .padding(.horizontal, columnInset)
                    }
                    previewImage(width: proxy.size.width)

                    let columnContentWidth = max(0, proxy.size.width - columnInset * 2)
                    let columnWidth = max(0, (columnContentWidth - columnSpacing) / 2)

                    // Four equally-sized sections in a 2x2 grid — Slate | Shadow
                    // Map on top, Technical Information | Sun Azimuth below.
                    // Each row is `.fixedSize(vertical:)`-sized to its tallest
                    // card and the other card stretches to match (see `gridRow`)
                    // — a SINGLE layout pass, so a sidebar toggle resizes the
                    // whole grid smoothly inside one animation transaction. (The
                    // previous PreferenceKey height-matching needed layout →
                    // measure → state → re-layout, which always lagged the
                    // width animation by a beat and looked like a second snap.)
                    VStack(alignment: .leading, spacing: columnSpacing) {
                        slateRow(width: columnWidth)
                        technicalRow(width: columnWidth)
                    }
                    .frame(width: columnContentWidth, alignment: .leading)
                    .padding(.horizontal, columnInset)
                    .task(id: skyMapRenderKey) {
                        // Render the map at the tile's ACTUAL on-screen size
                        // (measured by `skyMapSection`) and display it 1:1 — the
                        // renderer centers the graphic and scales it to the
                        // shorter side, so the whole graphic is always visible
                        // and as large as fits, with satellite filling the rest.
                        // Keyed on geometry + size, so a sidebar toggle
                        // re-renders at the new size.
                        if renderedSkyMapGeometry != skyMapTaskKey {
                            skyMapImage = nil
                            skyMapUnderlay = nil
                            skyMapLoaded = false
                        }
                        guard capture.latitude != nil, capture.longitude != nil,
                              skyMapTileSize.width > 1, skyMapTileSize.height > 1 else { return }
                        // A size we've already rendered (toggling the sidebar back)
                        // swaps in immediately — no tile fetch, no waiting.
                        if let cached = skyMapCache[skyMapRenderKey] {
                            crossfadeSkyMap(to: cached)
                            return
                        }
                        // Coalesce the resize burst: the tile size changes every
                        // frame of the toggle animation; each key change cancels
                        // this sleep and restarts the task, so only the settled
                        // size actually renders.
                        try? await Task.sleep(nanoseconds: 150_000_000)
                        guard !Task.isCancelled else { return }
                        if let img = await CaptureSkyMapRenderer.image(
                            for: capture, size: skyMapTileSize,
                            bleed: Self.skyMapBleed, metersPerPoint: Self.skyMapMetersPerPoint) {
                            skyMapCache[skyMapRenderKey] = img
                            crossfadeSkyMap(to: img)
                        }
                        skyMapLoaded = true
                    }
                }
                .padding(.vertical, 22)
                .frame(maxWidth: .infinity, alignment: .center)
            }
            .scrollIndicators(.hidden)
        }
        .background(Color.dvBg.ignoresSafeArea())
        .onAppear {
            lastSentFingerprint = currentPatch.metadataFingerprint
        }
        .onDisappear {
            autosyncTask?.cancel()
        }
        .onChange(of: capture.id) { _, _ in resetState() }
        .onChange(of: capture.metadataFingerprint) { _, _ in applyIncomingMetadata() }
        .onChange(of: metadataValues) { _, _ in scheduleAutosync() }
    }

    private var columnSpacing: CGFloat { 22 }
    private var columnInset: CGFloat { 20 }

    private var reviewActionBar: some View {
        HStack(spacing: 12) {
            Label("Live Review", systemImage: "iphone.and.arrow.forward")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.dvAmber)
            Spacer()
            Button("Retake", role: .destructive) {
                autosyncTask?.cancel()
                onRetake(capture.id)
            }
            .buttonStyle(.bordered)
            Button("Save") {
                autosyncTask?.cancel()
                onSave(currentPatch)
                lastSentFingerprint = currentPatch.metadataFingerprint
                onCommitSave(currentPatch)
            }
            .buttonStyle(.borderedProminent)
            .tint(Color.dvAmber)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color.white.opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private var hasOverlayPictograms: Bool {
        capture.sunOverlayFilename != nil || capture.standInFilename != nil
    }

    private var overlayPictograms: some View {
        HStack(spacing: 8) {
            if capture.sunOverlayFilename != nil {
                Button {
                    showSkyOverlay.toggle()
                } label: {
                    Image(systemName: capture.skyBody == "moon" ? "moon.fill" : "sun.max.fill")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(showSkyOverlay ? Color.dvAmber : .secondary)
                        .frame(width: 38, height: 38)
                }
                .buttonStyle(.plain)
            }
            if capture.standInFilename != nil {
                Button {
                    showStandInOverlay.toggle()
                } label: {
                    Image(systemName: "person.fill")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(showStandInOverlay ? Color.dvAmber : .secondary)
                        .frame(width: 38, height: 38)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(.ultraThinMaterial)
        .clipShape(Capsule())
        .overlay(Capsule().stroke(Color.white.opacity(0.18), lineWidth: 1))
    }

    /// Row 1: Slate, then Shadow Map (or the no-GPS placeholder) beside it.
    /// `.fixedSize(vertical:)` sizes the row to its tallest card's NATURAL
    /// height (the slate — the map/empty tiles have no intrinsic height, they
    /// just accept whatever is proposed), then the row proposes that height to
    /// every child, so the map fills the slate's exact box. One layout pass,
    /// no measuring state — resizes smoothly inside the toggle animation.
    private func slateRow(width: CGFloat) -> some View {
        HStack(alignment: .top, spacing: columnSpacing) {
            slateCard
                .frame(width: width, alignment: .topLeading)
            if capture.latitude != nil, capture.longitude != nil {
                skyMapSection
                    .frame(width: width)
            } else {
                skyEmptyState
                    .frame(width: width)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    /// Row 2: Technical Information, then Sun Azimuth beside it (only when
    /// there's sky data to show — mirrors row 1's GPS guard). Same
    /// `.fixedSize` height-matching as row 1; `SectionCard` stretches its
    /// chrome to the proposed height, so the shorter card's background still
    /// matches the taller one.
    private func technicalRow(width: CGFloat) -> some View {
        HStack(alignment: .top, spacing: columnSpacing) {
            technicalCard
                .frame(width: width, alignment: .topLeading)
            if let sun = capture.sunData {
                skyDataSection(sun: sun)
                    .frame(width: width, alignment: .topLeading)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    /// Mirrors `ReviewView.slateCard` field-for-field (same shared components
    /// from SlateCardComponents.swift), so editing a capture's slate looks and
    /// behaves identically whether it's done on the camera or the companion.
    private var slateCard: some View {
        SlateCard {
            HStack(alignment: .top, spacing: 16) {
                SlateHeaderField(label: "PRODUCTION", value: productionTitle)
                SlateHeaderField(label: "DIRECTOR", value: project?.director ?? "")
                SlateHeaderField(label: "DP", value: project?.dp ?? "")
            }

            Divider().overlay(Color.white.opacity(0.15))

            // Scene/Shot are fixed DROPDOWNS here (not free-typed like the
            // camera's own slate): scene is 1-99 and shot is A-Z.
            HStack(alignment: .bottom, spacing: 12) {
                SlateDigitDropdownField(label: "SCENE", value: $scene, placeholder: "12",
                                        options: sceneOptions, dialogTitle: "Scene")
                SlateDigitDropdownField(label: "SHOT", value: $shot, placeholder: "A",
                                        options: shotOptions, dialogTitle: "Shot")
            }

            HStack(alignment: .top, spacing: 12) {
                SlatePillField(label: "INT / EXT", selection: $intExt,
                               options: [("—", ""), ("INT", "INT"), ("EXT", "EXT"), ("I/E", "INT/EXT")])
                SlatePillField(label: "TIME", selection: $dayNight,
                               options: [("—", ""), ("DAY", "DAY"), ("NIGHT", "NIGHT"), ("MAGIC", "MAGIC HOUR")])
            }

            // Options come straight from the synced project — the same
            // named locations the camera app's own slate offers.
            SlateDialogField(label: "LOCATION", value: $locationName, noneTitle: "None",
                             options: project?.locations ?? [], dialogTitle: "Location")

            SlateDialogField(label: "MOVEMENT", value: $movement, noneTitle: "None",
                             options: CameraMovement.pickerOptions, dialogTitle: "Movement")

            SlateNoteField(label: "DIRECTOR'S NOTES", text: $directorNote, placeholder: "Notes on this shot…")
        }
    }

    /// Mirrors the camera's own gallery detail — `cameraSection`/
    /// `framingSection`/`gradeSection` in ProjectDetailView.swift — so Camera &
    /// Lens, Framing, and the Color Pipeline chain read identically whether a
    /// capture is reviewed on the camera or here on the companion.
    private var technicalCard: some View {
        SectionCard(title: "Technical Information") {
            skyRow("Camera", capture.ovCameraName.isEmpty ? "—" : capture.ovCameraName)
            skyRow("Format", capture.ovFormatName.isEmpty ? "—" : capture.ovFormatName)
            skyRow("Aspect ratio", capture.ovAspectLabel.isEmpty ? "—" : capture.ovAspectLabel)
            skyRow("Lens", capture.lensName.isEmpty ? "\(Int(capture.focalLengthMM))mm" : capture.lensName)
            skyRow("Desqueeze", PDFReporter.formatSqueeze(capture.anamorphicSqueeze))

            Divider().overlay(Color.white.opacity(0.12)).padding(.vertical, 2)
            skySubHeader("Framing")
            if let hdg = capture.headingDeg {
                skyRow("Heading", String(format: "%.0f° %@", hdg, compassPoint(hdg)))
            }
            skyRow("Tilt", PDFReporter.formatTilt(capture.cameraPitch))
            skyRow("Roll", PDFReporter.formatRoll(capture.cameraRoll))

            Divider().overlay(Color.white.opacity(0.12)).padding(.vertical, 2)
            skySubHeader("Color Pipeline")
            // Prefer the chain the PHONE resolved and synced over: a user-
            // uploaded LUT's file only exists on the phone's local disk, so
            // re-deriving this on the companion can't resolve its name/input
            // space and silently shows "no grade". Empty only for older peers
            // that haven't been rebuilt with `colorChainNodes` yet.
            ColorChainRow(nodes: capture.colorChainNodes.isEmpty
                ? ColorRecipe.chainNodes(cameraName: capture.ovCameraName,
                                         cameraID: capture.gradeCameraID,
                                         lutID: capture.gradeLUTID)
                : capture.colorChainNodes)
        }
    }

    /// The capture's TRUE cinema aspect ratio (the same crop `CaptureRenderer.
    /// cinemaFramed` bakes into the rendered image), resolved from the synced
    /// `captureAspectRatioID` — the exact fallback `CaptureRenderer.thumbnail`
    /// uses for the same id. Deriving the box size from this (rather than
    /// letting `.fit` negotiate an implicit height from a guessed cap) is what
    /// guarantees the preview is always exactly full pane width: an arbitrary
    /// `maxHeight` cap (e.g. a fixed 520pt) binds before the width does for any
    /// realistic cinema aspect at iPad width, which is what silently kept the
    /// preview narrower than the pane even with the sidebar collapsed.
    private var resolvedAspectRatio: Double {
        capture.displayAspectRatio
    }

    private func previewImage(width: CGFloat) -> some View {
        CompanionCaptureThumbnail(capture: capture,
                                  assetTick: sync.receivedAssetTick,
                                  maxDimension: 2048,
                                  contentMode: .fill,
                                  showsSkyOverlay: showSkyOverlay,
                                  showsStandInOverlay: showStandInOverlay,
                                  preferPreviewJPEG: isReviewSession)
            .frame(width: width, height: width / resolvedAspectRatio)
            .clipped()
            .background(Color.white.opacity(0.04))
            .overlay(alignment: .topTrailing) {
                if hasOverlayPictograms {
                    overlayPictograms
                        .padding(14)
                }
            }
        .contentShape(Rectangle())
        .onTapGesture(perform: onPreviewTap)
    }

    /// The map is a baked PNG, so `.task(id:)` only re-renders when this key
    /// changes — NOT on every body re-evaluation. Keying it on just `capture.id`
    /// let a capture's FIRST-seen snapshot (e.g. the iPad's own stale local seed,
    /// or a broadcast that raced ahead of heading/location arriving) permanently
    /// bake in a missing cone/track: later snapshots for the SAME id with the
    /// corrected geometry never re-triggered a re-render. Keying on the actual
    /// geometry inputs instead means a corrected snapshot re-renders the map,
    /// while metadata-only edits (scene/shot/notes) don't re-fetch satellite tiles.
    /// Extra satellite margin rendered around the tile on every side, at least the
    /// per-column width delta of a sidebar toggle (~170pt on the biggest iPad) plus
    /// slack for the row-height change — so during a toggle the OLD render still
    /// covers the whole tile at native scale and the resize is a pure crop reveal
    /// (no rescaling, which is what read as the map shifting/zooming).
    private static let skyMapBleed: CGFloat = 220

    /// Absolute map scale for every companion render (~180 m across a typical
    /// ~515pt tile). Constant, so renders at DIFFERENT tile sizes show identical
    /// ground per point and align pixel-for-pixel across the crossfade — only the
    /// clock graphic re-scales to the new tile.
    private static let skyMapMetersPerPoint: CGFloat = 0.35

    /// The sky-map render task's identity: the geometry inputs (`skyMapTaskKey`)
    /// plus the tile's on-screen size, rounded to whole points so sub-point layout
    /// jitter doesn't re-fetch satellite tiles.
    private var skyMapRenderKey: String {
        "\(skyMapTaskKey)|\(Int(skyMapTileSize.width.rounded()))x\(Int(skyMapTileSize.height.rounded()))"
    }

    /// Swaps the displayed map to `img` by fading it in OVER the outgoing render,
    /// which is parked fully opaque in `skyMapUnderlay` for the duration — the
    /// tile never dips toward the dark backing mid-fade (the "flicker"). The
    /// underlay is released once the fade is over, unless a newer swap has
    /// already replaced it.
    private func crossfadeSkyMap(to img: UIImage) {
        let outgoing = skyMapImage
        skyMapUnderlay = outgoing
        withAnimation(.easeInOut(duration: 0.2)) { skyMapImage = img }
        renderedSkyMapGeometry = skyMapTaskKey
        skyMapLoaded = true
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 300_000_000)
            if let held = skyMapUnderlay, let outgoing, held === outgoing {
                skyMapUnderlay = nil
            }
        }
    }

    private var skyMapTaskKey: String {
        "\(capture.id)|\(capture.latitude ?? .nan)|\(capture.longitude ?? .nan)|" +
        "\(capture.headingDeg ?? .nan)|\(capture.capturedSunHeadingDeg ?? .nan)|" +
        "\(capture.capturedHFOVDeg ?? 0)|\(capture.skyBody)|\(capture.celestialDate.timeIntervalSince1970)"
    }

    private var skyEmptyState: some View {
        RoundedRectangle(cornerRadius: 8)
            .fill(Color.white.opacity(0.06))
            .frame(maxWidth: .infinity, minHeight: 300)
            .overlay {
                VStack(spacing: 10) {
                    Image(systemName: "location.slash")
                        .font(.system(size: 32))
                        .foregroundStyle(.secondary)
                    Text("No location on this frame")
                        .font(.headline)
                        .foregroundStyle(.white)
                    Text("The shadow map builds from GPS data captured on the iPhone.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 360)
                }
                .padding()
            }
    }

    /// Renders the SAME shadow map the iPhone's capture detail shows — built
    /// by the iPad itself from the plain lat/lon/heading/HFOV/sky-body fields
    /// already carried on `CompanionCaptureSnapshot`, no separate rendered-
    /// image asset synced. The satellite tiles need the IPAD's own internet
    /// connection (the peer-to-peer link doesn't proxy internet).
    /// No title or card chrome (unlike the other three sections). The tile has
    /// NO intrinsic height — the `Color` base accepts whatever the row proposes
    /// (the slate's height, see `slateRow`) — and it reports its settled size
    /// into `skyMapTileSize`, which the render `.task` uses to draw the map for
    /// exactly that size (graphic centered and fully visible, satellite filling
    /// the rest, plus `skyMapBleed` of extra satellite on every side). The image
    /// is displayed at NATIVE size, center-cropped by the tile — never rescaled —
    /// so while the tile resizes, the pixels stay put and the edges just reveal
    /// or hide bleed margin; the re-render for the settled size then crossfades
    /// in over the old one (see `crossfadeSkyMap`), changing only the graphic's
    /// radius since the satellite is pixel-aligned across renders.
    private var skyMapSection: some View {
        Color.white.opacity(0.06)
            .overlay {
                if let skyMapUnderlay {
                    // Outgoing render, opaque beneath the incoming fade — see
                    // `crossfadeSkyMap`.
                    Image(uiImage: skyMapUnderlay)
                }
                if let skyMapImage {
                    Image(uiImage: skyMapImage)
                        .id(ObjectIdentifier(skyMapImage))
                        .transition(.opacity)
                } else if skyMapLoaded {
                    VStack(spacing: 6) {
                        Image(systemName: "wifi.slash")
                            .foregroundStyle(.secondary)
                        Text("Map needs the iPad's own internet connection")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 24)
                    }
                } else {
                    ProgressView()
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .onGeometryChange(for: CGSize.self) { proxy in
                proxy.size
            } action: { newSize in
                skyMapTileSize = newSize
            }
    }

    /// Sun/moon position data + the altitude-over-time elevation graph — the
    /// same "Sky" data the iPhone's `sunSection` shows, built from the sky
    /// fields on `CompanionCaptureSnapshot`; the elevation chart is pure math
    /// so it always renders regardless of connectivity.
    private func skyDataSection(sun: SunData) -> some View {
        let moon = capture.moonData
        let moonUp = moon?.isAboveHorizon ?? false
        return SectionCard(title: "Sun Azimuth") {
            skyRow("Captured", capture.createdAt.formatted(date: .abbreviated, time: .shortened))
            if let sim = capture.sunFinderTimestamp {
                skyRow("Simulated", Date(timeIntervalSince1970: sim).formatted(date: .abbreviated, time: .shortened))
            }
            Divider().overlay(Color.white.opacity(0.12)).padding(.vertical, 2)
            skySubHeader("Sun")
            skyRow("Phase", sun.phase)
            skyRow("Altitude", String(format: "%.1f°", sun.altitude))
            skyRow("Azimuth", String(format: "%.0f° %@", sun.azimuth, compassPoint(sun.azimuth)))
            if let moon, moonUp {
                Divider().overlay(Color.white.opacity(0.12)).padding(.vertical, 2)
                skySubHeader("Moon")
                skyRow("Phase", moon.phaseLabel)
                skyRow("Illumination", String(format: "%.0f%%", moon.illumination * 100))
                skyRow("Altitude", String(format: "%.1f°", moon.altitude))
                skyRow("Azimuth", String(format: "%.0f° %@", moon.azimuth, compassPoint(moon.azimuth)))
            }
            if let lat = capture.latitude, let lon = capture.longitude {
                SunArcWidget(latitude: lat, longitude: lon, date: capture.celestialDate, moon: moon)
                    .frame(height: 140)
                    .padding(.top, 6)
            }
        }
    }

    private func skyRow(_ k: String, _ v: String) -> some View {
        HStack {
            Text(k).foregroundStyle(.secondary)
            Spacer()
            Text(v).foregroundStyle(.white)
        }
        .font(.subheadline)
    }

    private func skySubHeader(_ s: String) -> some View {
        Text(s.uppercased())
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.secondary)
            .kerning(0.5)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func compassPoint(_ deg: Double) -> String {
        let dirs = ["N","NNE","NE","ENE","E","ESE","SE","SSE",
                    "S","SSW","SW","WSW","W","WNW","NW","NNW"]
        return dirs[max(0, min(Int((deg / 22.5).rounded()) % 16, 15))]
    }

    private var productionTitle: String {
        guard let project else { return "" }
        return project.productionTitle.isEmpty ? project.name : project.productionTitle
    }

    private var sceneOptions: [String] {
        (1...99).map(String.init)
    }

    private var shotOptions: [String] {
        (UnicodeScalar("A").value...UnicodeScalar("Z").value)
            .compactMap { UnicodeScalar($0).map(String.init) }
    }

    private var metadataValues: [String] {
        [scene, shot, intExt, dayNight, directorNote, notes, locationName, movement]
    }

    private var currentPatch: CompanionCaptureMetadataPatch {
        CompanionCaptureMetadataPatch(
            captureID: capture.id,
            projectID: capture.projectID,
            scene: scene,
            shot: shot,
            intExt: intExt,
            dayNight: dayNight,
            directorNote: directorNote,
            notes: notes,
            locationName: locationName,
            movement: movement
        )
    }

    private func scheduleAutosync() {
        guard !suppressAutosync else { return }
        let patch = currentPatch
        guard patch.metadataFingerprint != lastSentFingerprint else { return }
        autosyncTask?.cancel()
        onSave(patch)
        lastSentFingerprint = patch.metadataFingerprint
        autosyncMessage = sync.connectedPeerNames.isEmpty ? "Saved locally, queued" : "Sent automatically"
    }

    private func resetState() {
        suppressAutosync = true
        autosyncTask?.cancel()
        scene = capture.scene
        shot = capture.shot
        intExt = capture.intExt
        dayNight = capture.dayNight
        directorNote = Capture.mergeNotes(capture.directorNote, capture.notes)
        notes = ""
        locationName = capture.locationName
        movement = capture.cameraMovement
        lastSentFingerprint = capture.metadataFingerprint
        autosyncMessage = "Auto sync ready"
        skyMapCache.removeAll()
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 100_000_000)
            suppressAutosync = false
        }
    }

    private func applyIncomingMetadata() {
        let incomingFingerprint = capture.metadataFingerprint
        guard incomingFingerprint != currentPatch.metadataFingerprint else {
            lastSentFingerprint = incomingFingerprint
            return
        }

        suppressAutosync = true
        autosyncTask?.cancel()
        scene = capture.scene
        shot = capture.shot
        intExt = capture.intExt
        dayNight = capture.dayNight
        directorNote = Capture.mergeNotes(capture.directorNote, capture.notes)
        notes = ""
        locationName = capture.locationName
        movement = capture.cameraMovement
        lastSentFingerprint = incomingFingerprint
        autosyncMessage = "Updated from camera"
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 100_000_000)
            suppressAutosync = false
        }
    }

}
