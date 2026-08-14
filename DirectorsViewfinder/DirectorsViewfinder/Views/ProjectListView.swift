//
//  ProjectListView.swift
//  DirectorsViewfinder
//

import SwiftUI
import SwiftData
import WidgetKit

struct ProjectListView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \Project.createdAt, order: .reverse) private var projects: [Project]
    @State private var showingNew = false
    /// Navigation path for the projects stack — lets us push a freshly-created
    /// project programmatically (Create → open it) as well as on row taps.
    @State private var path: [Project] = []
    /// Slate-widget deep links land here; we push the linked project.
    @ObservedObject private var deepLinkRouter = SlateDeepLinkRouter.shared

    // Multi-select delete
    @State private var selecting = false
    @State private var selectedIDs: Set<UUID> = []
    @State private var showDeleteConfirm = false
    /// Single-project delete (swipe / context menu) pending confirmation.
    @State private var pendingDelete: Project?

    private var selectedProjects: [Project] { projects.filter { selectedIDs.contains($0.id) } }
    private var allSelected: Bool { !projects.isEmpty && selectedIDs.count == projects.count }

    var body: some View {
        NavigationStack(path: $path) {
            ZStack {
                Color.dvBg.ignoresSafeArea()

                if projects.isEmpty {
                    DVEmptyState(
                        icon: "film.stack",
                        title: "No Projects",
                        subtitle: "Create a project to start\nscouting and logging shots."
                    )
                } else {
                    // A real List (not ScrollView+LazyVStack) because .swipeActions
                    // only works on List rows — on a ScrollView it silently installs
                    // a swipe recognizer that gated taps on every row. The rows are
                    // restyled (clear background, no separators) to keep the card look.
                    List {
                        ForEach(projects) { project in
                            Group {
                                if selecting {
                                    // Tap toggles selection instead of navigating.
                                    Button { toggle(project) } label: {
                                        ProjectCard(project: project,
                                                    selecting: true,
                                                    selected: selectedIDs.contains(project.id))
                                    }
                                    .buttonStyle(.plain)
                                } else {
                                    // Navigates via the path (a bare NavigationLink row
                                    // in a List would add the system chevron; the card
                                    // draws its own).
                                    Button { path.append(project) } label: {
                                        ProjectCard(project: project)
                                    }
                                    .buttonStyle(.plain)
                                    .contextMenu {
                                        Button { beginSelecting(with: project) } label: {
                                            Label("Select", systemImage: "checkmark.circle")
                                        }
                                        Button(role: .destructive) {
                                            pendingDelete = project
                                        } label: {
                                            Label("Delete Project", systemImage: "trash")
                                        }
                                    }
                                    // Deliberately NOT role: .destructive — that makes the
                                    // full swipe animate the row away before the confirm
                                    // dialog runs (and snap back on Cancel). A red-tinted
                                    // plain button looks identical without the auto-remove.
                                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                        Button {
                                            pendingDelete = project
                                        } label: {
                                            Label("Delete", systemImage: "trash")
                                        }
                                        .tint(.red)
                                    }
                                }
                            }
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                            .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                        }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                }
            }
            .navigationTitle(selecting ? selectionTitle : "Projects")
            .navigationBarTitleDisplayMode(.large)
            .toolbarBackground(Color.dvBg, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .navigationDestination(for: Project.self) { ProjectDetailView(project: $0) }
            .toolbar { toolbarContent }
            .sheet(isPresented: $showingNew) {
                // On create, push straight into the new project's detail.
                NewProjectSheet { newProject in path.append(newProject) }
            }
            .confirmationDialog(deleteConfirmTitle, isPresented: $showDeleteConfirm,
                                titleVisibility: .visible) {
                Button("Delete", role: .destructive) {
                    deleteProjects(selectedProjects); exitSelection()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This permanently removes the selected project\(selectedIDs.count == 1 ? "" : "s") and all their captures. This cannot be undone.")
            }
            .confirmationDialog(
                "Delete \"\(pendingDelete?.name ?? "")\"?",
                isPresented: Binding(
                    get: { pendingDelete != nil },
                    set: { if !$0 { pendingDelete = nil } }
                ),
                titleVisibility: .visible,
                presenting: pendingDelete
            ) { project in
                Button("Delete Project", role: .destructive) {
                    deleteProjects([project])
                }
                Button("Cancel", role: .cancel) {}
            } message: { project in
                Text("This will permanently delete all \(project.captures.count) capture\(project.captures.count == 1 ? "" : "s") in this project. This cannot be undone.")
            }
            .onAppear { openPendingDeepLink() }
            .onChange(of: deepLinkRouter.pendingProjectID) { openPendingDeepLink() }
            .onChange(of: path) { _, newPath in
                // Update the widget the moment a project is pushed onto the stack.
                // Belt-and-suspenders with ProjectDetailView.onAppear — this fires
                // at the NavigationLink tap (path change), which is more reliable
                // than waiting for the destination view's onAppear.
                if let project = newPath.last {
                    SlateWidgetBridge.projectOpened(project)
                }
            }
        }
    }

    /// Pushes the project a slate-widget deep link asked for. The router keeps
    /// its pending state until ProjectDetailView consumes it (so it can also
    /// open the viewfinder on arrival).
    private func openPendingDeepLink() {
        guard let id = deepLinkRouter.pendingProjectID else { return }
        guard let project = projects.first(where: { $0.id == id }) else {
            // Linked project no longer exists — drop the stale link.
            deepLinkRouter.pendingProjectID = nil
            deepLinkRouter.openViewfinderOnArrival = false
            return
        }
        if path.last != project { path = [project] }
    }

    // MARK: Toolbar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        if selecting {
            ToolbarItem(placement: .topBarLeading) {
                Button(allSelected ? "Deselect All" : "Select All") {
                    if allSelected { selectedIDs.removeAll() }
                    else { selectedIDs = Set(projects.map { $0.id }) }
                }
                .foregroundStyle(Color.dvAmber)
            }
            // Delete lives in the TOP bar — a .bottomBar toolbar item sits
            // underneath the app's custom floating tab bar (RootView overlays
            // it in a ZStack), so it was never reachable there.
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showDeleteConfirm = true
                } label: {
                    Image(systemName: "trash")
                }
                .disabled(selectedIDs.isEmpty)
                .tint(.red)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("Done") { exitSelection() }
                    .foregroundStyle(Color.dvAmber)
            }
        } else {
            ToolbarItem(placement: .topBarLeading) {
                if !projects.isEmpty {
                    Button("Select") { selecting = true }
                        .foregroundStyle(Color.dvAmber)
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button { showingNew = true } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Color.dvAmber)
                }
            }
        }
    }

    private var selectionTitle: String {
        selectedIDs.isEmpty ? "Select Projects" : "\(selectedIDs.count) Selected"
    }
    private var deleteConfirmTitle: String {
        let n = selectedIDs.count
        return "Delete \(n) project\(n == 1 ? "" : "s")?"
    }

    // MARK: Selection helpers

    private func beginSelecting(with project: Project) {
        selecting = true
        selectedIDs = [project.id]
    }
    private func toggle(_ project: Project) {
        if selectedIDs.contains(project.id) { selectedIDs.remove(project.id) }
        else { selectedIDs.insert(project.id) }
    }
    private func exitSelection() {
        selecting = false
        selectedIDs.removeAll()
    }

    /// Deletes projects via the shared ProjectDeleter (cleans each capture's
    /// on-disk files before the SwiftData cascade removes the rows).
    private func deleteProjects(_ toDelete: [Project]) {
        ProjectDeleter.delete(toDelete, context: context)
        SlateWidgetBridge.refresh(using: context)  // clears the widget if its project went
    }
}

