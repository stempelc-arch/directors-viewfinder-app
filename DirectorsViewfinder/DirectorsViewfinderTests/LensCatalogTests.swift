//
//  LensCatalogTests.swift
//  DirectorsViewfinderTests
//
//  Verifies the lens-catalog value types: JSON decoding, the image-circle
//  median + coverage fallback, type flags, display formatting, and the search
//  haystack. Uses synthetic JSON so it doesn't depend on the bundled catalog.
//

import Testing
import Foundation
@testable import DirectorsViewfinder

private func decodeFamily(_ json: String) throws -> LensFamily {
    try JSONDecoder().decode(LensFamily.self, from: Data(json.utf8))
}

private func decodeFocal(_ json: String) throws -> CatalogFocal {
    try JSONDecoder().decode(CatalogFocal.self, from: Data(json.utf8))
}

@Suite("LensFamily – decoding & flags")
struct LensFamilyDecodeTests {

    private let anamorphicJSON = """
    {
      "id": "cooke-ana", "name": "Cooke Anamorphic", "manufacturer": "Cooke",
      "type": "anamorphic", "mount": "PL", "squeeze": 2.0, "coverage": "S35",
      "notes": "swirly", "era": "modern", "renderingCharacter": "warm",
      "notableProductions": ["A Film"],
      "focals": [
        {"mm": 32, "maxT": 2.3, "imageCircleMM": 30.0},
        {"mm": 50, "maxT": 2.3, "imageCircleMM": 31.0},
        {"mm": 100, "maxT": 2.3, "imageCircleMM": 32.0}
      ]
    }
    """

    @Test("Decodes a full family with v2 fields")
    func decodesFullFamily() throws {
        let fam = try decodeFamily(anamorphicJSON)
        #expect(fam.id == "cooke-ana")
        #expect(fam.focals.count == 3)
        #expect(fam.isAnamorphic)
        #expect(!fam.isZoom)
    }

    @Test("imageCircleMM returns the median of the focals' values")
    func imageCircleMedian() throws {
        let fam = try decodeFamily(anamorphicJSON)
        // values 30,31,32 → median 31.
        #expect(fam.imageCircleMM == 31.0)
    }

    @Test("imageCircleMM falls back to a coverage default when focals omit it")
    func imageCircleFallback() throws {
        let json = """
        {
          "id": "x", "name": "X", "manufacturer": "Y", "type": "spherical",
          "mount": "PL", "squeeze": 1.0, "coverage": "FF", "notes": "",
          "focals": [{"mm": 50, "maxT": 1.4}]
        }
        """
        let fam = try decodeFamily(json)
        #expect(fam.imageCircleMM == 43.3)   // FF default
    }

    @Test("Coverage + era display strings are human-readable")
    func displayStrings() throws {
        let fam = try decodeFamily(anamorphicJSON)
        #expect(fam.coverageDisplay == "Super 35")
        #expect(fam.eraDisplay == "Modern")
    }

    @Test("searchHaystack is lowercased and spans key fields")
    func searchHaystack() throws {
        let fam = try decodeFamily(anamorphicJSON)
        let hay = fam.searchHaystack
        #expect(hay == hay.lowercased())
        #expect(hay.contains("cooke"))
        #expect(hay.contains("anamorphic"))
        #expect(hay.contains("a film"))   // notable production folded in
    }

    @Test("Zoom type sets isZoom and not isAnamorphic")
    func zoomFlags() throws {
        let json = """
        {
          "id": "z", "name": "Zoom", "manufacturer": "Y", "type": "zoom",
          "mount": "PL", "squeeze": 1.0, "coverage": "S35", "notes": "",
          "focals": [{"mm": 24, "maxT": 2.8}, {"mm": 290, "maxT": 2.8}]
        }
        """
        let fam = try decodeFamily(json)
        #expect(fam.isZoom)
        #expect(!fam.isAnamorphic)
    }

    @Test("Families are Hashable & Equatable by id")
    func equalityById() throws {
        let a = try decodeFamily(anamorphicJSON)
        let b = try decodeFamily(anamorphicJSON)
        #expect(a == b)
        #expect(Set([a, b]).count == 1)
    }
}

@Suite("CatalogFocal – display formatting")
struct CatalogFocalTests {

