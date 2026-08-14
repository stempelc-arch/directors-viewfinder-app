//
//  VLogTransfer.swift
//  DirectorsViewfinder
//
//  Panasonic V-Log opto-electronic transfer function (scene-linear → V-Log
//  signal), the native log of Panasonic VariCam / S-series cameras (when a
//  Panasonic body is the emulated camera).
//
//  Official Panasonic "V-Log" OETF — reflection x → signal:
//      x <  0.01 :  V = 5.6 * x + 0.125
//      x ≥  0.01 :  V = c·log10(x + b) + d
//   with b = 0.00873, c = 0.241514, d = 0.598206
//

import CoreImage
import Foundation

enum VLogTransfer {

    static let cut1: Float = 0.01
    static let b: Float = 0.00873
    static let c: Float = 0.241514
    static let d: Float = 0.598206

    /// Forward OETF for a single scene-linear sample → V-Log signal.
    static func encode(_ x: Float) -> Float {
        if x < cut1 { return 5.6 * x + 0.125 }
        return c * log10f(x + b) + d
    }

    /// Inverse (V-Log signal → scene-linear), for tests.
    static func decode(_ V: Float) -> Float {
        let vCut = 5.6 * cut1 + 0.125
        if V < vCut { return (V - 0.125) / 5.6 }
        return powf(10, (V - d) / c) - b
    }

    /// CIColorKernel encoding scene-linear → V-Log per channel. Built once.
    static let encodeKernel: CIColorKernel? = {
        let src = """
        float vlog(float x) {
            float cut1 = 0.01;
            float b = 0.00873;
            float c = 0.241514;
            float d = 0.598206;
            if (x < cut1) { return 5.6 * x + 0.125; }
            return c * (log(x + b) / log(10.0)) + d;
        }
        kernel vec4 encodeVLog(__sample s) {
            return vec4(vlog(s.r), vlog(s.g), vlog(s.b), s.a);
        }
        """
        return CIColorKernel(source: src)
    }()

    /// Encodes a scene-linear CIImage to V-Log. Returns the input unchanged if
    /// the kernel failed to compile (defensive — never crash a capture).
    static func encodeToVLog(_ image: CIImage) -> CIImage {
        guard let kernel = encodeKernel else { return image }
        return kernel.apply(extent: image.extent,
                            roiCallback: { _, rect in rect },
                            arguments: [image]) ?? image
    }
}
