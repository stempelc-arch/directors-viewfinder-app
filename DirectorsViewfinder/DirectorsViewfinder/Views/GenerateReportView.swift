//
//  GenerateReportView.swift
//  DirectorsViewfinder
//

import SwiftUI
import SwiftData
import UIKit

struct GenerateReportView: View {
    let project: Project
    @Environment(\.dismiss) private var dismiss
    @State private var selectionMode: SelectionMode = .all
    @State private var selectedCaptureIDs = Set<UUID>()
    // Layout is fixed (landscape, one shot per page) — no longer user options.
    @State private var isGenerating = false
    @State private var pdfURL: URL?
    @State private var showShareSheet = false

    // Layer visibility for PDF composition
    @State private var layerState = LayerState()
    /// Watermark each report still with the production logo (only offered when the
    /// project actually has a logo).
    @State private var logoWatermark = false

    private var hasLogo: Bool { project.productionLogoData != nil }

    private var stillCaptures: [Capture] {
        project.captures.filter { $0.kind == "still" }
            .sorted { $0.createdAt > $1.createdAt }
    }

    private var selectedCaptures: [Capture] {
        switch selectionMode {
        case .all:
            return stillCaptures
        case .selected:
            return stillCaptures.filter { selectedCaptureIDs.contains($0.id) }
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    // MARK: Selection Mode
                    Section {
                        Picker("Captures to include", selection: $selectionMode) {
                            Text("All captures").tag(SelectionMode.all)
                            Text("Selected").tag(SelectionMode.selected)
                        }
                        .pickerStyle(.segmented)
                        .onChange(of: selectionMode) { _, _ in syncCapturedOverlayToggles() }
                    } header: {
                        Text("Step 1: Select Captures").font(.headline)
                    }

                    // MARK: Capture Grid
                    if selectionMode == .selected {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 90), spacing: 8)], spacing: 8) {
                            ForEach(stillCaptures) { cap in
                                SelectableCaptureThumb(
                                    capture: cap,
                                    isSelected: selectedCaptureIDs.contains(cap.id),
                                    action: { toggleCapture(cap) }
                                )
                            }
                        }
                    }

                    // MARK: Image Layers / Scopes
                    // (Layout is fixed: landscape, one shot per page.)
                    Section {
                        if hasSelectedFrameGuides {
                            Toggle("Frame Lines", isOn: $layerState.frameGuidesVisible)
                        }
                        HStack(spacing: 10) {
                            if hasSelectedSunOverlay {
                                overlayPictogramButton(
                                    icon: selectedCaptures.first(where: { $0.sunOverlayFilename != nil })?.skyBody == "moon" ? "moon.fill" : "sun.max.fill",
                                    active: layerState.sunMoonVisible
                                ) {
                                    layerState.sunMoonVisible.toggle()
                                }
                            }
                            if hasSelectedStandInOverlay {
                                overlayPictogramButton(icon: "person.fill", active: layerState.standInVisible) {
                                    layerState.standInVisible.toggle()
                                }
                            }
                        }
                        if hasSelectedMovement {
                            Toggle("Camera Movement", isOn: $layerState.movementVisible)
                        }
                        if hasLogo {
                            Toggle("Logo Watermark", isOn: $logoWatermark)
                        }
                    } header: {
                        Text("Step 2: Image Overlays").font(.headline)
                    } footer: {
                        Text(hasLogo
                             ? "Frame lines, sun finder, stand-in, and the movement diagram burn onto the image when enabled. Logo watermark places the production logo, scaled and semi-transparent, over each still. Video scopes (histogram / waveform / vectorscope) always render in a row below the image."
                             : "Frame lines, sun finder, stand-in, and the movement diagram burn onto the image when enabled. Video scopes (histogram / waveform / vectorscope) always render in a row below the image.")
                            .font(.caption)
                    }

                    // MARK: Summary
                    HStack(spacing: 12) {
                        Image(systemName: "doc.fill")
                            .font(.title3)
                            .foregroundStyle(.blue)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Report Summary").font(.subheadline).fontWeight(.semibold)
                            Text("\(selectedCaptures.count) capture\(selectedCaptures.count == 1 ? "" : "s") · portrait · 1 per page")
                                .font(.caption).foregroundStyle(.secondary)
                            let enabledLayers = layerState.enabledLayerNames
                            if !enabledLayers.isEmpty {
                                Text("Layers: \(enabledLayers.joined(separator: ", "))")
                                    .font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
                    .background(Color.blue.opacity(0.1))
                    .cornerRadius(10)

                    Spacer()
                }
                .padding()
            }
            .navigationTitle("Generate Report")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isGenerating {
                        ProgressView()
                    } else {
                        Button("Generate") {
                            generateReport()
                        }
                        .disabled(selectedCaptures.isEmpty)
                    }
                }
            }
        }
        .onAppear { syncCapturedOverlayToggles() }
        .sheet(isPresented: $showShareSheet) {
            if let url = pdfURL {
                ShareSheet(items: [url])
            }
        }
    }

    private func toggleCapture(_ capture: Capture) {
        if selectedCaptureIDs.contains(capture.id) {
            selectedCaptureIDs.remove(capture.id)
        } else {
            selectedCaptureIDs.insert(capture.id)
        }
        syncCapturedOverlayToggles()
    }

    private var hasSelectedSunOverlay: Bool {
        selectedCaptures.contains { $0.sunOverlayFilename != nil }
    }

    private var hasSelectedFrameGuides: Bool {
        selectedCaptures.contains { !$0.frameGuideIDs.isEmpty }
    }

    private var hasSelectedStandInOverlay: Bool {
        selectedCaptures.contains { $0.standInFilename != nil }
    }

    private var hasSelectedMovement: Bool {
        selectedCaptures.contains { $0.cameraMovementValue != nil }
    }

    private func syncCapturedOverlayToggles() {
        layerState.frameGuidesVisible = hasSelectedFrameGuides
        layerState.sunMoonVisible = hasSelectedSunOverlay
        layerState.standInVisible = hasSelectedStandInOverlay
        layerState.movementVisible = hasSelectedMovement
    }

    private func overlayPictogramButton(icon: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(active ? Color.dvAmber : .secondary)
                .frame(width: 44, height: 36)
                .background(Color.white.opacity(0.08))
                .clipShape(Capsule())
                .overlay(Capsule().stroke(Color.white.opacity(0.14), lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    private func generateReport() {
        isGenerating = true

        let captures = selectedCaptures
        let projectSnapshot = project
        let layers = layerState  // Capture on main thread before detaching
        let watermark = logoWatermark

        Task.detached(priority: .userInitiated) {
            // Pre-render the satellite shadow/sky maps (async MapKit) before the
            // synchronous PDF pass so the report's right column can draw them.
            let skyMaps = await PDFReporter.prerenderSkyMaps(for: captures)

            // Layout fixed: portrait, one shot per page (full-width image on top,
            // metadata below).
            let config = PDFReportConfig(
                project: projectSnapshot,
                captures: captures,
                orientation: .portrait,
                capturesPerPage: 1,
                layerState: layers,
                logoWatermark: watermark,
                skyMaps: skyMaps
            )

            let url = PDFReporter.generate(config: config)

            await MainActor.run {
                isGenerating = false
                if let url = url {
                    pdfURL = url
                    showShareSheet = true
                }
            }
        }
    }
}

// MARK: - Supporting Types

enum SelectionMode {
    case all
    case selected
}

enum ReportOrientation {
    case portrait
    case landscape

    var displayName: String {
        switch self {
        case .portrait: return "Portrait"
        case .landscape: return "Landscape"
        }
    }
}

struct PDFReportConfig {
    let project: Project
    let captures: [Capture]
    let orientation: ReportOrientation
    let capturesPerPage: Int
    let layerState: LayerState
    /// Watermark each report still with the project's production logo (centered,
    /// scaled to fit, semi-transparent). Only meaningful when the project has a logo.
    var logoWatermark: Bool = false
    /// Layer option: apply each capture's stored LUT grade non-destructively
    /// when rendering. Defaults to true; a report can be generated ungraded.
    var applyGrade: Bool = true
    /// Pre-rendered satellite shadow/sky maps keyed by capture id. MapKit's
    /// `MKMapSnapshotter` is async, so these must be built BEFORE the synchronous
    /// PDF pass (see `PDFReporter.prerenderSkyMaps`). Empty when offline / no GPS.
    var skyMaps: [PersistentIdentifier: UIImage] = [:]
}

// MARK: - Selectable Capture Thumb

struct SelectableCaptureThumb: View {
    let capture: Capture
    let isSelected: Bool
    let action: () -> Void
    @State private var image: UIImage?

    var body: some View {
        Button(action: action) {
            ZStack(alignment: .topTrailing) {
                if let img = image {
                    Image(uiImage: img).resizable().scaledToFill()
                        .frame(width: 90, height: 60).clipped().cornerRadius(6)
                } else {
                    RoundedRectangle(cornerRadius: 6).fill(.gray.opacity(0.3))
                        .frame(width: 90, height: 60)
                        .overlay(Image(systemName: "photo"))
                }

                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.white)
                        .background(Circle().fill(.blue).frame(width: 24, height: 24))
                        .padding(4)
                }
            }
        }
        .buttonStyle(.plain)
        .task(id: capture.id) {
            let req = CaptureRenderer.thumbRequest(for: capture)
            image = await CaptureRenderer.ThumbnailLoader.shared.load(req, maxDimension: 180)
        }
    }
}
