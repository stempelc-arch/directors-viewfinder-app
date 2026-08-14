//
//  StandInLensGate.swift
//  DirectorsViewfinder
//
//  Pure lens-compatibility math for Stand In (AR) mode.
//
//  Stand In renders through ARKit, which only runs on the phone's main wide
//  camera — a virtual lens wider than the AR camera's FOV cannot be shown
//  faithfully. This gate decides which lenses in the current selection are
//  usable while Stand In is active, where a zoom range must be clamped, and
//  what the user-facing warnings say. No UIKit/ARKit so it's unit-testable.
//

import Foundation

enum StandInLensGate {

    /// Minimum (AR HFOV / cinema HFOV) tan-ratio Stand In can represent —
    /// the same threshold the live `arZoomRatio` is checked against.
    static let minTanRatio = 0.999

    /// True when a virtual lens framing `cinemaHFOVDeg` fits inside the AR camera.
    static func isCompatible(cinemaHFOVDeg: Double, arHFOVDeg: Double) -> Bool {
        tan(arHFOVDeg * .pi / 360) / tan(cinemaHFOVDeg * .pi / 360) >= minTanRatio
    }

    /// The focals from `focals` that are TOO WIDE for the AR camera, in order.
    /// `hfovDeg` maps a focal length to the cinema HFOV it frames (the caller
    /// wires in FOVEngine + the resolved lens's anamorphic squeeze).
    static func incompatible(focals: [Double],
                             arHFOVDeg: Double,
                             hfovDeg: (Double) -> Double) -> [Double] {
        focals.filter { !isCompatible(cinemaHFOVDeg: hfovDeg($0), arHFOVDeg: arHFOVDeg) }
    }

    /// Compatible focal nearest to `target`, or nil when none fits.
    static func nearestCompatible(to target: Double,
                                  in focals: [Double],
                                  arHFOVDeg: Double,
                                  hfovDeg: (Double) -> Double) -> Double? {
        focals.filter { isCompatible(cinemaHFOVDeg: hfovDeg($0), arHFOVDeg: arHFOVDeg) }
              .min { abs($0 - target) < abs($1 - target) }
    }

    /// Shortest compatible focal length, derived analytically from one sample:
    /// for a fixed format/aspect/squeeze, tan(hfov/2) = C / focal, so
    /// C = sample · tan(hfov(sample)/2) and the boundary sits at
    /// C · minTanRatio / tan(arHFOV/2). Nudged up 0.5% so the result lands
    /// safely inside the compatible range (no boundary flapping).
    static func minCompatibleFocalMM(sampleFocalMM: Double,
                                     sampleHFOVDeg: Double,
                                     arHFOVDeg: Double) -> Double {
        let c = sampleFocalMM * tan(sampleHFOVDeg * .pi / 360)
        return c * minTanRatio / tan(arHFOVDeg * .pi / 360) * 1.005
    }

    /// User-facing warning lines composed when Stand In is enabled.
    /// - incompatibleMM: chip focals disabled while Stand In is on
    /// - zoomFloorMM/zoomTeleMM: usable range when the active lens is a zoom
    ///   whose wide end is too wide for AR
    /// - snappedToMM: focal Stand In auto-switched to because the previous
    ///   one was too wide
    /// - lutActive: a grade is selected — the AR live view is ungraded but
    ///   the LUT is still baked into every capture
    static func enableWarningLines(incompatibleMM: [Double],
                                   zoomFloorMM: Double? = nil,
                                   zoomTeleMM: Double? = nil,
                                   snappedToMM: Double? = nil,
                                   lutActive: Bool) -> [String] {
        var lines: [String] = []
        if !incompatibleMM.isEmpty {
            let list = incompatibleMM.map { "\(Int($0.rounded()))mm" }.joined(separator: ", ")
            lines.append("Too wide for Stand In (disabled): \(list)")
        }
        if let floor = zoomFloorMM, let tele = zoomTeleMM {
            lines.append("Zoom limited to \(Int(floor.rounded()))–\(Int(tele.rounded()))mm")
        }
        if let snapped = snappedToMM {
            lines.append("Switched to \(Int(snapped.rounded()))mm")
        }
        if lutActive {
            lines.append("LUT still records to captures — the live view is ungraded")
        }
        return lines
    }

    /// Warning shown when a disabled (too-wide) lens chip is tapped.
    static let blockedLensMessage = "Too wide for Stand In — disable Stand In to use this lens"
}
