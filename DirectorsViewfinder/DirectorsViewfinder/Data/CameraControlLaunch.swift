//
//  CameraControlLaunch.swift
//  DirectorsViewfinder
//
//  Camera Control button launch → open the viewfinder in the last-opened project.
//
//  When the iPhone 16 Camera Control button launches the app while UNLOCKED, iOS
//  runs the shared `ViewfinderCaptureIntent` (CameraControlShared/) in the app
//  process. That intent sets a one-shot flag in the App Group. On the next active
//  appearance RootView calls `consumePendingLaunch()`, which turns the flag +
//  the already-persisted last-opened project id into a
//  `SlateDeepLink.viewfinder(projectID:)` and routes it through the SAME
//  `SlateDeepLinkRouter` the Slate widget's REC button uses — so the destination
//  is pure reuse (see SlateWidgetBridge.swift). The flag is one-shot so a normal
//  later launch is unaffected.
//

import Foundation

enum CameraControlLaunch {

    /// App Group UserDefaults key holding the one-shot "launched via Camera
    /// Control, open the viewfinder" request. Cleared as soon as it's consumed.
    /// Defined in the shared intent file so app + intent can't drift.
    static let launchRequestedKey = CameraControlLaunchShared.launchRequestedKey

    /// The App Group suite the app + intent share (nil only if provisioning is
    /// missing the group). Injectable so tests never touch the real suite.
    static var defaultDefaults: UserDefaults? {
        UserDefaults(suiteName: CameraControlLaunchShared.appGroupID)
    }

    /// Records that Camera Control asked to open the viewfinder. Called by
    /// `ViewfinderCaptureIntent.perform()` in the app process.
    static func markLaunchRequested(in defaults: UserDefaults? = defaultDefaults) {
        defaults?.set(true, forKey: launchRequestedKey)
    }

    /// If a Camera Control launch is pending, clears the flag (one-shot) and
    /// returns the deep link to the viewfinder of the last-opened project.
    /// Returns nil when no launch is pending or no project has been opened yet.
    static func consumePendingLaunch(in defaults: UserDefaults? = defaultDefaults) -> SlateDeepLink? {
        guard let defaults, defaults.bool(forKey: launchRequestedKey) else { return nil }
        // One-shot: clear immediately so a normal relaunch doesn't re-fire.
        defaults.removeObject(forKey: launchRequestedKey)

        guard let idString = defaults.string(forKey: SlateWidgetStore.lastOpenedProjectKey),
              let projectID = UUID(uuidString: idString)
        else { return nil }
        return .viewfinder(projectID: projectID)
    }
}
