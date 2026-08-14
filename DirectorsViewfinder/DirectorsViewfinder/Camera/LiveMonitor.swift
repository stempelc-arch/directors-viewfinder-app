//
//  LiveMonitor.swift
//  DirectorsViewfinder
//
//  Per-frame live-monitor state — the graded preview frame, the live scopes, and the
//  signal-probe code value — split OUT of `CameraManager` into its own ObservableObject.
//
//  WHY: these update at 30–60 fps. `ObservableObject` invalidation is all-or-nothing —
//  any `@Published` write fires `objectWillChange`, re-evaluating EVERY view observing
//  the object. With these on `CameraManager` (owned by `QuickViewfinderView` as a
//  `@StateObject`), the entire ~2,500-line viewfinder body re-rendered every frame while
//  grading or scopes were on, which starved discrete interactions (lens switch / LUT tap)
//  and made the UI feel laggy. Only the small monitor child views observe THIS object, so
//  the big body no longer rebuilds at frame rate.
//

import CoreImage
import CoreGraphics
import simd

@MainActor
final class LiveMonitor: ObservableObject {
    /// The most recent graded frame from the LUT pipeline, for the Metal preview overlay.
    @Published var latestLUTFrame: CIImage? = nil

    /// Average RAW code value (0–1) of a center patch of the un-graded Apple Log feed
    /// (Signal diagnostic). Only updated while the Signal screen is open.
    @Published var liveCenterCode: SIMD3<Float> = .zero

    // Live scope data — only one of these is computed per frame (the visible scope).
    @Published var liveHistogram   = HistogramData.empty
    @Published var liveWaveform    = WaveformData.empty
    @Published var liveVectorscope = VectorscopeData.empty
    /// Pre-rendered waveform trace images (built on the video queue so the view just blits).
    @Published var liveWaveformLuma: CGImage? = nil
    @Published var liveWaveformRGB:  CGImage? = nil
}
