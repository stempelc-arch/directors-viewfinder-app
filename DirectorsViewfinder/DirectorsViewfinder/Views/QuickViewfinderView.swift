//
//  QuickViewfinderView.swift
//  DirectorsViewfinder
//
//  Full-screen directors viewfinder.
//  Controls live in a collapsible bottom drawer — viewfinder is always unobstructed.
//  Framing overlay + FOV zoom applied live as settings change.
//

import SwiftUI
import SwiftData
import AVFoundation
import AVKit
import AudioToolbox
import Photos
import simd

// MARK: - Session save mode

/// Where quick-mode (project == nil) captures are routed. The user picks once
/// per app session; the choice is remembered until the app is closed.
enum QuickSaveMode: Equatable {
    /// Saved as a project-less capture, browsable in the in-app Gallery.
    case gallery
    /// Saved into a specific project (new or existing).
    case project(Project)

    static func == (lhs: QuickSaveMode, rhs: QuickSaveMode) -> Bool {
        switch (lhs, rhs) {
        case (.gallery, .gallery): return true
        case (.project(let a), .project(let b)): return a.id == b.id
        default: return false
        }
    }
}

/// Holds the chosen destination for the lifetime of the app process. A plain
/// in-memory singleton — deliberately NOT persisted to disk, so the choice
/// resets when the app is fully closed (per spec). Survives tab switches and
/// viewfinder view re-creation, which `@State` alone would not.
@MainActor
final class QuickSaveSession: ObservableObject {
    static let shared = QuickSaveSession()
    @Published var mode: QuickSaveMode?
    private init() {}
}

// MARK: - Main view

struct QuickViewfinderView: View {
    /// Called when the user wants to navigate to another tab. 0=Projects, 2=LensSets, 3=Lenses.
    var onNavigate: ((Int) -> Void)? = nil
    /// When set, the viewfinder runs in project mode: pre-selects body/lenses/aspect,
    /// routes stills through ReviewView, saves into the project.
    var project: Project? = nil

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismissSelf
    @EnvironmentObject private var units: UnitsManager
    @Query(sort: \CameraBody.manufacturer) private var allBodies: [CameraBody]

    @StateObject private var camera = CameraManager()
    @StateObject private var location = LocationProvider()
    @StateObject private var lidar = LiDARFocusMeasurer()
    @ObservedObject private var standIn = StandInManager.shared

    // Cinema settings
    @State private var selectedCamera: CinemaCamera = CinemaLibrary.all.first { $0.id == "alexaminilf" } ?? CinemaLibrary.all[0]
    @State private var selectedFormat: RecordingFormat
    @State private var selectedAspect: AspectRatio = .standard
    @State private var focalLengthMM: Double = 35

    @State private var focalPresets: [Double] = [14,18,21,24,28,32,35,40,50,65,75,85,100,135]

    // UI state
    @State private var zoomClamped = false
    @State private var showSafeArea = false
    @State private var showMetadataOverlay = false
    @State private var scopeMode: LiveScopeMode = .off
    @State private var waveformMode: WaveformMode = .luma
    @State private var bottomHidden = false
    @State private var showCoverageOverlay = false
    /// Image circle from the currently selected lens (nil = no lens selected from library)
    @State private var activeLensImageCircleMM: Double? = nil
    @State private var activeLensName: String = ""
    // Save flow
    /// Session-persistent destination for quick-mode captures (until app closes).
    @ObservedObject private var saveSession = QuickSaveSession.shared
    private var saveMode: QuickSaveMode? { saveSession.mode }
    @State private var pendingCapture: CameraManager.CapturedStill? = nil
    @State private var pendingFilename: String? = nil
    /// FOV ratio of the most recent capture — stamped on the Capture as a
    /// render-time bars layer (the clean RAW master has no bars baked in).
    @State private var captureFOVRatio: Double = 1.0
    /// Stand-in overlay PNG filename for the in-flight capture (when the stand-in
    /// was active), stored as a separate toggleable layer rather than baked in.
    @State private var captureStandInFilename: String?
    /// Stand-in height assumed when rendering the in-flight overlay.
    @State private var captureStandInHeightCM: Double = 0
    /// Sun overlay PNG filename for the in-flight capture (transparent sun disc at
    /// the exact on-screen spot), stored as a separate toggleable layer.
    @State private var captureSunOverlayFilename: String?
    /// Two-layer fast-capture filenames for the in-flight capture (graded + log).
    @State private var captureGradedFilename: String?
    @State private var captureLogFilename: String?
    @State private var showSaveModeSheet = false
    @State private var showNewProjectSheet = false
    @State private var showExistingProjectSheet = false
    @State private var isSaving = false
    /// Drives the shutter blackout overlay that masks the brief RAW format switch.
    @State private var shutterFlash = false
    @State private var toast: String? = nil
    @State private var toastGen = 0

    // Pickers
    @State private var showCameraPicker = false
    @State private var showFormatPicker = false
    @State private var showAspectPicker = false
    @State private var showFocalPicker = false
    @State private var showGuidePicker = false
    @State private var activeGuideIDs: Set<String> = []
    @State private var guideColors: [String: String]
    @State private var showLensSetPicker = false
    @State private var showStandIn = false
    // showSunTracker is now driven by skyManager.overlayEnabled (persisted)
    private var showSunTracker: Bool { skyManager.overlayEnabled }
    @State private var showSlateChip = false
    @StateObject private var slate = SlateData()
    // Ephemeral slate fields — reset each session, not persisted
    @State private var slateScene: String = ""
    /// Named project location assigned to the next capture (project mode only).
    @State private var slateLocation: String = ""
    @State private var slateShot: String  = ""
    /// Per-shot Int/Ext + Day/Night + Movement, chosen in the slate sheet ("" = unset).
    @State private var slateIntExt: String = ""
    @State private var slateDayNight: String = ""
    @State private var slateMovement: String = ""
    /// True after a capture fires — chip goes amber to prompt the user to verify before next shot
    @State private var slateNeedsVerification: Bool = false
    @StateObject private var skyManager = SkyFinderManager.shared
    @StateObject private var sunMotion = SunTrackerMotionProvider()
    // LUT / Color pipeline
    @StateObject private var colorPipeline = ColorPipelineEngine()
    @State private var showLUTMode = false
    @State private var showSignal = false
    /// Set by the nav menu when a destination is chosen; observed by the view to
    /// fire `onNavigate`. Routing the menu through a stable Binding keeps it in a
    /// subview that doesn't observe CameraManager/colorPipeline, so per-frame
    /// camera state changes can't re-render (and dismiss) the open menu.
    @State private var pendingNav: Int? = nil
    /// Guards applying the project's defaultLUTID only once per appearance.
    @State private var appliedProjectDefaultLUT = false
    // Active lens set — focal presets are replaced when a set is loaded
    @State private var activeLensSetName: String? = nil
    /// Squeeze of the lens set chosen via the chip in quick mode (1.0 = spherical).
    @State private var activeLensSetSqueeze: Double = 1.0
    /// In project mode: ordered (setName, [focalMM]) groups for the lens chip row.
    @State private var projectLensGroups: [(setName: String, focals: [Double])] = []
    /// If the active lens is a zoom, store its wide/tele ends here.
    @State private var activeZoomRange: (wide: Double, tele: Double)? = nil

    /// Drives the hardware VOLUME buttons → lens / zoom control (tap = step lens,
    /// hold = continuous zoom). Volume up = wider, volume down = longer.
    @State private var volumeController = VolumeLensController()

    /// The `Lens` currently framed — resolved from the project's effective lenses
    /// by the active focal length (or the single zoom). Carries manufacturer/model
    /// into the capture payload so Review can print the real lens, not just the set.
    private var currentLens: Lens? {
        guard let lenses = project?.effectiveLenses, !lenses.isEmpty else { return nil }
        if activeZoomRange != nil, let zoom = lenses.first(where: { $0.isZoom }) {
            return zoom
        }
        return lenses.min(by: {
            abs($0.focalLengthMM - focalLengthMM) < abs($1.focalLengthMM - focalLengthMM)
        })
    }

    // Project-mode still review
    @State private var pendingStill: ReviewPayload? = nil

    // Video recording
    @State private var isRecording = false
    // Drawer height — measured live so shutter sits exactly above it
    @State private var drawerHeight: CGFloat = 0
    // Debounce zoom writes for continuous scrubbing (zoom lenses)
    private let zoomDebounce = ZoomDebouncer()

    init(onNavigate: ((Int) -> Void)? = nil, project: Project? = nil) {
        self.onNavigate = onNavigate
        self.project = project
        let cam = CinemaLibrary.all.first { $0.id == "alexaminilf" } ?? CinemaLibrary.all[0]
        _selectedCamera = State(initialValue: cam)
        _selectedFormat = State(initialValue: cam.formats[0])
        _activeGuideIDs = State(initialValue: project?.frameGuideIDs ?? [])
        _guideColors = State(initialValue: FrameGuideColorStore.defaults.merging(
            project?.frameGuideColors ?? [:]) { _, projectColor in projectColor })
        // Seed ZoomState at init so first render is already correct.
        let hfov = FOVEngine.cinemaCameraHFOV(
            format: cam.formats[0], focalLengthMM: 35, aspectRatio: .standard)
        _zoomState = State(initialValue: FOVEngine.zoomState(cinemaCameraHFOVDeg: hfov))
    }

    // MARK: - FOV state (Equatable struct — SwiftUI diffs it correctly)

    /// Single source of truth for all zoom/framing values.
    /// Updated only in applyZoom() so AVCaptureDevice is never queried during rendering.
    @State private var zoomState: FOVEngine.ZoomState = .default

    // MARK: - Computed

    private var cinemaCameraHFOV: Double {
        FOVEngine.cinemaCameraHFOV(format: selectedFormat,
                                   focalLengthMM: focalLengthMM,
                                   aspectRatio: selectedAspect,
                                   squeeze: AnamorphicEngine.effectiveSqueeze(lens: currentLens))
    }

    /// Anamorphic squeeze of the currently-framed lens (1.0 = spherical). In
    /// project mode the resolved lens is authoritative; in quick mode the lens
    /// comes from the lens-set chip, so use the squeeze captured when it was chosen.
    private var activeSqueeze: Double {
        if let lens = currentLens { return AnamorphicEngine.effectiveSqueeze(lens: lens) }
        return activeLensSetSqueeze
    }

    /// Valid aspect ratios for the active lens+format, or `nil` when spherical
    /// (the full aspect list applies). Drives the constrained aspect picker.
    private var anamorphicAllowedAspects: [AspectRatio]? {
        guard activeSqueeze > 1.0 else { return nil }
        let desq = AnamorphicEngine.desqueezedRatio(format: selectedFormat, squeeze: activeSqueeze)
        return AnamorphicEngine.validAspectRatios(forDesqueeze: desq)
    }

    /// Keeps the camera/format/aspect physically shootable for the active lens:
    /// auto-selects a compatible recording mode and snaps the aspect into the
    /// valid desqueeze set. Pure book-keeping — safe to call repeatedly.
    private func reconcileAnamorphic() {
        let squeeze = activeSqueeze
        // Whether we're switching INTO anamorphic from a spherical mode — used to
        // default the aspect to the native scope desqueeze so it looks anamorphic
        // out of the box (you can still pick a tighter valid ratio afterwards).
        let enteringAnamorphic = selectedFormat.squeeze <= 1.0001 && squeeze > 1.0
        if let fmt = AnamorphicEngine.bestFormat(camera: selectedCamera,
                                                 squeeze: squeeze,
                                                 keeping: selectedFormat),
           fmt.id != selectedFormat.id {
            selectedFormat = fmt
        }
        if squeeze > 1.0 {
            let desq = AnamorphicEngine.desqueezedRatio(format: selectedFormat, squeeze: squeeze)
            let valid = AnamorphicEngine.validAspectRatios(forDesqueeze: desq)
            // `valid.first` is the native desqueeze (widest). Snap to it when first
            // engaging anamorphic, or when the current aspect is no longer valid.
            if enteringAnamorphic || !valid.contains(where: { $0.id == selectedAspect.id }) {
                selectedAspect = valid.first ?? selectedAspect
            }
        } else if selectedAspect.id.hasPrefix("ana") {
            // Returned to spherical from a native-desqueeze aspect — reset to a sane default.
            selectedAspect = .standard
        }
    }

    private var overlayInfo: ViewfinderMetadataOverlay.Info {
        ViewfinderMetadataOverlay.Info(
            cameraName: selectedCamera.displayName,
            formatName: selectedFormat.name,
            aspectRatio: selectedAspect.name.components(separatedBy: "  ").first ?? selectedAspect.name,
            focalLengthMM: focalLengthMM,
            hFOVDeg: cinemaCameraHFOV,
            zoomFactor: zoomState.factor,
            isZoomClamped: zoomState.clamped,
            lensName: activeLensName,
            slateScene: slateScene,
            slateShot: slateShot,
            slateDirector: project?.director ?? slate.director,
            slateDp: project?.dp ?? slate.dp,
            slateProduction: project?.productionTitle ?? slate.production
        )
    }

    // MARK: - Body

