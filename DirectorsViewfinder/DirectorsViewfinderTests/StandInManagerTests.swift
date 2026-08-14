//
//  StandInManagerTests.swift
//  DirectorsViewfinderTests
//
//  Covers the deterministic state behind Stand In without requiring a live
//  AR session, camera feed, or LiDAR hardware.
//

import Testing
import UIKit
import simd
@testable import DirectorsViewfinder

@MainActor
@Suite("StandInManager – height and image sizing")
struct StandInManagerSizingTests {

    @Test("new stand-ins default to the shared silhouette height")
    func defaultHeight() {
        let manager = StandInManager()

        #expect(manager.heightCM == StandInManager.defaultHeightCM)
        #expect(StandInManager.defaultHeightInches == 72)
        #expect(abs(manager.heightCM - 182.88) < 0.001)
        #expect(manager.heightFeet == 6)
        #expect(manager.heightInches == 0)
        #expect(abs(manager.heightMetres - Float(StandInManager.defaultHeightCM / 100)) < 0.001)
    }

    @Test("setHeight converts feet/inches to centimetres and metres")
    func heightConversion() {
        let manager = StandInManager()
        manager.setHeight(feet: 6, inches: 2)

        #expect(abs(manager.heightCM - 187.96) < 0.001)
        #expect(manager.heightFeet == 6)
        #expect(manager.heightInches == 2)
        #expect(abs(manager.heightMetres - 1.8796) < 0.001)
    }

    @Test("widthMetres follows the custom image aspect ratio")
    func customImageAspectControlsWidth() {
        let manager = StandInManager()
        manager.heightCM = 200
        manager.customImage = standInTestImage(CGSize(width: 100, height: 200))

        #expect(abs(manager.widthMetres - 1.0) < 0.001)
        #expect(abs(manager.silhouetteAspect - 0.5) < 0.001)
    }

    @Test("zero-height images fall back to half the stand-in height")
    func zeroHeightFallback() {
        let manager = StandInManager()
        manager.heightCM = 180
        manager.customImage = UIImage()

        #expect(abs(manager.widthMetres - 0.9) < 0.001)
    }

    @Test("SceneKit sizing treats visible alpha as the physical stand-in height")
    func alphaPaddedImageVisibleHeightIsPhysicalHeight() {
        let image = paddedStandInTestImage(CGSize(width: 100, height: 100),
                                           visible: CGRect(x: 25, y: 25, width: 50, height: 50))
        let model = PlacedStandIn(id: UUID(),
                                  position: SIMD3<Float>(0, 0, 0),
                                  yaw: 0,
                                  heightCM: 200)

        let size = StandInNodes.figureSize(for: model, image: image)

        #expect(abs(size.planeHeightM - 4.0) < 0.001)
        #expect(abs(size.bottomPaddingM - 1.0) < 0.001)
        #expect(abs(size.visibleWidthM - 2.0) < 0.001)
    }

    @Test("capture placement intersects the tap ray with the floor plane")
    func capturePlacementUsesFloorPlane() {
        let floor = StandInCaptureCoordinator.positionOnFloor(
            rayOrigin: SIMD3<Float>(0, 1.45, 0),
            rayDirection: SIMD3<Float>(0, -1, -2),
            floorY: 0
        )

        #expect(abs(floor.y) < 0.001)
        #expect(abs(floor.z + 2.9) < 0.001)

        let fallback = StandInCaptureCoordinator.positionOnFloor(
            rayOrigin: SIMD3<Float>(0, 1.45, 0),
            rayDirection: SIMD3<Float>(0, 0, -1),
            floorY: 0
        )

        #expect(abs(fallback.y) < 0.001)
        #expect(abs(fallback.z + 3.0) < 0.001)
    }

    @Test("capture placement accepts LiDAR only for plausible floor hits")
    func capturePlacementUsesPlausibleLidarFloorHits() throws {
        let floorHit = StandInCaptureCoordinator.measuredFloorPoint(
            rayOrigin: SIMD3<Float>(0, 1.0, 0),
            rayDirection: SIMD3<Float>(0, -1, -2),
            distance: sqrt(5),
            existingFloorY: nil
        )

        let floorPoint = try #require(floorHit)
        #expect(abs(floorPoint.y) < 0.001)
        #expect(abs(floorPoint.z + 2.0) < 0.001)

        let wallHit = StandInCaptureCoordinator.measuredFloorPoint(
            rayOrigin: SIMD3<Float>(0, 1.0, 0),
            rayDirection: SIMD3<Float>(0, 0, -1),
            distance: 2.0,
            existingFloorY: nil
        )
        #expect(wallHit == nil)

        let tableHit = StandInCaptureCoordinator.measuredFloorPoint(
            rayOrigin: SIMD3<Float>(0, 1.0, 0),
            rayDirection: SIMD3<Float>(0, -0.2, -1),
            distance: 1.0,
            existingFloorY: nil
        )
        #expect(tableHit == nil)
    }

