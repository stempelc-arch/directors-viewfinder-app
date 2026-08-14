//
//  UnitsManager.swift
//  DirectorsViewfinder
//
//  Reads the "units_system" preference from iOS Settings and exposes
//  formatting helpers used throughout the app.
//
//  Usage:
//    @EnvironmentObject var units: UnitsManager
//    Text(units.formatDistance(1.5))   // "1.50m" or "4.9ft"
//    Text(units.formatWeight(1.2))     // "1.2kg" or "2.6lb"
//

import Foundation
import Combine
import UIKit

final class UnitsManager: ObservableObject {

    static let shared = UnitsManager()

    private let key = "units_system"

    @Published private(set) var isMetric: Bool = true

    private var cancellable: AnyCancellable?

    init() {
        // Register default so first-launch reads imperial
        UserDefaults.standard.register(defaults: [key: "imperial"])
        isMetric = UserDefaults.standard.string(forKey: key) == "metric"

        // Re-read whenever app comes to foreground (user may have changed Settings)
        cancellable = NotificationCenter.default
            .publisher(for: UIApplication.willEnterForegroundNotification)
            .sink { [weak self] _ in self?.refresh() }
    }

    func refresh() {
        isMetric = UserDefaults.standard.string(forKey: key) == "metric"
    }

    // MARK: - Formatters

    /// Distance: metres → "1.50m" or feet → "4.9ft"
    func formatDistance(_ metres: Double, decimals: Int = 2) -> String {
        if isMetric {
            return String(format: "%.\(decimals)fm", metres)
        } else {
            let feet = metres * 3.28084
            return String(format: "%.1fft", feet)
        }
    }

    /// Short distance label for close-focus (e.g. "0.30m / 1.0ft")
    func formatCloseFocus(metres: Double) -> String {
        if isMetric {
            return String(format: "%.2fm", metres)
        } else {
            let feet = metres * 3.28084
            return String(format: "%.1fft", feet)
        }
    }

    /// Weight: kg → "1.2kg" or lb → "2.6lb"
    func formatWeight(_ kg: Double) -> String {
        if isMetric {
            return String(format: "%.1fkg", kg)
        } else {
            return String(format: "%.1flb", kg * 2.20462)
        }
    }

    /// Physical length (lens barrel etc.): mm → "120mm" or inches → "4.7\""
    func formatLength(_ mm: Double) -> String {
        if isMetric {
            return String(format: "%.0fmm", mm)
        } else {
            return String(format: "%.1f\"", mm / 25.4)
        }
    }

    /// Front diameter / filter size
    func formatDiameter(_ mm: Double) -> String {
        if isMetric {
            return String(format: "%.0fmm", mm)
        } else {
            return String(format: "%.1f\"", mm / 25.4)
        }
    }

    /// Image circle (always shown in mm — industry standard)
    func formatImageCircle(_ mm: Double) -> String {
        String(format: "⌀ %.1fmm", mm)
    }

    /// DOF distances
    func formatDOFDistance(_ metres: Double) -> String {
        formatDistance(metres, decimals: 1)
    }

    /// Units label for distance
    var distanceUnit: String { isMetric ? "m" : "ft" }
    var weightUnit:   String { isMetric ? "kg" : "lb" }
    var lengthUnit:   String { isMetric ? "mm" : "in" }
}
