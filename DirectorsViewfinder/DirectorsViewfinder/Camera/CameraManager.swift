//
//  CameraManager.swift
//  DirectorsViewfinder
//
//  AVFoundation capture session: live preview, still capture (with depth where
//  available), and short reference video recording.
//
//  Lens switching strategy
//  ───────────────────────
//  We use the widest available virtual back-camera device, preferring
//  builtInTripleCamera (covers ultra-wide + wide + tele on Pro models) so that
//  the full optical zoom range — typically 0.5× … 15× — is accessible through
//  a single videoZoomFactor value.  AVFoundation automatically switches to the
//  best physical lens for the requested factor, so we get optical quality at
//  every stop rather than digital crop.
//
//  FOVEngine computes the required factor; we just apply it here.
//

import AVFoundation
import CoreImage
import UIKit

@MainActor
final class CameraManager: NSObject, ObservableObject {

    nonisolated(unsafe) let session                  = AVCaptureSession()
    nonisolated(unsafe) private let photoOutput      = AVCapturePhotoOutput()
    nonisolated(unsafe) private let movieOutput      = AVCaptureMovieFileOutput()
    /// 32BGRA — scopes only. AVFoundation tone-maps Apple Log → Rec.709 in this format.
    nonisolated(unsafe) private let videoDataOutput  = AVCaptureVideoDataOutput()
    /// 10-bit YCbCr — preserves Apple Log encoding for live LUT preview.
    /// Must be added to the session before querying availableVideoPixelFormatTypes.
    nonisolated(unsafe) private let lutDataOutput    = AVCaptureVideoDataOutput()
    private let lutDataQueue     = DispatchQueue(label: "camera.lutdata.queue", qos: .userInteractive)
    nonisolated(unsafe) private let lutDelegate      = LUTOutputDelegate()

    private let sessionQueue   = DispatchQueue(label: "camera.session.queue",   qos: .userInteractive)
    private let videoDataQueue = DispatchQueue(label: "camera.videodata.queue", qos: .userInitiated)
    /// Separate from sessionQueue so zoom writes are never blocked by configure/startRunning.
    private let zoomQueue      = DispatchQueue(label: "camera.zoom.queue", qos: .userInteractive)

    /// Cached video device — set once during configure(), used for fast zoom writes.
    nonisolated(unsafe) var videoDevice: AVCaptureDevice? = nil
    /// Last zoom factor sent to the device — skip redundant writes.
    nonisolated(unsafe) var lastZoomFactor: CGFloat = 1.0


    @Published var isAuthorized  = false
    @Published var isRunning     = false
    @Published var isRecording   = false
    @Published var supportsDepth = false

    /// Available optical zoom factors on this device (e.g. [0.5, 1, 2, 5]).
    /// Published so the UI can show which physical lenses are available.
    @Published var opticalZoomFactors: [Double] = [1.0]

    /// The real iPhoneCamera spec from the CONFIGURED session device.
    /// Only valid after the session starts — nil until then.
    /// Use this instead of FOVEngine.iPhoneCamera.cached for zoom calculations.
    @Published var configuredCameraSpec: FOVEngine.iPhoneCamera? = nil

    /// DIAGNOSTICS: the ACTUAL `device.videoZoomFactor` read back from the hardware
    /// after each setZoomFactor (may differ from what we commanded if AVFoundation
    /// constrains it). Lets the FOV overlay compare commanded vs. real zoom — the
    /// key signal for "is the phone really at its widest lens when tooWide?".
    @Published var actualZoomFactor: Double = 1.0

    /// True once the session has engaged Apple Log on the capture device.
    @Published var isAppleLogActive: Bool = false

    // MARK: - Signal diagnostic (verify the live feed is real Apple Log)
    /// Human description of the selected LUT pixel format / range — e.g.
    /// "10-bit · video-range · expanded" or "32BGRA fallback (NOT Apple Log)".
    @Published var signalFormatText: String = "—"
    /// Per-frame live-monitor state (graded preview frame + scopes + signal probe). Split
    /// into its OWN ObservableObject so the 30–60fps updates only invalidate the small
    /// monitor child views, NOT the whole viewfinder body. See `LiveMonitor`.
    let monitor = LiveMonitor()
    /// Set true while the Signal diagnostic screen is open so the delegate samples the
    /// center patch (skipped otherwise — it's an extra per-frame render).
    nonisolated(unsafe) var signalProbeWanted: Bool = false

    @Published var lastStill: CapturedStill?
    @Published var lastVideoURL: URL?

    /// Exposed so LiDARFocusMeasurer can trigger depth photo captures.
    nonisolated var exposedPhotoOutput: AVCapturePhotoOutput { photoOutput }

    /// Kept for .API compatibility — no longer used for depth streaming.
    weak var depthMeasurer: LiDARFocusMeasurer?

    /// Set to true only when a live scope is visible. When false the videoDataOutput
    /// delegate drops frames immediately so no @Published updates fire and SwiftUI
    /// does not re-render the viewfinder every 200 ms.
    var scopesEnabled: Bool = false { didSet { updateVideoDataOutput() } }
    // nonisolated(unsafe) mirror so sessionQueue can read without crossing actor boundary
    nonisolated(unsafe) private var scopesActive: Bool = false
    /// nonisolated mirror of `scopesEnabled` (whether scopes are WANTED), so the
    /// capture-recovery path can decide to re-add the scope output without
    /// touching the @MainActor property.
    nonisolated(unsafe) private var scopesWantedMirror: Bool = false
    /// True when the LUT preview output was removed for a still capture (under
    /// 10-bit Apple Log it can conflict with the photo output). Re-added after.
    nonisolated(unsafe) private var lutOutputPausedForCapture: Bool = false

    /// Which single scope the viewfinder is currently showing. The per-frame
    /// delegate computes ONLY this scope, not all three — only one is ever on
    /// screen at a time, so computing the other two is pure wasted work on the
    /// hot path. Mirrored as nonisolated(unsafe) for lock-free reads on the
    /// video data queue (a torn read is harmless: at worst one stale frame).
    nonisolated(unsafe) private var activeScope: LiveScopeMode = .off
    /// Set from the viewfinder whenever the visible scope changes.
    func setActiveScope(_ mode: LiveScopeMode) { activeScope = mode }

    // ── Nonisolated scope accessors for the LUT delegate ──────────────────────
    // The scopes are driven from the LUT output delegate (it has the exact frame
    // the user sees), so it needs lock-free reads of the scope state.
    nonisolated var scopesWanted: Bool { scopesWantedMirror }
    nonisolated var activeScopeMode: LiveScopeMode { activeScope }
    /// Throttles scope computation to the shared interval. Returns true when this
    /// frame should be processed.
    nonisolated func scopeThrottleTick() -> Bool { throttle.shouldProcess() }

    // ── LUT live preview ─────────────────────────────────────────────────────
    /// When non-nil, each video frame is passed through this closure and the result
    /// published to `monitor.latestLUTFrame` for display. Runs on the video data queue;
    /// the closure must be nonisolated-safe (use only value types / actors).
    nonisolated(unsafe) var lutFrameProcessor: ((CIImage) -> CIImage)? = nil
    /// The most recent RAW Apple Log frame (the input to the LUT processor, before
    /// any grade). Stashed so the capture path can run the live pipeline on it
    /// twice — graded + log layers — from the exact frame that was on screen.
    /// nonisolated for lock-free read on the capture queue (a torn read just means
    /// one frame older, which is harmless for a still).
    nonisolated(unsafe) var latestRawAppleLogFrame: CIImage? = nil
    /// True when the LUT overlay feed is active (processor set + videoDataOutput running).
    var lutPreviewEnabled: Bool = false {
        didSet {
            if oldValue != lutPreviewEnabled { updateVideoDataOutput() }
        }
    }

    private func updateVideoDataOutput() {
        scopesActive = scopesEnabled
        scopesWantedMirror = scopesEnabled
        // lutDataOutput is added permanently during configure — no lazy management needed.
        // Only the scope output (videoDataOutput) is managed lazily.
        let needsScopes = scopesEnabled
        guard session.isRunning else { return }
        sessionQueue.async { [weak self] in
            guard let self else { return }
            let already = self.session.outputs.contains(self.videoDataOutput)
            guard needsScopes != already else { return }
            self.session.beginConfiguration()
            if needsScopes {
                if self.session.canAddOutput(self.videoDataOutput) {
                    self.session.addOutput(self.videoDataOutput)
                    // Set videoSettings AFTER adding to session — AVFoundation throws
                    // NSInvalidArgumentException if the output isn't connected yet,
                    // AND if BGRA isn't in availableVideoCVPixelFormatTypes (it may
                    // not be while the session is in 10-bit Apple Log). Pick a
                    // supported format defensively rather than forcing BGRA.
                    self.applyScopeVideoSettings()
                    if let conn = self.videoDataOutput.connection(with: .video),
                       conn.isVideoRotationAngleSupported(90) {
                        conn.videoRotationAngle = 90
                    }
                }
            } else {
                self.session.removeOutput(self.videoDataOutput)
            }
            self.session.commitConfiguration()
        }
    }

    struct CapturedStill {
        /// A display-ready image for immediate UI (live RAW preview from the
        /// embedded thumbnail, or the developed RAW). The persisted master is the
        /// DNG in `rawData` — never this.
        let image: UIImage
        let depth: AVDepthData?
        /// The RAW (DNG) container bytes — the clean master we persist and
        /// develop on demand. Non-nil for RAW captures.
        var rawData: Data? = nil
        /// Two-layer fast capture (no RAW): the GRADED frame (full live pipeline)
        /// and the LOG frame (pipeline minus the film/user LUT). When present, the
        /// capture path saves both as HEICs and the film LUT becomes a toggleable
        /// gallery/report layer. nil for RAW or AR-snapshot captures.
        var gradedLayer: UIImage? = nil
        var logLayer: UIImage? = nil
    }

