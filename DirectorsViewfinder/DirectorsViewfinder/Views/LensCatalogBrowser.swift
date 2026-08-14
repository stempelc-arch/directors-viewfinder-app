//
//  LensCatalogBrowser.swift
//  DirectorsViewfinder
//
//  Full cinema lens catalog browser with search, filters, and per-lens spec sheets.
//

import SwiftUI
import SwiftData

// MARK: - Browser root

struct LensCatalogBrowser: View {
    /// Called with lenses the user picked, ready to add to a set.
    /// If nil, browser is in reference-only mode (no add button).
    var onAdd: (([Lens]) -> Void)?

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var typeFilter: String? = nil   // nil = all
    @State private var eraFilter: String? = nil
    @State private var showFilters = false

    private var filtered: [LensFamily] {
        var list = LensCatalog.families(matching: query)
        if let t = typeFilter { list = list.filter { $0.type == t } }
        if let e = eraFilter  { list = list.filter { $0.era  == e } }
        return list
    }

    private var grouped: [(String, [LensFamily])] {
        let dict = Dictionary(grouping: filtered, by: \.manufacturer)
        return dict.sorted { $0.key < $1.key }.map { ($0.key, $0.value.sorted { $0.name < $1.name }) }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color.dvBg.ignoresSafeArea()

                if filtered.isEmpty {
                    DVEmptyState(icon: "camera.filters", title: "No Results",
                                 subtitle: "Try a different search or filter.")
                } else {
                    List {
                        // Filter chips
                        if typeFilter != nil || eraFilter != nil {
                            Section {
                                activeFilterChips
                            }
                            .listRowBackground(Color.dvBg)
                        }

                        ForEach(grouped, id: \.0) { manufacturer, families in
                            Section(header: Text(manufacturer)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(Color.dvMuted)
                                .kerning(1.0)
                            ) {
                                ForEach(families) { family in
                                    if let onAdd {
                                        NavigationLink {
                                            FocalPickerView(family: family) { lenses in
                                                onAdd(lenses); dismiss()
                                            }
                                        } label: {
                                            FamilyRow(family: family)
                                        }
                                        .listRowBackground(Color.dvSurface)
                                    } else {
                                        NavigationLink {
                                            LensFamilyDetailView(family: family)
                                        } label: {
                                            FamilyRow(family: family)
                                        }
                                        .listRowBackground(Color.dvSurface)
                                    }
                                }
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                    .scrollContentBackground(.hidden)
                }
            }
            .navigationTitle("Lens Library")
            .navigationBarTitleDisplayMode(.large)
            .toolbarBackground(Color.dvBg, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .searchable(text: $query, prompt: "Search lenses, makers, productions…")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showFilters = true } label: {
                        Image(systemName: typeFilter != nil || eraFilter != nil
                              ? "line.3.horizontal.decrease.circle.fill"
                              : "line.3.horizontal.decrease.circle")
                        .foregroundStyle(typeFilter != nil || eraFilter != nil ? Color.dvAmber : .white)
                    }
                }
                if onAdd != nil {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }
                    }
                }
            }
            .sheet(isPresented: $showFilters) {
                FilterSheet(typeFilter: $typeFilter, eraFilter: $eraFilter)
            }
        }
        .preferredColorScheme(.dark)
    }

    private var activeFilterChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if let t = typeFilter {
                    chip(t.capitalized) { typeFilter = nil }
                }
                if let e = eraFilter {
                    chip(e.capitalized) { eraFilter = nil }
                }
            }
        }
    }

    private func chip(_ label: String, onRemove: @escaping () -> Void) -> some View {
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

// MARK: - Family row

private struct FamilyRow: View {
    let family: LensFamily

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(family.name)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                    if family.isAnamorphic {
                        badge(String(format: "%.1f×", family.squeeze), .purple)
                    } else if family.isZoom {
                        badge("ZOOM", .orange)
                    }
                    badge(family.coverage, .blue)
                    if let era = family.era {
                        badge(era.uppercased(), eraColor(era))
                    }
                    if let status = family.releaseStatus, status != "current" {
                        badge(status.uppercased(), status == "announced" ? .cyan : .gray)
                    }
                }
                Text("\(family.focals.count) \(family.focals.count == 1 ? "lens" : "lenses")  ·  \(family.mount)  ·  \(family.coverageDisplay)")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(Color.dvMuted)

                if let rc = family.renderingCharacter {
                    Text(rc.capitalized)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color.dvAmber.opacity(0.8))
                }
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

    private func eraColor(_ era: String) -> Color {
        switch era {
        case "vintage": return .orange
        case "classic": return .yellow
        default: return .green
        }
    }
}

// MARK: - Lens family detail (reference view)

struct LensFamilyDetailView: View {
    let family: LensFamily
    @State private var selectedFocal: CatalogFocal?

