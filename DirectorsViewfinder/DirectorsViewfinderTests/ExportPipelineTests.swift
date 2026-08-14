//
//  ExportPipelineTests.swift
//  DirectorsViewfinderTests
//
//  Covers the contact-sheet / share export path directly: rendered contact sheets,
//  single-page PDF export, and high-resolution sidecar metadata round-trips.
//

import Testing
import UIKit
import PDFKit
import Foundation
import ImageIO
import CoreLocation
@testable import DirectorsViewfinder

@MainActor
@Suite("ContactSheetExporter – rendered layouts")
struct ContactSheetExporterTests {

    @Test("Top-strip layout preserves image width and appends a readable info band")
    func topStripDimensions() {
        let source = exportTestImage(CGSize(width: 640, height: 360), color: .systemRed)
        let output = ContactSheetExporter.render(image: source, info: sampleContactInfo(), layout: .topStrip)

        #expect(output.size.width == source.size.width)
        #expect(output.size.height > source.size.height)
        #expect(abs(output.size.height - (source.size.height + 260)) < 0.5)

        let stillPixel = output.exportPixelColor(at: CGPoint(x: 20, y: 20))
        let stripPixel = output.exportPixelColor(at: CGPoint(x: 20, y: source.size.height + 40))
        #expect(stillPixel.r > 0.6)
        #expect(stripPixel.r < 0.2 && stripPixel.g < 0.2 && stripPixel.b < 0.2)
    }

    @Test("Side-by-side layout preserves image height and adds a metadata panel")
    func sideBySideDimensions() {
        let source = exportTestImage(CGSize(width: 640, height: 360), color: .systemBlue)
        let output = ContactSheetExporter.render(image: source, info: sampleContactInfo(), layout: .sideBySide)

        #expect(output.size.height == source.size.height)
        #expect(output.size.width > source.size.width)
        #expect(abs(output.size.width - (source.size.width + 420)) < 0.5)

        let stillPixel = output.exportPixelColor(at: CGPoint(x: 20, y: 20))
        let panelPixel = output.exportPixelColor(at: CGPoint(x: source.size.width + 40, y: 20))
        #expect(stillPixel.b > 0.5)
        #expect(panelPixel.r < 0.2 && panelPixel.g < 0.2 && panelPixel.b < 0.2)
    }

    @Test("Large top-strip exports scale the info band from image width")
    func topStripScalesWithWidth() {
        let source = exportTestImage(CGSize(width: 2000, height: 1000), color: .systemGreen)
        let output = ContactSheetExporter.render(image: source, info: ContactSheetInfo(), layout: .topStrip)

        #expect(output.size.width == 2000)
        #expect(abs(output.size.height - 1360) < 0.5) // 1000 + max(260, 2000 * 0.18)
    }
}

@MainActor
@Suite("PDFExporter – contact sheet PDF")
struct ContactSheetPDFExporterTests {

    @Test("Single contact sheet export writes an openable one-page PDF")
    func singlePagePDF() throws {
        let image = exportTestImage(CGSize(width: 320, height: 180), color: .systemOrange)
        let info = sampleContactInfo()

        let url = try #require(PDFExporter.exportContactSheet(image: image, info: info))
        defer { try? FileManager.default.removeItem(at: url) }

        #expect(url.pathExtension == "pdf")
        #expect(FileManager.default.fileExists(atPath: url.path))
        #expect(url.lastPathComponent.contains("Export_Test_Sc7B"))

        let doc = try #require(PDFDocument(url: url))
        #expect(doc.pageCount == 1)
        let bounds = try #require(doc.page(at: 0)?.bounds(for: .mediaBox))
        #expect(abs(bounds.width - image.size.width) < 1)
        #expect(abs(bounds.height - image.size.height) < 1)
    }

    @Test("Layered contact sheet export composes layout before writing PDF")
    func layeredContactSheetPDF() throws {
        let image = exportTestImage(CGSize(width: 320, height: 180), color: .purple)
        let url = try #require(PDFExporter.exportContactSheetWithLayers(
            image: image,
            info: sampleContactInfo(),
            layerState: LayerState(),
            layout: .topStrip
        ))
        defer { try? FileManager.default.removeItem(at: url) }

        let doc = try #require(PDFDocument(url: url))
        let bounds = try #require(doc.page(at: 0)?.bounds(for: .mediaBox))
        #expect(doc.pageCount == 1)
        #expect(abs(bounds.width - 320) < 1)
        #expect(bounds.height > 180)
    }
}

