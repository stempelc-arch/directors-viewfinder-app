//
//  LutGradePipeline.swift
//  DirectorsViewfinder
//
//  THE single source of truth for "conform a signal into the log a LUT expects, then
//  apply the LUT." Both the Luts library PREVIEW (`LutPreviewRenderer`, source = native
//  LogC3 test frame) and the still CAPTURE / gallery / report grade (`GradeRenderer`,
//  source = Apple Log) call this with their source log space — so a given LUT is graded
//  IDENTICALLY in the preview and on a real capture, by construction (not just by test).
//
//  The live viewfinder (`ColorPipelineEngine`) renders the same conforms as bundled
//  `AppleLog_to_X` cubes for GPU speed; those cubes are locked to these exact analytic
//  transfers by `ConformCubeAccuracyTests`, so live matches too.
//
//  Routing (mirrors what each LUT declares):
//    • user import        → applied directly (its input space is unknown to us)
//    • `_to_` transform   → conform source → Apple Log, then apply
//    • creative look      → conform source → Rec.709 (authored for display input)
//    • film / sim LUT     → conform source → the log its header declares
//                           (Cineon for "Resolve Film Look LUT" prints, LogC3 for
//                            Demystify AWG3 prints, F-Log2 for Fuji sims, …)
//

import CoreImage
import simd

enum LutGradePipeline {

    /// Conform `image` (encoded in `sourceLog`) into the input `lut` expects, then apply it.
    /// `wb` neutralizes the scene's white point to D65 on the scene-linear before the LUT,
    /// so the LUT's own D55/D60/D65 white-point intention reads accurately (identity = off).
    /// `exposure` is a scene-linear gain that anchors the metered mid-gray to 0.18 (the
    /// level the LUT was authored for) — see `SceneConditioner` (1 = off).
    static func graded(_ image: CIImage, sourceLog: LogInputSpace, lut: LUTItem,
                       wb: WBGains = .identity, exposure: Float = 1) -> CIImage {
        // User-imported LUTs: we can't know their authored input — apply directly.
        if lut.isUserImported { return LUTLibrary.apply(lut, to: image) }
        // A bundled `_to_` transform cube expects Apple Log in.
        if lut.id.lowercased().contains("_to_") {
            return LUTLibrary.apply(lut, to: conform(image, from: sourceLog, to: .appleLog, wb: wb, exposure: exposure))
        }
        // Creative looks are authored for Rec.709 display input (gamut-rotated too).
        if LutCatalog.creativeLookIDs.contains(lut.id) {
            return LUTLibrary.apply(lut, to: conform(image, from: sourceLog, to: .rec709, wb: wb, exposure: exposure))
        }
        // Film / Fuji LUTs declare their input log (Cineon / LogC3 / F-Log2 …).
        let target = LUTInputClassifier.inputSpace(forFilename: lut.id)
        return LUTLibrary.apply(lut, to: conform(image, from: sourceLog, to: target, wb: wb, exposure: exposure))
    }

    /// Convenience: conform + grade with a combined `SceneConditioning` (exposure + WB).
    static func graded(_ image: CIImage, sourceLog: LogInputSpace, lut: LUTItem,
                       conditioning: SceneConditioning) -> CIImage {
        graded(image, sourceLog: sourceLog, lut: lut,
               wb: conditioning.wb, exposure: conditioning.exposureGain)
    }

    /// Conform an image from one log encoding to another, via scene-linear: apply the
    /// exposure anchor + white-balance neutralize (both scene-linear gains, optional), then
    /// ROTATE the gamut from the source's primaries to the target's (iPhone Rec.2020 → AWG3
    /// for the ARRI/Cineon prints, so wide greens don't over-saturate). Identity when the
    /// spaces match and there's no conditioning (a LogC3-input print on the native AWG3
    /// preview frame → no rotation).
    static func conform(_ image: CIImage, from: LogInputSpace, to: LogInputSpace,
                        wb: WBGains = .identity, exposure: Float = 1) -> CIImage {
        let hasGain = !wb.isIdentity || abs(exposure - 1) > 1e-3
        guard from != to || hasGain else { return image }
        var linear = decodeToLinear(image, from: from)
        // Exposure + white balance act on the SOURCE's scene-linear (before gamut rotation),
        // as ONE diagonal gain: WB per-channel × the scalar exposure anchor.
        if hasGain {
            linear = CameraGamut.apply(simd_float3x3(diagonal: wb.simd * exposure), to: linear)
        }
        if let m = CameraGamut.matrix(fromGamut: from.gamut, toGamut: to.gamut) {
            linear = CameraGamut.apply(m, to: linear)
        }
        return encodeFromLinear(linear, to: to)
    }

    // MARK: - Per-space transfer dispatch

    /// Decode a log-encoded image to scene-linear. Only `.logC3` / `.appleLog` / `.cineon`
    /// are ever real sources here (preview frame / sensor / round-trips); others fall back
    /// to Apple Log decode (never hit in practice).
    private static func decodeToLinear(_ image: CIImage, from space: LogInputSpace) -> CIImage {
        switch space {
        case .logC3:    return LogC3Transfer.decodeToLinear(image)
        case .cineon:   return CineonTransfer.decodeToLinear(image)
        case .appleLog: return AppleLogTransfer.decodeToLinear(image)
        default:        return AppleLogTransfer.decodeToLinear(image)
        }
    }

    /// Encode a scene-linear image into the target log. Shares `LogPipeline.encode`
    /// (the single scene-linear → log OETF dispatch) so there's one such table.
    private static func encodeFromLinear(_ image: CIImage, to space: LogInputSpace) -> CIImage {
        LogPipeline.encode(image, to: space)
    }
}
