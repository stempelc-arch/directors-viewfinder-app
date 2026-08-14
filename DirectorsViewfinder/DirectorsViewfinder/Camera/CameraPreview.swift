//
//  CameraPreview.swift
//  DirectorsViewfinder
//
//  UIViewRepresentable bridge that hosts an AVCaptureVideoPreviewLayer.
//
//  Rotation handling
//  ─────────────────
//  The preview layer must match the INTERFACE orientation of the window it lives
//  in — not the physical device orientation. The viewfinder is landscape-locked,
//  so at launch (phone still held portrait from tapping the icon) the device
//  orientation disagrees with the window; keying the video rotation off UIDevice
//  made the feed flip through wrong angles until the user physically rotated.
//  Reading the window scene's interfaceOrientation is valid immediately at launch
//  and only changes when the UI actually rotates.
//
//  Device-orientation notifications are still observed for one reason: a 180°
//  landscapeLeft ↔ landscapeRight interface flip does not change the view's
//  bounds, so layoutSubviews never fires for it. The notification re-reads the
//  interface orientation on the next runloop tick (after UIKit has rotated).
//

import AVFoundation
import SwiftUI

struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession

    func makeUIView(context: Context) -> PreviewUIView {
        let view = PreviewUIView()
        view.videoPreviewLayer.session      = session
        view.videoPreviewLayer.videoGravity = .resizeAspectFill

        UIDevice.current.beginGeneratingDeviceOrientationNotifications()
        NotificationCenter.default.addObserver(
            view,
            selector: #selector(PreviewUIView.orientationDidChange),
            name: UIDevice.orientationDidChangeNotification,
            object: nil
        )
        return view
    }

    func updateUIView(_ uiView: PreviewUIView, context: Context) {
        uiView.setNeedsLayout()
    }

    final class PreviewUIView: UIView {

        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }

        var videoPreviewLayer: AVCaptureVideoPreviewLayer {
            layer as! AVCaptureVideoPreviewLayer
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            videoPreviewLayer.frame = bounds
            updateRotation()
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            // First layout can run before the view is in a window; re-read the
            // orientation once the real window scene is available.
            if window != nil { updateRotation() }
        }

        @objc func orientationDidChange() {
            // The device notification fires BEFORE UIKit rotates the interface.
            // Defer one runloop tick so interfaceOrientation is already updated.
            DispatchQueue.main.async { [weak self] in self?.updateRotation() }
        }

        private func updateRotation() {
            guard let connection = videoPreviewLayer.connection,
                  connection.isVideoRotationAngleSupported(interfaceRotationAngle)
            else { return }
            connection.videoRotationAngle = interfaceRotationAngle
        }

        /// Rotation angle for the active window scene's interface orientation.
        /// Note the left/right inversion: UI landscapeLeft is DEVICE landscapeRight.
        private var interfaceRotationAngle: CGFloat {
            let orientation = (window?.windowScene
                ?? UIApplication.shared.connectedScenes
                    .compactMap { $0 as? UIWindowScene }
                    .first { $0.activationState == .foregroundActive })?
                .interfaceOrientation
            switch orientation {
            case .portrait:           return 90
            case .portraitUpsideDown: return 270
            case .landscapeLeft:      return 180
            case .landscapeRight:     return 0
            default:                  return 90
            }
        }
    }
}
