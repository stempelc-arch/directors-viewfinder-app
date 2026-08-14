//
//  SceneConditioner.swift
//  DirectorsViewfinder
//
//  Scene CONDITIONING — the missing piece that makes film/look LUTs read correctly on the
//  iPhone, indoors as well as out.
//
//  Every print/look LUT is a FINISHING curve authored for a KNOWN input signal: mid-gray
//  sitting at scene-linear 0.18 and a NEUTRAL white point. A cinema DP delivers exactly
//  that by exposing the camera and setting white balance. The iPhone instead runs full
//  auto-exposure + auto-WB, so the signal that reaches the LUT floats: outdoors the auto
//  metering happens to park mid-gray near 0.18 (prints look fine), but indoors — lower
//  light, mixed/tungsten illuminants — mid-gray lands elsewhere and the cast survives, so
//  the LUT's steep midtone curve crushes / washes and the colour reads wrong.
//
//  Conditioning normalizes the feed back to that canonical reference input BEFORE the LUT:
//    1. EXPOSURE ANCHOR — a scene-linear scalar gain so the metered mid-gray returns to
//       0.18 (the level the LUT expects).
//    2. WHITE BALANCE — per-channel scene-linear gains that neutralize the illuminant
//       (see `WhiteBalanceNeutralizer`; hardware AWB feeds it on device).
//
//  Both are plain scene-linear gains, so they combine into ONE diagonal transform applied
//  on scene-linear inside `LutGradePipeline.conform` — the same shared stage the WB path
//  already used — which means live preview, capture, gallery and report all condition
//  identically by construction. This works for bundled AND user-uploaded LUTs: once the
//  signal is conformed to the reference input, any correctly-classified LUT lands right.
//

import simd

/// The combined pre-LUT scene-linear conditioning: an exposure anchor + a white balance.
/// Persisted on captures so a gallery re-grade reproduces what was framed.
struct SceneConditioning: Equatable, Codable {
    /// Scene-linear scalar gain that anchors the metered mid-gray to 0.18.
    var exposureGain: Float = 1
    /// Per-channel scene-linear white-balance gains (neutralize the illuminant).
    var wb: WBGains = .identity

    static let identity = SceneConditioning()

    var isIdentity: Bool { abs(exposureGain - 1) < 1e-3 && wb.isIdentity }

    /// The single per-channel scene-linear gain (WB × exposure) the pipeline applies.
    var linearGains: SIMD3<Float> { wb.simd * exposureGain }
}

enum SceneConditioner {

    /// The scene-linear value film/look LUTs are authored to receive mid-gray at (18% gray).
    static let referenceMidGray: Float = 0.18

    /// Default clamp on the auto exposure anchor: ±2 stops. Keeps it an exposure ASSIST —
    /// it nudges a mis-metered scene back toward where the LUT expects it without fully
    /// flattening creative exposure (a genuinely dark scene shouldn't be forced to mid-gray).
    static let defaultStopRange: Float = 2

    /// Estimate the scene-linear exposure gain that moves the metered mid-gray to `target`.
    ///
    /// The "key" of the scene is its LOG-AVERAGE luminance (geometric mean) — the same
    /// photographically-grounded central tendency a reflected light meter approximates and
    /// Reinhard tone-mapping uses. Anchoring it to 0.18 is the classic 18%-gray exposure
    /// assumption, derived (no eyeballed values). Gain is clamped to ±`stops` so a single
    /// extreme region can't blow the whole frame.
    static func estimateExposureGain(linearSamples samples: [SIMD3<Float>],
                                     target: Float = referenceMidGray,
                                     stops: Float = defaultStopRange) -> Float {
        guard !samples.isEmpty else { return 1 }

        // Log-average luminance (geometric mean). eps avoids log(0) on crushed blacks.
        let eps: Float = 1e-4
        var logSum: Float = 0
        for s in samples {
            let luma = 0.2126 * s.x + 0.7152 * s.y + 0.0722 * s.z
            logSum += log(max(luma, 0) + eps)
        }
        let key = exp(logSum / Float(samples.count))
        // Noise floor: a black / near-lightless frame has no mid-gray to anchor — leave it
        // alone rather than cranking +2 stops of noise. ~9 stops under 0.18.
        guard key > 1e-3 else { return 1 }

        let gain = target / key
        let hi = pow(2, stops), lo = pow(2, -stops)
        return min(max(gain, lo), hi)
    }

    /// Exponential smoothing toward a new gain (avoids per-frame exposure pumping). Smooths
    /// in the LOG (stops) domain so the response is perceptually even across the range.
    static func smoothedGain(_ current: Float, toward target: Float, rate: Float = 0.15) -> Float {
        let c = log2(max(current, 1e-4)), t = log2(max(target, 1e-4))
        return pow(2, c + (t - c) * rate)
    }
}