    /// Why a still capture couldn't fire — surfaced to the UI so we can tell the
    /// user RAW isn't available rather than silently degrading.
    enum CaptureError: Error { case sessionNotReady, connectionInactive, rawUnavailable, noData }

    private var photoCompletion: ((CapturedStill?) -> Void)?
    private var videoCompletion: ((URL?) -> Void)?
    // RAW+preview arrive as TWO delegate callbacks for one shutter press; we
    // accumulate them here (on sessionQueue) and complete once both land.
    nonisolated(unsafe) private var pendingRawData: Data?
    nonisolated(unsafe) private var pendingPreviewImage: UIImage?
    nonisolated(unsafe) private var pendingDepth: AVDepthData?
    nonisolated(unsafe) private var pendingExpectsRaw = false
    nonisolated(unsafe) private var pendingProcessedCount = 0
    // When RAW required a scoped format switch, remember what to restore after
    // the capture completes (RAW and Apple Log 10-bit can't share the session).
    nonisolated(unsafe) private var savedFormatForRAW: AVCaptureDevice.Format?
    nonisolated(unsafe) private var savedColorSpaceForRAW: AVCaptureColorSpace?
    nonisolated(unsafe) private var savedZoomForRAW: CGFloat?
    /// Rotation angle snapshotted at shutter (how the device was held), applied
    /// to the photo connection so the capture matches the live preview.
    nonisolated(unsafe) private var pendingCaptureAngle: CGFloat = 0
    private let throttle = HistogramThrottle(interval: 0.2)

    // MARK: - Permissions & setup