@MainActor
@Suite("HighResolutionExporter – metadata sidecar")
struct HighResolutionExporterTests {

    @Test("physicalSizeInches derives from pixel dimensions and DPI")
    func physicalSize() {
        let image = HighResolutionExporter.HighResImage(
            image: exportTestImage(CGSize(width: 600, height: 300), color: .black),
            dpi: 300,
            layerState: LayerState(),
            scopeData: HighResolutionExporter.ScopeDataSnapshot(),
            filename: "highres_test.jpg",
            metadata: sampleHighResMetadata()
        )

        #expect(image.physicalSizeInches.width == 2)
        #expect(image.physicalSizeInches.height == 1)
    }

    @Test("save/load round-trips layer state, scope snapshots, and capture metadata")
    func saveLoadRoundTrip() throws {
        var layers = LayerState()
        layers.scopesVisible = false
        layers.metadataVisible = true
        layers.metadataFields = ["scene", "lens", "heading"]

        let filename = "highres_export_test_\(UUID().uuidString).jpg"
        let highRes = HighResolutionExporter.HighResImage(
            image: exportTestImage(CGSize(width: 32, height: 24), color: .systemTeal),
            dpi: 240,
            layerState: layers,
            scopeData: HighResolutionExporter.ScopeDataSnapshot(
                histogram: .init(luma: [1, 2], red: [3], green: [4], blue: [5]),
                waveform: .init(columns: 2, lumaColumns: [[0, 255], [64, 128]]),
                vectorscope: .init(uValues: [0.1], vValues: [-0.2], lumaValues: [0.5])
            ),
            filename: filename,
            metadata: sampleHighResMetadata()
        )

        let imageURL = try #require(HighResolutionExporter.save(highRes))
        let metadataURL = imageURL.deletingLastPathComponent()
            .appendingPathComponent(filename.replacingOccurrences(of: ".jpg", with: "_meta.json"))
        defer {
            try? FileManager.default.removeItem(at: imageURL)
            try? FileManager.default.removeItem(at: metadataURL)
        }

        let loaded = try #require(HighResolutionExporter.load(filename: filename))
        #expect(loaded.dpi == 240)
        #expect(loaded.layerState.scopesVisible == false)
        #expect(loaded.layerState.metadataVisible)
        #expect(loaded.layerState.metadataFields == ["scene", "lens", "heading"])
        #expect(loaded.scopeData.histogram?.luma == [1, 2])
        #expect(loaded.scopeData.waveform?.columns == 2)
        #expect(loaded.scopeData.vectorscope?.uValues == [0.1])
        #expect(loaded.metadata.scene == "7")
        #expect(loaded.metadata.headingDeg == 123)
    }

    @Test("upscaleForPrint returns original when target DPI is not higher")
    func noUpscaleWhenDPIAlreadyHighEnough() {
        let image = exportTestImage(CGSize(width: 100, height: 50), color: .white)
        let output = HighResolutionExporter.upscaleForPrint(image, fromDPI: 300, toDPI: 300)
        #expect(output.size == image.size)
    }

    @Test("upscaleForPrint scales dimensions by the DPI ratio")
    func upscaleDimensions() {
        let image = exportTestImage(CGSize(width: 100, height: 50), color: .white)
        let output = HighResolutionExporter.upscaleForPrint(image, fromDPI: 150, toDPI: 300)
        #expect(output.size.width == 200)
        #expect(output.size.height == 100)
    }
}

@Suite("PhotoExporter – metadata dictionary")
struct PhotoExporterMetadataTests {

