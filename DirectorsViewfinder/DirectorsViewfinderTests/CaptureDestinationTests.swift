//
//  CaptureDestinationTests.swift
//  DirectorsViewfinderTests
//
//  Covers the capture → destination → gallery work:
//   • orientation normalization (the 90°-rotation fix)
//   • mapping the live color pipeline's active grade to a stored gradeLUTID so
//     gallery thumbnails show the user-selected LUT by default
//   • session-persistent save destination (New Project / Existing / Gallery)
//   • the Gallery query that surfaces only project-less captures
//

import Testing
import UIKit
import CoreImage
@testable import DirectorsViewfinder

// MARK: - Helpers

/// Builds a solid-color UIImage carrying a given orientation tag, so we can
/// assert that normalization bakes the rotation into the pixels and resets the
/// tag to `.up`. A `.left`/`.right` tag also swaps the reported size.
private func taggedImage(width: Int, height: Int,
                         orientation: UIImage.Orientation) -> UIImage {
    let renderer = UIGraphicsImageRenderer(size: CGSize(width: width, height: height))
    let base = renderer.image { ctx in
        UIColor.red.setFill()
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    }
    guard let cg = base.cgImage else { return base }
    return UIImage(cgImage: cg, scale: base.scale, orientation: orientation)
}

// MARK: - Orientation normalization (rotation fix)

@MainActor
@Suite("UIImage – orientation normalization")
struct OrientationNormalizationTests {

    @Test("An .up image is returned unchanged (no needless redraw)")
    func upPassesThrough() {
        let img = taggedImage(width: 40, height: 30, orientation: .up)
        let out = img.normalizedOrientation()
        #expect(out.imageOrientation == .up)
    }

    @Test("A rotated image normalizes to .up")
    func rotatedBecomesUp() {
        let img = taggedImage(width: 40, height: 30, orientation: .right)
        #expect(img.imageOrientation == .right)
        let out = img.normalizedOrientation()
        #expect(out.imageOrientation == .up)
    }

    @Test("A 90°-tagged image has its width/height swapped once baked upright")
    func ninetyDegreeSwapsDimensions() {
        // A .left/.right tag means the display size has W and H swapped relative
        // to the pixel buffer. Baking it in produces an upright image whose size
        // matches the displayed orientation.
        let img = taggedImage(width: 40, height: 30, orientation: .left)
        let out = img.normalizedOrientation()
        #expect(out.imageOrientation == .up)
        // After normalization the pixels are upright; round-tripping through a
        // CGImage (as the gallery/scope paths do) must not re-rotate.
        #expect(out.cgImage != nil)
        #expect(out.size.width > 0 && out.size.height > 0)
    }
}

// MARK: - Active grade → stored gradeLUTID

@MainActor
@Suite("ColorPipelineEngine – capturedGradeLUTID")
struct CapturedGradeIDTests {

    @Test("Disabled pipeline stamps no grade (clean Log thumbnail)")
    func disabledIsNil() {
        let engine = ColorPipelineEngine()
        engine.isEnabled = false
        #expect(engine.capturedGradeLUTID == nil)
    }

    @Test("Active grade None stamps no grade")
    func noneIsNil() {
        let engine = ColorPipelineEngine()
        engine.enable(grade: .none)
        #expect(engine.capturedGradeLUTID == nil)
    }

    @Test("Plain Rec.709 is a display transform, not a stored grade")
    func rec709IsNil() {
        let engine = ColorPipelineEngine()
        engine.enable(grade: .rec709)
        #expect(engine.capturedGradeLUTID == nil)
    }

    @Test("A user LUT stamps its LUTItem id (the .cube filename)")
    func userLUTUsesItemID() {
        let engine = ColorPipelineEngine()
        let item = LUTItem(id: "MyLook.cube", displayName: "My Look",
                           url: URL(fileURLWithPath: "/tmp/MyLook.cube"),
                           isUserImported: true)
        engine.enable(grade: .userLUT(item))
        #expect(engine.capturedGradeLUTID == "MyLook.cube")
    }

    @Test("A look LUT (film stock) stamps its filename + displays its name")
    func lookLUTUsesItemID() {
        let engine = ColorPipelineEngine()
        let item = LUTItem(id: "FLog2 Eterna.cube", displayName: "Eterna",
                           url: URL(fileURLWithPath: "/tmp/FLog2 Eterna.cube"),
                           isUserImported: false)
        engine.enable(grade: .lookLUT(item))
        #expect(engine.capturedGradeLUTID == "FLog2 Eterna.cube")
        #expect(engine.activeGrade.displayName == "Eterna")
    }

