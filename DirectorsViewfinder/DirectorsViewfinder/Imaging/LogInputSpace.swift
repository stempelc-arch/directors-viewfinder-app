//
//  LogInputSpace.swift
//  DirectorsViewfinder
//
//  Every look/film LUT is authored to receive a SPECIFIC log encoding:
//
//    • Print-film emulations (Kodak 2383/2393, Fuji 3510/3513, Agfa CP-30) →
//      ARRI LogC3 / Cineon (the industry reference for print LUTs).
//    • Fujifilm GFX "film simulation" LUTs (Eterna, Provia, Velvia, Classic
//      Chrome, …) → Fuji F-Log2 (what Fuji authored them against).
//    • Other vendor 709 looks → that vendor's native log (S-Log3, Log3G10, …).
//
//  To apply ANY of these correctly we must convert the develop into the log space
//  the LUT expects FIRST, then apply the cube. Feeding a LUT the wrong log is
//  exactly what washed out the earlier grade. This type tags each LUT with its
//  required input so `LogPipeline` can conform the signal — and so the report can
//  print the exact DaVinci Resolve recipe (which CST settings + LUT to use).
//

import Foundation

/// The log encoding a look LUT expects on its input.
enum LogInputSpace: String, CaseIterable, Codable {
    case logC3      // ARRI LogC3 / AWG3 — Demystify print-film emulations
    case cineon     // Kodak Cineon (printing density) — "Resolve Film Look LUT" print stocks
    case fLog2      // Fujifilm F-Log2 — Fuji GFX film-simulation LUTs
    case sLog3      // Sony S-Log3
    case log3G10    // RED Log3G10
    case vLog       // Panasonic V-Log
    case appleLog   // already Apple Log — no transform needed
    case rec709     // Rec.709 DISPLAY input — creative looks authored for a graded image

    /// Human label for UI + the report ("LogC3", "Cineon", "F-Log2", …).
    var displayName: String {
        switch self {
        case .logC3:    return "LogC3"
        case .cineon:   return "Cineon"
        case .fLog2:    return "F-Log2"
        case .sLog3:    return "S-Log3"
        case .log3G10:  return "Log3G10"
        case .vLog:     return "V-Log"
        case .appleLog: return "Apple Log"
        case .rec709:   return "Rec.709"
        }
    }

    /// The RGB primaries (gamut) this log encoding pairs with — used to rotate the
    /// iPhone's Rec.2020 capture into the gamut each LUT expects (e.g. AWG3 for the
    /// ARRI/Cineon prints), so wide Rec.2020 colours don't over-saturate. Gray axis is
    /// preserved (all D65), so this never shifts white balance. `CameraGamut` label.
    var gamut: String {
        switch self {
        case .appleLog:        return "Rec.2020"
        case .fLog2:           return "Rec.2020"            // F-Gamut ≈ Rec.2020 (no rotation needed)
        case .logC3, .cineon:  return "ARRI Wide Gamut 3"   // ARRI/Cineon print working space
        case .sLog3:           return "S-Gamut3.Cine"
        case .log3G10:         return "REDWideGamutRGB"
        case .vLog:            return "V-Gamut"
        case .rec709:          return "Rec.709"
        }
    }

    /// Short hint shown under the option in the import picker.
    var importHint: String {
        switch self {
        case .logC3:    return "ARRI LogC3 / AWG3 — most film-print & ARRI LUTs"
        case .cineon:   return "Kodak Cineon log — many 'film look' print LUTs"
        case .fLog2:    return "Fujifilm F-Log2 — Fuji film-simulation LUTs"
        case .sLog3:    return "Sony S-Log3"
        case .log3G10:  return "RED Log3G10"
        case .vLog:     return "Panasonic V-Log"
        case .appleLog: return "Apply to the raw iPhone Apple Log signal"
        case .rec709:   return "Rec.709 display — creative looks for a graded image"
        }
    }

    /// Bundled transform LUT that conforms an Apple Log signal INTO this log
    /// space, applied before a look/film LUT that expects this input. Single
    /// source of truth shared by the live pipeline (`ColorPipelineEngine`) and
    /// the still / gallery / PDF path (`GradeRenderer`) so both conform a given
    /// LUT identically — otherwise a Fuji F-Log2 sim looks right live but wrong
    /// in the gallery (the still path used to hardcode AppleLog→LogC3).
    /// `appleLog` needs no real conform; it falls back to the LogC3 transform to
    /// match the live pipeline's historical default for that edge case.
    var appleLogConformLUTName: String {
        switch self {
        case .cineon:           return "AppleLog_to_Cineon"
        case .fLog2:            return "AppleLog_to_FLog2"
        case .sLog3:            return "AppleLog_to_SLog3"
        case .log3G10:          return "AppleLog_to_Log3G10"
        case .vLog:             return "AppleLog_to_VLog"
        case .rec709:           return "AppleLog_to_Rec709"
        case .logC3, .appleLog: return "AppleLog_to_LogC3"
        }
    }

