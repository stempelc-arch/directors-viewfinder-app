//
//  ConformCubeAccuracyTests.swift
//  DirectorsViewfinderTests
//
//  Locks every bundled `AppleLog_to_X` conform cube to its analytic transfer
//  (AppleLogTransfer.decode → X OETF). These cubes drive the WHOLE pipeline — the live
//  viewfinder + the baked capture (`ColorPipelineEngine.process`), and the gallery /
//  report (`GradeRenderer`). A miscalibrated cube (the original `AppleLog_to_LogC3`
//  lifted shadows by ~0.18) silently washed out every film print there while the Luts
//  preview — which uses the analytic transfers — looked correct. This guard makes such
//  drift fail loudly.
//
//  The cube is separable (a per-channel curve baked into 3D), so checking the gray
//  diagonal at every grid node fully characterises it.
//

import Testing
import CoreImage
@testable import DirectorsViewfinder

@Suite("Conform cubes match their analytic transfers")
struct ConformCubeAccuracyTests {

    /// Reads the gray-diagonal output values (R channel) of a bundled conform cube.
    private func grayDiagonal(_ name: String) throws -> [Float] {
        let cube = try #require(ColorPipelineEngine.transformLUT(named: name),
                                "\(name).cube must be bundled")
        let n = cube.dimension
        return cube.data.withUnsafeBytes { raw -> [Float] in
            let f = raw.bindMemory(to: Float.self)
            return (0..<n).map { i in f[(i + i * n + i * n * n) * 4] }   // .r of node (i,i,i)
        }
    }

    /// Asserts the cube equals `encode( max(AppleLogTransfer.decode, 0) )`, clamped to
    /// [0,1], at every grid node. Scene-linear is clamped ≥ 0 (no negative light), so
    /// below-black inputs floor at the target log's black point.
    private func assertMatchesAnalytic(_ name: String, _ encode: (Float) -> Float) throws {
        let gray = try grayDiagonal(name)
        let n = gray.count
        for i in 0..<n {
            let v = Float(i) / Float(n - 1)
            let expected = min(max(encode(max(AppleLogTransfer.decode(v), 0)), 0), 1)
            #expect(abs(gray[i] - expected) <= 0.01,
                    "\(name) node \(i) (AppleLog \(v)): cube \(gray[i]) vs analytic \(expected)")
        }
    }

    @Test func logC3()   throws { try assertMatchesAnalytic("AppleLog_to_LogC3")   { LogC3Transfer.encode($0) } }
    @Test func cineon()  throws { try assertMatchesAnalytic("AppleLog_to_Cineon")  { CineonTransfer.encode($0) } }
    @Test func fLog2()   throws { try assertMatchesAnalytic("AppleLog_to_FLog2")   { FLog2Transfer.encode($0) } }
    @Test func sLog3()   throws { try assertMatchesAnalytic("AppleLog_to_SLog3")   { SLog3Transfer.encode($0) } }
    @Test func log3G10() throws { try assertMatchesAnalytic("AppleLog_to_Log3G10") { Log3G10Transfer.encode($0) } }
    @Test func vLog()    throws { try assertMatchesAnalytic("AppleLog_to_VLog")    { VLogTransfer.encode($0) } }

    @Test("Regression: the LogC3 conform no longer lifts shadows")
    func logC3ShadowsNotLifted() throws {
        // The broken cube mapped AppleLog 0.16 → ~0.284; the correct value is ~0.10.
        let gray = try grayDiagonal("AppleLog_to_LogC3")
        let n = gray.count
        let v: Float = 0.16
        #expect(gray[Int((v * Float(n - 1)).rounded())] < 0.15)
    }

    /// Reads a single cube node's RGB.
    private func node(_ name: String, _ ri: Int, _ gi: Int, _ bi: Int) throws -> [Float] {
        let cube = try #require(ColorPipelineEngine.transformLUT(named: name))
        let n = cube.dimension
        return cube.data.withUnsafeBytes { raw -> [Float] in
            let f = raw.bindMemory(to: Float.self)
            let e = (ri + gi * n + bi * n * n) * 4
            return [f[e], f[e + 1], f[e + 2]]
        }
    }

    @Test("LogC3 / Cineon / Rec.709 conforms ROTATE GAMUT (non-separable: Rec.2020 → AWG3 / Rec.709)")
    func conformsRotateGamut() throws {
        // The iPhone captures Rec.2020 primaries but the ARRI/Cineon prints expect AWG3 (and
        // creative looks Rec.709). The conform rotates the gamut so wide Rec.2020 greens don't
        // over-saturate. A gamut rotation is NON-separable: saturated colours move off the
        // per-channel transfer curve (f(r), f(g), f(b)). The gray diagonal stays put (checked
        // above — all D65, so no white-balance shift), but off-axis colours must depart.
        for (name, encode): (String, (Float) -> Float) in
            [("AppleLog_to_LogC3",  { LogC3Transfer.encode($0) }),
             ("AppleLog_to_Cineon", { CineonTransfer.encode($0) }),
             ("AppleLog_to_Rec709", { Rec709Transfer.encode($0) })] {
            let cube = try #require(ColorPipelineEngine.transformLUT(named: name))
            let n = cube.dimension
            let f = (0..<n).map { i in
                min(max(encode(max(AppleLogTransfer.decode(Float(i) / Float(n - 1)), 0)), 0), 1)
            }
            var maxd: Float = 0
            cube.data.withUnsafeBytes { raw in
                let p = raw.bindMemory(to: Float.self)
                for b in 0..<n { for g in 0..<n { for r in 0..<n {
                    let e = (r + g * n + b * n * n) * 4
                    maxd = max(maxd, abs(p[e] - f[r]))
                    maxd = max(maxd, abs(p[e + 1] - f[g]))
                    maxd = max(maxd, abs(p[e + 2] - f[b]))
                } } }
            }
            #expect(maxd > 0.05, "\(name): expected gamut rotation (non-separable), max departure \(maxd)")
        }
    }
}
