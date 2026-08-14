//
//  Rec709Transfer.swift
//  DirectorsViewfinder
//
//  ITU-R BT.709 opto-electronic transfer function (scene-linear → Rec.709 signal).
//  Used by the Luts preview to conform the native-LogC3 test frame into Rec.709 for
//  the bundled "creative look" cubes, which are authored to receive a Rec.709 display
//  image (e.g. "Rec.709 Neutral" is an identity LUT) — applying them to raw log just
//  passes the flat log through, which looked wrong.
//

import CoreImage

enum Rec709Transfer {

    /// Forward OETF for a single scene-linear sample → Rec.709 signal.
    static func encode(_ L: Float) -> Float {
        if L < 0.018 { return 4.5 * L }
        return 1.099 * powf(L, 0.45) - 0.099
    }

    /// Inverse OETF: a Rec.709 display signal → scene-linear. (4.5·L cut at signal 0.081.)
    static func decode(_ V: Float) -> Float {
        let v = max(V, 0)
        if v < 0.081 { return v / 4.5 }
        return powf((v + 0.099) / 1.099, 1 / 0.45)
    }

    /// CIColorKernel encoding scene-linear → Rec.709 per channel. Built once.
    static let encodeKernel: CIColorKernel? = {
        let src = """
        float rec709(float x) {
            x = max(x, 0.0);
            if (x < 0.018) { return 4.5 * x; }
            return 1.099 * pow(x, 0.45) - 0.099;
        }
        kernel vec4 encodeRec709(__sample s) {
            return vec4(rec709(s.r), rec709(s.g), rec709(s.b), s.a);
        }
        """
        return CIColorKernel(source: src)
    }()

    /// Encodes a scene-linear CIImage to Rec.709. Returns the input unchanged if the
    /// kernel failed to compile (defensive).
    static func encodeToRec709(_ image: CIImage) -> CIImage {
        guard let kernel = encodeKernel else { return image }
        return kernel.apply(extent: image.extent,
                            roiCallback: { _, rect in rect },
                            arguments: [image]) ?? image
    }
}
