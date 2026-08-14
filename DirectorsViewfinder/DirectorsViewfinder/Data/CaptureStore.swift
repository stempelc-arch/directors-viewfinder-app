//
//  CaptureStore.swift
//  DirectorsViewfinder
//
//  Saves captured images / videos / depth maps to the app Documents folder.
//

import AVFoundation
import CoreImage
import CoreImage.CIFilterBuiltins
import UIKit

/// Toggles defining what each shutter press produces (Section 2.5 of the spec).
struct CaptureConfig: Equatable {
    var referenceStill = true
    var metadataOverlay = false
    var applyLUT = false
    var scopeOverlay = false

    static let `default` = CaptureConfig()
}

enum CaptureStore {

    static var documents: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    static var capturesDir: URL {
        let dir = documents.appendingPathComponent("Captures", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Saves a JPEG, returns its relative filename.
    ///
    /// The image is orientation-normalized to `.up` BEFORE encoding so the
    /// stored pixels are upright. AVFoundation captures carry an EXIF
    /// orientation tag; while a JPEG can encode that tag, our downstream Core
    /// Image paths (GradeRenderer / scopes / PDF compositor) read raw pixel
    /// buffers and ignore the tag — which is what produced the 90°-rotated
    /// gallery thumbnails. Baking orientation in at save time keeps every
    /// consumer (Image view, CIImage, CGContext) in agreement.
    @discardableResult
    static func saveImage(_ image: UIImage, prefix: String = "still") -> String? {
        let upright = image.normalizedOrientation()
        guard let data = upright.jpegData(compressionQuality: 0.95) else { return nil }
        let name = "\(prefix)_\(UUID().uuidString).jpg"
        let url = capturesDir.appendingPathComponent(name)
        do { try data.write(to: url); return name } catch { return nil }
    }

    /// Saves a RAW (DNG) master, returns its relative filename. This is the
    /// clean sensor signal we develop on demand — never modified after capture.
    @discardableResult
    static func saveRAW(_ data: Data, prefix: String = "still") -> String? {
        let name = "\(prefix)_\(UUID().uuidString).dng"
        let url = capturesDir.appendingPathComponent(name)
        do { try data.write(to: url); return name } catch {
            AppLog.capture.error("[CaptureStore] RAW save failed: \(error.localizedDescription)")
            return nil
        }
    }

    /// True for filenames that are RAW (DNG) masters needing development.
    static func isRAW(_ name: String?) -> Bool {
        (name?.lowercased().hasSuffix(".dng")) ?? false
    }

    /// Saves a small graded JPEG proxy (for instant gallery loading), returns
    /// its relative filename.
    @discardableResult
    static func saveProxy(_ image: UIImage) -> String? {
        guard let data = image.jpegData(compressionQuality: 0.85) else { return nil }
        let name = "proxy_\(UUID().uuidString).jpg"
        do { try data.write(to: capturesDir.appendingPathComponent(name)); return name }
        catch { AppLog.capture.error("[CaptureStore] proxy save failed: \(error.localizedDescription)"); return nil }
    }

    /// Saves a transparent PNG overlay (e.g. the virtual stand-in layer) so it can
    /// be composited on demand and toggled. PNG preserves the alpha channel that
    /// JPEG would flatten. Returns its relative filename.
    @discardableResult
    static func savePNGOverlay(_ image: UIImage, prefix: String = "standin") -> String? {
        guard let data = image.pngData() else { return nil }
        let name = "\(prefix)_\(UUID().uuidString).png"
        do { try data.write(to: capturesDir.appendingPathComponent(name)); return name }
        catch { AppLog.capture.error("[CaptureStore] overlay save failed: \(error.localizedDescription)"); return nil }
    }

    /// Loads a stored overlay/image PNG by filename (alpha preserved).
    static func overlayImage(named name: String?) -> UIImage? {
        guard let name, !name.isEmpty else { return nil }
        return UIImage(contentsOfFile: capturesDir.appendingPathComponent(name).path)
    }

    /// Moves a recorded temp video into the Captures folder, returns filename.
    @discardableResult
    static func storeVideo(from tempURL: URL) -> String? {
        let name = "clip_\(UUID().uuidString).mov"
        let dest = capturesDir.appendingPathComponent(name)
        do { try FileManager.default.moveItem(at: tempURL, to: dest); return name } catch { return nil }
    }

    /// Converts an AVDepthData to a normalized grayscale CIImage (near = bright,
    /// far = dark), in 0...1, suitable for both display and the DOF engine.
    /// Returns nil if conversion fails.
    static func depthImage(from depth: AVDepthData) -> CIImage? {
        let converted = depth.converting(toDepthDataType: kCVPixelFormatType_DisparityFloat32)
        let map = converted.depthDataMap
        let ci = CIImage(cvPixelBuffer: map)

        // Disparity ≈ 1/distance, so larger values are nearer. Normalize to 0...1
        // by stretching against the frame's min/max using a CIAreaMinMax pass.
        let extent = ci.extent
        let minMax = CIFilter.areaMinMax()
        minMax.inputImage = ci
        minMax.extent = extent
        guard let stats = minMax.outputImage else { return ci }

        // Read the 1x2 stats image (row0 = min, row1 = max) back to floats.
        let ctx = CIContext()
        var pixels = [Float](repeating: 0, count: 8) // 2 px * RGBA
        ctx.render(stats,
                   toBitmap: &pixels,
                   rowBytes: 4 * MemoryLayout<Float>.size,
                   bounds: CGRect(x: 0, y: 0, width: 1, height: 2),
                   format: .RGBAf,
                   colorSpace: nil)
        let minV = pixels[0]
        let maxV = pixels[4]
        let range = max(maxV - minV, 0.0001)

        // (disparity - min) / range  -> 0...1, brighter = nearer.
        let norm = CIFilter.colorMatrix()
        norm.inputImage = ci
        let g = CGFloat(1.0 / range)
        norm.rVector = CIVector(x: g, y: 0, z: 0, w: 0)
        norm.gVector = CIVector(x: 0, y: g, z: 0, w: 0)
        norm.bVector = CIVector(x: 0, y: 0, z: g, w: 0)
        norm.biasVector = CIVector(x: CGFloat(-minV) * g, y: CGFloat(-minV) * g, z: CGFloat(-minV) * g, w: 0)
        return (norm.outputImage ?? ci).cropped(to: extent)
    }

    /// Saves a depth CIImage as a grayscale PNG, returns its filename.
    @discardableResult
    static func saveDepthImage(_ depth: CIImage) -> String? {
        let ctx = CIContext()
        let gray = CGColorSpace(name: CGColorSpace.linearGray) ?? CGColorSpaceCreateDeviceGray()
        guard let png = ctx.pngRepresentation(of: depth.cropped(to: depth.extent),
                                              format: .L8, colorSpace: gray) else { return nil }
        let name = "depth_\(UUID().uuidString).png"
        let url = capturesDir.appendingPathComponent(name)
        do { try png.write(to: url); return name } catch { return nil }
    }

    /// Reloads a saved depth PNG as a CIImage for re-processing.
    static func depthCIImage(named name: String) -> CIImage? {
        let url = capturesDir.appendingPathComponent(name)
        return CIImage(contentsOf: url)
    }

    /// Loads a stored capture as a display/working UIImage. RAW (DNG) masters
    /// are developed on demand via RAWDeveloper so every consumer (thumbnails,
    /// detail view, PDF) gets a neutral, gradeable image without special-casing.
    /// Non-RAW files load directly. Upright in both cases.
    static func image(named name: String) -> UIImage? {
        let url = capturesDir.appendingPathComponent(name)
        if isRAW(name) {
            return RAWDeveloper.developUIImage(at: url)
        }
        return UIImage(contentsOfFile: url.path)?.normalizedOrientation()
    }

    /// CIImage variant of `image(named:)` for the Core Image compositors
    /// (PDF / contact sheet). Develops RAW masters; loads others directly. The
    /// develop auto-neutralizes each frame's white balance (per-shot, automatic).
    static func workingCIImage(named name: String) -> CIImage? {
        let url = capturesDir.appendingPathComponent(name)
        if isRAW(name) {
            guard let data = try? Data(contentsOf: url) else { return nil }
            return RAWDeveloper.developCIImage(from: data)
        }
        guard let img = UIImage(contentsOfFile: url.path)?.normalizedOrientation() else { return nil }
        return CIImage(image: img)
    }

    static func url(for name: String) -> URL {
        capturesDir.appendingPathComponent(name)
    }

    /// Deletes a single stored file by relative name (no-op if missing/nil).
    static func deleteFile(named name: String?) {
        guard let name, !name.isEmpty else { return }
        try? FileManager.default.removeItem(at: capturesDir.appendingPathComponent(name))
    }

    /// Removes all backing files for a capture (original frame/clip, any
    /// processed output, and the depth map). Call before deleting the model row.
    static func deleteCapture(_ capture: Capture) {
        deleteFile(named: capture.originalFilename)
        deleteFile(named: capture.processedFilename)
        deleteFile(named: capture.proxyFilename)
        deleteFile(named: capture.depthMapFilename)
        deleteFile(named: capture.standInFilename)
        deleteFile(named: capture.sunOverlayFilename)
        deleteFile(named: capture.gradedFilename)
        deleteFile(named: capture.logFilename)
    }
}
