//
//  LensesView.swift
//  DirectorsViewfinder
//
//  The single "Lenses" tab. Two segments:
//   • Library   — browse the bundled cinema catalog + the user's custom sets.
//   • Favorites — the sets (or partial sets) the user has hearted, used by projects
//                 and the viewfinder.
//
//  Favoriting is heart-based: heart a whole set, or heart individual lenses within it.
//  A catalog family's favorite is materialized as a `LensSet` (catalogFamilyID set,
//  isFavorite = true) containing only the hearted focals — so a partial favorite is just
//  a set with fewer lenses. The Favorites segment mirrors the Library layout, showing
//  each favorited set with only its hearted lenses.
//

import SwiftUI
import SwiftData

// MARK: - Keyboard helper

private func hideKeyboard() {
    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),
                                    to: nil, from: nil, for: nil)
}

enum HeartState { case none, partial, full }

// MARK: - Search bar

/// Always-visible search field. `.searchable` doesn't render reliably here because the
/// List is nested under a segmented control rather than being the navigation root.
private struct LensSearchBar: View {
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

// MARK: - Root container

struct LensesView: View {
    private enum Segment: String, CaseIterable, Identifiable {
        case library = "Library"
        case favorites = "Favorites"
        var id: String { rawValue }
    }

    @State private var segment: Segment = .library

    var body: some View {
        NavigationStack {
            ZStack {
                Color.dvBg.ignoresSafeArea()
                VStack(spacing: 0) {
                    Picker("Segment", selection: $segment) {
                        ForEach(Segment.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 4)

                    switch segment {
                    case .library:   LensLibrarySegment()
                    case .favorites: LensFavoritesSegment()
                    }
                }
            }
            .navigationTitle("Lenses")
            .navigationBarTitleDisplayMode(.large)
            .toolbarBackground(Color.dvBg, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
        }
        .preferredColorScheme(.dark)
    }
}

// MARK: - Favorite store helpers (operate on materialized LensSets)

enum LensFavoriteStore {

    static func favoriteSet(for familyID: String, in sets: [LensSet]) -> LensSet? {
        let canonicalID = LensCatalog.canonicalFamilyID(familyID)
        return sets.first { set in
            guard let storedID = set.catalogFamilyID else { return false }
            return LensCatalog.canonicalFamilyID(storedID) == canonicalID
        }
    }

    static func heartState(for family: LensFamily, in sets: [LensSet]) -> HeartState {
        guard let s = favoriteSet(for: family.id, in: sets), !s.lenses.isEmpty else { return .none }
        return s.lenses.count >= family.focals.count ? .full : .partial
    }

    static func isFocalHearted(_ focal: CatalogFocal, family: LensFamily, in sets: [LensSet]) -> Bool {
        guard let s = favoriteSet(for: family.id, in: sets) else { return false }
        let name = LensCatalog.makeLens(family: family, focal: focal).name
        return s.lenses.contains { $0.name == name }
    }

    /// Heart / un-heart a single focal, creating or removing the family's set as needed.
    static func toggleFocal(_ focal: CatalogFocal, family: LensFamily,
                            sets: [LensSet], context: ModelContext) {
        let name = LensCatalog.makeLens(family: family, focal: focal).name
        if let set = favoriteSet(for: family.id, in: sets) {
            if let existing = set.lenses.first(where: { $0.name == name }) {
                set.lenses.removeAll { $0.id == existing.id }
                context.delete(existing)
                if set.lenses.isEmpty { context.delete(set) }
            } else {
                let lens = LensCatalog.makeLens(family: family, focal: focal)
                context.insert(lens)
                set.lenses.append(lens)
            }
        } else {
            let set = LensSet(name: family.name, isFavorite: true, catalogFamilyID: family.id)
            let lens = LensCatalog.makeLens(family: family, focal: focal)
            context.insert(lens)
            set.lenses.append(lens)
            context.insert(set)
        }
        try? context.save()
    }

    /// Heart the whole family (all focals) or un-heart it entirely.
    static func toggleWholeFamily(_ family: LensFamily, sets: [LensSet], context: ModelContext) {
        if heartState(for: family, in: sets) == .full {
            if let set = favoriteSet(for: family.id, in: sets) {
                for lens in set.lenses { context.delete(lens) }
                context.delete(set)
            }
        } else {
            let set = favoriteSet(for: family.id, in: sets)
                ?? {
                    let s = LensSet(name: family.name, isFavorite: true, catalogFamilyID: family.id)
                    context.insert(s)
                    return s
                }()
            for focal in family.focals {
                let name = LensCatalog.makeLens(family: family, focal: focal).name
                if !set.lenses.contains(where: { $0.name == name }) {
                    let lens = LensCatalog.makeLens(family: family, focal: focal)
                    context.insert(lens)
                    set.lenses.append(lens)
                }
            }
        }
        try? context.save()
    }
}

// MARK: - Library segment

private struct LensLibrarySegment: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \LensSet.createdAt, order: .reverse) private var allSets: [LensSet]

