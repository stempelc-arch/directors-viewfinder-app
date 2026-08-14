//
//  StandInManager.swift
//  DirectorsViewfinder
//
//  Observable state for the Stand In AR feature.
//

import SwiftUI
import Combine
import simd
import ARKit

/// A placed stand-in, stored in the ARKit world frame so it survives
/// renderer/mode switches (ARKit mode ↔ capture-overlay mode).
struct PlacedStandIn: Identifiable, Equatable {
    let id: UUID
    var position: SIMD3<Float>   // world space (ARKit frame), metres
    var yaw: Float               // facing, radians about +Y
    var heightCM: Double         // physical height captured for this figure
}

final class StandInManager: ObservableObject {

    static let shared = StandInManager()
    static let defaultHeightInches: Double = 72.0
    static let defaultHeightCM: Double = defaultHeightInches * 2.54

    // MARK: - Feed mode (hybrid architecture)

    /// How the viewfinder feed is produced while Stand In is active.
    /// .arkit   — ARKit owns the camera; full world anchoring. Used when the
    ///            virtual lens fits inside the AR camera FOV (≥ ~28mm LF).
    /// .capture — normal AVCaptureSession feed (identical to Stand In off,
    ///            ultra-wide and all); figures rendered on a transparent
    ///            CoreMotion-tracked overlay. Used for wider lenses.
    enum FeedMode { case arkit, capture }
    @Published var feedMode: FeedMode = .arkit

    /// One ARSession for the lifetime of a Stand In activation — pausing and
    /// re-running the SAME session (without reset) preserves the world frame
    /// across capture-mode round-trips, so figures keep their positions.
    let arSession = ARSession()
    /// Set on full activation so the next AR run resets tracking; mode
    /// switches within one activation leave it false to allow relocalization.
    var needsTrackingReset = true

    // MARK: - Cross-renderer world state

    /// Last ARKit camera transform — capture-mode overlay freezes its camera
    /// position here and tracks rotation with CoreMotion.
    var frozenCameraTransform: simd_float4x4? = nil
    /// Floor height (world Y) learned from ARKit raycasts; used for placement
    /// in capture mode where no ARKit raycast is available.
    var floorY: Float? = nil

    /// Horizontal FOV of the feed as displayed (capture mode) — set by
    /// applyZoom from the actually-applied zoom factor. Drives the overlay's
    /// SCNCamera so figures project at the correct size for every lens,
    /// including tooWide and max-zoom-clamped cases.
    @Published var captureOverlayHFOVDeg: Double = 60

    // MARK: - Height

    /// Height used for the next figure placed. If a figure is selected, the
    /// height controls edit that specific figure instead.
    @Published var heightCM: Double = StandInManager.defaultHeightCM

    var activeHeightCM: Double {
        guard let i = selectedIndex, placedFigures.indices.contains(i) else { return heightCM }
        return placedFigures[i].heightCM
    }

    var heightFeet: Int   { Int(activeHeightCM / 30.48) }
    var heightInches: Int { Int((activeHeightCM / 2.54).truncatingRemainder(dividingBy: 12)) }
    var heightMetres: Float { Float(activeHeightCM / 100.0) }

    var widthMetres: Float {
        let img = effectiveImage
        guard img.size.height > 0 else { return heightMetres * 0.5 }
        let aspect = Float(img.size.width / img.size.height)
        return heightMetres * aspect
    }

    func setHeight(feet: Int, inches: Int) {
        setHeightCM(Double(feet) * 30.48 + Double(inches) * 2.54)
    }

    func setHeightCM(_ value: Double) {
        let clamped = min(max(value, 91.44), 274.32) // 3'0" ... 9'0"
        guard let i = selectedIndex, placedFigures.indices.contains(i) else {
            heightCM = clamped
            return
        }
        var figure = placedFigures[i]
        figure.heightCM = clamped
        placedFigures[i] = figure
    }

    func adjustHeightCM(by delta: Double) {
        setHeightCM(activeHeightCM + delta)
    }