// MARK: - Project card

private struct ProjectCard: View {
    let project: Project
    var selecting: Bool = false
    var selected: Bool = false

    /// Decoded + downscaled once off-main. Reading `productionLogoData` in the
    /// body faulted the externally-stored PNG and re-decoded it at FULL logo
    /// resolution on every row re-render (a fresh UIImage instance each time
    /// also defeats CoreAnimation's decoded-image cache) — all for a 48pt tile.
    @State private var logoImage: UIImage?

    var body: some View {
        HStack(spacing: 16) {
            if selecting {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 22))
                    .foregroundStyle(selected ? Color.dvAmber : Color.dvMuted)
            }
            // Icon block — the production logo when set (on the amber tile so
            // light/white artwork reads against the dark card), else the default
            // film glyph. The logo is inset so it doesn't touch the rounded edges.
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.dvAmber.opacity(0.15))
                .frame(width: 48, height: 48)
                .overlay {
                    if let img = logoImage {
                        Image(uiImage: img)
                            .resizable()
                            .scaledToFit()
                            .padding(6)
                    } else {
                        Image(systemName: "film.stack")
                            .font(.system(size: 20, weight: .light))
                            .foregroundStyle(Color.dvAmber)
                    }
                }
                .task(id: project.productionLogoData) {
                    guard let data = project.productionLogoData else { logoImage = nil; return }
                    logoImage = await Task.detached(priority: .userInitiated) {
                        // 96px ≈ 48pt tile @2x — plenty for the list.
                        UIImage(data: data)?.preparingThumbnail(
                            of: CGSize(width: 96, height: 96))
                    }.value
                }

            VStack(alignment: .leading, spacing: 4) {
                Text(project.name)
                    .font(.system(.headline, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)

                HStack(spacing: 6) {
                    if !project.locationNote.isEmpty {
                        Label(project.locationNote, systemImage: "mappin")
                            .lineLimit(1)
                    } else {
                        Text(project.createdAt.formatted(date: .abbreviated, time: .omitted))
                    }
                }
                .font(.system(size: 12))
                .foregroundStyle(Color.dvMuted)

                Text("\(project.captures.count) capture\(project.captures.count == 1 ? "" : "s")")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.dvAmber.opacity(0.8))
            }

            Spacer()

            if !selecting {
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.dvMuted)
            }
        }
        .padding(16)
        .dvCard()
    }
}

// MARK: - New project sheet

