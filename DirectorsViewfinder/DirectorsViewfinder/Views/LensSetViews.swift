//
//  LensSetViews.swift
//  DirectorsViewfinder
//

import SwiftUI
import SwiftData

// MARK: - List

struct LensSetListView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \LensSet.createdAt, order: .reverse) private var sets: [LensSet]
    @State private var showingNew = false
    @State private var selectedSet: LensSet?

    var body: some View {
        ZStack {
            Color.dvBg.ignoresSafeArea()

            if sets.isEmpty {
                DVEmptyState(
                    icon: "camera.aperture",
                    title: "No Lens Sets",
                    subtitle: "Tap + to build your first lens set\nfrom the cinema catalog."
                )
            } else {
                ScrollView {
                    LazyVStack(spacing: 12) {
                        ForEach(sets) { set in
                            Button { selectedSet = set } label: {
                                LensSetCard(lensSet: set)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                }
            }
        }
        .navigationTitle("Lens Sets")
        .navigationBarTitleDisplayMode(.large)
        .toolbarBackground(Color.dvBg, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { showingNew = true } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Color.dvAmber)
                }
            }
        }
        .sheet(isPresented: $showingNew) { NewLensSetSheet() }
        .sheet(item: $selectedSet) { set in
            NavigationStack { LensSetEditor(lensSet: set) }
        }
    }
}

// MARK: - Card

private struct LensSetCard: View {
    let lensSet: LensSet

    private var displayFocals: [Double] {
        // Respect user-defined order if saved, else sort by focal length.
        let ordered = LensOrderStore.orderedLenses(for: lensSet)
        return ordered.map(\.focalLengthMM)
    }

    var body: some View {
        HStack(spacing: 16) {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.dvAmber.opacity(0.15))
                .frame(width: 48, height: 48)
                .overlay(
                    Image(systemName: "camera.aperture")
                        .font(.system(size: 20, weight: .light))
                        .foregroundStyle(Color.dvAmber)
                )

            VStack(alignment: .leading, spacing: 5) {
                Text(lensSet.name)
                    .font(.system(.headline, weight: .semibold))
                    .foregroundStyle(.white)

                if displayFocals.isEmpty {
                    Text("No lenses yet")
                        .font(.system(size: 12))
                        .foregroundStyle(Color.dvMuted)
                } else {
                    Text(displayFocals.map { "\(Int($0))mm" }.joined(separator: "  ·  "))
                        .font(.system(size: 12, weight: .medium).monospacedDigit())
                        .foregroundStyle(Color.dvMuted)
                        .lineLimit(1)
                }
            }

            Spacer()

            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.dvMuted)
        }
        .padding(16)
        .dvCard()
    }
}

// MARK: - Order store (UserDefaults, no model migration needed)

enum LensOrderStore {
    private static func key(for setID: UUID) -> String { "lensOrder_\(setID.uuidString)" }

    /// Saves the current display order (list of Lens UUIDs) for a set.
    static func save(order: [UUID], for setID: UUID) {
        let strings = order.map(\.uuidString)
        UserDefaults.standard.set(strings, forKey: key(for: setID))
    }

    /// Returns lenses in the saved display order; falls back to focal-length sort.
    static func orderedLenses(for lensSet: LensSet) -> [Lens] {
        guard let saved = UserDefaults.standard.stringArray(forKey: key(for: lensSet.id)) else {
            return lensSet.lenses.sorted { $0.focalLengthMM < $1.focalLengthMM }
        }
        // Map saved UUIDs back to Lens objects (filter out any that were deleted).
        let byID = Dictionary(uniqueKeysWithValues: lensSet.lenses.map { ($0.id.uuidString, $0) })
        var ordered = saved.compactMap { byID[$0] }
        // Append any lenses not yet in the saved order (newly added).
        let orderedIDs = Set(saved)
        let extras = lensSet.lenses
            .filter { !orderedIDs.contains($0.id.uuidString) }
            .sorted { $0.focalLengthMM < $1.focalLengthMM }
        ordered += extras
        return ordered
    }
}

// MARK: - New lens set sheet

struct NewLensSetSheet: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""

    var body: some View {
        NavigationStack {
            Form { TextField("Lens set name", text: $name).textInputAutocapitalization(.words) }
                .navigationTitle("New Lens Set")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Create") {
                            context.insert(LensSet(name: name))
                            try? context.save(); dismiss()
                        }.disabled(name.isEmpty)
                    }
                }
        }
    }
}

// MARK: - Editor

struct LensSetEditor: View {
    @Bindable var lensSet: LensSet
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss

    @State private var showCustomLens = false
    @State private var showCatalog = false
    @State private var isEditingName = false
    @State private var draftName = ""

