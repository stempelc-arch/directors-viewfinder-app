//
//  SkyFinderView.swift
//  DirectorsViewfinder
//
//  Full-screen Sky Finder: AR camera + controls.
//  Used both as a standalone tab and as a viewfinder overlay.
//
//  Controls:
//   • Sun / Moon toggle
//   • Date picker chip → sheet
//   • Time scrub wheel (drag = scrub through 24 hours)
//   • Azimuth / altitude / phase readout
//   • Dismiss button (when presented as overlay)
//

import SwiftUI
import CoreLocation

// MARK: - Full Sky Finder (standalone or overlay)

struct SkyFinderView: View {
    @StateObject private var manager = SkyFinderManager.shared
    @StateObject private var location = LocationProvider()
    @EnvironmentObject private var units: UnitsManager

    /// When non-nil shows a dismiss (X) button — used in viewfinder overlay mode.
    var onDismiss: (() -> Void)? = nil

    @State private var showDatePicker = false

    var body: some View {
        ZStack {
            // AR camera + celestial overlay
            SkyFinderARView(manager: manager)
                .ignoresSafeArea()

            // HUD
            VStack {
                topBar
                Spacer()
                if !manager.isAboveHorizon {
                    belowHorizonBanner
                }
                bottomControls
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 20)
        }
        .onAppear {
            location.start()
        }
        .onDisappear {
            location.stop()
        }
        .onChange(of: location.lastLocation) { _, loc in
            guard let loc else { return }
            manager.updateLocation(loc.coordinate.latitude,
                                   loc.coordinate.longitude)
        }
        .sheet(isPresented: $showDatePicker) {
            datePicker
        }
        .preferredColorScheme(.dark)
    }

    // MARK: - Top bar

    private var topBar: some View {
        HStack {
            if let dismiss = onDismiss {
                Button { dismiss() } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 28))
                        .foregroundStyle(.white.opacity(0.9))
                        .shadow(radius: 4)
                }
            }

            Spacer()

            // Sun / Moon toggle
            HStack(spacing: 0) {
                ForEach(SkyBody.allCases, id: \.self) { b in
                    Button { withAnimation { manager.body = b } } label: {
                        HStack(spacing: 5) {
                            Image(systemName: b.icon)
                            Text(b.rawValue)
                        }
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(manager.body == b ? .black : .white)
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(manager.body == b ? manager.body.color : .clear)
                        .clipShape(Capsule())
                    }
                }
            }
            .background(.ultraThinMaterial)
            .clipShape(Capsule())

            Spacer()

            // Position readout
            VStack(alignment: .trailing, spacing: 2) {
                Text(String(format: "%.0f° %@", manager.currentAzimuth, compassPoint(manager.currentAzimuth)))
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white)
                Text(String(format: "%.1f° alt", manager.currentAltitude))
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.6))
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(.ultraThinMaterial)
            .clipShape(RoundedRectangle(cornerRadius: 8))
        }
    }

    // MARK: - Below-horizon banner

    private var belowHorizonBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: manager.body == .sun ? "sun.haze.fill" : "moon.haze.fill")
            Text("\(manager.body.rawValue) is below the horizon — arrow shows direction")
        }
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(.white.opacity(0.8))
        .padding(.horizontal, 16).padding(.vertical, 8)
        .background(.ultraThinMaterial)
        .clipShape(Capsule())
    }

    // MARK: - Bottom controls

    private var bottomControls: some View {
        VStack(spacing: 10) {
            // Phase / illumination info
            phaseInfo

            // Date chip + time scrub wheel
            HStack(spacing: 12) {
                // Date chip
                Button { showDatePicker = true } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "calendar")
                            .font(.system(size: 11, weight: .semibold))
                        Text(manager.targetDate.formatted(.dateTime.day().month(.abbreviated).year()))
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .background(Color.dvAmber.opacity(0.25))
                    .clipShape(Capsule())
                }

                // Time scrub wheel
                TimeScrubWheel(date: $manager.targetDate)
            }
        }
        .padding(14)
        .background(.ultraThinMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    // MARK: - Phase info row

    private var phaseInfo: some View {
        HStack(spacing: 12) {
            // Current time
            Text(manager.targetDate.formatted(.dateTime.hour().minute()))
                .font(.system(size: 20, weight: .bold).monospacedDigit())
                .foregroundStyle(manager.body.color)

            Spacer()

            if manager.body == .moon, let moon = manager.moonData {
                HStack(spacing: 6) {
                    Image(systemName: moon.phaseIcon)
                        .foregroundStyle(SkyBody.moon.color)
                    Text(moon.phaseLabel)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white.opacity(0.8))
                    Text(String(format: "%.0f%%", moon.illumination * 100))
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.5))
                }
            } else if manager.body == .sun, let sun = manager.sunData {
                Text(sun.solarPhase.rawValue)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(SkyBody.sun.color.opacity(0.9))
            }
        }
    }

    // MARK: - Date picker sheet

    private var datePicker: some View {
        NavigationStack {
            DatePicker("Select Date",
                       selection: $manager.targetDate,
                       displayedComponents: [.date])
                .datePickerStyle(.graphical)
                .padding()
                .navigationTitle("Select Date")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { showDatePicker = false }
                    }
                }
        }
        .preferredColorScheme(.dark)
    }

    // MARK: - Helpers

    private func compassPoint(_ deg: Double) -> String {
        let dirs = ["N","NNE","NE","ENE","E","ESE","SE","SSE",
                    "S","SSW","SW","WSW","W","WNW","NW","NNW"]
        return dirs[max(0, min(Int((deg / 22.5).rounded()) % 16, 15))]
    }
}