struct NewProjectSheet: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query private var lensSets: [LensSet]
    @Query private var allLenses: [Lens]

    /// Called with the freshly-created project so the caller can navigate into it.
    var onCreate: ((Project) -> Void)? = nil

    // Production title doubles as the project name (no separate redundant field).
    @State private var productionTitle = ""
    @State private var productionCompany = ""
    @State private var director = ""
    @State private var dp = ""
    @State private var productionLogoData: Data?

    @State private var cinemaCameraID = ""
    @State private var recordingFormatID = ""
    @State private var aspectRatioID = "1.85"
    @State private var defaultLUTID = LutCatalog.defaultLookID

    /// Per-lens selection across all sets (lens id → included). A project can use
    /// a subset of a set (e.g. 5 of 8). Empty = no lenses chosen.
    @State private var selectedLensIDs = Set<UUID>()
    /// Drives the Lenses push so the picker's "Done" checkmark can pop back to the form
    /// deterministically (a pushed view's `dismiss` here resolves to the sheet, not a pop).
    @State private var showLensPicker = false

    @State private var locations: [String] = []
    @State private var newLocation = ""

    /// Keyboard focus target — drives Return-key field advancement.
    private enum Field: Hashable { case title, company, director, dp, location }
    @FocusState private var focusedField: Field?

    private var chosenCamera: CinemaCamera? {
        CinemaLibrary.all.first { $0.id == cinemaCameraID }
    }

    private var cameraSummary: String { chosenCamera?.displayName ?? "Choose camera" }

    private var formatSummary: String {
        guard let cam = chosenCamera else { return "—" }
        if let fmt = cam.formats.first(where: { $0.id == recordingFormatID }) { return fmt.name }
        return "Choose format"
    }

    private var aspectSummary: String {
        // Search the ratios actually offered (anamorphic desqueeze ratios aren't all
        // in AspectRatio.all), then fall back to the full catalog.
        let pools = allowedAspects + AspectRatio.all
        return pools.first { $0.id == aspectRatioID }?.name ?? "Choose aspect"
    }

    /// Create requires a production title, a camera, and — when the camera offers
    /// more than one — an explicit recording-format pick (no silent default).
    private var canCreate: Bool {
        guard !productionTitle.trimmingCharacters(in: .whitespaces).isEmpty,
              let cam = chosenCamera else { return false }
        if cam.formats.count > 1 && recordingFormatID.isEmpty { return false }
        if anamorphicConflict { return false }   // can't shoot this lens on this camera
        return true
    }

    private var lensSummary: String {
        let n = selectedLensIDs.count
        return n == 0 ? "Choose lenses" : "\(n) lens\(n == 1 ? "" : "es") selected"
    }

    private var lookSummary: String { DefaultLookPicker.summary(forID: defaultLUTID) }

    // MARK: Anamorphic constraints (hard lock)

    private var selectedLensObjects: [Lens] {
        allLenses.filter { selectedLensIDs.contains($0.id) }
    }

    /// The project's anamorphic squeeze (1.0 = spherical / mixed).
    private var projectSqueeze: Double {
        AnamorphicEngine.projectSqueeze(lenses: selectedLensObjects)
    }

    /// True when an anamorphic lens is chosen but the camera has no matching mode.
    private var anamorphicConflict: Bool {
        guard projectSqueeze > 1.0, let cam = chosenCamera else { return false }
        return !AnamorphicEngine.cameraSupports(cam, squeeze: projectSqueeze)
    }

    /// Aspect ratios offered for the current camera/format/squeeze.
    private var allowedAspects: [AspectRatio] {
        guard projectSqueeze > 1.0, let cam = chosenCamera,
              let fmt = AnamorphicEngine.bestFormat(
                camera: cam, squeeze: projectSqueeze,
                keeping: cam.formats.first(where: { $0.id == recordingFormatID }))
        else { return AspectRatio.all }
        let desq = AnamorphicEngine.desqueezedRatio(format: fmt, squeeze: projectSqueeze)
        return AnamorphicEngine.validAspectRatios(forDesqueeze: desq)
    }

    /// Auto-picks the recording format AND the aspect for the active squeeze.
    /// Both snap to their anamorphic defaults (best compatible mode + native scope
    /// desqueeze) so a new anamorphic project is framed for scope out of the box.
    /// The aspect picker still lets you choose a tighter valid ratio afterwards.
    private func reconcileProjectAnamorphic() {
        guard projectSqueeze > 1.0, let cam = chosenCamera,
              let best = AnamorphicEngine.bestFormat(camera: cam, squeeze: projectSqueeze,
                                                     keeping: cam.formats.first(where: { $0.id == recordingFormatID }))
        else { return }
        recordingFormatID = best.id
        let desq = AnamorphicEngine.desqueezedRatio(format: best, squeeze: projectSqueeze)
        // `validAspectRatios` is widest-first, so `.first` is the native desqueeze.
        aspectRatioID = AnamorphicEngine.validAspectRatios(forDesqueeze: desq).first?.id ?? aspectRatioID
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Production") {
                    TextField("Title", text: $productionTitle)
                        .focused($focusedField, equals: .title)
                        .submitLabel(.next)
                        .onSubmit { focusedField = .company }
                    TextField("Company", text: $productionCompany)
                        .focused($focusedField, equals: .company)
                        .submitLabel(.next)
                        .onSubmit { focusedField = .director }
                    TextField("Director", text: $director)
                        .focused($focusedField, equals: .director)
                        .submitLabel(.next)
                        .onSubmit { focusedField = .dp }
                    TextField("DP / Cinematographer", text: $dp)
                        .focused($focusedField, equals: .dp)
                        .submitLabel(.done)
                        .onSubmit { focusedField = nil }
                }
                .textInputAutocapitalization(.words)

                Section {
                    ProductionLogoPicker(logoData: $productionLogoData)
                } header: {
                    Text("Production Logo")
                } footer: {
                    Text("Featured large on the report cover and in the footer of every page. Can optionally be watermarked across the report stills.")
                        .font(.caption)
                }

                Section {
                    NavigationLink {
                        CinemaCameraPicker(selectedID: $cinemaCameraID,
                                           recordingFormatID: $recordingFormatID,
                                           lensSqueeze: projectSqueeze)
                    } label: {
                        LabeledContent("Camera", value: cameraSummary)
                    }
                    if let cam = chosenCamera, cam.formats.count > 1 {
                        NavigationLink {
                            RecordingFormatPicker(camera: cam, selectedID: $recordingFormatID,
                                                  lensSqueeze: projectSqueeze)
                        } label: {
                            LabeledContent("Format", value: formatSummary)
                        }
                    }
                    if anamorphicConflict {
                        Label(String(format: "This camera has no %.2g× anamorphic mode for the selected lens. Choose a camera that supports it.", projectSqueeze),
                              systemImage: "exclamationmark.triangle.fill")
                            .font(.caption).foregroundStyle(.orange)
                    }
                    NavigationLink {
                        AspectRatioPicker(aspects: allowedAspects, selectedID: $aspectRatioID)
                    } label: {
                        LabeledContent("Aspect", value: aspectSummary)
                    }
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
                        LensSelectionView(lensSets: lensSets, selectedLensIDs: $selectedLensIDs,
                                          onDone: { showLensPicker = false })
                    }
                    NavigationLink {
                        DefaultLookPicker(selectedID: $defaultLUTID)
                    } label: {
                        LabeledContent("Default Look", value: lookSummary)
                    }
                } header: {
                    Text("Camera & Look")
                } footer: {
                    Text("The viewfinder opens with the default look applied. You can still change it per shot.")
                        .font(.caption)
                }

                Section {
                    ForEach(locations.indices, id: \.self) { i in
                        HStack {
                            Button {
                                locations.remove(at: i)
                            } label: {
                                Image(systemName: "minus.circle.fill")
                                    .foregroundStyle(.red)
                            }
                            .buttonStyle(.plain)
                            TextField("Location", text: $locations[i])
                                .textInputAutocapitalization(.words)
                        }
                    }
                    .onDelete { locations.remove(atOffsets: $0) }
                    HStack {
                        TextField("Add location…", text: $newLocation)
                            .textInputAutocapitalization(.words)
                            .focused($focusedField, equals: .location)
                            .submitLabel(.next)
                            .onSubmit {
                                // Commit this name and stay focused so the next can be
                                // typed immediately. Use the keyboard's Done button (or
                                // tap elsewhere) to dismiss.
                                commitPendingLocation()
                                focusedField = .location
                            }
                        Button {
                            commitPendingLocation()
                        } label: {
                            Image(systemName: "plus.circle.fill").foregroundStyle(Color.accentColor)
                        }
                        .disabled(newLocation.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                } header: {
                    Text("Locations")
                } footer: {
                    Text("Named shooting locations you can assign per shot.")
                        .font(.caption)
                }
            }
            .navigationTitle("New Project")
            .navigationBarTitleDisplayMode(.inline)
            .preferredColorScheme(.dark)
            .onChange(of: cinemaCameraID) { _, _ in
                // Returning from the camera picker shouldn't re-raise the keyboard.
                focusedField = nil
                recordingFormatID = ""
                reconcileProjectAnamorphic()
            }
            .onChange(of: selectedLensIDs) { _, _ in reconcileProjectAnamorphic() }
            .onChange(of: recordingFormatID) { _, _ in
                // Switching among same-squeeze modes (6:5 vs 4:3) changes the
                // native desqueeze — re-validate the aspect.
                guard projectSqueeze > 1.0,
                      !allowedAspects.contains(where: { $0.id == aspectRatioID }) else { return }
                aspectRatioID = allowedAspects.first?.id ?? aspectRatioID
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") { create() }
                        .disabled(!canCreate)
                        .fontWeight(.semibold)
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { focusedField = nil }
                }
            }
        }
    }

    private func create() {
        let title = productionTitle.trimmingCharacters(in: .whitespaces)
        // Resolve the individual lenses chosen — across the user's sets AND any
        // loose library lenses picked from the catalog (which aren't in a set).
        let chosenLenses = allLenses.filter { selectedLensIDs.contains($0.id) }
        // Keep the lens-set link too, for any set that contributed a lens.
        let chosenSetIDs = Set(lensSets.filter { set in
            set.lenses.contains { selectedLensIDs.contains($0.id) }
        }.map { $0.id })
        let chosenSets = lensSets.filter { chosenSetIDs.contains($0.id) }

        let p = Project(name: title,
                        lensSets: chosenSets,
                        selectedLenses: chosenLenses,
                        cinemaCameraID: cinemaCameraID,
                        aspectRatioID: aspectRatioID,
                        productionTitle: title,
                        productionCompany: productionCompany,
                        director: director, dp: dp)
        p.recordingFormatID = recordingFormatID
        p.defaultLUTID = defaultLUTID
        p.productionLogoData = productionLogoData
        context.insert(p)
        // Flush a name left typed in the add field but not committed with + / return,
        // so it isn't silently dropped when the sheet is saved.
        commitPendingLocation()
        for name in locations {
            let trimmed = name.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            let loc = ProjectLocation(name: trimmed)
            p.locations.append(loc)
            context.insert(loc)
        }
        try? context.save()
        CompanionSyncHub.shared.broadcast(project: p)
        dismiss()
        onCreate?(p)
    }

    /// Commits the name currently typed in the add-location field into `locations`
    /// (case-insensitive dedupe) and clears it. Called from both the + button and
    /// the field's return key so a typed name is never lost by forgetting to tap +.
    private func commitPendingLocation() {
        let n = newLocation.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { return }
        if !locations.contains(where: { $0.caseInsensitiveCompare(n) == .orderedSame }) {
            locations.append(n)
        }
        newLocation = ""
    }
}