    /// The DaVinci Resolve "Input Color Space" name a colorist would set in a
    /// Color Space Transform node to produce this log (for the printed recipe).
    var resolveColorSpace: String {
        switch self {
        case .logC3:    return "ARRI LogC3 / ARRI Wide Gamut 3"
        case .cineon:   return "Cineon Film Log (printing density)"
        case .fLog2:    return "FujiFilm F-Log2 / F-Gamut"
        case .sLog3:    return "Sony S-Log3 / S-Gamut3.Cine"
        case .log3G10:  return "RED Log3G10 / REDWideGamutRGB"
        case .vLog:     return "Panasonic V-Log / V-Gamut"
        case .appleLog: return "Apple Log / Rec.2020"
        case .rec709:   return "Rec.709 (display-referred)"
        }
    }
}

/// Maps a LUT (by filename + manufacturer hints) to the log space it expects.
/// Filename-driven so new drop-in LUTs classify automatically, with an explicit
/// override registry for the ones we know precisely.
enum LUTInputClassifier {

    /// Explicit overrides: filename (lowercased, no extension) → input space.
    /// Filled in as real .cube files are added and confirmed from their headers.
    /// (Left mostly empty until the files land — the heuristic below covers the
    /// common naming, and we record exact mappings here once verified.)
    private static let overrides: [String: LogInputSpace] = [:]

    /// Best-guess input space for a LUT filename. Order:
    /// 1. exact override, 2. the LUT FILE's own `Input:` header (authoritative —
    /// these `.cube`s declare it, e.g. "Input: Cineon Log"), 3. explicit log token
    /// in the name, 4. Fuji film-sim names → F-Log2, 5. print-stock names → LogC3,
    /// 6. default LogC3.
    static func inputSpace(forFilename filename: String) -> LogInputSpace {
        let base = filename.lowercased()
            .replacingOccurrences(of: ".cube", with: "")
        if let o = overrides[base] { return o }

        // The file's own header is authoritative — the "Resolve Film Look LUT" print
        // stocks declare `Input: Cineon Log`, NOT LogC3. Reading it (cached) means a
        // dropped-in LUT classifies from what it actually expects, not a name guess.
        if let declared = headerInputSpace(forFilename: filename) { return declared }

        // Explicit log tokens in the name win.
        if base.contains("flog2") || base.contains("f-log2") || base.contains("f_log2") { return .fLog2 }
        if base.contains("slog3") || base.contains("s-log3") { return .sLog3 }
        if base.contains("log3g10") { return .log3G10 }
        if base.contains("vlog")  || base.contains("v-log")  { return .vLog }
        if base.contains("cineon") { return .cineon }
        if base.contains("logc")   { return .logC3 }
        if base.contains("applelog") || base.contains("apple log") { return .appleLog }

        // Fuji GFX film-simulation names → F-Log2 (Fuji authored them for it).
        let fujiSims = ["eterna", "provia", "velvia", "astia", "classic chrome",
                        "classic neg", "nostalgic neg", "pro neg", "reala",
                        "acros", "bleach"]
        if fujiSims.contains(where: { base.contains($0) }) { return .fLog2 }

        // Print-stock names → LogC3 / Cineon.
        let printStocks = ["2383", "2393", "3510", "3513", "3521", "cp-30",
                           "cp30", "kodak", "fuji", "agfa", "print"]
        if printStocks.contains(where: { base.contains($0) }) { return .logC3 }

        // Default: print-film LogC3 (our existing, validated path).
        return .logC3
    }

    // MARK: - Header-declared input (authoritative)

    /// Cache of each filename → the input space its `.cube` header declares (or nil
    /// when the file isn't found / declares nothing parseable). Built lazily.
    nonisolated(unsafe) private static var headerCache: [String: LogInputSpace?] = [:]
    private static let headerCacheLock = NSLock()

    /// Reads a bundled LUT's header `# Input: <space>` line and maps it to a
    /// `LogInputSpace`. Cached. Returns nil when the file/line is absent.
    static func headerInputSpace(forFilename filename: String) -> LogInputSpace? {
        headerCacheLock.lock()
        if let hit = headerCache[filename] { headerCacheLock.unlock(); return hit }
        headerCacheLock.unlock()

        let result = parseHeaderInputSpace(forFilename: filename)
        headerCacheLock.lock()
        headerCache[filename] = result
        headerCacheLock.unlock()
        return result
    }