    // MARK: - Silhouette selection

    static let builtInSilhouettes: [BuiltInSilhouette] = BuiltInSilhouette.all

    @Published var selectedBuiltInIndex: Int = 0
    @Published var customImage: UIImage? = nil

    var effectiveImage: UIImage {
        if let custom = customImage { return custom }
        return Self.builtInSilhouettes[selectedBuiltInIndex].image
    }

    var silhouetteAspect: Float { widthMetres / max(heightMetres, 0.001) }

    // MARK: - Figure tracking (shared model — renderers sync nodes from this)

    @Published var placedFigures: [PlacedStandIn] = []
    @Published var figureCount: Int = 0
    @Published var selectedIndex: Int? = nil
    @Published var isActive: Bool = false
    @Published var isPlacing: Bool = false

    func addFigure(at position: SIMD3<Float>, yaw: Float) {
        placedFigures.append(PlacedStandIn(id: UUID(), position: position, yaw: yaw, heightCM: heightCM))
        figureCount = placedFigures.count
        selectedIndex = placedFigures.count - 1
        isPlacing = false
    }

    func updateFigure(id: UUID, position: SIMD3<Float>, yaw: Float) {
        guard let i = placedFigures.firstIndex(where: { $0.id == id }) else { return }
        placedFigures[i].position = position
        placedFigures[i].yaw = yaw
    }

    func removeFigure(at index: Int) {
        guard index < placedFigures.count else { return }
        placedFigures.remove(at: index)
        figureCount = placedFigures.count
        selectedIndex = placedFigures.isEmpty ? nil : min(index, placedFigures.count - 1)
    }

    func removeAllFigures() {
        placedFigures.removeAll()
        figureCount = 0
        selectedIndex = nil
    }

    // MARK: - Snapshot providers

    /// ARKit mode: returns the (zoom-cropped) ARSCNView snapshot — the still.
    var snapshotProvider: (() -> UIImage?)? = nil
    /// Capture mode: renders the transparent figure overlay at an arbitrary
    /// size (SCNRenderer) so it can be composited onto the AVCapture still.
    var overlayRenderProvider: ((CGSize) -> UIImage?)? = nil
    /// Capture mode: per-figure overlay renders + each figure's camera-space
    /// depth, for still-depth occlusion (each figure masked at its own
    /// distance, using the same camera model as the rendered PNG layer).
    var overlayFigureLayersProvider: ((CGSize) -> [StandInOverlayLayer]?)? = nil

    /// Capture mode: LiDAR depth lookup (screen point, view size → metres).
    /// Wired by QuickViewfinderView to LiDARFocusMeasurer. Capture-mode placement
    /// accepts depth only when it resolves to a plausible floor point.
    var depthRequest: ((CGPoint, CGSize, @escaping (Float?) -> Void) -> Void)? = nil

    var hasSelection: Bool { selectedIndex != nil }

    // MARK: - AR camera FOV / digital zoom

    /// True horizontal FOV of the ARKit camera, published once from frame
    /// intrinsics by the AR coordinator. nil until the first ARFrame arrives.
    @Published var arCameraHFOVDeg: Double? = nil

    /// Current virtual-lens HFOV — fed by QuickViewfinderView (applyZoom).
    @Published var cinemaHFOVDeg: Double = 60

    /// Digital zoom applied to the whole AR view (feed + figures together)
    /// so the virtual lens works while ARKit owns the camera.
    /// > 1: zoom in (longer lens than AR camera).
    /// < 1: shrink the entire feed into the tooWide window, so the window
    ///      shows EVERYTHING the AR camera sees at correct relative scale —
    ///      the full frame then accurately represents the wider cinema FOV.
    ///      (ARKit world tracking only runs on the main wide camera; the
    ///      ultra-wide is not available, so this is the honest rendering.)
    var arDisplayScale: CGFloat {
        guard let ar = arCameraHFOVDeg else { return 1.0 }
        return CGFloat(tan(ar * .pi / 360) / tan(cinemaHFOVDeg * .pi / 360))
    }