    @State private var query = ""
    @State private var typeFilter: String? = nil
    @State private var eraFilter: String? = nil
    @State private var showFilters = false
    @State private var selectedFamily: LensFamily? = nil
    @State private var editingSet: LensSet? = nil

    private var customSets: [LensSet] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        return allSets.filter { $0.isCustom }
            .filter { q.isEmpty || $0.name.lowercased().contains(q) }
    }

    private var filteredFamilies: [LensFamily] {
        var list = LensCatalog.families(matching: query)
        if let t = typeFilter { list = list.filter { $0.type == t } }
        if let e = eraFilter  { list = list.filter { $0.era  == e } }
        return list
    }

    private var grouped: [(String, [LensFamily])] {
        Dictionary(grouping: filteredFamilies, by: \.manufacturer)
            .sorted { $0.key < $1.key }
            .map { ($0.key, $0.value.sorted { $0.name < $1.name }) }
    }

    var body: some View {
        VStack(spacing: 0) {
        HStack(spacing: 10) {
            LensSearchBar(text: $query, prompt: "Search lenses, makers, productions…")
            Button { showFilters = true } label: {
                Image(systemName: typeFilter != nil || eraFilter != nil
                      ? "line.3.horizontal.decrease.circle.fill"
                      : "line.3.horizontal.decrease.circle")
                    .font(.system(size: 22))
                    .foregroundStyle(typeFilter != nil || eraFilter != nil ? Color.dvAmber : .white)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .padding(.bottom, 6)
        List {
            // ── Custom sets ───────────────────────────────────────────
            Section {
                ForEach(customSets) { set in
                    SetSummaryRow(name: set.name,
                                  focals: LensOrderStore.orderedLenses(for: set).map(\.focalLengthMM),
                                  heart: set.isFavorite ? .full : .none) {
                        set.isFavorite.toggle(); try? context.save()
                    } onTap: { editingSet = set }
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            context.delete(set); try? context.save()
                        } label: { Label("Delete", systemImage: "trash") }
                    }
                    .listRowBackground(Color.dvSurface)
                }

                Button { createCustomSet() } label: {
                    Label("New Custom Set", systemImage: "plus.circle.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color.dvAmber)
                }
                .listRowBackground(Color.dvSurface)
            } header: {
                Text("Custom Sets")
            } footer: {
                if customSets.isEmpty && query.isEmpty {
                    Text("Build your own set with custom lenses — set focal length, image circle, and squeeze.")
                        .font(.caption2)
                }
            }

            // ── Active filter chips ───────────────────────────────────
            if typeFilter != nil || eraFilter != nil {
                Section {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            if let t = typeFilter { filterChip(t.capitalized) { typeFilter = nil } }
                            if let e = eraFilter  { filterChip(e.capitalized) { eraFilter = nil } }
                        }
                    }
                }
                .listRowBackground(Color.dvBg)
            }

            // ── Cinema catalog ────────────────────────────────────────
            ForEach(grouped, id: \.0) { manufacturer, families in
                Section(header: Text(manufacturer)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.dvMuted)
                    .kerning(1.0)
                ) {
                    ForEach(families) { family in
                        let state = LensFavoriteStore.heartState(for: family, in: allSets)
                        HStack(spacing: 8) {
                            Button { selectedFamily = family } label: {
                                CatalogFamilyRow(family: family)
                            }
                            .buttonStyle(.plain)
                            heartButton(state) {
                                LensFavoriteStore.toggleWholeFamily(family, sets: allSets, context: context)
                            }
                        }
                        .listRowBackground(Color.dvSurface)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        }
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { hideKeyboard() }
            }
        }
        .sheet(isPresented: $showFilters) {
            FilterSheet(typeFilter: $typeFilter, eraFilter: $eraFilter)
        }
        .navigationDestination(item: $selectedFamily) { family in
            CatalogFamilyDetailView(family: family)
        }
        .navigationDestination(item: $editingSet) { set in
            LensSetEditor(lensSet: set)
        }
    }

    private func createCustomSet() {
        let set = LensSet(name: "New Lens Set")
        context.insert(set)
        try? context.save()
        editingSet = set
    }

    private func filterChip(_ label: String, onRemove: @escaping () -> Void) -> some View {
        HStack(spacing: 4) {
            Text(label).font(.system(size: 12, weight: .semibold))
            Button { onRemove() } label: {
                Image(systemName: "xmark").font(.system(size: 10, weight: .bold))
            }
        }
        .foregroundStyle(.black)
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(Color.dvAmber)
        .clipShape(Capsule())
    }
}