    /// The ordered lens list — source of truth for the List.
    /// Persisted to UserDefaults on every move/delete.
    @State private var orderedLenses: [Lens] = []

    var body: some View {
        List {
            // ── Name row ──────────────────────────────────────────────
            Section {
                if isEditingName {
                    HStack {
                        TextField("Set name", text: $draftName)
                            .textInputAutocapitalization(.words)
                            .font(.system(.body, weight: .semibold))
                        Spacer()
                        Button("Done") {
                            lensSet.name = draftName
                            try? context.save()
                            isEditingName = false
                        }
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color.dvAmber)
                    }
                } else {
                    HStack {
                        Text(lensSet.name)
                            .font(.system(.body, weight: .semibold))
                        Spacer()
                        Button {
                            draftName = lensSet.name
                            isEditingName = true
                        } label: {
                            Image(systemName: "pencil")
                                .font(.system(size: 13))
                                .foregroundStyle(Color.dvAmber)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            // ── Lenses ────────────────────────────────────────────────
            Section {
                if orderedLenses.isEmpty {
                    Text("Empty — add lenses from the catalog")
                        .foregroundStyle(.secondary)
                }
                ForEach(orderedLenses) { lens in
                    LensRow(lens: lens)
                }
                .onDelete(perform: deleteLenses)
                .onMove(perform: moveLenses)
            } header: {
                HStack {
                    Text("Lenses (\(lensSet.lenses.count))")
                    Spacer()
                    if !orderedLenses.isEmpty {
                        Text("Hold to reorder")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .environment(\.editMode, .constant(.active))   // always show drag handles
        .navigationTitle(lensSet.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button { showCatalog = true } label: {
                        Label("Browse Lens Catalog", systemImage: "books.vertical")
                    }
                    Button { showCustomLens = true } label: {
                        Label("Add Custom Lens", systemImage: "plus")
                    }
                    Divider()
                    Button { duplicateSet() } label: {
                        Label("Duplicate Set", systemImage: "doc.on.doc")
                    }
                } label: { Label("Add", systemImage: "ellipsis.circle") }
            }
            ToolbarItem(placement: .cancellationAction) {
                Button("Done") { dismiss() }
            }
        }
        .sheet(isPresented: $showCatalog) {
            LensCatalogBrowser { lenses in addFromCatalog(lenses) }
        }
        .sheet(isPresented: $showCustomLens) {
            LensEditSheet(lens: nil) { lens in
                context.insert(lens)
                lensSet.lenses.append(lens)
                orderedLenses.append(lens)
                persistOrder()
                try? context.save()
            }
        }
        .onAppear {
            orderedLenses = LensOrderStore.orderedLenses(for: lensSet)
        }
    }

    // MARK: - Actions

    private func deleteLenses(_ offsets: IndexSet) {
        let toRemove = offsets.map { orderedLenses[$0] }
        orderedLenses.remove(atOffsets: offsets)
        lensSet.lenses.removeAll { lens in toRemove.contains { $0.id == lens.id } }
        persistOrder()
        try? context.save()
    }

    private func moveLenses(_ source: IndexSet, _ destination: Int) {
        orderedLenses.move(fromOffsets: source, toOffset: destination)
        persistOrder()
    }

    private func persistOrder() {
        LensOrderStore.save(order: orderedLenses.map(\.id), for: lensSet.id)
    }

    private func addFromCatalog(_ lenses: [Lens]) {
        for lens in lenses where !lensSet.lenses.contains(where: { $0.name == lens.name }) {
            context.insert(lens)
            lensSet.lenses.append(lens)
            orderedLenses.append(lens)
        }
        persistOrder()
        try? context.save()
    }

    private func duplicateSet() {
        let copy = LensSet(name: "\(lensSet.name) Copy", lenses: lensSet.lenses)
        context.insert(copy)
        try? context.save()
        // Copy the display order too
        LensOrderStore.save(order: orderedLenses.map(\.id), for: copy.id)
    }
}

// MARK: - Lens row

struct LensRow: View {
    let lens: Lens
    var body: some View {
        HStack(spacing: 12) {
            Text("\(Int(lens.focalLengthMM))")
                .font(.system(size: 15, weight: .bold).monospacedDigit())
                .foregroundStyle(Color.dvAmber)
            + Text("mm")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color.dvAmber.opacity(0.7))

            VStack(alignment: .leading, spacing: 2) {
                Text(lens.name)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Text("ƒ\(String(format: "%.1f", lens.maxAperture))")
                    if lens.isAnamorphic {
                        Text("· \(String(format: "%.1f", lens.anamorphicSqueeze))×")
                    }
                    Text("· \(lens.mount)")
                }
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(Color.dvMuted)
            }
        }
        .padding(.vertical, 4)
    }
}