    var body: some View {
        let stack = ZStack(alignment: .bottom) {
            cameraLayer
            framingLayer.allowsHitTesting(false)
            gestureLayer.allowsHitTesting(!(standIn.isActive && showStandIn))
            scopeLayer
            // Shutter blackout — masks the brief RAW format-switch FOV flash.
            if shutterFlash {
                Color.black
                    .ignoresSafeArea()
                    .transition(.opacity)
                    .allowsHitTesting(false)
            }
            // Keeps the volume-button controller's action closures fresh each render
            // (so a held zoom ramp reads the latest focal). Events come from
            // `.onCameraCaptureEvent` below. Hidden, no hit testing.
            if camera.isAuthorized {
                VolumeActionRefresher(
                    controller: volumeController,
                    onStep:     volumeStep,
                    onHoldStep: volumeHoldStep,
                    onHoldRamp: volumeHoldRamp,
                    isZoomLens: { activeZoomRange != nil }
                )
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
            }
        }
        .ignoresSafeArea()
        .onDisappear { volumeController.cancelTimers() }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                if !bottomHidden {
                    bottomDrawer.transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .background(
                GeometryReader { geo in
                    Color.clear.preference(key: DrawerHeightKey.self, value: geo.size.height)
                }
            )
        }
        .onPreferenceChange(DrawerHeightKey.self) { drawerHeight = $0 }
        .overlay(alignment: .trailing) { rightColumn }
        .overlay(alignment: .bottom) {
            if let msg = toast {
                DVToast(message: msg).padding(.bottom, bottomHidden ? 60 : 170).transition(.opacity)
            }
        }
        let withModifiers = applyModifiers(to: stack)

        return AnyView(withModifiers
            .overlay {
                if standIn.isActive && showStandIn {
                    StandInControlsOverlay(manager: standIn,
                                          lutNote: colorPipeline.activeGrade != .none
                                              ? "LUT records to captures — live view ungraded"
                                              : nil,
                                          onDismiss: { showStandIn = false })
                        .environmentObject(UnitsManager.shared)
                }
            }
            // ── Sun / Moon tracker ──────────────────────────────────────
            .overlay {
                if showSunTracker {
                    SunTrackerOverlay(skyManager: skyManager, motion: sunMotion)
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .top) {
                // Timeline HUD hides with the bottom drawer (tap the frame to
                // toggle) so it never overlaps the right-side button column. The
                // sun overlay itself stays on; the side sun button is the power
                // toggle for the whole feature (like the stand-in button).
                if showSunTracker && !bottomHidden {
                    SunTrackerHUD(skyManager: skyManager, motion: sunMotion)
                        .padding(.leading, 12)
                        // Clear the right-side button column (36pt + 14pt trailing)
                        // so the full-width timeline never sits under those buttons.
                        .padding(.trailing, 62)
                        .padding(.top, 8)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .onChange(of: camera.isRunning) { _, running in
                if running { applyZoom() }
            }
            .onChange(of: activeGuideIDs) { _, guideIDs in
                guard let project else { return }
                project.frameGuideIDs = guideIDs
                try? context.save()
                CompanionSyncHub.shared.broadcast(project: project)
            }
            .onChange(of: guideColors) { _, colors in
                guard let project else { return }
                project.frameGuideColors = colors
                try? context.save()
                CompanionSyncHub.shared.broadcast(project: project)
            }
            .onChange(of: pendingNav) { _, target in
                guard let target else { return }
                pendingNav = nil
                onNavigate?(target)
            }
            .onChange(of: skyManager.overlayEnabled) { _, on in
                if on {
                    sunMotion.start()
                    // Feed current location into sky manager
                    if let coord = location.coordinate {
                        skyManager.updateLocation(coord.lat, coord.lon)
                    }
                    skyManager.targetDate = Date()
                }
                // NOTE: don't stop motion when the overlay turns off — it keeps
                // running so captures still record tilt/roll.
            }
            .onAppear {
                // Motion runs whenever the viewfinder is up so EVERY capture can
                // record device tilt (pitch) + roll, not just when the sun
                // overlay is on. Lightweight CoreMotion at 30Hz.
                sunMotion.start()
                if skyManager.overlayEnabled {
                    if let coord = location.coordinate {
                        skyManager.updateLocation(coord.lat, coord.lon)
                    }
                }
            }
        )
    }


    // Split into two functions so the type checker doesn't time out
    private func applyModifiers<V: View>(to view: V) -> some View {
        applySheets(to: applyCoreModifiers(to: view))
    }

    private func applyCoreModifiers<V: View>(to view: V) -> some View {
        view
            .onAppear {
                camera.depthMeasurer = lidar
                camera.requestAccessAndConfigure()
                // Sync color pipeline to selected camera
                colorPipeline.targetCameraID = selectedCamera.id
                // Wire photo output to measurer after camera is configured
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                    lidar.photoOutput = camera.exposedPhotoOutput
                }
                camera.scopesEnabled = (scopeMode != .off)
                camera.setActiveScope(scopeMode)
                // Stand In AR mode: scopes are fed from ARFrames through this sink.
                standIn.scopesWanted = (scopeMode != .off)
                standIn.activeScope = scopeMode
                standIn.scopeSink = { [weak camera] h, w, v in
                    camera?.monitor.liveHistogram   = h
                    camera?.monitor.liveWaveform    = w
                    camera?.monitor.liveVectorscope = v
                }
                // Capture-mode placement uses depth only when the tap resolves
                // to a plausible floor point, preserving physical scale.
                standIn.depthRequest = { [weak lidar] pt, size, done in
                    guard let lidar else { done(nil); return }
                    lidar.measureDepth(at: pt, viewSize: size) { d in
                        done(d.map { Float($0) })
                    }
                }
                location.start()
                // Project-mode pre-selection
                if let proj = project {
                    // The project viewfinder is pushed outside the tab bar, so the
                    // tab-based landscape lock in RootView never fires for it. Engage
                    // landscape-only here so this viewfinder matches the Quick one.
                    OrientationManager.shared.setLandscapeOnly(true)
                    // Project-mode captures route through `project` directly
                    // (not the session save mode, which is for quick mode only).
                    // Aspect ratio
                    if let ar = AnamorphicEngine.resolveAspect(id: proj.aspectRatioID) {
                        selectedAspect = ar
                    }
                    // Lenses the project actually offers (per-lens subset when set,
                    // else the union of its lens sets). For the chip row, group by
                    // set but only show lenses that survived the project's selection.
                    let effective = proj.effectiveLenses
                    let effectiveIDs = Set(effective.map { $0.id })
                    let nonEmptySets = proj.lensSets
                        .map { set in (set, set.lenses.filter { effectiveIDs.contains($0.id) }) }
                        .filter { !$0.1.isEmpty }
                    projectLensGroups = nonEmptySets.map { set, lenses in
                        (setName: set.name,
                         focals: lenses.map { $0.focalLengthMM }.sorted())
                    }
                    let lenses = effective
                    if !lenses.isEmpty {
                        // The lens set is locked to the project's creation-time choice.
                        let setName = projectLensSetName(proj)
                        // Check for single zoom lens
                        if lenses.count == 1, let lens = lenses.first, lens.isZoom,
                           let wide = lens.zoomWideEndMM, let tele = lens.zoomTeleEndMM {
                            activeZoomRange = (wide, tele)
                            focalLengthMM = wide
                            activeLensSetName = setName
                        } else {
                            focalPresets = lenses.map { $0.focalLengthMM }
                            focalLengthMM = focalPresets.first ?? 35
                            activeLensSetName = setName
                            activeZoomRange = nil
                        }
                    }
                    // Resolve the project's camera from CinemaLibrary (exact id match,
                    // legacy sensor-size fallback) — same source as this viewfinder.
                    if let match = proj.resolvedCinemaCamera(bodies: allBodies) {
                        selectedCamera = match
                        // Point the color pipeline at the project camera NOW, before
                        // applying the default grade below. `selectedCamera` only syncs
                        // `targetCameraID` via a deferred onChange, so without this the
                        // grade's log-conform would be built against the wrong camera
                        // until the next frame. Setting it here makes the preselected
                        // look deterministic (and matches what gets saved).
                        colorPipeline.targetCameraID = match.id
                        // Apply project's preferred format if set, otherwise first format
                        if !proj.recordingFormatID.isEmpty,
                           let fmt = match.formats.first(where: { $0.id == proj.recordingFormatID }) {
                            selectedFormat = fmt
                        } else {
                            selectedFormat = match.formats.first ?? selectedFormat
                        }
                    }
                    // Keep the camera/format/aspect shootable for the project's
                    // active lens (auto-pick a compatible anamorphic mode etc.).
                    reconcileAnamorphic()
                    // Open on the project's default look (Rec.709 default if unset).
                    applyDefaultLookOnOpen(preferredID: proj.defaultLUTID)
                } else {
                    // No project (standalone Viewfinder tab): still open on Rec.709, not log.
                    applyDefaultLookOnOpen(preferredID: "")
                }
            }
            .onDisappear {
                camera.stop(); location.stop()
                // Project viewfinder is pushed outside the tab bar, so release the
                // landscape lock when leaving it (the tab-based path handles tab 1).
                if project != nil { OrientationManager.shared.setLandscapeOnly(false) }
            }
            // Hardware volume buttons drive lens / zoom (NOT capture). Up (the
            // secondary event) goes wider, down (primary) goes longer; a tap steps
            // one lens, holding ramps a zoom. Adopting this modifier also stops the
            // system's default "volume = shutter" behavior.
            .onCameraCaptureEvent(
                primaryAction: { event in
                    volumeController.handle(.longer, phase: HardwareButtonPhase(event.phase))
                },
                secondaryAction: { event in
                    volumeController.handle(.wider, phase: HardwareButtonPhase(event.phase))
                }
            )
            // Apply zoom once when the real device spec becomes available.
            // configuredCameraSpec is set after isRunning, so this is the single
            // authoritative trigger — don't also listen to isRunning to avoid doubles.
            .onChange(of: camera.configuredCameraSpec) { _, spec in
                if spec != nil { applyZoom() }
            }
            // Changing focal length may change which lens is framed (and thus the
            // squeeze) — reconcile the format/aspect before recomputing zoom.
            .onChange(of: focalLengthMM)     { _, _ in
                reconcileAnamorphic()
                applyZoom()
            }
            .onChange(of: selectedFormat.id) { _, _ in applyZoom() }
            .onChange(of: selectedAspect.id) { _, _ in applyZoom() }
            .onChange(of: selectedCamera.id) { _, _ in
                // Keep the current format if the new camera still offers it; only
                // fall back to formats[0] otherwise. A blind reset here STOMPED the
                // project's chosen format during the onAppear camera sync (the
                // id-change handler fires after onAppear already applied
                // proj.recordingFormatID), so the report recorded formats[0] no
                // matter what was picked.
                selectedFormat = Self.resolvedFormat(for: selectedCamera, keeping: selectedFormat)
                // New camera may not offer the active lens's anamorphic mode —
                // snap to a compatible format/aspect.
                reconcileAnamorphic()
                applyZoom()
            }
            .onChange(of: scopeMode) { _, newMode in
                camera.scopesEnabled = (newMode != .off)
                camera.setActiveScope(newMode)
                standIn.scopesWanted = (newMode != .off)
                standIn.activeScope = newMode
            }
            // ── Color pipeline sync ─────────────────────────────────────────
            .onChange(of: selectedCamera.id) { _, newID in
                colorPipeline.targetCameraID = newID
            }
            .onChange(of: colorPipeline.isEnabled) { _, enabled in
                wireLUTPipeline(enabled: enabled)
                camera.setProcessedFeed(colorPipeline.usesProcessedFeed, wide: colorPipeline.processedFeedIsP3)
            }
            .onChange(of: colorPipeline.activeGrade) { _, _ in
                if colorPipeline.isEnabled { wireLUTPipeline(enabled: true) }
                // Display-referred "Film Look" / creative looks sit on the iPhone's PROCESSED
                // video (ISP normalises exposure/WB); the feed gamut matches the look.
                camera.setProcessedFeed(colorPipeline.usesProcessedFeed, wide: colorPipeline.processedFeedIsP3)
            }
            .onChange(of: colorPipeline.outputSpace) { _, _ in
                // Output space change swaps the active look to its Rec.709 ↔ DCI-P3 sibling,
                // re-tags the live display, and matches the processed feed's gamut to it.
                if colorPipeline.isEnabled { wireLUTPipeline(enabled: true) }
                camera.setProcessedFeed(colorPipeline.usesProcessedFeed, wide: colorPipeline.processedFeedIsP3)
            }
            .onChange(of: camera.isAppleLogActive) { _, isLog in
                colorPipeline.sensorIsAppleLog = isLog
                if isLog && !colorPipeline.isEnabled {
                    colorPipeline.isEnabled = true
                    wireLUTPipeline(enabled: true)
                }
            }
            // ── Stand In: camera ↔ ARKit handoff ──────────────────────────
            // Use ARKit when the virtual lens fits the AR camera. For wider
            // lenses, keep the normal AVCapture viewfinder running and render a
            // transparent stand-in layer so the main viewfinder behavior stays
            // identical to Stand In off.
            .onChange(of: standIn.isActive) { _, active in
                if active {
                    standIn.cinemaHFOVDeg = cinemaCameraHFOV
                    standIn.scopesWanted = (scopeMode != .off)
                    standIn.activeScope = scopeMode
                    let snapNeeded = arZoomRatio < StandInLensGate.minTanRatio
                    updateStandInFeedMode()
                    // Still active (a compatible lens exists): one composed toast —
                    // disabled lenses, clamped zoom, auto-switch, LUT reminder.
                    if standIn.isActive { announceStandInConstraints(snapped: snapNeeded) }
                } else {
                    // Deactivating from AR mode: deactivate() already paused the
                    // ARSession, so the camera is free. Capture mode never stopped
                    // the normal feed, so avoid a disruptive restart there.
                    if !camera.isRunning { camera.restartAfterAR() }
                }
            }
            .onChange(of: standIn.isPlacing) { _, _ in
                updateStandInFeedMode()
            }
            // The real AR intrinsics arrive with the first ARFrame — re-run the
            // lens gate so the 68° pre-AR estimate is corrected either way.
            .onChange(of: standIn.arCameraHFOVDeg) { _, _ in
                updateStandInFeedMode()
            }
            .onChange(of: standIn.figureCount) { _, _ in
                updateStandInFeedMode()
            }
    }

    private func applySheets<V: View>(to view: V) -> some View {
        view
            .sheet(isPresented: $showCameraPicker) {
                CameraPickerSheet(selected: $selectedCamera, format: $selectedFormat,
                                  lensSqueeze: activeSqueeze)
            }
            .sheet(isPresented: $showFormatPicker) {
                FormatPickerSheet(camera: selectedCamera, selected: $selectedFormat,
                                  lensSqueeze: activeSqueeze)
            }
            .sheet(isPresented: $showAspectPicker) {
                AspectRatioPickerSheet(selected: $selectedAspect,
                                       allowed: anamorphicAllowedAspects)
            }
            .sheet(isPresented: $showGuidePicker) {
                FrameGuidePickerSheet(selected: $activeGuideIDs, colors: $guideColors)
            }
            .sheet(isPresented: $showFocalPicker) {
                FocalCustomSheet(focal: $focalLengthMM)
            }
            .confirmationDialog("Where do you want to save captures?",
                                isPresented: $showSaveModeSheet, titleVisibility: .visible) {
                Button("New Project") { showNewProjectSheet = true }
                Button("Choose from Existing") { showExistingProjectSheet = true }
                Button("Gallery") {
                    saveSession.mode = .gallery
                    if let c = pendingCapture, let f = pendingFilename {
                        saveToGallery(c, filename: f)
                    }
                }
                Button("Cancel", role: .cancel) {
                    pendingCapture = nil; pendingFilename = nil; isSaving = false
                }
            } message: { Text("This applies to all captures until you close the app.") }
            .sheet(isPresented: $showNewProjectSheet) {
                QuickNewProjectSheet { project in
                    saveSession.mode = .project(project)
                    if let c = pendingCapture, let f = pendingFilename {
                        saveToProject(c, filename: f, project: project)
                    }
                }
            }
            .sheet(isPresented: $showExistingProjectSheet) {
                ExistingProjectPickerSheet { project in
                    saveSession.mode = .project(project)
                    if let c = pendingCapture, let f = pendingFilename {
                        saveToProject(c, filename: f, project: project)
                    }
                }
            }
            .sheet(isPresented: $showSlateChip) {
                SlateChipSheet(
                    scene: $slateScene,
                    shot: $slateShot,
                    intExt: $slateIntExt,
                    dayNight: $slateDayNight,
                    autoDayNight: slateAutoDayNight,
                    movement: $slateMovement,
                    // Location picker — project mode only (gallery captures have
                    // no project location list).
                    locationBinding:   project == nil ? nil : $slateLocation,
                    locationOptions:   (project?.locations ?? [])
                        .sorted { $0.createdAt < $1.createdAt }.map { $0.name },
                    onAddLocation:     { addProjectLocation($0) },
                    onAdvanceScene:    { advanceScene() },
                    onDecrementScene:  { decrementScene() },
                    onAdvanceShot:     { advanceShot() },
                    onDecrementShot:   { decrementShot() },
                    onVerified:        { slateNeedsVerification = false }
                )
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
            }
            .sheet(isPresented: $showLensSetPicker) {
                LensSetPickerSheet(
                    currentFocals: focalPresets,
                    onSelect: { name, focals, imageCircle, zoomRange, _, _, squeeze in
                        activeLensSetName = name
                        activeLensName = name
                        activeLensImageCircleMM = imageCircle
                        activeZoomRange = zoomRange
                        activeLensSetSqueeze = squeeze
                        focalPresets = focals.sorted()
                        if let (wide, _) = zoomRange {
                            focalLengthMM = wide
                        } else if let closest = focals.min(by: { abs($0 - focalLengthMM) < abs($1 - focalLengthMM) }) {
                            focalLengthMM = closest
                        }
                        // Anamorphic lens set → snap to a compatible recording mode
                        // + desqueeze aspect (focalLengthMM may not have changed, so
                        // reconcile explicitly rather than relying on its onChange).
                        reconcileAnamorphic()
                    },
                    onClear: {
                        activeLensSetName = nil
                        activeLensName = ""
                        activeLensImageCircleMM = nil
                        activeZoomRange = nil
                        activeLensSetSqueeze = 1.0
                        showCoverageOverlay = false
                        focalPresets = [14,18,21,24,28,32,35,40,50,65,75,85,100,135]
                        reconcileAnamorphic()
                    }
                )
            }
            // LUT mode picker — same browser layout as the Luts tab.
            .sheet(isPresented: $showLUTMode) {
                ViewfinderLUTPicker(pipeline: colorPipeline)
                    .presentationDragIndicator(.visible)
            }
            // Signal diagnostic — confirm the live feed is real Apple Log.
            .sheet(isPresented: $showSignal) {
                SignalDiagnosticView(camera: camera)
            }
            // Project mode: ReviewView for stills
            .fullScreenCover(item: $pendingStill) { payload in
                if let proj = project {
                    ReviewView(payload: payload, project: proj)
                        .environmentObject(units)
                }
            }
    }

    // MARK: - Body subviews (extracted to keep type-checker fast)

    /// The live feed. Stand In is accuracy-first: when active, ARKit owns the
    /// camera so height, floor anchoring, color, and occlusion all come from one
    /// coherent renderer. Wider virtual lenses that do not fit ARKit are not
    /// supported by Stand In instead of falling back to a drifting overlay.
    @ViewBuilder private var cameraLayer: some View {
        Color.black.ignoresSafeArea()
        if standIn.isActive && standIn.feedMode == .arkit {
            GeometryReader { geo in
                StandInARView(manager: standIn)
                    .frame(width: geo.size.width, height: geo.size.height)
                    .scaleEffect(standIn.arDisplayScale)
                    .frame(width: geo.size.width, height: geo.size.height)
                    .clipped()
            }
            .ignoresSafeArea()
            .allowsHitTesting(showStandIn)
        } else if camera.isAuthorized {
            GeometryReader { geo in
                let feed = Group {
                    CameraPreview(session: camera.session)
                    // LUT grade overlay — ColorPipelineEngine output on top of native preview.
                    // The per-frame `latestLUTFrame` lives on `camera.monitor`, observed ONLY
                    // by this small child view, so the graded feed doesn't re-render the whole
                    // viewfinder body every frame.
                    if colorPipeline.isEnabled {
                        LUTFeedOverlay(monitor: camera.monitor,
                                       outputColorSpace: liveDisplayColorSpace)
                            .allowsHitTesting(false)
                    }
                }

                if zoomState.tooWide || zoomState.clamped {
                    // tooWide: the cinema FOV exceeds the phone's widest lens, so the
                    // phone is pinned to minZoom and the feed is shrunk by tooWideRatio
                    // into a centred box — black bars grow on ALL sides = the missing
                    // cinema FOV. (clamped keeps the full-screen feed; the overscaled
                    // frame is drawn by FramingOverlay.)
                    let previewScale: CGFloat = zoomState.tooWide ? CGFloat(zoomState.tooWideRatio) : 1.0
                    feed
                        .frame(width: geo.size.width, height: geo.size.height)
                        .scaleEffect(previewScale)
                } else {
                    // Normal: confine the feed to the cinema frame so its FULL width
                    // spans the cinema HFOV (aspectFill crops the off-aspect axis to
                    // the cinema aspect). Filling the whole screen instead — as before —
                    // made a pillarboxed frame show only a sub-window of the HFOV, so
                    // the live view was TIGHTER than the captured still / gallery. This
                    // crop now matches CaptureRenderer.cinemaFramed exactly.
                    let frame = FOVEngine.cropRect(for: selectedAspect, in: geo.size)
                    feed
                        .frame(width: frame.width, height: frame.height)
                        .clipped()
                        .position(x: frame.midX, y: frame.midY)
                }
            }
            .ignoresSafeArea()
        } else {
            noPermissionOverlay
        }
    }

    /// Framing overlays — must sit ABOVE the AR layer so they're visible when AR is active.
    @ViewBuilder private var framingLayer: some View {
        if camera.isAuthorized {
            let zoom = zoomState
            let arFeed = standIn.isActive && standIn.feedMode == .arkit
            FramingOverlay(
                aspectRatio: selectedAspect,
                showSafeArea: showSafeArea,
                zoomMode: arFeed
                    ? (standIn.arFOVClamped ? .tooWide : .normal)
                    : (zoom.tooWide ? .tooWide : zoom.clamped ? .clamped : .normal),
                tooWideRatio: arFeed
                    ? standIn.arTooWideRatio
                    : (zoom.tooWide ? zoom.tooWideRatio : 1.0),
                overscaleRatio: arFeed ? 1.0 : zoom.overscaleRatio,
                showAspectLabel: false   // redundant on-screen — removed per design
            )
            if !activeGuideIDs.isEmpty {
                GeometryReader { geo in
                    let frame = FOVEngine.cropRect(for: selectedAspect, in: geo.size)
                    FrameGuideOverlay(
                        guides: FrameGuide.all.filter { activeGuideIDs.contains($0.id) },
                        activeFrame: frame,
                        colors: guideColors
                    )
                }.ignoresSafeArea()
            }
            if showMetadataOverlay {
                GeometryReader { geo in
                    ViewfinderMetadataOverlay(
                        info: overlayInfo,
                        frameRect: FOVEngine.cropRect(for: selectedAspect, in: geo.size),
                        showClock: true
                    )
                }.ignoresSafeArea()
            }
            if showCoverageOverlay, let circMM = activeLensImageCircleMM {
                CoverageOverlay(
                    imageCircleMM: circMM,
                    format: selectedFormat,
                    aspectRatio: selectedAspect,
                    lensLabel: activeLensName,
                    squeeze: activeSqueeze
                )
            }
        }
    }

    @ViewBuilder private var gestureLayer: some View {
        GeometryReader { geo in
            // UIKit-backed gesture surface. The previous SwiftUI LongPressGesture
            // over the full screen GATED touch delivery to the controls (taps
            // needed multiple attempts — "System gesture gate timed out"). The
            // UIKit recognizers below set cancelsTouchesInView/delaysTouchesBegan
            // = false, so they never delay or swallow taps on the menu/buttons.
            ViewfinderGestures(
                onTap: { withAnimation(.easeInOut(duration: 0.2)) { bottomHidden.toggle() } },
                onScrub: { dir in scrubFocal(dir) }
            )
        }
        .ignoresSafeArea()
    }

    @ViewBuilder private var scopeLayer: some View {
        if scopeMode != .off && camera.isAuthorized {
            GeometryReader { geo in
                let frame = FOVEngine.cropRect(for: selectedAspect, in: geo.size)
                scopeOverlay
                    .frame(width: frame.width, height: frame.height)
                    .position(x: frame.midX, y: frame.midY)
            }
            .ignoresSafeArea()
            .allowsHitTesting(true)
        }
    }

    /// The session-destination badge data (icon + label), shown on the drawer
    /// destination chip. nil = no destination chosen yet.
    private var saveModeBadge: (icon: String, label: String)? {
        switch saveMode {
        case .project(let p): return ("folder.fill", p.name)
        case .gallery:        return ("photo.on.rectangle.angled", "Gallery")
        case .none:           return nil
        }
    }

    @ViewBuilder private var rightColumn: some View {
        VStack(spacing: 0) {
            // Icons — packed at top. Hidden along with the bottom drawer (tap the
            // frame to toggle) so they never cover a full-width anamorphic frame;
            // only the shutter stays. The side black bars host them in 16:9/1.85.
            if !bottomHidden {
                VStack(spacing: 10) {
                    // Project mode: X to dismiss. Quick mode: nav menu.
                    if project != nil {
                        Button { dismissSelf() } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.8))
                                .frame(width: 36, height: 36)
                                .background(.black.opacity(0.45))
                                .clipShape(Circle())
                        }
                    } else {
                        // Isolated in its own subview bound only to `pendingNav` (a
                        // stable Binding) so unrelated parent re-renders — camera state,
                        // grade chip, toasts — don't rebuild and dismiss the open menu.
                        ViewfinderNavMenu(pendingNav: $pendingNav)
                    } // end else nav menu
                    iconButton(scopeMode.iconName,       active: scopeMode != .off) { scopeMode = scopeMode.next() }
                    iconButton("rectangle.dashed",       active: !activeGuideIDs.isEmpty) { showGuidePicker = true }
                    iconButton("info.circle",            active: showMetadataOverlay) { showMetadataOverlay.toggle() }
                    iconButton("sun.and.horizon.fill", active: skyManager.overlayEnabled) {
                        withAnimation(.easeInOut(duration: 0.2)) { skyManager.overlayEnabled.toggle() }
                    }
                    iconButton("person.fill", active: standIn.isActive) {
                        if standIn.isActive {
                            showStandIn.toggle()
                        } else {
                            standIn.isActive = true
                            showStandIn = true
                        }
                    }
                    iconButton("circle.dashed.inset.filled",
                               active: showCoverageOverlay && activeLensImageCircleMM != nil) {
                        if activeLensImageCircleMM != nil {
                            showCoverageOverlay.toggle()
                        } else {
                            flash("Select a lens from the library to enable coverage")
                        }
                    }
                }
                .padding(.top, 16)
                .transition(.opacity)
            }

            Spacer()

            // Shutter — sized to fit the column
            DVShutterButton(diameter: 44, isDisabled: isSaving || camera.isRecording) { shoot() }
                .padding(.bottom, 16)
        }
        .frame(width: 36)          // exactly the button width
        .padding(.trailing, 14)    // right edge clearance
        // NOTE: no DragGesture here. A drag gesture on this button column was
        // intercepting touch-down to disambiguate drag-vs-tap, which gated and
        // swallowed taps on the icon buttons + shutter ("System gesture gate
        // timed out"). The focal-scrub drag already lives on the full-screen
        // gestureLayer, so the column just hosts its buttons.
    }

    // MARK: - LUT chip label

    private var lutChipLabel: some View {
        // The chip shows the grade/LOG state.
        let active   = colorPipeline.isEnabled
        let logBadge = camera.isAppleLogActive
        return HStack(spacing: 4) {
            Image(systemName: "camera.filters")
                .font(.system(size: 9, weight: .semibold))
            Text(colorPipeline.chipLabel)
                .font(.system(size: 11, weight: .semibold))
                .lineLimit(1)
            // LOG badge — shows when Apple Log is engaged on the sensor.
            if logBadge {
                Text("LOG")
                    .font(.system(size: 8, weight: .black))
                    .foregroundStyle(active ? Color.black.opacity(0.6) : Color.dvAmber)
                    .padding(.horizontal, 4).padding(.vertical, 1)
                    .background(active ? Color.black.opacity(0.15) : Color.dvAmber.opacity(0.2))
                    .clipShape(RoundedRectangle(cornerRadius: 3))
            }
        }
        // Amber when a grade is active.
        .foregroundStyle(active ? .black : .white)
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(active ? Color.dvAmber : .black.opacity(0.5))
        .clipShape(Capsule())
    }

    // MARK: - Slate chip label

    private var slateChipLabel: some View {
        let hasScene      = !slateScene.isEmpty
        let hasShot       = !slateShot.isEmpty
        let hasProduction = !(project?.productionTitle ?? slate.production).isEmpty
            || !(project?.director ?? slate.director).isEmpty
            || !(project?.dp ?? slate.dp).isEmpty

        // Green  = scene + shot set, verified after last capture
        // Amber  = needs verification (just captured) OR has production but no scene/shot
        // Red    = nothing set at all
        let chipColor: Color = {
            if slateNeedsVerification             { return Color.dvAmber }
            if hasScene && hasShot                { return Color.green }
            if hasProduction                      { return Color.dvAmber }
            return Color.red.opacity(0.8)
        }()

        let label: String = {
            if hasScene && hasShot { return "Sc \(slateScene) · \(slateShot)" }
            if hasScene            { return "Sc \(slateScene)" }
            return "Slate"
        }()

        let darkLabel = (hasScene && hasShot) && !slateNeedsVerification

        return HStack(spacing: 4) {
            Image(systemName: "film.stack")
                .font(.system(size: 9, weight: .semibold))
            Text(label)
                .font(.system(size: 11, weight: .semibold))
        }
        .foregroundStyle(darkLabel ? Color.black : Color.white)
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(chipColor)
        .clipShape(Capsule())
    }

    private func iconButton(_ icon: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(active ? Color.dvAmber : .white.opacity(0.55))
                .frame(width: 36, height: 36)
                .background(.black.opacity(0.45))
                .clipShape(Circle())
        }
    }

    // MARK: - Bottom drawer

    private var bottomDrawer: some View {
        VStack(spacing: 0) {

            // ── Always-visible bar ──────────────────────────────────
            VStack(spacing: 8) {

                // Row 1: Chips — project mode hides camera, format, aspect (pre-defined)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        if project == nil {
                            Button { showCameraPicker = true } label: {
                                HUDChip(icon: "camera.fill", label: selectedCamera.name)
                            }
                            Button { showFormatPicker = true } label: {
                                HUDChip(icon: "film", label: selectedFormat.name)
                            }
                            Button { showAspectPicker = true } label: {
                                HUDChip(icon: "aspectratio", label: selectedAspect.id)
                            }
                        }
                        // Single combined Mode/LUT chip — opens the mode + LUT sheet.
                        Button { showLUTMode = true } label: {
                            lutChipLabel
                        }
                        // Destination chip — tap to change where captures save.
                        // Project mode routes through the project, so it's hidden there.
                        if project == nil {
                            Button { showSaveModeSheet = true } label: {
                                HUDChip(icon: saveModeBadge?.icon ?? "tray.and.arrow.down",
                                        label: saveModeBadge?.label ?? "Destination",
                                        active: saveMode != nil)
                            }
                        }
                        // Slate chip — shows scene/shot, dot if empty
                        Button { showSlateChip = true } label: {
                            slateChipLabel
                        }
                    }
                    .padding(.horizontal, 16)
                }

                // Row 2: Lens chips
                if let (wide, tele) = activeZoomRange {
                    // Zoom lens — scrub wheel; library button only in non-project mode.
                    // While Stand In is active, the too-wide-for-AR segment is a red
                    // zone the wheel can't enter.
                    HStack(spacing: 10) {
                        ZoomWheelView(wideEndMM: wide, teleEndMM: tele,
                                      focalLengthMM: $focalLengthMM,
                                      restrictedBelowMM: standInZoomFloorMM)
                        if project == nil {
                            Button { showLensSetPicker = true } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "camera.aperture")
                                        .font(.system(size: 10, weight: .semibold))
                                    Text(activeLensSetName ?? "Lens Set")
                                        .font(.system(size: 12, weight: .semibold))
                                }
                                .foregroundStyle(.black)
                                .padding(.horizontal, 11).padding(.vertical, 7)
                                .background(Color.dvAmber)
                                .clipShape(Capsule())
                            }
                        } else {
                            // Project mode: lens set is locked (non-interactive).
                            lockedLensSetChip
                        }
                    }
                    .padding(.horizontal, 16)
                } else if project != nil {
                    // Project mode: the lens set is LOCKED to the project's
                    // creation-time choice. Focal chips only (grouped by set with
                    // dividers when the sets are known, else flat for catalog lenses)
                    // + a non-interactive lens-set chip — NO custom chip, NO picker.
                    // While Stand In is active, chips are color-coded green (usable)
                    // / red (too wide for AR — tap blocked).
                    let blockedFocals = standInBlockedFocalSet
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            if !projectLensGroups.isEmpty {
                                ForEach(projectLensGroups.indices, id: \.self) { groupIdx in
                                    ForEach(projectLensGroups[groupIdx].focals, id: \.self) { mm in
                                        projectFocalChip(mm, blocked: blockedFocals.contains(mm))
                                    }
                                    // Divider between sets
                                    if groupIdx < projectLensGroups.count - 1 {
                                        Rectangle()
                                            .fill(Color.dvDivider)
                                            .frame(width: 1, height: 20)
                                            .padding(.horizontal, 2)
                                    }
                                }
                            } else {
                                ForEach(focalPresets, id: \.self) { mm in
                                    projectFocalChip(mm, blocked: blockedFocals.contains(mm))
                                }
                            }
                            Rectangle()
                                .fill(Color.dvDivider)
                                .frame(width: 1, height: 20)
                                .padding(.horizontal, 2)
                            lockedLensSetChip
                        }
                        .padding(.horizontal, 16)
                    }
                } else {
                    // Standard mode: flat focal chips + library button.
                    // Same Stand In color coding / tap gate as project mode.
                    let blockedFocals = standInBlockedFocalSet
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(focalPresets, id: \.self) { mm in
                                let blocked = blockedFocals.contains(mm)
                                DVChip(label: "\(Int(mm))mm",
                                       isSelected: focalLengthMM == mm,
                                       tint: standIn.isActive ? (blocked ? .blocked : .enabled) : .neutral) {
                                    if blocked {
                                        flash(StandInLensGate.blockedLensMessage, duration: 3.5)
                                    } else {
                                        focalLengthMM = mm
                                    }
                                }
                            }
                            // Custom-focal chip is hidden once a lens set is active —
                            // the set defines the available focals.
                            if activeLensSetName == nil {
                                DVChip(
                                    label: focalPresets.contains(focalLengthMM) ? "Custom +" : "\(Int(focalLengthMM))mm ✎",
                                    isSelected: !focalPresets.contains(focalLengthMM)
                                ) {
                                    showFocalPicker = true
                                }
                            }

                            Rectangle()
                                .fill(Color.dvDivider)
                                .frame(width: 1, height: 20)
                                .padding(.horizontal, 4)

                            Button { showLensSetPicker = true } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "camera.aperture")
                                        .font(.system(size: 10, weight: .semibold))
                                    Text(activeLensSetName ?? "Lens Set")
                                        .font(.system(size: 12, weight: .semibold))
                                }
                                .foregroundStyle(activeLensSetName != nil ? .black : .white)
                                .padding(.horizontal, 11).padding(.vertical, 7)
                                .background(activeLensSetName != nil ? Color.dvAmber : .black.opacity(0.5))
                                .clipShape(Capsule())
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                } // end lens row

            }
            .padding(.top, 10)
            .padding(.bottom, 8)
            .padding(.bottom, 24)  // lift above system swipe zone
            .padding(.trailing, 70) // clear the right-side column (36pt button + 14pt pad + margin)
        }
    }

    // MARK: - Full-frame scope overlay

    @ViewBuilder
    private var scopeOverlay: some View {
        ScopeOverlay(monitor: camera.monitor,
                     scopeMode: scopeMode,
                     waveformMode: $waveformMode,
                     onDismiss: { withAnimation(.easeInOut(duration: 0.15)) { scopeMode = .off } })
    }

    private var noPermissionOverlay: some View {
        VStack(spacing: 12) {
            Image(systemName: "camera.fill").font(.largeTitle).foregroundStyle(.white)
            Text("Camera access needed").font(.headline).foregroundStyle(.white)
            Text("Enable in Settings to use the viewfinder.")
                .font(.caption).foregroundStyle(Color.dvMuted).multilineTextAlignment(.center)
        }.padding()
    }

    // MARK: - LiDAR focus measurement

    /// Draw a transparent figure overlay onto a captured still (capture mode).
    private static func compositeOverlay(_ overlay: UIImage, onto base: UIImage) -> UIImage {
        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = base.scale
        return UIGraphicsImageRenderer(size: base.size, format: fmt).image { _ in
            base.draw(in: CGRect(origin: .zero, size: base.size))
            overlay.draw(in: CGRect(origin: .zero, size: base.size))
        }
    }

    /// Steps the focal length one preset in the swipe direction (-1 = next/
    /// longer, +1 = previous/wider). Driven by the UIKit pan recognizer.
    private func scrubFocal(_ dir: Int) {
        // While Stand In is active, scrub only across the AR-compatible presets
        // (chips too wide for the AR camera are blocked, not just skipped over).
        let presets = standIn.isActive ? focalPresets.filter { standInAllows($0) } : focalPresets
        guard !presets.isEmpty else { return }
        let currentIdx = presets.firstIndex(of: focalLengthMM)
            ?? presets.firstIndex(where: { $0 > focalLengthMM })
            ?? 0
        if dir < 0 {
            focalLengthMM = presets[min(currentIdx + 1, presets.count - 1)]
        } else {
            focalLengthMM = presets[max(currentIdx - 1, 0)]
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    // MARK: - Volume-button lens / zoom control

    /// One discrete step from a short volume-button press.
    /// `.wider` (volume up) shortens focal; `.longer` (volume down) lengthens it.
    /// Zoom lenses nudge the focal a little; primes step one preset.
    private func volumeStep(_ direction: VolumeLensController.Direction) {
        if let (wide, tele) = activeZoomRange {
            let nudge = max(1, (tele - wide) / 20)
            let delta = direction == .wider ? -nudge : nudge
            let floor = max(wide, standInZoomFloorMM ?? wide)
            focalLengthMM = min(max(focalLengthMM + delta, floor), tele)
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        } else {
            // scrubFocal: +1 = wider, -1 = longer (carries its own haptic).
            scrubFocal(direction == .wider ? 1 : -1)
        }
    }

    /// Repeating discrete step while a PRIME lens button is held (scrub presets).
    private func volumeHoldStep(_ direction: VolumeLensController.Direction) {
        scrubFocal(direction == .wider ? 1 : -1)
    }

    /// Continuous zoom ramp while a ZOOM lens button is held — frame-synced (`dt`
    /// seconds). Exponential in focal length so the *perceived* zoom speed is
    /// constant across the range (and it traverses wide↔tele in ~`fullRangeSeconds`).
    private func volumeHoldRamp(_ direction: VolumeLensController.Direction, _ dt: Double) {
        guard let (wide, tele) = activeZoomRange, tele > wide else { return }
        let fullRangeSeconds = 2.5
        let k = log(tele / wide) / fullRangeSeconds
        let factor = exp((direction == .wider ? -k : k) * dt)
        let floor = max(wide, standInZoomFloorMM ?? wide)
        focalLengthMM = min(max(focalLengthMM * factor, floor), tele)
    }

    // MARK: - Zoom

    /// tan-ratio of (AR camera HFOV / cinema HFOV). Values below 1 mean the
    /// virtual lens is wider than ARKit's camera.
    private var arZoomRatio: Double {
        let ar = standIn.arCameraHFOVDeg ?? 68.0   // typical 1× HFOV until measured
        return tan(ar * .pi / 360) / tan(cinemaCameraHFOV * .pi / 360)
    }

    // MARK: - Stand In lens gating

    /// AR camera HFOV available to Stand In (typical 1× HFOV until the first
    /// ARFrame publishes the real intrinsics — same fallback as arZoomRatio).
    private var standInARHFOV: Double { standIn.arCameraHFOVDeg ?? 68.0 }

    /// A focal chip for project mode (Stand In gating applied). Selecting a blocked
    /// focal flashes the too-wide warning instead.
    @ViewBuilder
    private func projectFocalChip(_ mm: Double, blocked: Bool) -> some View {
        DVChip(label: "\(Int(mm))mm",
               isSelected: focalLengthMM == mm,
               tint: standIn.isActive ? (blocked ? .blocked : .enabled) : .neutral) {
            if blocked {
                flash(StandInLensGate.blockedLensMessage, duration: 3.5)
            } else {
                focalLengthMM = mm
            }
        }
    }

    /// Non-interactive amber chip naming the project's locked lens set (the choice
    /// made when the project was created; can't be changed in the viewfinder).
    @ViewBuilder
    private var lockedLensSetChip: some View {
        HStack(spacing: 5) {
            Image(systemName: "lock.fill")
                .font(.system(size: 9, weight: .semibold))
            Text(activeLensSetName ?? "Lens Set")
                .font(.system(size: 12, weight: .semibold))
        }
        .foregroundStyle(.black)
        .padding(.horizontal, 11).padding(.vertical, 7)
        .background(Color.dvAmber)
        .clipShape(Capsule())
    }

    /// The locked lens-set name for a project's viewfinder chip: the single set's
    /// name, else the common name across multiple sets, else the family name shared
    /// by the chosen (catalog) lenses — which carry no `LensSet` relationship.
    private func projectLensSetName(_ proj: Project) -> String? {
        if proj.lensSets.count == 1 { return proj.lensSets.first?.name }
        if proj.lensSets.count > 1 {
            return commonLensFamilyName(proj.lensSets.map(\.name)) ?? "Selected lenses"
        }
        return commonLensFamilyName(proj.effectiveLenses.map(\.name))
    }

    /// Lens the viewfinder would frame for `mm` (same nearest-focal resolution
    /// as `currentLens`) — carries the anamorphic squeeze into the HFOV.
    private func lensNearest(_ mm: Double) -> Lens? {
        guard let lenses = project?.effectiveLenses, !lenses.isEmpty else { return nil }
        return lenses.min { abs($0.focalLengthMM - mm) < abs($1.focalLengthMM - mm) }
    }

    /// Cinema HFOV a `mm` focal frames under the current format/aspect.
    private func standInHFOV(forFocal mm: Double) -> Double {
        FOVEngine.cinemaCameraHFOV(format: selectedFormat,
                                   focalLengthMM: mm,
                                   aspectRatio: selectedAspect,
                                   squeeze: AnamorphicEngine.effectiveSqueeze(lens: lensNearest(mm)))
    }

    /// False while Stand In is active and `mm` frames wider than the AR camera.
    private func standInAllows(_ mm: Double) -> Bool {
        guard standIn.isActive else { return true }
        return StandInLensGate.isCompatible(cinemaHFOVDeg: standInHFOV(forFocal: mm),
                                            arHFOVDeg: standInARHFOV)
    }

    /// Every focal offered by the lens chip row (empty for a zoom lens —
    /// its continuous range is clamped rather than listed).
    private var lensChipFocals: [Double] {
        if activeZoomRange != nil { return [] }
        if project != nil && !projectLensGroups.isEmpty {
            return projectLensGroups.flatMap(\.focals)
        }
        return focalPresets
    }

    /// Chip focals too wide for Stand In right now.
    private var standInIncompatibleFocals: [Double] {
        StandInLensGate.incompatible(focals: lensChipFocals,
                                     arHFOVDeg: standInARHFOV,
                                     hfovDeg: standInHFOV(forFocal:))
    }

    /// Set form for the chip rows — computed once per row build, empty when
    /// Stand In is off, so per-chip lookups stay cheap.
    private var standInBlockedFocalSet: Set<Double> {
        standIn.isActive ? Set(standInIncompatibleFocals) : []
    }

    /// While Stand In is active with a zoom lens whose wide end is too wide
    /// for AR: the shortest usable focal. The zoom wheel and volume controls
    /// hard-clamp here (the range below renders red and can't be entered).
    /// nil = no restriction (Stand In off, prime lens, or the whole range fits).
    private var standInZoomFloorMM: Double? {
        guard standIn.isActive, let (wide, tele) = activeZoomRange else { return nil }
        let minF = StandInLensGate.minCompatibleFocalMM(sampleFocalMM: focalLengthMM,
                                                        sampleHFOVDeg: cinemaCameraHFOV,
                                                        arHFOVDeg: standInARHFOV)
        guard minF > wide, minF <= tele else { return nil }
        return minF
    }

    /// Compatible focal Stand In should snap to when the current one is too
    /// wide: the usable floor of a zoom range, else the nearest compatible chip.
    private func standInSnapFocal() -> Double? {
        let minF = StandInLensGate.minCompatibleFocalMM(sampleFocalMM: focalLengthMM,
                                                        sampleHFOVDeg: cinemaCameraHFOV,
                                                        arHFOVDeg: standInARHFOV)
        if let (wide, tele) = activeZoomRange {
            return minF <= tele ? max(wide, minF) : nil
        }
        return StandInLensGate.nearestCompatible(to: focalLengthMM,
                                                 in: lensChipFocals,
                                                 arHFOVDeg: standInARHFOV,
                                                 hfovDeg: standInHFOV(forFocal:))
    }

    /// Composes the enable-time Stand In warnings into ONE toast: which
    /// selected lenses are disabled (too wide for AR), a clamped zoom range,
    /// any auto-switch away from a too-wide lens, and the LUT reminder
    /// (captures still get the grade; the AR live view is ungraded).
    private func announceStandInConstraints(snapped: Bool) {
        var zoomFloor: Double? = nil
        var zoomTele: Double? = nil
        if let floor = standInZoomFloorMM, let (_, tele) = activeZoomRange {
            zoomFloor = floor
            zoomTele = tele
        }
        let lines = StandInLensGate.enableWarningLines(
            incompatibleMM: standInIncompatibleFocals,
            zoomFloorMM: zoomFloor,
            zoomTeleMM: zoomTele,
            snappedToMM: snapped ? focalLengthMM : nil,
            lutActive: colorPipeline.activeGrade != .none)
        if !lines.isEmpty { flash(lines.joined(separator: "\n"), duration: 5) }
    }

    /// Accuracy-first Stand In mode selection. ARKit owns the camera whenever
    /// Stand In is active. If the requested virtual lens is wider than ARKit
    /// can represent faithfully, snap to the nearest usable focal (zooms clamp
    /// to their usable floor); Stand In only shuts off when NO selected lens fits.
    private func updateStandInFeedMode() {
        guard standIn.isActive else { return }
        guard arZoomRatio >= StandInLensGate.minTanRatio else {
            if let snap = standInSnapFocal() {
                flash("\(Int(focalLengthMM.rounded()))mm is too wide for Stand In — using \(Int(snap.rounded()))mm",
                      duration: 3.5)
                // onChange(focalLengthMM) re-runs applyZoom → back here, compatible.
                focalLengthMM = snap
            } else {
                standIn.deactivate()
                if !camera.isRunning { camera.restartAfterAR() }
                flash("Stand In off — every selected lens is too wide for AR", duration: 3.5)
            }
            return
        }
        if standIn.feedMode != .arkit || camera.isRunning {
            camera.stopAndWait { standIn.feedMode = .arkit }
        }
    }

    private func applyZoom() {
        let spec     = camera.configuredCameraSpec ?? FOVEngine.iPhoneCamera.cached
        let newState = FOVEngine.zoomState(cinemaCameraHFOVDeg: cinemaCameraHFOV,
                                           iphoneCamera: spec)

        let factor = newState.tooWide ? spec.minZoom : newState.factor

        zoomState   = newState
        zoomClamped = newState.clamped

        // DIAGNOSTICS: one line capturing the whole FOV decision. Compare `commanded`
        // against CameraManager's `[Zoom] SET/SKIP` log (the real device.videoZoomFactor)
        // to see whether the phone actually reached its widest lens when tooWide.
        let uwHFOVdbg = 2 * atan(tan(spec.hFOVDeg * .pi / 360) / spec.minZoom) * 180 / .pi
        AppLog.viewfinder.debug(
            "[FOV] \(Int(focalLengthMM))mm \(selectedFormat.id, privacy: .public)/\(selectedAspect.id, privacy: .public) cinemaHFOV=\(cinemaCameraHFOV, format: .fixed(precision: 1))° | phone 1x=\(spec.hFOVDeg, format: .fixed(precision: 1))° uw=\(uwHFOVdbg, format: .fixed(precision: 1))° min=\(spec.minZoom, format: .fixed(precision: 3)) max=\(spec.maxZoom, format: .fixed(precision: 2)) | raw=\(newState.factor, format: .fixed(precision: 3)) tooWide=\(newState.tooWide) clamped=\(newState.clamped) twr=\(newState.tooWideRatio, format: .fixed(precision: 3)) | commanded=\(factor, format: .fixed(precision: 3)) previewScale=\(newState.tooWide ? newState.tooWideRatio : 1.0, format: .fixed(precision: 3))")

        // Keep the Stand In layers' FOV state in sync.
        standIn.cinemaHFOVDeg = cinemaCameraHFOV
        // Displayed-feed HFOV (after the actually-applied zoom factor) —
        // drives the capture-mode overlay camera so figures track every lens.
        standIn.captureOverlayHFOVDeg =
            2 * atan(tan(spec.hFOVDeg * .pi / 360) / factor) * 180 / .pi

        updateStandInFeedMode()

        // While ARKit owns the camera, don't touch the AVCaptureDevice —
        // zoom is applied digitally to the AR view instead.
        guard !(standIn.isActive && standIn.feedMode == .arkit) else { return }

        if newState.tooWide {
            // tooWide pins the phone to its WIDEST lens (minZoom) — a constant target,
            // so there is nothing to rate-limit. Apply it IMMEDIATELY and bypass the
            // throttle: routing the pin through a deferred/trailing write is what left
            // the device briefly at the previous narrower zoom right after selecting a
            // wide lens, so the captured FOV looked inconsistent instead of maxed-out.
            // The scaleEffect (tooWideRatio) then shrinks that fixed max-FOV feed; with
            // the device truly pinned, the FOV is identical across every tooWide lens.
            zoomDebounce.cancel()
            camera.setZoomFactor(spec.minZoom, animated: false)
        } else {
            zoomDebounce.schedule(factor: factor) { [weak camera] f in
                camera?.setZoomFactor(f, animated: false)
            }
        }
    }

    // MARK: - LUT pipeline wiring

    /// Display colour space for the live LUT preview drawable. A graded look encodes
    /// Rec.709 / DCI-P3 → tag it so the P3 display maps it correctly (no over-saturation);
    /// the flat log view (no baked grade) stays untagged (raw passthrough).
    private var liveDisplayColorSpace: CGColorSpace? {
        guard let id = colorPipeline.capturedGradeLUTID else { return nil }
        return GradeRenderer.outputColorSpace(forGradeID: id)
    }

    /// Connects or disconnects the ColorPipelineEngine to the camera's frame pipeline.
    private func wireLUTPipeline(enabled: Bool) {
        if enabled {
            // Capture pipeline reference (value semantics via @MainActor isolation).
            // The closure runs on videoDataQueue — must be nonisolated-safe.
            let pipeline = colorPipeline
            camera.lutFrameProcessor = { rawFrame in
                // MainActor isolation: call process() through a detached task is unsafe here.
                // We use a synchronous approach — ColorPipelineEngine.process() only reads
                // cached CubeLUT values (value types) and applies CIFilters, which is
                // thread-safe since CIImage and CubeLUT are structs.
                // The @MainActor isolation is only for @Published mutations.
                return pipeline.process(rawFrame)
            }
            camera.lutPreviewEnabled = true
        } else {
            camera.lutFrameProcessor = nil
            camera.lutPreviewEnabled = false
            Task { @MainActor in camera.monitor.latestLUTFrame = nil }
        }
    }

    // MARK: - Slider row

    // MARK: - Capture

    // MARK: - Slate helpers

    /// TIME value the sun finder implies right now (empty when the finder is
    /// off or GPS is unavailable). Uses the finder's scrubbed/target time —
    /// same computation ReviewView auto-fills with, so slate == review.
    private var slateAutoDayNight: String {
        guard skyManager.overlayEnabled, let coord = location.coordinate else { return "" }
        let sun = SolarCalculator.compute(latitude: coord.lat, longitude: coord.lon,
                                          date: skyManager.targetDate)
        return ReviewView.timeOfDay(for: sun.solarPhase)
    }

    /// Day/night stamped on a capture: explicit slate pick wins, else the
    /// sun-finder auto value.
    private var resolvedSlateDayNight: String {
        SlateChipSheet.effectiveDayNight(selected: slateDayNight, auto: slateAutoDayNight)
    }

    /// Advance shot letter: A→B, B→C … Z→AA, AA→AB … (shared SlateCounter math)
    private func advanceShot() {
        slateShot = SlateCounter.advanceShot(slateShot)
    }

    /// Step shot back: B→A, A stays A (can't go below A)
    private func decrementShot() {
        slateShot = SlateCounter.decrementShot(slateShot)
    }

    /// Step scene number up by 1 (numeric string, e.g. "12"→"13")
    private func advanceScene() {
        slateScene = SlateCounter.advanceScene(slateScene)
    }

    /// Adds a new named location to the current project (from the slate's
    /// "Add New" field) and selects it for the next capture.
    private func addProjectLocation(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, let project else { return }
        if let existing = project.locations.first(where: {
            $0.name.caseInsensitiveCompare(trimmed) == .orderedSame
        }) {
            slateLocation = existing.name
            return
        }
        let loc = ProjectLocation(name: trimmed)
        project.locations.append(loc)
        context.insert(loc)
        try? context.save()
        slateLocation = trimmed
        CompanionSyncHub.shared.broadcast(project: project)
    }

    /// Step scene number down by 1, minimum 1
    private func decrementScene() {
        slateScene = SlateCounter.decrementScene(slateScene)
    }

    /// Blade-snap shutter: a hard fast black snap that COVERS the viewfinder.
    /// The cover stays fully opaque until the capture + RAW format-restore are
    /// done (cleared by `endShutter()`), so the brief format-switch zoom is never
    /// seen. The shutter SOUND is the system capture sound that AVFoundation
    /// plays automatically on capturePhoto — we don't add a second one here.
    private func playShutterEffect() {
        withAnimation(.easeOut(duration: 0.04)) { shutterFlash = true }
    }

    /// Clears the shutter blackout once the live feed has settled back. Held just
    /// long enough to outlast the async RAW format-restore (which races the
    /// capture completion), then a fast blade reveal straight to the live feed.
    private func endShutter() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
            withAnimation(.easeIn(duration: 0.08)) { shutterFlash = false }
        }
    }

    private func shoot() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        isSaving = true
        playShutterEffect()

        // ARKit feed mode: the camera session is stopped — snapshot the AR view.
        // Capture mode and normal (Stand-In off) fall through to the photo path.
        //
        // Route the AR snapshot by ACTUAL ownership, not just feedMode: during a
        // handoff the two can briefly disagree. But ONLY take the snapshot branch
        // when Stand-In is active AND a snapshot provider exists — never let this
        // block a normal capture. (`camera.isRunning` is a published flag that
        // can lag the real session, so we never hard-gate the normal path on it.)
        if standIn.isActive, standIn.feedMode == .arkit,
           let arImage = standIn.snapshotProvider?() {
            let graded = postGradeARStandInSnapshot(arImage)
            let result = CameraManager.CapturedStill(
                image: graded,
                depth: nil,
                gradedLayer: GradeRenderer.hasGrade(captureGradeID) ? graded : nil,
                logLayer: nil
            )
            processCapture(result)
            return
        }

        let standInNeedsDepthPhoto = standIn.isActive && standIn.feedMode == .capture
        let fastGradedLayer: UIImage?
        let fastLogLayer: UIImage?
        if colorPipeline.isEnabled, let rawFrame = camera.latestRawAppleLogFrame {
            fastGradedLayer = renderPipelineLayer(rawFrame, applyGrade: true)
            fastLogLayer = renderPipelineLayer(rawFrame, applyGrade: false)
        } else {
            fastGradedLayer = nil
            fastLogLayer = nil
        }

        // ── FAST two-layer capture (no RAW, no format switch) ─────────────────
        // The live pipeline already has the on-screen Apple Log frame. Run it
        // through the engine twice — graded (full chain) + log (pre-film-LUT) —
        // and save both, so the still MATCHES the viewfinder exactly and the film
        // LUT is a toggleable layer. Falls through to the RAW path only if the live
        // frame isn't available (pipeline off / not yet warmed up). Stand In
        // capture mode deliberately falls through too: its transparent PNG layer
        // needs the photo depth map for occlusion.
        if !standInNeedsDepthPhoto {
            if let graded = fastGradedLayer {
                let result = CameraManager.CapturedStill(
                    image: graded, depth: nil, gradedLayer: graded, logLayer: fastLogLayer)
                processCapture(result)
                return
            }
        }

        // Normal photo path. captureStill itself verifies the connection is live
        // and calls back with nil if it can't fire, so we don't pre-gate here —
        // pre-gating on the (async, possibly-stale) isRunning flag was silently
        // killing valid captures.
        camera.captureStill { result in
            guard let result else {
                AppLog.capture.error("[Capture] Failed to capture still")
                // Stand-In fallback: if the normal path failed because ARKit owns
                // the camera, try the AR snapshot before giving up.
                if self.standIn.isActive, let arImage = self.standIn.snapshotProvider?() {
                    self.processCapture(CameraManager.CapturedStill(image: arImage, depth: nil))
                    return
                }
                self.isSaving = false
                self.endShutter()
                self.flash("Couldn’t capture RAW — check Console for details")
                return
            }
            if standInNeedsDepthPhoto, let graded = fastGradedLayer {
                self.processCapture(CameraManager.CapturedStill(
                    image: graded,
                    depth: result.depth,
                    gradedLayer: graded,
                    logLayer: fastLogLayer
                ))
            } else {
                self.processCapture(result)
            }
        }
    }

    /// Reusable context for rasterizing the captured pipeline layers. The pipeline
    /// output is already display-encoded, so we tag sRGB without a linear working
    /// space (what the LUT produced is what we show) — matching CaptureRenderer.
    private static let captureLayerContext = CIContext(options: [.workingColorSpace: NSNull()])

    /// Runs the live ColorPipelineEngine on a raw Apple Log frame and rasterizes
    /// the result to an upright sRGB UIImage. `applyGrade:false` yields the log
    /// layer (under the film LUT); `true` yields the fully graded look. Same math
    /// as the live preview, so the saved still matches what was on screen.
    /// Applies the opening grade ONCE per appearance — the project's default look, or the
    /// Rec.709 default when none is set (so the viewfinder never opens on flat log) — and
    /// wires the live pipeline + processed feed SYNCHRONOUSLY (the `.onChange` handlers
    /// don't fire for an enable made inside `onAppear`, which would leave it ungraded /
    /// on the wrong feed — the preselected-LUT bug). Skips if the user already graded
    /// this session, so it never stomps a manual pick.
    private func applyDefaultLookOnOpen(preferredID: String) {
        guard !appliedProjectDefaultLUT, colorPipeline.activeGrade == .none else {
            appliedProjectDefaultLUT = true; return
        }
        let lutID = preferredID.isEmpty ? LutCatalog.defaultLookID : preferredID
        let grade = LUTGrade.resolve(fromID: lutID)
        if grade != .none {
            colorPipeline.enable(grade: grade)
            wireLUTPipeline(enabled: true)
            camera.setProcessedFeed(colorPipeline.usesProcessedFeed,
                                    wide: colorPipeline.processedFeedIsP3)
        }
        appliedProjectDefaultLUT = true
    }

    @MainActor private func renderPipelineLayer(_ rawFrame: CIImage, applyGrade: Bool) -> UIImage? {
        let ci = colorPipeline.process(rawFrame, applyGrade: applyGrade)
        // Tag the graded layer with the grade's output display space (DCI-P3 variants →
        // DCI-P3, else Rec.709) so the saved HEIC colour-manages correctly; the log
        // layer is Rec.709. Matches the Luts preview / gallery / report.
        let space = applyGrade
            ? GradeRenderer.outputColorSpace(forGradeID: colorPipeline.capturedGradeLUTID)
            : CGColorSpace(name: CGColorSpace.itur_709)
        guard let space,
              let cg = Self.captureLayerContext.createCGImage(ci, from: ci.extent,
                                                              format: .RGBA8,
                                                              colorSpace: space) else { return nil }
        return UIImage(cgImage: cg, scale: 1, orientation: .up)
    }

    @MainActor private func postGradeARStandInSnapshot(_ image: UIImage) -> UIImage {
        guard GradeRenderer.hasGrade(captureGradeID) else { return image }
        // ARKit snapshots are already display-referred, not Apple Log. Apply the
        // selected look as a display look after capture so Review/Gallery/PDF show
        // the colored stand-in frame immediately without re-entering AVCapture.
        return GradeRenderer.applyDisplayLook(gradeLUTID: captureGradeID, to: image)
    }

    @MainActor private func processCapture(_ result: CameraManager.CapturedStill) {
        // Capture is back and the RAW format has been restored — lift the shutter
        // blackout (fast reveal straight to the live feed).
        endShutter()

        // If cinema FOV is wider than iPhone, composite black bars so the still
        // represents the full cinema frame with the phone image centred.
        //
        // The composited still must match the LIVE preview exactly. The phone image
        // fills 1/fovRatio of the cinema frame width, and the live feed is scaled by
        // `tooWideRatio`, so fovRatio = 1/tooWideRatio. tooWideRatio is a TANGENT ratio
        // (tan(uwHalf)/tan(cinemaHalf)) — the correct rectilinear projection. The old
        // raw angle ratio (cinemaHFOV/uwHFOV) diverges at wide angles, so a captured
        // tooWide still disagreed with the viewfinder.
        let fovRatio: Double
        if standIn.isActive && standIn.feedMode == .arkit {
            // ARKit feed: reference is ARKit's wide lens; arTooWideRatio is its tangent ratio.
            fovRatio = (standIn.arFOVClamped && standIn.arTooWideRatio > 0.0001)
                ? (1.0 / standIn.arTooWideRatio)
                : 1.0
        } else {
            fovRatio = (zoomState.tooWide && zoomState.tooWideRatio > 0.0001)
                ? (1.0 / zoomState.tooWideRatio)
                : 1.0
        }

        // Stash the render-time layer state so bars/metadata can be re-composited
        // over the clean master at display/export — they are NOT baked in for RAW.
        captureFOVRatio = fovRatio

        // Persist the master. RAW captures save the clean DNG (bars/metadata are
        // render-time layers). Stand-In / AR-snapshot captures have no RAW, so
        // they keep the legacy baked-JPEG path (overlay + bars + metadata burned
        // in) — those modes aren't sensor-RAW sources.
        // Virtual stand-in: save it as a SEPARATE transparent layer (not baked
        // into the master) so the report/gallery can toggle it. Only the capture-
        // mode overlay is separable; the ARKit feed bakes the stand-in into its
        // snapshot (no clean master to layer over).
        captureStandInFilename = nil
        captureStandInHeightCM = 0
        if standIn.isActive, standIn.feedMode == .capture {
            // Preferred: per-figure layers, each masked at its own depth.
            var overlayImage: UIImage?
            if let depth = result.depth,
               let layers = standIn.overlayFigureLayersProvider?(result.image.size),
               !layers.isEmpty {
                overlayImage = StandInDepthOcclusion.composite(layers: layers, depth: depth)
            } else if result.depth == nil {
                AppLog.standIn.warning("[StandIn] Still delivered no depth map — figure overlay saved unmasked")
            }
            // Fallback: flat all-figures render, no occlusion.
            if overlayImage == nil {
                overlayImage = standIn.overlayRenderProvider?(result.image.size)
            }
            if let overlayImage {
                captureStandInFilename = CaptureStore.savePNGOverlay(overlayImage)
                captureStandInHeightCM = standIn.placedFigures.count == 1
                    ? (standIn.placedFigures.first?.heightCM ?? standIn.activeHeightCM)
                    : standIn.activeHeightCM
            }
        }

        // Sky finder: render the on-screen body — sun OR moon, whichever is active
        // — to a transparent PNG at the EXACT live screen position, so the report
        // just layers it over the image (no projection/recompute). Only when the
        // body is actually on-screen / above the horizon (e.g. the moon at night).
        captureSunOverlayFilename = nil
        if skyManager.overlayEnabled,
           let overlay = SunOverlayRenderer.render(body: skyManager.body,
                                                   sun: skyManager.sunData,
                                                   moon: skyManager.moonData,
                                                   motion: sunMotion,
                                                   size: result.image.size) {
            captureSunOverlayFilename = CaptureStore.savePNGOverlay(overlay)
        }

        // Two-layer fast capture: save the graded + log HEICs. The graded layer is
        // the canonical master (originalFilename); the log layer is stored
        // separately for the film-LUT toggle. No RAW, no develop.
        captureGradedFilename = nil
        captureLogFilename = nil

        let filename: String?
        let displayImage: UIImage
        if let graded = result.gradedLayer {
            captureGradedFilename = CaptureStore.saveImage(graded, prefix: "graded")
            if let log = result.logLayer {
                captureLogFilename = CaptureStore.saveImage(log, prefix: "log")
            }
            filename = captureGradedFilename
            displayImage = graded
        } else if let raw = result.rawData {
            filename = CaptureStore.saveRAW(raw)
            displayImage = result.image
        } else {
            // Legacy composited path for non-RAW captures. Capture-mode stand-ins
            // stay in `captureStandInFilename` only, so the review/gallery/report
            // toggle can actually turn them off. ARKit snapshots are already baked
            // by ARSCNView and have no separable overlay filename.
            let baseImage = result.image
            let barred = BarsRenderer.composite(image: baseImage, fovRatio: fovRatio,
                                                aspectRatio: selectedAspect)
            let burnedImg = showMetadataOverlay
                ? MetadataRenderer.burn(onto: barred, info: overlayInfo, aspectRatio: selectedAspect)
                : barred
            filename = CaptureStore.saveImage(burnedImg)
            displayImage = burnedImg
        }
        let burned = CameraManager.CapturedStill(image: displayImage, depth: result.depth)

        if let proj = project, let filename = filename {
            let coord = location.coordinate
            isSaving = false
            let slateProduction = project?.productionTitle ?? slate.production
            let slateDirector   = project?.director        ?? slate.director
            let slateDp         = project?.dp              ?? slate.dp
            pendingStill = ReviewPayload(
                image: displayImage,
                originalFilename: filename,
                lens: currentLens,
                focalLengthMM: focalLengthMM,
                config: CaptureConfig.default,
                latitude: coord?.lat,
                longitude: coord?.lon,
                headingDeg: location.headingDeg,
                gradeLUTID: captureGradeID,
                gradeCameraID: selectedCamera.id,
                gradedFilename: captureGradedFilename,
                logFilename: captureLogFilename,
                sunFinderDate: skyManager.overlayEnabled ? skyManager.targetDate : nil,
                capturedHFOVDeg: cinemaCameraHFOV,
                capturedSunHeadingDeg: skyManager.overlayEnabled ? sunMotion.headingDeg : nil,
                sunOverlayFilename: captureSunOverlayFilename,
                skyBody: skyManager.body == .moon ? "moon" : "sun",
                ovCameraName: selectedCamera.displayName,
                ovFormatName: selectedFormat.name,
                ovAspectLabel: selectedAspect.name.components(separatedBy: "  ").first ?? selectedAspect.name,
                cameraPitch: sunMotion.elevationDeg,
                cameraRoll: Self.landscapeDutchAngle(fromDeviceRoll: sunMotion.screenRollDeg),
                anamorphicSqueeze: activeSqueeze,
                fovRatio: captureFOVRatio,
                captureAspectRatioID: selectedAspect.id,
                metadataOverlayEnabled: showMetadataOverlay,
                frameGuideIDs: activeGuideIDs,
                frameGuideColors: guideColors,
                standInFilename: captureStandInFilename,
                standInHeightCM: captureStandInHeightCM,
                locationName: slateLocation,
                slateProduction: slateProduction,
                slateDirector: slateDirector,
                slateDp: slateDp,
                slateScene: slateScene,
                slateShot: slateShot,
                slateIntExt: slateIntExt,
                slateDayNight: slateDayNight,
                slateMovement: slateMovement
            )
            _ = proj
        } else if let mode = saveMode {
            switch mode {
            case .gallery: saveToGallery(burned, filename: filename ?? UUID().uuidString)
            case .project(let p): saveToProject(burned, filename: filename ?? UUID().uuidString, project: p)
            }
        } else {
            pendingCapture = burned; pendingFilename = filename
            isSaving = false; showSaveModeSheet = true
        }

        if !slateShot.isEmpty || !slateScene.isEmpty {
            advanceShot()
            slateNeedsVerification = true
        }
    }

    private func saveToCameraRoll(_ capture: CameraManager.CapturedStill) {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                Task { @MainActor in isSaving = false; flash("Photos access denied") }
                return
            }
            PHPhotoLibrary.shared().performChanges {
                let req = PHAssetCreationRequest.forAsset()
                if let data = capture.image.jpegData(compressionQuality: 0.95) {
                    req.addResource(with: .photo, data: data, options: nil)
                }
            } completionHandler: { success, _ in
                Task { @MainActor in
                    isSaving = false; pendingCapture = nil; pendingFilename = nil
                    flash(success ? "Saved to Camera Roll" : "Save failed")
                }
            }
        }
    }

    /// Grade id to persist on a capture (a `LUTItem.id`, nil = no grade).
    private var captureGradeID: String? {
        colorPipeline.capturedGradeLUTID
    }

    /// Stamps the render-time layer fields (bars + metadata overlay) onto a
    /// freshly-created Capture so the clean RAW master can be re-composited at
    /// display/export time. Mirrors the live viewfinder state at capture.
    @MainActor private func stampRenderLayers(on cap: Capture) {
        cap.fovRatio = captureFOVRatio
        cap.captureAspectRatioID = selectedAspect.id
        cap.frameGuideIDs = activeGuideIDs
        cap.frameGuideColors = guideColors
        cap.metadataOverlayEnabled = showMetadataOverlay
        cap.locationName = slateLocation
        // Per-shot slate fields from the viewfinder slate sheet. Day/night
        // falls back to the sun-finder phase when not explicitly picked —
        // mirrors Review's auto-fill so every save path agrees.
        cap.intExt = slateIntExt
        cap.dayNight = resolvedSlateDayNight
        cap.cameraMovement = slateMovement
        cap.ovCameraName = selectedCamera.displayName
        cap.ovFormatName = selectedFormat.name
        cap.ovAspectLabel = selectedAspect.name.components(separatedBy: "  ").first ?? selectedAspect.name
        // Device attitude at shutter (CoreMotion). elevationDeg: +90=up, 0=horizon.
        cap.cameraPitch = sunMotion.elevationDeg
        // screenRollDeg reads ±90° when held LANDSCAPE (the locked viewfinder
        // orientation). Convert to a dutch deviation relative to level-landscape so
        // a level shot reads 0°.
        cap.cameraRoll = Self.landscapeDutchAngle(fromDeviceRoll: sunMotion.screenRollDeg)
        // Desqueeze factor of the framed (anamorphic) lens, 1.0 for spherical.
        // Drives the report's "→ 2.39:1" desqueezed-aspect line.
        cap.anamorphicSqueeze = activeSqueeze
        // Framed horizontal FOV (the cinema shot's, not the phone's) so the report
        // can project the sun camera-relative, exactly like the live SunTracker.
        cap.capturedHFOVDeg = cinemaCameraHFOV
        // Stand-in overlay saved as a separate layer (nil when not used).
        cap.standInFilename = captureStandInFilename
        cap.standInHeightCM = captureStandInHeightCM
        // Sun overlay PNG (transparent disc at the framed spot), separate layer.
        cap.sunOverlayFilename = captureSunOverlayFilename
        // Which body was framed, so the report/gallery can re-render the on-photo
        // overlay with up-to-date art (sun flare vs moon phase).
        cap.skyBody = skyManager.body == .moon ? "moon" : "sun"
        // Two-layer fast capture: graded + log HEIC filenames (nil for RAW/AR).
        cap.gradedFilename = captureGradedFilename
        cap.logFilename = captureLogFilename
        // Sun-finder target time (when the sun finder was active) so the report's
        // sun graphic reflects the PLANNED time, not the capture timestamp.
        cap.sunFinderDate = skyManager.overlayEnabled ? skyManager.targetDate : nil
        // The heading the SunTracker overlay framed the sun against (CoreMotion
        // yaw), so the report projects the sun where it actually appeared — NOT
        // the CoreLocation compass heading, which can differ by tens of degrees.
        cap.capturedSunHeadingDeg = skyManager.overlayEnabled ? sunMotion.headingDeg : nil
        // White balance is AUTOMATIC per shot: the develop leaves CIRAWFilter's
        // as-shot per-frame neutral (the camera's metered WB) untouched, so each
        // capture is neutralized to its own scene and the film LUT always receives
        // a neutral signal. Same-scene shots match. Nothing to stamp.
    }

    /// Converts raw device roll (X-axis angle from horizontal; ≈±90° when held
    /// landscape) into a dutch-angle deviation from level-landscape. Level
    /// landscape → 0°; positive = tilted one way, negative the other. Range
    /// roughly −90…+90. Static for testability.
    /// The format to use when the selected camera changes: keep `current` if the
    /// new `camera` still offers it (by id), else fall back to its first format.
    /// Preserves a project's chosen format through the onAppear camera sync instead
    /// of blindly resetting to formats[0]. Static for testability.
    static func resolvedFormat(for camera: CinemaCamera, keeping current: RecordingFormat) -> RecordingFormat {
        camera.formats.contains(where: { $0.id == current.id }) ? current : camera.formats[0]
    }

    static func landscapeDutchAngle(fromDeviceRoll roll: Double) -> Double {
        // Level landscape sits at ±90°. Pick the nearest and measure deviation.
        let candidates = [90.0, -90.0]
        let nearest = candidates.min(by: { abs(roll - $0) < abs(roll - $1) }) ?? 90.0
        var dev = roll - nearest
        // Sign so a clockwise-tilted camera reads positive consistently.
        if nearest < 0 { dev = -dev }
        return dev
    }

    private func saveToProject(_ capture: CameraManager.CapturedStill, filename: String, project: Project) {
        let coord = location.coordinate
        let cap = Capture(kind: "still", originalFilename: filename,
                          lensName: "\(Int(focalLengthMM))mm",
                          focalLengthMM: focalLengthMM,
                          lensSetName: "",
                          latitude: coord?.lat, longitude: coord?.lon,
                          headingDeg: location.headingDeg,
                          scene: slateScene, shot: slateShot,
                          slateProduction: project.productionTitle,
                          slateDirector: project.director,
                          slateDp: project.dp)
        // Stamp the user's currently-selected look so the gallery thumbnail
        // shows the graded image by default (non-destructive — file stays clean).
        cap.gradeLUTID = captureGradeID
        cap.gradeCameraID = selectedCamera.id
        stampRenderLayers(on: cap)
        // Saving a quick-viewfinder shot into a project also establishes that
        // project's guide setup for the next time its dedicated viewfinder opens.
        project.frameGuideIDs = activeGuideIDs
        project.frameGuideColors = guideColors
        cap.project = project
        project.captures.append(cap)
        context.insert(cap); try? context.save()
        CompanionSyncHub.shared.broadcast(capture: cap, project: project)
        generateProxyAsync(for: cap)
        SlateWidgetBridge.projectOpened(project)
        isSaving = false; pendingCapture = nil; pendingFilename = nil
        Task { @MainActor in flash("Saved to \(project.name)") }
    }

    /// Builds the gallery proxy JPEG off the main thread right after capture, so
    /// the gallery loads instantly later (no per-thumbnail ProRAW develop). Also
    /// builds a tiny inline preview for the iPad companion link (runs for EVERY
    /// capture, including two-layer fast captures that skip the local proxy —
    /// their gradedFilename loads instantly on-device, but over Multipeer it's
    /// still a multi-MB transfer the companion shouldn't have to wait out just
    /// to show something in the list).
    @MainActor private func generateProxyAsync(for cap: Capture) {
        // Two-layer fast captures already store ready-to-load HEICs (the graded
        // layer loads instantly on-device), so a separate on-disk proxy is
        // redundant — skip writing one, but still build the companion preview.
        let needsLocalProxy = cap.gradedFilename == nil
        let req = CaptureRenderer.thumbRequest(for: cap)
        Task.detached(priority: .utility) {
            // Cheap even for two-layer captures: this just loads + downscales
            // the already-baked graded HEIC (no RAW develop) via the same fast
            // path `CaptureRenderer.thumbnail` already has for local grids.
            let preview = CaptureRenderer.thumbnail(for: req, maxDimension: 160)?
                .jpegData(compressionQuality: 0.4)
            let proxy = needsLocalProxy ? CaptureRenderer.generateProxy(for: req) : nil
            await MainActor.run {
                if let proxy {
                    cap.proxyFilename = proxy
                    try? context.save()
                }
                CompanionSyncHub.shared.broadcast(capture: cap, project: cap.project, previewJPEG: preview)
            }
        }
    }

    /// Saves a project-less capture into the in-app Gallery. The image file
    /// already lives in app Documents (clean/Log); we record a Capture row with
    /// no `project` so it surfaces in the Gallery tab, stamped with the user's
    /// selected look for the graded thumbnail.
    private func saveToGallery(_ capture: CameraManager.CapturedStill, filename: String) {
        let coord = location.coordinate
        let cap = Capture(kind: "still", originalFilename: filename,
                          lensName: "\(Int(focalLengthMM))mm",
                          focalLengthMM: focalLengthMM,
                          lensSetName: "",
                          latitude: coord?.lat, longitude: coord?.lon,
                          headingDeg: location.headingDeg,
                          scene: slateScene, shot: slateShot,
                          slateProduction: slate.production,
                          slateDirector: slate.director,
                          slateDp: slate.dp)
        cap.gradeLUTID = captureGradeID
        cap.gradeCameraID = selectedCamera.id
        stampRenderLayers(on: cap)
        // project stays nil — this is what marks it as a Gallery capture.
        context.insert(cap); try? context.save()
        CompanionSyncHub.shared.broadcast(capture: cap, project: nil)
        generateProxyAsync(for: cap)
        isSaving = false; pendingCapture = nil; pendingFilename = nil
        Task { @MainActor in flash("Saved to Gallery") }
    }

    private func startVideo() {
        // Movie output needs the AVCaptureSession, which is stopped in AR mode.
        if standIn.isActive {
            flash("Exit Stand In to record video")
            return
        }
        camera.startRecording { url in
            guard let url, let stored = CaptureStore.storeVideo(from: url) else {
                flash("Video save failed"); return
            }
            let coord = location.coordinate
            // Route the clip to the same session destination as stills. A
            // project destination files it under the project; Gallery (or no
            // chosen mode yet) records it as an unfiled capture.
            let destProject: Project? = { if case .project(let p) = saveMode { return p } else { return nil } }()
            let cap = Capture(
                kind: "video", originalFilename: stored,
                lensName: "\(Int(focalLengthMM))mm",
                focalLengthMM: focalLengthMM,
                lensSetName: "",
                latitude: coord?.lat, longitude: coord?.lon,
                headingDeg: location.headingDeg,
                scene: slateScene, shot: slateShot,
                intExt: slateIntExt, dayNight: resolvedSlateDayNight,
                slateProduction: destProject?.productionTitle ?? slate.production,
                slateDirector: destProject?.director ?? slate.director,
                slateDp: destProject?.dp ?? slate.dp
            )
            cap.cameraMovement = slateMovement
            if let p = destProject {
                cap.project = p
                p.captures.append(cap)
            }
            context.insert(cap); try? context.save()
            CompanionSyncHub.shared.broadcast(capture: cap, project: destProject)
            flash(destProject != nil ? "Video saved" : "Video saved to Gallery")
        }
    }

    private func stopVideo() {
        camera.stopRecording()
    }

    private func flash(_ msg: String, duration: Double = 2.5) {
        // Generation counter: an earlier toast's pending dismissal must not
        // clear a newer (possibly longer-lived) warning early.
        toastGen += 1
        let gen = toastGen
        withAnimation { toast = msg }
        DispatchQueue.main.asyncAfter(deadline: .now() + duration) {
            if gen == toastGen { withAnimation { toast = nil } }
        }
    }
}

