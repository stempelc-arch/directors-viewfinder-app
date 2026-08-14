//
//  ProjectDetailView.swift
//  DirectorsViewfinder
//

import SwiftUI
import SwiftData

struct ProjectDetailView: View {
    @Bindable var project: Project
    @EnvironmentObject private var units: UnitsManager
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var showViewfinder = false
    @State private var pendingViewfinderLaunchID: UUID?
    /// Widget deep links (REC / captures) that target this project land here.
    @ObservedObject private var deepLinkRouter = SlateDeepLinkRouter.shared
    @State private var selectedCapture: Capture?
    @State private var showSettings = false
    @State private var showDeleteConfirm = false      // delete the whole project
    @State private var showGenerateReport = false

    // Multi-select for deleting individual captures.
    @State private var selecting = false
    @State private var selectedIDs: Set<UUID> = []
    @State private var showCaptureDeleteConfirm = false
    @AppStorage("galleryArrangeOrder") private var arrangeOrder = GalleryArrangeOrder.scene

    private var stills: [Capture] {
        arrangeOrder.sorted(
            project.captures,
            scene: { $0.scene }, shot: { $0.shot },
            createdAt: { $0.createdAt }, id: { $0.id }
        )
    }
    private var selectedCaptures: [Capture] { stills.filter { selectedIDs.contains($0.id) } }
    private var allSelected: Bool { !stills.isEmpty && selectedIDs.count == stills.count }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if !project.locationNote.isEmpty {
                    Label(project.locationNote, systemImage: "mappin.and.ellipse")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                if !project.directorNotes.isEmpty {
                    Text(project.directorNotes).font(.body)
                }

                Text("Captures").font(.headline)
                if project.captures.isEmpty {
                    Text("No captures yet. Tap the viewfinder to start.")
                        .foregroundStyle(.secondary).font(.subheadline)
                } else {
                    LazyVStack(alignment: .leading, spacing: 22) {
                        ForEach(stills) { cap in
                            Button { tapCapture(cap) } label: {
                                GalleryThumb(capture: cap,
                                             selecting: selecting,
                                             selected: selectedIDs.contains(cap.id),
                                             showsCompactSceneShot: true)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding()
            // Clear the floating custom tab bar so the last capture isn't cut off.
            .padding(.bottom, 80)
        }
        .navigationTitle(selecting ? selectionTitle : project.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if selecting {
                ToolbarItem(placement: .topBarLeading) {
                    Button(allSelected ? "Deselect All" : "Select All") {
                        if allSelected { selectedIDs.removeAll() }
                        else { selectedIDs = Set(stills.map { $0.id }) }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .destructive) { showCaptureDeleteConfirm = true } label: {
                        Image(systemName: "trash")
                    }
                    .disabled(selectedIDs.isEmpty)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { exitSelection() }
                }
            } else {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { presentViewfinder() } label: {
                        Label("Viewfinder", systemImage: "camera.viewfinder")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button { showGenerateReport = true } label: {
                            Label("Generate Report", systemImage: "doc.richtext")
                        }
                        .disabled(stills.isEmpty)
                        DVArrangeByMenu(selection: $arrangeOrder, showsTitle: true)
                            .disabled(stills.isEmpty)
                        Button { selecting = true } label: {
                            Label("Select Captures", systemImage: "checkmark.circle")
                        }
                        .disabled(project.captures.isEmpty)
                        Button { showSettings = true } label: {
                            Label("Project Settings", systemImage: "gearshape")
                        }
                        Divider()
                        Button(role: .destructive) { showDeleteConfirm = true } label: {
                            Label("Delete Project", systemImage: "trash")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                }
            }
        }
        .confirmationDialog(captureDeleteTitle, isPresented: $showCaptureDeleteConfirm,
                            titleVisibility: .visible) {
            Button("Delete", role: .destructive) { deleteSelectedCaptures() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes the selected captures and their files. This cannot be undone.")
        }
        .confirmationDialog("Delete \"\(project.name)\"?",
                            isPresented: $showDeleteConfirm,
                            titleVisibility: .visible) {
            Button("Delete Project", role: .destructive) {
                ProjectDeleter.delete([project], context: context)
                SlateWidgetBridge.refresh(using: context)  // clears the widget's deleted project
                dismiss()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This will permanently delete all \(project.captures.count) capture\(project.captures.count == 1 ? "" : "s") in this project. This cannot be undone.")
        }
        .fullScreenCover(isPresented: $showViewfinder, onDismiss: {
            // Capture count likely changed during the session — refresh the widget.
            SlateWidgetBridge.projectOpened(project)
        }) {
            QuickViewfinderView(project: project)
                .environmentObject(UnitsManager.shared)
                .ignoresSafeArea()
        }
        .onAppear {
            // This is now the slate widget's "last opened" project.
            SlateWidgetBridge.projectOpened(project)
            CompanionSyncHub.shared.focus(project: project)
            handleDeepLinkArrival()
        }
        // A widget tap can land while this page is already on screen (even under
        // the viewfinder cover) — onAppear won't re-fire, so watch the router too.
        .onChange(of: deepLinkRouter.pendingProjectID) { handleDeepLinkArrival() }
        .sheet(item: $selectedCapture) { cap in
            CaptureDetailView(capture: cap)
        }
        .sheet(isPresented: $showSettings, onDismiss: {
            // Settings edits (title/director/DP/…) change fields the companion
            // mirrors; locations already broadcast inline, this catches the rest.
            CompanionSyncHub.shared.broadcast(project: project)
        }) {
            ProjectSettingsSheet(project: project)
        }
        .sheet(isPresented: $showGenerateReport) {
            GenerateReportView(project: project)
        }
    }

    // MARK: - Widget deep links

    /// Acts on a pending widget deep link once this page is showing its project.
    private func handleDeepLinkArrival() {
        guard let arrival = deepLinkRouter.consumeArrival(at: project.id) else { return }
        switch arrival {
        case .viewfinder:
            // UIKit drops a full-screen-cover presentation started while the nav
            // push is still animating — let the transition settle first.
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(450))
                presentViewfinder()
            }
        case .gallery:
            // Reveal the captures grid — dismiss the viewfinder if it's covering it.
            pendingViewfinderLaunchID = nil
            showViewfinder = false
        }
    }

    /// Lock and settle the window before presenting the cover. Requesting the
    /// lock from QuickViewfinderView.onAppear is too late: the cover has already
    /// rendered its first portrait frame by then.
    private func presentViewfinder() {
        guard !showViewfinder, pendingViewfinderLaunchID == nil else { return }

        let launchID = UUID()
        pendingViewfinderLaunchID = launchID
        OrientationManager.shared.setLandscapeOnly(true)

        Task { @MainActor in
            await OrientationManager.shared.waitUntilLandscape()
            guard pendingViewfinderLaunchID == launchID else { return }
            pendingViewfinderLaunchID = nil
            showViewfinder = true
        }
    }

    // MARK: - Selection

    private var selectionTitle: String {
        let n = selectedIDs.count
        return n == 0 ? "Select Captures" : "\(n) selected"
    }
    private var captureDeleteTitle: String {
        let n = selectedIDs.count
        return "Delete \(n) \(n == 1 ? "capture" : "captures")?"
    }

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

    /// Deletes the selected captures: clears thumbnails, removes the on-disk layer
    /// files, detaches from the project, and deletes the SwiftData rows.
    private func deleteSelectedCaptures() {
        for cap in selectedCaptures {
            CaptureRenderer.invalidateThumbnail(cap)
            CaptureStore.deleteCapture(cap)
            project.captures.removeAll { $0.id == cap.id }
            context.delete(cap)
        }
        try? context.save()
        SlateWidgetBridge.projectOpened(project)  // widget capture count changed
        exitSelection()
    }
}

// MARK: - Project settings sheet

struct ProjectSettingsSheet: View {
    @Bindable var project: Project
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Query(sort: \CameraBody.manufacturer) private var allBodies: [CameraBody]
    @Query private var lensSets: [LensSet]
    @Query private var allLenses: [Lens]
    @State private var newLocationName = ""
    /// Drives the Lenses push so the picker's "Done" pops back to the settings form.
    @State private var showLensPicker = false

    /// Bridge the project's per-lens selection to a Set<UUID> for LensSelectionView,
    /// writing changes straight back to project.selectedLenses + lensSets links.
    private var lensSelectionBinding: Binding<Set<UUID>> {
        Binding(
            get: { Set(project.selectedLenses.map { $0.id }) },
            set: { ids in
                // Resolve against every Lens row — sets AND loose library lenses
                // picked from the catalog — so library picks aren't dropped.
                project.selectedLenses = allLenses.filter { ids.contains($0.id) }
                // Keep the set links in sync (any set that contributed a lens).
                project.lensSets = lensSets.filter { set in
                    set.lenses.contains { ids.contains($0.id) }
                }
                try? context.save()
                // Snap camera format/aspect into the valid set for the new lens.
                reconcileProjectAnamorphic()
            }
        )
    }

    private var cameraSummary: String {
        project.resolvedCinemaCamera(bodies: allBodies)?.displayName ?? "Choose camera"
    }
    private var lensSummary: String {
        let n = project.selectedLenses.count
        return n == 0 ? "Choose lenses" : "\(n) lens\(n == 1 ? "" : "es") selected"
    }
    private var lookSummary: String { DefaultLookPicker.summary(forID: project.defaultLUTID) }

    // MARK: Anamorphic constraints (hard lock)

    private var projectSqueeze: Double {
        AnamorphicEngine.projectSqueeze(lenses: project.selectedLenses)
    }

    private var anamorphicConflict: Bool {
        guard projectSqueeze > 1.0,
              let cam = project.resolvedCinemaCamera(bodies: allBodies) else { return false }
        return !AnamorphicEngine.cameraSupports(cam, squeeze: projectSqueeze)
    }

    private var allowedAspects: [AspectRatio] {
        guard projectSqueeze > 1.0,
              let cam = project.resolvedCinemaCamera(bodies: allBodies),
              let fmt = AnamorphicEngine.bestFormat(
                camera: cam, squeeze: projectSqueeze,
                keeping: cam.formats.first(where: { $0.id == project.recordingFormatID }))
        else { return AspectRatio.all }
        let desq = AnamorphicEngine.desqueezedRatio(format: fmt, squeeze: projectSqueeze)
        return AnamorphicEngine.validAspectRatios(forDesqueeze: desq)
    }

    @ViewBuilder private func aspectRow(_ ratio: AspectRatio) -> some View {
        Button {
            project.aspectRatioID = ratio.id
        } label: {
            HStack {
                Text(ratio.name).foregroundStyle(.primary)
                Spacer()
                if project.aspectRatioID == ratio.id {
                    Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                }
            }
        }
    }

    /// On a lens/camera change, auto-pick the best anamorphic format AND the native
    /// scope desqueeze (matches the New Project flow). The aspect list shown is
    /// already limited to valid ratios, so the user can still drop to a tighter frame.
    private func reconcileProjectAnamorphic() {
        guard projectSqueeze > 1.0,
              let cam = project.resolvedCinemaCamera(bodies: allBodies),
              let best = AnamorphicEngine.bestFormat(camera: cam, squeeze: projectSqueeze,
                                                     keeping: cam.formats.first(where: { $0.id == project.recordingFormatID }))
        else { return }
        project.recordingFormatID = best.id
        let desq = AnamorphicEngine.desqueezedRatio(format: best, squeeze: projectSqueeze)
        // `validAspectRatios` is widest-first, so `.first` is the native desqueeze.
        project.aspectRatioID = AnamorphicEngine.validAspectRatios(forDesqueeze: desq).first?.id ?? project.aspectRatioID
        try? context.save()
    }

    private func addLocation() {
        let name = newLocationName.trimmingCharacters(in: .whitespaces)
        newLocationName = ""
        guard !name.isEmpty else { return }
        // Case-insensitive dedupe so re-adding an existing name is a no-op.
        guard !project.locations.contains(where: {
            $0.name.caseInsensitiveCompare(name) == .orderedSame
        }) else { return }
        let loc = ProjectLocation(name: name)
        project.locations.append(loc)
        context.insert(loc)
        try? context.save()
        CompanionSyncHub.shared.broadcast(project: project)
    }

    /// Re-grades every still in the project to the new default look.
    ///
    /// • Two-layer captures store a BAKED graded layer that the renderer returns
    ///   untouched, so their look only changes by RE-BAKING that file from the clean
    ///   layer (done off-main so a big project doesn't freeze the UI).
    /// • RAW / legacy captures re-apply the grade on the fly, so they just need the id.
    private func applyLookToAllCaptures(_ lutID: String) {
        let stills = project.captures.filter { $0.kind != "video" }
        // Id + thumbnail refresh now — RAW/legacy reflect it on the next render.
        for cap in stills {
            cap.gradeLUTID = lutID
            CaptureRenderer.invalidateThumbnail(cap)
        }
        try? context.save()

        // Two-layer captures (clean + baked graded) need the graded file re-rendered.
        let jobs: [(id: UUID, clean: String, oldGraded: String?)] = stills.compactMap {
            guard let clean = $0.logFilename, $0.gradedFilename != nil else { return nil }
            return ($0.id, clean, $0.gradedFilename)
        }
        guard !jobs.isEmpty else { return }
        Task {
            for job in jobs {
                let newName: String? = await Task.detached(priority: .userInitiated) {
                    guard let clean = CaptureStore.image(named: job.clean) else { return nil }
                    let graded = GradeRenderer.applyDisplayLook(gradeLUTID: lutID, to: clean)
                    return CaptureStore.saveImage(graded, prefix: "graded")
                }.value
                guard let newName,
                      let cap = project.captures.first(where: { $0.id == job.id }) else { continue }
                if let old = job.oldGraded, old != newName { CaptureStore.deleteFile(named: old) }
                if cap.originalFilename == job.oldGraded { cap.originalFilename = newName }
                cap.gradedFilename = newName
                CaptureRenderer.invalidateThumbnail(cap)
            }
            try? context.save()
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                // MARK: Director's Notes (project-level; per-shot notes live on captures)
                Section {
                    TextField("Notes…", text: $project.directorNotes, axis: .vertical)
                        .lineLimit(3...8)
                } header: {
                    Text("Director's Notes")
                } footer: {
                    Text("Project-wide notes. Per-shot notes are on each capture's review page.")
                        .font(.caption)
                }

                // MARK: Locations
                Section {
                    ForEach(project.locations.sorted { $0.createdAt < $1.createdAt }) { loc in
                        HStack {
                            Button {
                                project.locations.removeAll { $0.id == loc.id }
                                context.delete(loc)
                                try? context.save()
                                CompanionSyncHub.shared.broadcast(project: project)
                            } label: {
                                Image(systemName: "minus.circle.fill")
                                    .foregroundStyle(.red)
                            }
                            .buttonStyle(.plain)
                            TextField("Location name", text: Binding(
                                get: { loc.name },
                                set: { loc.name = $0 }
                            ))
                            .textInputAutocapitalization(.words)
                            .foregroundStyle(.primary)
                        }
                    }
                    .onDelete { offsets in
                        let sorted = project.locations.sorted { $0.createdAt < $1.createdAt }
                        for i in offsets {
                            let loc = sorted[i]
                            project.locations.removeAll { $0.id == loc.id }
                            context.delete(loc)
                        }
                        try? context.save()
                        CompanionSyncHub.shared.broadcast(project: project)
                    }
                    HStack {
                        TextField("Add location…", text: $newLocationName)
                            .textInputAutocapitalization(.words)
                            .submitLabel(.done)
                            .onSubmit { addLocation() }
                        Button {
                            addLocation()
                        } label: {
                            Image(systemName: "plus.circle.fill").foregroundStyle(Color.accentColor)
                        }
                        .disabled(newLocationName.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                } header: {
                    Text("Locations")
                } footer: {
                    Text("Named shooting locations. Assign one per shot in the slate or capture review; the report shows the name instead of GPS coordinates.")
                        .font(.caption)
                }

                // MARK: Camera (searchable picker, same source as the viewfinder)
                let resolvedCamera = project.resolvedCinemaCamera(bodies: allBodies)
                Section {
                    NavigationLink {
                        CinemaCameraPicker(selectedID: $project.cinemaCameraID,
                                           recordingFormatID: $project.recordingFormatID,
                                           lensSqueeze: projectSqueeze)
                    } label: {
                        LabeledContent("Camera", value: cameraSummary)
                    }
                    if let cam = resolvedCamera, cam.formats.count > 1 {
                        NavigationLink {
                            RecordingFormatPicker(camera: cam, selectedID: $project.recordingFormatID,
                                                  lensSqueeze: projectSqueeze)
                        } label: {
                            let fmtName = cam.formats.first(where: { $0.id == project.recordingFormatID })?.name
                                ?? "Default (\(cam.formats[0].name))"
                            LabeledContent("Format", value: fmtName)
                        }
                    }
                } header: {
                    Text("Camera")
                } footer: {
                    if anamorphicConflict {
                        Label(String(format: "This camera has no %.2g× anamorphic mode for the selected lens. Pick a camera that supports it.", projectSqueeze),
                              systemImage: "exclamationmark.triangle.fill")
                            .font(.caption).foregroundStyle(.orange)
                    } else {
                        Text("Drives FOV simulation and depth-of-field. Matches the viewfinder's camera list.")
                            .font(.caption)
                    }
                }

                // MARK: Lenses (sets → individual lens selection)
                Section {
                    Button { showLensPicker = true } label: {
                        HStack {
                            LabeledContent("Lenses", value: lensSummary)
                            Image(systemName: "chevron.forward")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .navigationDestination(isPresented: $showLensPicker) {
                        LensSelectionView(lensSets: lensSets, selectedLensIDs: lensSelectionBinding,
                                          onDone: { showLensPicker = false })
                    }
                } header: {
                    Text("Lenses")
                } footer: {
                    Text("Pick individual lenses from your sets — a project can use a subset of a set.")
                        .font(.caption)
                }

                // MARK: Default Look
                Section {
                    NavigationLink {
                        DefaultLookPicker(selectedID: $project.defaultLUTID)
                    } label: {
                        LabeledContent("Default Look", value: lookSummary)
                    }
                } header: {
                    Text("Look")
                } footer: {
                    Text("Sets the viewfinder's opening grade AND re-grades every capture in this project.")
                        .font(.caption)
                }
                .onChange(of: project.defaultLUTID) { _, newID in
                    applyLookToAllCaptures(newID)
                }

                // MARK: Default Aspect Ratio
                Section {
                    if projectSqueeze > 1.0 {
                        // Hard lock: only desqueeze-compatible ratios.
                        ForEach(allowedAspects) { ratio in
                            aspectRow(ratio)
                        }
                    } else {
                        let grouped = Dictionary(grouping: AspectRatio.all, by: \.category)
                            .sorted { $0.key < $1.key }
                        ForEach(grouped, id: \.key) { category, ratios in
                            Section(category) {
                                ForEach(ratios) { ratio in aspectRow(ratio) }
                            }
                        }
                    }
                } header: {
                    Text("Default Aspect Ratio")
                } footer: {
                    let name = AnamorphicEngine.resolveAspect(id: project.aspectRatioID)?.name ?? "1.85:1"
                    Text("Viewfinder opens at \(name). Changes are saved per-project.")
                        .font(.caption)
                }

                // MARK: Production
                Section("Production") {
                    LabeledTextField("Title", text: $project.productionTitle)
                    LabeledTextField("Company", text: $project.productionCompany)
                }

                Section {
                    ProductionLogoPicker(logoData: $project.productionLogoData)
                } header: {
                    Text("Production Logo")
                } footer: {
                    Text("Featured large on the report cover and in the footer of every page. Can optionally be watermarked across the report stills.")
                        .font(.caption)
                }

                // MARK: Crew
                Section("Crew") {
                    LabeledTextField("Director", text: $project.director)
                    LabeledTextField("DP / Cinematographer", text: $project.dp)
                    LabeledTextField("1st AC / Focus Puller", text: $project.firstAC)
                    LabeledTextField("Production Designer", text: $project.productionDesigner)
                    LabeledTextField("Art Director", text: $project.artDirector)
                    LabeledTextField("Gaffer", text: $project.gaffer)
                    LabeledTextField("Key Grip", text: $project.keyGrip)
                    LabeledTextField("Script Supervisor", text: $project.scriptSupervisor)
                }

                // MARK: Scopes
                Section {
                    Picker("Color space", selection: Binding(
                        get: { project.scopeColorSpace },
                        set: { project.scopeColorSpace = $0 }
                    )) {
                        ForEach(ScopeColorSpace.allCases) { cs in
                            Text(cs.displayName).tag(cs)
                        }
                    }
                    .pickerStyle(.segmented)
                } header: {
                    Text("Scope Color Space")
                } footer: {
                    Text("Sets the reference gamut for vectorscope color target boxes.")
                        .font(.caption)
                }
            }
            .navigationTitle("Project Settings")
            .navigationBarTitleDisplayMode(.inline)
            .onChange(of: project.cinemaCameraID) { _, _ in reconcileProjectAnamorphic() }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        // Flush a name typed but not committed with + / return so it
                        // isn't silently dropped on close.
                        addLocation()
                        dismiss()
                    }
                }
            }
        }
    }
}

/// A compact labeled text field row for use in a Form.
private struct LabeledTextField: View {
    let label: String
    @Binding var text: String
    init(_ label: String, text: Binding<String>) {
        self.label = label
        self._text = text
    }
    var body: some View {
        HStack {
            Text(label).foregroundStyle(.secondary)
            Spacer()
            TextField(label, text: $text)
                .textInputAutocapitalization(.words)
                .multilineTextAlignment(.trailing)
        }
    }
}

/// Full capture view with metadata and an Export to Photos action.
struct CaptureDetailView: View {
    let capture: Capture
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @EnvironmentObject private var units: UnitsManager
    @Query(sort: \Project.createdAt, order: .reverse) private var projects: [Project]

    @State private var isExporting = false
    @State private var exportMessage: String?
    @State private var showSettingsHint = false
    /// Focus + dirty tracking for the editable Director's Notes field.
    @FocusState private var notesFocused: Bool
    @State private var notesDirty = false

    private var displayName: String {
        capture.processedFilename ?? capture.originalFilename
    }

    /// Fully-composited capture (developed RAW → grade → bars → metadata), cached so
    /// it renders once on appear rather than on every body update.
    @State private var displayedImage: UIImage?
    /// The framed sun/moon disc, re-rendered with current art + cropped to the
    /// cinema aspect so it overlays the photo where it was framed. nil if the
    /// finder wasn't used at capture.
    @State private var sunOverlay: UIImage?
    /// The framed captured stand-in PNG. nil if no stand-in was active, or when
    /// the AR snapshot path baked it directly into the master.
    @State private var standInOverlay: UIImage?
    /// Whether the sun/moon overlay is shown on the detail photo (persisted).
    @AppStorage("galleryDetail.showSkyOverlay") private var showSkyOverlay = true
    /// Whether the captured stand-in layer is shown on gallery/detail photos.
    @AppStorage("galleryDetail.showStandInOverlay") private var showStandInOverlay = true
    /// Whether the exact frame guides captured in the viewfinder are shown.
    @AppStorage("galleryDetail.showFrameGuides") private var showFrameGuides = true
    /// Satellite sun/moon map (shadow arrows + FOV cone + capture-time arrow). nil
    /// while loading or when the capture has no GPS.
    @State private var skyMapImage: UIImage?

    /// Develops + composites the detail image OFF the main thread — a full-res
    /// composite (or a complete RAW develop) on main blocked the push animation.
    /// Model fields are snapshotted on-main into plain values, the pixel work
    /// runs detached (serialized through the shared ThumbnailLoader, full
    /// develop — never the 640 grid proxy), and the metadata burn (when enabled
    /// at capture) is re-applied so the result matches `render(_:layers: .all)`.
    private func renderDisplayedImage() async {
        let req = CaptureRenderer.thumbRequest(for: capture)
        let aspect = CaptureRenderer.aspectRatio(for: capture)
        let burnInfo = capture.metadataOverlayEnabled
            ? CaptureRenderer.metadataInfo(for: capture) : nil
        let sunName = capture.sunOverlayFilename
        let standInName = capture.standInFilename
        let skySnap = SunOverlayRenderer.Snapshot(capture)

        let base = await CaptureRenderer.ThumbnailLoader.shared
            .load(req, maxDimension: 2048, allowProxy: false)
        let rendered: (image: UIImage?, sun: UIImage?, standIn: UIImage?) = await Task
            .detached(priority: .userInitiated) {
                var image = base
                if let burnInfo, let unburned = image {
                    image = MetadataRenderer.burn(onto: unburned, info: burnInfo,
                                                  aspectRatio: aspect)
                }
                let sun: UIImage?
                if let raw = CaptureStore.overlayImage(named: sunName) {
                    let full = skySnap.flatMap {
                        SunOverlayRenderer.render(snapshot: $0, size: raw.size)
                    } ?? raw
                    sun = CaptureRenderer.cinemaFramed(full, fovRatio: req.fovRatio,
                                                       aspect: aspect, opaque: false)
                } else {
                    sun = nil
                }
                let standIn = CaptureStore.overlayImage(named: standInName).map {
                    CaptureRenderer.cinemaFramed($0, fovRatio: req.fovRatio,
                                                 aspect: aspect, opaque: false)
                }
                return (image, sun, standIn)
            }.value
        displayedImage = rendered.image
        sunOverlay = rendered.sun
        standInOverlay = rendered.standIn
    }

    /// Renders the satellite sun/moon map off the main thread. Sized to a 3:2 strip;
    /// MKMapSnapshotter needs network for satellite tiles, so this can return nil
    /// (offline / no GPS) — the section simply hides when there's no image.
    private func renderSkyMap() async {
        guard skyMapImage == nil, capture.latitude != nil, capture.longitude != nil else { return }
        let size = CGSize(width: 600, height: 400)
        skyMapImage = await CaptureSkyMapRenderer.image(for: capture, size: size)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    if capture.kind == "video" {
                        Rectangle().fill(.black)
                            .aspectRatio(16.0/9.0, contentMode: .fit)
                            .overlay(Image(systemName: "video.fill").font(.largeTitle).foregroundStyle(.white))
                            .overlay(alignment: .bottomLeading) {
                                Text("Video clip").font(.caption).padding(8).foregroundStyle(.white)
                            }
                    } else if let img = displayedImage {
                        GeometryReader { proxy in
                            let ratio = CaptureRenderer.aspectRatio(for: capture).ratio
                            let height = proxy.size.width / CGFloat(ratio)
                            ZStack {
                                Image(uiImage: img)
                                    .resizable()
                                    .scaledToFill()
                                    .frame(width: proxy.size.width, height: height)
                                // Both image and overlay are constrained to the cinema aspect
                                // and fill the same box, so the disc lands where it was framed.
                                if showSkyOverlay, let sun = sunOverlay {
                                    Image(uiImage: sun)
                                        .resizable()
                                        .scaledToFill()
                                        .frame(width: proxy.size.width, height: height)
                                }
                                if showStandInOverlay, let standIn = standInOverlay {
                                    Image(uiImage: standIn)
                                        .resizable()
                                        .scaledToFill()
                                        .frame(width: proxy.size.width, height: height)
                                }
                                if showFrameGuides, !capture.frameGuideIDs.isEmpty {
                                    FrameGuideOverlay(
                                        guides: FrameGuide.all.filter {
                                            capture.frameGuideIDs.contains($0.id)
                                        },
                                        activeFrame: CGRect(x: 0, y: 0,
                                                            width: proxy.size.width,
                                                            height: height),
                                        colors: capture.frameGuideColors
                                    )
                                    .frame(width: proxy.size.width, height: height)
                                }
                            }
                            .clipped()
                        }
                        .aspectRatio(CaptureRenderer.aspectRatio(for: capture).ratio, contentMode: .fit)
                    }

                    slateSection
                    cameraSection
                    framingSection
                    gradeSection
                    skyMapSection
                    sunSection
                    notesSection

                    Button {
                        export()
                    } label: {
                        HStack {
                            if isExporting { ProgressView().tint(.white) }
                            Label(isExporting ? "Exporting…" : "Export to Photos",
                                  systemImage: "square.and.arrow.up")
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isExporting)

                    if let msg = exportMessage {
                        Text(msg).font(.caption).foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    if showSettingsHint {
                        Text("Enable Photos access in Settings to export.")
                            .font(.caption).foregroundStyle(.orange)
                    }
                }
                .padding()
            }
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .task { await renderDisplayedImage() }
            .task(id: capture.id) { await renderSkyMap() }
            // Collapse any legacy second "notes" field into Director's Notes once.
            .onAppear {
                if capture.consolidateLegacyNotes() { saveAndSyncSlate() }
            }
            // A notes edit in-flight when the sheet closes still commits.
            .onDisappear { commitNotesIfNeeded() }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(role: .destructive) { showDeleteConfirm = true } label: {
                        Image(systemName: "trash")
                    }
                }
                // Sun/moon overlay on/off — shown only when a capture has one.
                if capture.sunOverlayFilename != nil {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { showSkyOverlay.toggle() } label: {
                            Image(systemName: capture.skyBody == "moon" ? "moon.fill" : "sun.max.fill")
                                .foregroundStyle(showSkyOverlay ? Color.dvAmber : .secondary)
                        }
                    }
                }
                if capture.standInFilename != nil {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { showStandInOverlay.toggle() } label: {
                            Image(systemName: "person.fill")
                                .foregroundStyle(showStandInOverlay ? Color.dvAmber : .secondary)
                        }
                    }
                }
                if !capture.frameGuideIDs.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { showFrameGuides.toggle() } label: {
                            Image(systemName: "rectangle.dashed")
                                .foregroundStyle(showFrameGuides ? Color.dvAmber : .secondary)
                        }
                    }
                }
                // Gallery captures (no project yet) can be filed into one.
                if capture.project == nil {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { showMoveSheet = true } label: {
                            Image(systemName: "folder.badge.plus")
                        }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .sheet(isPresented: $showMoveSheet) {
                ExistingProjectPickerSheet { project in moveToProject(project) }
            }
            .confirmationDialog("Delete this capture?", isPresented: $showDeleteConfirm,
                                titleVisibility: .visible) {
                Button("Delete", role: .destructive) { deleteCapture() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This removes the capture and its files. This cannot be undone.")
            }
        }
    }

