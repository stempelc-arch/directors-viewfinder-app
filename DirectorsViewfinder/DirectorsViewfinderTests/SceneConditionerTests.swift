//
//  SceneConditionerTests.swift
//  DirectorsViewfinderTests
//
//  The exposure anchor: estimate a scene-linear gain that returns the scene's metered
//  mid-gray (log-average luminance) to 0.18 — the level film/look LUTs are authored for.
//  Under/over-exposed scenes converge; an already-correct scene is left alone; the gain is
//  clamped to ±2 stops so a single extreme region can't blow the frame.
//

import Testing
import simd
@testable import DirectorsViewfinder

@Suite("SceneConditioner – exposure anchor")
struct SceneConditionerTests {

    private func gray(_ v: Float) -> SIMD3<Float> { SIMD3(v, v, v) }
    private func logAvgLuma(_ s: [SIMD3<Float>]) -> Float {
        let eps: Float = 1e-4
        let sum = s.reduce(Float(0)) { $0 + log(max(0.2126 * $1.x + 0.7152 * $1.y + 0.0722 * $1.z, 0) + eps) }
        return exp(sum / Float(s.count))
    }

    @Test("A scene already at 18% gray yields ~unity gain")
    func neutralExposureIsIdentity() {
        let g = SceneConditioner.estimateExposureGain(linearSamples: (0..<100).map { _ in gray(0.18) })
        #expect(abs(g - 1) < 0.01)
    }

    @Test("A 1-stop-under scene is lifted by ~2x (back to 0.18)")
    func underExposedIsLifted() {
        let g = SceneConditioner.estimateExposureGain(linearSamples: (0..<100).map { _ in gray(0.09) })
        #expect(abs(g - 2) < 0.05)
        #expect(abs(0.09 * g - 0.18) < 0.005)   // anchors mid-gray to 0.18
    }

    @Test("A 1-stop-over scene is pulled down by ~0.5x")
    func overExposedIsPulled() {
        let g = SceneConditioner.estimateExposureGain(linearSamples: (0..<100).map { _ in gray(0.36) })
        #expect(abs(g - 0.5) < 0.02)
    }

    @Test("The gain is clamped to ±2 stops (extreme scenes don't blow out)")
    func gainIsClamped() {
        let veryDark = SceneConditioner.estimateExposureGain(linearSamples: (0..<50).map { _ in gray(0.005) })
        #expect(veryDark <= 4.0 + 1e-3)                       // +2 stops max
        let veryBright = SceneConditioner.estimateExposureGain(linearSamples: (0..<50).map { _ in gray(0.95) })
        #expect(veryBright >= 0.25 - 1e-3)                    // -2 stops max
    }

    @Test("Applying the gain moves the metered key toward 0.18 for a mixed scene")
    func mixedSceneConverges() {
        // A realistic spread of reflectances, under-exposed overall.
        var samples = (0..<40).map { _ in gray(0.02) }        // shadows
        samples += (0..<40).map { _ in gray(0.07) }           // mids (under)
        samples += (0..<20).map { _ in gray(0.20) }           // highlights
        let g = SceneConditioner.estimateExposureGain(linearSamples: samples)
        let before = abs(logAvgLuma(samples) - 0.18)
        let after  = abs(logAvgLuma(samples.map { $0 * g }) - 0.18)
        #expect(after < before)
        #expect(after < 0.01)
    }

    @Test("An all-black frame is left at unity (nothing to anchor)")
    func blackFrameIsIdentity() {
        let g = SceneConditioner.estimateExposureGain(linearSamples: (0..<50).map { _ in gray(0) })
        #expect(g == 1)
    }

    @Test("Log-domain smoothing approaches the target without overshoot")
    func smoothingConverges() {
        var cur: Float = 1
        for _ in 0..<60 { cur = SceneConditioner.smoothedGain(cur, toward: 2) }
        #expect(abs(cur - 2) < 0.05)
        #expect(cur < 2.0 + 1e-3)                              // monotone, no overshoot
    }

    @Test("SceneConditioning combines WB × exposure into one diagonal gain")
    func conditioningCombinesGains() {
        let c = SceneConditioning(exposureGain: 2, wb: WBGains(r: 1.1, g: 1.0, b: 0.9))
        #expect(!c.isIdentity)
        #expect(abs(c.linearGains.x - 2.2) < 1e-5)
        #expect(abs(c.linearGains.y - 2.0) < 1e-5)
        #expect(abs(c.linearGains.z - 1.8) < 1e-5)
        #expect(SceneConditioning.identity.isIdentity)
    }
}
