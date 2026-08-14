//
//  LUTImportTests.swift
//  DirectorsViewfinderTests
//
//  User-LUT import: a display/Rec.709 LUT is stamped + applied directly; a scene-referred
//  log LUT is BAKED into a display-referred Look (FilmLookBaker). Either way the imported
//  cube classifies as Rec.709 so it routes through the iPhone's processed feed.
//

import Testing
import Foundation
@testable import DirectorsViewfinder

@Suite("User-LUT import – stamp vs bake")
struct LUTImportTests {

    /// A minimal valid 2³ identity .cube (r fastest), optionally with an Input header.
    private func identityCube(header: String? = nil) -> String {
        var s = "TITLE \"probe\"\n"
        if let header { s += "# Input: \(header)\n" }
        s += "LUT_3D_SIZE 2\n"
        for b in 0..<2 { for g in 0..<2 { for r in 0..<2 {
            s += "\(r).0 \(g).0 \(b).0\n"
        }}}
        return s
    }

    private func writeTemp(_ text: String, _ name: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: url)
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    @Test("detectInput reads the header, else the filename")
    func detect() throws {
        let withHeader = try writeTemp(identityCube(header: "Cineon Log"), "probe_cin.cube")
        defer { try? FileManager.default.removeItem(at: withHeader) }
        #expect(LUTInputClassifier.detectInput(fileURL: withHeader) == .cineon)

        let byName = try writeTemp(identityCube(), "MyLook_SLog3.cube")
        defer { try? FileManager.default.removeItem(at: byName) }
        #expect(LUTInputClassifier.detectInput(fileURL: byName) == .sLog3)
    }

    @Test("FilmLookBaker emits a Rec.709-input cube of the base's size")
    func bakeStructure() throws {
        let base = try writeTemp(identityCube(header: "Cineon Log"), "base_log.cube")
        defer { try? FileManager.default.removeItem(at: base) }
        let text = try #require(FilmLookBaker.bakeLookText(baseURL: base, input: .cineon, title: "X Look"))
        #expect(LUTInputClassifier.inputSpace(fromHeaderText: text) == .rec709)
        #expect(text.contains("LUT_3D_SIZE 2"))
    }

    @Test("Importing a log LUT bakes a Look that routes through the processed feed")
    func importLogBakes() throws {
        let src = try writeTemp(identityCube(header: "Cineon Log"), "ImportProbeLog.cube")
        defer { try? FileManager.default.removeItem(at: src) }
        let item = try #require(LUTLibrary.importLUT(from: src, input: .cineon))
        defer { try? FileManager.default.removeItem(at: item.url) }

        #expect(item.id.hasSuffix(" Look.cube"))                     // baked into a Look
        #expect(LUTInputClassifier.inputSpace(forFilename: item.id) == .rec709)   // reads user-dir header
        #expect(LUTInputClassifier.appleLogConformLUTName(forFilename: item.id) == "AppleLog_to_Rec709")
        #expect(FilmEmulationLibrary.isFilmEmulationFilename(item.id))            // → .lookLUT routing
    }

    @Test("Importing a display LUT stamps Rec.709 and keeps the file, applied directly")
    func importDisplayStamps() throws {
        let src = try writeTemp(identityCube(), "ImportProbeDisplay.cube")   // no header
        defer { try? FileManager.default.removeItem(at: src) }
        let item = try #require(LUTLibrary.importLUT(from: src, input: .rec709))
        defer { try? FileManager.default.removeItem(at: item.url) }

        #expect(item.id == "ImportProbeDisplay.cube")                // kept as-is (no bake)
        #expect(LUTInputClassifier.inputSpace(forFilename: item.id) == .rec709)   // stamped header read
        #expect(LUTInputClassifier.appleLogConformLUTName(forFilename: item.id) == "AppleLog_to_Rec709")
    }
}
