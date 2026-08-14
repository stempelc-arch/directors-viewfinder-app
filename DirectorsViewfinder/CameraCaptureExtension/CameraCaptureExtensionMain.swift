//
//  CameraCaptureExtensionMain.swift
//  CameraCaptureExtension
//
//  Locked Camera Capture Extension. Its mere presence makes Directors Viewfinder
//  eligible for the iPhone 16 Camera Control button (Settings → Camera → Camera
//  Control) and the Lock Screen camera control. This process only runs when the
//  phone is LOCKED — an unlocked Camera Control press launches the main app and
//  runs `ViewfinderCaptureIntent` there instead (see CameraControlLaunch.swift).
//
//  The locked sandbox has NO network and NO App Group access, so this is a
//  deliberately minimal capture: a live preview + shutter that writes stills into
//  the session's content URL. The main app ingests them after unlock via
//  LockedCameraCaptureManager.sessionContentUpdates (a future enhancement; the
//  owner's primary goal is the unlocked launch route).
//

import Foundation
import LockedCameraCapture
import SwiftUI

@main
struct CameraCaptureExtensionMain: LockedCameraCaptureExtension {
    var body: some LockedCameraCaptureExtensionScene {
        LockedCameraCaptureUIScene { session in
            // scenePhase isn't driven to .active inside the locked scene, so the
            // capture controller starts its session on appear regardless.
            LockedCaptureView(session: session)
        }
    }
}