    var body: some View {
        ZStack {
            Color.dvBg.ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    // Header card
                    headerCard

                    // Focal list
                    VStack(alignment: .leading, spacing: 8) {
                        DVSectionHeader(title: "Focal Lengths")
                        ForEach(family.focals) { focal in
                            Button { selectedFocal = focal } label: {
                                FocalSpecRow(focal: focal, family: family)
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    // Notable productions
                    if let prods = family.notableProductions, !prods.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            DVSectionHeader(title: "Notable Productions")
                            FlowLayout(items: prods) { prod in
                                Text(prod)
                                    .font(.system(size: 12, weight: .medium))
                                    .padding(.horizontal, 10).padding(.vertical, 5)
                                    .background(Color.dvSurface)
                                    .foregroundStyle(.white)
                                    .clipShape(Capsule())
                            }
                        }
                    }

                    // Rental houses
                    if let houses = family.rentalHouses, !houses.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            DVSectionHeader(title: "Available At")
                            Text(houses.joined(separator: "  ·  "))
                                .font(.system(size: 12))
                                .foregroundStyle(Color.dvMuted)
                        }
                    }
                }
                .padding(16)
            }
        }
        .navigationTitle(family.name)
        .navigationBarTitleDisplayMode(.large)
        .toolbarBackground(Color.dvBg, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .sheet(item: $selectedFocal) { focal in
            FocalDetailSheet(focal: focal, family: family)
        }
    }

    private var headerCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(family.manufacturer)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.dvAmber)
                Spacer()
                Text(family.eraDisplay)
                    .font(.system(size: 12))
                    .foregroundStyle(Color.dvMuted)
            }

            Text(family.notes)
                .font(.system(size: 14))
                .foregroundStyle(.white.opacity(0.85))
                .fixedSize(horizontal: false, vertical: true)

            if let source = family.source {
                Link(destination: source) {
                    Label(family.verifiedAt.map { "Verified \($0)" } ?? "Manufacturer source",
                          systemImage: "checkmark.seal")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.dvAmber)
                }
            }

            Divider().background(Color.dvDivider)

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                specCell("Mount", family.mount)
                specCell("Coverage", family.coverageDisplay)
                specCell("Type", family.type.capitalized)
                if family.isAnamorphic {
                    specCell("Squeeze", String(format: "%.1f×", family.squeeze))
                }
                if let rc = family.renderingCharacter {
                    specCell("Character", rc.capitalized)
                }
                if let bk = family.bokehCharacter {
                    specCell("Bokeh", bk.capitalized)
                }
                if let ca = family.chromaticAberration {
                    specCell("Chr. Aberr.", ca.capitalized)
                }
                if let vig = family.vignetting {
                    specCell("Vignetting", vig.capitalized)
                }
                if let status = family.releaseStatus {
                    specCell("Status", status.capitalized)
                }
            }
        }
        .padding(16)
        .dvCard()
    }

    private func specCell(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Color.dvMuted)
                .kerning(0.5)
            Text(value)
                .font(.system(size: 13, weight: .semibold).monospacedDigit())
                .foregroundStyle(.white)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Focal spec row (in family detail)

private struct FocalSpecRow: View {
    let focal: CatalogFocal
    let family: LensFamily
    @EnvironmentObject private var units: UnitsManager

    var body: some View {
        HStack(spacing: 12) {
            // Focal length
            Text("\(Int(focal.mm))")
                .font(.system(size: 18, weight: .bold).monospacedDigit())
                .foregroundStyle(Color.dvAmber)
                + Text("mm")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color.dvAmber.opacity(0.7))

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 10) {
                    Text("T\(String(format: "%.1f", focal.maxT))")
                        .font(.system(size: 13, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.white)
                    if let cf = focal.closeFocusM {
                        Text(units.formatCloseFocus(metres: cf))
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(Color.dvMuted)
                    }
                    if let w = focal.weightKg {
                        Text(units.formatWeight(w))
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(Color.dvMuted)
                    }
                }
                if let coating = focal.coating {
                    Text(coating)
                        .font(.system(size: 11))
                        .foregroundStyle(Color.dvMuted)
                }
            }

            Spacer()

            Image(systemName: "info.circle")
                .font(.system(size: 14))
                .foregroundStyle(Color.dvMuted)
        }
        .padding(14)
        .dvCard()
    }
}

// MARK: - Focal detail sheet

