//
//  CineonTransfer.swift
//  DirectorsViewfinder
//
//  Kodak Cineon (printing-density log) opto-electronic transfer function. This is
//  the log encoding the bundled "Resolve Film Look LUT" print stocks expect — every
//  `Rec709/DCI-P3 <stock> D55/D60/D65.cube` declares `Input: Cineon Log` in its
//  header, NOT ARRI LogC3. Feeding those LUTs LogC3 (as the pipeline did) lands every
//  tone/colour in the wrong place: mid-gray is ~0.457 in Cineon but ~0.391 in LogC3,
//  so the print read the image ~17% too dark with a per-channel cast — the "looks
//  washed / wrong colour / doesn't look like the stock" bug.
//
//  Standard Kodak Cineon parameters (10-bit printing density, normalized 0…1):
//      refBlack = 95, refWhite = 685, densityPerCV = 0.002, softClipGamma = 0.6
//      blackOffset = 10^((refBlack − refWhite)·densityPerCV / softClipGamma)
//
//  Encode (scene-linear L → Cineon signal V):
//      V = ( log10( max(L,0)·(1−blackOffset) + blackOffset )·(softClipGamma/densityPerCV)
//            + refWhite ) / 1023
//

import CoreImage
import Foundation

enum CineonTransfer {

    // Standard Kodak Cineon constants.
    static let refBlack:      Float = 95
    static let refWhite:      Float = 685
    static let densityPerCV:  Float = 0.002
    static let softClipGamma: Float = 0.6
    /// 10^((refBlack − refWhite)·densityPerCV / softClipGamma) ≈ 0.010798.
    static let blackOffset: Float = powf(10, (refBlack - refWhite) * densityPerCV / softClipGamma)

    /// Forward OETF for a single scene-linear sample → Cineon signal (0…1).
    static func encode(_ L: Float) -> Float {
        let lin = max(L, 0)
        let cv = log10f(lin * (1 - blackOffset) + blackOffset) * (softClipGamma / densityPerCV) + refWhite
        return cv / 1023
    }

    /// Inverse (Cineon signal → scene-linear), for tests / the preview conform.
    static func decode(_ V: Float) -> Float {
        let cv = V * 1023
        let d = powf(10, (cv - refWhite) * densityPerCV / softClipGamma)
        return (d - blackOffset) / (1 - blackOffset)
    }

    /// CIColorKernel encoding scene-linear → Cineon per channel. Built once.
    static let encodeKernel: CIColorKernel? = {
        let src = """
        float cineon(float x) {
            float refWhite = 685.0;
            float k = 0.6 / 0.002;                  // softClipGamma / densityPerCV = 300
            float blackOffset = 0.010797751;        // 10^((95-685)*0.002/0.6)
            x = max(x, 0.0);
            float cv = (log(x * (1.0 - blackOffset) + blackOffset) / log(10.0)) * k + refWhite;
            return cv / 1023.0;
        }
        kernel vec4 encodeCineon(__sample s) {
            return vec4(cineon(s.r), cineon(s.g), cineon(s.b), s.a);
        }
        """
        return CIColorKernel(source: src)
    }()

    /// Encodes a scene-linear CIImage to Cineon. Returns the input unchanged if the
    /// kernel failed to compile (defensive — never crash a capture).
    static func encodeToCineon(_ image: CIImage) -> CIImage {
        guard let kernel = encodeKernel else { return image }
        return kernel.apply(extent: image.extent,
                            roiCallback: { _, rect in rect },
                            arguments: [image]) ?? image
    }

    /// CIColorKernel decoding Cineon → scene-linear per channel (inverse of
    /// `encodeKernel`). Used by the Luts preview to conform the native-LogC3 test
    /// frame into Cineon (decode LogC3 → scene-linear, then re-encode Cineon).
    static let decodeKernel: CIColorKernel? = {
        let src = """
        float linFromCineon(float v) {
            float refWhite = 685.0;
            float k = 0.6 / 0.002;                  // 300
            float blackOffset = 0.010797751;
            float cv = v * 1023.0;
            float d = pow(10.0, (cv - refWhite) * 0.002 / 0.6);
            return (d - blackOffset) / (1.0 - blackOffset);
        }
        kernel vec4 decodeCineon(__sample s) {
            return vec4(linFromCineon(s.r), linFromCineon(s.g), linFromCineon(s.b), s.a);
        }
        """
        return CIColorKernel(source: src)
    }()

    /// Decodes a Cineon CIImage to scene-linear. Returns the input unchanged if the
    /// kernel failed to compile (defensive).
    static func decodeToLinear(_ image: CIImage) -> CIImage {
        guard let kernel = decodeKernel else { return image }
        return kernel.apply(extent: image.extent,
                            roiCallback: { _, rect in rect },
                            arguments: [image]) ?? image
    }
}
