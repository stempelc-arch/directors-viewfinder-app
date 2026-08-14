//
//  ColorRecipe.swift
//  DirectorsViewfinder
//
//  Turns the chosen camera + look LUT into (a) a short human pipeline string and
//  (b) the matching DaVinci Resolve node recipe. The app shows this so the user
//  understands how the color is being conformed, and the report prints it so a
//  colorist can reproduce the EXACT look in Resolve.
//
//  Model: the iPhone shoots Apple Log. The app emulates a chosen cinema camera's
//  color science, then applies a look LUT that expects a specific log input. So
//  the conform is:  Apple Log → (camera science) → LUT's required log → LUT.
//

import Foundation

struct ColorRecipe: Equatable {
    /// Compact one-liner for chips / inline display, e.g.
    /// "Apple Log → LogC3 → Kodak 2383".
    let pipeline: String
    /// Step-by-step DaVinci Resolve node recipe lines.
    let resolveSteps: [String]
    /// The log space the LUT consumes (for labels / report).
    let lutInputSpace: LogInputSpace

    /// Builds the recipe for a camera + look LUT.
    /// - cameraName: display name of the emulated cinema camera (for the label).
    /// - lutDisplayName: the look LUT name ("Kodak 2383", "Fuji Eterna"); nil/None
    ///   means no creative LUT — the chain stops at the log conform.
    /// - lutFilename: used to classify the LUT's required input space.
    /// The display output gamut a look renders into: DCI-P3 (wide) for the `DCI-P3 …` stocks,
    /// else Rec.709 (Fuji sims / creative / Rec.709 looks).
    static func outputGamut(forID id: String?) -> String {
        (id?.lowercased().hasPrefix("dci-p3") ?? false) ? "DCI-P3" : "Rec.709"
    }

    /// The REAL scene-referred input space of the film stock a Look emulates — what a colorist
    /// feeds the ACTUAL print/sim LUT on real cinema-camera footage (Cineon for the Kodak 2383 /
    /// Fuji 3513DI "Resolve Film Look" prints, F-Log2 for the Fuji sims, LogC3 for AWG3 prints).
    /// NOT the Rec.709 the iPhone display-bake ingests. This app is a SIMULATOR; the report's
    /// recipe describes grading the user's real camera, so it uses the stock's true input.
    static func sourceInput(forLookID id: String) -> LogInputSpace {
        // A baked/user look records its real source in the header (`# Source: …`).
        if let declared = LUTInputClassifier.sourceInputSpace(forFilename: id) { return declared }
        let n = id.lowercased()
        let fujiSims = ["eterna", "provia", "velvia", "astia", "classic chrome",
                        "classic neg", "pro neg", "reala", "acros", "nostalgic"]
        if fujiSims.contains(where: { n.contains($0) }) { return .fLog2 }
        if n.contains("2393") || n.contains("3521") || n.contains("agfa") { return .logC3 }
        return .cineon   // Kodak 2383 / Fuji 3513DI "Resolve Film Look" prints
    }

    static func make(cameraName: String?,
                     lutDisplayName: String?,
                     lutFilename: String?) -> ColorRecipe {
        let hasLUT = (lutFilename?.isEmpty == false)
        // The stock's REAL scene-referred input (what the actual film LUT consumes), and the
        // look's delivery gamut (wide DCI-P3 for the prints, else Rec.709).
        let inputSpace = hasLUT ? sourceInput(forLookID: lutFilename ?? "") : .logC3
        let outGamut = hasLUT ? outputGamut(forID: lutFilename) : "Rec.709"
        let cam = (cameraName?.isEmpty == false) ? cameraName! : "your camera"

        // ── Human pipeline string: how to grade the REAL camera footage ──────────────
        // <camera> → <stock input> → <look> → <output gamut>   (no iPhone/Apple Log — that's
        // the simulator's internal signal; the recipe is for the user's actual camera.)
        var chain = [cam]
        if hasLUT {
            chain.append(inputSpace.displayName)
            if let look = lutDisplayName, !look.isEmpty, look != "None" { chain.append(look) }
        }
        chain.append(outGamut)
        let pipeline = chain.joined(separator: " → ")

        // ── DaVinci Resolve node recipe (for the real camera footage) ─────────────────
        var steps: [String] = ["Set clip input: \(cam) footage (its native log / gamut)"]
        if hasLUT {
            steps.append("Node 1 — Color Space Transform: \(cam) → \(inputSpace.resolveColorSpace)")
            if let look = lutDisplayName, !look.isEmpty, look != "None" {
                steps.append("Node 2 — Apply LUT: \(look) (expects \(inputSpace.displayName) in)")
            }
        }
        steps.append("Output: \(outGamut == "DCI-P3" ? "DCI-P3 (wide gamut)" : "Rec.709 Gamma 2.4")")

        return ColorRecipe(pipeline: pipeline, resolveSteps: steps, lutInputSpace: inputSpace)
    }