struct FocalDetailSheet: View {
    let focal: CatalogFocal
    let family: LensFamily
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ZStack {
                Color.dvBg.ignoresSafeArea()
                ScrollView {
                    VStack(spacing: 16) {
                        // Hero
                        VStack(spacing: 4) {
                            Text("\(Int(focal.mm))mm")
                                .font(.system(size: 48, weight: .bold).monospacedDigit())
                                .foregroundStyle(Color.dvAmber)
                            Text(family.name)
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(.white)
                            Text(family.manufacturer)
                                .font(.system(size: 13))
                                .foregroundStyle(Color.dvMuted)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 24)

                        // Spec grid
                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                            specCard("T-STOP", "T\(String(format: "%.1f", focal.maxT))")
                            specCard("MIN T", focal.minT.map { "T\(String(format: "%.0f", $0))" } ?? "—")
                            specCard("CLOSE FOCUS", focal.closeFocusDisplay)
                            specCard("IMAGE CIRCLE", focal.imageCircleMM.map { String(format: "%.1fmm", $0) } ?? "—")
                            specCard("WEIGHT", focal.weightDisplay)
                            specCard("LENGTH", focal.lengthDisplay)
                            specCard("FRONT DIA.", focal.frontDiameterDisplay)
                            specCard("FILTER SIZE", focal.filterSizeMM.map { String(format: "%.0fmm", $0) } ?? "—")
                            specCard("IRIS", focal.iris ?? "—")
                            specCard("COATING", focal.coating ?? "—")
                            specCard("DISTORTION", focal.distortion?.capitalized ?? "—")
                            if family.isAnamorphic {
                                specCard("FLARES", focal.anamorphicFlares == true ? (focal.flarePredominantColor ?? "Yes") : "Minimal")
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                    .padding(.bottom, 32)
                }
            }
            .navigationTitle("\(Int(focal.mm))mm")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Color.dvBg, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func specCard(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label)
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(Color.dvMuted)
                .kerning(0.8)
            Text(value)
                .font(.system(size: 15, weight: .semibold).monospacedDigit())
                .foregroundStyle(.white)
                .minimumScaleFactor(0.7)
                .lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .dvCard()
    }
}

// MARK: - Focal picker (add to set mode)

struct FocalPickerView: View {
    let family: LensFamily
    let onConfirm: ([Lens]) -> Void
    @State private var selected = Set<String>()

    var body: some View {
        ZStack {
            Color.dvBg.ignoresSafeArea()
            List {
                Section {
                    Text(family.notes)
                        .font(.system(size: 13))
                        .foregroundStyle(Color.dvMuted)
                }
                .listRowBackground(Color.dvSurface)

                Section("Select focal lengths") {
                    ForEach(family.focals) { focal in
                        Button {
                            if selected.contains(focal.id) { selected.remove(focal.id) }
                            else { selected.insert(focal.id) }
                        } label: {
                            HStack {
                                FocalSpecRow(focal: focal, family: family)
                                Spacer()
                                Image(systemName: selected.contains(focal.id)
                                      ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(selected.contains(focal.id) ? Color.dvAmber : Color.dvMuted)
                                .font(.system(size: 20))
                            }
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(Color.dvSurface)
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
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    if selected.count == family.focals.count { selected.removeAll() }
                    else { selected = Set(family.focals.map(\.id)) }
                } label: {
                    Text(selected.count == family.focals.count ? "Deselect All" : "Select All")
                        .font(.system(size: 13, weight: .semibold))
                }
                .foregroundStyle(Color.dvAmber)
            }
            ToolbarItem(placement: .bottomBar) {
                Button {
                    let lenses = family.focals
                        .filter { selected.contains($0.id) }
                        .map { LensCatalog.makeLens(family: family, focal: $0) }
                    onConfirm(lenses)
                } label: {
                    Text(selected.isEmpty ? "Select lenses to add" : "Add \(selected.count) lens\(selected.count == 1 ? "" : "es")")
                        .font(.system(size: 16, weight: .semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(Color.dvAmber)
                .disabled(selected.isEmpty)
            }
        }
    }
}

// MARK: - Filter sheet

struct FilterSheet: View {
    @Binding var typeFilter: String?
    @Binding var eraFilter: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Lens Type") {
                    filterRow("All Types", nil, $typeFilter)
                    filterRow("Spherical",  "spherical",  $typeFilter)
                    filterRow("Anamorphic", "anamorphic", $typeFilter)
                    filterRow("Zoom",       "zoom",       $typeFilter)
                }
                Section("Era") {
                    filterRow("All Eras", nil,       $eraFilter)
                    filterRow("Modern",   "modern",   $eraFilter)
                    filterRow("Classic",  "classic",  $eraFilter)
                    filterRow("Vintage",  "vintage",  $eraFilter)
                }
            }
            .navigationTitle("Filter")
            .navigationBarTitleDisplayMode(.inline)
            .preferredColorScheme(.dark)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .cancellationAction) {
                    Button("Clear") { typeFilter = nil; eraFilter = nil }
                        .foregroundStyle(Color.dvAmber)
                }
            }
        }
    }

    private func filterRow(_ label: String, _ value: String?, _ binding: Binding<String?>) -> some View {
        Button {
            binding.wrappedValue = value
        } label: {
            HStack {
                Text(label).foregroundStyle(.primary)
                Spacer()
                if binding.wrappedValue == value {
                    Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                }
            }
        }
    }
}

// MARK: - Flow layout helper

private struct FlowLayout<Item: Hashable, Content: View>: View {
    let items: [Item]
    let content: (Item) -> Content

    var body: some View {
        // Simple wrapping — SwiftUI ViewThatFits handles actual layout
        return VStack(alignment: .leading, spacing: 8) {
            ForEach(0..<(items.count + 3) / 4, id: \.self) { rowIdx in
                HStack(spacing: 8) {
                    ForEach(Array(items.enumerated().filter { $0.offset / 4 == rowIdx }.map(\.element)), id: \.self) { item in
                        content(item)
                    }
                }
            }
        }
    }
}
