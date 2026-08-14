//
//  SkyFinderManager.swift
//  DirectorsViewfinder
//
//  Observable state for the Sky Finder AR feature.
//

import SwiftUI
import CoreLocation
import Combine

enum SkyBody: String, CaseIterable {
    case sun  = "Sun"
    case moon = "Moon"

    var icon: String {
        switch self {
        case .sun:  return "sun.max.fill"
        case .moon: return "moon.fill"
        }
    }

    var color: Color {
        switch self {
        case .sun:  return Color(red: 1.0, green: 0.85, blue: 0.2)
        case .moon: return Color(red: 0.85, green: 0.90, blue: 1.0)
        }
    }
}

final class SkyFinderManager: ObservableObject {

    static let shared = SkyFinderManager()

    // MARK: - Overlay visibility (persisted across sessions)

    /// Whether the sun/moon overlay stays visible on the main viewfinder.
    /// Toggled from SunTrackerHUD and the right-column icon button.
    @Published var overlayEnabled: Bool = UserDefaults.standard.bool(forKey: "skyFinder.overlayEnabled") {
        didSet { UserDefaults.standard.set(overlayEnabled, forKey: "skyFinder.overlayEnabled") }
    }

    // MARK: - Target body

    @Published var body: SkyBody = .sun

    // MARK: - Date / time

    /// The date+time being simulated.
    @Published var targetDate: Date = Date()

    // MARK: - Location (set from LocationProvider)

    @Published var latitude:  Double = 37.7749   // SF default until GPS arrives
    @Published var longitude: Double = -122.4194
    var hasLocation = false

    func updateLocation(_ lat: Double, _ lon: Double) {
        latitude = lat; longitude = lon; hasLocation = true
        refresh()
    }

    // MARK: - Computed positions (refreshed whenever date/body/location changes)

    @Published var sunData:  SunData?  = nil
    @Published var moonData: MoonData? = nil

    /// Live synchronous sun position — recomputed each time it's read so the
    /// overlay snaps to the scrub wheel instantly.  Fast pure math, no I/O.
    private var liveSunPos: (azimuth: Double, altitude: Double) {
        SolarCalculator.sunPosition(latitude: latitude, longitude: longitude, date: targetDate)
    }

    /// Live synchronous moon position — same idea as `liveSunPos`. Without this
    /// the moon's az/alt only updated via the debounced background `refresh()`,
    /// so scrubbing at NIGHT lagged behind the wheel while the sun (day) snapped.
    /// `MoonCalculator.moonPosition` is fast pure math, safe to call per read.
    private var liveMoonPos: (azimuth: Double, altitude: Double) {
        MoonCalculator.moonPosition(lat: latitude, lon: longitude, date: targetDate)
    }

    /// Azimuth of the currently selected body (degrees, true north = 0).
    var currentAzimuth: Double {
        switch body {
        case .sun:  return liveSunPos.azimuth
        case .moon: return liveMoonPos.azimuth
        }
    }

    /// Altitude of the currently selected body (degrees, + = above horizon).
    var currentAltitude: Double {
        switch body {
        case .sun:  return liveSunPos.altitude
        case .moon: return liveMoonPos.altitude
        }
    }

    var isAboveHorizon: Bool { currentAltitude > -0.5 }

    // MARK: - Refresh

    private var cancellables = Set<AnyCancellable>()

    init() {
        // Refresh full SunData whenever body or date changes.
        // Debounce is short (16ms ≈ 1 frame) to avoid flooding the bg thread
        // during scrubbing, while still keeping the phase label and sunrise/
        // sunset times nearly in sync with the live azimuth/altitude.
        Publishers.CombineLatest($body, $targetDate)
            .debounce(for: .milliseconds(16), scheduler: RunLoop.main)
            .sink { [weak self] _, _ in self?.refresh() }
            .store(in: &cancellables)
    }

    func refresh() {
        let lat = latitude, lon = longitude, date = targetDate
        DispatchQueue.global(qos: .userInitiated).async {
            let sun  = SolarCalculator.compute(latitude: lat, longitude: lon, date: date)
            let moon = MoonCalculator.compute(latitude: lat, longitude: lon, date: date)
            DispatchQueue.main.async {
                self.sunData  = sun
                self.moonData = moon
            }
        }
    }
}
