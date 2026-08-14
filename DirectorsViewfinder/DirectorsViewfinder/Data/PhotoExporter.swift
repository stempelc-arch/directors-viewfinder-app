//
//  PhotoExporter.swift
//  DirectorsViewfinder
//
//  Exports captured stills and clips to the user's Photos library, embedding
//  capture metadata (lens, focal length, aperture, scene/notes) as EXIF/IPTC
//  and tagging GPS when a location was recorded.
//

import Photos
import ImageIO
import UniformTypeIdentifiers
import CoreLocation
import UIKit

enum PhotoExportResult {
    case success
    case denied          // user declined photo-library access
    case failed(String)  // underlying error
}

enum PhotoExporter {

    /// Requests add-only authorization, then runs `work` on success.
    private static func withAddAccess(_ completion: @escaping (PhotoExportResult) -> Void,
                                      _ work: @escaping (@escaping (PhotoExportResult) -> Void) -> Void) {
        let status = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        switch status {
        case .authorized, .limited:
            work(completion)
        case .notDetermined:
            PHPhotoLibrary.requestAuthorization(for: .addOnly) { newStatus in
                if newStatus == .authorized || newStatus == .limited {
                    work(completion)
                } else {
                    DispatchQueue.main.async { completion(.denied) }
                }
            }
        default:
            DispatchQueue.main.async { completion(.denied) }
        }
    }

    // MARK: - Public API

    /// Exports a Capture to Photos. Picks the processed image when present,
    /// otherwise the original; videos are added as-is.
    static func export(_ capture: Capture, completion: @escaping (PhotoExportResult) -> Void) {
        if capture.kind == "video" {
            let url = CaptureStore.url(for: capture.originalFilename)
            exportVideo(at: url, completion: completion)
        } else {
            let location = makeLocation(capture.latitude, capture.longitude)
            let meta = metadataDictionary(for: capture, location: location)
            // Export the fully-composited frame (developed RAW → grade → bars →
            // metadata) so what's saved to Photos matches the gallery/detail view.
            guard let image = CaptureRenderer.render(capture) else {
                completion(.failed("Image file not found")); return
            }
            exportStill(image, metadata: meta, completion: completion)
        }
    }

    /// Exports a still UIImage with the supplied image-properties metadata.
    static func exportStill(_ image: UIImage,
                            metadata: [String: Any],
                            completion: @escaping (PhotoExportResult) -> Void) {
        guard let data = jpegData(from: image, metadata: metadata) else {
            completion(.failed("Could not encode image")); return
        }
        withAddAccess(completion) { done in
            PHPhotoLibrary.shared().performChanges {
                let req = PHAssetCreationRequest.forAsset()
                req.addResource(with: .photo, data: data, options: nil)
            } completionHandler: { ok, err in
                DispatchQueue.main.async {
                    done(ok ? .success : .failed(err?.localizedDescription ?? "Save failed"))
                }
            }
        }
    }

    /// Exports a video file URL to Photos.
    static func exportVideo(at url: URL, completion: @escaping (PhotoExportResult) -> Void) {
        withAddAccess(completion) { done in
            PHPhotoLibrary.shared().performChanges {
                let req = PHAssetCreationRequest.forAsset()
                let opts = PHAssetResourceCreationOptions()
                opts.shouldMoveFile = false
                req.addResource(with: .video, fileURL: url, options: opts)
            } completionHandler: { ok, err in
                DispatchQueue.main.async {
                    done(ok ? .success : .failed(err?.localizedDescription ?? "Save failed"))
                }
            }
        }
    }

    // MARK: - Metadata

    private static func makeLocation(_ lat: Double?, _ lon: Double?) -> CLLocation? {
        guard let lat, let lon else { return nil }
        return CLLocation(latitude: lat, longitude: lon)
    }