    @Test("AR placement rejects raised horizontal planes as floors")
    func arPlacementRejectsRaisedPlaneHits() throws {
        #expect(StandInCoordinator.isPlausibleFloorY(0.0,
                                                     cameraY: 1.35,
                                                     existingFloorY: nil))
        #expect(!StandInCoordinator.isPlausibleFloorY(0.95,
                                                      cameraY: 1.35,
                                                      existingFloorY: nil))
        #expect(StandInCoordinator.isPlausibleFloorY(0.08,
                                                     cameraY: 1.35,
                                                     existingFloorY: 0.0))
        #expect(!StandInCoordinator.isPlausibleFloorY(0.72,
                                                      cameraY: 1.35,
                                                      existingFloorY: 0.0))
    }

    @Test("AR placement chooses the lower plausible floor hit over a tabletop")
    func arPlacementChoosesLowerFloorHit() throws {
        var table = matrix_identity_float4x4
        table.columns.3 = SIMD4<Float>(0, 0.78, -1.2, 1)
        var floor = matrix_identity_float4x4
        floor.columns.3 = SIMD4<Float>(0, 0.0, -2.4, 1)

        let chosen = try #require(StandInCoordinator.choosePlausibleFloorHit(
            [table, floor],
            cameraY: 1.35,
            existingFloorY: nil
        ))

        #expect(abs(chosen.columns.3.y) < 0.001)
    }

    @Test("LiDAR depth lookup matches aspect-fill preview cropping")
    func lidarDepthPixelUsesAspectFillCrop() throws {
        let pixel = try #require(LiDARFocusMeasurer.depthPixel(
            for: CGPoint(x: 1195, y: 900),
            viewSize: CGSize(width: 2390, height: 1000),
            depthSize: CGSize(width: 1920, height: 1440)
        ))

        #expect(abs(pixel.x - 960) <= 1)
        #expect(abs(pixel.y - 1041) <= 1)

        let oldNaiveY = Int((900.0 / 1000.0) * 1440.0)
        #expect(oldNaiveY == 1296)
    }
}

@Suite("StandInManager – figure selection")
struct StandInManagerFigureTests {

    @Test("addFigure selects the new figure and exits placing mode")
    func addFigureSelectsNewEntry() {
        let manager = StandInManager()
        manager.isPlacing = true

        manager.addFigure(at: SIMD3<Float>(1, 0, 2), yaw: 0.5)

        #expect(manager.figureCount == 1)
        #expect(manager.selectedIndex == 0)
        #expect(!manager.isPlacing)
        #expect(manager.hasSelection)
        #expect(manager.placedFigures.first?.position == SIMD3<Float>(1, 0, 2))
        #expect(manager.placedFigures.first?.yaw == 0.5)
        #expect(manager.placedFigures.first?.heightCM == StandInManager.defaultHeightCM)
    }

    @Test("addFigure captures the current placement height per figure")
    func addFigureCapturesHeight() {
        let manager = StandInManager()

        manager.setHeightCM(180)
        manager.addFigure(at: SIMD3<Float>(0, 0, 0), yaw: 0)
        manager.selectedIndex = nil
        manager.setHeightCM(200)
        manager.addFigure(at: SIMD3<Float>(1, 0, 0), yaw: 0)

        #expect(manager.placedFigures.count == 2)
        #expect(manager.placedFigures[0].heightCM == 180)
        #expect(manager.placedFigures[1].heightCM == 200)
    }

    @Test("height control edits selected figure without changing next placement height")
    func selectedHeightIsIndependentFromNextPlacement() {
        let manager = StandInManager()
        manager.setHeightCM(170)
        manager.addFigure(at: SIMD3<Float>(0, 0, 0), yaw: 0)

        manager.setHeightCM(185)

        #expect(manager.placedFigures.first?.heightCM == 185)
        #expect(manager.activeHeightCM == 185)

        manager.selectedIndex = nil
        #expect(manager.activeHeightCM == 170)
    }

    @Test("updateFigure changes the matching figure and ignores unknown ids")
    func updateFigureByID() throws {
        let manager = StandInManager()
        manager.addFigure(at: SIMD3<Float>(0, 0, 0), yaw: 0)
        let id = try #require(manager.placedFigures.first?.id)

        manager.updateFigure(id: UUID(), position: SIMD3<Float>(9, 9, 9), yaw: 9)
        #expect(manager.placedFigures.first?.position == SIMD3<Float>(0, 0, 0))

        manager.updateFigure(id: id, position: SIMD3<Float>(2, 0, -1), yaw: 1.25)
        #expect(manager.placedFigures.first?.position == SIMD3<Float>(2, 0, -1))
        #expect(manager.placedFigures.first?.yaw == 1.25)
    }

