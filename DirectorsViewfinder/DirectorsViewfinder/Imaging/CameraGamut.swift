//
//  CameraGamut.swift
//  DirectorsViewfinder
//
//  Per-camera gamut emulation. The RAW develop is scene-linear in sRGB/Rec.709
//  primaries; to emulate a camera we convert into that camera's native RGB
//  primaries before applying its log curve. Combined, the gamut + log curve are
//  what make an ALEXA look like an ALEXA and a VENICE look like a VENICE.
//
//  We store each camera's published RGB→XYZ (D65) "NPM" matrix and compose
//  `sRGB → XYZ → cameraRGB` in code (= sRGB_to_XYZ then inverse(camera_NPM)).
//  Storing primaries rather than pre-composed matrices keeps transcription risk
//  low and makes corrections a single-matrix edit.
//
//  Matrices are row-major 3×3 applied to a column vector [R,G,B]ᵀ.
//

import CoreImage
import simd

enum CameraGamut {

    // MARK: Reference matrices

    /// sRGB / Rec.709 (D65) linear RGB → CIE XYZ. Standard, exact.
    static let srgbToXYZ = simd_float3x3(rows: [
        SIMD3<Float>(0.4123908, 0.3575843, 0.1804808),
        SIMD3<Float>(0.2126390, 0.7151687, 0.0721923),
        SIMD3<Float>(0.0193308, 0.1191948, 0.9505322),
    ])

    /// ITU-R BT.2020 (D65) linear RGB → CIE XYZ. The iPhone Apple Log container's
    /// primaries (and ≈ Fujifilm F-Gamut). Standard, exact.
    static let rec2020ToXYZ = simd_float3x3(rows: [
        SIMD3<Float>(0.6369580, 0.1446169, 0.1688810),
        SIMD3<Float>(0.2627002, 0.6779981, 0.0593017),
        SIMD3<Float>(0.0000000, 0.0280727, 1.0609851),
    ])

    /// A gamut label → its RGB→XYZ (D65) matrix, covering Rec.2020 / Rec.709 plus the
    /// camera `specs`. nil for an unknown/unverified gamut (caller skips the rotation).
    static func rgbToXYZ(gamut: String) -> simd_float3x3? {
        switch gamut {
        case "Rec.2020":          return rec2020ToXYZ
        case "Rec.709", "sRGB":   return srgbToXYZ
        default:                  return specs[gamut].flatMap { $0.verified ? $0.rgbToXYZ : nil }
        }
    }

    /// Linear RGB matrix rotating `fromGamut` primaries → `toGamut` primaries (both D65,
    /// so the gray axis is preserved — no white-balance shift). nil when the gamuts match
    /// or either is unknown. e.g. Rec.2020 → ARRI Wide Gamut 3 for the iPhone→print conform.
    static func matrix(fromGamut: String, toGamut: String) -> simd_float3x3? {
        guard fromGamut != toGamut,
              let f = rgbToXYZ(gamut: fromGamut),
              let t = rgbToXYZ(gamut: toGamut) else { return nil }
        return t.inverse * f
    }

    /// Camera native RGB (D65) → XYZ "NPM" matrices, from published primaries.
    /// `verified` gates use; unverified cameras skip the gamut step (log only).
    struct GamutSpec { let rgbToXYZ: simd_float3x3; let verified: Bool }