// MARK: - Live-monitor child views
//
// These observe `camera.monitor` (the per-frame LiveMonitor) instead of the parent
// observing it. Because an ObservableObject invalidates EVERY observing view on any
// change, isolating the 30–60fps frame/scope updates into these small children keeps
// the big viewfinder body from re-rendering at frame rate.

/// The graded LUT preview overlay. Re-renders per frame as `monitor.latestLUTFrame`
/// updates; renders nothing until the first graded frame arrives.
private struct LUTFeedOverlay: View {
    @ObservedObject var monitor: LiveMonitor
    let outputColorSpace: CGColorSpace?

    var body: some View {
        if let frame = monitor.latestLUTFrame {
            LUTPreviewView(latestFrame: frame, outputColorSpace: outputColorSpace)
        }
    }
}

/// The live scope (histogram / waveform / vectorscope). Observes `monitor` for the
/// per-frame scope data so updates don't touch the parent body.
private struct ScopeOverlay: View {
    @ObservedObject var monitor: LiveMonitor
    let scopeMode: LiveScopeMode
    @Binding var waveformMode: WaveformMode
    let onDismiss: () -> Void

    var body: some View {
        ZStack {
            // Near-opaque dark backing so the trace reads bright, like a real
            // monitor scope (a translucent panel lets the scene wash it out).
            Color.black.opacity(0.9)

            switch scopeMode {
            case .histogram:
                HistogramView(data: monitor.liveHistogram)
                    .animation(.linear(duration: 0.15), value: monitor.liveHistogram.luma)
                    .padding(20)
            case .waveform:
                WaveformView(lumaImage: monitor.liveWaveformLuma,
                             rgbImage: monitor.liveWaveformRGB,
                             mode: $waveformMode)
                    .padding(20)
            case .vectorscope:
                VectorscopeView(data: monitor.liveVectorscope,
                                colorSpace: .rec709)
            case .off:
                EmptyView()
            }
        }
        // Tap the scope itself to dismiss (waveform has its own tap-to-toggle).
        .onTapGesture {
            if scopeMode != .waveform { onDismiss() }
        }
    }
}