    @Test("EXIF, TIFF, IPTC, and GPS metadata are populated from a capture")
    func populatedMetadata() throws {
        let project = Project(name: "Metadata Project")
        let capture = Capture(
            originalFilename: "still.jpg",
            lensName: "Cooke S4",
            focalLengthMM: 50,
            lensSetName: "Hero Primes",
            sceneLabel: "Scene 7",
            notes: "Backlit window",
            headingDeg: 123
        )
        capture.project = project

        let location = CLLocation(latitude: -34.0522, longitude: 118.2437)
        let metadata = PhotoExporter.metadataDictionary(for: capture, location: location)

        let exif = try #require(metadata[kCGImagePropertyExifDictionary as String] as? [String: Any])
        #expect(exif[kCGImagePropertyExifFocalLength as String] as? Double == 50)
        #expect(exif[kCGImagePropertyExifLensModel as String] as? String == "Cooke S4")
        let comment = try #require(exif[kCGImagePropertyExifUserComment as String] as? String)
        #expect(comment.contains("Scene 7"))
        #expect(comment.contains("50mm"))
        #expect(comment.contains("123° ESE"))
        #expect(comment.contains("Backlit window"))

        let tiff = try #require(metadata[kCGImagePropertyTIFFDictionary as String] as? [String: Any])
        #expect(tiff[kCGImagePropertyTIFFSoftware as String] as? String == "Directors Viewfinder")
        #expect(tiff[kCGImagePropertyTIFFMake as String] as? String == "Directors Viewfinder")
        #expect(tiff[kCGImagePropertyTIFFModel as String] as? String == "Cooke S4")

        let iptc = try #require(metadata[kCGImagePropertyIPTCDictionary as String] as? [String: Any])
        let keywords = try #require(iptc[kCGImagePropertyIPTCKeywords as String] as? [String])
        #expect(keywords == ["Hero Primes", "Scene 7", "Metadata Project"])

        let gps = try #require(metadata[kCGImagePropertyGPSDictionary as String] as? [String: Any])
        #expect(gps[kCGImagePropertyGPSLatitude as String] as? Double == 34.0522)
        #expect(gps[kCGImagePropertyGPSLatitudeRef as String] as? String == "S")
        #expect(gps[kCGImagePropertyGPSLongitude as String] as? Double == 118.2437)
        #expect(gps[kCGImagePropertyGPSLongitudeRef as String] as? String == "E")
    }

    @Test("Sparse captures omit optional lens, keyword, and GPS fields")
    func sparseMetadataOmitsOptionalFields() throws {
        let capture = Capture(originalFilename: "still.jpg")
        let metadata = PhotoExporter.metadataDictionary(for: capture, location: nil)

        let exif = try #require(metadata[kCGImagePropertyExifDictionary as String] as? [String: Any])
        #expect(exif[kCGImagePropertyExifFocalLength as String] == nil)
        #expect(exif[kCGImagePropertyExifLensModel as String] == nil)
        #expect(exif[kCGImagePropertyExifUserComment as String] as? String == "")

        let tiff = try #require(metadata[kCGImagePropertyTIFFDictionary as String] as? [String: Any])
        #expect(tiff[kCGImagePropertyTIFFModel as String] == nil)
        #expect(metadata[kCGImagePropertyIPTCDictionary as String] == nil)
        #expect(metadata[kCGImagePropertyGPSDictionary as String] == nil)
    }
}

// MARK: - Helpers

@MainActor
private func exportTestImage(_ size: CGSize, color: UIColor) -> UIImage {
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
        color.setFill()
        ctx.fill(CGRect(origin: .zero, size: size))
    }
}

private func sampleContactInfo() -> ContactSheetInfo {
    var info = ContactSheetInfo()
    info.scene = "7"
    info.shot = "B"
    info.intExt = "INT"
    info.dayNight = "DAY"
    info.lensName = "Cooke S4"
    info.focalLengthMM = 50
    info.lensSetName = "Hero Primes"
    info.latitude = 34.0522
    info.longitude = -118.2437
    info.headingDeg = 123
    info.productionTitle = "Export Test"
    info.director = "A. Director"
    info.dp = "B. Shooter"
    info.captureDate = Date(timeIntervalSince1970: 1_700_000_000)
    return info
}

private func sampleHighResMetadata() -> HighResolutionExporter.CaptureMetadata {
    HighResolutionExporter.CaptureMetadata(
        scene: "7",
        shot: "B",
        lensName: "Cooke S4",
        focalLength: 50,
        latitude: 34.0522,
        longitude: -118.2437,
        headingDeg: 123,
        sunAzimuth: 210,
        sunAltitude: 18,
        timestamp: Date(timeIntervalSince1970: 1_700_000_000)
    )
}

private extension UIImage {
    func exportPixelColor(at point: CGPoint) -> (r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat) {
        guard let cg = cgImage else { return (0, 0, 0, 0) }
        let px = Int(point.x * scale)
        let py = Int(point.y * scale)
        guard px >= 0, py >= 0, px < cg.width, py < cg.height else { return (0, 0, 0, 0) }

        var pixel = [UInt8](repeating: 0, count: 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &pixel,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return (0, 0, 0, 0)
        }

        ctx.draw(cg, in: CGRect(x: -CGFloat(px), y: -CGFloat(cg.height - 1 - py),
                                width: CGFloat(cg.width), height: CGFloat(cg.height)))
        return (CGFloat(pixel[0]) / 255, CGFloat(pixel[1]) / 255,
                CGFloat(pixel[2]) / 255, CGFloat(pixel[3]) / 255)
    }
}
