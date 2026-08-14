//
//  LensCatalog.swift
//  DirectorsViewfinder
//
//  Loads the bundled cinema-lens catalog (families → focal lengths) used by the
//  family browser and lens reference screens. Schema version 2.
//

import Foundation

// MARK: - Lens Family

struct LensFamily: Identifiable, Decodable, Hashable {
    let id: String
    let name: String
    let manufacturer: String
    let type: String          // "spherical" | "anamorphic" | "zoom"
    let mount: String
    let squeeze: Double
    let coverage: String      // "S35" | "FF" | "LF" | "S16" | "VistaVision"
    let notes: String
    let focals: [CatalogFocal]

    // Schema v2 extended fields (optional for back-compat)
    let era: String?                    // "vintage" | "classic" | "modern"
    let priceClass: String?             // "rental-A" | "rental-B" | "buy-pro" | "buy-indie" | "vintage"
    let renderingCharacter: String?     // "clinical" | "neutral" | "warm" | "vintage" | "dreamy" | "contrasty" | "soft"
    let bokehCharacter: String?         // "smooth" | "nervous" | "swirly" | "oval" | "cat-eye"
    let chromaticAberration: String?    // "none" | "minimal" | "moderate" | "heavy"
    let vignetting: String?
    let distortion: String?
    let comaFlare: String?
    let notableProductions: [String]?
    let rentalHouses: [String]?
    /// Manufacturer or other primary source used to verify this family.
    let sourceURL: String?
    /// ISO-8601 date when the source was last checked.
    let verifiedAt: String?
    /// "current" | "announced" | "discontinued" | "historical"
    let releaseStatus: String?

    var isAnamorphic: Bool { type == "anamorphic" }
    var isZoom: Bool { type == "zoom" }

    /// Representative image circle for this family (median of focals, or coverage default).
    var imageCircleMM: Double {
        let values = focals.compactMap { $0.imageCircleMM }
        guard !values.isEmpty else {
            switch coverage {
            case "S16": return 14.5
            case "S35": return 31.5
            case "FF":  return 43.3
            case "LF":  return 46.5
            case "VistaVision": return 54.9
            default:    return 31.5
            }
        }
        let sorted = values.sorted()
        return sorted[sorted.count / 2]
    }

    var eraDisplay: String {
        switch era {
        case "vintage": return "Vintage"
        case "classic": return "Classic"
        case "modern":  return "Modern"
        default:        return "—"
        }
    }

    var coverageDisplay: String {
        switch coverage {
        case "S35":         return "Super 35"
        case "FF":          return "Full Frame"
        case "LF":          return "Large Format"
        case "S16":         return "Super 16"
        case "VistaVision": return "VistaVision"
        default:            return coverage
        }
    }

    /// Text used for searching across all relevant fields.
    var searchHaystack: String {
        let productions = notableProductions?.joined(separator: " ") ?? ""
        return "\(name) \(manufacturer) \(type) \(coverage) \(era ?? "") \(releaseStatus ?? "") \(renderingCharacter ?? "") \(notes) \(productions)".lowercased()
    }

    var source: URL? {
        guard let sourceURL else { return nil }
        return URL(string: sourceURL)
    }

    static func == (lhs: LensFamily, rhs: LensFamily) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

// MARK: - Catalog Focal

struct CatalogFocal: Decodable, Hashable, Identifiable {
    let mm: Double
    let maxT: Double
    let minT: Double?
    let label: String?

    // Schema v2 per-focal specs
    let imageCircleMM: Double?
    let closeFocusM: Double?
    let closeFocusFt: Double?
    let weightKg: Double?
    let lengthMM: Double?
    let frontDiameterMM: Double?
    let filterSizeMM: Double?
    let anamorphicFlares: Bool?
    let flarePredominantColor: String?
    let distortion: String?
    let coating: String?
    let iris: String?
    let era: String?

    private var focalText: String {
        mm.rounded() == mm ? String(Int(mm)) : String(format: "%g", mm)
    }

    // A label often describes the whole rehoused series and is repeated on every
    // focal, while zoom configurations can share the same nominal `mm`. Combining
    // both produces a stable identity for either shape of record.
    var id: String { label.map { "\(focalText)|\($0)" } ?? focalText }
    var displayName: String { label ?? "\(focalText)mm" }

    var closeFocusDisplay: String {
        if let m = closeFocusM, let ft = closeFocusFt {
            return String(format: "%.2fm / %.1fft", m, ft)
        } else if let m = closeFocusM {
            return String(format: "%.2fm", m)
        }
        return "—"
    }

    var weightDisplay: String {
        guard let kg = weightKg else { return "—" }
        return String(format: "%.1f kg / %.1f lb", kg, kg * 2.205)
    }

    var lengthDisplay: String {
        guard let l = lengthMM else { return "—" }
        return String(format: "%.0fmm", l)
    }

    var frontDiameterDisplay: String {
        guard let d = frontDiameterMM else { return "—" }
        return String(format: "%.0fmm", d)
    }
}

// MARK: - File envelope

private struct CatalogFile: Decodable {
    let schemaVersion: Int
    let families: [LensFamily]
}

// MARK: - Catalog singleton

enum LensCatalog {

