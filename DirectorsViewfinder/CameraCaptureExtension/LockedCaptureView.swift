//
//  LockedCaptureView.swift
//  CameraCaptureExtension
//
//  Minimal locked-screen capture UI: a full-bleed live preview + a shutter, plus
//  the hardware Camera Control / shutter button wired through AVCaptureEventInteraction.
//  Stills are written into `session.sessionContentURL`. Intentionally tiny — the
//  locked sandbox can't reach SwiftData, the App Group, or the LUT pipeline.
//

import AVFoundation
import AVKit
import LockedCameraCapture
import SwiftUI
import UIKit

struct LockedCaptureView: View {
    let session: LockedCameraCaptureSession

    @StateObject private var camera = LockedCaptureController()

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            CameraPreview(session: camera.captureSession) {
                camera.capturePhoto()
            }
            .ignoresSafeArea()

            VStack {
                Spacer()
                // On-screen shutter mirrors the hardware button.
                Button(action: camera.capturePhoto) {
                    ZStack {
                        Circle().stroke(.white, lineWidth: 4).frame(width: 74, height: 74)
                        Circle().fill(.white).frame(width: 60, height: 60)
                    }
                }
                .accessibilityLabel("Capture")
                .padding(.bottom, 40)
                .disabled(!camera.isReady)
            }
        }
        .task {
            camera.contentURL = session.sessionContentURL
            await camera.start()
        }
        .onDisappear { camera.stop() }
    }
}

// MARK: - Capture controller

/// A compact AVFoundation still-capture pipeline for the locked extension.
@MainActor
final class LockedCaptureController: NSObject, ObservableObject {
    let captureSession = AVCaptureSession()
    private let photoOutput = AVCapturePhotoOutput()
    private let queue = DispatchQueue(label: "locked-capture.session")

    @Published private(set) var isReady = false

    /// Directory the locked scene grants us write access to.
    var contentURL: URL?

    func start() async {
        guard await requestAccess() else { return }
        configureIfNeeded()
        queue.async { [captureSession] in
            if !captureSession.isRunning { captureSession.startRunning() }
        }
    }

    func stop() {
        queue.async { [captureSession] in
            if captureSession.isRunning { captureSession.stopRunning() }
        }
    }

    func capturePhoto() {
        guard isReady else { return }
        let settings = AVCapturePhotoSettings()
        photoOutput.capturePhoto(with: settings, delegate: self)
    }

    private func requestAccess() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .video)
        default: return false
        }
    }

    private func configureIfNeeded() {
        guard captureSession.inputs.isEmpty else { return }
        captureSession.beginConfiguration()
        captureSession.sessionPreset = .photo
        if let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
           let input = try? AVCaptureDeviceInput(device: device),
           captureSession.canAddInput(input) {
            captureSession.addInput(input)
        }
        if captureSession.canAddOutput(photoOutput) {
            captureSession.addOutput(photoOutput)
        }
        captureSession.commitConfiguration()
        isReady = !captureSession.inputs.isEmpty
    }
}

extension LockedCaptureController: AVCapturePhotoCaptureDelegate {
    nonisolated func photoOutput(_ output: AVCapturePhotoOutput,
                                 didFinishProcessingPhoto photo: AVCapturePhoto,
                                 error: Error?) {
        guard error == nil, let data = photo.fileDataRepresentation() else { return }
        Task { @MainActor in
            guard let dir = contentURL else { return }
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let url = dir.appendingPathComponent("capture-\(UUID().uuidString).jpg")
            try? data.write(to: url, options: .atomic)
        }
    }
}

// MARK: - Preview

/// UIView-backed AVCaptureVideoPreviewLayer. Also hosts an AVCaptureEventInteraction
/// so the hardware Camera Control / volume shutter triggers a capture — Apple kills
/// a locked capture extension that ignores the hardware button within ~10s.
struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    let onHardwareShutter: () -> Void

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.videoPreviewLayer.session = session
        view.videoPreviewLayer.videoGravity = .resizeAspectFill
        let interaction = AVCaptureEventInteraction { event in
            if event.phase == .ended { onHardwareShutter() }
        }
        view.addInteraction(interaction)
        return view
    }

    func updateUIView(_ uiView: PreviewView, context: Context) {}

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var videoPreviewLayer: AVCaptureVideoPreviewLayer {
            layer as! AVCaptureVideoPreviewLayer
        }
    }
}
