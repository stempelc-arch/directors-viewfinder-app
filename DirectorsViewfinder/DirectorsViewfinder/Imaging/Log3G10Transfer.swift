//
//  Log3G10Transfer.swift
//  DirectorsViewfinder
//
//  RED Log3G10 opto-electronic transfer function (scene-linear → Log3G10 signal),
//  the native log of RED cinema cameras (when a RED body is the emulated camera).
//
//  Official RED "Log3G10" (rev. 3) — reflection x → signal:
//      x' = x + 0.01                       (RED applies a +0.01 black offset)
//      x' <  0 :  V = x' * 15.1927
//      x' ≥  0 :  V = 0.224282 * log10(x' * 155.975327 + 1)
//

import CoreImage
import Foundation

enum Log3G10Transfer {

    static let a: Float = 0.224282
    static let b: Float = 155.975327
    static let g: Float = 15.1927
    static let offset: Float = 0.01

    /// Forward OETF for a single scene-linear sample → Log3G10 signal.
    static func encode(_ x: Float) -> Float {
        let xp = x + offset
        if xp < 0 { return xp * g }
        return a * log10f(xp * b + 1.0)
    }

    /// Inverse (Log3G10 signal → scene-linear), for tests.
    static func decode(_ V: Float) -> Float {
        if V < 0 { return (V / g) - offset }
        return ((powf(10, V / a) - 1.0) / b) - offset
    }

    /// CIColorKernel encoding scene-linear → Log3G10 per channel. Built once.
    static let encodeKernel: CIColorKernel? = {
        let src = """
        float log3g10(float x) {
            float a = 0.224282;
            float b = 155.975327;
            float g = 15.1927;
            float xp = x + 0.01;
            if (xp < 0.0) { return xp * g; }
            return a * (log(xp * b + 1.0) / log(10.0));
        }
        kernel vec4 encodeLog3G10(__sample s) {
            return vec4(log3g10(s.r), log3g10(s.g), log3g10(s.b), s.a);
        }
        """
        return CIColorKernel(source: src)
    }()

    /// Encodes a scene-linear CIImage to Log3G10. Returns the input unchanged if
    /// the kernel failed to compile (defensive — never crash a capture).
    static func encodeToLog3G10(_ image: CIImage) -> CIImage {
        guard let kernel = encodeKernel else { return image }
        return kernel.apply(extent: image.extent,
                            roiCallback: { _, rect in rect },
                            arguments: [image]) ?? image
    }
}
