//
//  LiDARFocusMeasurer.swift
//  DirectorsViewfinder
//
//  Measures real-world focus distance via AVCapturePhotoOutput depth data.
//  Long-press triggers a silent depth capture; the measured distance updates
//  the cinema focus distance without touching the live preview session.
//

import AVFoundation
import CoreImage

@MainActor
final class LiDARFocusMeasurer: NSObject, ObservableObject {

    /// Most recently measured distance in metres.
    @Published var measuredDistanceM: Double? = nil

    /// True on devices with LiDAR scanner.
    static let isLiDARAvailable: Bool = {
        AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInLiDARDepthCamera],
            mediaType: .video, position: .back
        ).devices.isEmpty == false
    }()

    // Injected by the view — we read depth from the photo output
    nonisolated(unsafe) weak var photoOutput: AVCapturePhotoOutput?
    private var completion: ((Double?) -> Void)?

    // MARK: - Measure at point

    /// Captures a depth snapshot and samples depth at `screenPoint`.
    /// Calls `completion` on main thread with distance in metres or nil.
    func measureDepth(at screenPoint: CGPoint,
                      viewSize: CGSize,
                      completion: @escaping (Double?) -> Void) {
        guard let output = photoOutput,
              output.isDepthDataDeliverySupported else {
            // No depth available — return nil so caller falls back to manual
            completion(nil)
            return
        }
        self.completion = completion
        self.pendingPoint = screenPoint
        self.pendingViewSize = viewSize

        let settings = AVCapturePhotoSettings()
        settings.isDepthDataDeliveryEnabled = true
        output.capturePhoto(with: settings, delegate: self)
    }

    nonisolated(unsafe) private var pendingPoint   = CGPoint.zero
    nonisolated(unsafe) private var pendingViewSize = CGSize.zero

    nonisolated static func depthPixel(for screenPoint: CGPoint,
                                       viewSize: CGSize,
                                       depthSize: CGSize) -> (x: Int, y: Int)? {
        guard viewSize.width > 0, viewSize.height > 0,
              depthSize.width > 0, depthSize.height > 0 else { return nil }

        let point: CGPoint
        let view: CGSize
        if viewSize.width < viewSize.height {
            point = CGPoint(x: screenPoint.y, y: viewSize.width - screenPoint.x)
            view = CGSize(width: viewSize.height, height: viewSize.width)
        } else {
            point = screenPoint
            view = viewSize
        }

        // Match AVCaptureVideoPreviewLayer.resizeAspectFill. Wide cinema crops
        // show only the middle strip of the depth/photo image, so a naive
        // point/view ratio samples the wrong depth row.
        let scale = max(view.width / depthSize.width, view.height / depthSize.height)
        let drawn = CGSize(width: depthSize.width * scale, height: depthSize.height * scale)
        let origin = CGPoint(x: (view.width - drawn.width) * 0.5,
                             y: (view.height - drawn.height) * 0.5)

        let imageX = (point.x - origin.x) / scale
        let imageY = (point.y - origin.y) / scale
        let px = Int(imageX.rounded(.down))
        let py = Int(imageY.rounded(.down))

        return (x: max(0, min(px, Int(depthSize.width) - 1)),
                y: max(0, min(py, Int(depthSize.height) - 1)))
    }
}

// MARK: - Photo delegate

extension LiDARFocusMeasurer: AVCapturePhotoCaptureDelegate {
    nonisolated func photoOutput(_ output: AVCapturePhotoOutput,
                                 didFinishProcessingPhoto photo: AVCapturePhoto,
                                 error: Error?) {
        guard error == nil,
              let depthData = photo.depthData?.converting(
                toDepthDataType: kCVPixelFormatType_DepthFloat32),
              !depthData.isDepthDataFiltered == false || true  // accept both
        else {
            Task { @MainActor in
                self.measuredDistanceM = nil
                self.completion?(nil)
                self.completion = nil
            }
            return
        }

        let buf   = depthData.depthDataMap
        let point = pendingPoint
        let size  = pendingViewSize

        let depthW = CVPixelBufferGetWidth(buf)
        let depthH = CVPixelBufferGetHeight(buf)

        guard let pixel = Self.depthPixel(for: point,
                                          viewSize: size,
                                          depthSize: CGSize(width: depthW, height: depthH)) else {
            Task { @MainActor in
                self.measuredDistanceM = nil
                self.completion?(nil)
                self.completion = nil
            }
            return
        }

        CVPixelBufferLockBaseAddress(buf, .readOnly)
        let stride = CVPixelBufferGetBytesPerRow(buf) / MemoryLayout<Float32>.size
        let base = CVPixelBufferGetBaseAddress(buf)?
            .assumingMemoryBound(to: Float32.self)
        var samples: [Float32] = []
        if let base {
            for y in max(0, pixel.y - 2)...min(depthH - 1, pixel.y + 2) {
                for x in max(0, pixel.x - 2)...min(depthW - 1, pixel.x + 2) {
                    let value = base[y * stride + x]
                    if value.isFinite, value > 0.1, value < 50.0 {
                        samples.append(value)
                    }
                }
            }
        }
        CVPixelBufferUnlockBaseAddress(buf, .readOnly)

        samples.sort()
        let distance: Double? = samples.isEmpty ? nil : Double(samples[samples.count / 2])

        Task { @MainActor in
            self.measuredDistanceM = distance
            self.completion?(distance)
            self.completion = nil
        }
    }
}