    func requestAccessAndConfigure() {
        AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
            Task { @MainActor in
                self?.isAuthorized = granted
                if granted { self?.configure() }
            }
        }
    }

    private func configure() {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.configureSession()
        }
    }

    // MARK: - Format selection / mode switching

    /// One probed device format and the zoom range it yields once applied. Some
    /// formats are wide-camera-only and force min zoom to 1.0 (dropping the
    /// ultra-wide); others preserve it (min 0.5). The only reliable way to know is
    /// to apply the format and read back `minAvailableVideoZoomFactor`.
    private struct ProbedFormat {
        let format: AVCaptureDevice.Format
        let minZoom: Double
        let width: Int32
        let fov: Float          // videoFieldOfView (HORIZONTAL degrees)
        let appleLog: Bool
        let hlg: Bool
    }

    /// Cache of probe results keyed by device.uniqueID — probing applies activeFormat
    /// repeatedly, so we do it once per device (and never on a running session).
    nonisolated(unsafe) private var _probeCache: [String: [ProbedFormat]] = [:]

    /// Applies each candidate VIDEO format (>=1080p, >=30fps — excludes stills-only
    /// photo formats like 4032×3024 that crash the video session) and records the
    /// resulting min zoom. Cached per device. MUST run with the session stopped.
    nonisolated private func probeFormats(_ device: AVCaptureDevice) -> [ProbedFormat] {
        if let cached = _probeCache[device.uniqueID] { return cached }
        var out: [ProbedFormat] = []
        for fmt in device.formats {
            let d = CMVideoFormatDescriptionGetDimensions(fmt.formatDescription)
            guard d.width >= 1920, d.width <= 4096 else { continue }
            // Must be a real video format (a 30fps+ range) — skips photo-only formats.
            guard fmt.videoSupportedFrameRateRanges.contains(where: { $0.maxFrameRate >= 30 })
            else { continue }
            var minZ = Double.nan
            if (try? device.lockForConfiguration()) != nil {
                device.activeFormat = fmt
                minZ = Double(device.minAvailableVideoZoomFactor)
                device.unlockForConfiguration()
            }
            out.append(ProbedFormat(
                format: fmt, minZoom: minZ, width: d.width,
                fov: fmt.videoFieldOfView,
                appleLog: fmt.supportedColorSpaces.contains(.appleLog),
                hlg: fmt.supportedColorSpaces.contains(.HLG_BT2020)))
        }
        _probeCache[device.uniqueID] = out
        return out
    }

    /// Chooses the device format (the device is already chosen by `selectDevice`):
    /// highest-res Apple Log with the widest field of view. Picks from VIDEO formats
    /// only (photo formats are filtered out).
    nonisolated private func selectFormat(_ device: AVCaptureDevice) -> AVCaptureDevice.Format? {
        let probed = probeFormats(device)
        // Pick the WIDEST field of view first (that's the whole point — minimise
        // letterboxing on wide cinema lenses), then highest resolution as a tiebreak.
        func widest(_ pool: [ProbedFormat]) -> ProbedFormat? {
            pool.max { a, b in a.fov != b.fov ? a.fov < b.fov : a.width < b.width }
        }
        // Apple Log preserved AND widest FOV — no tradeoff (a 106° Apple Log format
        // exists). Fall back to widest video format if somehow no Apple Log format.
        let logs = probed.filter { $0.appleLog }
        let chosen = widest(logs) ?? widest(probed)
        AppLog.camera.debug("[Format] logFormats=\(logs.count) chosen fov=\(chosen?.fov ?? 0, format: .fixed(precision: 1))° width=\(chosen?.width ?? 0)")
        return chosen?.format
    }

    /// Engages Apple Log on the device (caller holds the config lock) and returns
    /// whether Apple Log is now active. Falls back to HLG > P3 > sRGB if unavailable.
    nonisolated private func engageColorSpace(_ device: AVCaptureDevice) -> Bool {
        let spaces = device.activeFormat.supportedColorSpaces
        if spaces.contains(.appleLog) {
            device.activeColorSpace = .appleLog
            return true
        }
        if spaces.contains(.HLG_BT2020) { device.activeColorSpace = .HLG_BT2020 }
        else if spaces.contains(.P3_D65) { device.activeColorSpace = .P3_D65 }
        else { device.activeColorSpace = .sRGB }
        return false
    }

    // MARK: - Processed (display) vs Apple Log live feed

    /// Whether the live LUT feed is currently the iPhone's PROCESSED display video
    /// (true) instead of raw Apple Log (false). Display-referred "Film Look" LUTs
    /// (Rec.709 input) want the processed feed so the iPhone's own ISP — auto-exposure,
    /// auto-WB, tone-mapping, highlight rolloff — normalises the scene; the look then
    /// applies directly to a clean, well-exposed image (robust indoors, no manual chips).
    /// Apple Log stays the feed for log-input prints/Show LUTs, scopes, and Signal check.
    nonisolated(unsafe) private var processedFeedWanted = false
    nonisolated(unsafe) private var processedFeedWideGamut = false

    /// Switch the live LUT feed between Apple Log and the iPhone's PROCESSED display video.
    /// `wide` picks the display gamut for the processed feed: false → sRGB (Rec.709 looks),
    /// true → Display P3 (DCI-P3 looks). Engages the color space without a format switch when
    /// the active format supports one (no FOV change); the LUT output then delivers 32BGRA
    /// display frames the look applies to directly (`LUTOutputDelegate.approximateMode`).
    func setProcessedFeed(_ on: Bool, wide: Bool = false) {
        guard on != processedFeedWanted || (on && wide != processedFeedWideGamut) else { return }
        processedFeedWanted = on
        processedFeedWideGamut = wide
        guard session.isRunning, videoDevice != nil else { return }
        sessionQueue.async { [weak self] in
            guard let self, let device = self.videoDevice else { return }
            self.session.beginConfiguration()
            self.applyFeedColorSpace(device, processed: on, wide: wide)
            self.session.commitConfiguration()
        }
    }

    /// Sets the device color space for the requested feed and reconfigures the LUT output.
    /// `processed` true → a display space (P3 when `wide`, else sRGB) on the active format →
    /// processed video; false → re-engage Apple Log. Runs on sessionQueue in a session config.
    nonisolated private func applyFeedColorSpace(_ device: AVCaptureDevice, processed: Bool, wide: Bool) {
        var appleLogEngaged = false
        do {
            try device.lockForConfiguration()
            if processed {
                // sRGB (Rec.709 primaries) for Rec.709 looks; Display P3 for DCI-P3 looks.
                // Each look cube was baked for its gamut, so match the feed to it.
                let spaces = device.activeFormat.supportedColorSpaces
                let want: [AVCaptureColorSpace] = wide
                    ? [.P3_D65, .sRGB, .HLG_BT2020]
                    : [.sRGB, .P3_D65, .HLG_BT2020]
                if let cs = want.first(where: { spaces.contains($0) }) { device.activeColorSpace = cs }
                // else: active format is log-only — leave as-is; the feed stays log and the
                // look still applies (approximate) but without ISP normalisation.
            } else {
                appleLogEngaged = engageColorSpace(device)
            }
            device.unlockForConfiguration()
        } catch {
            AppLog.camera.error("[Feed] lockForConfiguration failed: \(error.localizedDescription)")
        }
        Task { @MainActor in self.isAppleLogActive = appleLogEngaged }
        applyLUTOutputFormat(appleLogEngaged: appleLogEngaged)
        if let conn = lutDataOutput.connection(with: .video),
           conn.isVideoRotationAngleSupported(90) {
            conn.videoRotationAngle = 90
        }
    }

    /// Configures the `lutDataOutput`'s pixel format + delegate mode for the engaged signal.
    /// `appleLogEngaged` true → pick the best 10-bit Apple Log format (clean log code values);
    /// false → 32BGRA PROCESSED display video the look applies to directly (approximate mode).
    /// Must run on `sessionQueue` with the output connected and the color space already set.
    nonisolated private func applyLUTOutputFormat(appleLogEngaged: Bool) {
        // Query available pixel formats AFTER the color space is engaged.
        // availableVideoPixelFormatTypes is only valid once the output is connected
        // AND the session is running with the final color space active.
        let available: [OSType] = lutDataOutput.availableVideoPixelFormatTypes
            .compactMap { OSType(($0 as NSNumber).uint32Value) }
        AppLog.lut.debug("[LUTOutput] available pixel formats: \(available.map { String(format: "%08x", $0) })")

        // Pick the best supported format by inspecting the FourCC bytes (named constants
        // don't match device-reported values — Apple ships multiple 10-bit 4:2:0 variants
        // with different FourCCs). Score: 10-bit +20, 4:2:0 +10, full-range +5.
        func score(_ fmt: OSType) -> Int {
            let b0 = UInt8((fmt >> 24) & 0xff)
            let b1 = UInt8((fmt >> 16) & 0xff)
            let b2 = UInt8((fmt >>  8) & 0xff)
            let b3 = UInt8( fmt        & 0xff)
            var s = 0
            let is10bit = (b2 == UInt8(ascii: "1") || b1 == UInt8(ascii: "v") ||
                           b0 == UInt8(ascii: "&") || b0 == UInt8(ascii: "-") ||
                           b1 == UInt8(ascii: "f"))
            if is10bit { s += 20 }
            if b3 == UInt8(ascii: "0") { s += 10 }
            let isFullRange = (b0 == UInt8(ascii: "-") ||
                               (b0 == UInt8(ascii: "x") && b1 == UInt8(ascii: "f")))
            if isFullRange { s += 5 }
            return s
        }

        if appleLogEngaged, let best = available.max(by: { score($0) < score($1) }) {
            let isFullRange: Bool = {
                let b0 = UInt8((best >> 24) & 0xff)
                let b1 = UInt8((best >> 16) & 0xff)
                return b0 == UInt8(ascii: "-") || (b0 == UInt8(ascii: "x") && b1 == UInt8(ascii: "f"))
            }()
            let is10bit = score(best) >= 20
            lutDataOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: best]
            lutDelegate.needsVideoRangeExpansion = is10bit && !isFullRange
            lutDelegate.approximateMode = !is10bit
            AppLog.lut.info("[LUTOutput] selected \(String(format: "%08x", best)) — 10bit:\(is10bit) fullRange:\(isFullRange) expansion:\(self.lutDelegate.needsVideoRangeExpansion)")
            let desc = is10bit
                ? "10-bit · \(isFullRange ? "full-range" : "video-range")\(is10bit && !isFullRange ? " · expanded" : "") · Apple Log"
                : "8-bit fallback (approximate — NOT clean Apple Log)"
            Task { @MainActor in self.signalFormatText = desc }
        } else if let bgra32 = available.first(where: { $0 == kCVPixelFormatType_32BGRA })
                           ?? available.first {
            // PROCESSED display video (or 8-bit fallback): apply the look directly to the
            // already-rendered RGB — no Apple Log decode, no range expansion.
            lutDataOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: bgra32]
            lutDelegate.needsVideoRangeExpansion = false
            lutDelegate.approximateMode = true
            AppLog.lut.notice("[LUTOutput] processed/fallback format \(String(format: "%08x", bgra32))")
            Task { @MainActor in
                self.signalFormatText = self.processedFeedWanted
                    ? "Processed display video (looks applied directly)"
                    : "32BGRA fallback — NOT Apple Log"
            }
        } else {
            AppLog.lut.error("[LUTOutput] WARNING: no available pixel formats — videoSettings unset")
            Task { @MainActor in self.signalFormatText = "no pixel format" }
        }
    }

    /// Recomputes the iPhone FOV spec from the device's ACTIVE format and publishes it.
    nonisolated private func publishSpec(_ device: AVCaptureDevice) {
        let switchOvers = device.virtualDeviceSwitchOverVideoZoomFactors.map(\.doubleValue)
        let constituentFactors: [Double] = switchOvers.isEmpty
            ? [1.0] : [device.minAvailableVideoZoomFactor] + switchOvers
        // `videoFieldOfView` is the HORIZONTAL field of view in degrees (verified
        // on-device: the wide camera reports 74.6° = a 24mm-equivalent's HORIZONTAL
        // FOV, not its ~84° diagonal). Use it directly. The previous code treated it
        // as a DIAGONAL and converted it DOWN (106.2°→98.5°), understating the phone's
        // FOV and causing extra letterboxing on wide cinema lenses.
        let hFOVDeg = Double(device.activeFormat.videoFieldOfView)
        let dims    = CMVideoFormatDescriptionGetDimensions(device.activeFormat.formatDescription)
        let aspect  = Double(dims.width) / Double(dims.height)
        let spec    = FOVEngine.iPhoneCamera(
            hFOVDeg: hFOVDeg,
            maxZoom: Double(device.maxAvailableVideoZoomFactor),
            minZoom: Double(device.minAvailableVideoZoomFactor))
        AppLog.camera.debug(
            "[Spec] videoFieldOfView(H)=\(hFOVDeg, format: .fixed(precision: 1))° dims=\(dims.width)x\(dims.height) aspect=\(aspect, format: .fixed(precision: 3)) min=\(spec.minZoom, format: .fixed(precision: 3)) max=\(spec.maxZoom, format: .fixed(precision: 2)) -> hFOV=\(spec.hFOVDeg, format: .fixed(precision: 1))°")
        Task { @MainActor in
            self.opticalZoomFactors   = constituentFactors
            self.configuredCameraSpec = spec
        }
    }

    /// Widest video `videoFieldOfView` (degrees) a device offers across its >=30fps
    /// video formats. On THIS phone every device reports minZoom=1.0 (zoom is relative
    /// to each device's own native FOV), so FOV — not min zoom — is what distinguishes
    /// the ultra-wide (~120°) from the wide (~98°).
    nonisolated private func bestFOV(_ d: AVCaptureDevice) -> Float {
        d.formats
            .filter { $0.videoSupportedFrameRateRanges.contains { $0.maxFrameRate >= 30 } }
            .map { $0.videoFieldOfView }
            .max() ?? d.activeFormat.videoFieldOfView
    }

    /// Discovers the back capture device and logs every candidate's FOV + Apple Log
    /// support (the only reliable source of truth for THIS phone). Prefers the triple
    /// camera — full optical zoom range (wide→tele) + Apple Log.
    nonisolated private func selectDevice() -> AVCaptureDevice? {
        let types: [AVCaptureDevice.DeviceType] = [
            .builtInTripleCamera, .builtInDualWideCamera, .builtInDualCamera,
            .builtInWideAngleCamera, .builtInUltraWideCamera,
        ]
        let devices = AVCaptureDevice.DiscoverySession(
            deviceTypes: types, mediaType: .video, position: .back).devices
        for d in devices {
            let logCount = d.formats.filter { $0.supportedColorSpaces.contains(.appleLog) }.count
            AppLog.camera.debug("[Device enum] \(d.deviceType.rawValue, privacy: .public) fov=\(self.bestFOV(d), format: .fixed(precision: 1))° min=\(d.minAvailableVideoZoomFactor, format: .fixed(precision: 3)) max=\(d.maxAvailableVideoZoomFactor, format: .fixed(precision: 2)) appleLogFormats=\(logCount)")
        }
        // Optical zoom range + Apple Log: the triple (or richest multi-cam), else
        // any Apple-Log-capable device, else whatever is first.
        return devices.first { $0.deviceType == .builtInTripleCamera }
            ?? devices.first { d in d.formats.contains { $0.supportedColorSpaces.contains(.appleLog) } }
            ?? devices.first
    }

    /// Full session setup — extracted so the type-checker doesn't time out
    /// on a single massive closure. nonisolated so it can run on sessionQueue.
    nonisolated private func configureSession() {
        session.beginConfiguration()

        // Idempotent: strip any existing inputs/outputs so this can be safely re-run.
        for i in session.inputs  { session.removeInput(i) }
        for o in session.outputs { session.removeOutput(o) }

        // ── Device ──────────────────────────────────────────────────────────
        guard let device = selectDevice(),
              let input  = try? AVCaptureDeviceInput(device: device) else {
            session.commitConfiguration(); return
        }
        if session.canAddInput(input) { session.addInput(input) }
        videoDevice = device

        // DIAGNOSTICS: device + its zoom range BEFORE we pick a format. A virtual
        // device (triple/dual-wide) reports min=0.5 here when the ultra-wide is a
        // constituent — that is the widest the phone can physically see.
        AppLog.camera.debug(
            "[Device] \(device.localizedName, privacy: .public) type=\(device.deviceType.rawValue, privacy: .public) | PRE-format min=\(device.minAvailableVideoZoomFactor, format: .fixed(precision: 3)) max=\(device.maxAvailableVideoZoomFactor, format: .fixed(precision: 2)) switchovers=\(String(describing: device.virtualDeviceSwitchOverVideoZoomFactors.map(\.doubleValue)), privacy: .public)")
        let appleLogCount = device.formats.filter { $0.supportedColorSpaces.contains(.appleLog) }.count
        AppLog.camera.debug("[Device] formats=\(device.formats.count) appleLogFormats=\(appleLogCount)")

        // Pick the device format (selectFormat probes each candidate's resulting min
        // zoom): highest-res Apple Log with the widest field of view.
        if let fmt = selectFormat(device) {
            if (try? device.lockForConfiguration()) != nil {
                device.activeFormat = fmt
                device.unlockForConfiguration()
                AppLog.camera.debug(
                    "[Format] \(String(describing: CMVideoFormatDescriptionGetDimensions(fmt.formatDescription)), privacy: .public) | POST-format min=\(device.minAvailableVideoZoomFactor, format: .fixed(precision: 3)) max=\(device.maxAvailableVideoZoomFactor, format: .fixed(precision: 2))")
            }
            // Don't set a session preset — we've set the format directly.
        } else if session.canSetSessionPreset(.hd1920x1080) {
            session.sessionPreset = .hd1920x1080
        } else {
            session.sessionPreset = .high
        }

        // ── FOV spec ──────────────────────────────────────────────────────
        publishSpec(device)

        // ── Apple Log ─────────────────────────────────────────────────────
        // Must be set after commitConfiguration + startRunning — do it below.
        var appleLogEngaged = false

        // ── Microphone ────────────────────────────────────────────────────
        if let mic = AVCaptureDevice.default(for: .audio),
           let micInput = try? AVCaptureDeviceInput(device: mic),
           session.canAddInput(micInput) { session.addInput(micInput) }

        // ── Photo output ──────────────────────────────────────────────────
        if session.canAddOutput(photoOutput) {
            session.addOutput(photoOutput)
            photoOutput.isDepthDataDeliveryEnabled = photoOutput.isDepthDataDeliverySupported
            // NOTE: ProRAW is NOT enabled here. isAppleProRAWSupported is
            // format-dependent and is FALSE on the Apple Log format we configure
            // for the live preview (verified on-device). ProRAW is enabled inside
            // switchToRAWFormat(), after switching to a RAW-capable format.
            Task { @MainActor in self.supportsDepth = self.photoOutput.isDepthDataDeliverySupported }
        }
        // NOTE: movieOutput (video recording) is intentionally NOT added to the
        // session. Under 10-bit Apple Log, photoOutput + lutDataOutput (always-on
        // LUT preview) + movieOutput over-subscribes the session and iOS
        // deactivates the photo output's connection (stills fail with
        // "connection inactive"). Video recording is a v2 feature; the
        // startRecording/stopRecording code is kept for then. Re-adding
        // movieOutput in v2 will need a capture-time output reconfiguration.

        // ── Scope output (32BGRA) — added lazily when scopesEnabled ─────────
        // NOTE: do NOT set videoSettings here — the output isn't connected yet and
        // AVFoundation throws NSInvalidArgumentException on unconnected outputs.
        // videoSettings is applied in updateVideoDataOutput() when the output is added.
        videoDataOutput.alwaysDiscardsLateVideoFrames = true
        videoDataOutput.setSampleBufferDelegate(self, queue: videoDataQueue)

        // ── LUT preview output — 10-bit YCbCr ────────────────────────────
        // IMPORTANT: add to session BEFORE querying availableVideoPixelFormatTypes.
        // The property only returns valid values once the output is connected.
        // We add it here permanently (not lazily) so the format list is always valid.
        lutDelegate.manager = self
        lutDataOutput.alwaysDiscardsLateVideoFrames = true
        lutDataOutput.setSampleBufferDelegate(lutDelegate, queue: lutDataQueue)
        if session.canAddOutput(lutDataOutput) {
            session.addOutput(lutDataOutput)
            // Set portrait rotation on the connection
            if let conn = lutDataOutput.connection(with: .video),
               conn.isVideoRotationAngleSupported(90) {
                conn.videoRotationAngle = 90
            }
        }
        // Now the output is connected — query available formats and pick best.
        // Note: availableVideoPixelFormatTypes returns [NSNumber] at runtime;
        // cast handled below in the contains() check.
        session.commitConfiguration()
        session.startRunning()

        // ── Post-start: Apple Log + LUT output format ─────────────────────
        // These must happen AFTER startRunning:
        // 1. Apple Log color space requires the session to be running
        // 2. 10-bit pixel format requires Apple Log to be active first
        // 3. Connection rotation angle must be set on the live connection

        // Set portrait rotation on the now-live lutDataOutput connection
        if let conn = lutDataOutput.connection(with: .video),
           conn.isVideoRotationAngleSupported(90) {
            conn.videoRotationAngle = 90
        }

        // Give the session a moment to stabilise before locking the device.
        // Without this, lockForConfiguration can fail immediately after startRunning.
        Thread.sleep(forTimeInterval: 0.15)

        // Engage the requested feed (no format switching here — that breaks FOV math
        // and orientation). A grade preselected BEFORE the session was running (e.g. a
        // project's default Film/creative look) called setProcessedFeed while
        // session.isRunning was false, so that call only recorded `processedFeedWanted`
        // and returned. Honor it here so the processed (display) feed engages on start
        // instead of Apple Log — otherwise the look renders against log video and looks
        // wrong (the preselected-LUT bug). Manual picks already work because the session
        // is running by then.
        if processedFeedWanted {
            AppLog.camera.debug("[ColorSpace] supported: \(device.activeFormat.supportedColorSpaces.map { $0.rawValue })")
            applyFeedColorSpace(device, processed: true, wide: processedFeedWideGamut)
        } else {
            // Engage Apple Log. engageColorSpace returns whether log is live.
            do {
                try device.lockForConfiguration()
                AppLog.camera.debug("[ColorSpace] supported: \(device.activeFormat.supportedColorSpaces.map { $0.rawValue })")
                appleLogEngaged = engageColorSpace(device)
                AppLog.camera.info("[ColorSpace] appleLog=\(appleLogEngaged)")
                device.unlockForConfiguration()
            } catch {
                AppLog.camera.error("[ColorSpace] lockForConfiguration failed: \(error.localizedDescription)")
            }
            Task { @MainActor in self.isAppleLogActive = appleLogEngaged }

            // Configure the LUT output's pixel format + delegate mode for the engaged signal.
            applyLUTOutputFormat(appleLogEngaged: appleLogEngaged)

            // Re-confirm rotation after format change
            if let conn = lutDataOutput.connection(with: .video),
               conn.isVideoRotationAngleSupported(90) {
                conn.videoRotationAngle = 90
            }
        }

        // Diagnostic: confirm the photo output connection is active now that the
        // session is fully configured. If this logs inactive, the session is
        // still over-subscribed and stills will fail.
        if let photoConn = photoOutput.connection(with: .video) {
            AppLog.capture.info("[Config] photo connection — active:\(photoConn.isActive) enabled:\(photoConn.isEnabled)")
        } else {
            AppLog.capture.error("[Config] photoOutput has NO video connection")
        }

        Task { @MainActor in self.isRunning = true }
    }

    func start() {
        sessionQueue.async { [weak self] in
            guard let self, !self.session.isRunning else { return }
            self.session.startRunning()
            Task { @MainActor in self.isRunning = true }
        }
    }

    func stop() {
        sessionQueue.async { [weak self] in
            guard let self, self.session.isRunning else { return }
            self.session.stopRunning()
            Task { @MainActor in self.isRunning = false }
        }
    }

    /// Stop the session and invoke `completion` on the main thread only AFTER
    /// stopRunning() has returned — i.e. the camera has actually been released.
    /// Used by the Stand In handoff so ARKit doesn't grab the camera while the
    /// AVCaptureSession is still tearing down (which causes err=-17281 churn).
    func stopAndWait(_ completion: @escaping @MainActor () -> Void) {
        sessionQueue.async { [weak self] in
            if let self, self.session.isRunning {
                self.session.stopRunning()
            }
            Task { @MainActor in
                self?.isRunning = false
                completion()
            }
        }
    }

    /// Restart after ARKit owned the camera (Stand In). ARSession.pause()
    /// releases the device asynchronously, so a plain startRunning() can fail
    /// if it races the release — retry with short back-off until it sticks.
    ///
    /// IMPORTANT: the caller must have already paused the ARSession (so the
    /// camera is actually being released) BEFORE calling this — otherwise every
    /// startRunning() attempt collides with ARKit and floods the log with
    /// FigCaptureSourceRemote err=-17281. We bound the attempts and log the
    /// outcome so a stuck handoff is visible rather than silent.
    func restartAfterAR() {
        lastZoomFactor = 0   // device resets zoom; force the next setZoomFactor through
        sessionQueue.async { [weak self] in
            guard let self else { return }
            if self.session.isRunning {
                Task { @MainActor in self.isRunning = true }
                return
            }
            var attempts = 0
            while attempts < 8 {
                self.session.startRunning()
                if self.session.isRunning { break }
                attempts += 1
                Thread.sleep(forTimeInterval: 0.3)
            }
            let ok = self.session.isRunning
            if ok {
                AppLog.camera.info("[Handoff] AVCaptureSession restarted after AR (attempts: \(attempts))")
            } else {
                AppLog.camera.error("[Handoff] AVCaptureSession failed to restart after AR — camera may still be held by ARKit")
            }
            Task { @MainActor in self.isRunning = ok }
        }
    }

    // MARK: - Zoom

    /// Apply a zoom factor to the active virtual device.
    ///
    /// `factor` comes from FOVEngine and is the ratio needed to match the
    /// cinema camera's FOV on this device's sensor.  Values < 1.0 use the
    /// ultra-wide lens; values > 1.0 use wide, tele, etc.  AVFoundation
    /// selects the best physical lens automatically.
    ///
    /// The factor is clamped to [minAvailable, maxAvailable] so callers
    /// don't need to know device limits.
    func setZoomFactor(_ factor: Double, animated: Bool = false) {
        let target = CGFloat(factor)
        zoomQueue.async { [weak self] in
            guard let self, let device = self.videoDevice else { return }

            let minZ    = device.minAvailableVideoZoomFactor
            let maxZ    = device.maxAvailableVideoZoomFactor
            let clamped = min(max(target, minZ), maxZ)

            // DIAGNOSTICS: publish the real device zoom so the FOV overlay can show
            // commanded-vs-actual. Done even on the no-op path below.
            func publishActual() {
                let actual = Double(device.videoZoomFactor)
                Task { @MainActor in self.actualZoomFactor = actual }
            }

            guard abs(clamped - self.lastZoomFactor) > 0.001 else {
                AppLog.camera.debug(
                    "[Zoom] SKIP req=\(target, format: .fixed(precision: 3)) clamped=\(clamped, format: .fixed(precision: 3)) == last=\(self.lastZoomFactor, format: .fixed(precision: 3)) | device=\(device.videoZoomFactor, format: .fixed(precision: 3)) min=\(minZ, format: .fixed(precision: 3)) max=\(maxZ, format: .fixed(precision: 3))")
                publishActual()
                return
            }
            self.lastZoomFactor = clamped

            guard (try? device.lockForConfiguration()) != nil else { return }
            device.cancelVideoZoomRamp()
            if animated {
                device.ramp(toVideoZoomFactor: clamped, withRate: 16.0)
            } else {
                device.videoZoomFactor = clamped
            }
            let switchovers = String(describing: device.virtualDeviceSwitchOverVideoZoomFactors.map(\.doubleValue))
            AppLog.camera.debug(
                "[Zoom] SET req=\(target, format: .fixed(precision: 3)) -> clamped=\(clamped, format: .fixed(precision: 3)) | device=\(device.videoZoomFactor, format: .fixed(precision: 3)) min=\(minZ, format: .fixed(precision: 3)) max=\(maxZ, format: .fixed(precision: 3)) switchovers=\(switchovers, privacy: .public)")
            publishActual()

            // Re-assert Apple Log after every lens switch.
            // AVFoundation resets activeColorSpace to .sRGB when the virtual
            // device switches physical lenses (e.g. wide → ultra-wide).
            // Without this, Apple Log drops silently and the LUT pipeline
            // receives Rec.709-tone-mapped frames instead of log-encoded ones.
            if device.activeColorSpace != .appleLog,
               device.activeFormat.supportedColorSpaces.contains(.appleLog) {
                device.activeColorSpace = .appleLog
            }

            device.unlockForConfiguration()
        }
    }

    // MARK: - Still capture

    /// Frees the photo output's connection when iOS has deactivated it due to
    /// output over-subscription (10-bit Apple Log + photoOutput + lutDataOutput
    /// + scope videoDataOutput). Removes the scope output — the lowest-priority
    /// consumer — which reactivates the photo connection. MUST be called on
    /// sessionQueue. The scope output is re-added by the next updateVideoDataOutput().
    nonisolated private func reactivatePhotoConnection() {
        func photoActive() -> Bool {
            photoOutput.connection(with: .video)?.isActive ?? false
        }
        func settle() {
            var waited = 0
            while waited < 12, !photoActive() {
                Thread.sleep(forTimeInterval: 0.02); waited += 1
            }
        }

        // Step 1: remove the scope output (lowest priority) if present.
        if session.outputs.contains(videoDataOutput) {
            session.beginConfiguration()
            session.removeOutput(videoDataOutput)
            session.commitConfiguration()
            scopesActive = false   // restoreScopesAfterCapture() re-adds it
            settle()
            if photoActive() {
                AppLog.capture.info("[Capture] Photo connection reactivated after removing scope output")
                return
            }
        }

        // Step 2: still inactive — the LUT preview output is the conflict. Pause
        // it for this capture (restoreLUTAfterCapture re-adds it).
        if session.outputs.contains(lutDataOutput) {
            session.beginConfiguration()
            session.removeOutput(lutDataOutput)
            session.commitConfiguration()
            lutOutputPausedForCapture = true
            settle()
            AppLog.capture.info("[Capture] Photo connection after removing LUT output: \(photoActive())")
        }
    }

    /// Re-adds the LUT preview output after a capture that had to remove it.
    nonisolated private func restoreLUTAfterCapture() {
        guard lutOutputPausedForCapture else { return }
        sessionQueue.async { [weak self] in
            guard let self, self.session.isRunning,
                  !self.session.outputs.contains(self.lutDataOutput) else { return }
            self.session.beginConfiguration()
            if self.session.canAddOutput(self.lutDataOutput) {
                self.session.addOutput(self.lutDataOutput)
                if let conn = self.lutDataOutput.connection(with: .video),
                   conn.isVideoRotationAngleSupported(90) {
                    conn.videoRotationAngle = 90
                }
            }
            self.session.commitConfiguration()
            self.lutOutputPausedForCapture = false
        }
    }

    /// Re-adds the scope output after a still capture (if scopes are still
    /// wanted), so the live scope resumes. Each subsequent capture re-heals the
    /// photo connection, so this round-trip is safe. Called from the photo
    /// delegate once the photo has been delivered.
    /// Sets the scope data output's pixel format defensively. The scope
    /// calculators read 32-bit BGRA, so we prefer it — but only if the output
    /// actually lists it in availableVideoCVPixelFormatTypes. Forcing BGRA when
    /// it isn't available throws NSInvalidArgumentException and crashes the app
    /// (seen while the session is in 10-bit Apple Log). If BGRA is absent we
    /// leave videoSettings untouched (output emits its native format); the scope
    /// calculators already no-op on a non-BGRA buffer, so we just skip a frame.
    nonisolated private func applyScopeVideoSettings() {
        let available = videoDataOutput.availableVideoPixelFormatTypes
        if available.contains(where: { $0 == kCVPixelFormatType_32BGRA }) {
            videoDataOutput.videoSettings = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
            ]
        } else {
            AppLog.lut.error("[Scopes] BGRA unavailable on scope output (\(available)); leaving native format")
        }
    }

    nonisolated private func restoreScopesAfterCapture() {
        guard scopesWantedMirror else { return }
        sessionQueue.async { [weak self] in
            guard let self, self.session.isRunning,
                  !self.session.outputs.contains(self.videoDataOutput) else { return }
            self.session.beginConfiguration()
            if self.session.canAddOutput(self.videoDataOutput) {
                self.session.addOutput(self.videoDataOutput)
                self.applyScopeVideoSettings()
                if let conn = self.videoDataOutput.connection(with: .video),
                   conn.isVideoRotationAngleSupported(90) {
                    conn.videoRotationAngle = 90
                }
            }
            self.session.commitConfiguration()
            self.scopesActive = true
        }
    }

    func captureStill(completion: @escaping (CapturedStill?) -> Void) {
        photoCompletion = completion
        // Snapshot the rotation angle NOW (on the caller's actor) so it reflects
        // how the device is held at shutter, then use it on sessionQueue below.
        let captureAngle = Self.captureRotationAngle()
        pendingCaptureAngle = captureAngle

        sessionQueue.async { [weak self] in
            guard let self else { return }

            // Ensure the session is running and photo output has an active, enabled connection
            guard self.session.isRunning else {
                DispatchQueue.main.async { completion(nil) }
                return
            }

            // Check photo output connection
            guard let conn = self.photoOutput.connection(with: .video) else {
                DispatchQueue.main.async { completion(nil) }
                return
            }

            // Ensure connection is active and enabled. Under 10-bit Apple Log the
            // session can only sustain photoOutput + ONE video-data output. When
            // the scope output (videoDataOutput) is also attached, iOS
            // deactivates the photo connection. Recover by removing the scope
            // output for this capture — it gets re-added on the next scope update.
            if !conn.isActive {
                self.reactivatePhotoConnection()
            }
            guard conn.isActive && conn.isEnabled else {
                AppLog.capture.error("[Capture] Photo output connection inactive/disabled after recovery. Active: \(conn.isActive), Enabled: \(conn.isEnabled)")
                DispatchQueue.main.async { completion(nil) }
                return
            }

            // Verify video format is valid. AVCaptureConnection has no `videoFormat`;
            // the format description lives on the connection's input port.
            guard let formatDesc = conn.inputPorts.first(where: { $0.mediaType == .video })?.formatDescription else {
                AppLog.capture.error("[Capture] No video format on photo output connection")
                DispatchQueue.main.async { completion(nil) }
                return
            }

            let dims = CMVideoFormatDescriptionGetDimensions(formatDesc)
            guard dims.width > 0 && dims.height > 0 else {
                AppLog.capture.error("[Capture] Invalid video format dimensions: \(String(describing: dims))")
                DispatchQueue.main.async { completion(nil) }
                return
            }

            // ── RAW capture (v1: true log signal via DNG master) ──────────────
            // We capture RAW so the saved master is the clean sensor signal,
            // developed on demand, Apple-Log-encoded, then run through the
            // AppleLog→CameraLog→LUT pipeline.
            //
            // RAW and the 10-bit Apple Log format are MUTUALLY EXCLUSIVE on this
            // hardware (availableRawPhotoPixelFormatTypes is empty under Apple
            // Log). So if RAW isn't currently offered, do a SCOPED format switch:
            // flip to a RAW-capable format for this shot, then restore Apple Log
            // in finishCapture(). The brief preview hitch is unavoidable.
            self.savedFormatForRAW = nil
            self.savedColorSpaceForRAW = nil
            if self.bestRawPixelFormat() == nil {
                self.switchToRAWFormat()
                // availableRawPhotoPixelFormatTypes can lag the commit — poll
                // briefly so a timing race doesn't cause a false "unavailable".
                var waited = 0
                while self.bestRawPixelFormat() == nil && waited < 10 {
                    Thread.sleep(forTimeInterval: 0.05)   // up to ~0.5s total
                    waited += 1
                }
            }
            let rawType = self.bestRawPixelFormat()
            guard let rawType else {
                // Only dump diagnostics on the failure path now that RAW works.
                self.dumpRAWDiagnostics(stage: "RAW UNAVAILABLE")
                AppLog.capture.error("[Capture] RAW unavailable even after format switch — see diagnostics above.")
                self.restoreFormatAfterRAW()
                DispatchQueue.main.async { completion(nil) }
                return
            }

            // Embed a JPEG/HEIF thumbnail in the DNG and use it for the instant
            // preview, so the UI doesn't block on RAW development.
            let settings: AVCapturePhotoSettings
            if let previewCodec = self.photoOutput.availablePhotoCodecTypes.first {
                settings = AVCapturePhotoSettings(
                    rawPixelFormatType: rawType,
                    processedFormat: [AVVideoCodecKey: previewCodec]
                )
            } else {
                settings = AVCapturePhotoSettings(rawPixelFormatType: rawType)
            }

            settings.isDepthDataDeliveryEnabled = self.photoOutput.isDepthDataDeliveryEnabled

            // Match the photo connection's rotation to the CURRENT physical
            // device orientation — the SAME mapping the live preview uses, which
            // is why the preview always looks right. Previously this was
            // hardcoded to 90, so captures taken in landscapeLeft (needs 0) or
            // landscapeRight (needs 180) came out rotated. The app is
            // landscape-locked at the UI level, but the device can be held either
            // way, so we read the real orientation here.
            let captureAngle = self.pendingCaptureAngle
            if let conn = self.photoOutput.connection(with: .video),
               conn.isVideoRotationAngleSupported(captureAngle) {
                conn.videoRotationAngle = captureAngle
            }

            // Reset the two-callback accumulator for this shutter press.
            self.pendingRawData = nil
            self.pendingPreviewImage = nil
            self.pendingDepth = nil
            self.pendingExpectsRaw = true
            self.pendingProcessedCount = 0

            // Capture photo
            self.photoOutput.capturePhoto(with: settings, delegate: self)
        }
    }

    /// Picks a RAW pixel format the photo output can currently deliver, if any.
    /// Prefers Apple ProRAW (Bayer + Apple processing) when enabled, else the
    /// first plain Bayer RAW. Returns nil when no RAW format is available on the
    /// active session — the caller treats that as "RAW unavailable".
    /// One-shot diagnostics dump explaining the RAW availability state. Printed
    /// before/after the format switch so we can see WHY RAW is or isn't offered.
    nonisolated private func dumpRAWDiagnostics(stage: String) {
        let raws = photoOutput.availableRawPhotoPixelFormatTypes
        let procs = photoOutput.availablePhotoPixelFormatTypes
        let codecs = photoOutput.availablePhotoCodecTypes.map { $0.rawValue }
        let proRAWSupported = photoOutput.isAppleProRAWSupported
        let proRAWEnabled = photoOutput.isAppleProRAWEnabled

        // How many device formats advertise RAW-capable photo description at all.
        let rawCapableFormats = videoDevice?.formats.filter { fmt in
            // A format is RAW-capable if its highResolution/photo dimensions are
            // backed by a Bayer description. We can't query RAW per-format
            // directly, so report color-space + dimensions for the candidates.
            fmt.supportedColorSpaces.contains(.sRGB)
        }.count ?? 0

        let activeDims = videoDevice.map {
            CMVideoFormatDescriptionGetDimensions($0.activeFormat.formatDescription)
        }
        let activeCS = videoDevice?.activeColorSpace.rawValue ?? -1
        let outputs = session.outputs.map { String(describing: type(of: $0)) }

        AppLog.capture.notice("""
        [RAWDiag \(stage)] \
        rawTypes=\(raws) \
        procTypes=\(procs.count) \
        codecs=\(codecs) \
        proRAW supported=\(proRAWSupported) enabled=\(proRAWEnabled) \
        activeFmt=\(activeDims.map { "\($0.width)x\($0.height)" } ?? "nil") \
        activeColorSpace=\(activeCS) (0=sRGB 1=P3 2=HLG_BT2020 3=appleLog) \
        sRGB-capable formats=\(rawCapableFormats) \
        attachedOutputs=\(outputs)
        """)
    }

    /// Scoped switch to a RAW-capable device format for a single capture.
    /// Remembers the current format + color space to restore afterwards. Picks a
    /// format that maximizes still resolution; RAW availability is verified by
    /// the caller via bestRawPixelFormat() after this returns. Runs on
    /// sessionQueue (same queue as captureStill's body).
    nonisolated private func switchToRAWFormat() {
        guard let device = videoDevice else { return }
        savedFormatForRAW = device.activeFormat
        savedColorSpaceForRAW = device.activeColorSpace
        // Preserve the virtual-lens zoom — switching formats resets
        // videoZoomFactor to 1.0 (full wide sensor), which is why RAW captures
        // ignored the selected focal length. We re-apply it on the RAW format
        // below and restore it afterwards.
        savedZoomForRAW = device.videoZoomFactor

        // Prefer the highest-res format that is NOT the Apple Log 10-bit one —
        // RAW/Bayer is offered on the standard high-res photo formats. Rank by
        // photo dimensions.
        let candidate = device.formats
            .filter { fmt in
                // Skip formats whose ONLY color space is Apple Log (those are the
                // ones blocking RAW). Standard formats support sRGB/P3.
                fmt.supportedColorSpaces.contains(.sRGB) || fmt.supportedColorSpaces.contains(.P3_D65)
            }
            .max(by: { a, b in
                let da = CMVideoFormatDescriptionGetDimensions(a.formatDescription)
                let db = CMVideoFormatDescriptionGetDimensions(b.formatDescription)
                return Int(da.width) * Int(da.height) < Int(db.width) * Int(db.height)
            })

        guard let fmt = candidate else { return }
        // CRITICAL: isAppleProRAWSupported is FORMAT-DEPENDENT — it's false on the
        // Apple Log format and only becomes true AFTER we switch to this photo
        // format. So we must set the format FIRST, then enable ProRAW, all inside
        // ONE session configuration transaction (enabling ProRAW requires a
        // session begin/commitConfiguration, not just a device lock).
        session.beginConfiguration()
        do {
            try device.lockForConfiguration()
            device.activeFormat = fmt
            if fmt.supportedColorSpaces.contains(.sRGB) {
                device.activeColorSpace = .sRGB
            }
            // Re-apply the virtual-lens zoom on the RAW format so the DNG is
            // cropped to the framed focal length, not the full wide sensor.
            // (activeFormat assignment resets videoZoomFactor to 1.0.)
            if let z = savedZoomForRAW {
                let clamped = min(max(z, device.minAvailableVideoZoomFactor),
                                  device.maxAvailableVideoZoomFactor)
                device.videoZoomFactor = clamped
            }
            device.unlockForConfiguration()
        } catch {
            AppLog.capture.error("[Capture] RAW format switch lock failed: \(error.localizedDescription)")
        }
        // Now that the active format is RAW-capable, ProRAW support flips true —
        // enable it so availableRawPhotoPixelFormatTypes populates.
        if photoOutput.isAppleProRAWSupported {
            photoOutput.isAppleProRAWEnabled = true
        }
        session.commitConfiguration()
        AppLog.capture.info("[Capture] Scoped switch to RAW format + ProRAW enabled (proRAWSupported=\(self.photoOutput.isAppleProRAWSupported)).")
    }

    /// Restores the Apple Log format/color space saved by switchToRAWFormat().
    /// Disables ProRAW first (it's incompatible with the Apple Log format), all
    /// inside one session configuration transaction.
    nonisolated private func restoreFormatAfterRAW() {
        guard let device = videoDevice, let fmt = savedFormatForRAW else { return }
        session.beginConfiguration()
        // ProRAW must be off before returning to the Apple Log format.
        if photoOutput.isAppleProRAWEnabled {
            photoOutput.isAppleProRAWEnabled = false
        }
        do {
            try device.lockForConfiguration()
            device.activeFormat = fmt
            if let cs = savedColorSpaceForRAW,
               fmt.supportedColorSpaces.contains(cs) {
                device.activeColorSpace = cs
            }
            // Restore the virtual-lens zoom on the live preview format so the
            // viewfinder doesn't jump to wide after a capture.
            if let z = savedZoomForRAW {
                let clamped = min(max(z, device.minAvailableVideoZoomFactor),
                                  device.maxAvailableVideoZoomFactor)
                device.videoZoomFactor = clamped
                lastZoomFactor = clamped
            }
            device.unlockForConfiguration()
        } catch {
            AppLog.camera.error("[Capture] Restore-after-RAW lock failed: \(error.localizedDescription)")
        }
        session.commitConfiguration()
        AppLog.camera.info("[Capture] Restored Apple Log format + zoom after RAW capture.")
        savedFormatForRAW = nil
        savedColorSpaceForRAW = nil
        savedZoomForRAW = nil
    }

    /// Maps the current physical device orientation to the AVFoundation capture
    /// rotation angle — the SAME mapping CameraPreview uses for the live feed, so
    /// captures match the preview. Landscape-locked UI still allows the device to
    /// be held landscapeLeft or landscapeRight, which need different angles.
    /// @MainActor because it reads UIDevice; captureStill calls it on the main
    /// actor (before dispatching to sessionQueue) and snapshots the result.
    @MainActor static func captureRotationAngle() -> CGFloat {
        rotationAngle(for: UIDevice.current.orientation)
    }

    /// Pure mapping (device orientation → capture rotation angle), extracted so
    /// it's unit-testable without a device. Mirrors CameraPreview's mapping.
    nonisolated static func rotationAngle(for orientation: UIDeviceOrientation) -> CGFloat {
        switch orientation {
        case .portrait:           return 90
        case .portraitUpsideDown: return 270
        case .landscapeLeft:      return 0
        case .landscapeRight:     return 180
        default:                  return 0   // flat/unknown → assume landscape home-right
        }
    }

    nonisolated private func bestRawPixelFormat() -> OSType? {
        let types = photoOutput.availableRawPhotoPixelFormatTypes
        // Prefer an Apple ProRAW format (the only RAW the iPhone back camera
        // offers); fall back to the first plain Bayer type if present.
        if let proRAW = types.first(where: { AVCapturePhotoOutput.isAppleProRAWPixelFormat($0) }) {
            return proRAW
        }
        return types.first
    }

    // MARK: - Video capture

    func startRecording(completion: @escaping (URL?) -> Void) {
        guard !movieOutput.isRecording else { return }
        videoCompletion = completion
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("mov")
        movieOutput.startRecording(to: url, recordingDelegate: self)
        isRecording = true
    }

    func stopRecording() {
        guard movieOutput.isRecording else { return }
        movieOutput.stopRecording()
    }

}

