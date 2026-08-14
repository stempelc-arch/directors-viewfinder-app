//
//  ReviewSaveSpecTests.swift
//  DirectorsViewfinderTests
//
//  Regression guard: the project save path (ReviewView) must stamp the same
//  camera/format/aspect + attitude + render-layer fields the direct-save path
//  does. These were omitted, so project captures showed blank Camera / Format /
//  Aspect ratio / Tilt / Dutch rows in the PDF report.
//

import Testing
import UIKit
@testable import DirectorsViewfinder

@MainActor
@Suite("Review save stamps report spec fields")
struct ReviewSaveSpecTests {

    private func payload() -> ReviewPayload {
        ReviewPayload(
            image: UIImage(),
            originalFilename: "still.dng",
            lens: nil,
            focalLengthMM: 14,
            config: .default,
            latitude: nil, longitude: nil, headingDeg: 142,
            ovCameraName: "ARRI ALEXA Mini LF",
            ovFormatName: "Open Gate 4.5K",
            ovAspectLabel: "2.39:1",
            cameraPitch: 8,
            cameraRoll: -5,
            anamorphicSqueeze: 2.0,
            fovRatio: 1.3,
            captureAspectRatioID: "2.39",
            metadataOverlayEnabled: true,
            standInFilename: "standin.png",
            standInHeightCM: 180
        )
    }

    @Test("Spec snapshot copies every report field onto the capture")
    func stampsAllFields() {
        let cap = Capture(originalFilename: "still.dng")
        payload().stampSpec(onto: cap)

        #expect(cap.ovCameraName == "ARRI ALEXA Mini LF")
        #expect(cap.ovFormatName == "Open Gate 4.5K")
        #expect(cap.ovAspectLabel == "2.39:1")
        #expect(cap.cameraPitch == 8)
        #expect(cap.cameraRoll == -5)
        #expect(cap.anamorphicSqueeze == 2.0)
        #expect(cap.fovRatio == 1.3)
        #expect(cap.captureAspectRatioID == "2.39")
        #expect(cap.metadataOverlayEnabled == true)
        #expect(cap.standInFilename == "standin.png")
        #expect(cap.standInHeightCM == 180)
    }

    @Test("Stamped fields render in the report spec rows (no '—')")
    func reportShowsStampedValues() {
        let cap = Capture(originalFilename: "still.dng")
        payload().stampSpec(onto: cap)

        // The report reads these directly; a blank field shows "—".
        #expect(!cap.ovCameraName.isEmpty)
        #expect(!cap.ovFormatName.isEmpty)
        #expect(!cap.ovAspectLabel.isEmpty)
        #expect(PDFReporter.formatTilt(cap.cameraPitch) == "+8° up")
        #expect(PDFReporter.formatRoll(cap.cameraRoll) == "5° L")
    }
}