    /// All families, loaded once from bundle.
    static let families: [LensFamily] = {
        guard let url = Bundle.main.url(forResource: "LensCatalog", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let file = try? JSONDecoder().decode(CatalogFile.self, from: data)
        else {
            AppLog.data.error("[LensCatalog] ⚠️ Could not load LensCatalog.json")
            return []
        }
        // Historical import batches contained a handful of duplicate or conflated
        // listings. Keep the best-supported record while their source rows remain
        // available for audit/migration work.
        let suppressedImports: Set<String> = [
            "Fujinon|Alura 18-80mm",       // same ARRI/Fujinon lens as ARRI entry
            "Fujinon|Alura 45-250mm",      // same ARRI/Fujinon lens as ARRI entry
            "ZEISS|Master Prime",          // same ARRI/ZEISS family as ARRI entry
            "Schneider Kreuznach|Xenon FF-Prime", // duplicate, includes unsupported 135mm
            "Tokina|Vista One Prime",      // incomplete duplicate of Vista One
            "Tokina|Vista-One"             // erroneous 18-90 zoom conflation
        ]
        let suppressedIDs = Set(file.families.lazy
            .map(\.id)
            .filter { $0.hasSuffix("-legacy-import") || $0.hasSuffix("-import-error") || $0.hasSuffix("-import-duplicate") })
        let visibleFamilies = file.families.filter {
            !suppressedImports.contains("\($0.manufacturer)|\($0.name)") &&
            !suppressedIDs.contains($0.id)
        }

        // Keep presentation deterministic even when source records are appended in batches.
        return visibleFamilies.sorted {
            ($0.manufacturer.localizedStandardCompare($1.manufacturer) == .orderedAscending) ||
            ($0.manufacturer == $1.manufacturer &&
             $0.name.localizedStandardCompare($1.name) == .orderedAscending)
        }
    }()

    // MARK: Filtering

    static func families(matching query: String) -> [LensFamily] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return families }
        return families.filter { $0.searchHaystack.contains(q) }
    }

    static func families(type: String) -> [LensFamily] {
        families.filter { $0.type == type }
    }

    static func families(era: String) -> [LensFamily] {
        families.filter { $0.era == era }
    }

    static func families(coverage: String) -> [LensFamily] {
        families.filter { $0.coverage == coverage }
    }

    // MARK: Grouped accessors

    static var byManufacturer: [(String, [LensFamily])] {
        let dict = Dictionary(grouping: families, by: \.manufacturer)
        return dict.sorted { $0.key < $1.key }.map { ($0.key, $0.value.sorted { $0.name < $1.name }) }
    }

    static var manufacturers: [String] {
        Array(Set(families.map(\.manufacturer))).sorted()
    }

    /// IDs retired when fragmented or incorrectly named imports were consolidated.
    /// Keep this mapping stable so existing projects and favorites continue to resolve.
    private static let familyIDAliases: [String: String] = [
        "dzo-pictor-50-125": "dzo-pictor",
        "laowa-ranger-15x": "laowa-ranger-ff",
        "sirui-venice-anamorphic": "sirui-venus-16x"
    ]

    static func canonicalFamilyID(_ id: String) -> String {
        familyIDAliases[id] ?? id
    }

    /// Resolves both current and retired saved catalog IDs.
    static func family(id: String) -> LensFamily? {
        let resolvedID = canonicalFamilyID(id)
        return families.first { $0.id == resolvedID }
    }

    // MARK: Lens builder

    /// Builds a SwiftData `Lens` for a catalog focal. Caller inserts into context.
    static func makeLens(family: LensFamily, focal: CatalogFocal) -> Lens {
        let displayName = "\(family.name) \(focal.displayName)"

        // Parse zoom range from label. Handles formats like:
        //   "18-80mm", "EZ-1 S35 15-40mm", "XK6x20 20-120mm", "30-60mm EZ-1"
        // Strategy: find the first occurrence of "number-number" in the label.
        var wideEnd: Double? = nil
        var teleEnd: Double? = nil
        if family.isZoom, let label = focal.label {
            let pattern = #"(\d+(?:\.\d+)?)-(\d+(?:\.\d+)?)"#
            if let regex = try? NSRegularExpression(pattern: pattern),
               let match = regex.firstMatch(in: label,
                                            range: NSRange(label.startIndex..., in: label)),
               match.numberOfRanges == 3,
               let r1 = Range(match.range(at: 1), in: label),
               let r2 = Range(match.range(at: 2), in: label),
               let w = Double(label[r1]),
               let t = Double(label[r2]),
               w < t {   // sanity check: wide end < tele end
                wideEnd = w
                teleEnd = t
            }
        }

        return Lens(
            name: displayName,
            manufacturer: family.manufacturer,
            focalLengthMM: focal.mm,
            maxAperture: focal.maxT,
            minAperture: focal.minT ?? 22,
            mount: family.mount,
            isAnamorphic: family.isAnamorphic,
            anamorphicSqueeze: family.squeeze,
            zoomWideEndMM: wideEnd,
            zoomTeleEndMM: teleEnd,
            imageCircleMM: focal.imageCircleMM ?? family.imageCircleMM
        )
    }
}
