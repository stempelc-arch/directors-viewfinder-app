//
//  HeadingOrientationTests.swift
//  DirectorsViewfinderTests
//
//  Locks the compass heading-reference fix: CLHeading.trueHeading is referenced
//  to the top edge of the device in `manager.headingOrientation`. The default is
//  .portrait, but this viewfinder shoots landscape — with the portrait default
//  the stored Capture.headingDeg was the SHORT edge's bearing, ~90° off, which
//  skewed the shadow-map cone. LocationProvider must mirror the real device
//  orientation 1:1 (NOT inverted like AVFoundation capture rotation), and hold
//  the last valid reference when the phone goes flat mid-shoot.
//

import CoreLocation
import UIKit
import Testing
@testable import DirectorsViewfinder

@Suite("Compass heading orientation mapping")
struct HeadingOrientationTests {

    @Test func mapsEveryInterfaceOrientationOneToOne() {
        // Same physical names on both sides — inverting landscape left/right
        // (as AVFoundation rotation does) would put the heading 180° off.
        #expect(LocationProvider.headingOrientation(for: .portrait) == .portrait)
        #expect(LocationProvider.headingOrientation(for: .portraitUpsideDown) == .portraitUpsideDown)
        #expect(LocationProvider.headingOrientation(for: .landscapeLeft) == .landscapeLeft)
        #expect(LocationProvider.headingOrientation(for: .landscapeRight) == .landscapeRight)
    }

    @Test func flatAndUnknownKeepThePreviousReference() {
        // Nil tells the caller to hold the last valid orientation — a phone laid
        // flat between shots must not silently reset the compass to portrait.
        #expect(LocationProvider.headingOrientation(for: .faceUp) == nil)
        #expect(LocationProvider.headingOrientation(for: .faceDown) == nil)
        #expect(LocationProvider.headingOrientation(for: .unknown) == nil)
    }
}