// MARK: - Favorites segment (mirrors the Library layout)

private struct LensFavoritesSegment: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \LensSet.createdAt, order: .reverse) private var allSets: [LensSet]

    @State private var query = ""
    @State private var selectedFamily: LensFamily? = nil
    @State private var editingSet: LensSet? = nil

    private var favorites: [LensSet] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        return allSets.filter { $0.isFavorite && !$0.lenses.isEmpty }
            .filter { q.isEmpty || $0.name.lowercased().contains(q)
                      || ($0.lenses.first?.manufacturer.lowercased().contains(q) ?? false) }
    }

    /// Whether any favorites exist at all (ignoring the search query), so the search bar
    /// only appears when there's something to search.
    private var hasAnyFavorites: Bool {
        allSets.contains { $0.isFavorite && !$0.lenses.isEmpty }
    }

    private var customFavorites: [LensSet] { favorites.filter { $0.isCustom } }

    private var catalogGrouped: [(String, [LensSet])] {
        let catalog = favorites.filter { !$0.isCustom }
        return Dictionary(grouping: catalog, by: { $0.lenses.first?.manufacturer ?? "Other" })
            .sorted { $0.key < $1.key }
            .map { ($0.key, $0.value.sorted { $0.name < $1.name }) }
    }

    var body: some View {
        VStack(spacing: 0) {
        if hasAnyFavorites {
            LensSearchBar(text: $query, prompt: "Search favorites…")
                .padding(.horizontal, 16)
                .padding(.top, 4)
                .padding(.bottom, 6)
        }
        Group {
            if favorites.isEmpty {
                if query.isEmpty {
                    DVEmptyState(
                        icon: "heart",
                        title: "No Favorites Yet",
                        subtitle: "In the Library tab, heart a whole lens set\nor individual lenses to add them here."
                    )
                } else {
                    DVEmptyState(icon: "magnifyingglass", title: "No Matches",
                                 subtitle: "No favorited sets match \u{201C}\(query)\u{201D}.")
                }
            } else {
                List {
                    if !customFavorites.isEmpty {
                        Section("Custom Sets") {
                            ForEach(customFavorites) { set in
                                SetSummaryRow(name: set.name,
                                              focals: LensOrderStore.orderedLenses(for: set).map(\.focalLengthMM),
                                              heart: .full) {
                                    set.isFavorite = false; try? context.save()
                                } onTap: { editingSet = set }
                                .listRowBackground(Color.dvSurface)
                            }
                        }
                    }

                    ForEach(catalogGrouped, id: \.0) { manufacturer, sets in
                        Section(header: Text(manufacturer)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Color.dvMuted)
                            .kerning(1.0)
                        ) {
                            ForEach(sets) { set in
                                SetSummaryRow(name: set.name,
                                              focals: LensOrderStore.orderedLenses(for: set).map(\.focalLengthMM),
                                              heart: .full) {
                                    unfavoriteCatalog(set)
                                } onTap: { openCatalog(set) }
                                .listRowBackground(Color.dvSurface)
                            }
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .scrollContentBackground(.hidden)
            }
        }
        }
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { hideKeyboard() }
            }
        }
        .navigationDestination(item: $selectedFamily) { family in
            CatalogFamilyDetailView(family: family)
        }
        .navigationDestination(item: $editingSet) { set in
            LensSetEditor(lensSet: set)
        }
    }

    /// Tapping a catalog favorite opens the family so the user can adjust hearted focals;
    /// if the family is no longer in the catalog, fall back to the set editor.
    private func openCatalog(_ set: LensSet) {
        if let id = set.catalogFamilyID,
           let family = LensCatalog.family(id: id) {
            selectedFamily = family
        } else {
            editingSet = set
        }
    }

    private func unfavoriteCatalog(_ set: LensSet) {
        for lens in set.lenses { context.delete(lens) }
        context.delete(set)
        try? context.save()
    }
}

// MARK: - Catalog family detail — per-lens hearts

/// Lists a family's focal lengths, each with a heart, plus a whole-set heart in the header.
/// Used by both Library (browse) and Favorites (adjust a favorited set).
private struct CatalogFamilyDetailView: View {
    let family: LensFamily

    @Environment(\.modelContext) private var context
    @Query(sort: \LensSet.createdAt, order: .reverse) private var allSets: [LensSet]

    private var state: HeartState { LensFavoriteStore.heartState(for: family, in: allSets) }

