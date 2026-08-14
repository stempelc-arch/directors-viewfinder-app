//
//  GradeRenderer.swift
//  DirectorsViewfinder
//
//  Non-destructive grade application. Stills are captured CLEAN (Apple Log /
//  ungraded) and the selected LUT is stored on the Capture as `gradeLUTID`.
//  This renderer re-applies that grade ON DEMAND — for gallery previews, the
//  share sheet, and PDF reports — so the original file is never modified and the
//  grade can be toggled or changed later.
//

import CoreImage
import UIKit

enum GradeRenderer {

    /// A reusable CIContext. Creating one per call is expensive. Colour management is
    /// OFF (`.workingColorSpace: NSNull()`) so the `CIColorCube` lookups index on raw
    /// code values — matching `CaptureRenderer` and the Luts preview.
    private static let context = CIContext(options: [
        .cacheIntermediates: false,
        .workingColorSpace: NSNull()
    ])

    /// The id used to mean "no grade". Mirrors `LUTLibrary.none.id` but is also
    /// matched against nil/empty so callers don't have to special-case.
    static let noneID = LUTLibrary.none.id

    /// The display colour space a stored grade encodes its output into (per the film
    /// LUTs' "Display:" header): DCI-P3 variants → DCI-P3 (gamma 2.6), everything else →
    /// Rec.709. Tagging the rendered frame with this lets the system colour-manage it to
    /// the screen — a DCI-P3 output shown as sRGB looks washed. Single source of truth,
    /// shared by the capture bake, gallery/report, and the Luts preview.
    static func outputColorSpace(forGradeID gradeLUTID: String?) -> CGColorSpace? {
        if let id = gradeLUTID?.lowercased(), id.hasPrefix("dci-p3") {
            return CGColorSpace(name: CGColorSpace.dcip3)
        }
        return CGColorSpace(name: CGColorSpace.itur_709)
    }

    /// True when the given grade id represents an actual grade (not none/empty).
    static func hasGrade(_ gradeLUTID: String?) -> Bool {
        guard let id = gradeLUTID, !id.isEmpty, id != noneID else { return false }
        return true
    }

    /// Applies the stored grade to a clean image. Returns the input unchanged
    /// when the id is nil/empty/"none" or the LUT can't be resolved.
    static func apply(gradeLUTID: String?, to image: UIImage) -> UIImage {
        guard hasGrade(gradeLUTID), let id = gradeLUTID else { return image }
        guard let item = lutItem(forID: id) else { return image }
        // Normalize first: CIImage(image:) honours the orientation tag, but the
        // CGImage we build below is raw-pixel. Working from an upright image and
        // returning `.up` keeps the graded result aligned with the original and
        // prevents a double-rotation when the source still carries a tag.
        let upright = image.normalizedOrientation()
        guard let ci = CIImage(image: upright) else { return image }
        let graded = gradedCIImage(ci, item: item)
        guard let space = outputColorSpace(forGradeID: id),
              let cg = context.createCGImage(graded, from: ci.extent,
                                             format: .RGBA8, colorSpace: space) else { return image }
        return UIImage(cgImage: cg, scale: upright.scale, orientation: .up)
    }

    /// Applies a DISPLAY-referred look (the current library is all Rec.709-input Film
    /// Looks / sims / creative looks) DIRECTLY to a clean PROCESSED (sRGB) layer — the
    /// same direct apply the live processed feed bakes at capture. Used to RE-GRADE a
    /// two-layer capture's clean layer when its look changes (toggle / project re-grade),
    /// so the result matches the original baked frame by construction (shared engine).
    static func applyDisplayLook(gradeLUTID: String?, to clean: UIImage) -> UIImage {
        guard hasGrade(gradeLUTID), let id = gradeLUTID,
              let item = lutItem(forID: id) else { return clean }
        let upright = clean.normalizedOrientation()
        guard let ci = CIImage(image: upright) else { return clean }
        // sourceLog .rec709 ⇒ a Rec.709-input look conforms identity, then applies — i.e.
        // the cube straight onto the processed image, exactly like the live feed.
        let graded = LutGradePipeline.graded(ci, sourceLog: .rec709, lut: item)
        guard let space = outputColorSpace(forGradeID: id),
              let cg = context.createCGImage(graded, from: ci.extent,
                                             format: .RGBA8, colorSpace: space) else { return clean }
        return UIImage(cgImage: cg, scale: upright.scale, orientation: .up)
    }

    /// CIImage variant for callers already working in Core Image space
    /// (e.g. the PDF/contact-sheet compositors).
    static func apply(gradeLUTID: String?, to image: CIImage) -> CIImage {
        guard hasGrade(gradeLUTID), let id = gradeLUTID,
              let item = lutItem(forID: id) else { return image }
        return gradedCIImage(image, item: item)
    }

    /// Applies the resolved grade to an Apple-Log still via the SHARED grade engine
    /// (`LutGradePipeline`) — the exact same conform-then-apply the Luts library
    /// preview uses (just with an Apple-Log source instead of the LogC3 test frame).
    /// So a capture/gallery/PDF render is identical to the preview tile for the same
    /// LUT, by construction. The engine conforms Apple Log → the log each LUT actually
    /// declares (Cineon for the "Resolve Film Look LUT" prints, LogC3 for Demystify
    /// AWG3 prints, F-Log2 for Fuji sims, Rec.709 for creative looks); user imports
    /// apply directly.
    private static func gradedCIImage(_ image: CIImage, item: LUTItem) -> CIImage {
        // Source is Apple Log: GradeRenderer is the RAW/legacy + parity-proof path, whose input
        // is an Apple-Log still, so a Film Look (Rec.709 input) correctly conforms AppleLog →
        // Rec.709 then applies. NOTE: the COMMON Film Look capture does NOT come through here —
        // two-layer captures store the baked graded HEIC (from the live `process()` on the
        // PROCESSED feed) and gallery/report load that layer directly, so preview == capture ==
        // gallery == report by construction. GradeRenderer only re-renders RAW/legacy stills.
        LutGradePipeline.graded(image, sourceLog: .appleLog, lut: item)
    }

    /// Display name of a stored grade for UI chips ("None" when ungraded).
    static func displayName(forID gradeLUTID: String?) -> String {
        guard hasGrade(gradeLUTID), let id = gradeLUTID,
              let item = lutItem(forID: id) else { return "None" }
        if id == LutCatalog.defaultLookID { return LutCatalog.defaultLookLabel }
        return item.displayName
    }

    /// Resolves a stored grade id back to a LUTItem from the library.
    static func lutItem(forID id: String) -> LUTItem? {
        LUTLibrary.all().first { $0.id == id }
    }
}
