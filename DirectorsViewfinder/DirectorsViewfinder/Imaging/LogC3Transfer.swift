//
//  LogC3Transfer.swift
//  DirectorsViewfinder
//
//  ARRI LogC3 (EI 800) opto-electronic transfer function. Used to encode a
//  scene-linear RAW develop directly into LogC3 — the reference log space the
//  film print-emulation LUTs (Kodak 2383, Fuji 3513DI) expect.
//
//  This replaces the earlier "develop → Apple Log → AppleLog_to_LogC3" round
//  trip for RAW captures: a linear source goes straight to LogC3 analytically,
//  which is both more accurate and avoids the double-log lift that washed the
//  blacks out.
//
//  Encode (scene-linear L → LogC3 signal V), EI 800:
//      V = e·L + f                       , L ≤ cut
//      V = c·log10(a·L + b) + d           , L >  cut
//

import CoreImage
import Foundation

enum LogC3Transfer {

    // ARRI LogC3 EI 800 parameters (standard simplified set).
    static let cut: Float = 0.010591
    static let a:   Float = 5.555556
    static let b:   Float = 0.052272
    static let c:   Float = 0.247190
    static let d:   Float = 0.385537
    static let e:   Float = 5.367655
    static let f:   Float = 0.092809

    /// Forward OETF for a single scene-linear sample → LogC3 signal.
    static func encode(_ L: Float) -> Float {
        if L > cut { return c * log10f(a * L + b) + d }
        return e * L + f
    }

    /// Inverse (LogC3 signal → scene-linear), for tests.
    static func decode(_ V: Float) -> Float {
        // The linear-segment cut in signal space:
        let vCut = e * cut + f
        if V > vCut { return (powf(10, (V - d) / c) - b) / a }
        return (V - f) / e
    }

    /// CIColorKernel encoding scene-linear → LogC3 per channel. Built once.
    static let encodeKernel: CIColorKernel? = {
        let src = """
        float logc3(float x) {
            float cut = 0.010591;
            float a = 5.555556;
            float b = 0.052272;
            float c = 0.247190;
            float d = 0.385537;
            float e = 5.367655;
            float f = 0.092809;
            if (x > cut) { return c * (log(a * x + b) / log(10.0)) + d; }
            return e * x + f;
        }
        kernel vec4 encodeLogC3(__sample s) {
            return vec4(logc3(s.r), logc3(s.g), logc3(s.b), s.a);
        }
        """
        return CIColorKernel(source: src)
    }()

    /// Encodes a scene-linear CIImage to LogC3. Returns the input unchanged if
    /// the kernel failed to compile (defensive — never crash a capture).
    static func encodeToLogC3(_ image: CIImage) -> CIImage {
        guard let kernel = encodeKernel else { return image }
        return kernel.apply(extent: image.extent,
                            roiCallback: { _, rect in rect },
                            arguments: [image]) ?? image
    }

    /// CIColorKernel decoding LogC3 → scene-linear per channel (inverse of
    /// `encodeKernel`). Used by the Luts preview to conform the native-LogC3 test
    /// frame into another log space (F-Log2, S-Log3, …) the way the live pipeline
    /// does — decode to scene-linear, then re-encode to the target log.
    static let decodeKernel: CIColorKernel? = {
        let src = """
        float linFromLogC3(float v) {
            float cut = 0.010591;
            float a = 5.555556;
            float b = 0.052272;
            float c = 0.247190;
            float d = 0.385537;
            float e = 5.367655;
            float f = 0.092809;
            float vCut = e * cut + f;
            if (v > vCut) { return (pow(10.0, (v - d) / c) - b) / a; }
            return (v - f) / e;
        }
        kernel vec4 decodeLogC3(__sample s) {
            return vec4(linFromLogC3(s.r), linFromLogC3(s.g), linFromLogC3(s.b), s.a);
        }
        """
        return CIColorKernel(source: src)
    }()

    /// Decodes a LogC3 CIImage to scene-linear. Returns the input unchanged if the
    /// kernel failed to compile (defensive).
    static func decodeToLinear(_ image: CIImage) -> CIImage {
        guard let kernel = decodeKernel else { return image }
        return kernel.apply(extent: image.extent,
                            roiCallback: { _, rect in rect },
                            arguments: [image]) ?? image
    }
}
