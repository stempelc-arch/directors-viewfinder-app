//
//  LutCatalog.swift
//  DirectorsViewfinder
//
//  Categorizes every PREINSTALLED LUT for the Luts tab's Library segment.
//
//  The whole library is now DISPLAY-REFERRED "Look" cubes (`<…> Look.cube`), derived from
//  the film stocks/sims and applied to the iPhone's PROCESSED video (see "FILM LOOKS" in
//  the project guide). Three sections:
//    • Film Stocks       — print emulations (Kodak 2383, Fuji 3513DI). Each entry is the
//                          Rec.709 variant; the viewfinder's output chip toggles it to the
//                          DCI-P3 sibling. White point → Warm (D55) / Neutral (D60) / Daylight (D65).
//    • Film Simulations  — Fuji camera looks (Eterna, Velvia, Provia, …). Rec.709, single gamut.
//    • Creative Looks    — the bundled stylistic cubes (Resources/LUTs), already Rec.709 display.
//  Log-transform conform cubes (`AppleLog_to_X`) are internal and never listed. User imports
//  are listed separately by the "User" segment.
//

import CoreImage
import Foundation

enum LutCatalog {

    static let categoryStocks   = "Film Stocks"
    static let categorySims     = "Film Simulations"
    static let categoryCreative = "Creative Looks"

    /// The DEFAULT look — the iPhone's standard Rec.709 colour. It's an identity grade
    /// applied on the processed feed, so it's just Apple's normal image. Shown at the TOP
    /// of every picker and selected by default (replaces the old "None / clean log").
    /// Excluded from the Creative Looks LIST so it isn't duplicated, but still routed as a
    /// Rec.709 creative look by the pipeline (see `creativeLookIDs`).
    static let defaultLookID = "01_Rec709_Neutral.cube"
    static let defaultLookLabel = "Rec.709 (Default iPhone color)"

    /// The `LUTItem` for the default look (nil only if the cube is missing).
    static var defaultLookItem: LUTItem? {
        guard let item = LUTLibrary.all().first(where: { $0.id == defaultLookID }) else { return nil }
        return LUTItem(id: item.id, displayName: defaultLookLabel, url: item.url, isUserImported: false)
    }

    /// Display order of the sections.
    static let categoryOrder = [categoryStocks, categorySims, categoryCreative]

    struct Section: Identifiable {
        let category: String
        let luts: [LUTItem]
        var id: String { category }
    }

    /// All preinstalled LUTs grouped + ordered by category. Built once.
    static let sections: [Section] = {
        var byCategory: [String: [LUTItem]] = [:]

        // Film Looks (`<…> Look.cube`). Print stocks ship in wide gamut, carrying a "DCI-P3 "
        // prefix; Fuji sims have no prefix. Resolved via LUTLibrary.all() so the flat
        // (synchronized-group) build finds them. BUNDLED only — user imports live in the
        // browser's separate "User" segment, not the Library catalog. (Including them let a
        // transient user file leak into this one-time static, which broke the parity proof
        // when the file was later removed.)
        for item in LUTLibrary.all() where item.id.hasSuffix(" Look.cube") && !item.isUserImported {
            if item.id.hasPrefix("DCI-P3 ") || item.id.hasPrefix("Rec709 ") {
                byCategory[categoryStocks, default: []].append(
                    LUTItem(id: item.id, displayName: stockLabel(item.id), url: item.url, isUserImported: false))
            } else {
                byCategory[categorySims, default: []].append(
                    LUTItem(id: item.id, displayName: simLabel(item.id), url: item.url, isUserImported: false))
            }
        }

        var claimed = Set(byCategory.values.flatMap { $0 }.map(\.id))

        // Creative looks — the bundled Resources/LUTs cubes (already Rec.709 display input).
        // Skip the `_to_` conform utilities (internal) and any Look cube caught by a flat scan.
        for url in bundledCubes(subdirectory: "LUTs", rootFilter: { _ in true }) {
            let id = url.lastPathComponent
            guard !claimed.contains(id) else { continue }
            if id.hasSuffix(" Look.cube") || id.contains("_to_") { continue }
            claimed.insert(id)
            // The default look is shown at the top of pickers, not in the Creative list.
            if id == defaultLookID { continue }
            byCategory[categoryCreative, default: []].append(
                LUTItem(id: id, displayName: prettyName(url), url: url, isUserImported: false))
        }

        return categoryOrder.compactMap { cat in
            guard let luts = byCategory[cat], !luts.isEmpty else { return nil }
            let sorted = luts.sorted {
                $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending
            }
            return Section(category: cat, luts: sorted)
        }
    }()