    /// Keyed by the `colorGamut` label on CameraColorProfile.
    static let specs: [String: GamutSpec] = [
        // ARRI Wide Gamut 3 → XYZ (D65). Published ARRI AWG3 NPM.
        "ARRI Wide Gamut 3": GamutSpec(rgbToXYZ: simd_float3x3(rows: [
            SIMD3<Float>( 0.638008,  0.214704,  0.097744),
            SIMD3<Float>( 0.291954,  0.823841, -0.115795),
            SIMD3<Float>( 0.002798, -0.067034,  1.153294),
        ]), verified: true),
        // ARRI Wide Gamut 4 (ALEXA 35) → XYZ (D65).
        "ARRI Wide Gamut 4": GamutSpec(rgbToXYZ: simd_float3x3(rows: [
            SIMD3<Float>( 0.704858,  0.129760,  0.115837),
            SIMD3<Float>( 0.254524,  0.781477, -0.036001),
            SIMD3<Float>( 0.0,       0.0,       1.089057),
        ]), verified: true),
        // Sony S-Gamut3.Cine → XYZ (D65). Published Sony NPM.
        "S-Gamut3.Cine": GamutSpec(rgbToXYZ: simd_float3x3(rows: [
            SIMD3<Float>( 0.599084,  0.248925,  0.102541),
            SIMD3<Float>( 0.215075,  0.885740, -0.100815),
            SIMD3<Float>(-0.032066, -0.027658,  1.148752),
        ]), verified: true),
        // Panasonic V-Gamut → XYZ (D65). Published Panasonic NPM.
        "V-Gamut": GamutSpec(rgbToXYZ: simd_float3x3(rows: [
            SIMD3<Float>( 0.679644,  0.152211,  0.118600),
            SIMD3<Float>( 0.260686,  0.774894, -0.035580),
            SIMD3<Float>(-0.009310, -0.004612,  1.102980),
        ]), verified: true),
        // RED Wide Gamut RGB → XYZ (D65). Published RED NPM.
        "REDWideGamutRGB": GamutSpec(rgbToXYZ: simd_float3x3(rows: [
            SIMD3<Float>( 0.735275,  0.068609,  0.146571),
            SIMD3<Float>( 0.286694,  0.842979, -0.129673),
            SIMD3<Float>(-0.079681, -0.347343,  1.516081),
        ]), verified: true),
        // Canon Cinema Gamut / Blackmagic Wide Gamut Gen5 — NOT YET VERIFIED.
        // Left out so those cameras skip the gamut step (log curve only) until
        // their matrices are confirmed.
    ]

    /// linear-sRGB → camera-native-RGB matrix for a gamut label, or nil when the
    /// gamut is unverified/unknown (caller then applies log only, no gamut shift).
    static func srgbToCameraRGB(gamutLabel: String) -> simd_float3x3? {
        guard let spec = specs[gamutLabel], spec.verified else { return nil }
        let xyzToCamera = spec.rgbToXYZ.inverse
        return xyzToCamera * srgbToXYZ
    }

    // MARK: Apply

    /// Applies a 3×3 linear color matrix to a CIImage via CIColorMatrix (one
    /// filter, GPU-accelerated). Bias is zero; alpha untouched.
    ///
    /// CIColorMatrix's inputRVector holds the coefficients producing the OUTPUT
    /// red channel from input (r,g,b,a) — i.e. the matrix's first ROW. simd is
    /// column-major, so we derive each output channel's coefficients by probing
    /// the matrix with the R/G/B basis vectors (robust to indexing convention).
    static func apply(_ m: simd_float3x3, to image: CIImage) -> CIImage {
        let er = m * SIMD3<Float>(1, 0, 0)   // output for pure-red input
        let eg = m * SIMD3<Float>(0, 1, 0)   // output for pure-green input
        let eb = m * SIMD3<Float>(0, 0, 1)   // output for pure-blue input
        // Row i coefficients = (er[i], eg[i], eb[i]).
        let f = CIFilter(name: "CIColorMatrix")!
        f.setValue(image, forKey: kCIInputImageKey)
        f.setValue(CIVector(x: CGFloat(er.x), y: CGFloat(eg.x), z: CGFloat(eb.x), w: 0), forKey: "inputRVector")
        f.setValue(CIVector(x: CGFloat(er.y), y: CGFloat(eg.y), z: CGFloat(eb.y), w: 0), forKey: "inputGVector")
        f.setValue(CIVector(x: CGFloat(er.z), y: CGFloat(eg.z), z: CGFloat(eb.z), w: 0), forKey: "inputBVector")
        f.setValue(CIVector(x: 0, y: 0, z: 0, w: 1), forKey: "inputAVector")
        f.setValue(CIVector(x: 0, y: 0, z: 0, w: 0), forKey: "inputBiasVector")
        return f.outputImage ?? image
    }
}
