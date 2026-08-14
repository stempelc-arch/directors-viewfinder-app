//
//  NavigationAndProxyTests.swift
//  DirectorsViewfinderTests
//
//  Covers logic added in the navigation + gallery-perf + proxy work:
//   • AppTab single-source-of-truth navigation (menu mirrors tabs, excludes
//     the viewfinder, stable raw indices).
//   • Capture.proxyFilename round-trip.
//   • CaptureRenderer.thumbRequest carrying the proxy + RAW flags.
//

import Testing
import Foundation
import CoreLocation
import UIKit
@testable import DirectorsViewfinder

@Suite("AppTab – navigation source of truth")
struct AppTabTests {

    @Test("Raw indices are stable (onNavigate relies on them)")
    func stableIndices() {
        #expect(AppTab.projects.rawValue == 0)
        #expect(AppTab.viewfinder.rawValue == 1)
        #expect(AppTab.lenses.rawValue == 2)
        #expect(AppTab.luts.rawValue == 3)
        #expect(AppTab.gallery.rawValue == 4)
    }

    @Test("All five tabs present in order")
    func allCases() {
        #expect(AppTab.allCases.count == 5)
        #expect(AppTab.allCases.map(\.rawValue) == [0, 1, 2, 3, 4])
    }

    @Test("Menu destinations exclude the viewfinder (redundant) but keep the rest")
    func menuExcludesViewfinder() {
        let menu = AppTab.menuDestinations
        #expect(!menu.contains(.viewfinder))
        #expect(menu.count == AppTab.allCases.count - 1)
        #expect(menu.contains(.gallery))
        #expect(menu.contains(.luts))
    }

    @Test("Every tab has a non-empty label and icon")
    func labelsAndIcons() {
        for tab in AppTab.allCases {
            #expect(!tab.tabLabel.isEmpty)
            #expect(!tab.menuLabel.isEmpty)
            #expect(!tab.icon.isEmpty)
        }
    }
}

@Suite("Capture – proxy filename")
struct CaptureProxyTests {

    @Test("proxyFilename defaults nil and round-trips")
    func roundTrip() {
        let a = Capture(originalFilename: "shot.dng")
        #expect(a.proxyFilename == nil)
        let b = Capture(originalFilename: "shot.dng", proxyFilename: "proxy_x.jpg")
        #expect(b.proxyFilename == "proxy_x.jpg")
    }
}

@MainActor
@Suite("CaptureRenderer – thumb request")
struct ThumbRequestTests {

    @Test("thumbRequest carries proxy name, RAW flag, grade + camera")
    func carriesFields() {
        let cap = Capture(originalFilename: "shot.dng",
                          gradeLUTID: "DCI-P3 Kodak 2383 D55 Look.cube",
                          gradeCameraID: "venice2",
                          proxyFilename: "proxy_y.jpg")
        let req = CaptureRenderer.thumbRequest(for: cap)
        #expect(req.sourceName == "shot.dng")
        #expect(req.proxyName == "proxy_y.jpg")
        #expect(req.isRAW)                                  // .dng
        #expect(req.gradeLUTID == "DCI-P3 Kodak 2383 D55 Look.cube")
        #expect(req.gradeCameraID == "venice2")
    }

    @Test("A JPEG source is not flagged RAW")
    func jpegNotRaw() {
        let cap = Capture(originalFilename: "shot.jpg")
        #expect(!CaptureRenderer.thumbRequest(for: cap).isRAW)
    }
}

@MainActor
@Suite("Roll → landscape dutch angle")
struct LandscapeDutchTests {

    @Test("Level landscape (~±90° raw roll) reads as 0° dutch")
    func levelLandscape() {
        #expect(abs(QuickViewfinderView.landscapeDutchAngle(fromDeviceRoll: 90)) < 0.01)
        #expect(abs(QuickViewfinderView.landscapeDutchAngle(fromDeviceRoll: -90)) < 0.01)
    }

    @Test("A few degrees off level reads as a small dutch deviation")
    func smallDutch() {
        // Held landscape but tilted: raw roll 96 → ~6° dutch (not 96°).
        let d = QuickViewfinderView.landscapeDutchAngle(fromDeviceRoll: 96)
        #expect(abs(abs(d) - 6) < 0.01)
        #expect(abs(d) < 20)   // crucially NOT ~90°
    }

    @Test("Deviation magnitude is measured from the NEAREST landscape, never ~90°")
    func magnitudeFromNearest() {
        // 84 is 6° from +90 → magnitude 6.
        #expect(abs(abs(QuickViewfinderView.landscapeDutchAngle(fromDeviceRoll: 84)) - 6) < 0.01)
        // −96 is 6° from −90 → magnitude 6.
        #expect(abs(abs(QuickViewfinderView.landscapeDutchAngle(fromDeviceRoll: -96)) - 6) < 0.01)
    }
}

@Suite("LocationProvider - heading orientation")
struct LocationHeadingOrientationTests {

    @Test("Portrait and upside-down pass through")
    func portraitMappings() {
        #expect(LocationProvider.headingOrientation(for: .portrait) == .portrait)
        #expect(LocationProvider.headingOrientation(for: .portraitUpsideDown) == .portraitUpsideDown)
    }

    @Test("Landscape device orientation maps to CoreLocation heading reference")
    func landscapeMappings() {
        #expect(LocationProvider.headingOrientation(for: .landscapeLeft) == .landscapeLeft)
        #expect(LocationProvider.headingOrientation(for: .landscapeRight) == .landscapeRight)
    }

    @Test("Flat or unknown orientations keep the previous valid heading reference")
    func invalidOrientationsReturnNil() {
        #expect(LocationProvider.headingOrientation(for: .faceUp) == nil)
        #expect(LocationProvider.headingOrientation(for: .faceDown) == nil)
        #expect(LocationProvider.headingOrientation(for: .unknown) == nil)
    }
}
