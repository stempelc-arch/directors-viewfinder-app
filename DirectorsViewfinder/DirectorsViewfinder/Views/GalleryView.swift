//
//  GalleryView.swift
//  DirectorsViewfinder
//
//  In-app Gallery for project-less captures. When the user picks "Gallery" as
//  the post-capture destination, stills are saved with no `project` association
//  and surface here. Thumbnails show the user-selected LUT non-destructively
//  (via CaptureThumb → GradeRenderer); the underlying file stays clean/Log.
//
//  From here a capture can be opened in detail, moved into a project, or
//  deleted.
//

import SwiftUI
import SwiftData

struct GalleryView: View {
    // Project-less captures only. SwiftData's #Predicate can't currently filter
    // on an optional to-one relationship being nil in a way that's portable
    // across OS versions, so we fetch all and filter in-memory — the set is
    // small (a session's worth of unfiled captures) and this keeps the query
    // robust. Sorted newest-first.
    @Query(sort: \Capture.createdAt, order: .reverse) private var allCaptures: [Capture]

    @AppStorage("galleryArrangeOrder") private var arrangeOrder = GalleryArrangeOrder.scene

    private var captures: [Capture] {
        arrangeOrder.sorted(
            GalleryView.unfiled(allCaptures),
            scene: { $0.scene }, shot: { $0.shot },
            createdAt: { $0.createdAt }, id: { $0.id }
        )
    }

    /// The unfiled (project == nil) subset, newest first. Exposed for testing.
    static func unfiled(_ captures: [Capture]) -> [Capture] {
        captures
            .filter { $0.project == nil }
            .sorted { $0.createdAt > $1.createdAt }
    }

    /// Groups scene-arranged captures for the sectioned layout. Captures missing
    /// either scene or shot metadata share an "Unsorted" section at the top.
    /// Complete captures are naturally ordered by scene, then shot.
    static func groupedByScene(_ captures: [Capture]) -> [(scene: String, captures: [Capture])] {
        let unfiled = GalleryArrangeOrder.scene.sorted(
            unfiled(captures),
            scene: { $0.scene }, shot: { $0.shot },
            createdAt: { $0.createdAt }, id: { $0.id }
        )
        var order: [String] = []
        var buckets: [String: [Capture]] = [:]
        for cap in unfiled {
            let scene = cap.scene.trimmingCharacters(in: .whitespacesAndNewlines)
            let shot = cap.shot.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = scene.isEmpty || shot.isEmpty ? "" : scene
            if buckets[key] == nil { buckets[key] = []; order.append(key) }
            buckets[key]?.append(cap)
        }
        return order.map {
            (scene: $0.isEmpty ? "Unsorted" : "Scene \($0)", captures: buckets[$0] ?? [])
        }
    }

    private var groups: [(scene: String, captures: [Capture])] {
        if arrangeOrder == .scene { return GalleryView.groupedByScene(allCaptures) }
        return [(scene: "", captures: captures)]
    }

    @Environment(\.modelContext) private var context
    @State private var selectedCapture: Capture?

    // Batch selection
    @State private var selecting = false
    @State private var selectedIDs: Set<UUID> = []
    @State private var showMoveSheet = false
    @State private var showDeleteConfirm = false
    @State private var shareItems: [Any] = []
    @State private var showShare = false
    @State private var preparingShare = false

    private var selectedCaptures: [Capture] { captures.filter { selectedIDs.contains($0.id) } }

