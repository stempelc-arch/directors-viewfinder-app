//
//  ViewfinderCaptureIntent.swift
//  DirectorsViewfinder / CameraCaptureExtension
//
//  Shared between the app and the Locked Camera Capture Extension (both targets
//  include the CameraControlShared folder). Apple requires a CameraCaptureIntent
//  to be built into BOTH targets or the Camera Control launch doesn't discover it.
//
//  This file must stay self-contained — the locked extension can't see app code
//  or WidgetShared — so the App Group id + flag key live here as the single source
//  of truth (CameraControlLaunch.swift in the app references these constants).
//

import AppIntents
import Foundation

// MARK: - Shared constants

/// Constants shared by the intent (app + extension) and the app-side router.
/// Duplicating the App Group id here (vs SlateWidgetStore) is deliberate: the
/// locked extension target doesn't include WidgetShared.
enum CameraControlLaunchShared {
    static let appGroupID = "group.com.colby.DirectorsViewfinder"
    /// One-shot flag: "Camera Control launched us — open the viewfinder."
    static let launchRequestedKey = "cameraControl.launchRequested"
}

// MARK: - Camera capture intent

/// The system intent that makes Directors Viewfinder eligible for the iPhone 16
/// Camera Control button (Settings → Camera → Camera Control) and the Lock Screen
/// camera control. When the phone is UNLOCKED, pressing Camera Control launches
/// the app and runs this intent in the app process; `perform()` sets the one-shot
/// flag and RootView routes to the last project's viewfinder on activation.
struct ViewfinderCaptureIntent: CameraCaptureIntent {

    /// No per-launch configuration needed (we always open the last project's
    /// viewfinder), but CameraCaptureIntent requires a Codable context type.
    struct AppContext: Codable, Sendable {}

    static let title: LocalizedStringResource = "Open Directors Viewfinder"

    func perform() async throws -> some IntentResult {
        // App process (unlocked launch) can write the App Group; the locked
        // extension can't, but it never runs perform() — it presents its own UI.
        UserDefaults(suiteName: CameraControlLaunchShared.appGroupID)?
            .set(true, forKey: CameraControlLaunchShared.launchRequestedKey)
        return .result()
    }
}