// MARK: - Cinema camera picker (searchable, grouped by manufacturer)

/// Picks a camera from `CinemaLibrary` — the SAME source the viewfinder uses, so
/// the project's camera always matches the live camera list exactly.
struct CinemaCameraPicker: View {
    @Binding var selectedID: String
    @Binding var recordingFormatID: String
    /// Squeeze of the project's anamorphic lens(es); cameras with no matching mode
    /// are disabled (hard lock). 1.0 = spherical / unconstrained.
    var lensSqueeze: Double = 1.0
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    private var grouped: [(String, [CinemaCamera])] {
        let filtered = query.isEmpty ? CinemaLibrary.all : CinemaLibrary.all.filter {
            $0.name.localizedCaseInsensitiveContains(query) ||
            $0.manufacturer.localizedCaseInsensitiveContains(query)
        }
        return Dictionary(grouping: filtered, by: \.manufacturer)
            .sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
    }

    var body: some View {
        List {
            if lensSqueeze > 1.0 {
                Label(String(format: "Greyed cameras have no %.2g× anamorphic mode", lensSqueeze),
                      systemImage: "lock.fill")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }
            ForEach(grouped, id: \.0) { manufacturer, cameras in
                Section(manufacturer) {
                    ForEach(cameras) { cam in
                        let supported = AnamorphicEngine.cameraSupports(cam, squeeze: lensSqueeze)
                        Button {
                            selectedID = cam.id
                            // Seed an explicit compatible mode (the "Default" maps to
                            // formats[0], which may be spherical for an ana project).
                            recordingFormatID = lensSqueeze > 1.0
                                ? (AnamorphicEngine.bestFormat(camera: cam, squeeze: lensSqueeze, keeping: nil)?.id ?? "")
                                : ""
                            dismiss()
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(cam.name)
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundStyle(.primary)
                                    Text(String(format: "%.2f × %.2fmm · %d formats",
                                                cam.fullSensorWidthMM, cam.fullSensorHeightMM,
                                                cam.formats.count))
                                        .font(.system(size: 12).monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if selectedID == cam.id {
                                    Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                                }
                            }
                        }
                        .tint(.primary)
                        .disabled(!supported)
                        .opacity(supported ? 1 : 0.35)
                    }
                }
            }
        }
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                    prompt: "Search cameras")
        .navigationTitle("Camera")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Recording format picker

struct RecordingFormatPicker: View {
    let camera: CinemaCamera
    @Binding var selectedID: String
    /// Squeeze of the project's anamorphic lens(es). Only modes built for this
    /// squeeze are listed (hard lock). 1.0 = spherical / unconstrained.
    var lensSqueeze: Double = 1.0
    @Environment(\.dismiss) private var dismiss