    /// Flat list of every catalog LUT, across all sections.
    static var allLUTs: [LUTItem] { sections.flatMap(\.luts) }

    /// Ids of the bundled creative-look cubes (Rec.709 display input — conform via Rec.709).
    /// Includes the default look, which is routed as Rec.709 even though it's listed
    /// separately (at the top of pickers) rather than in the Creative Looks section.
    static let creativeLookIDs: Set<String> = Set(
        (sections.first { $0.category == categoryCreative }?.luts.map(\.id) ?? []) + [defaultLookID])

    /// Sections filtered by a free-text query (matches LUT name OR category).
    static func sections(matching query: String) -> [Section] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return sections }
        return sections.compactMap { section in
            if section.category.lowercased().contains(q) { return section }
            let hits = section.luts.filter { $0.displayName.lowercased().contains(q) }
            return hits.isEmpty ? nil : Section(category: section.category, luts: hits)
        }
    }

    // MARK: - Labels

    /// "Rec709 Kodak 2383 D65 Look.cube" → "Kodak 2383 — Daylight". White point D55/D60/D65 →
    /// Warm/Neutral/Daylight. (Gamut prefix dropped — the output chip shows Rec.709/DCI-P3.)
    static func stockLabel(_ id: String) -> String {
        var s = id
        for p in ["Rec709 ", "DCI-P3 "] where s.hasPrefix(p) { s.removeFirst(p.count) }
        s = s.replacingOccurrences(of: " Look.cube", with: "")
             .replacingOccurrences(of: "Fujifilm ", with: "Fuji ")
        for (code, word) in [("D55", "Warm"), ("D60", "Neutral"), ("D65", "Daylight")] {
            if let r = s.range(of: " \(code)") { s.replaceSubrange(r, with: " — \(word)") }
        }
        return s
    }

    /// "Eterna Look.cube" → "Eterna".
    static func simLabel(_ id: String) -> String {
        id.replacingOccurrences(of: " Look.cube", with: "")
    }

    /// A clean, gamut-agnostic display label for any look id — for the viewfinder chip etc.
    /// Print stocks → "Fuji 3513DI — Warm" (no Rec709/DCI-P3 prefix; the gamut has its own
    /// chip); Fuji sims → the bare name; creative looks → de-prefixed/cleaned
    /// ("01_Rec709_Neutral.cube" → "Rec.709 Neutral"); user looks → the bare name.
    static func displayLabel(forID id: String) -> String {
        if id == defaultLookID { return defaultLookLabel }
        if id.hasPrefix("Rec709 ") || id.hasPrefix("DCI-P3 ") { return stockLabel(id) }
        if id.hasSuffix(" Look.cube") { return simLabel(id) }
        return prettyName(fromFilename: id)
    }

    // MARK: - Helpers

    /// Bundled `.cube` URLs in a subdirectory (folder-reference build), falling back
    /// to a filtered root scan (synchronized-group build copies files flat).
    private static func bundledCubes(subdirectory: String,
                                     rootFilter: (String) -> Bool) -> [URL] {
        if let urls = Bundle.main.urls(forResourcesWithExtension: "cube", subdirectory: subdirectory),
           !urls.isEmpty {
            return urls
        }
        let root = Bundle.main.urls(forResourcesWithExtension: "cube", subdirectory: nil) ?? []
        return root.filter { rootFilter($0.lastPathComponent) }
    }

    private static func prettyName(_ url: URL) -> String {
        prettyName(fromFilename: url.lastPathComponent)
    }

    /// "01_Rec709_Neutral.cube" → "Rec.709 Neutral": drop the extension + leading order
    /// prefix ("01_"), underscores → spaces, and tidy "Rec709" → "Rec.709".
    static func prettyName(fromFilename filename: String) -> String {
        var s = filename
        if let dot = s.lastIndex(of: ".") { s = String(s[..<dot]) }
        s = s.replacingOccurrences(of: "_", with: " ")
             .replacingOccurrences(of: #"^\d+\s+"#, with: "", options: .regularExpression)
             .replacingOccurrences(of: "Rec709", with: "Rec.709")
        return s
    }
}
