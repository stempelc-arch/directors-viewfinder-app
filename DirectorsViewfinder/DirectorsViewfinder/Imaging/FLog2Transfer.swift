//
//  FLog2Transfer.swift
//  DirectorsViewfinder
//
//  Fujifilm F-Log2 opto-electronic transfer function (scene-linear → F-Log2
//  signal). Mirrors LogC3Transfer: the Fuji GFX "film simulation" LUTs (Eterna,
//  Provia, Velvia, Classic Chrome, …) are authored to receive F-Log2, so to apply
//  them correctly we encode the scene-linear develop to F-Log2 first.
//
//  Constants from Fujifilm's official "F-Log2 Data Sheet Ver.1.0":
//      cut1 = 0.000889
//      a = 5.555556, b = 0.064829, c = 0.245281,
//      d = 0.384316, e = 8.799461, f = 0.092864
//  (a is 5.555556 per the data sheet — 18% gray must encode to ~0.39.)
//
//  Encode (scene-linear L → signal V):
//      V = e·L + f                       , L <  cut1
//      V = c·log10(a·L + b) + d           , L ≥ cut1
//

import CoreImage

enum FLog2Transfer {

    static let cut1: Float = 0.000889
    static let a: Float = 5.555556
    static let b: Float = 0.064829
    static let c: Float = 0.245281
    static let d: Float = 0.384316
    static let e: Float = 8.799461
    static let f: Float = 0.092864

    /// Forward OETF for a single scene-linear sample → F-Log2 signal.
    static func encode(_ L: Float) -> Float {
        if L < cut1 { return e * L + f }
        return c * log10f(a * L + b) + d
    }

    /// Inverse (F-Log2 signal → scene-linear), for tests.
    static func decode(_ V: Float) -> Float {
        let vCut = e * cut1 + f
        if V < vCut { return (V - f) / e }
        return (powf(10, (V - d) / c) - b) / a
    }

    /// CIColorKernel encoding scene-linear → F-Log2 per channel. Built once.
    static let encodeKernel: CIColorKernel? = {
        let src = """
        float flog2(float x) {
            float cut1 = 0.000889;
            float a = 5.555556;
            float b = 0.064829;
            float c = 0.245281;
            float d = 0.384316;
            float e = 8.799461;
            float f = 0.092864;
            if (x < cut1) { return e * x + f; }
            return c * (log(a * x + b) / log(10.0)) + d;
        }
        kernel vec4 encodeFLog2(__sample s) {
            return vec4(flog2(s.r), flog2(s.g), flog2(s.b), s.a);
        }
        """
        return CIColorKernel(source: src)
    }()

    /// Encodes a scene-linear CIImage to F-Log2. Returns the input unchanged if
    /// the kernel failed to compile (defensive — never crash a capture).
    static func encodeToFLog2(_ image: CIImage) -> CIImage {
        guard let kernel = encodeKernel else { return image }
        return kernel.apply(extent: image.extent,
                            roiCallback: { _, rect in rect },
                            arguments: [image]) ?? image
    }
}