    private var formats: [RecordingFormat] {
        AnamorphicEngine.compatibleFormats(camera: camera, squeeze: lensSqueeze)
    }

    var body: some View {
        List {
            if lensSqueeze > 1.0 {
                Label(String(format: "Showing %.2g× anamorphic modes", lensSqueeze),
                      systemImage: "lock.fill")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            } else {
                Button {
                    selectedID = ""; dismiss()
                } label: {
                    HStack {
                        Text("Default (\(camera.formats[0].name))").foregroundStyle(.primary)
                        Spacer()
                        if selectedID.isEmpty {
                            Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                        }
                    }
                }.tint(.primary)
            }
            ForEach(formats, id: \.id) { fmt in
                Button {
                    selectedID = fmt.id; dismiss()
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(fmt.name)
                                .font(.system(size: 15, weight: .semibold)).foregroundStyle(.primary)
                            Text(String(format: "%.2f × %.2fmm%@",
                                        fmt.activeWidthMM, fmt.activeHeightMM,
                                        fmt.isAnamorphic ? " · \(fmt.squeeze)× squeeze" : ""))
                                .font(.system(size: 12).monospacedDigit()).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if selectedID == fmt.id {
                            Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                        }
                    }
                }.tint(.primary)
            }
        }
        .navigationTitle(camera.name)
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Aspect ratio picker

/// Picks the framing aspect from the allowed ratios — a pushed list with checkmarks,
/// mirroring `RecordingFormatPicker` (instead of an inline wheel/menu).
struct AspectRatioPicker: View {
    let aspects: [AspectRatio]
    @Binding var selectedID: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            ForEach(aspects) { ratio in
                Button {
                    selectedID = ratio.id; dismiss()
                } label: {
                    HStack {
                        Text(ratio.name)
                            .font(.system(size: 15, weight: .semibold)).foregroundStyle(.primary)
                        Spacer()
                        if selectedID == ratio.id {
                            Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                        }
                    }
                }.tint(.primary)
            }
        }
        .navigationTitle("Aspect Ratio")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Lens selection (Library / Favorites tabs · checkmark picking)

/// Project lens picker. Two tabs mirroring the Lenses tab — **Library** (the full cinema
/// catalog + your custom sets) and **Favorites** (the sets you've hearted) — but with
/// selection checkmarks instead of hearts. Creating lenses and favoriting live in the
/// Lenses tab, not here; this screen only *picks* which lenses the project uses.
struct LensSelectionView: View {
    let lensSets: [LensSet]
    @Binding var selectedLensIDs: Set<UUID>
    /// "Done picking" — returns to the parent form (also collapses the family-detail level).
    var onDone: () -> Void = {}

