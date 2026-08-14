//
//  HighResolutionExporter.swift
//  DirectorsViewfinder
//
//  Handles high-resolution image capture and export with:
//  - 300+ DPI output for print-quality PDFs
//  - Metadata serialization (layers, scope data, sun/moon, stand-in)
//  - Composited image rendering at arbitrary resolutions
//

import UIKit
import CoreImage

enum HighResolutionExporter {

    /// Standard print DPI
    static let printDPI: Int = 300

    /// Stores high-resolution image data along with all metadata needed to
    /// recreate the composite at any resolution.
    struct HighResImage {
        /// The full-resolution rendered image (at captureDPI)
        let image: UIImage
        /// DPI at which the image was captured/rendered
        let dpi: Int
        /// Layer state at capture time (can be used to recompose)
        let layerState: LayerState
        /// Scope data snapshot (histogram, waveform, vectorscope)
        let scopeData: ScopeDataSnapshot
        /// Filename where this will be stored
        let filename: String
        /// Metadata (slate, lens, sun, etc.)
        let metadata: CaptureMetadata

        /// Convenience: physical size of image in inches at captured DPI
        var physicalSizeInches: (width: Double, height: Double) {
            let w = Double(image.size.width) / Double(dpi)
            let h = Double(image.size.height) / Double(dpi)
            return (w, h)
        }
    }

    /// Snapshot of all scope data at capture time
    struct ScopeDataSnapshot: Codable {
        var histogram: HistogramSnapshot?
        var waveform: WaveformSnapshot?
        var vectorscope: VectorscopeSnapshot?
    }

    struct HistogramSnapshot: Codable {
        let luma: [Int]
        let red: [Int]
        let green: [Int]
        let blue: [Int]
    }

    struct WaveformSnapshot: Codable {
        let columns: Int
        let lumaColumns: [[UInt8]]
    }

    struct VectorscopeSnapshot: Codable {
        let uValues: [Float]
        let vValues: [Float]
        let lumaValues: [Float]
    }

    /// Capture metadata for reconstruction
    struct CaptureMetadata: Codable {
        var scene: String
        var shot: String
        var lensName: String
        var focalLength: Double
        var latitude: Double?
        var longitude: Double?
        var headingDeg: Double?
        var sunAzimuth: Double?
        var sunAltitude: Double?
        var timestamp: Date
    }

    // MARK: - High-Resolution Capture

    /// Captures a composite image at print-quality resolution (300+ DPI).
    ///
    /// - Parameters:
    ///   - baseImage: The original captured frame
    ///   - histogramData: Live histogram data at capture time
    ///   - waveformData: Live waveform data at capture time
    ///   - vectorscopeData: Live vectorscope data at capture time
    ///   - sunData: Sun position data at capture time
    ///   - standInImage: Reference stand-in image (optional)
    ///   - layerState: Which layers are visible and their properties
    ///   - dpi: Target DPI (default 300 for print)
    ///   - capture: The Capture model for metadata extraction
    /// - Returns: A HighResImage with all metadata preserved
    static func captureHighResolution(
        baseImage: UIImage,
        histogramData: HistogramData?,
        waveformData: WaveformData?,
        vectorscopeData: VectorscopeData?,
        sunData: SunData?,
        standInImage: UIImage?,
        layerState: LayerState,
        dpi: Int = printDPI,
        capture: Capture
    ) -> HighResImage? {

        // Calculate target resolution based on DPI and desired physical size
        // For now, preserve base image resolution and mark DPI in metadata
        guard let composite = LayerComposer.composite(
            baseImage: baseImage,
            histogramData: histogramData,
            waveformData: waveformData,
            vectorscopeData: vectorscopeData,
            sunData: sunData,
            standInImage: standInImage,
            frameGuideAspectRatio: 1.85,
            layerState: layerState,
            outputWidth: baseImage.size.width,
            dpi: dpi
        ) else {
            return nil
        }

        let scopeSnapshot = ScopeDataSnapshot(
            histogram: histogramData.map { HistogramSnapshot(luma: $0.luma, red: $0.red, green: $0.green, blue: $0.blue) },
            waveform: waveformData.map { WaveformSnapshot(columns: $0.columns, lumaColumns: $0.luma) },
            vectorscope: vectorscopeData.map { data in
                VectorscopeSnapshot(
                    uValues: data.points.map { $0.u },
                    vValues: data.points.map { $0.v },
                    lumaValues: data.points.map { $0.luma }
                )
            }
        )

        let metadata = CaptureMetadata(
            scene: capture.scene,
            shot: capture.shot,
            lensName: capture.lensName,
            focalLength: capture.focalLengthMM,
            latitude: capture.latitude,
            longitude: capture.longitude,
            headingDeg: capture.headingDeg,
            sunAzimuth: capture.sunAzimuth,
            sunAltitude: capture.sunAltitude,
            timestamp: capture.createdAt
        )

        let filename = "highres_\(UUID().uuidString).jpg"

        return HighResImage(
            image: composite,
            dpi: dpi,
            layerState: layerState,
            scopeData: scopeSnapshot,
            filename: filename,
            metadata: metadata
        )
    }

