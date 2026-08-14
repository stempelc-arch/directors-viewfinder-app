//
//  SunHUDView.swift
//  DirectorsViewfinder
//
//  Live sun HUD for the viewfinder screen.
//  Shows a compact glassy pill (phase icon + name + altitude + time-to-event)
//  that refreshes every 60 seconds. Tapping it opens the full SunPanelSheet.
//
//  Usage:
//    SunHUDView(latitude: lat, longitude: lon)
//
//  The view owns its own Timer and SunData state so it is fully self-contained.
//

import SwiftUI

// MARK: - Pill

struct SunHUDView: View {
    let latitude: Double
    let longitude: Double

    @State private var sunData: SunData? = nil
    @State private var showPanel = false

    // Refresh every 60 seconds while the view is visible.
    private let timer = Timer.publish(every: 60, on: .main, in: .common).autoconnect()

    var body: some View {
        Button { showPanel = true } label: {
            pill
        }
        .buttonStyle(.plain)
        .onAppear { refresh() }
        .onReceive(timer) { _ in refresh() }
        .sheet(isPresented: $showPanel) {
            if let sun = sunData {
                SunPanelSheet(sun: sun)
            }
        }
    }

    // MARK: - Pill layout

    @ViewBuilder
    private var pill: some View {
        if let sun = sunData {
            HStack(spacing: 6) {
                Image(systemName: sun.solarPhase.icon)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(phaseColor(sun.solarPhase))

                VStack(alignment: .leading, spacing: 1) {
                    Text(sun.solarPhase.rawValue)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(phaseColor(sun.solarPhase))
                    HStack(spacing: 4) {
                        Text(String(format: "%.0f°", sun.altitude))
                            .font(.system(size: 9).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.7))
                        if let countdown = timeCountdown(sun) {
                            Text(countdown)
                                .font(.system(size: 9).monospacedDigit())
                                .foregroundStyle(.white.opacity(0.55))
                        }
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.ultraThinMaterial)
            .clipShape(Capsule())
        } else {
            // Loading state — just show a sun icon
            Image(systemName: "sun.horizon")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.white.opacity(0.4))
                .frame(width: 32, height: 32)
                .background(.ultraThinMaterial)
                .clipShape(Circle())
        }
    }

    // MARK: - Helpers

    private func refresh() {
        let lat = latitude, lon = longitude
        Task.detached(priority: .utility) {
            let sun = SolarCalculator.compute(latitude: lat, longitude: lon, date: Date())
            await MainActor.run { sunData = sun }
        }
    }

    /// Returns a short string like "↓ 42m" (to sunset) or "↑ 12m" (to sunrise).
    private func timeCountdown(_ sun: SunData) -> String? {
        let now = Date()
        if let set = sun.sunsetTime, set > now {
            let mins = Int(set.timeIntervalSince(now) / 60)
            if mins <= 120 { return "↓ \(mins)m" }
        }
        if let rise = sun.sunriseTime, rise > now {
            let mins = Int(rise.timeIntervalSince(now) / 60)
            if mins <= 120 { return "↑ \(mins)m" }
        }
        return nil
    }

    private func phaseColor(_ phase: SolarPhase) -> Color {
        switch phase {
        case .goldenHour:         return Color(hue: 0.09, saturation: 0.9, brightness: 0.95)
        case .blueHour:           return Color(hue: 0.60, saturation: 0.7, brightness: 0.85)
        case .civilTwilight:      return Color(hue: 0.55, saturation: 0.5, brightness: 0.80)
        case .nauticalTwilight:   return Color(hue: 0.65, saturation: 0.5, brightness: 0.70)
        case .astronomicalTwilight: return Color(hue: 0.70, saturation: 0.4, brightness: 0.60)
        case .night:              return Color(white: 0.55)
        case .day:                return Color(white: 0.90)
        }
    }
}

// MARK: - Full panel sheet

struct SunPanelSheet: View {
    let sun: SunData
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                SunVisualizationView(sun: sun, captureDate: Date())
                    .padding()
            }
            .navigationTitle("Sun Position")
            .navigationBarTitleDisplayMode(.inline)
            .preferredColorScheme(.dark)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
