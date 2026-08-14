//
//  SLog3Transfer.swift
//  DirectorsViewfinder
//
//  Sony S-Log3 opto-electronic transfer function (scene-linear → S-Log3 signal).
//  Used to conform a scene-linear develop into S-Log3 — the native log of Sony
//  cinema cameras (VENICE, FX9, FX6, FX3 …) when one of those bodies is the
//  emulated camera.
//
//  Official Sony "S-Log3" OETF (reflection x → 10-bit code, normalised to 0…1):
//      x ≥ 0.01125000 :
//        V = (420 + log10((x + 0.01) / (0.18 + 0.01)) * 261.5) / 1023
//      x <  0.01125000 :
//        V = (x * (171.2102946929 - 95) / 0.01125000 + 95) / 1023
//

import CoreImage
import Foundation

enum SLog3Transfer {

    static let cut: Float = 0.01125000

    /// Forward OETF for a single scene-linear sample → S-Log3 signal (0…1).
    static func encode(_ x: Float) -> Float {
        if x >= cut {
            return (420.0 + log10f((x + 0.01) / (0.18 + 0.01)) * 261.5) / 1023.0
        }
        return (x * (171.2102946929 - 95.0) / cut + 95.0) / 1023.0
    }

    /// Inverse (S-Log3 signal → scene-linear), for tests.
    static func decode(_ V: Float) -> Float {
        // Signal at the cut.
        let vCut = (cut * (171.2102946929 - 95.0) / cut + 95.0) / 1023.0  // == 171.2102.../1023
        if V >= vCut {
            return powf(10, (V * 1023.0 - 420.0) / 261.5) * (0.18 + 0.01) - 0.01
        }
        return (V * 1023.0 - 95.0) * cut / (171.2102946929 - 95.0)
    }

    /// CIColorKernel encoding scene-linear → S-Log3 per channel. Built once.
    static let encodeKernel: CIColorKernel? = {
        let src = """
        float slog3(float x) {
            float cut = 0.01125000;
            if (x >= cut) {
                return (420.0 + (log(max(x + 0.01, 1e-6) / 0.19) / log(10.0)) * 261.5) / 1023.0;
            }
            return (x * (171.2102946929 - 95.0) / cut + 95.0) / 1023.0;
        }
        kernel vec4 encodeSLog3(__sample s) {
            return vec4(slog3(s.r), slog3(s.g), slog3(s.b), s.a);
        }
        """
        return CIColorKernel(source: src)
    }()

    /// Encodes a scene-linear CIImage to S-Log3. Returns the input unchanged if
    /// the kernel failed to compile (defensive — never crash a capture).
    static func encodeToSLog3(_ image: CIImage) -> CIImage {
        guard let kernel = encodeKernel else { return image }
        return kernel.apply(extent: image.extent,
                            roiCallback: { _, rect in rect },
                            arguments: [image]) ?? image
    }
}
