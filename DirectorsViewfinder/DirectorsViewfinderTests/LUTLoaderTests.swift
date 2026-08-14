//
//  LUTLoaderTests.swift
//  DirectorsViewfinderTests
//
//  Verifies the .cube 3D-LUT parser: dimension detection, RGBA payload sizing,
//  comment/metadata skipping, and rejection of malformed or unsupported files.
//

import Testing
import Foundation
@testable import DirectorsViewfinder

/// Generates a valid identity .cube of the given size.
private func identityCube(size: Int, title: String? = nil) -> String {
    var lines: [String] = []
    if let title { lines.append("TITLE \"\(title)\"") }
    lines.append("LUT_3D_SIZE \(size)")
    lines.append("# generated identity cube")
    let denom = Double(size - 1)
    // .cube order: R fastest, then G, then B.
    for b in 0..<size {
        for g in 0..<size {
            for r in 0..<size {
                lines.append("\(Double(r)/denom) \(Double(g)/denom) \(Double(b)/denom)")
            }
        }
    }
    return lines.joined(separator: "\n")
}

@Suite("LUTLoader – valid cubes")
struct LUTValidCubeTests {

    @Test("A 2³ identity cube parses with the right dimension")
    func parses2x2x2() throws {
        let lut = try #require(LUTLoader.parseCube(text: identityCube(size: 2)))
        #expect(lut.dimension == 2)
    }

    @Test("Payload length is dimension³ × 4 floats")
    func payloadSizing() throws {
        let size = 4
        let lut = try #require(LUTLoader.parseCube(text: identityCube(size: size)))
        let expectedFloats = size * size * size * 4
        #expect(lut.data.count == expectedFloats * MemoryLayout<Float>.size)
    }

    @Test("TITLE and comment lines are ignored")
    func skipsMetadataAndComments() throws {
        let lut = try #require(LUTLoader.parseCube(text: identityCube(size: 3, title: "My LUT")))
        #expect(lut.dimension == 3)
    }

    @Test("A 17³ cube (the bundled LUT size) parses")
    func parses17Cube() throws {
        let lut = try #require(LUTLoader.parseCube(text: identityCube(size: 17)))
        #expect(lut.dimension == 17)
        #expect(lut.data.count == 17 * 17 * 17 * 4 * MemoryLayout<Float>.size)
    }

    @Test("A 65³ cube is downsampled to the 33³ preview cap")
    func downsamplesLargeCube() throws {
        // 65-grid LUTs (Demystify FPEs) are too heavy for the live feed — they
        // must be capped at 33 to fix the Eterna-style preview lag.
        let lut = try #require(LUTLoader.parseCube(text: identityCube(size: 65)))
        #expect(lut.dimension == LUTLoader.maxGridSize)   // 33
        #expect(lut.data.count == 33 * 33 * 33 * 4 * MemoryLayout<Float>.size)
    }

    @Test("Downsampling an identity cube preserves identity values")
    func downsampleKeepsIdentity() throws {
        // An identity LUT downsampled is still identity (corners/middle map to self).
        let lut = try #require(LUTLoader.parseCube(text: identityCube(size: 65)))
        lut.data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            let f = raw.bindMemory(to: Float.self)
            // First entry (0,0,0) → black; last → white.
            #expect(abs(f[0]) < 0.02 && abs(f[1]) < 0.02 && abs(f[2]) < 0.02)
            let n = 33 * 33 * 33
            #expect(abs(f[(n - 1) * 4] - 1.0) < 0.02)
        }
    }
}

@Suite("LUTLoader – rejection of bad input")
struct LUTRejectionTests {

    @Test("Empty text returns nil")
    func emptyIsNil() {
        #expect(LUTLoader.parseCube(text: "") == nil)
    }

    @Test("Wrong entry count for the declared size returns nil")
    func truncatedCubeIsNil() {
        // Declares size 3 (needs 27 rows) but supplies only one.
        let text = "LUT_3D_SIZE 3\n0.0 0.0 0.0"
        #expect(LUTLoader.parseCube(text: text) == nil)
    }

    @Test("1D LUTs are explicitly unsupported (nil)")
    func oneDimensionalIsNil() {
        let text = "LUT_1D_SIZE 16\n0.0 0.0 0.0"
        #expect(LUTLoader.parseCube(text: text) == nil)
    }

    @Test("Missing LUT_3D_SIZE header returns nil")
    func noSizeHeaderIsNil() {
        let text = "0.0 0.0 0.0\n1.0 1.0 1.0"
        #expect(LUTLoader.parseCube(text: text) == nil)
    }

    @Test("Size of 1 is rejected (needs > 1)")
    func sizeOneIsNil() {
        let text = "LUT_3D_SIZE 1\n0.0 0.0 0.0"
        #expect(LUTLoader.parseCube(text: text) == nil)
    }
}
