//
//  ImagingHelpersTests.swift
//  DirectorsViewfinderTests
//
//  Covers the remaining pure-logic imaging helpers: frame-guide geometry,
//  lens-coverage math, camera colour-profile lookup (incl. log-curve transform
//  names), layer-state enabled list, and metadata field formatting.
//

import Testing
import CoreGraphics
import Foundation
@testable import DirectorsViewfinder

@Suite("FrameGuide – guide geometry")
struct FrameGuideTests {

    private let frame = CGRect(x: 0, y: 0, width: 1000, height: 500) // 2:1

    @Test("1:1 guide is a centred square sized to the shorter side")
    func squareGuide() throws {
        let g = FrameGuide(id: "1:1", name: "", subtitle: "", category: "")
        let r = try #require(g.guideRect(in: frame))
        #expect(r.width == 500 && r.height == 500)   // min(1000,500)
        #expect(abs(r.midX - frame.midX) < 0.001)
        #expect(abs(r.midY - frame.midY) < 0.001)
    }

    @Test("16:9 inset fits to width and is vertically centred (in a taller frame)")
    func sixteenNineGuide() throws {
        // 16:9 fits only when the frame is taller than 16:9. Use a 4:3 frame.
        let frame43 = CGRect(x: 0, y: 0, width: 1000, height: 750)
        let g = FrameGuide(id: "16:9", name: "", subtitle: "", category: "")
        let r = try #require(g.guideRect(in: frame43))
        #expect(r.width == 1000)
        #expect(abs(r.height - 1000 * 9 / 16) < 0.001) // 562.5 ≤ 750 → fits
        #expect(abs(r.midY - frame43.midY) < 0.001)
    }

    @Test("A guide too tall for the frame returns nil")
    func guideTooTallReturnsNil() {
        // 16:9 inset in a 2:1 frame needs height 562.5 > 500 → doesn't fit → nil.
        let g = FrameGuide(id: "16:9", name: "", subtitle: "", category: "")
        #expect(g.guideRect(in: frame) == nil)
    }

    @Test("9:16 vertical guide is taller than it is wide")
    func verticalGuidePortrait() throws {
        let g = FrameGuide(id: "9:16", name: "", subtitle: "", category: "")
        let r = try #require(g.guideRect(in: frame))
        #expect(r.height > r.width)
    }

    @Test("Composition guides (thirds/center/phi) have no rect")
    func compositionGuidesNoRect() {
        for id in ["thirds", "center", "phi"] {
            let g = FrameGuide(id: id, name: "", subtitle: "", category: "")
            #expect(g.guideRect(in: frame) == nil)
        }
    }

    @Test("The built-in guide catalog is non-empty with unique ids")
    func catalogIntegrity() {
        let ids = FrameGuide.all.map(\.id)
        #expect(!ids.isEmpty)
        #expect(Set(ids).count == ids.count)
    }
}

@Suite("CoverageResult – lens coverage math")
struct CoverageTests {

    private func fmt(_ w: Double, _ h: Double) -> RecordingFormat {
        RecordingFormat(id: "t", name: "t", activeWidthMM: w, activeHeightMM: h, squeeze: 1.0)
    }

    @Test("Coverage is 100% when the image circle equals the format diagonal")
    func exactCoverage() {
        // 3-4-5 triangle: 30×40 → diagonal 50.
        let r = CoverageResult.compute(imageCircleMM: 50, format: fmt(30, 40))
        #expect(abs(r.formatDiagonalMM - 50) < 0.001)
        #expect(abs(r.coveragePct - 100) < 0.001)
        #expect(!r.hasVignetting)
    }

    @Test("A smaller image circle than the diagonal vignettes (<100%)")
    func vignettes() {
        let r = CoverageResult.compute(imageCircleMM: 40, format: fmt(30, 40))
        #expect(r.coveragePct < 100)
        #expect(r.hasVignetting)
    }

    @Test("A larger image circle over-covers (>100%, no vignette)")
    func overCovers() {
        let r = CoverageResult.compute(imageCircleMM: 60, format: fmt(30, 40))
        #expect(r.coveragePct > 100)
        #expect(!r.hasVignetting)
    }
}

@Suite("CameraColorLibrary – profile lookup")
struct ColorProfileTests {

    @Test("ALEXA 35 maps to LogC4 + Wide Gamut 4")
    func alexa35Profile() {
        let p = CameraColorLibrary.profile(for: "alexa35")
        #expect(p.logCurve == .logC4)
        #expect(p.colorGamut == "ARRI Wide Gamut 4")
        #expect(p.isLogNative)
    }

    @Test("Other ARRI bodies map to LogC3")
    func arriLogC3() {
        #expect(CameraColorLibrary.profile(for: "alexaminilf").logCurve == .logC3)
    }