    /// Convenience: build directly from a Capture's stored grade fields.
    static func make(for capture: Capture) -> ColorRecipe {
        let lutName = GradeRenderer.hasGrade(capture.gradeLUTID)
            ? GradeRenderer.displayName(forID: capture.gradeLUTID) : nil
        return make(cameraName: capture.ovCameraName.isEmpty ? nil : capture.ovCameraName,
                    lutDisplayName: lutName,
                    lutFilename: capture.gradeLUTID)
    }

    // MARK: - Chain pills (for the report's color-chain graphic)

    /// One node in the visual color-management chain. Codable so it can be
    /// computed once (where the grade's LUT file is actually available — the
    /// phone) and synced to the iPad companion as a resolved result, rather
    /// than re-derived there: a user-uploaded LUT only exists on the phone's
    /// local disk, so re-running `chainNodes` on the companion can't resolve
    /// its display name/input space and silently falls back to "no grade".
    enum NodeKind: Codable { case source, camera, conform, look }
    struct ChainNode: Equatable, Codable {
        let label: String      // pill text, e.g. "Apple Log"
        let sublabel: String   // small line under it, e.g. "iPhone sensor"
        let kind: NodeKind
    }

    /// The report chain as drawable pills. The report ASSUMES the footage was
    /// shot on the simulated cinema camera, so the chain STARTS at that camera's
    /// native log (not Apple Log / the iPhone). A colorist conforming the real
    /// camera footage applies the film look directly to it. The chain ALWAYS
    /// ends on the selected LUT:
    ///   <camera log> (camera body) → [conform → LUT-input log] → <look> (output)
    /// The conform node is inserted only when the LUT expects a different log than
    /// the camera's native one (e.g. FX9 S-Log3 footage into a LogC3 print LUT).
    /// When there's no creative LUT, it stops at the camera log → Rec.709 output.
    static func chainNodes(for capture: Capture, outputSpace: String = "Rec.709") -> [ChainNode] {
        chainNodes(cameraName: capture.ovCameraName, cameraID: capture.gradeCameraID,
                  lutID: capture.gradeLUTID, outputSpace: outputSpace)
    }

    /// Plain-value version of `chainNodes(for:)` — same recipe, but built from the
    /// bare fields (camera name/id + LUT id) instead of a SwiftData `Capture`, so
    /// callers that only have a synced snapshot (e.g. the iPad Tether companion)
    /// can build the identical Color Pipeline chain without a `Capture` object.
    static func chainNodes(cameraName: String, cameraID: String?, lutID: String?,
                           outputSpace: String = "Rec.709") -> [ChainNode] {
        // The simulated camera's OWN native log (FX9 → S-Log3, RED → Log3G10,
        // ARRI → LogC3, …) — the report assumes footage was shot on that camera.
        let camLogCurve = CameraColorLibrary.profile(for: cameraID ?? "").logCurve
        var nodes: [ChainNode] = [
            ChainNode(label: camLogCurve.displayName,
                      sublabel: cameraName.isEmpty ? "Source log" : cameraName,
                      kind: .camera)
        ]

        let hasLUT = GradeRenderer.hasGrade(lutID)
        let lutName = hasLUT ? GradeRenderer.displayName(forID: lutID) : nil

        if hasLUT, let look = lutName, !look.isEmpty, look != "None" {
            // The film stock's REAL scene-referred input (print → Cineon/LogC3, Fuji sim →
            // F-Log2) — NOT the Rec.709 the iPhone bake ingests — so the recipe is accurate
            // for grading the real camera footage with the actual film LUT.
            let lutInput = sourceInput(forLookID: lutID ?? "")
            // Insert a conform node only when the LUT's input differs from the
            // camera's native log — compared by log IDENTITY, not display string, so
            // an ARRI body (native LogC3) + a LogC3 print LUT does NOT add a bogus
            // "LogC3" hop. A nil identity (Canon C-Log2, BM Film Gen5) always conforms.
            if camLogCurve.lutInputSpace != lutInput {
                nodes.append(ChainNode(label: lutInput.displayName,
                                       sublabel: "conform", kind: .conform))
            }
            // The look's real delivery gamut (wide DCI-P3 for the prints, else Rec.709).
            nodes.append(ChainNode(label: look, sublabel: outputGamut(forID: lutID), kind: .look))
        } else {
            // No creative LUT → clean display output.
            nodes.append(ChainNode(label: outputSpace, sublabel: "Display gamma", kind: .look))
        }
        return nodes
    }
}