    private enum Segment: String, CaseIterable, Identifiable {
        case library = "Library", favorites = "Favorites"
        var id: String { rawValue }
    }
    @State private var segment: Segment = .library

    private var customSets: [LensSet] { lensSets.filter(\.isCustom) }
    private var favoriteSets: [LensSet] {
        lensSets.filter { $0.isFavorite && !$0.lenses.isEmpty }
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("Segment", selection: $segment) {
                ForEach(Segment.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 6)

            if !selectedLensIDs.isEmpty {
                HStack {
                    Text("\(selectedLensIDs.count) lens\(selectedLensIDs.count == 1 ? "" : "es") selected")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                    Spacer()
                    Button("Clear All") { selectedLensIDs.removeAll() }
                        .font(.system(size: 13))
                }
                .padding(.horizontal, 20).padding(.bottom, 6)
            }

            switch segment {
            case .library:
                LensPickerLibrary(customSets: customSets, selectedLensIDs: $selectedLensIDs,
                                  onDone: onDone)
            case .favorites:
                LensPickerFavorites(favorites: favoriteSets, selectedLensIDs: $selectedLensIDs)
            }
        }
        .navigationTitle("Lenses")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button { onDone() } label: {
                    Image(systemName: "checkmark").fontWeight(.semibold)
                }
                .accessibilityLabel("Done picking lenses")
            }
        }
    }
}

// MARK: Library tab — full catalog + custom sets

private struct LensPickerLibrary: View {
    let customSets: [LensSet]
    @Binding var selectedLensIDs: Set<UUID>
    /// "Done picking" — pops the whole lens flow back to the form.
    var onDone: () -> Void = {}

    /// Every materialized `Lens` row — used to map a catalog focal (by name) to the
    /// concrete lens that selection tracks.
    @Query(sort: \Lens.focalLengthMM) private var allLenses: [Lens]
    @State private var query = ""
    @State private var selectedFamily: LensFamily? = nil

