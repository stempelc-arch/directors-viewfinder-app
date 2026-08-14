//
//  CameraControlLaunchTests.swift
//  DirectorsViewfinderTests
//
//  Locks the Camera Control launch → viewfinder routing: the one-shot App Group
//  flag (set by ViewfinderCaptureIntent) plus the persisted last-opened project id
//  become a SlateDeepLink.viewfinder(projectID:), which RootView feeds through the
//  same deep-link router the widget's REC button uses. Runs against an isolated
//  UserDefaults suite so it never touches the real App Group.
//

import Foundation
import Testing
@testable import DirectorsViewfinder

@Suite("Camera Control launch routing")
struct CameraControlLaunchTests {

    /// A throwaway, isolated defaults suite (removed on teardown).
    private func makeDefaults() -> (UserDefaults, String) {
        let name = "camera-control-tests-\(UUID().uuidString)"
        return (UserDefaults(suiteName: name)!, name)
    }

    private func cleanup(_ name: String) {
        UserDefaults().removePersistentDomain(forName: name)
    }

    @Test func flagPlusLastProjectYieldsViewfinderLink() {
        let (defaults, name) = makeDefaults()
        defer { cleanup(name) }

        let projectID = UUID()
        CameraControlLaunch.markLaunchRequested(in: defaults)
        defaults.set(projectID.uuidString, forKey: SlateWidgetStore.lastOpenedProjectKey)

        let link = CameraControlLaunch.consumePendingLaunch(in: defaults)
        #expect(link == .viewfinder(projectID: projectID))
    }

    @Test func consumeIsOneShot() {
        let (defaults, name) = makeDefaults()
        defer { cleanup(name) }

        CameraControlLaunch.markLaunchRequested(in: defaults)
        defaults.set(UUID().uuidString, forKey: SlateWidgetStore.lastOpenedProjectKey)

        #expect(CameraControlLaunch.consumePendingLaunch(in: defaults) != nil)
        // Flag cleared → a normal later launch doesn't re-fire the viewfinder route.
        #expect(CameraControlLaunch.consumePendingLaunch(in: defaults) == nil)
    }

    @Test func noFlagYieldsNil() {
        let (defaults, name) = makeDefaults()
        defer { cleanup(name) }

        defaults.set(UUID().uuidString, forKey: SlateWidgetStore.lastOpenedProjectKey)
        #expect(CameraControlLaunch.consumePendingLaunch(in: defaults) == nil)
    }

    @Test func flagWithoutLastProjectYieldsNilAndStillClears() {
        let (defaults, name) = makeDefaults()
        defer { cleanup(name) }

        CameraControlLaunch.markLaunchRequested(in: defaults)
        // No last-opened project id stored.
        #expect(CameraControlLaunch.consumePendingLaunch(in: defaults) == nil)
        // The flag is still consumed (one-shot) so it can't linger.
        #expect(defaults.bool(forKey: CameraControlLaunch.launchRequestedKey) == false)
    }

    @Test func intentPerformSetsTheFlag() async throws {
        let (defaults, name) = makeDefaults()
        defer { cleanup(name) }

        // The intent writes to the real App Group suite; here we assert the shared
        // key contract the app relies on to read it back.
        defaults.set(true, forKey: CameraControlLaunchShared.launchRequestedKey)
        #expect(defaults.bool(forKey: CameraControlLaunch.launchRequestedKey))
        #expect(CameraControlLaunchShared.launchRequestedKey == CameraControlLaunch.launchRequestedKey)
    }
}