    @Test("displayName uses the label when present, else mm")
    func displayName() throws {
        let labelled = try decodeFocal(#"{"mm": 50, "maxT": 2.0, "label": "50mm T2"}"#)
        #expect(labelled.displayName == "50mm T2")
        #expect(labelled.id == "50|50mm T2")
        let bare = try decodeFocal(#"{"mm": 35, "maxT": 2.0}"#)
        #expect(bare.displayName == "35mm")
    }

    @Test("Fractional focal lengths retain their precision")
    func fractionalDisplayName() throws {
        let focal = try decodeFocal(#"{"mm": 10.5, "maxT": 2.8}"#)
        #expect(focal.id == "10.5")
        #expect(focal.displayName == "10.5mm")
    }

    @Test("closeFocusDisplay shows both units when both are present")
    func closeFocusBothUnits() throws {
        let f = try decodeFocal(#"{"mm": 50, "maxT": 2.0, "closeFocusM": 0.45, "closeFocusFt": 1.5}"#)
        #expect(f.closeFocusDisplay == "0.45m / 1.5ft")
    }

    @Test("closeFocusDisplay falls back to a dash when absent")
    func closeFocusDash() throws {
        let f = try decodeFocal(#"{"mm": 50, "maxT": 2.0}"#)
        #expect(f.closeFocusDisplay == "—")
    }

    @Test("weightDisplay converts kg to lb")
    func weightDisplay() throws {
        let f = try decodeFocal(#"{"mm": 50, "maxT": 2.0, "weightKg": 2.0}"#)
        // 2.0 kg → 4.41 lb
        #expect(f.weightDisplay == "2.0 kg / 4.4 lb")
    }

    @Test("Missing optional specs render as a dash, not a crash")
    func missingSpecsDash() throws {
        let f = try decodeFocal(#"{"mm": 50, "maxT": 2.0}"#)
        #expect(f.weightDisplay == "—")
        #expect(f.lengthDisplay == "—")
        #expect(f.frontDiameterDisplay == "—")
    }
}


@Suite("Bundled lens catalog integrity")
struct BundledLensCatalogIntegrityTests {

    @Test("Family IDs are unique persistence keys")
    func uniqueFamilyIDs() {
        let ids = LensCatalog.families.map(\.id)
        #expect(Set(ids).count == ids.count)
    }

    @Test("Focal identities are unique within every family")
    func uniqueFocalIDs() {
        for family in LensCatalog.families {
            let ids = family.focals.map(\.id)
            #expect(Set(ids).count == ids.count, "duplicate focal identity in \(family.id)")
        }
    }

    @Test("Geometry and optical values are plausible")
    func valuesArePlausible() {
        for family in LensCatalog.families {
            #expect(!family.focals.isEmpty, "\(family.id) has no lenses")
            #expect(["spherical", "anamorphic", "zoom"].contains(family.type), "\(family.id) type")
            #expect(family.squeeze >= 1.0 && family.squeeze <= 2.0, "\(family.id) squeeze")
            for focal in family.focals {
                #expect(focal.mm > 0 && focal.mm <= 2000, "\(family.id) focal")
                #expect(focal.maxT > 0 && focal.maxT <= 16, "\(family.id) max T")
                if let circle = focal.imageCircleMM {
                    #expect(circle >= 5 && circle <= 80, "\(family.id) image circle")
                }
            }
        }
    }

    @Test("Provenance and release-state metadata are internally consistent")
    func provenanceIsConsistent() {
        let statuses = Set(["current", "announced", "discontinued", "historical"])
        for family in LensCatalog.families {
            if family.sourceURL != nil {
                #expect(family.source != nil, "invalid source URL for \(family.id)")
                #expect(family.verifiedAt != nil, "missing verification date for \(family.id)")
            }
            if let status = family.releaseStatus {
                #expect(statuses.contains(status), "unknown release status for \(family.id)")
                #expect(family.source != nil, "release status lacks source for \(family.id)")
            }
        }
    }

    @Test("Official-source corrections and expansions are complete")
    func verifiedFamiliesAreComplete() {
        let expected: [String: [Double]] = [
            "arri-enso-prime": [10.5, 14, 18, 21, 24, 28, 32, 40, 47, 58, 75, 105, 150, 250],
            "zeiss-nano-prime": [18, 24, 35, 50, 75, 100],
            "atlas-mercury-15x": [24, 27, 32, 36, 42, 54, 72, 95, 138],
            "atlas-orion-2x": [18, 21, 25, 28, 32, 40, 50, 65, 80, 100, 135, 200],
            "atlas-orion-silver-2x": [18, 21, 25, 28, 32, 40, 50, 65, 80, 100, 135, 200],
            "tokina-vista-prime": [18, 21, 25, 29, 35, 40, 50, 65, 85, 105, 135, 180],
            "tokina-vista-one": [18, 25, 35, 50, 85, 105, 135],
            "tokina-vista-c-prime": [18, 21, 25, 29, 35, 40, 50, 65, 85, 105, 135],
            "tokina-vista-p-prime": [18, 21, 25, 29, 35, 40, 50, 65, 85, 105, 135, 180],
            "tokina-zoom-11-20": [11],
            "tokina-zoom-16-28-mk2": [16],
            "tokina-zoom-25-75": [25],
            "tokina-zoom-50-135-mk2": [50],
            "tokina-100-macro": [100],
            "sigma-ff-high-speed": [14, 20, 24, 28, 35, 40, 50, 65, 85, 105, 135],
            "sigma-aizu-prime": [25, 27, 32, 35, 40, 50, 65, 75],
            "canon-cn-e-prime": [14, 20, 24, 35, 50, 85, 135],
            "canon-sumire-prime": [14, 20, 24, 35, 50, 85, 135],
            "canon-cne-zoom": [15.5, 30],
            "canon-rf-prime": [14, 20, 24, 35, 50, 85, 135],
            "dzo-pictor": [12, 14, 20, 50],
            "dzo-vespid": [12, 16, 21, 25, 35, 40, 50, 75, 90, 100, 125],
            "dzo-vespid2": [18, 24, 35, 50, 85, 105],
            "laowa-argus": [28, 35, 45],
            "laowa-nanomorph-15x": [27, 35, 50, 65, 80],
            "laowa-proteus-2x": [20, 28, 35, 45, 60, 85, 100],
            "laowa-ranger-ff": [16, 28, 75],
            "laowa-ranger-s35": [11, 17, 50],
            "laowa-nanomorph-lf-15x": [32, 42, 55, 85],
            "sirui-venus-16x": [35, 50, 75, 100, 150],
            "sirui-venus-135-18x": [135],
            "sirui-night-walker-s35": [16, 24, 35, 55, 75],
            "sirui-saturn-16x": [35, 50, 75]
        ]
        for (id, focals) in expected {
            let family = LensCatalog.families.first { $0.id == id }
            #expect(family != nil, "missing \(id)")
            #expect(family?.focals.map(\.mm) == focals, "incomplete \(id)")
            #expect(family?.source != nil, "\(id) lacks a source")
            #expect(family?.verifiedAt == "2026-07-16", "\(id) verification date")
            #expect(family?.releaseStatus == "current", "\(id) release status")
        }
    }

    @Test("Retired fragmented IDs resolve to their canonical family")
    func legacyAliasesResolve() {
        #expect(LensCatalog.family(id: "dzo-pictor-50-125")?.id == "dzo-pictor")
        #expect(LensCatalog.family(id: "laowa-ranger-15x")?.id == "laowa-ranger-ff")
        #expect(LensCatalog.family(id: "sirui-venice-anamorphic")?.id == "sirui-venus-16x")
    }

    @Test("Known fragmented imports are not presented")
    func fragmentedImportsAreSuppressed() {
        let names = Set(LensCatalog.families.map { "\($0.manufacturer)|\($0.name)" })
        #expect(!names.contains("Fujinon|Alura 18-80mm"))
        #expect(!names.contains("ZEISS|Master Prime"))
        #expect(!names.contains("Tokina|Vista-One"))
        #expect(!names.contains("Schneider Kreuznach|Xenon FF-Prime"))
        #expect(!LensCatalog.families.contains { $0.id.contains("legacy-import") || $0.id.contains("import-error") })
        #expect(!names.contains("Atlas Lens Co.|Aries FF Prime"))
        #expect(!names.contains("DZO Film|Octavia Prime"))
    }
}