    private var filteredCustomSets: [LensSet] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return customSets }
        return customSets.filter { $0.name.lowercased().contains(q) }
    }

    private var grouped: [(String, [LensFamily])] {
        Dictionary(grouping: LensCatalog.families(matching: query), by: \.manufacturer)
            .sorted { $0.key < $1.key }
            .map { ($0.key, $0.value.sorted { $0.name < $1.name }) }
    }

    var body: some View {
        VStack(spacing: 0) {
            LensPickerSearchBar(text: $query, prompt: "Search lenses or makers…")
                .padding(.horizontal, 16).padding(.bottom, 6)
            List {
                if !filteredCustomSets.isEmpty {
                    Section("Custom Sets") {
                        ForEach(filteredCustomSets) { set in
                            LensPickerSetDisclosure(set: set, selectedLensIDs: $selectedLensIDs)
                        }
                    }
                }
                ForEach(grouped, id: \.0) { manufacturer, families in
                    Section(manufacturer) {
                        ForEach(families) { family in
                            Button { selectedFamily = family } label: {
                                LensPickerCatalogRow(family: family,
                                                     selectedCount: selectedCount(in: family))
                            }
                            .tint(.primary)
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
        }
        .navigationDestination(item: $selectedFamily) { family in
            LensPickerFamilyDetail(family: family, selectedLensIDs: $selectedLensIDs,
                                   onDone: onDone)
        }
    }

    /// How many of this family's focals are currently selected (matched by lens name).
    private func selectedCount(in family: LensFamily) -> Int {
        family.focals.reduce(0) { acc, focal in
            let name = lensPickerCatalogName(family: family, focal: focal)
            if let lens = allLenses.first(where: { $0.name == name }),
               selectedLensIDs.contains(lens.id) { return acc + 1 }
            return acc
        }
    }
}

// MARK: Favorites tab — hearted sets

private struct LensPickerFavorites: View {
    let favorites: [LensSet]
    @Binding var selectedLensIDs: Set<UUID>
    @State private var query = ""

    private var filtered: [LensSet] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return favorites }
        return favorites.filter {
            $0.name.lowercased().contains(q) ||
            ($0.lenses.first?.manufacturer.lowercased().contains(q) ?? false)
        }
    }
    private var customFavorites: [LensSet] { filtered.filter(\.isCustom) }
    private var catalogGrouped: [(String, [LensSet])] {
        Dictionary(grouping: filtered.filter { !$0.isCustom },
                   by: { $0.lenses.first?.manufacturer ?? "Other" })
            .sorted { $0.key < $1.key }
            .map { ($0.key, $0.value.sorted { $0.name < $1.name }) }
    }

    var body: some View {
        if favorites.isEmpty {
            ContentUnavailableView {
                Label("No Favorites Yet", systemImage: "heart")
            } description: {
                Text("In the Lenses tab, heart a whole set or individual lenses to pick them here.")
            }
        } else {
            VStack(spacing: 0) {
                LensPickerSearchBar(text: $query, prompt: "Search favorites…")
                    .padding(.horizontal, 16).padding(.bottom, 6)
                List {
                    if !customFavorites.isEmpty {
                        Section("Custom Sets") {
                            ForEach(customFavorites) {
                                LensPickerSetDisclosure(set: $0, selectedLensIDs: $selectedLensIDs)
                            }
                        }
                    }
                    ForEach(catalogGrouped, id: \.0) { manufacturer, sets in
                        Section(manufacturer) {
                            ForEach(sets) {
                                LensPickerSetDisclosure(set: $0, selectedLensIDs: $selectedLensIDs)
                            }
                        }
                    }
                }
                .listStyle(.insetGrouped)
            }
        }
    }
}

// MARK: Catalog family detail — per-focal checkmarks (select some or all)

private struct LensPickerFamilyDetail: View {
    let family: LensFamily
    @Binding var selectedLensIDs: Set<UUID>
    /// "Done picking" — pops the whole lens flow back to the form (the back arrow still
    /// returns to the family list so more lenses can be picked).
    var onDone: () -> Void = {}

    @Environment(\.modelContext) private var context
    @Query(sort: \Lens.focalLengthMM) private var allLenses: [Lens]

    private func name(_ focal: CatalogFocal) -> String {
        lensPickerCatalogName(family: family, focal: focal)
    }
    private func lens(for focal: CatalogFocal) -> Lens? {
        allLenses.first { $0.name == name(focal) }
    }
    private func isSelected(_ focal: CatalogFocal) -> Bool {
        if let l = lens(for: focal) { return selectedLensIDs.contains(l.id) }
        return false
    }
    private var allSelected: Bool { family.focals.allSatisfy { isSelected($0) } }

    var body: some View {
        List {
            Section {
                ForEach(family.focals) { focal in
                    Button { toggle(focal) } label: {
                        HStack(spacing: 10) {
                            Image(systemName: isSelected(focal) ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(isSelected(focal) ? Color.accentColor : .secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(focal.displayName)
                                    .font(.system(size: 14, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(.primary)
                                Text("ƒ\(String(format: "%.1f", focal.maxT))  ·  \(focal.closeFocusDisplay)")
                                    .font(.system(size: 11).monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if family.isAnamorphic { LensPickerAnaBadge() }
                        }
                    }
                    .tint(.primary)
                }
            } header: {
                HStack {
                    Text("Focal Lengths")
                    Spacer()
                    Button(allSelected ? "Deselect All" : "Select All") { toggleAll() }
                        .font(.system(size: 12, weight: .semibold))
                }
            }

            if !family.notes.isEmpty {
                Section("Notes") {
                    Text(family.notes).font(.system(size: 13)).foregroundStyle(.secondary)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(family.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button { onDone() } label: {
                    Image(systemName: "checkmark").fontWeight(.semibold)
                }
                .accessibilityLabel("Done picking lenses")
            }
        }
    }

    private func toggle(_ focal: CatalogFocal) {
        if let l = lens(for: focal) {
            if selectedLensIDs.contains(l.id) { selectedLensIDs.remove(l.id) }
            else { selectedLensIDs.insert(l.id) }
        } else {
            // First time this catalog focal is picked: materialize it as a Lens row,
            // then select it (matches the old Browse-Library behavior).
            let l = LensCatalog.makeLens(family: family, focal: focal)
            context.insert(l)
            selectedLensIDs.insert(l.id)
            try? context.save()
        }
    }
    private func toggleAll() {
        if allSelected {
            for focal in family.focals where isSelected(focal) {
                if let l = lens(for: focal) { selectedLensIDs.remove(l.id) }
            }
        } else {
            for focal in family.focals where !isSelected(focal) { toggle(focal) }
        }
    }
}

// MARK: Shared picker pieces

/// Builds the canonical lens name for a catalog focal — must match
/// `LensCatalog.makeLens(...).name` so selection state is consistent across tabs.
private func lensPickerCatalogName(family: LensFamily, focal: CatalogFocal) -> String {
    "\(family.name) \(focal.displayName)"
}

private func lensPickerFocalDetail(_ lens: Lens) -> String {
    if lens.isZoom, let w = lens.zoomWideEndMM, let t = lens.zoomTeleEndMM {
        return "\(Int(w))–\(Int(t))mm"
    }
    return "\(Int(lens.focalLengthMM))mm"
}

/// An expandable set whose lenses are individually checkable (select some or all).
private struct LensPickerSetDisclosure: View {
    let set: LensSet
    @Binding var selectedLensIDs: Set<UUID>
    @State private var expanded = false

    private var lenses: [Lens] { LensOrderStore.orderedLenses(for: set) }
    private var chosen: Int { lenses.filter { selectedLensIDs.contains($0.id) }.count }

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            Button(chosen == lenses.count && !lenses.isEmpty ? "Deselect All" : "Select All") {
                toggleAll()
            }
            .font(.system(size: 13))
            ForEach(lenses) { lens in
                LensPickerLensRow(lens: lens,
                                  isSelected: selectedLensIDs.contains(lens.id)) {
                    toggle(lens)
                }
            }
        } label: {
            HStack {
                Text(set.name).font(.system(size: 15, weight: .semibold)).foregroundStyle(.primary)
                Spacer()
                Text("\(chosen) / \(lenses.count)")
                    .font(.system(size: 13).monospacedDigit())
                    .foregroundStyle(chosen > 0 ? Color.accentColor : .secondary)
            }
        }
    }

    private func toggle(_ lens: Lens) {
        if selectedLensIDs.contains(lens.id) { selectedLensIDs.remove(lens.id) }
        else { selectedLensIDs.insert(lens.id) }
    }
    private func toggleAll() {
        let ids = lenses.map(\.id)
        if ids.allSatisfy({ selectedLensIDs.contains($0) }) {
            ids.forEach { selectedLensIDs.remove($0) }
        } else {
            ids.forEach { selectedLensIDs.insert($0) }
        }
    }
}

/// A single checkable lens row inside a set.
private struct LensPickerLensRow: View {
    let lens: Lens
    let isSelected: Bool
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            HStack {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                Image(systemName: lens.isZoom ? "arrow.left.and.right" : "circle.circle")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                Text(lens.name).foregroundStyle(.primary)
                if lens.isAnamorphic { LensPickerAnaBadge() }
                Spacer()
                Text(lensPickerFocalDetail(lens))
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .tint(.primary)
    }
}

/// A catalog-family row in the Library list: name, summary, selected-count, chevron.
private struct LensPickerCatalogRow: View {
    let family: LensFamily
    let selectedCount: Int

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(family.name).font(.system(size: 14, weight: .semibold)).foregroundStyle(.primary)
                    if family.isAnamorphic {
                        lensPickerBadge(String(format: "%.1f×", family.squeeze), .purple)
                    } else if family.isZoom {
                        lensPickerBadge("ZOOM", .orange)
                    }
                }
                Text("\(family.focals.count) \(family.focals.count == 1 ? "lens" : "lenses")  ·  \(family.mount)  ·  \(family.coverageDisplay)")
                    .font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary)
            }
            Spacer()
            if selectedCount > 0 {
                Text("\(selectedCount) / \(family.focals.count)")
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(Color.accentColor)
            }
            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .semibold)).foregroundStyle(.tertiary)
        }
    }
}