// MARK: - HUD Chip

// MARK: - Viewfinder gesture surface (UIKit, non-delaying)

/// A transparent UIKit gesture surface for the viewfinder feed: tap (toggle the
/// drawer) and horizontal pan (scrub focal length).
///
/// Uses UIKit recognizers with `cancelsTouchesInView = false` and
/// `delaysTouchesBegan = false` so they NEVER gate or swallow touches headed for
/// the SwiftUI controls layered on top. The old SwiftUI `LongPressGesture` over
/// the full screen introduced a 0.4s touch-delivery gate that made the
/// top-right menu and other buttons need multiple taps.
struct ViewfinderGestures: UIViewRepresentable {
    var onTap: () -> Void
    var onScrub: (Int) -> Void          // -1 = swipe left (longer), +1 = swipe right (wider)
    /// Regions reserved for controls — touches there pass straight through so
    /// the gesture recognizers never gate the menu / right-column / drawer.
    var rightInset: CGFloat = 64
    var bottomInset: CGFloat = 130

    func makeUIView(context: Context) -> UIView {
        let v = PassthroughView()
        v.rightInset = rightInset
        v.bottomInset = bottomInset
        v.backgroundColor = .clear

        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTap))
        tap.cancelsTouchesInView = false
        tap.delaysTouchesBegan = false
        tap.delaysTouchesEnded = false
        tap.delegate = context.coordinator

        let pan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handlePan))
        pan.cancelsTouchesInView = false
        pan.delaysTouchesBegan = false
        pan.delegate = context.coordinator

        v.addGestureRecognizer(tap)
        v.addGestureRecognizer(pan)
        return v
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        (uiView as? PassthroughView)?.rightInset = rightInset
        (uiView as? PassthroughView)?.bottomInset = bottomInset
        context.coordinator.parent = self
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: ViewfinderGestures
        init(_ p: ViewfinderGestures) { parent = p }

        @objc func handleTap() { parent.onTap() }

        @objc func handlePan(_ g: UIPanGestureRecognizer) {
            guard g.state == .ended else { return }
            let t = g.translation(in: g.view)
            guard abs(t.x) > abs(t.y), abs(t.x) > 24 else { return }
            parent.onScrub(t.x < 0 ? -1 : 1)
        }

        // Let our recognizers run alongside everything else; never block.
        func gestureRecognizer(_ g: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    }
}