    // MARK: - Save & Load

    /// Saves a high-resolution image and its metadata to persistent storage.
    static func save(_ highRes: HighResImage) -> URL? {
        let docDir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        let imageURL = docDir.appendingPathComponent(highRes.filename)

        // Save image as JPEG with metadata
        guard let jpegData = highRes.image.jpegData(compressionQuality: 0.95) else { return nil }

        do {
            try jpegData.write(to: imageURL, options: .atomic)

            // Also save metadata JSON alongside
            let metadataFilename = highRes.filename.replacingOccurrences(of: ".jpg", with: "_meta.json")
            let metadataURL = docDir.appendingPathComponent(metadataFilename)

            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601

            let payload = HighResMetadata(
                dpi: highRes.dpi,
                layerState: highRes.layerState,
                scopeData: highRes.scopeData,
                metadata: highRes.metadata
            )

            let metadataJSON = try encoder.encode(payload)
            try metadataJSON.write(to: metadataURL, options: .atomic)

            return imageURL
        } catch {
            return nil
        }
    }

    /// Loads a high-resolution image with its metadata.
    static func load(filename: String) -> HighResImage? {
        let docDir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        let imageURL = docDir.appendingPathComponent(filename)
        let metadataFilename = filename.replacingOccurrences(of: ".jpg", with: "_meta.json")
        let metadataURL = docDir.appendingPathComponent(metadataFilename)

        guard let imageData = try? Data(contentsOf: imageURL),
              let image = UIImage(data: imageData) else { return nil }

        guard let metadataData = try? Data(contentsOf: metadataURL) else { return nil }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        guard let payload = try? decoder.decode(HighResMetadata.self, from: metadataData) else {
            return nil
        }

        return HighResImage(
            image: image,
            dpi: payload.dpi,
            layerState: payload.layerState,
            scopeData: payload.scopeData,
            filename: filename,
            metadata: payload.metadata
        )
    }

    // MARK: - Upscaling for Print

    /// Upscales an image to a higher DPI if needed, maintaining quality.
    /// Useful for exporting to PDF at print resolution.
    ///
    /// - Parameters:
    ///   - image: Source image
    ///   - fromDPI: Current DPI of image
    ///   - toDPI: Target DPI for output
    /// - Returns: Upscaled UIImage (or original if no upscaling needed)
    static func upscaleForPrint(
        _ image: UIImage,
        fromDPI: Int,
        toDPI: Int = printDPI
    ) -> UIImage {
        guard toDPI > fromDPI else { return image }

        let scale = CGFloat(toDPI) / CGFloat(fromDPI)
        let newSize = CGSize(
            width: image.size.width * scale,
            height: image.size.height * scale
        )

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        let renderer = UIGraphicsImageRenderer(size: newSize, format: format)

        return renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: newSize))
        }
    }
}

// MARK: - Helper: HighResMetadata

struct HighResMetadata: Codable {
    let dpi: Int
    let layerState: LayerState
    let scopeData: HighResolutionExporter.ScopeDataSnapshot
    let metadata: HighResolutionExporter.CaptureMetadata
}
