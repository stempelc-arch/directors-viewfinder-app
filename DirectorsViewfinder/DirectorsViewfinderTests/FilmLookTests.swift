//
//  FilmLookTests.swift
//  DirectorsViewfinderTests
//
//  Display-referred "Film Look" cubes (e.g. "Kodak 2383 Look.cube"): derived from the print
//  stocks but authored for Rec.709-DISPLAY input, so they apply to the iPhone's already-
//  rendered image (the iPhone's own AE/AWB does the exposure/WB normalising). They must:
//    • be catalogued in the "Film Looks" section,
//    • classify as Rec.709 input (header-declared) → conform via AppleLog_to_Rec709,
//    • route through the `.lookLUT` grade path,
//    • and — the whole point — NOT crush shadows to black or clip highlights to pure white
//      (the failure mode of applying a scene-referred print/DRT to a display signal).
//

import Testing
import Foundation
import CoreGraphics
@testable import DirectorsViewfinder

@Suite("Film Looks – display-referred, robust")
struct FilmLookTests {

    private let kodakLook = "DCI-P3 Kodak 2383 D65 Look.cube"

    /// The Film Stock Look library (Kodak 2383 + Fuji 3513DI × D55/D60/D65), shipped wide (DCI-P3).
    private let expectedStocks = [
        "DCI-P3 Kodak 2383 D55 Look.cube", "DCI-P3 Kodak 2383 D60 Look.cube", "DCI-P3 Kodak 2383 D65 Look.cube",
        "DCI-P3 Fujifilm 3513DI D55 Look.cube", "DCI-P3 Fujifilm 3513DI D60 Look.cube", "DCI-P3 Fujifilm 3513DI D65 Look.cube",
    ]
    /// A few Film Simulation Looks (Fuji, F-Log2 derived).
    private let expectedSims = ["Eterna Look.cube", "Velvia Look.cube", "Provia Look.cube"]

    @Test("Film Stocks + Film Simulations are catalogued; Stocks lead")
    func cataloguedSections() {
        let stocks = Set(LutCatalog.sections.first { $0.category == LutCatalog.categoryStocks }?.luts.map(\.id) ?? [])
        for s in expectedStocks { #expect(stocks.contains(s), "missing stock \(s)") }
        let sims = Set(LutCatalog.sections.first { $0.category == LutCatalog.categorySims }?.luts.map(\.id) ?? [])
        for s in expectedSims { #expect(sims.contains(s), "missing sim \(s)") }
        // Film Stocks lead the library.
        #expect(LutCatalog.categoryOrder.first == LutCatalog.categoryStocks)
        // Shipped wide: no Rec.709 stock variants remain in the library.
        #expect(LUTLibrary.all().allSatisfy { !$0.id.hasPrefix("Rec709 ") })
    }

    @MainActor
    @Test("Selecting a Film Stock routes through a WIDE (DCI-P3) processed feed; output tagged DCI-P3")
    func stockUsesWideFeed() throws {
        // Exactly what the viewfinder picker does: resolve the catalog id → enable.
        let stock = try #require(
            LutCatalog.sections.first { $0.category == LutCatalog.categoryStocks }?.luts.first)
        let engine = ColorPipelineEngine()
        engine.enable(grade: LUTGrade.resolve(fromID: stock.id))
        #expect(engine.usesProcessedFeed)
        #expect(engine.processedFeedIsP3, "Film Stocks ship DCI-P3 → wide feed")
        #expect(GradeRenderer.outputColorSpace(forGradeID: engine.capturedGradeLUTID)
                == CGColorSpace(name: CGColorSpace.dcip3))

        // A Film Simulation is single-gamut Rec.709 → not wide.
        if let sim = LutCatalog.sections.first(where: { $0.category == LutCatalog.categorySims })?.luts.first {
            let e2 = ColorPipelineEngine()
            e2.enable(grade: LUTGrade.resolve(fromID: sim.id))
            #expect(e2.usesProcessedFeed)
            #expect(!e2.processedFeedIsP3)
        }
    }

    @Test("A Look classifies as Rec.709 input (header-declared) and conforms via AppleLog_to_Rec709")
    func classifiesAsRec709() {
        #expect(LUTInputClassifier.inputSpace(forFilename: kodakLook) == .rec709)
        #expect(LUTInputClassifier.appleLogConformLUTName(forFilename: kodakLook) == "AppleLog_to_Rec709")
    }

    @Test("A Look routes through the .lookLUT grade path (conform + apply)")
    func routesAsLookLUT() {
        if case .lookLUT(let item) = LUTGrade.resolve(fromID: kodakLook) {
            #expect(item.id == kodakLook)
        } else {
            Issue.record("Expected .lookLUT for \(kodakLook)")
        }
    }

    @Test("The Look spans the full display range with monotone shadow detail (contrast restored, no crush)")
    func neutralAxisHoldsDetail() throws {
        let item = try #require(LUTLibrary.all().first { $0.id == kodakLook })
        let (n, data) = try Self.parseCube(at: item.url)
        func neutral(_ i: Int) -> [Float] { data[i + i*n + i*n*n] }
        func y(_ i: Int) -> Float { let p = neutral(i); return 0.2126*p[0] + 0.7152*p[1] + 0.0722*p[2] }

        // After diffuse black/white normalization the ramp spans the full display range —
        // true blacks and near-white highlights, so the look isn't flat/washed.
        #expect(y(0) < 0.05)              // black reaches ~0 (not milky)
        #expect(y(n - 1) > 0.9)           // white reaches ~full (not capped/dull)

        // Shadow DETAIL is preserved (distinct, increasing steps near black — no crush).
        #expect(y(1) > y(0))
        #expect(y(3) > y(1))
        #expect(y(2) > 0.005)

        // Monotonic luma along the neutral ramp (a real tone curve, never inverts).
        var last: Float = -1
        for i in 0..<n {
            #expect(y(i) >= last - 1e-4)
            last = y(i)
        }
    }

    // Minimal .cube parser (size + RGB triples in r-fastest order).
    private static func parseCube(at url: URL) throws -> (Int, [[Float]]) {
        let text = try String(contentsOf: url, encoding: .utf8)
        var n = 0; var d: [[Float]] = []
        for raw in text.split(separator: "\n") {
            let l = raw.trimmingCharacters(in: .whitespaces)
            if l.isEmpty || l.hasPrefix("#") || l.hasPrefix("TITLE") { continue }
            if l.hasPrefix("LUT_3D_SIZE") { n = Int(l.split(separator: " ").last!)!; continue }
            if l.hasPrefix("LUT_") || l.hasPrefix("DOMAIN") { continue }
            let f = l.split(separator: " ").compactMap { Float($0) }
            if f.count == 3 { d.append(f) }
        }
        return (n, d)
    }
}
