//
//  LogPipeline.swift
//  DirectorsViewfinder
//
//  Camera-emulation grade pipeline for RAW captures. The user picks a CAMERA and
//  a LUT; the app simulates how that LUT looks on that camera's color science.
//
//  UI shows the legible chain:  Apple Log → (Camera Log) → LUT
//  The actual math branches by what the LUT expects so the result is correct:
//
//  • Film-print LUTs (Kodak 2383 / Fuji 3513DI) are authored for LogC3. The
//    camera's GAMUT carries its color science into the stock; the camera log
//    stage resolves into LogC3 (shown in UI, no redundant round-trip):
//        scene-linear → camera gamut → LogC3 → film LUT
//
//  • User LUTs are treated as authored for the SELECTED camera's native log
//    (that's the intent: "what this LUT looks like on this camera"):
//        scene-linear → camera gamut → camera log → user LUT
//
//  Input is a SCENE-LINEAR CIImage (from RAWDeveloper.developLinear). Camera is
//  chosen via the capture's stored gradeCameraID.
//

import CoreImage

enum LogPipeline {

    /// Grades a SCENE-LINEAR RAW develop (RAWDeveloper output) for the given LUT id.
    ///
    /// Each look LUT is authored for a SPECIFIC log input (print film → LogC3,
    /// Fuji film-sim → F-Log2, …). We classify the LUT, encode the scene-linear
    /// develop into THAT log space (analytic transfer, calibrated for scene-linear),
    /// then apply the cube. Encoding into the wrong log is what washed the image
    /// out before. With no grade we encode LogC3 as a clean, viewable flat look.
    static func apply(sceneLinear image: CIImage,
                      gradeLUTID: String?,
                      cameraID: String?) -> CIImage {
        var result = image
        let hasGrade = GradeRenderer.hasGrade(gradeLUTID)

        // Conform to the log space the chosen LUT expects (default LogC3).
        let inputSpace = hasGrade
            ? LUTInputClassifier.inputSpace(forFilename: gradeLUTID ?? "")
            : .logC3
        result = encode(result, to: inputSpace)

        if hasGrade, let id = gradeLUTID, let item = GradeRenderer.lutItem(forID: id) {
            result = LUTLibrary.apply(item, to: result)
        }
        return result
    }

    /// Encodes scene-linear → the given log space via the analytic transfer.
    /// Every log space now has its own analytic OETF (no LogC3 fallback), so an
    /// FX9 (S-Log3), RED (Log3G10) or Panasonic (V-Log) emulation conforms exactly.
    static func encode(_ image: CIImage, to space: LogInputSpace) -> CIImage {
        switch space {
        case .logC3:    return LogC3Transfer.encodeToLogC3(image)
        case .cineon:   return CineonTransfer.encodeToCineon(image)
        case .fLog2:    return FLog2Transfer.encodeToFLog2(image)
        case .appleLog: return AppleLogTransfer.encodeToAppleLog(image)
        case .sLog3:    return SLog3Transfer.encodeToSLog3(image)
        case .log3G10:  return Log3G10Transfer.encodeToLog3G10(image)
        case .vLog:     return VLogTransfer.encodeToVLog(image)
        case .rec709:   return Rec709Transfer.encodeToRec709(image)
        }
    }

    // MARK: - Stage capture (for the in-app color debug screen)

    /// One labelled stage of the grade pipeline, for side-by-side inspection.
    struct Stage: Identifiable {
        let id = UUID()
        let name: String
        let image: CIImage
        /// Per-channel average (R,G,B) of the stage, rendered without color
        /// management so it reflects the literal code values the next stage sees.
        let avg: (r: Float, g: Float, b: Float)
    }

    /// Runs the SAME pipeline as `apply(sceneLinear:…)` but returns every intermediate
    /// stage so the debug screen can show exactly where color diverges — on-device,
    /// in one build, no PDF export or log-copying. Mirrors `apply` step for step.
    static func stages(sceneLinear image: CIImage,
                       gradeLUTID: String?,
                       cameraID: String?) -> [Stage] {
        var out: [Stage] = []
        var result = image
        out.append(makeStage("0 · Scene-linear develop", result))

        let hasGrade = GradeRenderer.hasGrade(gradeLUTID)
        let inputSpace = hasGrade
            ? LUTInputClassifier.inputSpace(forFilename: gradeLUTID ?? "")
            : .logC3
        result = encode(result, to: inputSpace)
        out.append(makeStage("1 · \(inputSpace.displayName)\(hasGrade ? "" : " (clean)")", result))

        if hasGrade, let id = gradeLUTID, let item = GradeRenderer.lutItem(forID: id) {
            result = LUTLibrary.apply(item, to: result)
            out.append(makeStage("2 · LUT", result))
        }
        return out
    }

    private static let stageContext =
        CIContext(options: [.workingColorSpace: NSNull()])

    private static func makeStage(_ name: String, _ image: CIImage) -> Stage {
        let ext = image.extent.isInfinite
            ? CGRect(x: 0, y: 0, width: 64, height: 64) : image.extent
        var px = [Float](repeating: 0, count: 4)
        if let f = CIFilter(name: "CIAreaAverage") {
            f.setValue(image.clamped(to: ext), forKey: kCIInputImageKey)
            f.setValue(CIVector(cgRect: ext), forKey: "inputExtent")
            if let avg = f.outputImage {
                stageContext.render(avg, toBitmap: &px, rowBytes: 16,
                                    bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                                    format: .RGBAf, colorSpace: nil)
            }
        }
        return Stage(name: name, image: image, avg: (px[0], px[1], px[2]))
    }
}
