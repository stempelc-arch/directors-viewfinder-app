//
//  ReviewView.swift
//  DirectorsViewfinder
//
//  Post-capture review: still + metadata, LUT/look picker, histogram, save.
//

import SwiftUI
import SwiftData
import CoreImage
import CoreLocation

struct ReviewView: View {
    let payload: ReviewPayload
    let project: Project
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @EnvironmentObject private var units: UnitsManager

    @State private var displayImage: UIImage

    // sceneLabel is no longer edited in Review (the slate's Director's Note
    // replaces it) but kept as an empty value for the save + export paths.
    private let sceneLabel = ""

    // Slate state
    @State private var scene = ""
    @State private var shot = ""
    @State private var intExt = ""
    @State private var dayNight = ""
    /// The single "Director's Notes" for this shot (edited via the slate below).
    @State private var directorNote = ""
    /// Retired second notes field — kept only as an empty pass-through so the
    /// existing metadata patch/wire format is unchanged (the two note fields were
    /// merged into `directorNote`). No longer edited in the UI.
    @State private var notes = ""
    /// Named project location for this shot; empty = fall back to GPS coordinates.
    @State private var location = ""
    /// Camera movement described for this shot (a `CameraMovement.rawValue`).
    @State private var movement = ""

    // Grade carried over from the live viewfinder (saved as gradeLUTID, applied
    // to the preview). The LUT picker itself now lives in the gallery.
    @State private var selectedLUT: LUTItem = LUTLibrary.none

    // Sun data
    @State private var sunData: SunData? = nil
    /// Transparent sun-disc PNG captured at shutter (the exact framed position),
    /// layered over the review image when the sun finder was used. Kept as an
    /// overlay (not baked into the saved master) — same as the gallery/report.
    @State private var sunOverlayImage: UIImage? = nil
    /// Transparent stand-in PNG captured at shutter. Like the sun overlay, this
    /// is a separate layer so Review, companion review, gallery, and reports all
    /// show the same frame without baking it into the master.
    @State private var standInOverlayImage: UIImage? = nil

    // Export state
    @State private var isExporting = false
    @State private var showExportAlert = false
    @State private var exportMessage = ""
    @State private var showExportPicker = false
    @State private var exportAsPDF = false
    // Color-check export: the look's .cube + the clean & graded frames, for an
    // objective pixel diff in Resolve (apply the cube to the clean frame → should
    // equal the graded frame).
    @State private var colorCheckURLs: [URL] = []
    @State private var showColorCheckShare = false
    @State private var reviewAutosyncTask: Task<Void, Never>?
    @State private var lastReviewFingerprint = ""
    @State private var suppressReviewAutosync = false
    @State private var didFinishReview = false
    @AppStorage("review.showSkyOverlay") private var showSkyOverlay = true
    @AppStorage("review.showStandInOverlay") private var showStandInOverlay = true

    private let ciContext = CIContext()

