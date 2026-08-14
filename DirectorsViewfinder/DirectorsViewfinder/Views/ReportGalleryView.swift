//
//  ReportGalleryView.swift
//  DirectorsViewfinder
//
//  Gallery/report view for project captures with layer composition,
//  toggleable overlays (scopes, frame guides, sun/moon, stand-in),
//  and high-resolution export to PDF and Photos.
//

import SwiftUI
import SwiftData
import CoreLocation
import ImageIO

struct ReportGalleryView: View {
    let project: Project
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var units: UnitsManager
    @StateObject private var standInLibrary = StandInLibrary.shared

    @State private var selectedCapture: Capture?
    @State private var layerState = LayerState()
    @State private var renderedImage: UIImage?
    @State private var compositeImage: UIImage?
    @State private var isExporting = false
    @State private var showExportOptions = false
    @State private var showStandInPicker = false
    @State private var showMetadataConfig = false
    @State private var exportMessage = ""
    @State private var showExportAlert = false

    private var stills: [Capture] {
        project.captures.filter { $0.kind == "still" }.sorted { $0.createdAt < $1.createdAt }
    }

    private var selectedOrFirst: Capture? {
        selectedCapture ?? stills.first
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // Main image display
                if let capture = selectedOrFirst {
                    ZStack(alignment: .bottomTrailing) {
                        if let image = compositeImage ?? renderedImage {
                            Image(uiImage: image)
                                .resizable()
                                .scaledToFit()
                                .frame(maxHeight: .infinity)
                                .background(Color.black)
                        } else {
                            ProgressView()
                                .tint(.white)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .background(Color.black)
                        }

                        // Layer controls badge
                        layerControlsBadge
                            .padding(12)
                    }
                    .onAppear {
                        selectedCapture = capture
                        syncCapturedOverlayToggles(for: capture)
                        recomposeImage()
                    }
                } else {
                    VStack {
                        Image(systemName: "photo.fill")
                            .font(.system(size: 48))
                            .foregroundStyle(.gray)
                        Text("No captures in project")
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxHeight: .infinity)
                    .background(Color.black)
                }

                // Divider
                Divider().background(Color.gray.opacity(0.3))

                // Controls panel
                ScrollView(.vertical, showsIndicators: true) {
                    VStack(spacing: 16) {
                        // Capture carousel
                        if !stills.isEmpty {
                            captureCarousel
                        }

                        Divider().opacity(0.3)

                        // Layer toggles
                        layerToggles
                    }
                    .padding()
                }
            }
            .navigationTitle("Report & Gallery")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(action: { showExportOptions = true }) {
                        if isExporting {
                            ProgressView()
                        } else {
                            Image(systemName: "square.and.arrow.up")
                        }
                    }
                    .disabled(isExporting || selectedOrFirst == nil)
                }
            }
            .confirmationDialog("Export", isPresented: $showExportOptions, titleVisibility: .visible) {
                Button("To Photos — Current Frame") {
                    exportToPhotos()
                }
                Button("To Photos — With All Layers") {
                    exportToPhotos(includeAllLayers: true)
                }
                Button("PDF — This Page") {
                    exportToPDF(singlePage: true)
                }
                Button("PDF — Full Project") {
                    exportToPDF(singlePage: false)
                }
                Button("Cancel", role: .cancel) {}
            }
            .alert("Export", isPresented: $showExportAlert) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(exportMessage)
            }
        }
    }

    // MARK: - Subviews

    private var captureCarousel: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Captures").font(.subheadline).bold().padding(.horizontal)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(stills) { capture in
                        CaptureCarouselItem(
                            capture: capture,
                            isSelected: selectedCapture?.id == capture.id,
                            onTap: {
                                selectedCapture = capture
                                syncCapturedOverlayToggles(for: capture)
                                recomposeImage()
                            }
                        )
                    }
                }
                .padding(.horizontal)
            }
        }
    }

    private var layerToggles: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Layers").font(.subheadline).bold()

            // Scopes
            Toggle(isOn: $layerState.scopesVisible) {
                Label("Scopes Overlay", systemImage: "waveform.path.ecg")
            }
            .onChange(of: layerState.scopesVisible) { _, _ in recomposeImage() }

            if layerState.scopesVisible {
                scopeOptions
            }

            Divider().opacity(0.3)

            // Frame guides
            Toggle(isOn: $layerState.frameGuidesVisible) {
                Label("Frame Guides", systemImage: "square.grid.2x2")
            }
            .onChange(of: layerState.frameGuidesVisible) { _, _ in recomposeImage() }

            if layerState.frameGuidesVisible {
                frameGuideOptions
            }

            if selectedOrFirst?.sunOverlayFilename != nil {
                Divider().opacity(0.3)

                overlayPictogramButton(
                    icon: selectedOrFirst?.skyBody == "moon" ? "moon.fill" : "sun.max.fill",
                    active: layerState.sunMoonVisible
                ) {
                    layerState.sunMoonVisible.toggle()
                    recomposeImage()
                }
            }

            if selectedOrFirst?.standInFilename != nil {
                Divider().opacity(0.3)

                overlayPictogramButton(icon: "person.fill", active: layerState.standInVisible) {
                    layerState.standInVisible.toggle()
                    recomposeImage()
                }
            }

            if selectedOrFirst?.cameraMovementValue != nil {
                Divider().opacity(0.3)

                overlayPictogramButton(icon: "arrow.up.and.down.and.arrow.left.and.right",
                                       active: layerState.movementVisible) {
                    layerState.movementVisible.toggle()
                    recomposeImage()
                }
            }

            Divider().opacity(0.3)

            // Metadata
            Toggle(isOn: $layerState.metadataVisible) {
                Label("Metadata Overlay", systemImage: "info.circle.fill")
            }
            .onChange(of: layerState.metadataVisible) { _, _ in recomposeImage() }

            if layerState.metadataVisible {
                metadataOptions
            }
        }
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

    private var scopeOptions: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Scope Type", selection: $layerState.scopeMode) {
                Text("Histogram").tag("histogram")
                Text("Waveform").tag("waveform")
                Text("Vectorscope").tag("vectorscope")
            }
            .pickerStyle(.segmented)
            .onChange(of: layerState.scopeMode) { _, _ in recomposeImage() }

            Picker("Position", selection: $layerState.scopePosition) {
                Text("Top Left").tag("topLeft")
                Text("Top Right").tag("topRight")
                Text("Bottom Left").tag("bottomLeft")
                Text("Bottom Right").tag("bottomRight")
            }
            .pickerStyle(.segmented)
            .onChange(of: layerState.scopePosition) { _, _ in recomposeImage() }

            HStack {
                Text("Opacity")
                Slider(value: $layerState.scopeOpacity, in: 0...1, step: 0.1)
                Text(String(format: "%.0f%%", layerState.scopeOpacity * 100))
                    .font(.caption).monospacedDigit()
            }
            .onChange(of: layerState.scopeOpacity) { _, _ in recomposeImage() }
        }
        .padding(.vertical, 8)
    }

    private var frameGuideOptions: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Guide Type", selection: $layerState.frameGuideMode) {
                Text("Safe Area").tag("safe")
                Text("Rule of Thirds").tag("ruleOfThirds")
                Text("Center Spot").tag("centerSpot")
                Text("Grid").tag("grid")
            }
            .pickerStyle(.segmented)
            .onChange(of: layerState.frameGuideMode) { _, _ in recomposeImage() }

            HStack {
                Text("Opacity")
                Slider(value: $layerState.frameGuideOpacity, in: 0...1, step: 0.1)
                Text(String(format: "%.0f%%", layerState.frameGuideOpacity * 100))
                    .font(.caption).monospacedDigit()
            }
            .onChange(of: layerState.frameGuideOpacity) { _, _ in recomposeImage() }
        }
        .padding(.vertical, 8)
    }

    private var sunMoonOptions: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Opacity")
                Slider(value: $layerState.sunMoonOpacity, in: 0...1, step: 0.1)
                Text(String(format: "%.0f%%", layerState.sunMoonOpacity * 100))
                    .font(.caption).monospacedDigit()
            }
            .onChange(of: layerState.sunMoonOpacity) { _, _ in recomposeImage() }

            if let capture = selectedOrFirst, let sun = capture.sunData {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Azimuth: \(String(format: "%.0f°", sun.azimuth))")
                            .font(.caption).monospacedDigit()
                        Text("Altitude: \(String(format: "%.0f°", sun.altitude))")
                            .font(.caption).monospacedDigit()
                    }
                    Spacer()
                }
                .padding(.vertical, 4)
            } else {
                Text("No sun data for this capture").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 8)
    }

    private var standInOptions: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button(action: { showStandInPicker = true }) {
                HStack {
                    Image(systemName: standInLibrary.selectedImage?.icon ?? "photo")
                    Text(standInLibrary.selectedImage?.displayLabel ?? "Select Stand-In")
                    Spacer()
                    Image(systemName: "chevron.right")
                }
                .foregroundStyle(.primary)
            }

            HStack {
                Text("Opacity")
                Slider(value: $layerState.standInOpacity, in: 0...1, step: 0.1)
                Text(String(format: "%.0f%%", layerState.standInOpacity * 100))
                    .font(.caption).monospacedDigit()
            }
            .onChange(of: layerState.standInOpacity) { _, _ in recomposeImage() }
        }
        .padding(.vertical, 8)
    }

    private var metadataOptions: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Position", selection: $layerState.metadataPosition) {
                Text("Top").tag("top")
                Text("Bottom").tag("bottom")
                Text("Center Overlay").tag("overlay")
            }
            .pickerStyle(.segmented)
            .onChange(of: layerState.metadataPosition) { _, _ in recomposeImage() }

            VStack(alignment: .leading, spacing: 6) {
                Text("Fields").font(.caption).bold()
                HStack(spacing: 8) {
                    ForEach(["scene", "lens", "aperture", "location"], id: \.self) { field in
                        let isSelected = layerState.metadataFields.contains(field)
                        Button(action: {
                            if isSelected {
                                layerState.metadataFields.removeAll { $0 == field }
                            } else {
                                layerState.metadataFields.append(field)
                            }
                            recomposeImage()
                        }) {
                            Text(field.capitalized)
                                .font(.caption).bold()
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(isSelected ? Color.accentColor : Color.gray.opacity(0.2))
                                .foregroundStyle(isSelected ? .white : .primary)
                                .cornerRadius(4)
                        }
                    }
                    Spacer()
                }
            }

            HStack {
                Text("Opacity")
                Slider(value: $layerState.metadataOpacity, in: 0...1, step: 0.1)
                Text(String(format: "%.0f%%", layerState.metadataOpacity * 100))
                    .font(.caption).monospacedDigit()
            }
            .onChange(of: layerState.metadataOpacity) { _, _ in recomposeImage() }
        }
        .padding(.vertical, 8)
    }

    private var layerControlsBadge: some View {
        HStack(spacing: 4) {
            if layerState.scopesVisible {
                Image(systemName: "waveform").font(.caption)
            }
            if layerState.frameGuidesVisible {
                Image(systemName: "square.grid.2x2").font(.caption)
            }
            if layerState.sunMoonVisible {
                Image(systemName: "sun.max.fill").font(.caption)
            }
            if layerState.standInVisible {
                Image(systemName: "person.fill").font(.caption)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Color.black.opacity(0.7))
        .foregroundStyle(.white)
        .cornerRadius(6)
    }

    // MARK: - Actions

    private func recomposeImage() {
        guard let capture = selectedOrFirst,
              var baseImage = CaptureRenderer.render(capture) else {
            renderedImage = nil
            compositeImage = nil
            return
        }
        let aspect = CaptureRenderer.aspectRatio(for: capture)
        if layerState.standInVisible,
           let capturedStandIn = capturedStandInLayer(for: capture, aspect: aspect) {
            baseImage = Self.compositeOverlay(capturedStandIn, onto: baseImage)
        }
        if layerState.movementVisible, let movement = capture.cameraMovementValue {
            let glyph = CameraMovementGlyph.image(movement, size: baseImage.size, color: .white)
            baseImage = Self.compositeOverlay(glyph, onto: baseImage, alpha: 0.7)
        }
        renderedImage = baseImage

        // Load optional data
        let histogramData = HistogramData.empty  // TODO: Load from capture
        let waveformData = WaveformData.empty    // TODO: Load from capture
        let vectorscopeData = VectorscopeData.empty  // TODO: Load from capture
        let sunData = capture.sunData

        // Build metadata overlay
        var metadata: MetadataOverlay? = nil
        if layerState.metadataVisible {
            metadata = MetadataOverlay(
                scene: capture.scene.isEmpty ? nil : capture.scene,
                shot: capture.shot.isEmpty ? nil : capture.shot,
                lensName: capture.lensName.isEmpty ? nil : capture.lensName,
                focalLength: capture.focalLengthMM > 0 ? capture.focalLengthMM : nil,
                location: project.locationNote.isEmpty ? nil : project.locationNote,
                heading: capture.headingDeg,
                timestamp: capture.createdAt
            )
        }

        // Captured stand-in PNGs are already burned above at full strength, like
        // sun/moon overlays. The picker remains a manual reference fallback.
        let standInImage = capture.standInFilename == nil ? standInLibrary.selectedImage?.image : nil
        var composerLayers = layerState
        if capture.standInFilename != nil {
            composerLayers.standInVisible = false
        }

        // Composite with current layer state
        compositeImage = LayerComposer.composite(
            baseImage: baseImage,
            histogramData: histogramData,
            waveformData: waveformData,
            vectorscopeData: vectorscopeData,
            sunData: sunData,
            standInImage: standInImage,
            frameGuideAspectRatio: aspect.ratio,
            metadataOverlay: metadata,
            layerState: composerLayers,
            outputWidth: baseImage.size.width,
            dpi: 300
        )
    }

    private func syncCapturedOverlayToggles(for capture: Capture) {
        layerState.sunMoonVisible = capture.sunOverlayFilename != nil
        layerState.standInVisible = capture.standInFilename != nil
        layerState.movementVisible = capture.cameraMovementValue != nil
    }

    private func capturedStandInLayer(for capture: Capture, aspect: AspectRatio) -> UIImage? {
        guard let raw = CaptureStore.overlayImage(named: capture.standInFilename) else { return nil }
        return CaptureRenderer.cinemaFramed(raw, fovRatio: capture.fovRatio, aspect: aspect, opaque: false)
    }

    private static func compositeOverlay(_ overlay: UIImage, onto base: UIImage, alpha: CGFloat = 1) -> UIImage {
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = base.scale
        format.opaque = true
        return UIGraphicsImageRenderer(size: base.size, format: format).image { _ in
            base.draw(in: CGRect(origin: .zero, size: base.size))
            overlay.draw(in: CGRect(origin: .zero, size: base.size), blendMode: .normal, alpha: alpha)
        }
    }

    private func exportToPhotos(includeAllLayers: Bool = false) {
        guard let capture = selectedOrFirst else {
            exportMessage = "No capture selected"
            showExportAlert = true
            return
        }

        isExporting = true

        // If composited image and user wants all layers, export with metadata
        if includeAllLayers, let composite = compositeImage {
            // Build metadata dict manually (PhotoExporter.metadataDictionary is private)
            var exif: [String: Any] = [:]
            if capture.focalLengthMM > 0 {
                exif[kCGImagePropertyExifFocalLength as String] = capture.focalLengthMM
            }
            if !capture.lensName.isEmpty {
                exif[kCGImagePropertyExifLensModel as String] = capture.lensName
            }

            var props: [String: Any] = [
                kCGImagePropertyExifDictionary as String: exif,
                kCGImagePropertyTIFFDictionary as String: [
                    kCGImagePropertyTIFFSoftware as String: "Directors Viewfinder"
                ]
            ]

            // Add GPS if available
            if let lat = capture.latitude, let lon = capture.longitude {
                props[kCGImagePropertyGPSDictionary as String] = [
                    kCGImagePropertyGPSLatitude as String: abs(lat),
                    kCGImagePropertyGPSLatitudeRef as String: lat >= 0 ? "N" : "S",
                    kCGImagePropertyGPSLongitude as String: abs(lon),
                    kCGImagePropertyGPSLongitudeRef as String: lon >= 0 ? "E" : "W"
                ]
            }

            PhotoExporter.exportStill(composite, metadata: props) { result in
                DispatchQueue.main.async {
                    self.isExporting = false
                    switch result {
                    case .success:
                        self.exportMessage = "Image exported to Photos"
                    case .denied:
                        self.exportMessage = "Photos access denied"
                    case .failed(let error):
                        self.exportMessage = "Export failed: \(error)"
                    }
                    self.showExportAlert = true
                }
            }
        } else {
            // Export through standard path (uses processed or original filename)
            PhotoExporter.export(capture) { result in
                DispatchQueue.main.async {
                    self.isExporting = false
                    switch result {
                    case .success:
                        self.exportMessage = "Image exported to Photos"
                    case .denied:
                        self.exportMessage = "Photos access denied"
                    case .failed(let error):
                        self.exportMessage = "Export failed: \(error)"
                    }
                    self.showExportAlert = true
                }
            }
        }
    }

    private func exportToPDF(singlePage: Bool) {
        guard let capture = selectedOrFirst else {
            exportMessage = "No capture selected"
            showExportAlert = true
            return
        }

        isExporting = true

        Task {
            defer { isExporting = false }

            let imageToExport = compositeImage ?? CaptureRenderer.render(capture) ?? UIImage()

            let info = ContactSheetInfo(capture: capture, project: project)
            let composite = ContactSheetExporter.render(image: imageToExport, info: info, layout: .topStrip)

            let url = PDFExporter.exportContactSheet(image: composite, info: info)

            await MainActor.run {
                if let url = url {
                    exportMessage = "PDF saved to Documents: \(url.lastPathComponent)"
                } else {
                    exportMessage = "Failed to create PDF"
                }
                showExportAlert = true
            }
        }
    }
}

