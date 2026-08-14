//
//  WhiteBalanceNeutralizer.swift
//  DirectorsViewfinder
//
//  White-patch auto white balance. The print LUTs' D55/D60/D65 variants ARE the white-
//  balance intention (D55 warm … D65 neutral); for that to read accurately the LUT must
//  receive a NEUTRAL input. The iPhone's auto-WB leaves a mild cast, so a neutral scene
//  reads warm through the (neutral) D65 print. This estimates the scene illuminant from
//  the brightest near-neutral region (sky / clouds / white — the white-patch assumption,
//  robust on exteriors and won't de-green a grass-heavy frame the way gray-world would)
//  and returns the per-channel linear gains that rotate it to neutral. Applied to the
//  scene-linear BEFORE the LUT, so D65 then renders neutral and D55 still reads warm.
//

import simd

/// Per-channel linear white-balance gains (luma-preserving when ≈ neutral). Persisted on
/// captures so the gallery/report reproduce what was framed.
struct WBGains: Equatable, Codable {
    var r: Float = 1
    var g: Float = 1
    var b: Float = 1
    static let identity = WBGains()
    var isIdentity: Bool { abs(r - 1) < 1e-3 && abs(g - 1) < 1e-3 && abs(b - 1) < 1e-3 }
    var simd: SIMD3<Float> { SIMD3(r, g, b) }
}

enum WhiteBalanceNeutralizer {

    /// Estimate neutralizing gains from scene-linear samples (the iPhone's Rec.2020 feed).
    /// White-patch: keep the BRIGHT, LOW-SATURATION samples (a neutral reference like sky),
    /// average them → the illuminant, then gains = meanChannel / illuminantChannel so that
    /// reference goes neutral while overall luma is preserved. Falls back to identity when
    /// there's no usable neutral (e.g. a fully saturated frame). Gains are clamped to a
    /// sane range so a bad estimate can't wildly tint the image.
    static func estimate(linearSamples samples: [SIMD3<Float>]) -> WBGains {
        guard !samples.isEmpty else { return .identity }

        // Luma of each sample; threshold = the 80th percentile (the "bright" set).
        let lumas = samples.map { 0.2126 * $0.x + 0.7152 * $0.y + 0.0722 * $0.z }
        let sorted = lumas.sorted()
        let brightCut = sorted[Int(Double(sorted.count - 1) * 0.80)]
        guard brightCut > 1e-4 else { return .identity }

        // Average the bright + near-neutral samples (saturation below a cap).
        var sum = SIMD3<Float>(0, 0, 0); var count = 0
        for s in samples {
            let luma = 0.2126 * s.x + 0.7152 * s.y + 0.0722 * s.z
            guard luma >= brightCut else { continue }
            let mx = max(s.x, max(s.y, s.z)), mn = min(s.x, min(s.y, s.z))
            let sat = mx > 1e-4 ? (mx - mn) / mx : 0
            // Keep tinted-but-white-ish samples (an illuminant cast on white is moderately
            // saturated) while rejecting clearly coloured objects (grass/foliage sat ≫ 0.4).
            guard sat < 0.35 else { continue }
            sum += s; count += 1
        }
        guard count >= 3 else { return .identity }       // not enough neutral reference
        let illum = sum / Float(count)
        guard illum.x > 1e-4, illum.y > 1e-4, illum.z > 1e-4 else { return .identity }

        // Luma-preserving neutralizing gains, clamped.
        let mean = (illum.x + illum.y + illum.z) / 3
        func clamp(_ v: Float) -> Float { min(max(v, 0.5), 2.0) }
        return WBGains(r: clamp(mean / illum.x), g: clamp(mean / illum.y), b: clamp(mean / illum.z))
    }

    /// Exponential smoothing toward a new estimate (avoids per-frame WB flicker).
    static func smoothed(_ current: WBGains, toward target: WBGains, rate: Float = 0.15) -> WBGains {
        WBGains(r: current.r + (target.r - current.r) * rate,
                g: current.g + (target.g - current.g) * rate,
                b: current.b + (target.b - current.b) * rate)
    }
}