    /// True when the virtual lens is wider than the AR camera can show.
    var arFOVClamped: Bool {
        guard let ar = arCameraHFOVDeg else { return false }
        return tan(ar * .pi / 360) / tan(cinemaHFOVDeg * .pi / 360) < 0.999
    }

    /// tan-ratio (AR HFOV / cinema HFOV) — used for the tooWide framing window.
    var arTooWideRatio: Double {
        guard let ar = arCameraHFOVDeg else { return 1.0 }
        return min(1.0, tan(ar * .pi / 360) / tan(cinemaHFOVDeg * .pi / 360))
    }

    // MARK: - Scope feed (set by QuickViewfinderView so scopes stay live in AR)

    /// Sink for AR-frame-derived scope data (histogram, waveform, vectorscope).
    var scopeSink: ((HistogramData, WaveformData, VectorscopeData) -> Void)? = nil
    /// Mirrors the viewfinder's scopeMode != .off — read from the AR session queue.
    var scopesWanted: Bool = false
    /// Which single scope is on screen, so the AR scope path computes only that
    /// one per frame instead of all three. Read from the AR scope queue.
    var activeScope: LiveScopeMode = .off

    /// Full deactivation: pause AR, clear all world state. The next
    /// activation starts a fresh tracking session.
    func deactivate() {
        NotificationCenter.default.post(name: .standInPauseSession, object: nil)
        arSession.pause()
        isActive = false
        isPlacing = false
        removeAllFigures()
        frozenCameraTransform = nil
        floorY = nil
        needsTrackingReset = true
        feedMode = .arkit
    }

    func clearAll() { removeAllFigures() }

    func deleteSelected() {
        if let idx = selectedIndex { removeFigure(at: idx) }
    }

    func nudge(_ delta: SIMD3<Float>) {
        NotificationCenter.default.post(name: .standInNudge, object: delta)
    }
}

// MARK: - Notification names

extension Notification.Name {
    static let standInClearAll       = Notification.Name("standInClearAll")
    static let standInDeleteSelected = Notification.Name("standInDeleteSelected")
    static let standInNudge          = Notification.Name("standInNudge")
    static let standInUpdateTexture  = Notification.Name("standInUpdateTexture")
    static let standInPauseSession   = Notification.Name("standInPauseSession")
}

// MARK: - Built-in silhouette library

/// 17 human stand-in figures extracted from the licensed Adobe Stock
/// silhouette sheet (#70245256, see ATTRIBUTIONS.md) — each re-rendered from
/// the VECTOR source at 4096px height, so the texture stays sharp under any
/// virtual lens. Ships as `Resources/StandIns/standin_NN.png` (full) +
/// `standin_NN_thumb.png` (256px, for picker rows).
struct BuiltInSilhouette: Identifiable {
    let id: Int
    let name: String
    let filename: String

    /// Full-resolution figure texture (system-cached via UIImage(named:)).
    var image: UIImage { Self.load(filename) ?? UIImage() }
    /// Light 256px render for picker rows — never decodes the 4096px master.
    var thumbnail: UIImage { Self.load(filename + "_thumb") ?? image }

    static let all: [BuiltInSilhouette] = (1...17).map { n in
        BuiltInSilhouette(id: n - 1,
                          name: "Figure \(n)",
                          filename: String(format: "standin_%02d", n))
    }

    /// Loads from the bundle whether the build flattened Resources/StandIns/
    /// into the root (synchronized-group builds do) or kept the subdirectory.
    private static func load(_ name: String) -> UIImage? {
        if let img = UIImage(named: name) { return img }
        for dir in [nil, "StandIns", "Resources/StandIns"] {
            if let path = Bundle.main.path(forResource: name, ofType: "png", inDirectory: dir),
               let img = UIImage(contentsOfFile: path) {
                return img
            }
        }
        return nil
    }
}
