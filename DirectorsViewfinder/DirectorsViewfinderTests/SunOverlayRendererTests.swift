//
//  SunOverlayRendererTests.swift
//  DirectorsViewfinderTests
//
//  Locks the display-time re-render of the on-photo sun/moon overlay: the
//  Snapshot gate (finder was on + has heading) and the in-frame projection.
//

import Testing
import CoreGraphics
@testable import DirectorsViewfinder

@Suite("SunOverlayRenderer – stored-capture re-render")
struct SunOverlayRendererTests {

    /// A capture with a framed sun directly ahead.
    private func sunCapture(heading: Double, sunAz: Double, sunAlt: Double) -> Capture {
        let cap = Capture(originalFilename: "a.heic")
        cap.sunOverlayFilename = "sun.png"        // finder was on at capture
        cap.capturedSunHeadingDeg = heading
        cap.cameraPitch = 0
        cap.capturedHFOVDeg = 30
        cap.skyBody = "sun"
        cap.applySunData(SunData(azimuth: sunAz, altitude: sunAlt,
                                 phase: SolarPhase.day.rawValue, shadowAzimuth: (sunAz + 180).truncatingRemainder(dividingBy: 360)))
        return cap
    }

    @Test("Snapshot is nil when the finder wasn't used (no baked overlay)")
    func snapshotRequiresOverlay() {
        let cap = sunCapture(heading: 180, sunAz: 180, sunAlt: 30)
        cap.sunOverlayFilename = nil
        #expect(SunOverlayRenderer.Snapshot(cap) == nil)
    }

    @Test("Snapshot is nil with no stored heading to project against")
    func snapshotRequiresHeading() {
        let cap = sunCapture(heading: 180, sunAz: 180, sunAlt: 30)
        cap.capturedSunHeadingDeg = nil
        cap.headingDeg = nil
        #expect(SunOverlayRenderer.Snapshot(cap) == nil)
    }

    @Test("Renders an overlay when the body is framed (heading ≈ body azimuth)")
    func rendersWhenInFrame() {
        let cap = sunCapture(heading: 180, sunAz: 180, sunAlt: 20)
        let snap = SunOverlayRenderer.Snapshot(cap)
        #expect(snap != nil)
        let img = snap.flatMap { SunOverlayRenderer.render(snapshot: $0, size: CGSize(width: 400, height: 300)) }
        #expect(img != nil)
    }

    @Test("Returns nil when the body is behind the camera (off-frame)")
    func nilWhenOffFrame() {
        // Sun due south, camera facing due north → well outside the 30° FOV.
        let cap = sunCapture(heading: 0, sunAz: 180, sunAlt: 20)
        let snap = SunOverlayRenderer.Snapshot(cap)
        #expect(snap != nil)   // snapshot still builds; projection decides framing
        let img = snap.flatMap { SunOverlayRenderer.render(snapshot: $0, size: CGSize(width: 400, height: 300)) }
        #expect(img == nil)
    }

    @Test("Moon body renders from moonData when framed")
    func moonRendersWhenInFrame() {
        let cap = Capture(originalFilename: "m.heic")
        cap.sunOverlayFilename = "m.png"
        cap.capturedSunHeadingDeg = 90
        cap.cameraPitch = 0
        cap.skyBody = "moon"
        cap.latitude = 40; cap.longitude = 0     // gives a computed moonData
        let snap = SunOverlayRenderer.Snapshot(cap)
        #expect(snap != nil)
        #expect(snap?.body == "moon")
        // Aim the camera directly AT the moon (azimuth + altitude) so it projects to
        // frame centre — otherwise a high-altitude moon falls outside a pitch-0 frame
        // and the render is legitimately nil (this test was date-dependent before).
        if let moon = cap.moonData, moon.isAboveHorizon {
            cap.capturedSunHeadingDeg = moon.azimuth
            cap.cameraPitch = moon.altitude
            let snap2 = SunOverlayRenderer.Snapshot(cap)
            let img = snap2.flatMap { SunOverlayRenderer.render(snapshot: $0, size: CGSize(width: 400, height: 300)) }
            #expect(img != nil)
        }
    }
}