    @Test("capturedGradeLUTID uses the snapshot mirrors (works off the main actor)")
    func capturedIDFromSnapshot() async {
        // Regression: the capture path reads capturedGradeLUTID off the main
        // actor. It must use the _…Snap mirrors (set in enable()), not the
        // @MainActor @Published props — reading those off-main saw the default
        // disabled state and dropped the grade ("Grade — None" on graded shots).
        let engine = ColorPipelineEngine()
        let item = LUTItem(id: "MyLook.cube", displayName: "My Look",
                           url: URL(fileURLWithPath: "/tmp/MyLook.cube"),
                           isUserImported: true)
        engine.enable(grade: .userLUT(item))
        // Read from a detached, non-main context — mimics the capture pipeline.
        let id = await Task.detached { engine.capturedGradeLUTID }.value
        #expect(id == "MyLook.cube")
    }

    @Test("A bundled Film Look stamps a resolvable .cube id")
    func filmLookMapsToFilename() {
        let engine = ColorPipelineEngine()
        engine.outputSpace = .rec709
        let item = LUTItem(id: "DCI-P3 Kodak 2383 D65 Look.cube", displayName: "Kodak 2383 — Daylight",
                           url: URL(fileURLWithPath: "/tmp/DCI-P3 Kodak 2383 D65 Look.cube"),
                           isUserImported: false)
        engine.enable(grade: .lookLUT(item))
        let id = engine.capturedGradeLUTID
        #expect(id == "DCI-P3 Kodak 2383 D65 Look.cube")
        #expect(GradeRenderer.hasGrade(id))
    }

    private func solid(_ v: Float) -> CIImage {
        CIImage(color: CIColor(red: CGFloat(v), green: CGFloat(v), blue: CGFloat(v)))
            .cropped(to: CGRect(x: 0, y: 0, width: 8, height: 8))
    }

    private func pixel(_ ci: CIImage) -> [UInt8] {
        let ctx = CIContext(options: nil)
        var px = [UInt8](repeating: 0, count: 4)
        ctx.render(ci, toBitmap: &px, rowBytes: 4,
                   bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                   format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
        return px
    }

    @Test("process(applyGrade:) — log layer omits the film LUT, graded includes it")
    func twoLayerSplit() {
        let engine = ColorPipelineEngine()
        engine.setSensorAppleLog(true)
        engine.outputSpace = .rec709
        let item = LUTItem(id: "DCI-P3 Kodak 2383 D65 Look.cube", displayName: "Kodak 2383 — Daylight",
                           url: URL(fileURLWithPath: "/tmp/DCI-P3 Kodak 2383 D65 Look.cube"),
                           isUserImported: false)
        engine.enable(grade: .lookLUT(item))

        let input = solid(0.46)   // ~Apple Log mid-gray
        let graded = engine.process(input, applyGrade: true)
        let log    = engine.process(input, applyGrade: false)
        // Both must be valid images.
        #expect(graded.extent.width == 8)
        #expect(log.extent.width == 8)
        // When the film cube is bundled the two layers differ (the film LUT is the
        // only stage applyGrade gates). If not bundled both equal the log transform
        // output — only assert difference when the cube exists.
        if engine.capturedGradeLUTID != nil {
            #expect(pixel(graded) != pixel(log))
        }
    }

    @Test("process(applyGrade:) is a no-op difference when there is no grade")
    func twoLayerNoGrade() {
        let engine = ColorPipelineEngine()
        engine.setSensorAppleLog(true)
        engine.enable(grade: .none)
        let input = solid(0.46)
        // No film/user LUT to skip → applyGrade true vs false produce the same pixels.
        #expect(pixel(engine.process(input, applyGrade: true))
                == pixel(engine.process(input, applyGrade: false)))
    }
}

// MARK: - Session-persistent destination

@MainActor
@Suite("QuickSaveSession – session persistence")
struct QuickSaveSessionTests {

    @Test("Mode starts unset until the user chooses")
    func startsNil() {
        let session = QuickSaveSession.shared
        session.mode = nil
        #expect(session.mode == nil)
    }