    @Test("Sony VENICE maps to S-Log3")
    func sonySLog3() {
        #expect(CameraColorLibrary.profile(for: "venice2").logCurve == .sLog3)
    }

    @Test("Unknown ARRI-like id falls back to LogC3 via name match")
    func fallbackByName() {
        let p = CameraColorLibrary.profile(for: "alexa-future-9000")
        #expect(p.logCurve == .logC3)
    }

    @Test("Unknown RED-like id falls back to Log3G10")
    func fallbackRed() {
        #expect(CameraColorLibrary.profile(for: "komodo-mystery").logCurve == .log3G10)
    }
}

@Suite("CameraLogCurve – transform LUT names")
struct LogCurveTests {

    @Test("Apple Log needs no transform (identity)")
    func appleLogIdentity() {
        #expect(CameraLogCurve.appleLog.appleLogTransformLUTName == nil)
    }

    @Test("LogC4 reuses the LogC3 transform LUT")
    func logC4UsesLogC3() {
        #expect(CameraLogCurve.logC4.appleLogTransformLUTName == "AppleLog_to_LogC3.cube")
    }

    @Test("Every non-Apple-Log curve names a .cube and has a display name")
    func curvesWellFormed() {
        for curve in CameraLogCurve.allCases {
            #expect(!curve.displayName.isEmpty)
            if curve != .appleLog {
                #expect(curve.appleLogTransformLUTName?.hasSuffix(".cube") == true)
            }
        }
    }
}

@Suite("LayerState – enabled layer names")
struct LayerStateTests {

    @Test("No layers visible → empty list")
    func emptyWhenAllOff() {
        var s = LayerState()
        s.scopesVisible = false
        #expect(s.enabledLayerNames.isEmpty)
    }

    @Test("Scope name is the capitalized mode")
    func scopeNameCapitalized() {
        var s = LayerState()
        s.scopesVisible = true
        s.scopeMode = "waveform"
        #expect(s.enabledLayerNames.contains("Waveform"))
    }

    @Test("All layers on lists every name")
    func allLayers() {
        var s = LayerState()
        s.scopesVisible = true; s.frameGuidesVisible = true
        s.sunMoonVisible = true; s.standInVisible = true
        s.movementVisible = true; s.metadataVisible = true
        let names = s.enabledLayerNames
        #expect(names.contains("Guides"))
        #expect(names.contains("Sun/Moon"))
        #expect(names.contains("Stand-In"))
        #expect(names.contains("Movement"))
        #expect(names.contains("Metadata"))
        #expect(names.count == 6)
    }

    @Test("LayerState round-trips through Codable")
    func codableRoundTrip() throws {
        var s = LayerState()
        s.scopesVisible = true; s.scopeOpacity = 0.5; s.metadataFields = ["scene", "lens"]
        let data = try JSONEncoder().encode(s)
        let back = try JSONDecoder().decode(LayerState.self, from: data)
        #expect(back.scopesVisible)
        #expect(back.scopeOpacity == 0.5)
        #expect(back.metadataFields == ["scene", "lens"])
    }
}

@Suite("MetadataOverlay – field formatting")
struct MetadataOverlayTests {

    @Test("Scene field is prefixed and nil when empty")
    func sceneField() {
        var m = MetadataOverlay()
        m.scene = "12"
        #expect(m.formatField("scene") == "Scene: 12")
        m.scene = ""
        #expect(m.formatField("scene") == nil)
    }

    @Test("Lens field appends focal length when present")
    func lensField() {
        var m = MetadataOverlay()
        m.lensName = "Cooke S4"
        m.focalLength = 50
        #expect(m.formatField("lens") == "Cooke S4 • 50mm")
        m.focalLength = 0
        #expect(m.formatField("lens") == "Cooke S4")
    }

    @Test("Heading maps degrees to a 16-point compass label")
    func headingCompass() {
        var m = MetadataOverlay()
        m.heading = 0
        #expect(m.formatField("heading") == "0° N")
        m.heading = 90
        #expect(m.formatField("heading") == "90° E")
        m.heading = 180
        #expect(m.formatField("heading") == "180° S")
        m.heading = 270
        #expect(m.formatField("heading") == "270° W")
    }

    @Test("Heading wraps correctly near 360° (back to N)")
    func headingWrap() {
        var m = MetadataOverlay()
        m.heading = 359
        // 359/22.5 = 15.96 → rounds to 16 → %16 = 0 → N
        #expect(m.formatField("heading") == "359° N")
    }

    @Test("Unknown field names return nil")
    func unknownField() {
        #expect(MetadataOverlay().formatField("nonsense") == nil)
    }
}