    private static func parseHeaderInputSpace(forFilename filename: String) -> LogInputSpace? {
        let base = filename.hasSuffix(".cube") ? String(filename.dropLast(5)) : filename
        // Look in the bundle (FilmEmulations / TransformLUTs / root) AND the user-import
        // folder — a user LUT's stamped `# Input:` header must be readable too.
        let url = Bundle.main.url(forResource: base, withExtension: "cube", subdirectory: "FilmEmulations")
            ?? Bundle.main.url(forResource: base, withExtension: "cube", subdirectory: "TransformLUTs")
            ?? Bundle.main.url(forResource: base, withExtension: "cube")
            ?? userLUTURL(filename)
        guard let url, let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return inputSpace(fromHeaderText: text)
    }

    /// The user-import LUT URL for a filename, if the file exists there.
    private static func userLUTURL(_ filename: String) -> URL? {
        let url = LUTLibrary.userLUTDir.appendingPathComponent(filename)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// Maps a `.cube`'s header text to its declared input space (scans the comment lines
    /// before the data for an `Input:` line). Reusable for arbitrary files (import wizard).
    static func inputSpace(fromHeaderText text: String) -> LogInputSpace? {
        headerSpace(in: text, key: "input:")
    }

    /// The film stock's REAL scene-referred input, declared by a baked/user Look as
    /// `# Source: …` (e.g. Cineon for a Kodak 2383 print). Used by the report recipe so it
    /// describes grading real camera footage with the actual film LUT. nil when absent
    /// (bundled looks fall back to `ColorRecipe.sourceInput`'s name map).
    static func sourceInputSpace(forFilename filename: String) -> LogInputSpace? {
        let base = filename.hasSuffix(".cube") ? String(filename.dropLast(5)) : filename
        let url = Bundle.main.url(forResource: base, withExtension: "cube", subdirectory: "FilmEmulations")
            ?? Bundle.main.url(forResource: base, withExtension: "cube")
            ?? userLUTURL(filename)
        guard let url, let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return headerSpace(in: text, key: "source:")
    }

    /// Scans the header (comment lines before the data) for a `<key> <log-space>` line.
    private static func headerSpace(in text: String, key: String) -> LogInputSpace? {
        for raw in text.split(separator: "\n").prefix(40) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.first?.isNumber == true || line.hasPrefix("LUT_") { break }   // reached data
            let v = line.lowercased()
            guard v.contains(key) else { continue }
            if v.contains("cineon")               { return .cineon }
            if v.contains("logc") || v.contains("log c") || v.contains("awg") { return .logC3 }
            if v.contains("f-log2") || v.contains("flog2") { return .fLog2 }
            if v.contains("s-log3") || v.contains("slog3")  { return .sLog3 }
            if v.contains("log3g10")               { return .log3G10 }
            if v.contains("v-log") || v.contains("vlog")    { return .vLog }
            if v.contains("apple log") || v.contains("applelog") { return .appleLog }
            // Display-referred looks declare Rec.709 input.
            if v.contains("rec.709") || v.contains("rec709") || v.contains("rec 709") { return .rec709 }
        }
        return nil
    }

    /// Best-guess input space for a to-be-imported `.cube` at an arbitrary URL: read its own
    /// header, then fall back to the filename heuristic. Used to pre-select the import wizard.
    static func detectInput(fileURL: URL) -> LogInputSpace? {
        if let text = try? String(contentsOf: fileURL, encoding: .utf8),
           let declared = inputSpace(fromHeaderText: text) {
            return declared
        }
        // Filename heuristic only (the header path requires bundle/user-dir residence).
        let base = fileURL.deletingPathExtension().lastPathComponent.lowercased()
        if base.contains("flog2") || base.contains("f-log2") { return .fLog2 }
        if base.contains("slog3") || base.contains("s-log3") { return .sLog3 }
        if base.contains("log3g10") { return .log3G10 }
        if base.contains("vlog") || base.contains("v-log") { return .vLog }
        if base.contains("cineon") { return .cineon }
        if base.contains("logc") || base.contains("awg") { return .logC3 }
        if base.contains("rec709") || base.contains("rec.709") || base.contains("709") { return .rec709 }
        return nil
    }

    /// The bundled `AppleLog_to_X` conform cube a LUT needs, accounting for the bundled
    /// "creative look" cubes — they're authored for Rec.709 display input, which the
    /// filename heuristic can't detect. Mirrors `LutPreviewRenderer.gradedCIImage`'s
    /// creative-look rule so the live viewfinder, capture, gallery, and report all
    /// conform a creative look the same way the Luts preview does.
    static func appleLogConformLUTName(forFilename filename: String) -> String {
        if LutCatalog.creativeLookIDs.contains(filename) { return "AppleLog_to_Rec709" }
        return inputSpace(forFilename: filename).appleLogConformLUTName
    }

    /// Human label for the conform input ("Rec.709" for creative looks).
    static func conformDisplayName(forFilename filename: String) -> String {
        if LutCatalog.creativeLookIDs.contains(filename) { return "Rec.709" }
        return inputSpace(forFilename: filename).displayName
    }
}