/// Catches viewfinder-feed gestures (tap / pan) only in the CENTRAL
/// area. The SwiftUI controls (right-column buttons + menu, bottom drawer) live
/// in sibling overlay branches that this view's `super.hitTest` can't see, so a
/// full-screen catcher would steal/gate their touches. We return `nil` over the
/// reserved control regions — touches there fall through to the controls and our
/// recognizers never observe them. This is what keeps the menu tappable.
private final class PassthroughView: UIView {
    var rightInset: CGFloat = 64
    var bottomInset: CGFloat = 130

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        // Control regions: right strip (button column / menu) and bottom strip
        // (drawer). Decline the touch there so it reaches the controls.
        if point.x > bounds.width - rightInset { return nil }
        if point.y > bounds.height - bottomInset { return nil }
        return self
    }
}

/// The viewfinder's top-right navigation menu, deliberately isolated from the
/// main viewfinder body. Its ONLY dependency is the `pendingNav` Binding, so when
/// the heavy parent re-renders (camera state, grade chip, scopes, toasts) SwiftUI
/// sees this view's inputs as unchanged and skips re-evaluating it — which is what
/// keeps the native `Menu` from being torn down / dismissed mid-tap. Selecting an
/// item writes the tab's rawValue to `pendingNav`; the parent observes it.
private struct ViewfinderNavMenu: View {
    @Binding var pendingNav: Int?