    /// Builds an ImageIO image-properties dictionary: EXIF (focal length, lens
    /// model), IPTC (caption/keywords from scene + notes), TIFF (software/artist),
    /// and GPS when a location is present.
    static func metadataDictionary(for capture: Capture, location: CLLocation?) -> [String: Any] {
        var exif: [String: Any] = [:]
        if capture.focalLengthMM > 0 {
            exif[kCGImagePropertyExifFocalLength as String] = capture.focalLengthMM
        }
        if !capture.lensName.isEmpty {
            exif[kCGImagePropertyExifLensModel as String] = capture.lensName
        }
        exif[kCGImagePropertyExifUserComment as String] = userComment(for: capture)

        var tiff: [String: Any] = [
            kCGImagePropertyTIFFSoftware as String: "Directors Viewfinder",
            kCGImagePropertyTIFFMake as String: "Directors Viewfinder"
        ]
        if !capture.lensName.isEmpty {
            tiff[kCGImagePropertyTIFFModel as String] = capture.lensName
        }

        var iptc: [String: Any] = [:]
        let caption = userComment(for: capture)
        if !caption.isEmpty { iptc[kCGImagePropertyIPTCCaptionAbstract as String] = caption }
        var keywords: [String] = []
        if !capture.lensSetName.isEmpty { keywords.append(capture.lensSetName) }
        if !capture.sceneLabel.isEmpty { keywords.append(capture.sceneLabel) }
        if let proj = capture.project?.name, !proj.isEmpty { keywords.append(proj) }
        if !keywords.isEmpty { iptc[kCGImagePropertyIPTCKeywords as String] = keywords }

        var props: [String: Any] = [
            kCGImagePropertyExifDictionary as String: exif,
            kCGImagePropertyTIFFDictionary as String: tiff
        ]
        if !iptc.isEmpty { props[kCGImagePropertyIPTCDictionary as String] = iptc }
        if let gps = gpsDictionary(for: location) {
            props[kCGImagePropertyGPSDictionary as String] = gps
        }
        return props
    }

    private static func userComment(for c: Capture) -> String {
        var parts: [String] = []
        if !c.sceneLabel.isEmpty { parts.append(c.sceneLabel) }
        if c.focalLengthMM > 0 { parts.append("\(Int(c.focalLengthMM))mm") }
        if !c.lensName.isEmpty { parts.append(c.lensName) }
        if let hdg = c.headingDeg {
            let dirs = ["N","NNE","NE","ENE","E","ESE","SE","SSE",
                        "S","SSW","SW","WSW","W","WNW","NW","NNW"]
            let pt = dirs[max(0, min(Int((hdg / 22.5).rounded()) % 16, 15))]
            parts.append(String(format: "%.0f° %@", hdg, pt))
        }
        if !c.notes.isEmpty { parts.append(c.notes) }
        return parts.joined(separator: " · ")
    }

    private static func gpsDictionary(for location: CLLocation?) -> [String: Any]? {
        guard let loc = location else { return nil }
        let lat = loc.coordinate.latitude
        let lon = loc.coordinate.longitude
        return [
            kCGImagePropertyGPSLatitude as String: abs(lat),
            kCGImagePropertyGPSLatitudeRef as String: lat >= 0 ? "N" : "S",
            kCGImagePropertyGPSLongitude as String: abs(lon),
            kCGImagePropertyGPSLongitudeRef as String: lon >= 0 ? "E" : "W"
        ]
    }

    // MARK: - Encoding

    /// Re-encodes a UIImage to JPEG with the given image-properties metadata
    /// merged in, using ImageIO so EXIF/GPS/IPTC are actually written.
    private static func jpegData(from image: UIImage, metadata: [String: Any]) -> Data? {
        guard let cg = image.cgImage else { return nil }
        let dest = NSMutableData()
        guard let writer = CGImageDestinationCreateWithData(
            dest as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }

        var props = metadata
        props[kCGImageDestinationLossyCompressionQuality as String] = 0.95
        CGImageDestinationAddImage(writer, cg, props as CFDictionary)
        guard CGImageDestinationFinalize(writer) else { return nil }
        return dest as Data
    }
}