    @State private var showDeleteConfirm = false
    @State private var showMoveSheet = false

    private func moveToProject(_ project: Project) {
        capture.project = project
        if !project.captures.contains(where: { $0.id == capture.id }) {
            project.captures.append(capture)
        }
        try? context.save()
        dismiss()
    }

    private func deleteCapture() {
        CaptureRenderer.invalidateThumbnail(capture)
        CaptureStore.deleteCapture(capture)
        capture.project?.captures.removeAll { $0.id == capture.id }
        context.delete(capture)
        try? context.save()
        dismiss()
    }

    // MARK: - Metadata sections (same content as the report, native layout)

    private static let intExtOptions = ["INT", "EXT", "INT/EXT"]
    private static let dayNightOptions = ["DAY", "NIGHT", "MAGIC HOUR"]
    private static let sceneOptions = (1...99).map(String.init)
    private static let shotOptions = (UnicodeScalar("A").value...UnicodeScalar("Z").value)
        .compactMap { UnicodeScalar($0).map(String.init) }

    private var slateSection: some View {
        // One "Scene / Shot" row with two separate dropdowns (tap each independently).
        card("Slate") {
            HStack {
                Text("Scene / Shot").foregroundStyle(.secondary)
                Spacer()
                slateMenu(value: capture.scene, options: Self.sceneOptions) {
                    capture.scene = $0; saveAndSyncSlate()
                }
                Text("/").foregroundStyle(.tertiary).padding(.horizontal, 10)
                slateMenu(value: capture.shot, options: Self.shotOptions) {
                    capture.shot = $0; saveAndSyncSlate()
                }
            }
            .font(.subheadline)

            // Int/Ext and Day/Night — editable dropdowns (like Scene/Shot).
            HStack {
                Text("Int / Ext").foregroundStyle(.secondary)
                Spacer()
                slateMenu(value: capture.intExt, options: Self.intExtOptions) {
                    capture.intExt = $0; saveAndSyncSlate()
                }
            }
            .font(.subheadline)

            HStack {
                Text("Day / Night").foregroundStyle(.secondary)
                Spacer()
                slateMenu(value: capture.dayNight, options: Self.dayNightOptions) {
                    capture.dayNight = $0; saveAndSyncSlate()
                }
            }
            .font(.subheadline)

            // Location lives in the slate box (named project location, else GPS).
            locationRow

            HStack {
                Text("Camera Movement").foregroundStyle(.secondary)
                Spacer()
                slateMenu(value: capture.cameraMovement, options: CameraMovement.pickerOptions) {
                    capture.cameraMovement = $0; saveAndSyncSlate()
                }
            }
            .font(.subheadline)

            // Move the capture between projects (or back to the Gallery) inline.
            HStack {
                Text("Project").foregroundStyle(.secondary)
                Spacer()
                projectMenu
            }
            .font(.subheadline)
        }
    }