// MARK: - Photo delegate

extension CameraManager: AVCapturePhotoCaptureDelegate {
    // A RAW+preview capture invokes this TWICE: once with the RAW photo
    // (isRawPhoto == true → DNG master) and once with the processed preview
    // (display image). We stash each, then finish once the expected pieces have
    // arrived. Runs on the photo output's internal queue.
    nonisolated func photoOutput(_ output: AVCapturePhotoOutput,
                                 didFinishProcessingPhoto photo: AVCapturePhoto,
                                 error: Error?) {
        if let error = error {
            AppLog.capture.error("[Photo] Error: \(error.localizedDescription)")
            finishCapture(failed: true)
            return
        }

        if photo.isRawPhoto {
            // DNG container bytes — the clean master we persist.
            pendingRawData = photo.fileDataRepresentation()
            if pendingDepth == nil { pendingDepth = photo.depthData }
            if pendingRawData == nil {
                AppLog.capture.error("[Photo] RAW photo had no fileDataRepresentation")
            }
        } else {
            // Processed preview — instant display image while RAW develops later.
            pendingProcessedCount += 1
            if let data = photo.fileDataRepresentation(),
               let img = UIImage(data: data)?.normalizedOrientation() {
                pendingPreviewImage = img
            }
            if pendingDepth == nil { pendingDepth = photo.depthData }
        }

        // Complete once we have the RAW master AND at least one processed preview.
        if pendingRawData != nil && pendingProcessedCount > 0 {
            finishCapture(failed: false)
        }
    }