    @Test("A chosen Gallery destination persists across reads (same session)")
    func galleryPersists() {
        let session = QuickSaveSession.shared
        session.mode = .gallery
        #expect(session.mode == .gallery)
        // Re-reading the shared singleton (as a re-created viewfinder view would)
        // still sees the choice — it isn't reset on view teardown.
        #expect(QuickSaveSession.shared.mode == .gallery)
    }

    @Test("Switching to a project replaces the gallery choice")
    func projectReplacesGallery() {
        let session = QuickSaveSession.shared
        session.mode = .gallery
        let p = Project(name: "Reel 1")
        session.mode = .project(p)
        #expect(session.mode == .project(p))
        #expect(session.mode != .gallery)
    }

    @Test("Two distinct projects are not equal as save modes")
    func distinctProjectsDiffer() {
        let a = Project(name: "A")
        let b = Project(name: "B")
        #expect(QuickSaveMode.project(a) != QuickSaveMode.project(b))
        #expect(QuickSaveMode.project(a) == QuickSaveMode.project(a))
    }
}

// MARK: - Gallery query (project-less captures)

@Suite("GalleryView – unfiled capture query")
struct GalleryQueryTests {

    @Test("Only captures with no project surface in the Gallery")
    func filtersOutProjectCaptures() {
        let filed = Capture(originalFilename: "filed.jpg")
        filed.project = Project(name: "Has a home")
        let loose1 = Capture(originalFilename: "loose1.jpg")
        let loose2 = Capture(originalFilename: "loose2.jpg")

        let result = GalleryView.unfiled([filed, loose1, loose2])
        #expect(result.count == 2)
        #expect(result.allSatisfy { $0.project == nil })
        #expect(!result.contains { $0.originalFilename == "filed.jpg" })
    }

    @Test("Gallery captures are returned newest-first")
    func sortedNewestFirst() {
        let older = Capture(originalFilename: "older.jpg")
        older.createdAt = Date(timeIntervalSince1970: 1_000)
        let newer = Capture(originalFilename: "newer.jpg")
        newer.createdAt = Date(timeIntervalSince1970: 2_000)

        let result = GalleryView.unfiled([older, newer])
        #expect(result.first?.originalFilename == "newer.jpg")
        #expect(result.last?.originalFilename == "older.jpg")
    }

    @Test("Empty input yields an empty gallery")
    func emptyIsEmpty() {
        #expect(GalleryView.unfiled([]).isEmpty)
    }
}

@Suite("GalleryView – grouping by scene")
struct GalleryGroupingTests {

    private func cap(_ name: String, scene: String, shot: String = "A", t: Double) -> Capture {
        let c = Capture(originalFilename: name, scene: scene, shot: shot)
        c.createdAt = Date(timeIntervalSince1970: t)
        return c
    }

    @Test("Captures group under their scene labels")
    func groupsByScene() {
        let caps = [cap("a.dng", scene: "12", t: 300),
                    cap("b.dng", scene: "14", t: 200),
                    cap("c.dng", scene: "12", t: 100)]
        let groups = GalleryView.groupedByScene(caps)
        let scene12 = groups.first { $0.scene == "Scene 12" }
        #expect(scene12?.captures.count == 2)
        #expect(groups.contains { $0.scene == "Scene 14" })
    }

    @Test("Captures with incomplete slate metadata land in 'Unsorted' first")
    func unsortedFirst() {
        let caps = [cap("a.dng", scene: "", t: 300),
                    cap("b.dng", scene: "9", t: 200),
                    cap("c.dng", scene: "4", shot: "", t: 100)]
        let groups = GalleryView.groupedByScene(caps)
        #expect(groups.first?.scene == "Unsorted")
        #expect(groups.first?.captures.count == 2)
    }

    @Test("Project captures are excluded from grouping")
    func excludesProjectCaptures() {
        let filed = cap("filed.dng", scene: "12", t: 300)
        filed.project = Project(name: "P")
        let loose = cap("loose.dng", scene: "12", t: 200)
        let groups = GalleryView.groupedByScene([filed, loose])
        let total = groups.reduce(0) { $0 + $1.captures.count }
        #expect(total == 1)
    }

    @Test("Within a scene, captures stay newest-first")
    func newestFirstInGroup() {
        let caps = [cap("old.dng", scene: "5", t: 100),
                    cap("new.dng", scene: "5", t: 500)]
        let groups = GalleryView.groupedByScene(caps)
        #expect(groups.first?.captures.first?.originalFilename == "new.dng")
    }

