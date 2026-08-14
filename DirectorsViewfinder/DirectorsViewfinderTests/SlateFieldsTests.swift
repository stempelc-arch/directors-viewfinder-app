//
//  SlateFieldsTests.swift
//  DirectorsViewfinderTests
//
//  Verifies PDFReporter.slateFields — the pure label/value builder for the
//  production slate graphic. Covers field order, no-abbreviation labels, the
//  per-shot-override → project-fallback precedence, and em-dash placeholders.
//

import Testing
import Foundation
@testable import DirectorsViewfinder

@Suite("PDFReporter – slate fields")
struct SlateFieldsTests {

    /// Flattens the slate rows into a label→value dictionary for easy lookups.
    private func slateMap(_ capture: Capture, _ project: Project) -> [String: String] {
        var map: [String: String] = [:]
        for row in PDFReporter.slateFields(capture: capture, project: project) {
            map[row.label] = row.value
        }
        return map
    }

    @Test("Labels are the full, unabbreviated slate rows in clapper order")
    func labelsAndOrder() {
        let project = Project(name: "Untitled")
        let cap = Capture(originalFilename: "a.jpg")
        let labels = PDFReporter.slateFields(capture: cap, project: project).map { $0.label }
        // Production / Director / Director of Photography intentionally omitted —
        // they already appear in the shot header and report cover.
        #expect(labels == [
            "Scene / Shot", "Interior / Exterior", "Day / Night", "Location", "Camera Movement"
        ])
    }

    @Test("Scene and shot join with a space, no slash")
    func sceneShotHasNoSlash() {
        let project = Project(name: "P")
        let cap = Capture(originalFilename: "a.jpg")
        cap.scene = "3"
        cap.shot = "D"
        #expect(slateMap(cap, project)["Scene / Shot"] == "3 D")
    }

    @Test("Per-shot int/ext + day/night flow through to the slate")
    func perShotIntExtDayNight() {
        let project = Project(name: "Fallback Name",
                              productionTitle: "Project Title",
                              director: "Project Director",
                              dp: "Project DP")
        let cap = Capture(originalFilename: "a.jpg",
                          intExt: "INT", dayNight: "DAY",
                          slateProduction: "Shot Production",
                          slateDirector: "Shot Director",
                          slateDp: "Shot DP")
        let map = slateMap(cap, project)
        #expect(map["Interior / Exterior"] == "INT")
        #expect(map["Day / Night"] == "DAY")
    }

    @Test("Empty fields render as an em dash, not blank")
    func emptyFieldsBecomeDash() {
        let project = Project(name: "P")
        let cap = Capture(originalFilename: "a.jpg")   // no int/ext, day/night, location
        let map = slateMap(cap, project)
        #expect(map["Interior / Exterior"] == "—")
        #expect(map["Day / Night"] == "—")
        #expect(map["Camera Movement"] == "—")
        #expect(map["Location"] == "—")
    }

    @Test("A set camera movement is described verbally on the slate")
    func movementRowShowsLabel() {
        let project = Project(name: "P")
        let cap = Capture(originalFilename: "a.jpg")
        cap.cameraMovement = CameraMovement.dollyZoomIn.rawValue
        #expect(slateMap(cap, project)["Camera Movement"] == "Dolly Zoom In")
    }

    @Test("Location prefers a named project location over GPS coordinates")
    func locationUsesNamedLocation() {
        let project = Project(name: "P")
        let cap = Capture(originalFilename: "a.jpg", latitude: 38.9, longitude: -94.3)
        cap.locationName = "Office"
        #expect(slateMap(cap, project)["Location"] == "Office")
    }
}
