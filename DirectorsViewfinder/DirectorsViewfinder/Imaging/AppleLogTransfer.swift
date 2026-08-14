//
//  AppleLogTransfer.swift
//  DirectorsViewfinder
//
//  Apple Log opto-electronic transfer function (OETF) and its inverse, from
//  Apple's "Apple Log Profile" white paper. We use the forward (linear → Apple
//  Log) encode to bring developed RAW into the SAME Apple-Log space the live
//  sensor feed uses, so the existing pipeline (AppleLog → CameraLog → LUT) and
//  camera switching apply to RAW captures unchanged.
//
//  Published parameters (normalized linear L in scene-referred space):
//      R0 = -0.05641088, Rt = 0.01, c = 47.28711236,
//      β  =  0.00964052, γ  = 0.08550479, δ = 0.69336945
//
//  Encode (linear L → signal V):
//      V = 0                         , L <  R0
//      V = c · (L − R0)²             , R0 ≤ L < Rt
//      V = γ · log2(L + β) + δ       , L ≥ Rt
//

import CoreImage
import Foundation

enum AppleLogTransfer {

    // White-paper constants.
    static let R0: Float = -0.05641088
    static let Rt: Float =  0.01
    static let c:  Float = 47.28711236
    static let beta:  Float = 0.00964052
    static let gamma: Float = 0.08550479
    static let delta: Float = 0.69336945

    /// Forward OETF for a single scene-linear sample → Apple Log signal (0…1+).
    /// Pure Swift mirror of the GPU kernel, used for tests and reference.
    static func encode(_ L: Float) -> Float {
        if L < R0 { return 0 }
        if L < Rt { return c * (L - R0) * (L - R0) }
        return gamma * log2(L + beta) + delta
    }

    /// Inverse (Apple Log signal → scene-linear). Provided for completeness/tests.
    static func decode(_ V: Float) -> Float {
        let Pt = c * (Rt - R0) * (Rt - R0)
        if V < 0 { return R0 }
        if V < Pt { return sqrt(V / c) + R0 }
        return powf(2, (V - delta) / gamma) - beta
    }

    /// A CIColorKernel that encodes a scene-linear CIImage to Apple Log per
    /// channel. Built once — kernel compilation is expensive.
    static let encodeKernel: CIColorKernel? = {
        // Core Image Metal-style color kernel. Applied per RGBA sample; alpha
        // passes through. Mirrors `encode(_:)` above.
        // CIKL color kernel. A helper function encodes one channel; we call it
        // per-channel (CIKL handles scalar branches reliably; per-channel calls
        // avoid loop/indexing edge cases). log2 = log(x)/log(2).
        let src = """
        float encChan(float x) {
            float R0 = -0.05641088;
            float Rt =  0.01;
            float c  = 47.28711236;
            float b  = 0.00964052;
            float g  = 0.08550479;
            float d  = 0.69336945;
            if (x < R0) { return 0.0; }
            if (x < Rt) { return c * (x - R0) * (x - R0); }
            return g * (log(x + b) / log(2.0)) + d;
        }
        kernel vec4 encodeAppleLog(__sample s) {
            return vec4(encChan(s.r), encChan(s.g), encChan(s.b), s.a);
        }
        """
        return CIColorKernel(source: src)
    }()

    /// Encodes a scene-linear CIImage to Apple Log. Returns the input unchanged
    /// if the kernel failed to compile (defensive — never crash a capture).
    static func encodeToAppleLog(_ image: CIImage) -> CIImage {
        guard let kernel = encodeKernel else { return image }
        return kernel.apply(extent: image.extent,
                            roiCallback: { _, rect in rect },
                            arguments: [image]) ?? image
    }

    /// Inverse kernel: Apple Log code values → scene-linear. Used by the live
    /// scopes to recover a display-referable image from the log feed when no
    /// LUT is applied (so the scope reads the clean look, not crushed log).
    static let decodeKernel: CIColorKernel? = {
        let src = """
        float decChan(float v) {
            float R0 = -0.05641088;
            float Rt =  0.01;
            float c  = 47.28711236;
            float b  = 0.00964052;
            float g  = 0.08550479;
            float d  = 0.69336945;
            float Pt = c * (Rt - R0) * (Rt - R0);
            if (v < 0.0) { return R0; }
            if (v < Pt)  { return sqrt(v / c) + R0; }
            return pow(2.0, (v - d) / g) - b;
        }
        kernel vec4 decodeAppleLog(__sample s) {
            return vec4(decChan(s.r), decChan(s.g), decChan(s.b), s.a);
        }
        """
        return CIColorKernel(source: src)
    }()

    /// Decodes an Apple-Log CIImage to scene-linear (clamped ≥ 0 implicitly by
    /// the curve). Returns the input unchanged if the kernel failed to compile.
    static func decodeToLinear(_ image: CIImage) -> CIImage {
        guard let kernel = decodeKernel else { return image }
        return kernel.apply(extent: image.extent,
                            roiCallback: { _, rect in rect },
                            arguments: [image]) ?? image
    }
}