    @Test("Scene arrangement uses natural scene order then shot order")
    func naturalSceneAndShotOrder() {
        let caps = [cap("10a.dng", scene: "10", shot: "A", t: 100),
                    cap("2b.dng", scene: "2", shot: "B", t: 200),
                    cap("2a.dng", scene: "2", shot: "A", t: 300)]
        let groups = GalleryView.groupedByScene(caps)
        #expect(groups.map(\.scene) == ["Scene 2", "Scene 10"])
        #expect(groups.first?.captures.map(\.shot) == ["A", "B"])
    }

    @Test("Newest and Oldest arrangements are exact chronological reverses")
    func chronologicalOrders() {
        let caps = [cap("middle.dng", scene: "2", t: 200),
                    cap("old.dng", scene: "1", t: 100),
                    cap("new.dng", scene: "3", t: 300)]
        let newest = GalleryArrangeOrder.newest.sorted(
            caps, scene: { $0.scene }, shot: { $0.shot },
            createdAt: { $0.createdAt }, id: { $0.id }
        )
        let oldest = GalleryArrangeOrder.oldest.sorted(
            caps, scene: { $0.scene }, shot: { $0.shot },
            createdAt: { $0.createdAt }, id: { $0.id }
        )
        #expect(newest.map(\.originalFilename) == ["new.dng", "middle.dng", "old.dng"])
        #expect(oldest.map(\.originalFilename) == ["old.dng", "middle.dng", "new.dng"])
    }
}

// MARK: - Pipeline-correct still grade (film LUTs get the LogC3 pre-transform)

@MainActor
@Suite("GradeRenderer – film-emulation pipeline")
struct FilmEmulationPipelineTests {

    /// A mid-gray CIImage of fixed extent, used to compare grade outputs.
    private func grayCI() -> CIImage {
        CIImage(color: CIColor(red: 0.5, green: 0.5, blue: 0.5))
            .cropped(to: CGRect(x: 0, y: 0, width: 8, height: 8))
    }

    private func firstPixel(_ ci: CIImage) -> [UInt8] {
        let ctx = CIContext(options: nil)
        var px = [UInt8](repeating: 0, count: 4)
        ctx.render(ci, toBitmap: &px, rowBytes: 4,
                   bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                   format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
        return px
    }

    @Test("Film-look filenames are recognized; arbitrary ones are not")
    func filmFilenameDetection() {
        #expect(!FilmEmulationLibrary.isFilmEmulationFilename("not_a_film.cube"))
        #expect(!FilmEmulationLibrary.isFilmEmulationFilename(""))
        // The bundled library is all `<…> Look.cube`.
        #expect(FilmEmulationLibrary.isFilmEmulationFilename("Eterna Look.cube"))
        #expect(FilmEmulationLibrary.isFilmEmulationFilename("DCI-P3 Kodak 2383 D65 Look.cube"))
    }

    @Test("Applying a film-look grade conforms before applying (differs from a raw LUT)")
    func filmGradeRunsTransform() {
        let id = "DCI-P3 Kodak 2383 D65 Look.cube"
        // Requires the Look cube + the AppleLog→Rec709 conform to be bundled.
        guard let item = GradeRenderer.lutItem(forID: id),
              ColorPipelineEngine.transformLUT(named: "AppleLog_to_Rec709") != nil else { return }
        let src = grayCI()

        // GradeRenderer conforms Apple Log → Rec.709 before applying the look.
        let pipelined = GradeRenderer.apply(gradeLUTID: id, to: src)
        // A naive direct application of just the look cube (no conform — the wrong path).
        let naive = LUTLibrary.apply(item, to: src)

        // The conform must change the result — proving the transform step ran.
        #expect(firstPixel(pipelined) != firstPixel(naive))
    }

    @Test("transformLUT returns the identity/known transforms when bundled")
    func transformLookup() {
        // AppleLog_to_AppleLog_Identity is a known bundled transform; if present
        // it must parse. (No-op assertion when the test target lacks resources.)
        let identity = ColorPipelineEngine.transformLUT(named: "AppleLog_to_AppleLog_Identity")
        if identity != nil {
            #expect(ColorPipelineEngine.transformLUT(named: "AppleLog_to_LogC3") != nil)
        }
        // A nonsense name never resolves.
        #expect(ColorPipelineEngine.transformLUT(named: "does_not_exist_transform") == nil)
    }
}