// MARK: - Time scrub wheel

struct TimeScrubWheel: View {
    @Binding var date: Date

    /// Seconds per point dragged.
    private let sensitivity: Double = 120   // 2 min per pt → full day in ~720pt

    @GestureState private var dragStart: Date? = nil

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                // Track
                RoundedRectangle(cornerRadius: 4)
                    .fill(Color.white.opacity(0.08))

                // Filled portion — fraction of day
                let frac = CGFloat(dayFraction)
                RoundedRectangle(cornerRadius: 4)
                    .fill(Color.dvAmber.opacity(0.25))
                    .frame(width: max(8, frac * geo.size.width))

                // Tick marks
                Canvas { ctx, size in
                    for i in 0..<25 {
                        let x = CGFloat(i) / 24 * size.width
                        let major = i % 6 == 0
                        let h: CGFloat = major ? 14 : 6
                        ctx.stroke(Path { p in
                            p.move(to:    CGPoint(x: x, y: (size.height - h) / 2))
                            p.addLine(to: CGPoint(x: x, y: (size.height + h) / 2))
                        }, with: .color(.white.opacity(major ? 0.4 : 0.15)), lineWidth: major ? 1.5 : 0.8)
                    }
                }

                // Needle
                Rectangle()
                    .fill(Color.dvAmber)
                    .frame(width: 2)
                    .offset(x: CGFloat(dayFraction) * (geo.size.width - 2))
                    .animation(.easeOut(duration: 0.05), value: dayFraction)
            }
            .frame(height: 36)
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .gesture(
                DragGesture(minimumDistance: 1)
                    .updating($dragStart) { _, state, _ in
                        if state == nil { state = date }
                    }
                    .onChanged { value in
                        let base = dragStart ?? date
                        let deltaSeconds = value.translation.width * sensitivity
                        let newDate = base.addingTimeInterval(deltaSeconds)
                        // Clamp to same calendar day
                        let cal = Calendar.current
                        let startOfDay = cal.startOfDay(for: base)
                        let endOfDay   = startOfDay.addingTimeInterval(86399)
                        date = min(endOfDay, max(startOfDay, newDate))
                    }
            )
        }
        .frame(height: 36)
    }

    private var dayFraction: Double {
        let cal = Calendar.current
        let startOfDay = cal.startOfDay(for: date)
        return date.timeIntervalSince(startOfDay) / 86400
    }
}
