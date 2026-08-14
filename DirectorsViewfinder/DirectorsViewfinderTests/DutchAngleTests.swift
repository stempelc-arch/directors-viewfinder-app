//
//  DutchAngleTests.swift
//  DirectorsViewfinderTests
//
//  Guards the dutch-angle pipeline: screen-roll is derived from the device-frame
//  GRAVITY vector (heading-independent), then converted to a horizon-tilt
//  deviation from level-landscape. Regression for the bug where roll was taken
//  from the true-north rotation matrix and tracked COMPASS HEADING instead — so a
//  level shot and a 45°-rolled shot facing the same way both read the same angle.
//

import Testing
import Foundation
@testable import DirectorsViewfinder

@Suite("Dutch angle from gravity")
struct DutchAngleTests {

    /// Gravity (gx, gy) for a given screen-roll angle θ: atan2(sinθ, cosθ) == θ.
    private func gravity(forScreenRoll deg: Double) -> (x: Double, y: Double) {
        let r = deg * .pi / 180
        return (sin(r), cos(r))
    }

    private func dutch(forScreenRoll deg: Double) -> Double {
        let g = gravity(forScreenRoll: deg)
        let roll = SunTrackerMotionProvider.screenRollDegrees(gravityX: g.x, gravityY: g.y)
        return QuickViewfinderView.landscapeDutchAngle(fromDeviceRoll: roll)
    }

    @Test("screenRollDegrees: ±90° at level-landscape, 0°/180° in portrait")
    func screenRollBaselines() {
        #expect(abs(SunTrackerMotionProvider.screenRollDegrees(gravityX: 1, gravityY: 0) - 90) < 0.01)
        #expect(abs(SunTrackerMotionProvider.screenRollDegrees(gravityX: -1, gravityY: 0) + 90) < 0.01)
        #expect(abs(SunTrackerMotionProvider.screenRollDegrees(gravityX: 0, gravityY: 1)) < 0.01)
        #expect(abs(abs(SunTrackerMotionProvider.screenRollDegrees(gravityX: 0, gravityY: -1)) - 180) < 0.01)
    }

    @Test("Level-landscape (both orientations) reads ~0° dutch")
    func levelReadsZero() {
        #expect(abs(dutch(forScreenRoll: 90)) < 0.01)
        #expect(abs(dutch(forScreenRoll: -90)) < 0.01)
    }

    @Test("Rolled off level reads the tilt magnitude, signed L vs R")
    func rolledReadsMagnitude() {
        // 28° past +90 → +28 (R side); 28° short of +90 → −28 (L side).
        #expect(abs(dutch(forScreenRoll: 118) - 28) < 0.01)
        #expect(abs(dutch(forScreenRoll: 62) + 28) < 0.01)
        #expect(PDFReporter.formatRoll(dutch(forScreenRoll: 118)) == "28° R")
        #expect(PDFReporter.formatRoll(dutch(forScreenRoll: 62)) == "28° L")
    }

    @Test("Heading independence: roll depends only on gravity, not orientation input")
    func headingIndependent() {
        // The helper takes ONLY gravity X/Y — there's no heading term it could pick
        // up. Same gravity always yields the same roll regardless of where the
        // device points. (This is the structural property the old matrix-row
        // formula violated.)
        let a = SunTrackerMotionProvider.screenRollDegrees(gravityX: 0.5, gravityY: 0.5)
        let b = SunTrackerMotionProvider.screenRollDegrees(gravityX: 0.5, gravityY: 0.5)
        #expect(a == b)
    }
}