    var body: some View {
        Menu {
            // Single source of truth: every tab except the viewfinder itself.
            // Stays in sync with the bottom tab bar.
            ForEach(AppTab.menuDestinations) { tab in
                Button { pendingNav = tab.rawValue } label: {
                    Label(tab.menuLabel, systemImage: tab.icon)
                }
            }
        } label: {
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(.white.opacity(0.55))
                .frame(width: 36, height: 36)
                .background(.black.opacity(0.45))
                .clipShape(Circle())
        }
    }
}

struct HUDChip: View {
    let icon: String
    let label: String
    var active: Bool = false
    var body: some View {
        HStack(spacing: label.isEmpty ? 0 : 5) {
            Image(systemName: icon).font(.system(size: 10, weight: .semibold))
            if !label.isEmpty {
                Text(label).font(.system(size: 12, weight: .semibold)).lineLimit(1)
            }
        }
        .foregroundStyle(active ? .black : .white)
        .padding(.horizontal, 11).padding(.vertical, 7)
        .background(active ? Color.dvAmber : .black.opacity(0.5))
        .clipShape(Capsule())
    }
}

// MARK: - Camera Picker

struct CameraPickerSheet: View {
    @Binding var selected: CinemaCamera
    @Binding var format: RecordingFormat
    /// Squeeze of the active lens. Cameras with no matching anamorphic mode are
    /// disabled — the hard lock against impossible camera/lens combos.
    var lensSqueeze: Double = 1.0
    @Environment(\.dismiss) private var dismiss

