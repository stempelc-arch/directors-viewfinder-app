//
//  VolumeButtonControl.swift
//  DirectorsViewfinder
//
//  Routes the hardware VOLUME buttons to lens / zoom control in the viewfinder,
//  driven by SwiftUI's `.onCameraCaptureEvent` (the events arrive in the view).
//
//    • Volume UP   (secondary capture event) → wider (shorter focal length)
//    • Volume DOWN (primary capture event)   → longer (longer focal length)
//    • A short PRESS steps one lens (prime preset) / nudges a zoom.
//    • HOLDING ramps continuously — a smooth, frame-synced zoom on a zoom lens
//      (CADisplayLink), or scrubs through the prime presets.
//
//  `.onCameraCaptureEvent` is the supported way to repurpose the hardware buttons:
//  adopting it overrides the system's default "volume button = shutter" behavior
//  for a foreground capture app, so the buttons no longer take a photo. It reports
//  `.began` / `.ended` phases, which this controller turns into tap-vs-hold.
//
//  NOTE on direction: the capture-event API exposes two physical buttons as
//  "primary" / "secondary", not a literal up/down. On this device primary = volume
//  down and secondary = volume up; the viewfinder maps them accordingly. (Which
//  physical button is "up" can depend on how the phone is held in landscape.)
//

import SwiftUI
import AVKit
import QuartzCore

/// Normalized button phase, decoupled from `AVCaptureEventPhase` so the controller
/// carries no availability annotations.
enum HardwareButtonPhase {
    case began, ended, cancelled

    @available(iOS 17.2, *)
    init(_ phase: AVCaptureEventPhase) {
        switch phase {
        case .began:     self = .began
        case .ended:     self = .ended
        case .cancelled: self = .cancelled
        @unknown default: self = .cancelled
        }
    }
}

/// Owns the tap-vs-hold timing for the volume buttons. The viewfinder supplies the
/// action closures (refreshed every render via `VolumeActionRefresher` so they read
/// the latest focal/zoom state). A short press is a tap (one step); holding past
/// `holdDelay` starts a continuous zoom ramp (zoom lenses, frame-synced via
/// CADisplayLink) or a repeating preset step (primes). Main-thread only.
final class VolumeLensController: NSObject {
    enum Direction { case wider, longer }

    /// One discrete step (short press): step a prime preset / nudge a zoom.
    var onStep: (Direction) -> Void = { _ in }
    /// Repeating discrete step while held — prime lenses (no continuous zoom).
    var onHoldStep: (Direction) -> Void = { _ in }
    /// Continuous ramp tick while held — zoom lenses. `dt` is the frame time in seconds.
    var onHoldRamp: (Direction, _ dt: Double) -> Void = { _, _ in }
    /// Whether the active lens is a continuous zoom.
    var isZoomLens: () -> Bool = { false }

    /// A press must outlast this to count as a hold; shorter is a tap. Kept short so
    /// a held zoom starts almost immediately.
    private let holdDelay: TimeInterval = 0.15
    /// Cadence for stepping through prime presets while held.
    private let primeTickInterval: TimeInterval = 0.26

    private var holdStartTimer: Timer?
    private var primeTimer: Timer?
    private var displayLink: CADisplayLink?
    private var heldDirection: Direction = .wider
    private var lastFrameTime: CFTimeInterval = 0
    private var didEnterHold = false

    func handle(_ direction: Direction, phase: HardwareButtonPhase) {
        switch phase {
        case .began:
            cancelTimers()
            didEnterHold = false
            heldDirection = direction
            holdStartTimer = Timer.scheduledTimer(withTimeInterval: holdDelay, repeats: false) { [weak self] _ in
                self?.enterHold()
            }
        case .ended:
            // A press that never crossed into hold is a tap → one step.
            if !didEnterHold { onStep(direction) }
            cancelTimers()
        case .cancelled:
            cancelTimers()
        }
    }

    /// Stop any in-flight timing (call when the viewfinder goes away).
    func cancelTimers() {
        holdStartTimer?.invalidate(); holdStartTimer = nil
        primeTimer?.invalidate();     primeTimer = nil
        displayLink?.invalidate();    displayLink = nil
        didEnterHold = false
    }

    private func enterHold() {
        didEnterHold = true
        holdStartTimer = nil
        if isZoomLens() {
            // Frame-synced ramp: smooth on ProMotion, and dt-scaled so the speed is
            // independent of refresh rate.
            lastFrameTime = CACurrentMediaTime()
            let link = CADisplayLink(target: self, selector: #selector(rampTick(_:)))
            link.add(to: .main, forMode: .common)
            displayLink = link
        } else {
            onHoldStep(heldDirection)
            primeTimer = Timer.scheduledTimer(withTimeInterval: primeTickInterval, repeats: true) { [weak self] _ in
                guard let self else { return }
                self.onHoldStep(self.heldDirection)
            }
        }
    }

    @objc private func rampTick(_ link: CADisplayLink) {
        let now = CACurrentMediaTime()
        let dt = min(now - lastFrameTime, 1.0 / 30.0)   // clamp hitches
        lastFrameTime = now
        onHoldRamp(heldDirection, dt)
    }
}

/// A zero-size, non-interactive view whose only job is to refresh the controller's
/// action closures every render, so the hold ramp always reads the latest viewfinder
/// state (focal length, zoom range) rather than a stale snapshot.
struct VolumeActionRefresher: UIViewRepresentable {
    let controller: VolumeLensController
    var onStep: (VolumeLensController.Direction) -> Void
    var onHoldStep: (VolumeLensController.Direction) -> Void
    var onHoldRamp: (VolumeLensController.Direction, Double) -> Void
    var isZoomLens: () -> Bool

    func makeUIView(context: Context) -> UIView {
        let v = UIView(frame: .zero)
        v.isUserInteractionEnabled = false
        wire()
        return v
    }

    func updateUIView(_ uiView: UIView, context: Context) { wire() }

    private func wire() {
        controller.onStep = onStep
        controller.onHoldStep = onHoldStep
        controller.onHoldRamp = onHoldRamp
        controller.isZoomLens = isZoomLens
    }
}