    /// A dropdown that files this capture into a project (or back to the Gallery).
    private var projectMenu: some View {
        Menu {
            Button { assignToProject(nil) } label: {
                Label("Gallery (Unsorted)", systemImage: capture.project == nil ? "checkmark" : "")
            }
            if !projects.isEmpty {
                Divider()
                ForEach(projects) { project in
                    Button { assignToProject(project) } label: {
                        Label(project.name, systemImage: capture.project?.id == project.id ? "checkmark" : "")
                    }
                }
            }
        } label: {
            HStack(spacing: 3) {
                Text(capture.project?.name ?? "Gallery")
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
        .tint(.primary)
    }

    /// Saves a slate edit and pushes the capture to any connected companion.
    /// The camera is authoritative, so a full upsert (not a patch) is sent —
    /// the iPad merges it and keeps its "verified" status; the manifest/dedupe
    /// means no image bytes re-cross the wire.
    private func saveAndSyncSlate() {
        try? context.save()
        CompanionSyncHub.shared.broadcast(capture: capture, project: capture.project)
    }

    private func assignToProject(_ project: Project?) {
        // Detach from any current project, then attach to the new one (if any).
        let previous = capture.project
        capture.project?.captures.removeAll { $0.id == capture.id }
        capture.project = project
        if let project, !project.captures.contains(where: { $0.id == capture.id }) {
            project.captures.append(capture)
        }
        try? context.save()
        // Companion mirror: the shrunk source project first (its snapshot purges
        // the moved capture there), then the destination — as a project snapshot
        // when filing INTO a project, or an unfiled upsert for the Gallery.
        if let previous { CompanionSyncHub.shared.broadcast(project: previous) }
        if let project {
            CompanionSyncHub.shared.broadcast(project: project)
        } else {
            CompanionSyncHub.shared.broadcast(capture: capture, project: nil)
        }
    }

    /// A tappable dropdown showing the current value (or "—"), with options + a clear row.
    private func slateMenu(value: String, options: [String],
                           set: @escaping (String) -> Void) -> some View {
        Menu {
            Button { set("") } label: {
                Label("None", systemImage: value.isEmpty ? "checkmark" : "")
            }
            ForEach(options, id: \.self) { opt in
                Button { set(opt) } label: {
                    Label(opt, systemImage: value == opt ? "checkmark" : "")
                }
            }
        } label: {
            HStack(spacing: 3) {
                Text(value.isEmpty ? "—" : value)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
        .tint(.primary)
    }

    private var cameraSection: some View {
        card("Camera & Lens") {
            row("Camera", capture.ovCameraName.isEmpty ? "—" : capture.ovCameraName)
            row("Format", capture.ovFormatName.isEmpty ? "—" : capture.ovFormatName)
            row("Aspect ratio", capture.ovAspectLabel.isEmpty ? "—" : capture.ovAspectLabel)
            row("Lens", capture.lensName.isEmpty ? "\(Int(capture.focalLengthMM))mm" : capture.lensName)
            row("Desqueeze", PDFReporter.formatSqueeze(capture.anamorphicSqueeze))
        }
    }

    private var framingSection: some View {
        card("Framing") {
            if let hdg = capture.headingDeg {
                row("Heading", String(format: "%.0f° %@", hdg, compassPoint(hdg)))
            }
            row("Tilt", PDFReporter.formatTilt(capture.cameraPitch))
            row("Roll", PDFReporter.formatRoll(capture.cameraRoll))
            // Capture time lives in the Sun section; keep it here only when there's
            // no sun data (no Sun section to host it).
            if capture.sunData == nil {
                row("Captured", capture.createdAt.formatted(date: .abbreviated, time: .shortened))
            }
        }
    }

    /// Location row. When the capture has an assigned named location it shows that
    /// name (replacing raw GPS); otherwise it shows the stored coordinates. In a
    /// project, a Menu lets the user (re)assign from the project's locations.
    @State private var showAddLocationAlert = false
    @State private var newLocationName = ""

    @ViewBuilder private var locationRow: some View {
        let display = capture.locationDisplay ?? "—"

        if let project = capture.project {
            let options = project.locations.sorted { $0.createdAt < $1.createdAt }.map(\.name)
            Menu {
                Button {
                    capture.locationName = ""
                    saveAndSyncSlate()
                } label: {
                    Label("None (use GPS)", systemImage: capture.locationName.isEmpty ? "checkmark" : "")
                }
                ForEach(options, id: \.self) { name in
                    Button {
                        capture.locationName = name
                        saveAndSyncSlate()
                    } label: {
                        Label(name, systemImage: capture.locationName == name ? "checkmark" : "")
                    }
                }
                Divider()
                Button { showAddLocationAlert = true } label: {
                    Label("Add New…", systemImage: "plus")
                }
            } label: {
                HStack {
                    Text("Location").foregroundStyle(.secondary)
                    Spacer()
                    Text(display)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                .font(.subheadline)
            }
            .tint(.primary)
            .alert("New Location", isPresented: $showAddLocationAlert) {
                TextField("Location name", text: $newLocationName)
                    .textInputAutocapitalization(.words)
                Button("Cancel", role: .cancel) { newLocationName = "" }
                Button("Add") { addAndAssignLocation() }
            }
        } else if capture.locationDisplay != nil {
            row("Location", display)
        }
    }

    private func addAndAssignLocation() {
        let n = newLocationName.trimmingCharacters(in: .whitespaces)
        newLocationName = ""
        guard !n.isEmpty, let project = capture.project else { return }
        // Dedupe case-insensitively against existing project locations.
        var addedLocation = false
        if !project.locations.contains(where: { $0.name.caseInsensitiveCompare(n) == .orderedSame }) {
            let loc = ProjectLocation(name: n)
            project.locations.append(loc)
            context.insert(loc)
            addedLocation = true
        }
        capture.locationName = n
        try? context.save()
        if addedLocation { CompanionSyncHub.shared.broadcast(project: project) }
        CompanionSyncHub.shared.broadcast(capture: capture, project: project)
    }

    private var gradeSection: some View {
        card("Color Pipeline") {
            ColorChainRow(nodes: ColorRecipe.chainNodes(for: capture))
        }
    }

    /// Satellite map with hourly shadow arrows, the FOV cone, and a unique-colour
    /// capture-time arrow. Shown above the Sky section for any capture with GPS.
    /// Switches sun ↔ moon based on the capture's `skyBody`.
    @ViewBuilder private var skyMapSection: some View {
        if capture.latitude != nil, capture.longitude != nil {
            card(capture.skyBody == "moon" ? "Moon Map" : "Sun Map") {
                if let img = skyMapImage {
                    Image(uiImage: img)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                } else {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color.gray.opacity(0.15))
                        .aspectRatio(3.0 / 2.0, contentMode: .fit)
                        .overlay(ProgressView())
                }
            }
        }
    }

    @ViewBuilder private var sunSection: some View {
        if let sun = capture.sunData {
            // Moon is plotted alongside the sun whenever it's above the horizon
            // (key for night shoots, where the sun sits below the arc).
            let moon = capture.moonData
            let moonUp = moon?.isAboveHorizon ?? false
            card("Sky") {
                // When the sun finder targeted a planned time, the sun/moon data
                // reflects that SIMULATED time — show it under the capture time.
                row("Captured", capture.createdAt.formatted(date: .abbreviated, time: .shortened))
                if let sim = capture.sunFinderDate {
                    row("Simulated", sim.formatted(date: .abbreviated, time: .shortened))
                }

                Divider().padding(.vertical, 2)
                subHeader("Sun")
                row("Phase", sun.phase)
                row("Altitude", String(format: "%.1f°", sun.altitude))
                row("Azimuth", String(format: "%.0f° %@", sun.azimuth, compassPoint(sun.azimuth)))

                if let moon, moonUp {
                    Divider().padding(.vertical, 2)
                    subHeader("Moon")
                    row("Phase", moon.phaseLabel)
                    row("Illumination", String(format: "%.0f%%", moon.illumination * 100))
                    row("Altitude", String(format: "%.1f°", moon.altitude))
                    row("Azimuth", String(format: "%.0f° %@", moon.azimuth, compassPoint(moon.azimuth)))
                }

                if let lat = capture.latitude, let lon = capture.longitude {
                    SunArcWidget(latitude: lat, longitude: lon, date: capture.celestialDate, moon: moon)
                        .frame(height: 120).padding(.top, 6)
                }
            }
        }
    }

    /// The single, editable Director's Notes for this capture. Edits persist +
    /// sync to any connected companion when the field loses focus (or the detail
    /// closes), mirroring how the slate dropdowns commit.
    private var notesSection: some View {
        card("Director's Notes") {
            TextField("Notes on this shot…",
                      text: Binding(get: { capture.directorNote },
                                    set: { capture.directorNote = $0; notesDirty = true }),
                      axis: .vertical)
                .font(.subheadline)
                .lineLimit(1...8)
                .focused($notesFocused)
                .onChange(of: notesFocused) { _, focused in
                    if !focused { commitNotesIfNeeded() }
                }
        }
    }

    /// Persists + syncs a pending notes edit (no-op when nothing changed).
    private func commitNotesIfNeeded() {
        guard notesDirty else { return }
        notesDirty = false
        saveAndSyncSlate()
    }

    private func card<Content: View>(_ title: String,
                                     @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title.uppercased())
                .font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                .kerning(0.5)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding().background(Color.gray.opacity(0.1)).cornerRadius(10)
    }

    private func row(_ k: String, _ v: String) -> some View {
        HStack { Text(k).foregroundStyle(.secondary); Spacer(); Text(v) }.font(.subheadline)
    }

    /// A small sub-heading inside a card (e.g. "Sun" / "Moon" within the Sky card).
    private func subHeader(_ s: String) -> some View {
        Text(s.uppercased())
            .font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            .kerning(0.5)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func compassPoint(_ deg: Double) -> String {
        let dirs = ["N","NNE","NE","ENE","E","ESE","SE","SSE",
                    "S","SSW","SW","WSW","W","WNW","NW","NNW"]
        return dirs[max(0, min(Int((deg / 22.5).rounded()) % 16, 15))]
    }

    private func export() {
        isExporting = true
        exportMessage = nil
        showSettingsHint = false
        PhotoExporter.export(capture) { result in
            isExporting = false
            switch result {
            case .success:        exportMessage = "Saved to Photos."
            case .denied:         showSettingsHint = true
            case .failed(let e):  exportMessage = "Export failed: \(e)"
            }
        }
    }
}

// MARK: - Share sheet

import UIKit

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ uvc: UIActivityViewController, context: Context) {}
}

struct CaptureThumb: View {
    let capture: Capture
    @State private var thumbImage: UIImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Group {
                if let img = thumbImage {
                    Image(uiImage: img).resizable().scaledToFill()
                        .frame(width: 110, height: 70).clipped().cornerRadius(6)
                } else {
                    RoundedRectangle(cornerRadius: 6).fill(.gray.opacity(0.3))
                        .frame(width: 110, height: 70)
                        .overlay(Image(systemName: capture.kind == "video" ? "video" : "photo"))
                }
            }
            .task(id: capture.id) {
                if thumbImage != nil { return }
                let req = CaptureRenderer.thumbRequest(for: capture)
                thumbImage = await CaptureRenderer.ThumbnailLoader.shared.load(req)
            }
            Text(capture.lensName.isEmpty ? "—" : capture.lensName)
                .font(.caption2).lineLimit(1)
            Text("\(Int(capture.focalLengthMM))mm")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }
}

// MARK: - Color chain row (native version of the report's chip pipeline)

struct ColorChainRow: View {
    let nodes: [ColorRecipe.ChainNode]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(Array(nodes.enumerated()), id: \.offset) { i, node in
                    if i > 0 {
                        Image(systemName: "arrow.right")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    chip(node)
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func chip(_ node: ColorRecipe.ChainNode) -> some View {
        let color: Color = {
            switch node.kind {
            case .look:    return .green
            case .conform: return .gray
            default:       return Color(red: 0.71, green: 0.47, blue: 0.10) // amber
            }
        }()
        return Text(node.label)
            .font(.system(size: 11, weight: .semibold))
            .lineLimit(1)
            .foregroundStyle(.white)
            .padding(.horizontal, 8).padding(.vertical, 5)
            .background(color)
            .clipShape(RoundedRectangle(cornerRadius: 6))
    }
}

// MARK: - Sun arc widget (native version of the report's sky dome)

/// The sun's ALTITUDE across the day — a PhotoPills-style elevation graph: time on
/// X (12AM → 12AM), altitude on Y, a horizon line at 0° with a blue sky gradient
/// above and dark ground below. The sun disc sits on the curve at the capture (or
/// sun-finder simulated) time; the moon disc is plotted at the same instant when it
/// is above the horizon. Driven by the pure `SunDayCurve` model (shared with the PDF
/// report's `drawSunGraph`).
struct SunArcWidget: View {
    let latitude: Double
    let longitude: Double
    /// The instant to mark with the sun/moon discs (capture or simulated time).
    let date: Date
    /// When non-nil a moon altitude curve is drawn and the disc is placed on it.
    var moon: MoonData? = nil

    private var curve: SunDayCurve {
        SunDayCurve.build(date: date) {
            SolarCalculator.sunPosition(latitude: latitude, longitude: longitude, date: $0).altitude
        }
    }

    /// Moon altitude samples across the same local day, in the same time-fraction
    /// space as the sun curve. Returns nil when no moon is being shown.
    private func moonSamples() -> [SunDayCurve.Point]? {
        guard moon != nil else { return nil }
        let cal = Calendar(identifier: .gregorian)
        let start = cal.startOfDay(for: date)
        let dayLength: TimeInterval = 24 * 3600
        return (0...SunDayCurve.sampleCount).map { i in
            let t = Double(i) / Double(SunDayCurve.sampleCount)
            let alt = MoonCalculator.moonPosition(
                lat: latitude, lon: longitude,
                date: start.addingTimeInterval(t * dayLength)).altitude
            return SunDayCurve.Point(t: t, altitude: alt)
        }
    }

    /// Altitude curve as a Path using `sunCurve`'s Y-axis mapping (shared horizon).
    private func altitudePath(samples: [SunDayCurve.Point], sunCurve: SunDayCurve,
                              w: CGFloat, h: CGFloat) -> Path {
        Path { p in
            for (i, s) in samples.enumerated() {
                let pt = CGPoint(x: sunCurve.x(forT: s.t, width: w),
                                 y: sunCurve.y(forAltitude: s.altitude, height: h))
                if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
            }
        }
    }

    var body: some View {
        let c = curve
        let mSamples = moonSamples()
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let horizonY = c.horizonY(height: h)
            ZStack {
                // Sky gradient above the horizon; dark ground below.
                VStack(spacing: 0) {
                    LinearGradient(
                        colors: [Color(red: 0.17, green: 0.28, blue: 0.46),
                                 Color(red: 0.34, green: 0.46, blue: 0.62)],
                        startPoint: .top, endPoint: .bottom)
                        .frame(height: horizonY)
                    Color.black.opacity(0.88)
                }

                // Hour gridlines at 6h marks.
                ForEach([0.25, 0.5, 0.75], id: \.self) { t in
                    Path { p in
                        let x = c.x(forT: t, width: w)
                        p.move(to: CGPoint(x: x, y: 0)); p.addLine(to: CGPoint(x: x, y: h))
                    }
                    .stroke(style: StrokeStyle(lineWidth: 0.5, dash: [3, 3]))
                    .foregroundStyle(.white.opacity(0.18))
                }

                // Horizon line.
                Path { p in
                    p.move(to: CGPoint(x: 0, y: horizonY)); p.addLine(to: CGPoint(x: w, y: horizonY))
                }
                .stroke(Color.white.opacity(0.45), lineWidth: 1)

                // Moon curve — dim full track, bright where above horizon.
                // Uses the SUN curve's Y-axis so both bodies share the same scale.
                if let ms = mSamples {
                    let moonPath = altitudePath(samples: ms, sunCurve: c, w: w, h: h)
                    moonPath.stroke(Color.white.opacity(0.18), lineWidth: 1.5)
                    moonPath.stroke(Color.white.opacity(0.65), lineWidth: 1.5)
                        .mask(VStack(spacing: 0) {
                            Rectangle().frame(height: horizonY)
                            Color.clear
                        })
                }

                // Sun curve — dim full track, with the above-horizon portion bright.
                altitudePath(samples: c.samples, sunCurve: c, w: w, h: h)
                    .stroke(Color.white.opacity(0.22), lineWidth: 2)
                altitudePath(samples: c.samples, sunCurve: c, w: w, h: h)
                    .stroke(Color.white.opacity(0.92), lineWidth: 2)
                    .mask(VStack(spacing: 0) {
                        Rectangle().frame(height: horizonY)
                        Color.clear
                    })

                // Moon disc on the moon curve at the reference instant.
                if let moon {
                    let mx = c.x(forT: c.markerT, width: w)
                    let my = c.y(forAltitude: moon.altitude, height: h)
                    if moon.isAboveHorizon {
                        Image(moon.phaseSpriteName)
                            .resizable().scaledToFit().frame(width: 16, height: 16)
                            .position(x: mx, y: my)
                    } else {
                        Circle().fill(Color.white.opacity(0.35))
                            .frame(width: 6, height: 6).position(x: mx, y: my)
                    }
                }

                // Sun disc — flare when up; a dim marker on the curve when below.
                let sx = c.x(forT: c.markerT, width: w)
                let sy = c.y(forAltitude: c.markerAltitude, height: h)
                if c.markerAltitude >= SkyMapModel.horizonAltitude {
                    Image("SunFlare")
                        .resizable().scaledToFit().frame(width: 26, height: 26)
                        .position(x: sx, y: sy)
                } else {
                    Circle().fill(Color.white.opacity(0.5))
                        .frame(width: 7, height: 7).position(x: sx, y: sy)
                }

                // Time-of-day labels along the bottom.
                ForEach(Array([("12AM", 0.0), ("6AM", 0.25), ("12PM", 0.5), ("6PM", 0.75)].enumerated()), id: \.offset) { _, t in
                    Text(t.0).font(.system(size: 8, weight: .medium))
                        .foregroundStyle(.white.opacity(0.7))
                        .position(x: max(14, min(w - 14, c.x(forT: t.1, width: w))), y: h - 8)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 8))
        }
    }
}
