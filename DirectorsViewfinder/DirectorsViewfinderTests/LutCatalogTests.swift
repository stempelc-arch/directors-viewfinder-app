//
//  LutCatalogTests.swift
//  DirectorsViewfinderTests
//
//  Covers the Luts tab's catalog (every preinstalled LUT, grouped by category) and
//  the test-frame preview renderer. The catalog must surface ALL bundled LUTs exactly
//  once, in a stable category order; the preview must load the bundled Apple-Log test
//  frame and grade it through GradeRenderer.
//

import Testing
import CoreImage
import UIKit
@testable import DirectorsViewfinder

@Suite("LutCatalog – categorization")
struct LutCatalogTests {

    @Test("Catalog is non-empty and every section has LUTs")
    func nonEmpty() {
        #expect(!LutCatalog.sections.isEmpty)
        #expect(!LutCatalog.allLUTs.isEmpty)
        for section in LutCatalog.sections {
            #expect(!section.luts.isEmpty)
        }
    }

    @Test("Sections follow the declared category order")
    func ordered() {
        let order = LutCatalog.categoryOrder
        let present = LutCatalog.sections.map(\.category)
        // present is `order` filtered to the non-empty categories — same relative order.
        #expect(present == order.filter(present.contains))
    }

    @Test("Every catalog LUT id is unique (no LUT listed in two sections)")
    func uniqueIDs() {
        let ids = LutCatalog.allLUTs.map(\.id)
        #expect(Set(ids).count == ids.count)
    }

    @Test("Catalog excludes the None sentinel and user imports")
    func excludesSentinelAndUser() {
        #expect(!LutCatalog.allLUTs.contains { $0.id == LUTLibrary.none.id })
        #expect(LutCatalog.allLUTs.allSatisfy { !$0.isUserImported })
    }

    @Test("Log-transform conform cubes are hidden from the user-facing library")
    func excludesLogTransforms() {
        // No `AppleLog_to_X` / `X_to_Y` utility cube should appear in any section.
        #expect(LutCatalog.allLUTs.allSatisfy { !$0.id.lowercased().contains("_to_") })
    }

    @Test("The library is all display-referred Look cubes (+ creative looks)")
    func libraryIsAllLooks() {
        // Film Stocks ship wide (DCI-P3-prefixed Look cubes).
        let stocks = LutCatalog.sections.first { $0.category == LutCatalog.categoryStocks }
        #expect(stocks != nil)
        #expect(stocks?.luts.allSatisfy { $0.id.hasPrefix("DCI-P3 ") && $0.id.hasSuffix(" Look.cube") } == true)
        // Rec.709 stock variants are retired (shipped wide-only).
        #expect(LutCatalog.allLUTs.allSatisfy { !$0.id.hasPrefix("Rec709 ") })

        // Film Simulations: non-prefixed Look cubes.
        let sims = LutCatalog.sections.first { $0.category == LutCatalog.categorySims }
        #expect(sims != nil)
        #expect(sims?.luts.allSatisfy { $0.id.hasSuffix(" Look.cube") && !$0.id.hasPrefix("DCI-P3 ") } == true)
    }

    @Test("No raw scene-referred print/sim cubes leak into the library")
    func excludesRawScenReferred() {
        // Old Cineon prints, Show LUTs, raw F-Log2 sims and Demystify prints are retired.
        #expect(LutCatalog.allLUTs.allSatisfy {
            !$0.id.hasSuffix(" Show.cube")
                && !$0.id.hasPrefix("FLog2 ")
                && !$0.id.hasPrefix("ArriLogC3AWG3_")
        })
    }

    @Test("Default look is defined, labelled, and kept out of the Creative Looks list")
    func defaultLookSurfaced() {
        let item = LutCatalog.defaultLookItem
        #expect(item?.id == LutCatalog.defaultLookID)
        #expect(item?.displayName == LutCatalog.defaultLookLabel)
        // Pinned at the top of pickers, NOT duplicated in the listed sections.
        #expect(!LutCatalog.allLUTs.contains { $0.id == LutCatalog.defaultLookID })
        // Clean label everywhere it's shown.
        #expect(LutCatalog.displayLabel(forID: LutCatalog.defaultLookID) == LutCatalog.defaultLookLabel)
        #expect(GradeRenderer.displayName(forID: LutCatalog.defaultLookID) == LutCatalog.defaultLookLabel)
    }

    @Test("Default look routes as a Rec.709 creative look on the processed feed")
    func defaultLookRoutesProcessed() {
        // Still routed as a creative look (Rec.709 display → processed feed = the normal image).
        #expect(LutCatalog.creativeLookIDs.contains(LutCatalog.defaultLookID))
        #expect(LUTInputClassifier.appleLogConformLUTName(forFilename: LutCatalog.defaultLookID)
                == "AppleLog_to_Rec709")
        guard case .lookLUT = LUTGrade.resolve(fromID: LutCatalog.defaultLookID) else {
            Issue.record("default look should resolve to .lookLUT"); return
        }
    }

    @Test("Search filters by LUT name and by category")
    func searchFilters() {
        // Category match returns that whole section.
        let byCategory = LutCatalog.sections(matching: "Film Stocks")
        #expect(byCategory.contains { $0.category == LutCatalog.categoryStocks })

        // Name match: "kodak" matches no category name, so every returned row must
        // contain it in its display name.
        let byName = LutCatalog.sections(matching: "kodak")
        #expect(!byName.isEmpty)
        #expect(byName.flatMap(\.luts).allSatisfy {
            $0.displayName.lowercased().contains("kodak")
        })

        // Empty query returns everything.
        #expect(LutCatalog.sections(matching: "   ").count == LutCatalog.sections.count)

        // Nonsense query returns nothing.
        #expect(LutCatalog.sections(matching: "zzzzz-no-such-lut").isEmpty)
    }
}

@MainActor
@Suite("LutPreviewRenderer – test frame")
struct LutPreviewRendererTests {

    @Test("Bundled Apple-Log test frame loads")
    func baseLoads() throws {
        let base = try #require(LutPreviewRenderer.baseImage,
                                "LutTestFrame_AppleLog.png must be bundled")
        #expect(base.extent.width > 0)
        #expect(base.extent.height > 0)
    }

    @Test("Clean preview renders and keeps the base dimensions")
    func cleanPreview() throws {
        let base = try #require(LutPreviewRenderer.baseImage)
        let clean = try #require(LutPreviewRenderer.preview(for: nil))
        #expect(clean.size.width == base.extent.width)
        #expect(clean.size.height == base.extent.height)
    }

    @Test("A film-stock Look previews at full size")
    func filmPreview() throws {
        let prints = try #require(
            LutCatalog.sections.first { $0.category == LutCatalog.categoryStocks })
        let item = try #require(prints.luts.first)
        let base = try #require(LutPreviewRenderer.baseImage)
        let graded = try #require(LutPreviewRenderer.preview(for: item))
        #expect(graded.size.width == base.extent.width)
        #expect(graded.size.height == base.extent.height)
    }
}