    var body: some View {
        ZStack {
            Color.dvBg.ignoresSafeArea()
            List {
                Section {
                    ForEach(family.focals) { focal in
                        let hearted = LensFavoriteStore.isFocalHearted(focal, family: family, in: allSets)
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(focal.displayName)
                                    .font(.system(size: 14, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(.white)
                                Text("ƒ\(String(format: "%.1f", focal.maxT))  ·  \(focal.closeFocusDisplay)")
                                    .font(.system(size: 11).monospacedDigit())
                                    .foregroundStyle(Color.dvMuted)
                            }
                            Spacer()
                            heartButton(hearted ? .full : .none) {
                                LensFavoriteStore.toggleFocal(focal, family: family,
                                                              sets: allSets, context: context)
                            }
                        }
                        .padding(.vertical, 2)
                        .listRowBackground(Color.dvSurface)
                    }
                } header: {
                    HStack {
                        Text("Focal Lengths")
                        Spacer()
                        Button {
                            LensFavoriteStore.toggleWholeFamily(family, sets: allSets, context: context)
                        } label: {
                            Label(state == .full ? "Unfavorite All" : "Favorite All",
                                  systemImage: state == .full ? "heart.slash" : "heart.fill")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(Color.dvAmber)
                        }
                    }
                }

                if !family.notes.isEmpty {
                    Section("Notes") {
                        Text(family.notes).font(.system(size: 13)).foregroundStyle(Color.dvMuted)
                            .listRowBackground(Color.dvSurface)
                        if let source = family.source {
                            Link(destination: source) {
                                Label(family.verifiedAt.map { "Verified \($0)" } ?? "Manufacturer source",
                                      systemImage: "checkmark.seal")
                            }
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Color.dvAmber)
                            .listRowBackground(Color.dvSurface)
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
        }
        .navigationTitle(family.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Color.dvBg, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
    }
}

// MARK: - Shared row + heart

/// A row summarizing a set (name + focal summary) with a tappable body and a trailing heart.
private struct SetSummaryRow: View {
    let name: String
    let focals: [Double]
    let heart: HeartState
    let onHeart: () -> Void
    let onTap: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            Button(action: onTap) {
                HStack(spacing: 14) {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.dvAmber.opacity(0.15))
                        .frame(width: 44, height: 44)
                        .overlay(
                            Image(systemName: "camera.aperture")
                                .font(.system(size: 18, weight: .light))
                                .foregroundStyle(Color.dvAmber)
                        )
                    VStack(alignment: .leading, spacing: 4) {
                        Text(name)
                            .font(.system(.headline, weight: .semibold))
                            .foregroundStyle(.white)
                        Text(focals.isEmpty
                             ? "No lenses"
                             : focals.map { "\(Int($0))mm" }.joined(separator: "  ·  "))
                            .font(.system(size: 11, weight: .medium).monospacedDigit())
                            .foregroundStyle(Color.dvMuted)
                            .lineLimit(1)
                    }
                    Spacer()
                }
            }
            .buttonStyle(.plain)
            heartButton(heart, action: onHeart)
        }
        .padding(.vertical, 6)
    }
}

/// A catalog-family row for the Library browse list.
private struct CatalogFamilyRow: View {
    let family: LensFamily

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(family.name)
                        .font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                    if family.isAnamorphic {
                        badge(String(format: "%.1f×", family.squeeze), .purple)
                    } else if family.isZoom {
                        badge("ZOOM", .orange)
                    }
                    badge(family.coverage, .blue)
                    if let status = family.releaseStatus, status != "current" {
                        badge(status.uppercased(), status == "announced" ? .cyan : .gray)
                    }
                }
                Group {
                    if family.isZoom {
                        let ranges = family.focals.compactMap { $0.label }.joined(separator: "  ·  ")
                        Text("\(ranges.isEmpty ? "\(family.focals.count) lenses" : ranges)  ·  \(family.mount)  ·  \(family.coverageDisplay)")
                    } else {
                        Text("\(family.focals.count) \(family.focals.count == 1 ? "lens" : "lenses")  ·  \(family.mount)  ·  \(family.coverageDisplay)")
                    }
                }
                .font(.system(size: 11).monospacedDigit()).foregroundStyle(Color.dvMuted)
            }
            Spacer()
        }
        .padding(.vertical, 4)
    }

    private func badge(_ text: String, _ color: Color) -> some View {
        Text(text)
            .font(.system(size: 9, weight: .bold))
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(color.opacity(0.18))
            .foregroundStyle(color)
            .clipShape(Capsule())
    }
}

// MARK: - Heart button

private func heartButton(_ state: HeartState, action: @escaping () -> Void) -> some View {
    Button(action: action) {
        Image(systemName: state == .full ? "heart.fill"
                        : state == .partial ? "heart.lefthalf.filled"
                        : "heart")
            .font(.system(size: 18))
            .foregroundStyle(state == .none ? Color.dvMuted : Color.dvAmber)
            .frame(width: 44, height: 44)        // comfortable tap target
            .contentShape(Rectangle())
    }
    .buttonStyle(.borderless)
}