    nonisolated private func finishCapture(failed: Bool) {
        let raw     = pendingRawData
        let preview = pendingPreviewImage
        let depth   = pendingDepth

        // Clear accumulator state.
        pendingRawData = nil
        pendingPreviewImage = nil
        pendingDepth = nil
        pendingExpectsRaw = false
        pendingProcessedCount = 0

        // Restore Apple Log if we did a scoped switch for this shot. Do it on the
        // session queue so it doesn't race the live preview reconfiguration.
        if savedFormatForRAW != nil {
            sessionQueue.async { [weak self] in self?.restoreFormatAfterRAW() }
        }

        Task { @MainActor in
            // A RAW master is required (fail-loud policy). The preview image is a
            // convenience; if it's missing we hand back a 1x1 placeholder and the
            // UI develops the RAW for display.
            guard !failed, let raw else {
                self.photoCompletion?(nil)
                self.photoCompletion = nil
                return
            }
            let display = preview ?? UIImage()
            let result = CapturedStill(image: display, depth: depth, rawData: raw)
            self.lastStill = result
            self.photoCompletion?(result)
            self.photoCompletion = nil
        }
        restoreScopesAfterCapture()
        restoreLUTAfterCapture()
    }
}

// MARK: - Live video data delegate

extension CameraManager: AVCaptureVideoDataOutputSampleBufferDelegate {
    // The live scopes are now driven from the LUT output delegate, which has the
    // exact frame the user sees (graded when the LUT is on, log otherwise). This
    // output's frames are no longer used for scopes — the delegate is a no-op.
    // (The output is still attached/detached by the existing session lifecycle;
    // leaving the delegate avoids a wider refactor of that code.)
    nonisolated func captureOutput(_ output: AVCaptureOutput,
                                   didOutput sampleBuffer: CMSampleBuffer,
                                   from connection: AVCaptureConnection) {
        // Intentionally empty — see note above.
    }
}