    private var grouped: [(String, [CinemaCamera])] {
        Dictionary(grouping: CinemaLibrary.all, by: \.manufacturer)
            .sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
    }

    var body: some View {
        NavigationStack {
            List {
                if lensSqueeze > 1.0 {
                    Section {
                        Label(String(format: "Greyed cameras have no %.2g× anamorphic mode",
                                     lensSqueeze),
                              systemImage: "lock.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                }
                ForEach(grouped, id: \.0) { manufacturer, cameras in
                    Section(manufacturer) {
                        ForEach(cameras) { cam in
                            let supported = AnamorphicEngine.cameraSupports(cam, squeeze: lensSqueeze)
                            Button {
                                selected = cam
                                format = AnamorphicEngine.bestFormat(
                                    camera: cam, squeeze: lensSqueeze, keeping: nil)
                                    ?? cam.formats[0]
                                dismiss()
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(cam.name)
                                            .font(.system(size: 15, weight: .semibold))
                                            .foregroundStyle(.primary)
                                        Text(String(format: "%.2f × %.2fmm  ·  %d formats",
                                                    cam.fullSensorWidthMM, cam.fullSensorHeightMM,
                                                    cam.formats.count))
                                            .font(.system(size: 12).monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if selected.id == cam.id {
                                        Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                                    }
                                }
                            }
                            .disabled(!supported)
                            .opacity(supported ? 1 : 0.35)
                        }
                    }
                }
            }
            .navigationTitle("Select Camera")
            .navigationBarTitleDisplayMode(.inline)
            .preferredColorScheme(.dark)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }
}

// MARK: - Format Picker

struct FormatPickerSheet: View {
    let camera: CinemaCamera
    @Binding var selected: RecordingFormat
    /// Squeeze of the active lens. Only recording modes built for this squeeze
    /// are shown — you can't set the camera to a mode the lens can't shoot.
    var lensSqueeze: Double = 1.0
    @Environment(\.dismiss) private var dismiss

    private var formats: [RecordingFormat] {
        AnamorphicEngine.compatibleFormats(camera: camera, squeeze: lensSqueeze)
    }

    var body: some View {
        NavigationStack {
            List {
                if lensSqueeze > 1.0 {
                    Section {
                        Label(String(format: "Showing %.2g× anamorphic modes for the active lens",
                                     lensSqueeze),
                              systemImage: "lock.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                }
                ForEach(formats) { fmt in
                    Button { selected = fmt; dismiss() } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(fmt.name)
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(.primary)
                                Text(String(format: "%.2f × %.2fmm%@",
                                            fmt.activeWidthMM, fmt.activeHeightMM,
                                            fmt.isAnamorphic ? "  ·  \(fmt.squeeze)× squeeze" : ""))
                                    .font(.system(size: 12).monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if selected.id == fmt.id {
                                Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                            }
                        }
                    }
                }
            }
            .navigationTitle(camera.name)
            .navigationBarTitleDisplayMode(.inline)
            .preferredColorScheme(.dark)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }
}

// MARK: - Custom focal sheet

private struct FocalCustomSheet: View {
    @Binding var focal: Double
    @Environment(\.dismiss) private var dismiss
    @State private var f: Double

    init(focal: Binding<Double>) {
        _focal = focal
        _f = State(initialValue: focal.wrappedValue)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Focal Length") {
                    Stepper("\(Int(f))mm", value: $f, in: 4...2000, step: 1)
                }
            }
            .navigationTitle("Custom")
            .navigationBarTitleDisplayMode(.inline)
            .preferredColorScheme(.dark)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Apply") { focal = f; dismiss() }
                }
            }
        }
    }
}

// MARK: - Quick project sheet

struct QuickNewProjectSheet: View {
    let onCreated: (Project) -> Void
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var locationNote = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Project name", text: $name)
                        .textInputAutocapitalization(.words)
                    TextField("Location (optional)", text: $locationNote)
                        .textInputAutocapitalization(.words)
                }
                Section {
                    Text("Captures will be saved here until you close the app.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("New Project")
            .navigationBarTitleDisplayMode(.inline)
            .preferredColorScheme(.dark)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") {
                        let p = Project(name: name, locationNote: locationNote)
                        context.insert(p); try? context.save()
                        dismiss(); onCreated(p)
                    }.disabled(name.isEmpty)
                }
            }
        }
    }
}