private struct LensPickerAnaBadge: View {
    var body: some View {
        Text("ana").font(.system(size: 9, weight: .semibold))
            .padding(.horizontal, 4).padding(.vertical, 1)
            .background(Color.secondary.opacity(0.2))
            .clipShape(Capsule())
            .foregroundStyle(.secondary)
    }
}

@ViewBuilder
private func lensPickerBadge(_ text: String, _ color: Color) -> some View {
    Text(text)
        .font(.system(size: 9, weight: .bold))
        .padding(.horizontal, 6).padding(.vertical, 2)
        .background(color.opacity(0.18))
        .foregroundStyle(color)
        .clipShape(Capsule())
}

/// Lightweight search field (.searchable renders unreliably nested under a segment picker).
private struct LensPickerSearchBar: View {
    @Binding var text: String
    let prompt: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14, weight: .semibold)).foregroundStyle(.secondary)
            TextField(prompt, text: $text)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(Color(.secondarySystemBackground),
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

// MARK: - Default look picker (None + bundled film/look LUTs + user imports)

/// Searchable LUT picker that binds a `LUTItem.id` (stored as the project's
/// `defaultLUTID`). "None" clears it. Film/look LUTs and user imports are split
/// into sections; the live viewfinder conforms each correctly via the pipeline.
struct DefaultLookPicker: View {
    @Binding var selectedID: String
    @Environment(\.dismiss) private var dismiss

    /// One-line summary for the row in the parent form. Empty / legacy-none resolves to
    /// the default look (the iPhone's standard colour) — there's no "None" anymore.
    static func summary(forID id: String) -> String {
        let trimmed = id.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty || trimmed == LUTLibrary.none.id || trimmed == LutCatalog.defaultLookID {
            return LutCatalog.defaultLookLabel
        }
        return LutCatalog.displayLabel(forID: trimmed)
    }

    var body: some View {
        // Same browser layout as the Luts tab + viewfinder picker; tapping commits the
        // project's default look (the live pipeline conforms each LUT correctly).
        LutBrowserView(
            title: "Default Look",
            titleMode: .inline,
            includeNone: true,
            committedID: selectedID,
            onSelect: { item in
                selectedID = item?.id ?? ""
                dismiss()
            },
            confirmToCommit: true
        )
    }
}