// MARK: - LUT output delegate (10-bit YCbCr — genuine Apple Log encoding)

final class LUTOutputDelegate: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    weak var manager: CameraManager?
    /// When true, the buffer is 32BGRA Rec.709 (Apple Log not available).
    /// The grade LUT is applied directly to the display signal — visually approximate only.
    var approximateMode: Bool = false
    /// When true, the buffer is 10-bit video-range YCbCr.
    /// Luma [64–940] out of 1023 maps to float [0.0625, 0.919] — must expand to [0, 1]
    /// before the LUT cube is indexed, otherwise results are overexposed / clipped.
    var needsVideoRangeExpansion: Bool = false

    /// Colour-management OFF so the signal probe reads RAW code values (no implicit decode).
    static let probeContext = CIContext(options: [.workingColorSpace: NSNull()])

    // Reusable range-expansion filter (avoids per-frame allocation).
    // CIColorMatrix: out = in * slope + bias
    //   10-bit video range: black = 64/1023, white = 940/1023
    //   slope = 1.0 / (940/1023 - 64/1023) = 1023/876 ≈ 1.1678
    //   bias  = -(64/1023) * slope = -64/876 ≈ -0.0731
    private let rangeExpansionFilter: CIFilter = {
        let slope = Float(1023.0 / 876.0)
        let bias  = Float(-64.0  / 876.0)
        let sv = CIVector(x: CGFloat(slope), y: 0, z: 0, w: 0)
        let f = CIFilter(name: "CIColorMatrix")!
        f.setValue(sv,                                                 forKey: "inputRVector")
        f.setValue(CIVector(x: 0, y: CGFloat(slope), z: 0, w: 0),    forKey: "inputGVector")
        f.setValue(CIVector(x: 0, y: 0, z: CGFloat(slope), w: 0),    forKey: "inputBVector")
        f.setValue(CIVector(x: 0, y: 0, z: 0, w: 1),                 forKey: "inputAVector")
        f.setValue(CIVector(x: CGFloat(bias), y: CGFloat(bias),
                            z: CGFloat(bias), w: 0),                  forKey: "inputBiasVector")
        return f
    }()

    nonisolated func captureOutput(_ output: AVCaptureOutput,
                                   didOutput sampleBuffer: CMSampleBuffer,
                                   from connection: AVCaptureConnection) {
        guard let mgr = manager,
              let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let processor = mgr.lutFrameProcessor   // nil when the LUT is disabled

        // YCbCr pixel buffers require a YCbCr→RGB matrix conversion when creating
        // a CIImage. The .colorSpace option controls both which matrix is used AND
        // whether a transfer function (gamma/log decode) is applied.
        //
        // For Apple Log 10-bit (BT.2020 primaries, Apple Log transfer function):
        //   We need BT.2020 primaries for the correct YCbCr→RGB matrix, but we must
        //   NOT decode any transfer function — the LUTs expect raw Apple Log code values.
        //   itur_2020_HLG and itur_2020 both decode their respective TFs before handing
        //   off to the LUT, which maps 18% gray from 0.489 down to ~0.249 — wrong region.
        //   linearITUR_2020 = BT.2020 primaries + LINEAR transfer (gamma=1) — correct.
        //   CI uses BT.2020 matrix for YCbCr→RGB but passes code values through unchanged.
        //
        // For 32BGRA approximate mode (already RGB):
        //   NSNull = no conversion, values pass through as-is.
        //
        // Rotate 90° CCW to portrait — videoRotationAngle metadata does NOT rotate bytes.
        let colorSpaceOption: Any = approximateMode
            ? NSNull()
            : (CGColorSpace(name: CGColorSpace.linearITUR_2020) as Any? ?? NSNull())
        var raw = CIImage(cvPixelBuffer: pixelBuffer,
                          options: [.colorSpace: colorSpaceOption]).oriented(.left)

        // Video-range expansion: remap [0.0625, 0.919] → [0.0, 1.0] so the LUT
        // cube is indexed across its full input range.
        if needsVideoRangeExpansion {
            rangeExpansionFilter.setValue(raw, forKey: kCIInputImageKey)
            if let expanded = rangeExpansionFilter.outputImage {
                raw = expanded.cropped(to: raw.extent)
            }
        }

        // Stash the raw Apple Log frame so a still capture can re-run the live
        // pipeline on it (graded + log layers) — same pixels that were on screen.
        mgr.latestRawAppleLogFrame = raw

        // Signal diagnostic: sample the un-graded center patch's RAW code value so the
        // user can verify the feed is real Apple Log (18% gray ⇒ ≈0.49). Only while the
        // diagnostic screen is open (extra per-frame render), throttled with the scopes.
        if mgr.signalProbeWanted, mgr.scopeThrottleTick() {
            let e = raw.extent
            let side = min(e.width, e.height) * 0.15
            let center = CGRect(x: e.midX - side/2, y: e.midY - side/2, width: side, height: side)
            let avg = raw.clamped(to: center).applyingFilter("CIAreaAverage",
                                                             parameters: [kCIInputExtentKey: CIVector(cgRect: center)])
            var px: [Float] = [0, 0, 0, 0]
            Self.probeContext.render(avg, toBitmap: &px, rowBytes: 16,
                                     bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                                     format: .RGBAf, colorSpace: nil)
            let code = SIMD3<Float>(px[0], px[1], px[2])
            Task { @MainActor in mgr.monitor.liveCenterCode = code }
        }

        // LUT preview (only when enabled).
        var processed: CIImage? = nil
        if let processor {
            let p = processor(raw)
            processed = p
            Task { @MainActor in mgr.monitor.latestLUTFrame = p }
        }

        // Scopes analyse the SAME signal the user sees:
        //   • LUT enabled  → the graded `processed` frame.
        //   • LUT disabled → the clean look the native preview shows, i.e. the
        //     Apple-Log `raw` decoded to a Rec.709 display signal.
        // This makes the LUT toggle double as the scope source toggle, exactly
        // like a monitor with built-in scopes downstream of the display path.
        feedScopes(mgr: mgr, processed: processed, rawAppleLog: raw)
    }

    /// Renders the on-screen signal into a small BGRA buffer and runs the active
    /// scope calculator. Throttled via the manager's shared throttle.
    nonisolated private func feedScopes(mgr: CameraManager, processed: CIImage?, rawAppleLog: CIImage) {
        guard mgr.scopesWanted else { return }
        let scope = mgr.activeScopeMode
        guard scope != .off else { return }
        guard mgr.scopeThrottleTick() else { return }

        // The on-screen signal: graded `processed` when the LUT is on, else the
        // clean Apple-Log frame (display-decoded inside scopeBGRA).
        guard let bgra = LUTOutputDelegate.scopeBGRA(from: processed ?? rawAppleLog,
                                                     isProcessed: processed != nil) else { return }

        Self.diagnoseScopeBuffer(bgra, isProcessed: processed != nil)

        switch scope {
        case .off: return
        case .histogram:
            let h = HistogramCalculator.compute(fromBGRA: bgra)
            Task { @MainActor in mgr.monitor.liveHistogram = h }
        case .waveform:
            // GPU path: scatter-accumulate the whole frame into a waveform
            // texture on the GPU (no CPU pixel loop) — smooth + lag-free.
            let metal = WaveformMetal.shared
            let luma: CGImage?
            let rgb: CGImage?
            if metal.isAvailable, let imgs = metal.makeImages(from: bgra) {
                luma = imgs.luma
                rgb  = imgs.rgb
            } else {
                // Fallback: CPU bitmap (older devices / Metal unavailable).
                let w = WaveformCalculator.compute(fromBGRA: bgra)
                luma = WaveformBitmap.image(channels: [(w.luma, 1, 1, 1)])
                rgb  = WaveformBitmap.image(channels: [
                    (w.red,   1.0,  0.18, 0.18),
                    (w.green, 0.18, 1.0,  0.30),
                    (w.blue,  0.30, 0.45, 1.0),
                ])
            }
            Task { @MainActor in
                mgr.monitor.liveWaveformLuma = luma
                mgr.monitor.liveWaveformRGB = rgb
            }
        case .vectorscope:
            let v = VectorscopeCalculator.compute(fromBGRA: bgra)
            Task { @MainActor in mgr.monitor.liveVectorscope = v }
        }
    }

    // One-shot-ish diagnostic: logs the converted scope buffer's RGB at a few
    // sample points so we can confirm on-device that the vectorscope/waveform
    // input is sane display-referred Rec.709 (mid-gray ≈ 110–140, not crushed
    // log ≈ 90, not clipped). Throttled to ~once / 2s.
    nonisolated(unsafe) private static var lastDiagTime: CFTimeInterval = 0
    nonisolated private static func diagnoseScopeBuffer(_ pb: CVPixelBuffer, isProcessed: Bool) {
        let now = CACurrentMediaTime()
        guard now - lastDiagTime > 2.0 else { return }
        lastDiagTime = now
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard CVPixelBufferGetPixelFormatType(pb) == kCVPixelFormatType_32BGRA,
              let base = CVPixelBufferGetBaseAddress(pb) else {
            AppLog.lut.error("[ScopeDiag] buffer not BGRA")
            return
        }
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
        let bpr = CVPixelBufferGetBytesPerRow(pb)
        let ptr = base.assumingMemoryBound(to: UInt8.self)
        func sample(_ x: Int, _ y: Int) -> String {
            let p = y * bpr + x * 4
            return "(\(ptr[p+2]),\(ptr[p+1]),\(ptr[p]))"   // R,G,B from BGRA
        }
        let mode = isProcessed ? "GRADED" : "LOG-decoded"
        AppLog.lut.info("[ScopeDiag] \(mode) \(w)x\(h) center=\(sample(w/2, h/2)) tl=\(sample(w/8, h/8)) br=\(sample(w*7/8, h*7/8))")
    }

    // Shared CIContext + reusable BGRA pool for scope conversion.
    private static let scopeCtx = CIContext(options: [.cacheIntermediates: false])
    nonisolated(unsafe) private static var scopePool: CVPixelBufferPool?
    nonisolated(unsafe) private static var scopeDims = (w: 0, h: 0)
    private static let rec709 =
        CGColorSpace(name: CGColorSpace.itur_709) ?? CGColorSpaceCreateDeviceRGB()

    /// Renders a display-referred CIImage into a pooled ~640px BGRA buffer for the
    /// scope calculators. `isProcessed` images are already display-referred (the
    /// LUT output); a non-processed image is raw Apple Log and gets log→Rec.709
    /// decoded by tagging the source as BT.2020 and rendering to Rec.709.
    nonisolated static func scopeBGRA(from image: CIImage, isProcessed: Bool) -> CVPixelBuffer? {
        let ext = image.extent
        guard ext.width > 0, ext.height > 0, ext.width.isFinite, ext.height.isFinite else { return nil }
        let targetW = min(640, Int(ext.width))
        let scale = CGFloat(targetW) / ext.width
        let targetH = max(1, Int(ext.height * scale))

        if scopePool == nil || scopeDims.w != targetW || scopeDims.h != targetH {
            let attrs: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: targetW,
                kCVPixelBufferHeightKey as String: targetH,
                kCVPixelBufferIOSurfacePropertiesKey as String: [:],
            ]
            var pool: CVPixelBufferPool?
            CVPixelBufferPoolCreate(nil, nil, attrs as CFDictionary, &pool)
            scopePool = pool
            scopeDims = (targetW, targetH)
        }
        guard let pool = scopePool else { return nil }
        var out: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &out) == kCVReturnSuccess,
              let dst = out else { return nil }

        var ci = image
        // Normalise origin to (0,0) then scale to the buffer size.
        ci = ci.transformed(by: CGAffineTransform(translationX: -ext.minX, y: -ext.minY))
              .transformed(by: CGAffineTransform(scaleX: scale, y: scale))

        if isProcessed {
            // Already display-referred RGB — render as-is into the Rec.709 buffer.
            scopeCtx.render(ci, to: dst, bounds: CGRect(x: 0, y: 0, width: targetW, height: targetH),
                            colorSpace: rec709)
        } else {
            // Raw Apple Log code values → scene-linear (analytic decode), then
            // render that linear signal into the Rec.709 buffer so CI applies the
            // display OETF. The scope then reads the clean look the operator sees,
            // not the lifted/desaturated log curve.
            let linear = AppleLogTransfer.decodeToLinear(ci)
            scopeCtx.render(linear, to: dst, bounds: CGRect(x: 0, y: 0, width: targetW, height: targetH),
                            colorSpace: rec709)
        }
        return dst
    }
}