    init(payload: ReviewPayload, project: Project) {
        self.payload = payload
        self.project = project
        _displayImage = State(initialValue: payload.image)
        // Pre-select the look the user was framing with, so Review opens already
        // showing (and ready to save) the live grade rather than the clean image.
        // If the stored id can't be resolved against the library (e.g. a bundle
        // path mismatch), DON'T drop the grade to None — synthesize a LUTItem
        // from the id so save() still persists it. (Dropping it here is what made
        // graded captures save as "Grade None".)
        let initialLUT: LUTItem = {
            guard let id = payload.gradeLUTID, !id.isEmpty, id != LUTLibrary.none.id else {
                return LUTLibrary.none
            }
            if let found = LUTLibrary.all().first(where: { $0.id == id }) { return found }
            let display = (id as NSString).deletingPathExtension
            return LUTItem(id: id, displayName: display,
                           url: URL(fileURLWithPath: id), isUserImported: false)
        }()
        _selectedLUT = State(initialValue: initialLUT)
        _location = State(initialValue: payload.locationName)
        _scene = State(initialValue: payload.slateScene)
        _shot = State(initialValue: payload.slateShot)
        _intExt = State(initialValue: payload.slateIntExt)
        _movement = State(initialValue: payload.slateMovement)
        // An explicit slate-sheet pick wins; otherwise the sun-finder phase
        // auto-fills (the same value the viewfinder slate sheet showed).
        _dayNight = State(initialValue: payload.slateDayNight.isEmpty
                          ? Self.initialTimeOfDay(for: payload)
                          : payload.slateDayNight)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    Color.clear
                        .aspectRatio(Self.reviewAspectRatio(for: payload), contentMode: .fit)
                        .frame(maxWidth: .infinity)
                        .overlay {
                            ZStack {
                                Image(uiImage: Self.framedReviewImage(displayImage, payload: payload))
                                    .resizable()
                                    .scaledToFill()
                                // Sun disc overlay — same pixel space as the still (both
                                // rendered at the capture's full-frame size), so scaledToFit
                                // in a shared container keeps it aligned.
                                if showSkyOverlay, let sun = sunOverlayImage {
                                    Image(uiImage: Self.framedReviewOverlay(sun, payload: payload))
                                        .resizable()
                                        .scaledToFill()
                                }
                                if showStandInOverlay, let standIn = standInOverlayImage {
                                    Image(uiImage: Self.framedReviewOverlay(standIn, payload: payload))
                                        .resizable()
                                        .scaledToFill()
                                }
                            }
                        }
                        .clipped()
                        .cornerRadius(10)

                    slateCard
                    lensCard
                }
                .padding()
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Review")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Retake") { retake() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                }
                if sunOverlayImage != nil {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            showSkyOverlay.toggle()
                        } label: {
                            Image(systemName: payload.skyBody == "moon" ? "moon.fill" : "sun.max.fill")
                                .foregroundStyle(showSkyOverlay ? Color.dvAmber : .secondary)
                        }
                    }
                }
                if standInOverlayImage != nil {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            showStandInOverlay.toggle()
                        } label: {
                            Image(systemName: "person.fill")
                                .foregroundStyle(showStandInOverlay ? Color.dvAmber : .secondary)
                        }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showExportPicker = true } label: {
                        if isExporting {
                            ProgressView()
                        } else {
                            Image(systemName: "square.and.arrow.up")
                        }
                    }.disabled(isExporting)
                }
                // Number-pad / text keyboards have no Return key, so give an
                // explicit way to dismiss the keyboard (it otherwise covers the
                // lower slate controls like LOCATION).
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { dismissKeyboard() }
                }
            }
            .alert("Export", isPresented: $showExportAlert) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(exportMessage)
            }
            .confirmationDialog("Export As", isPresented: $showExportPicker, titleVisibility: .visible) {
                Button("Top Strip — Export to Photos") {
                    exportContactSheet(layout: .topStrip, asPDF: false)
                }
                Button("Side by Side — Export to Photos") {
                    exportContactSheet(layout: .sideBySide, asPDF: false)
                }
                Button("Top Strip — Save as PDF") {
                    exportContactSheet(layout: .topStrip, asPDF: true)
                }
                Button("Side by Side — Save as PDF") {
                    exportContactSheet(layout: .sideBySide, asPDF: true)
                }
                if GradeRenderer.hasGrade(payload.gradeLUTID), payload.gradedFilename != nil {
                    Button("Color Check — LUT + Clean/Graded Frames") { exportColorCheck() }
                }
                Button("Cancel", role: .cancel) {}
            }
            .onAppear {
                // Render the selected look on appear so Review shows the graded image —
                // but ONLY when `payload.image` is the CLEAN master (legacy / RAW
                // capture). A two-layer fast capture already delivers the BAKED
                // graded layer in `payload.image`; re-applying the LUT here would
                // double-grade it (the already-filmic sRGB pixels get treated as
                // Apple Log and pushed through AppleLog→CameraLog→film-LUT a second
                // time), which is what made Review look washed/shifted versus the
                // viewfinder + gallery. See `needsGradeReapply(_:)`.
                if Self.needsGradeReapply(payload) {
                    render()
                }
                // Load before the first companion review broadcast so the iPad's
                // instant inline preview includes the same on-photo layers.
                sunOverlayImage = CaptureStore.overlayImage(named: payload.sunOverlayFilename)
                standInOverlayImage = CaptureStore.overlayImage(named: payload.standInFilename)
                installReviewSync()
                // Sun data is captured automatically and stored on the capture for
                // the gallery + PDF report; it is not reviewed here.
                computeSunData()
            }
            .onDisappear {
                reviewAutosyncTask?.cancel()
                CompanionSyncHub.shared.clearActiveReviewHandlers()
                if !didFinishReview {
                    CompanionSyncHub.shared.broadcastReviewClose(captureID: payload.id)
                }
            }
            .onChange(of: reviewMetadataValues) { _, _ in
                scheduleReviewAutosync()
            }
            .onChange(of: showSkyOverlay) { _, _ in
                broadcastReviewSnapshot()
            }
            .onChange(of: showStandInOverlay) { _, _ in
                broadcastReviewSnapshot()
            }
            .sheet(isPresented: $showShareSheet) {
                if let url = pdfShareURL {
                    ShareSheet(items: [url])
                }
            }
            .sheet(isPresented: $showColorCheckShare) {
                ShareSheet(items: colorCheckURLs)
            }
        }
    }

    // MARK: - Slate (film-clapper styled)
    // Field chrome lives in SlateCardComponents.swift, shared with the iPad
    // Tether companion editor so both stay visually identical.

    private var slateCard: some View {
        SlateCard {
            // Production header — read-only, mirrors a real slate's top board.
            HStack(alignment: .top, spacing: 16) {
                SlateHeaderField(label: "PRODUCTION",
                                 value: project.productionTitle.isEmpty ? project.name : project.productionTitle)
                SlateHeaderField(label: "DIRECTOR", value: project.director)
                SlateHeaderField(label: "DP", value: project.dp)
            }

            Divider().overlay(Color.white.opacity(0.15))

            // SCENE | SHOT — the big clapper digits, with the same −/+
            // steppers as the viewfinder slate sheet (type or step).
            HStack(alignment: .bottom, spacing: 12) {
                SlateStepperDigitField(label: "SCENE", text: $scene, placeholder: "12",
                                       keyboard: .numberPad,
                                       onIncrement: { scene = SlateCounter.advanceScene(scene) },
                                       onDecrement: { scene = SlateCounter.decrementScene(scene) })
                SlateStepperDigitField(label: "SHOT", text: $shot, placeholder: "A",
                                       keyboard: .default,
                                       onIncrement: { shot = SlateCounter.advanceShot(shot) },
                                       onDecrement: { shot = SlateCounter.decrementShot(shot) })
            }

            // INT/EXT and TIME of day.
            HStack(alignment: .top, spacing: 12) {
                SlatePillField(label: "INT / EXT", selection: $intExt,
                               options: [("—", ""), ("INT", "INT"), ("EXT", "EXT"), ("I/E", "INT/EXT")])
                SlatePillField(label: "TIME", selection: $dayNight,
                               options: [("—", ""), ("DAY", "DAY"), ("NIGHT", "NIGHT"), ("MAGIC", "MAGIC HOUR")])
            }

            // Location — a named project location, or GPS when left unset.
            SlateDialogField(label: "LOCATION", value: $location, noneTitle: "None",
                             options: project.locations.sorted { $0.createdAt < $1.createdAt }.map(\.name),
                             dialogTitle: "Location", onOpen: dismissKeyboard)

            // Camera movement for this shot.
            SlateDialogField(label: "MOVEMENT", value: $movement, noneTitle: "None",
                             options: CameraMovement.pickerOptions,
                             dialogTitle: "Movement", onOpen: dismissKeyboard)

            // Director's notes on this shot (the single, unified notes field).
            SlateNoteField(label: "DIRECTOR'S NOTES", text: $directorNote, placeholder: "Notes on this shot…")
        }
    }

    // MARK: - Lens info

    private var lensCard: some View {
        VStack(alignment: .leading, spacing: 4) {
            metaRow("Lens", lensDisplay)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding().background(Color.gray.opacity(0.1)).cornerRadius(10)
    }

    /// "Manufacturer Model" for the lens, de-duped when the name already carries
    /// the maker (e.g. some library lenses store the full name in `.name`).
    private var lensDisplay: String {
        guard let lens = payload.lens else { return "—" }
        return Self.lensLabel(for: lens)
    }

    /// Shared "Manufacturer Model" formatter used for both the on-screen label
    /// and the value persisted on the Capture (so gallery + PDF match Review).
    /// De-dupes when the name already carries the maker — including dual-brand
    /// manufacturers like "Vantage/Hawk" whose name repeats one brand token.
    static func lensLabel(for lens: Lens) -> String {
        let mfr = lens.manufacturer.trimmingCharacters(in: .whitespaces)
        guard !mfr.isEmpty else { return lens.name }
        let tokens = mfr.split(separator: "/").map { $0.trimmingCharacters(in: .whitespaces) }
        if tokens.contains(where: { !$0.isEmpty && lens.name.localizedCaseInsensitiveContains($0) }) {
            return lens.name
        }
        return "\(mfr) \(lens.name)"
    }

    private func metaRow(_ k: String, _ v: String) -> some View {
        HStack { Text(k).foregroundStyle(.secondary); Spacer(); Text(v) }.font(.subheadline)
    }

    private func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),
                                        to: nil, from: nil, for: nil)
    }

    private var reviewMetadataValues: [String] {
        [scene, shot, intExt, dayNight, directorNote, notes, location, movement]
    }

    private var currentReviewPatch: CompanionCaptureMetadataPatch {
        CompanionCaptureMetadataPatch(
            captureID: payload.id,
            projectID: project.id,
            scene: scene,
            shot: shot,
            intExt: intExt,
            dayNight: dayNight,
            directorNote: directorNote,
            notes: notes,
            locationName: location,
            movement: movement
        )
    }

    private func installReviewSync() {
        lastReviewFingerprint = currentReviewPatch.metadataFingerprint
        CompanionSyncHub.shared.setActiveReviewHandlers { patch in
            guard patch.captureID == payload.id else { return }
            applyReviewPatch(patch)
        } close: { captureID in
            guard captureID == payload.id else { return }
            didFinishReview = true
            dismiss()
        } save: { captureID in
            guard captureID == payload.id else { return }
            save()
        }
        broadcastReviewSnapshot()
    }

    private func scheduleReviewAutosync() {
        guard !suppressReviewAutosync else { return }
        let patch = currentReviewPatch
        guard patch.metadataFingerprint != lastReviewFingerprint else { return }
        reviewAutosyncTask?.cancel()
        CompanionSyncHub.shared.sendMetadataPatch(patch)
        lastReviewFingerprint = patch.metadataFingerprint
        broadcastReviewSnapshot()
    }

    private func applyReviewPatch(_ patch: CompanionCaptureMetadataPatch) {
        suppressReviewAutosync = true
        reviewAutosyncTask?.cancel()
        scene = patch.scene
        shot = patch.shot
        intExt = patch.intExt
        dayNight = patch.dayNight
        directorNote = Capture.mergeNotes(patch.directorNote, patch.notes)
        notes = ""
        location = patch.locationName
        movement = patch.movement
        lastReviewFingerprint = patch.metadataFingerprint
        broadcastReviewSnapshot()
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 100_000_000)
            suppressReviewAutosync = false
        }
    }

    private func broadcastReviewSnapshot() {
        let snapshot = CompanionCaptureSnapshot(
            reviewPayload: payload,
            project: project,
            scene: scene,
            shot: shot,
            intExt: intExt,
            dayNight: dayNight,
            directorNote: directorNote,
            notes: notes,
            locationName: location,
            movement: movement,
            sunData: sunData,
            previewJPEG: reviewCompositeImage()
                .jpegData(compressionQuality: 0.35)
        )
        CompanionSyncHub.shared.broadcastReviewOpen(snapshot)
    }

    // MARK: - Processing

    /// Whether Review must apply the grade LUT to `payload.image` for display.
    ///
    /// The viewfinder, gallery, and PDF all show the SAME baked graded layer that
    /// the two-layer fast capture writes to `gradedFilename`; `CaptureRenderer`
    /// loads that layer as-is (it does NOT re-grade). Review has to match.
    ///
    /// • Two-layer fast capture (`gradedFilename != nil`): `payload.image` is
    ///   ALREADY the graded layer → return false (showing it raw == the others).
    /// • Legacy / RAW capture (`gradedFilename == nil`): `payload.image` is the
    ///   clean master → return true so the stored grade is applied for display.
    ///
    /// Pure + static so it can be unit-tested without standing up the SwiftUI view.
    static func needsGradeReapply(_ payload: ReviewPayload) -> Bool {
        payload.gradedFilename == nil && GradeRenderer.hasGrade(payload.gradeLUTID)
    }

    static func reviewAspect(for payload: ReviewPayload) -> AspectRatio {
        AnamorphicEngine.resolveCapturedAspect(id: payload.captureAspectRatioID,
                                               label: payload.ovAspectLabel) ?? AspectRatio.standard
    }

    static func reviewAspectRatio(for payload: ReviewPayload) -> Double {
        reviewAspect(for: payload).ratio
    }

    static func framedReviewImage(_ image: UIImage, payload: ReviewPayload) -> UIImage {
        CaptureRenderer.cinemaFramed(
            image,
            fovRatio: payload.fovRatio,
            aspect: reviewAspect(for: payload)
        )
    }

    static func framedReviewOverlay(_ image: UIImage, payload: ReviewPayload) -> UIImage {
        CaptureRenderer.cinemaFramed(
            image,
            fovRatio: payload.fovRatio,
            aspect: reviewAspect(for: payload),
            opaque: false
        )
    }

    static func framedReviewComposite(_ image: UIImage, overlay: UIImage?, payload: ReviewPayload) -> UIImage {
        framedReviewComposite(image, overlays: [overlay], payload: payload)
    }

    static func framedReviewComposite(_ image: UIImage, overlays: [UIImage?], payload: ReviewPayload) -> UIImage {
        let base = framedReviewImage(image, payload: payload)
        let framedOverlays = overlays.compactMap { overlay in
            overlay.map { framedReviewOverlay($0, payload: payload) }
        }
        guard !framedOverlays.isEmpty else { return base }
        let fmt = UIGraphicsImageRendererFormat.default()
        fmt.scale = base.scale
        fmt.opaque = true
        return UIGraphicsImageRenderer(size: base.size, format: fmt).image { _ in
            base.draw(in: CGRect(origin: .zero, size: base.size))
            for overlay in framedOverlays {
                overlay.draw(in: CGRect(origin: .zero, size: base.size))
            }
        }
    }

    private func reviewCompositeImage() -> UIImage {
        Self.framedReviewComposite(
            displayImage,
            overlays: [
                showSkyOverlay ? sunOverlayImage : nil,
                showStandInOverlay ? standInOverlayImage : nil
            ],
            payload: payload
        )
    }

    static func initialTimeOfDay(for payload: ReviewPayload) -> String {
        guard let lat = payload.latitude,
              let lon = payload.longitude,
              let date = payload.sunFinderDate else { return "" }
        return timeOfDay(for: SolarCalculator.compute(latitude: lat, longitude: lon, date: date).solarPhase)
    }

    private func render() {
        // CIImage(image:) drops the orientation tag and gives the RAW pixel
        // buffer. If the still carried a portrait tag, that buffer is sideways —
        // baking it into a default-.up UIImage (as we do below) rotates the
        // result 90°. Normalize to .up first so pixels and tag agree.
        guard var ci = CIImage(image: payload.image.normalizedOrientation()) else { return }
        let extent = ci.extent

        // LUT — apply via GradeRenderer so film-emulation LUTs get the same
        // AppleLog→LogC3 pre-transform the live preview uses. Applying the
        // print LUT directly here is what made the grade look wrong.
        if selectedLUT.id != LUTLibrary.none.id {
            ci = GradeRenderer.apply(gradeLUTID: selectedLUT.id, to: ci)
        }

        if let cg = ciContext.createCGImage(ci, from: extent) {
            // Source was normalized to .up before CIImage conversion, so the
            // raw-pixel CGImage is already upright — tag it .up to match.
            displayImage = UIImage(cgImage: cg, scale: payload.image.scale, orientation: .up)
        }
    }

    /// Compute solar position for the capture. When the sun finder overlay was
    /// used, the phase is taken at the scrubbed/target time so it matches what the
    /// report shows — and the slate's TIME field is prefilled from that phase.
    private func computeSunData() {
        guard let lat = payload.latitude, let lon = payload.longitude else { return }
        let date = payload.sunFinderDate ?? Date()
        let usedSunFinder = payload.sunFinderDate != nil
        Task.detached(priority: .utility) {
            let sun = SolarCalculator.compute(latitude: lat, longitude: lon, date: date)
            await MainActor.run {
                sunData = sun
                // Auto-check the appropriate TIME box from the planned sun phase,
                // unless the user has already chosen one.
                if usedSunFinder, dayNight.isEmpty {
                    dayNight = Self.timeOfDay(for: sun.solarPhase)
                }
                broadcastReviewSnapshot()
            }
        }
    }

    /// Maps a solar phase to the slate's DAY / NIGHT / MAGIC HOUR options.
    static func timeOfDay(for phase: SolarPhase) -> String {
        switch phase {
        case .day:                   return "DAY"
        case .goldenHour, .blueHour: return "MAGIC HOUR"
        case .civilTwilight, .nauticalTwilight, .astronomicalTwilight, .night:
                                     return "NIGHT"
        }
    }

    // MARK: - Export

    /// Builds a ContactSheetInfo from current review state.
    private func makeContactSheetInfo() -> ContactSheetInfo {
        var info = ContactSheetInfo()
        info.scene = scene; info.shot = shot
        info.intExt = intExt; info.dayNight = dayNight
        info.directorNote = directorNote
        info.sceneLabel = sceneLabel
        info.lensName = payload.lens.map(Self.lensLabel) ?? ""
        info.focalLengthMM = payload.focalLengthMM
        info.lensSetName = project.lensSets.first?.name ?? ""
        info.latitude = payload.latitude; info.longitude = payload.longitude
        info.headingDeg = payload.headingDeg
        info.locationNote = project.locationNote
        info.productionTitle = project.productionTitle
        info.productionCompany = project.productionCompany
        info.projectName = project.name
        info.director = project.director; info.dp = project.dp
        info.firstAC = project.firstAC; info.gaffer = project.gaffer
        info.keyGrip = project.keyGrip
        info.productionDesigner = project.productionDesigner
        info.artDirector = project.artDirector
        info.scriptSupervisor = project.scriptSupervisor
        info.captureDate = Date()
        return info
    }

    /// Color-check export: bundles the look's `.cube` + the CLEAN (un-graded) and GRADED
    /// frames into a share sheet, for an objective pixel diff in DaVinci Resolve —
    /// apply the cube to the clean frame there; it must equal the graded frame (ΔRGB ≈ 0),
    /// proving the device's apply + colour-management path. Files get clear names.
    private func exportColorCheck() {
        let tmp = FileManager.default.temporaryDirectory
        func stage(_ src: URL, as name: String) -> URL? {
            let ext = src.pathExtension.isEmpty ? "heic" : src.pathExtension
            let dst = tmp.appendingPathComponent("\(name).\(ext)")
            try? FileManager.default.removeItem(at: dst)
            do { try FileManager.default.copyItem(at: src, to: dst); return dst } catch { return nil }
        }
        var urls: [URL] = []
        if let clean = payload.logFilename, let u = stage(CaptureStore.url(for: clean), as: "ColorCheck-clean") {
            urls.append(u)
        }
        if let graded = payload.gradedFilename, let u = stage(CaptureStore.url(for: graded), as: "ColorCheck-graded") {
            urls.append(u)
        }
        if let id = payload.gradeLUTID, let item = GradeRenderer.lutItem(forID: id) {
            let dst = tmp.appendingPathComponent(item.url.lastPathComponent)
            try? FileManager.default.removeItem(at: dst)
            if (try? FileManager.default.copyItem(at: item.url, to: dst)) != nil { urls.append(dst) }
        }
        guard urls.count >= 2 else {
            exportMessage = "Need a graded capture with its clean layer + LUT to export a color check."
            showExportAlert = true
            return
        }
        colorCheckURLs = urls
        showColorCheckShare = true
    }

    /// Contact sheet export: renders composite image, then exports to Photos or PDF.
    private func exportContactSheet(layout: ContactSheetLayout, asPDF: Bool) {
        isExporting = true
        let info = makeContactSheetInfo()
        let composite = ContactSheetExporter.render(image: reviewCompositeImage(), info: info, layout: layout)

        if asPDF {
            if let url = PDFExporter.exportContactSheet(image: composite, info: info) {
                isExporting = false
                exportMessage = "PDF saved to Files: \(url.lastPathComponent)"
                showExportAlert = true
                sharePDF(url: url)
            } else {
                isExporting = false
                exportMessage = "PDF export failed."
                showExportAlert = true
            }
        } else {
            let loc: CLLocation? = {
                guard let lat = payload.latitude, let lon = payload.longitude else { return nil }
                return CLLocation(latitude: lat, longitude: lon)
            }()
            let scratch = Capture(
                kind: "still", originalFilename: payload.originalFilename,
                lensName: payload.lens.map(Self.lensLabel) ?? "",
                focalLengthMM: payload.focalLengthMM,
                lensSetName: project.lensSets.first?.name ?? "",
                sceneLabel: sceneLabel, notes: notes,
                latitude: payload.latitude, longitude: payload.longitude,
                headingDeg: payload.headingDeg,
                scene: scene, shot: shot,
                intExt: intExt, dayNight: dayNight,
                directorNote: directorNote
            )
            scratch.project = project
            let meta = PhotoExporter.metadataDictionary(for: scratch, location: loc)
            PhotoExporter.exportStill(composite, metadata: meta) { result in
                isExporting = false
                switch result {
                case .success:       exportMessage = "Contact sheet saved to Photos."
                case .denied:        exportMessage = "Enable Photos access in Settings to export."
                case .failed(let e): exportMessage = "Export failed: \(e)"
                }
                showExportAlert = true
            }
        }
    }

    @State private var pdfShareURL: URL?
    @State private var showShareSheet = false

    private func sharePDF(url: URL) {
        pdfShareURL = url
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            showShareSheet = true
        }
    }

    // MARK: - Save

    private func save() {
        reviewAutosyncTask?.cancel()
        // Non-destructive grade: the LUT is NOT baked into the saved file.
        // Instead we store its id (gradeLUTID) so it can be re-applied on demand
        // in the gallery / share / report paths.
        let gradeID: String? = selectedLUT.id == LUTLibrary.none.id ? nil : selectedLUT.id
        let cap = Capture(
            id: payload.id,
            createdAt: payload.capturedAt,
            kind: "still",
            originalFilename: payload.originalFilename,
            gradeLUTID: gradeID,
            gradeCameraID: payload.gradeCameraID,
            lensName: payload.lens.map(Self.lensLabel) ?? "",
            focalLengthMM: payload.focalLengthMM,
            lensSetName: project.lensSets.first?.name ?? "",
            sceneLabel: sceneLabel,
            notes: notes,
            latitude: payload.latitude,
            longitude: payload.longitude,
            headingDeg: payload.headingDeg,
            scene: scene, shot: shot,
            intExt: intExt, dayNight: dayNight,
            directorNote: directorNote,
            sunData: sunData
        )
        cap.gradedFilename = payload.gradedFilename
        cap.logFilename = payload.logFilename
        cap.sunFinderDate = payload.sunFinderDate
        // Sun framing data so the report can place the sun camera-relative.
        cap.capturedHFOVDeg = payload.capturedHFOVDeg
        cap.capturedSunHeadingDeg = payload.capturedSunHeadingDeg
        cap.sunOverlayFilename = payload.sunOverlayFilename
        cap.skyBody = payload.skyBody
        // Spec + render-layer snapshot — so this (project) save path stamps the
        // same Camera/Format/Aspect/Tilt/Dutch + bars/crop fields the direct-save
        // path does. Previously omitted, leaving those report rows blank.
        payload.stampSpec(onto: cap)
        cap.locationName = location
        cap.cameraMovement = movement
        cap.project = project
        project.captures.append(cap)
        context.insert(cap)
        try? context.save()
        CompanionSyncHub.shared.broadcast(capture: cap, project: project)
        CompanionSyncHub.shared.broadcastReviewClose(captureID: payload.id)
        didFinishReview = true
        dismiss()
    }

    private func retake() {
        reviewAutosyncTask?.cancel()
        CompanionSyncHub.shared.broadcastReviewClose(captureID: payload.id)
        didFinishReview = true
        dismiss()
    }
}
