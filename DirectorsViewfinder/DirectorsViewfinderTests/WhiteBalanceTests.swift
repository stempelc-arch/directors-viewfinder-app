//
//  WhiteBalanceTests.swift
//  DirectorsViewfinderTests
//
//  The white-patch estimator: key off the bright near-neutral samples (sky/white), return
//  gains that neutralize a cast, leave a neutral scene alone, and NOT try to neutralize a
//  saturated color-dominant frame (the gray-world failure mode).
//

import Testing
import simd
@testable import DirectorsViewfinder

@Suite("WhiteBalanceNeutralizer – white-patch estimation")
struct WhiteBalanceTests {

    private func gray(_ v: Float) -> SIMD3<Float> { SIMD3(v, v, v) }

    @Test("A neutral scene yields ~identity gains")
    func neutralIsIdentity() {
        let samples = (0..<100).map { gray(Float($0) / 100) }
        let g = WhiteBalanceNeutralizer.estimate(linearSamples: samples)
        #expect(abs(g.r - g.g) < 0.05 && abs(g.g - g.b) < 0.05)
    }

    @Test("A warm cast (bright neutrals lean red) is corrected by lowering R / raising B")
    func warmCastCorrected() {
        var samples = (0..<60).map { _ in SIMD3<Float>(0.05, 0.06, 0.04) }     // dark foliage
        samples += (0..<40).map { _ in SIMD3<Float>(0.85, 0.78, 0.66) }        // bright warm "white"
        let g = WhiteBalanceNeutralizer.estimate(linearSamples: samples)
        #expect(g.r < 1.0)
        #expect(g.b > 1.0)
        #expect(g.r < g.b)
    }

    @Test("Applying the gains neutralizes the bright patch")
    func gainsNeutralize() {
        let white = SIMD3<Float>(0.85, 0.78, 0.66)
        var samples = (0..<60).map { _ in SIMD3<Float>(0.05, 0.05, 0.05) }
        samples += (0..<40).map { _ in white }
        let g = WhiteBalanceNeutralizer.estimate(linearSamples: samples)
        let c = SIMD3(white.x * g.r, white.y * g.g, white.z * g.b)
        let mx = max(c.x, max(c.y, c.z)), mn = min(c.x, min(c.y, c.z))
        #expect((mx - mn) / mx < 0.06)
    }

    @Test("A saturated grass-dominant frame is NOT neutralized (gray-world failure avoided)")
    func grassNotDeGreened() {
        let samples = (0..<100).map { _ in SIMD3<Float>(0.20, 0.55, 0.12) }
        let g = WhiteBalanceNeutralizer.estimate(linearSamples: samples)
        #expect(g == .identity)
    }

    @Test("Identity gains report isIdentity")
    func identityFlag() {
        #expect(WBGains.identity.isIdentity)
        #expect(!WBGains(r: 1.2, g: 1, b: 0.9).isIdentity)
    }
}