// MARK: - Carousel Item

// MARK: - Stand-In Picker Sheet

struct StandInPickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    let library: StandInLibrary
    @Binding var selectedImage: StandInImage?
    let onSelect: () -> Void

    @State private var showImportPicker = false

    var body: some View {
        NavigationStack {
            List {
                bundledSection
                userImagesSection
                importSection
            }
            .navigationTitle("Stand-In Reference")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .fileImporter(
                isPresented: $showImportPicker,
                allowedContentTypes: [.image],
                allowsMultipleSelection: false
            ) { result in
                if case .success(let urls) = result, let url = urls.first {
                    if let imported = library.importImage(from: url) {
                        selectedImage = imported
                        library.selectImage(imported)
                        onSelect()
                        dismiss()
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var bundledSection: some View {
        if !library.bundledImages.isEmpty {
            Section("Bundled") {
                ForEach(library.bundledImages) { image in
                    standInButton(image: image)
                }
            }
        }
    }

    @ViewBuilder
    private var userImagesSection: some View {
        if !library.userImages.isEmpty {
            Section("My Images") {
                ForEach(library.userImages) { image in
                    standInButton(image: image)
                }
                .onDelete { indices in
                    for index in indices {
                        library.deleteImage(library.userImages[index])
                    }
                }
            }
        }
    }

    private var importSection: some View {
        Section {
            Button(action: { showImportPicker = true }) {
                Label("Import Image", systemImage: "plus.circle")
            }
        }
    }

    private func standInButton(image: StandInImage) -> some View {
        Button(action: {
            selectedImage = image
            library.selectImage(image)
            onSelect()
            dismiss()
        }) {
            HStack {
                // Thumbnail, not .image — bundled figures are 4096px masters.
                Image(uiImage: image.thumbnail)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 50, height: 50)
                    .cornerRadius(4)

                VStack(alignment: .leading, spacing: 4) {
                    Text(image.name).font(.body).fontWeight(.medium)
                    Text(image.displayLabel).font(.caption).foregroundStyle(.secondary)
                }

                Spacer()

                if selectedImage?.id == image.id {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Color.accentColor)
                }
            }
            .contentShape(Rectangle())
        }
        .foregroundStyle(.primary)
    }
}

// MARK: - Carousel Item

struct CaptureCarouselItem: View {
    let capture: Capture
    let isSelected: Bool
    let onTap: () -> Void
    @State private var image: UIImage?

    var body: some View {
        VStack(spacing: 4) {
            ZStack {
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.gray.opacity(0.2))

                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .clipped()
                }
            }
            .frame(width: 80, height: 60)
            .cornerRadius(8)
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(isSelected ? Color.accentColor : Color.clear, lineWidth: 2)
            )
            .task(id: capture.id) {
                let req = CaptureRenderer.thumbRequest(for: capture)
                image = await CaptureRenderer.ThumbnailLoader.shared.load(req, maxDimension: 220)
            }

            Text(capture.sceneLabel.isEmpty ? "Frame" : capture.sceneLabel)
                .font(.caption2).lineLimit(1)
        }
        .onTapGesture(perform: onTap)
    }
}

#Preview {
    let project = Project(name: "Test Project")
    ReportGalleryView(project: project)
        .environmentObject(UnitsManager.shared)
}
