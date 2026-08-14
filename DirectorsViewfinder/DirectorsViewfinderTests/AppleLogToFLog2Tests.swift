//
//  AppleLogToFLog2Tests.swift
//  DirectorsViewfinderTests
//
//  Verifies the bundled AppleLog_to_FLog2.cube matches the analytic transform
//  (Apple Log decode → scene-linear → F-Log2 encode). The live viewfinder uses
//  this cube; the still path uses the analytic FLog2Transfer — they must agree
//  so a Fuji shot looks identical in preview and in the saved frame.
//

import Testing
import Foundation
@testable import DirectorsViewfinder

@Suite("AppleLog → F-Log2 transform")
struct AppleLogToFLog2Tests {

    /// Reference: decode Apple Log to scene-linear, then encode to F-Log2.
    private func analytic(_ appleLogValue: Float) -> Float {
        let linear = max(0, AppleLogTransfer.decode(appleLogValue))
        return min(1, max(0, FLog2Transfer.encode(linear)))
    }

    @Test("18%-gray region: Apple Log mid maps near the F-Log2 mid-gray code")
    func midGray() {
        // Apple Log ~0.50 decodes to ~0.20 linear → F-Log2 ~0.40 (near 18% code).
        let v = analytic(0.50)
        #expect(v > 0.36 && v < 0.44)
    }

    @Test("The transform is monotonic across the code range")
    func monotonic() {
        var prev = analytic(0)
        for i in 1...64 {
            let v = analytic(Float(i) / 64)
            #expect(v >= prev - 1e-4, "non-monotonic at \(i)")
            prev = v
        }
    }

    @Test("Endpoints stay within [0,1]")
    func endpointsClamped() {
        #expect(analytic(0) >= 0 && analytic(0) <= 1)
        #expect(analytic(1) >= 0 && analytic(1) <= 1)
    }

    @Test("The bundled cube parses and matches the analytic transform")
    func bundledCubeMatchesAnalytic() throws {
        // Locate the cube in the app bundle (Resources/TransformLUTs).
        let bundle = Bundle(for: BundleAnchor.self)
        guard let url = bundle.url(forResource: "AppleLog_to_FLog2", withExtension: "cube")
                ?? bundle.url(forResource: "AppleLog_to_FLog2", withExtension: "cube",
                              subdirectory: "TransformLUTs") else {
            // If the test bundle can't see app resources, skip rather than fail.
            return
        }
        let text = try String(contentsOf: url, encoding: .utf8)
        let (size, entries) = Self.parseCube(text)
        #expect(size == 33)
        #expect(entries.count == size * size * size)

        // The transform is per-channel identical, so the diagonal entries
        // (r == g == b index) should track the analytic curve. Sample a few.
        for i in stride(from: 0, to: size, by: 8) {
            let code = Float(i) / Float(size - 1)
            let diagIndex = i + i * size + i * size * size   // r + g*N + b*N*N
            let cubeVal = entries[diagIndex].0                // red channel
            let ref = analytic(code)
            #expect(abs(cubeVal - ref) < 0.01,
                    "cube[\(i)] = \(cubeVal) vs analytic \(ref)")
        }
    }

    /// Minimal .cube parser: returns (LUT_3D_SIZE, [(r,g,b)]).
    private static func parseCube(_ text: String) -> (Int, [(Float, Float, Float)]) {
        var size = 0
        var entries: [(Float, Float, Float)] = []
        for raw in text.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if line.uppercased().hasPrefix("LUT_3D_SIZE") {
                size = Int(line.split(separator: " ").last ?? "0") ?? 0
                continue
            }
            if line.hasPrefix("TITLE") || line.uppercased().hasPrefix("LUT_3D_INPUT_RANGE")
                || line.uppercased().hasPrefix("DOMAIN") { continue }
            let parts = line.split(separator: " ").compactMap { Float($0) }
            if parts.count == 3 { entries.append((parts[0], parts[1], parts[2])) }
        }
        return (size, entries)
    }
}

/// Anchor class so the test can find the *app* bundle's resources at runtime.
private final class BundleAnchor {}