    var body: some View {
        NavigationStack {
            Group {
                if captures.isEmpty {
                    DVEmptyState(
                        icon: "photo.on.rectangle.angled",
                        title: "Gallery is Empty",
                        subtitle: "Captures you save to the Gallery (instead of a project) appear here."
                    )
                    .frame(maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 22, pinnedViews: [.sectionHeaders]) {
                            ForEach(groups, id: \.scene) { group in
                                Section {
                                    LazyVStack(alignment: .leading, spacing: 22) {
                                        ForEach(group.captures) { cap in
                                            Button { tapCapture(cap) } label: {
                                                GalleryThumb(capture: cap,
                                                             selecting: selecting,
                                                             selected: selectedIDs.contains(cap.id))
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }
                                    .padding(.horizontal, 16)
                                } header: {
                                    if arrangeOrder == .scene {
                                        sceneHeader(group.scene, count: group.captures.count)
                                    }
                                }
                            }
                        }
                        .padding(.vertical, 12)
                        // Clear the floating custom tab bar so the last row isn't cut off.
                        .padding(.bottom, 80)
                    }
                }
            }
            .background(Color.dvBg.ignoresSafeArea())
            .navigationTitle(selecting ? selectionTitle : "Gallery")
            .navigationBarTitleDisplayMode(selecting ? .inline : .large)
            .toolbar {
                // Leading: Select-all / Deselect-all while selecting.
                ToolbarItem(placement: .topBarLeading) {
                    if selecting && !captures.isEmpty {
                        Button(allSelected ? "Deselect All" : "Select All") {
                            if allSelected { selectedIDs.removeAll() }
                            else { selectedIDs = Set(captures.map { $0.id }) }
                        }
                        .foregroundStyle(Color.dvAmber)
                    }
                }
                // Trailing: actions menu (in selection mode) + Done/Select.
                // Kept in the NAV BAR — the bottom action bar was being covered
                // by RootView's custom tab bar, so Share/Move/Delete were
                // untappable (couldn't purge the gallery).
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if captures.isEmpty {
                        EmptyView()
                    } else if selecting {
                        Menu {
                            Button { prepareShare() } label: { Label("Share", systemImage: "square.and.arrow.up") }
                            Button { showMoveSheet = true } label: { Label("Move to Project", systemImage: "folder.badge.plus") }
                            Button(role: .destructive) { showDeleteConfirm = true } label: { Label("Delete", systemImage: "trash") }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                        .disabled(selectedIDs.isEmpty)
                        Button("Done") { exitSelection() }.foregroundStyle(Color.dvAmber)
                    } else {
                        DVArrangeByMenu(selection: $arrangeOrder)
                        Button("Select") { selecting = true }.foregroundStyle(Color.dvAmber)
                    }
                }
            }
            .overlay(alignment: .center) {
                if preparingShare {
                    ProgressView("Preparing…").tint(Color.dvAmber)
                        .padding(20).background(.ultraThinMaterial)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                }
            }
            .sheet(item: $selectedCapture) { cap in
                CaptureDetailView(capture: cap)
            }
            .sheet(isPresented: $showMoveSheet) {
                ExistingProjectPickerSheet { project in moveSelected(to: project) }
            }
            .sheet(isPresented: $showShare) {
                ShareSheet(items: shareItems)
            }
            .confirmationDialog(deleteTitle, isPresented: $showDeleteConfirm, titleVisibility: .visible) {
                Button("Delete", role: .destructive) { deleteSelected() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This removes the selected captures and their files. This cannot be undone.")
            }
        }
        .preferredColorScheme(.dark)
    }

    // MARK: Selection UI

    // Plain strings (no inflection markup — that only parses inside a
    // LocalizedStringKey, and navigationTitle(_:) with a String showed the raw
    // "^[..](inflect: true)" text).
    private var selectionTitle: String {
        let n = selectedIDs.count
        return n == 0 ? "Select Items" : "\(n) selected"
    }
    private var deleteTitle: String {
        let n = selectedIDs.count
        return "Delete \(n) \(n == 1 ? "capture" : "captures")?"
    }

    private var allSelected: Bool {
        !captures.isEmpty && selectedIDs.count == captures.count
    }

    // MARK: Actions

    private func tapCapture(_ cap: Capture) {
        if selecting {
            if selectedIDs.contains(cap.id) { selectedIDs.remove(cap.id) }
            else { selectedIDs.insert(cap.id) }
        } else {
            selectedCapture = cap
        }
    }

    private func exitSelection() {
        selecting = false
        selectedIDs.removeAll()
    }

    private func deleteSelected() {
        for cap in selectedCaptures {
            CaptureRenderer.invalidateThumbnail(cap)
            CaptureStore.deleteCapture(cap)
            context.delete(cap)
        }
        try? context.save()
        exitSelection()
    }

    private func moveSelected(to project: Project) {
        for cap in selectedCaptures {
            cap.project = project
            if !project.captures.contains(where: { $0.id == cap.id }) {
                project.captures.append(cap)
            }
        }
        try? context.save()
        exitSelection()
    }

    /// Renders the selected captures (off the main thread — they're ProRAW) into
    /// share-ready images, then presents the share sheet.
    private func prepareShare() {
        let reqs = selectedCaptures.map { CaptureRenderer.thumbRequest(for: $0) }
        preparingShare = true
        Task.detached(priority: .userInitiated) {
            // Full-resolution composite for sharing (not the small thumbnail).
            // allowProxy: false — a shared image must be a real develop, never
            // the 640px grid proxy.
            let images: [UIImage] = reqs.compactMap { req in
                CaptureRenderer.thumbnail(for: req, graded: true, maxDimension: 2048,
                                          allowProxy: false)
            }
            await MainActor.run {
                preparingShare = false
                guard !images.isEmpty else { return }
                shareItems = images
                showShare = true
            }
        }
    }

    private func sceneHeader(_ title: String, count: Int) -> some View {
        HStack(spacing: 8) {
            Text(title.uppercased())
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white)
                .kerning(1.0)
            Text("\(count)")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color.dvAmber)
                .padding(.horizontal, 7).padding(.vertical, 2)
                .background(Color.dvAmber.opacity(0.15))
                .clipShape(Capsule())
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color.dvBg.opacity(0.96))
    }
}

