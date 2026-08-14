//
//  LocationProvider.swift
//  DirectorsViewfinder
//
//  Lightweight CLLocationManager wrapper: requests when-in-use access and keeps
//  the most recent coordinate so captures can be GPS-tagged.
//

import CoreLocation
import Combine
import UIKit

@MainActor
final class LocationProvider: NSObject, ObservableObject, CLLocationManagerDelegate {

    private let manager = CLLocationManager()

    /// Device orientation the last time we set a valid `headingOrientation`. Held so
    /// face-up/face-down/unknown don't reset the reference to portrait mid-shoot.
    private var lastValidHeadingOrientation: CLDeviceOrientation = .portrait

    /// Observer token for orientation-change notifications.
    private var orientationObserver: NSObjectProtocol?

    @Published var lastLocation: CLLocation?
    @Published var authorization: CLAuthorizationStatus = .notDetermined
    /// True-north compass heading in degrees (0–360). Nil until first heading update.
    @Published var headingDeg: Double? = nil

    /// True once the user has granted some form of location access.
    var isAuthorized: Bool {
        authorization == .authorizedWhenInUse || authorization == .authorizedAlways
    }

    /// Latest coordinate, if available.
    var coordinate: (lat: Double, lon: Double)? {
        guard let loc = lastLocation else { return nil }
        return (loc.coordinate.latitude, loc.coordinate.longitude)
    }

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
        authorization = manager.authorizationStatus
    }

    // MARK: - Heading orientation

    /// `CLHeading.trueHeading` is referenced to the top of the device in the
    /// orientation named by `manager.headingOrientation` (default `.portrait`).
    /// This viewfinder is landscape-locked, so with the portrait default the reported
    /// heading is the direction the phone's SHORT edge points — ~90° off from where the
    /// lens is actually aimed. Track the real device orientation so `trueHeading`
    /// projects onto the lens direction and the captured `headingDeg` is the true shot
    /// bearing (drives the report/gallery shadow-map cone).
    private func startTrackingOrientation() {
        if orientationObserver != nil {
            updateHeadingOrientation()
            return
        }
        UIDevice.current.beginGeneratingDeviceOrientationNotifications()
        updateHeadingOrientation()
        orientationObserver = NotificationCenter.default.addObserver(
            forName: UIDevice.orientationDidChangeNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.updateHeadingOrientation()
            }
        }
    }

    private func stopTrackingOrientation() {
        guard let orientationObserver else { return }
        NotificationCenter.default.removeObserver(orientationObserver)
        self.orientationObserver = nil
        UIDevice.current.endGeneratingDeviceOrientationNotifications()
    }

    private func startHeadingUpdates() {
        guard CLLocationManager.headingAvailable() else { return }
        startTrackingOrientation()
        manager.headingFilter = 1.0   // update every 1° change
        manager.startUpdatingHeading()
    }

    private func updateHeadingOrientation() {
        if let mapped = Self.headingOrientation(for: UIDevice.current.orientation) {
            lastValidHeadingOrientation = mapped
        }
        // Keep the last valid reference when the device is flat/unknown.
        manager.headingOrientation = lastValidHeadingOrientation
    }

    /// Maps a `UIDeviceOrientation` to the `CLDeviceOrientation` to use as the compass
    /// heading reference. Flat/unknown orientations return nil (caller keeps the last
    /// valid one). Static + `nonisolated` for testability.
    ///
    /// CoreLocation's heading reference uses the same physical orientation names as
    /// `UIDeviceOrientation`; unlike AVFoundation capture rotation, landscape left/right
    /// should NOT be inverted. Inverting them makes the heading 180° off.
    nonisolated static func headingOrientation(for device: UIDeviceOrientation) -> CLDeviceOrientation? {
        switch device {
        case .portrait:           return .portrait
        case .portraitUpsideDown: return .portraitUpsideDown
        case .landscapeLeft:      return .landscapeLeft
        case .landscapeRight:     return .landscapeRight
        default:                  return nil   // faceUp/faceDown/unknown
        }
    }

    /// Asks for permission (if needed) and begins receiving location + heading updates.
    func start() {
        switch manager.authorizationStatus {
        case .notDetermined:
            manager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse, .authorizedAlways:
            manager.startUpdatingLocation()
            startHeadingUpdates()
        default:
            break
        }
    }

    func stop() {
        manager.stopUpdatingLocation()
        manager.stopUpdatingHeading()
        stopTrackingOrientation()
    }

    // MARK: - CLLocationManagerDelegate

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in
            self.authorization = status
            if status == .authorizedWhenInUse || status == .authorizedAlways {
                manager.startUpdatingLocation()
                self.startHeadingUpdates()
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager,
                                     didUpdateHeading newHeading: CLHeading) {
        guard newHeading.headingAccuracy >= 0 else { return }  // negative = invalid
        let deg = newHeading.trueHeading >= 0 ? newHeading.trueHeading : newHeading.magneticHeading
        Task { @MainActor in self.headingDeg = deg }
    }

    nonisolated func locationManager(_ manager: CLLocationManager,
                                     didUpdateLocations locations: [CLLocation]) {
        guard let loc = locations.last else { return }
        Task { @MainActor in self.lastLocation = loc }
    }

    nonisolated func locationManager(_ manager: CLLocationManager,
                                     didFailWithError error: Error) {
        // Non-fatal: keep the last good fix; captures just won't update tagging.
    }
}