// MARK: - Existing Project Picker Sheet

/// Lets the user route session captures into an already-created project.
struct ExistingProjectPickerSheet: View {
    let onSelected: (Project) -> Void
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \Project.createdAt, order: .reverse) private var projects: [Project]

    var body: some View {
        NavigationStack {
            Group {
                if projects.isEmpty {
                    ContentUnavailableView(
                        "No Projects Yet",
                        systemImage: "film.stack",
                        description: Text("Create a project first, then choose it here.")
                    )
                } else {
                    List {
                        ForEach(projects) { project in
                            Button {
                                dismiss(); onSelected(project)
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "folder.fill")
                                        .foregroundStyle(Color.dvAmber)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(project.name)
                                            .font(.system(size: 15, weight: .semibold))
                                            .foregroundStyle(.white)
                                        Text("^[\(project.captures.count) capture](inflect: true)")
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            .listRowBackground(Color.dvBg)
                        }
                    }
                    .listStyle(.plain)
                }
            }
            .background(Color.dvBg.ignoresSafeArea())
            .navigationTitle("Choose Project")
            .navigationBarTitleDisplayMode(.inline)
            .preferredColorScheme(.dark)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
    }
}

// MARK: - Lens Set Picker Sheet

/// Viewfinder lens picker. Mirrors the main **Lenses** tab — two segments,
/// **Library** (full cinema catalog) and **Favorites** (your hearted sets) — by reusing
/// `LensSelectionView`. Favoriting and custom-set creation live in the Lenses tab, not
/// here; this sheet only *picks* which lenses the viewfinder frames. On Done it converts
/// the checkmarked lenses into the chip's focal presets via `onSelect`.
struct LensSetPickerSheet: View {
    let currentFocals: [Double]
    /// name, focals, imageCircleMM (nil if unknown/mixed), zoomRange wide/tele (nil if prime or multi-lens)
    let onSelect: (String, [Double], Double?, (Double, Double)?, Double?, Double?, Double) -> Void
    let onClear: () -> Void

    @Environment(\.dismiss) private var dismiss
    @Query(sort: \LensSet.createdAt, order: .reverse) private var lensSets: [LensSet]
    @Query(sort: \Lens.focalLengthMM) private var allLenses: [Lens]
    @State private var selectedLensIDs: Set<UUID> = []

    private let defaultFocals: [Double] = [14,18,21,24,28,32,35,40,50,65,75,85,100,135]

    var body: some View {
        NavigationStack {
            LensSelectionView(lensSets: lensSets, selectedLensIDs: $selectedLensIDs,
                              onDone: { commit() })
                .background(Color.dvBg.ignoresSafeArea())
                .preferredColorScheme(.dark)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }
                    }
                    if currentFocals != defaultFocals {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("Clear", role: .destructive) { onClear(); dismiss() }
                                .foregroundStyle(.red)
                        }
                    }
                }
        }
    }

    /// Turn the checkmarked lenses into the chip's focal presets (matches the old
    /// "Load selected" behavior), then dismiss. No selection → just close.
    private func commit() {
        let selected = allLenses.filter { selectedLensIDs.contains($0.id) }
        guard !selected.isEmpty else { dismiss(); return }
        let sorted = selected.sorted { $0.focalLengthMM < $1.focalLengthMM }
        let focals = sorted.map { $0.focalLengthMM }
        // A single zoom lens carries its wide/tele range; multi-lens selections don't.
        let zoomRange: (Double, Double)? = sorted.count == 1
            ? sorted[0].zoomWideEndMM.flatMap { w in sorted[0].zoomTeleEndMM.map { t in (w, t) } }
            : nil
        let circles = sorted.compactMap { $0.imageCircleMM }
        let medianCircle: Double? = circles.isEmpty ? nil : circles.sorted()[circles.count / 2]
        let maxAp = sorted.map { $0.maxAperture }.min()
        let minAp = sorted.map { $0.minAperture }.max()
        onSelect(setLabel(for: sorted), focals, medianCircle, zoomRange, maxAp, minAp,
                 AnamorphicEngine.projectSqueeze(lenses: sorted))
        dismiss()
    }

    /// Chip label for the selection. Prefers a custom lens set's name (via the
    /// relationship); catalog lenses carry no set relationship, so it falls back to
    /// the family name shared by their names ("<Family> <focal>mm").
    private func setLabel(for lenses: [Lens]) -> String {
        let common = lenses
            .map { Set(($0.lensSets ?? []).map(\.id)) }
            .reduce(nil as Set<UUID>?) { acc, ids in acc == nil ? ids : acc!.intersection(ids) }
            ?? []
        if let setID = common.first,
           let set = lensSets.first(where: { $0.id == setID }) {
            return set.name
        }
        if let family = commonLensFamilyName(lenses.map(\.name)) {
            return family
        }
        return "Selected lenses"
    }
}

/// The family name shared by a group of lens names — the common leading words,
/// with a trailing focal token ("35mm", "18-80mm") dropped. Nil if there is no
/// shared prefix (a mixed-family selection). Catalog lenses carry no `LensSet`
/// relationship, so their family name is recovered from the "<Family> <focal>mm"
/// names this produces.
func commonLensFamilyName(_ names: [String]) -> String? {
    guard var prefix = names.first.map({ $0.split(separator: " ").map(String.init) }) else { return nil }
    for name in names.dropFirst() {
        let words = name.split(separator: " ").map(String.init)
        var i = 0
        while i < prefix.count, i < words.count, prefix[i] == words[i] { i += 1 }
        prefix = Array(prefix.prefix(i))
        if prefix.isEmpty { return nil }
    }
    if let last = prefix.last, last.lowercased().hasSuffix("mm") { prefix.removeLast() }
    return prefix.isEmpty ? nil : prefix.joined(separator: " ")
}

// MARK: - Preference key for drawer height measurement

private struct DrawerHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

// MARK: - Zoom debouncer

/// Fires the first call immediately, then coalesces rapid follow-up calls
/// (e.g. zoom-lens scrubbing) into a single write after a short settling delay.
/// This keeps the overlay responsive while avoiding session-queue floods.
/// Rate-limits zoom writes to the AVCaptureDevice without lagging behind a
/// continuous focal-length change.
///
/// This is a LEADING + TRAILING throttle, NOT a settle-debounce. The earlier
/// debounce only applied the FIRST value immediately and then nothing until the
/// user PAUSED for `interval` — so during a continuous "wider and wider" drag the
/// device zoom stuck at the start value while the FOV overlay/scale tracked the
/// lens, then snapped on release. That read as the viewfinder "not showing the
/// max when it needs to." The throttle instead applies the latest factor at most
/// once per `interval` DURING motion (≈20 Hz) and always lands on the final value,
/// so the live feed tracks the lens smoothly while still avoiding lens-switch churn.
final class ZoomDebouncer {
    private var lastFire: Date = .distantPast
    private var pendingFactor: Double?
    private var workItem: DispatchWorkItem?
    private let interval: TimeInterval

    init(interval: TimeInterval = 0.033) { self.interval = interval }

    func schedule(factor: Double, action: @escaping (Double) -> Void) {
        let now     = Date()
        let elapsed = now.timeIntervalSince(lastFire)

        // Leading edge: enough time since the last write → apply now.
        if elapsed >= interval {
            lastFire = now
            pendingFactor = nil
            workItem?.cancel(); workItem = nil
            action(factor)
            return
        }

        // Too soon: remember the latest value and ensure a single trailing write
        // is scheduled for the remainder of the interval (keeps motion flowing at
        // ~1/interval Hz instead of waiting for a full pause).
        pendingFactor = factor
        guard workItem == nil else { return }
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.workItem = nil
            guard let f = self.pendingFactor else { return }
            self.pendingFactor = nil
            self.lastFire = Date()
            action(f)
        }
        workItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + (interval - elapsed), execute: item)
    }

    /// Drops any pending trailing write. Used when the caller applies a value
    /// directly (e.g. the tooWide minZoom pin) so a stale queued factor can't fire
    /// afterward and un-pin the device.
    func cancel() {
        workItem?.cancel(); workItem = nil
        pendingFactor = nil
    }
}