// MARK: - Gallery thumbnail

/// A full-width gallery row: the fully-composited capture rendered at its own
/// cinema-framed aspect ratio, stretched across the screen, with the lens and
/// Scene / Shot captioned beneath it.
struct GalleryThumb: View {
    let capture: Capture
    var selecting: Bool = false
    var selected: Bool = false
    var showsCompactSceneShot: Bool = false
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var image: UIImage?
    @State private var sunOverlay: UIImage?
    @State private var standInOverlay: UIImage?
    @State private var loaded = false
    @AppStorage("galleryDetail.showSkyOverlay") private var showSkyOverlay = true
    @AppStorage("galleryDetail.showStandInOverlay") private var showStandInOverlay = true

    /// The capture's framed cinema aspect (width / height) — the thumbnail is
    /// already cropped to this by CaptureRenderer, so matching it here makes the
    /// row the same shape as the original shot.
    private var captureAspect: CGFloat {
        CGFloat(CaptureRenderer.aspectRatio(for: capture).ratio)
    }

    /// Lens with focal length, e.g. "Zeiss Super Speed Mk 3 35mm". Falls back to
    /// the bare focal length when no lens name was recorded.
    private var lensLabel: String {
        let lens = capture.lensName.trimmingCharacters(in: .whitespaces)
        let focal = "\(Int(capture.focalLengthMM))mm"
        if lens.isEmpty { return focal }
        return lens.localizedCaseInsensitiveContains(focal) ? lens : "\(lens) \(focal)"
    }

    /// The applied look's clean display name (e.g. "Eterna", "Kodak 2383 — Daylight"),
    /// or nil when the capture is ungraded.
    private var lutLabel: String? {
        guard let id = capture.gradeLUTID, !id.isEmpty, id != LUTLibrary.none.id else { return nil }
        return LutCatalog.displayLabel(forID: id)
    }

    private var sceneShotLabel: String? {
        let scene = capture.scene.trimmingCharacters(in: .whitespacesAndNewlines)
        let shot = capture.shot.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !scene.isEmpty || !shot.isEmpty else { return nil }
        return "\(scene)\(shot)"
    }

