//
//  LutBrowserView.swift
//  DirectorsViewfinder
//
//  Reusable LUT browser — the single layout shared by the Luts tab, the viewfinder's
//  LUT picker, and the project Default-Look picker. Split preview pane (the standardized
//  LogC3 test frame graded by `LutPreviewRenderer`) over a Library / User segmented list.
//
//  Modes:
//   • Browse-only  (`onSelect == nil`): tapping a row just updates the preview.
//   • Picker       (`onSelect != nil`): tapping a row commits the selection (and the
//     caller applies it — to the live pipeline, or a project's default look). An optional
//     "None" row and an optional `header` (e.g. the output-colour-space control) are
//     supported.
//

import SwiftUI
import UniformTypeIdentifiers

func dvDismissKeyboard() {
    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),
                                    to: nil, from: nil, for: nil)
}

/// Always-visible search field (matches the Lenses tab — `.searchable` doesn't render
/// reliably under a segmented control rather than at the navigation root).
struct LutSearchBar: View {
    @Binding var text: String
    let prompt: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color.dvMuted)
            TextField("", text: $text, prompt: Text(prompt).foregroundColor(Color.dvMuted))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .foregroundStyle(.white)
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(Color.dvMuted)
                }
                .buttonStyle(.borderless)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(Color.dvSurface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

struct LutBrowserView: View {
    private enum Segment: String, CaseIterable, Identifiable {
        case library = "Library"
        case user = "User"
        var id: String { rawValue }
    }

    let title: String
    var titleMode: NavigationBarItem.TitleDisplayMode = .large
    /// Show the default look ("Rec.709 (Default iPhone color)") pinned at the top, and
    /// select it by default — for the pickers (replaces the old "None / clean log" row).
    var includeNone: Bool = false
    /// The currently-committed selection id ("" = None). Seeds the preview + checkmark.
    var committedID: String = ""
    /// Called when a row is tapped (commit). nil → browse-only (preview only).
    var onSelect: ((LUTItem?) -> Void)? = nil
    /// Picker mode: require an explicit confirm (toolbar checkmark) to commit, so tapping
    /// a row only previews it. Default = commit immediately on tap (live viewfinder picker).
    var confirmToCommit: Bool = false
    /// Optional control rendered above the segmented control (e.g. output colour space).
    var header: AnyView? = nil

    @State private var segment: Segment = .library
    @State private var selectedID: String = ""
    @State private var previewImage: UIImage?
    @State private var showClean = false
    @State private var query = ""
    @State private var userLUTs: [LUTItem] = []
    @State private var showImporter = false
    @State private var importError: String?
    @State private var didInit = false
    // Import wizard: after picking a file we stage it + ask its input space before importing.
    @State private var pendingImportURL: URL?
    @State private var pendingImportName: String = ""
    @State private var importInput: LogInputSpace = .rec709

    private var allItems: [LUTItem] {
        LutCatalog.allLUTs + userLUTs + (LutCatalog.defaultLookItem.map { [$0] } ?? [])
    }
    private var selectedItem: LUTItem? {
        selectedID.isEmpty ? nil : allItems.first { $0.id == selectedID }
    }

    var body: some View {
        ZStack {
            Color.dvBg.ignoresSafeArea()
            GeometryReader { geo in
                if geo.size.width > geo.size.height {
                    landscapeLayout(width: geo.size.width)
                } else {
                    portraitLayout
                }
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(titleMode)
        .toolbarBackground(Color.dvBg, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) { Spacer(); Button("Done") { dvDismissKeyboard() } }
            if confirmToCommit {
                ToolbarItem(placement: .confirmationAction) {
                    Button { onSelect?(selectedItem) } label: {
                        Image(systemName: "checkmark").fontWeight(.semibold)
                    }
                    .accessibilityLabel("Confirm selection")
                }
            }
        }
        .onAppear {
            refreshUserLUTs()
            if !didInit {
                didInit = true
                if !committedID.isEmpty {
                    selectedID = committedID
                } else if includeNone {
                    // Empty selection → the default look (iPhone's standard colour).
                    selectedID = LutCatalog.defaultLookID
                } else {
                    selectedID = LutCatalog.allLUTs.first?.id ?? ""
                }
            }
            renderPreview()
        }
        .onChange(of: selectedID) { _, _ in showClean = false; renderPreview() }
        .onChange(of: showClean) { _, _ in renderPreview() }
        .fileImporter(isPresented: $showImporter,
                      allowedContentTypes: [UTType(filenameExtension: "cube") ?? .data],
                      allowsMultipleSelection: false,
                      onCompletion: handleImport)
        .sheet(isPresented: Binding(get: { pendingImportURL != nil },
                                    set: { if !$0 { pendingImportURL = nil } })) {
            importWizard
        }
    }

    // MARK: - Layouts

    /// Portrait (Luts tab / phone pickers): preview on top, list below.
    private var portraitLayout: some View {
        VStack(spacing: 0) {
            previewPane
                .padding(.horizontal, 16).padding(.top, 6).padding(.bottom, 8)
            listColumn
        }
    }

    /// Landscape (viewfinder): static filling preview on the left, scrolling list on the right.
    private func landscapeLayout(width: CGFloat) -> some View {
        HStack(spacing: 0) {
            fillingPreviewPane
                .frame(width: max(280, width * 0.42))
                .frame(maxHeight: .infinity)
                .clipped()
            Rectangle().fill(Color.white.opacity(0.08)).frame(width: 1)
            listColumn
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.dvBg)
        }
    }

    /// The list side, shared by both layouts: optional header, segmented control, and list.
    private var listColumn: some View {
        VStack(spacing: 0) {
            if let header {
                header.padding(.horizontal, 16).padding(.bottom, 6)
            }
            Picker("Segment", selection: $segment) {
                ForEach(Segment.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16).padding(.top, 6).padding(.bottom, 4)

            switch segment {
            case .library: librarySegment
            case .user:    userSegment
            }
        }
    }

    // MARK: - Import wizard

    /// Ordered input-space choices: display/creative first, then the log formats we can bake.
    private static let importChoices: [LogInputSpace] =
        [.rec709, .logC3, .cineon, .sLog3, .fLog2, .log3G10, .vLog]

    private var importWizard: some View {
        NavigationStack {
            Form {
                Section {
                    Text(pendingImportName).font(.headline)
                    Text("What kind of LUT is this? We auto-detected a guess — change it if you know better.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("LUT input") {
                    Picker("Input", selection: $importInput) {
                        ForEach(Self.importChoices, id: \.self) { space in
                            Text(space == .rec709 ? "Rec.709 / Creative (display)" : space.displayName).tag(space)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                    Text(importInput.importHint).font(.caption).foregroundStyle(.secondary)
                }
                Section {
                    Text(importInput == .rec709
                         ? "Applied directly to the iPhone's normal image."
                         : "Re-authored into a display look so it works on the iPhone camera.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Import LUT")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { pendingImportURL = nil }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Import") { confirmImport() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    // MARK: - Preview pane

    private var previewPane: some View {
        VStack(spacing: 6) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.black)
                if let previewImage {
                    Image(uiImage: previewImage)
                        .resizable().scaledToFill()
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                } else {
                    ProgressView().tint(.white)
                }
                if showClean && selectedItem != nil {
                    Text("ORIGINAL")
                        .font(.system(size: 10, weight: .bold)).kerning(1.0)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(.black.opacity(0.55), in: Capsule())
                        .padding(8)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }
            .aspectRatio(1280.0 / 540.0, contentMode: .fit)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
            .onTapGesture { if selectedItem != nil { showClean.toggle() } }

            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(selectedItem?.displayName ?? "No LUT")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white).lineLimit(1)
                    Text(captionSubtitle)
                        .font(.system(size: 11)).foregroundStyle(Color.dvMuted).lineLimit(1)
                }
                Spacer()
                if selectedItem != nil {
                    Text(showClean ? "Tap to apply" : "Tap to compare")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color.dvAmber)
                }
            }
        }
    }

    /// Landscape preview: the graded test frame fills the whole left column (cropped to
    /// remove letterbox/pillar bars), with the label + compare hint overlaid on a scrim.
    private var fillingPreviewPane: some View {
        ZStack {
            Color.black
            if let previewImage {
                Image(uiImage: previewImage)
                    .resizable().scaledToFill()
            } else {
                ProgressView().tint(.white)
            }

            if showClean && selectedItem != nil {
                Text("ORIGINAL")
                    .font(.system(size: 10, weight: .bold)).kerning(1.0)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(.black.opacity(0.55), in: Capsule())
                    .padding(12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }

            VStack(alignment: .leading, spacing: 1) {
                Text(selectedItem?.displayName ?? "No LUT")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white).lineLimit(1)
                Text(captionSubtitle)
                    .font(.system(size: 11)).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                if selectedItem != nil {
                    Text(showClean ? "Tap to apply" : "Tap to compare")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color.dvAmber).padding(.top, 2)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            .background(
                LinearGradient(colors: [.clear, .black.opacity(0.6)],
                               startPoint: .center, endPoint: .bottom)
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .allowsHitTesting(false)
            )
        }
        .clipped()
        .contentShape(Rectangle())
        .onTapGesture { if selectedItem != nil { showClean.toggle() } }
    }

    private var captionSubtitle: String {
        guard let item = selectedItem else { return "ARRI LogC3 test frame" }
        if showClean { return "Original — LogC3" }
        return Self.inputLabel(for: item)
    }

    /// Friendly description of the input the LUT receives.
    static func inputLabel(for item: LUTItem) -> String {
        if LutPreviewRenderer.isTransform(item.id) { return "Apple Log transform" }
        if LutCatalog.creativeLookIDs.contains(item.id) { return "Conformed to Rec.709" }
        let input = LUTInputClassifier.inputSpace(forFilename: item.id)
        return input == .logC3 ? "Native LogC3" : "Conformed to \(input.displayName)"
    }

    // MARK: - Library segment

    private var librarySegment: some View {
        VStack(spacing: 0) {
            LutSearchBar(text: $query, prompt: "Search LUTs, looks, categories…")
                .padding(.horizontal, 16).padding(.vertical, 6)

            List {
                if includeNone && query.isEmpty {
                    Section { defaultLookRow }
                }
                ForEach(LutCatalog.sections(matching: query)) { section in
                    Section(header: sectionHeader(section.category)) {
                        ForEach(section.luts) { lutRow($0) }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
        }
    }

    // MARK: - User segment

    private var userSegment: some View {
        List {
            Section {
                Button { showImporter = true } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "plus.circle.fill")
                            .font(.system(size: 20)).foregroundStyle(Color.dvAmber)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Import LUT")
                                .font(.system(size: 15, weight: .semibold)).foregroundStyle(.primary)
                            Text("Import a .cube from Files — preview it on the test frame")
                                .font(.system(size: 11)).foregroundStyle(Color.dvMuted)
                        }
                        Spacer()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).listRowBackground(Color.dvSurface)
            }
            if !userLUTs.isEmpty {
                Section("Imported LUTs") {
                    ForEach(userLUTs) { lutRow($0) }.onDelete(perform: deleteUserLUTs)
                }
            } else {
                Section {
                    Text("No imported LUTs yet. Bring in your own .cube grades to preview and use across the app.")
                        .font(.caption).foregroundStyle(Color.dvMuted)
                        .listRowBackground(Color.dvSurface)
                }
            }
            if let err = importError {
                Section {
                    Text("Import error: \(err)")
                        .font(.caption).foregroundStyle(.red).listRowBackground(Color.dvSurface)
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
    }

    // MARK: - Rows

    private func sectionHeader(_ title: String) -> some View {
        Text(title).font(.system(size: 11, weight: .semibold))
            .foregroundStyle(Color.dvMuted).kerning(1.0)
    }

    /// The default look pinned at the top: the iPhone's standard Rec.709 colour (no film look).
    @ViewBuilder private var defaultLookRow: some View {
        if let item = LutCatalog.defaultLookItem {
            let isSel = selectedID == item.id
            Button { commit(item) } label: {
                HStack(spacing: 12) {
                    Image(systemName: "iphone")
                        .font(.system(size: 18))
                        .foregroundStyle(isSel ? Color.dvAmber : Color.dvMuted).frame(width: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.displayName).font(.system(size: 15, weight: .semibold)).foregroundStyle(.primary)
                        Text("iPhone's standard color — no film look").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if isSel { Image(systemName: "checkmark").font(.system(size: 14, weight: .semibold)).foregroundStyle(Color.dvAmber) }
                }
                .padding(.vertical, 2)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).listRowBackground(Color.dvSurface)
        }
    }

    private func lutRow(_ item: LUTItem) -> some View {
        let isSel = selectedID == item.id
        return Button { commit(item) } label: {
            HStack(spacing: 12) {
                Image(systemName: "camera.filters")
                    .font(.system(size: 18))
                    .foregroundStyle(isSel ? Color.dvAmber : Color.dvMuted).frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.displayName)
                        .font(.system(size: 15, weight: .semibold)).foregroundStyle(.primary).lineLimit(1)
                    Text(Self.inputLabel(for: item))
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Spacer()
                if isSel { Image(systemName: "checkmark").font(.system(size: 14, weight: .semibold)).foregroundStyle(Color.dvAmber) }
            }
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).listRowBackground(Color.dvSurface)
    }

    /// Selects (previews) and, unless `confirmToCommit`, commits via `onSelect`.
    /// In confirm mode the tap only updates the preview; the toolbar checkmark commits.
    private func commit(_ item: LUTItem?) {
        selectedID = item?.id ?? ""
        if !confirmToCommit { onSelect?(item) }
    }

    // MARK: - Preview rendering + user LUTs

    private func renderPreview() {
        let item = showClean ? nil : selectedItem
        Task.detached(priority: .userInitiated) {
            let img = LutPreviewRenderer.preview(for: item)
            await MainActor.run { previewImage = img }
        }
    }

    private func refreshUserLUTs() {
        userLUTs = LUTLibrary.all().filter { $0.isUserImported }
    }

    private func handleImport(_ result: Result<[URL], Error>) {
        switch result {
        case .failure(let err): importError = err.localizedDescription
        case .success(let urls):
            guard let url = urls.first else { return }
            // Stage the file into a temp copy WHILE the security scope is open, so the wizard
            // (async user interaction) can read it afterward without the scope.
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let temp = FileManager.default.temporaryDirectory.appendingPathComponent(url.lastPathComponent)
            try? FileManager.default.removeItem(at: temp)
            do { try FileManager.default.copyItem(at: url, to: temp) }
            catch { importError = "Could not read \(url.lastPathComponent)."; return }

            pendingImportURL = temp
            pendingImportName = url.deletingPathExtension().lastPathComponent
            importInput = LUTInputClassifier.detectInput(fileURL: temp) ?? .rec709
            importError = nil
        }
    }

    private func confirmImport() {
        guard let temp = pendingImportURL else { return }
        defer { pendingImportURL = nil; try? FileManager.default.removeItem(at: temp) }
        if let item = LUTLibrary.importLUT(from: temp, input: importInput) {
            refreshUserLUTs()
            commit(item)
            segment = .user
            importError = nil
        } else {
            importError = "Could not import \(temp.lastPathComponent) — must be a 3D .cube file."
        }
    }

    private func deleteUserLUTs(at offsets: IndexSet) {
        let toDelete = offsets.map { userLUTs[$0] }
        for item in toDelete {
            try? FileManager.default.removeItem(at: item.url)
            if selectedID == item.id { selectedID = includeNone ? "" : (LutCatalog.allLUTs.first?.id ?? "") }
        }
        userLUTs.remove(atOffsets: offsets)
        LUTLibrary.invalidateAll()   // userLUTDir changed — force a rescan

    }
}