// MARK: - Movie delegate

extension CameraManager: AVCaptureFileOutputRecordingDelegate {
    nonisolated func fileOutput(_ output: AVCaptureFileOutput,
                                didFinishRecordingTo outputFileURL: URL,
                                from connections: [AVCaptureConnection],
                                error: Error?) {
        Task { @MainActor in
            self.isRecording  = false
            self.lastVideoURL = error == nil ? outputFileURL : nil
            self.videoCompletion?(error == nil ? outputFileURL : nil)
            self.videoCompletion = nil
        }
    }
}

// MARK: - Preview snapshot helper

extension AVCaptureSession {
    /// Grabs a still image from the first active video preview layer connected to this session.
    /// Used to freeze the last good frame during a physical lens switch.
    func previewSnapshot() -> UIImage? {
        // Walk the app's key window to find the AVCaptureVideoPreviewLayer.
        guard let window = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .flatMap({ $0.windows })
            .first(where: { $0.isKeyWindow }),
              let previewLayer = findPreviewLayer(in: window.layer)
        else { return nil }

        let bounds = previewLayer.bounds
        guard bounds.width > 0, bounds.height > 0 else { return nil }

        let renderer = UIGraphicsImageRenderer(size: bounds.size)
        return renderer.image { ctx in
            previewLayer.render(in: ctx.cgContext)
        }
    }

    private func findPreviewLayer(in layer: CALayer) -> AVCaptureVideoPreviewLayer? {
        if let preview = layer as? AVCaptureVideoPreviewLayer, preview.session === self {
            return preview
        }
        for sublayer in layer.sublayers ?? [] {
            if let found = findPreviewLayer(in: sublayer) { return found }
        }
        return nil
    }
}

// MARK: - Throttle

final class HistogramThrottle: @unchecked Sendable {
    private let interval: CFTimeInterval
    private let lock     = NSLock()
    private var lastTime = CFAbsoluteTimeGetCurrent()

    init(interval: CFTimeInterval) { self.interval = interval }

    func shouldProcess() -> Bool {
        lock.lock(); defer { lock.unlock() }
        let now = CFAbsoluteTimeGetCurrent()
        guard now - lastTime >= interval else { return false }
        lastTime = now
        return true
    }
}