    private var shouldShowCompactSceneShot: Bool {
        showsCompactSceneShot && horizontalSizeClass == .compact && sceneShotLabel != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            thumbnail
            // Lens make/model + focal length leads; the applied LUT trails, muted.
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(lensLabel)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color.dvAmber)
                    .lineLimit(1)
                    .layoutPriority(1)
                if let lut = lutLabel {
                    Text(lut)
                        .font(.system(size: 13))
                        .foregroundStyle(Color.dvMuted)
                        .lineLimit(1)
                }
                if shouldShowCompactSceneShot, let sceneShotLabel {
                    Spacer(minLength: 8)
                    Text(sceneShotLabel)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .fixedSize()
                        .layoutPriority(2)
                }
            }
            .padding(.horizontal, 2)
        }
    }

    private var thumbnail: some View {
        Rectangle()
            .fill(Color.dvSurface)
            .aspectRatio(captureAspect, contentMode: .fit)
            .frame(maxWidth: .infinity)
            .overlay {
                if let img = image {
                    // Image + the sun-finder disc captured at shutter, both cropped to
                    // the same cinema aspect so the disc lands exactly where it was framed.
                    ZStack {
                        Image(uiImage: img).resizable().scaledToFill()
                        if showSkyOverlay, let sun = sunOverlay {
                            Image(uiImage: sun).resizable().scaledToFill()
                        }
                        if showStandInOverlay, let standIn = standInOverlay {
                            Image(uiImage: standIn).resizable().scaledToFill()
                        }
                    }
                } else if capture.kind == "video" {
                    Image(systemName: "video").foregroundStyle(Color.dvMuted)
                } else if loaded {
                    // Loaded but no image → file missing or won't develop.
                    VStack(spacing: 4) {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.system(size: 18))
                            .foregroundStyle(.orange)
                        Text("Unavailable")
                            .font(.system(size: 9, weight: .medium))
                            .foregroundStyle(Color.dvMuted)
                    }
                } else {
                    ProgressView().tint(Color.dvMuted)
                }
            }
            // Exact rectangular frame — no rounded corners (the cinema frame is precise).
            .clipShape(Rectangle())
            .overlay(alignment: .topTrailing) {
                if capture.kind == "video" {
                    Image(systemName: "video.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.7), radius: 2)
                        .padding(8)
                }
            }
            .overlay {
                if selecting {
                    ZStack(alignment: .topLeading) {
                        Color.black.opacity(selected ? 0.0 : 0.25)
                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 22, weight: .semibold))
                            .foregroundStyle(selected ? Color.dvAmber : .white.opacity(0.9))
                            .shadow(color: .black.opacity(0.6), radius: 2)
                            .padding(8)
                    }
                    .clipShape(Rectangle())
                }
            }
            .overlay(
                Rectangle()
                    .stroke(Color.dvAmber, lineWidth: selected ? 2 : 0)
            )
            .task(id: capture.id) { await loadThumb() }
    }

    /// Develops the thumbnail OFF the main thread so opening the gallery and
    /// scrolling stay smooth (a full ProRAW develop on the main thread was what
    /// froze the UI). Reads the model on the main actor into a plain request,
    /// then hands that to a background task.
    private func loadThumb() async {
        if image != nil { return }
        let req = CaptureRenderer.thumbRequest(for: capture)
        let sunName = capture.sunOverlayFilename
        let standInName = capture.standInFilename
        let aspect = CaptureRenderer.aspectRatio(for: capture)
        // Snapshot the framing on-main so the overlay can be re-rendered off-main.
        let skySnap = SunOverlayRenderer.Snapshot(capture)
        // Serialized through the actor so 35 ProRAW develops don't run at once
        // and stall (which left every cell spinning forever). Rows are now
        // full-width, so request a larger proxy to keep them crisp.
        let img = await CaptureRenderer.ThumbnailLoader.shared.load(req, maxDimension: 1080)
        // Sun/moon overlay: re-render the framed body with the CURRENT art at the
        // baked PNG's full-frame size, then crop to the cinema aspect so it lands
        // where it was framed (matches the report). Falls back to the baked PNG for
        // captures without framing data. Off-main so scrolling stays smooth.
        let sun: UIImage? = await Task.detached(priority: .userInitiated) {
            guard let sunName, let raw = CaptureStore.overlayImage(named: sunName) else { return nil }
            let overlay = skySnap.flatMap { SunOverlayRenderer.render(snapshot: $0, size: raw.size) } ?? raw
            return CaptureRenderer.cinemaFramed(overlay, fovRatio: req.fovRatio,
                                                aspect: aspect, opaque: false)
        }.value
        let standIn: UIImage? = await Task.detached(priority: .userInitiated) {
            guard let raw = CaptureStore.overlayImage(named: standInName) else { return nil }
            return CaptureRenderer.cinemaFramed(raw, fovRatio: req.fovRatio,
                                                aspect: aspect, opaque: false)
        }.value
        image = img
        sunOverlay = sun
        standInOverlay = standIn
        loaded = true
    }
}