    @Test("removeFigure keeps selection valid after deleting selected entries")
    func removeFigureMaintainsSelection() {
        let manager = StandInManager()
        manager.addFigure(at: SIMD3<Float>(0, 0, 0), yaw: 0)
        manager.addFigure(at: SIMD3<Float>(1, 0, 0), yaw: 0)
        manager.addFigure(at: SIMD3<Float>(2, 0, 0), yaw: 0)

        manager.removeFigure(at: 1)
        #expect(manager.figureCount == 2)
        #expect(manager.selectedIndex == 1)

        manager.removeFigure(at: 1)
        #expect(manager.figureCount == 1)
        #expect(manager.selectedIndex == 0)

        manager.removeFigure(at: 0)
        #expect(manager.figureCount == 0)
        #expect(manager.selectedIndex == nil)
    }

    @Test("invalid remove indices are ignored")
    func invalidRemoveIgnored() {
        let manager = StandInManager()
        manager.addFigure(at: SIMD3<Float>(0, 0, 0), yaw: 0)

        manager.removeFigure(at: 3)
        #expect(manager.figureCount == 1)
        #expect(manager.selectedIndex == 0)
    }

    @Test("deactivate clears figures and resets transient AR/capture state")
    func deactivateResetsState() {
        let manager = StandInManager()
        manager.isActive = true
        manager.isPlacing = true
        manager.feedMode = .capture
        manager.needsTrackingReset = false
        manager.floorY = 1.2
        manager.frozenCameraTransform = matrix_identity_float4x4
        manager.addFigure(at: SIMD3<Float>(0, 0, 0), yaw: 0)

        manager.deactivate()

        #expect(!manager.isActive)
        #expect(!manager.isPlacing)
        #expect(manager.placedFigures.isEmpty)
        #expect(manager.figureCount == 0)
        #expect(manager.selectedIndex == nil)
        #expect(manager.floorY == nil)
        #expect(manager.frozenCameraTransform == nil)
        #expect(manager.needsTrackingReset)
        #expect(manager.feedMode == .arkit)
    }
}

@Suite("StandInManager – AR FOV math")
struct StandInManagerFOVTests {

    @Test("unknown AR camera FOV defaults to unclamped 1x")
    func unknownARFOVDefaults() {
        let manager = StandInManager()
        manager.cinemaHFOVDeg = 75

        #expect(manager.arDisplayScale == 1)
        #expect(!manager.arFOVClamped)
        #expect(manager.arTooWideRatio == 1)
    }

    @Test("longer virtual lens zooms AR display above 1x")
    func longerLensZoomsIn() {
        let manager = StandInManager()
        manager.arCameraHFOVDeg = 60
        manager.cinemaHFOVDeg = 30

        #expect(manager.arDisplayScale > 1)
        #expect(!manager.arFOVClamped)
        #expect(manager.arTooWideRatio == 1)
    }

    @Test("wider virtual lens clamps and reports the visible ratio")
    func widerLensClamps() {
        let manager = StandInManager()
        manager.arCameraHFOVDeg = 50
        manager.cinemaHFOVDeg = 80

        #expect(manager.arDisplayScale < 1)
        #expect(manager.arFOVClamped)
        #expect(manager.arTooWideRatio < 1)
        #expect(manager.arTooWideRatio == Double(manager.arDisplayScale))
    }
}

@MainActor
@Suite("StandInImage – display helpers")
struct StandInImageTests {

    @Test("bundled images advertise bundled labels and stack icon")
    func bundledDisplay() {
        let image = StandInImage(
            id: "standin_default",
            name: "Default",
            image: standInTestImage(CGSize(width: 10, height: 10)),
            source: .bundled,
            isUserDefined: false
        )

        #expect(image.displayLabel == "Default (Bundled)")
        #expect(image.icon == "photo.stack")
        #expect(image.fileURL == nil)
    }

    @Test("user images keep plain labels and photo icon")
    func userDisplay() {
        let url = URL(fileURLWithPath: "/tmp/user.png")
        let image = StandInImage(
            id: "user.png",
            name: "User",
            image: standInTestImage(CGSize(width: 10, height: 10)),
            source: .userImported,
            isUserDefined: true,
            fileURL: url
        )

        #expect(image.displayLabel == "User")
        #expect(image.icon == "photo")
        #expect(image.fileURL == url)
    }
}

@MainActor
private func standInTestImage(_ size: CGSize) -> UIImage {
    guard size.width > 0, size.height > 0 else { return UIImage() }
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
        UIColor.black.setFill()
        ctx.fill(CGRect(origin: .zero, size: size))
    }
}

@MainActor
private func paddedStandInTestImage(_ size: CGSize, visible: CGRect) -> UIImage {
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    format.opaque = false
    return UIGraphicsImageRenderer(size: size, format: format).image { _ in
        UIColor.black.setFill()
        UIBezierPath(rect: visible).fill()
    }
}
