//
//  SignalDiagnosticView.swift
//  DirectorsViewfinder
//
//  Verifies the live feed is REAL Apple Log — the assumption the whole LUT pipeline
//  rests on. If Apple Log isn't actually engaged (or is mis-normalized), every LUT
//  lands wrong (contrasty / crushed / "doesn't look log"), and no LUT tweak can fix it.
//  This reads the actual signal on-device so we can confirm or rule that out.
//

import SwiftUI

struct SignalDiagnosticView: View {
    @ObservedObject var camera: CameraManager
    /// The per-frame center-patch code value now lives on `camera.monitor`; observe it
    /// so the live read refreshes (the parent no longer fires on per-frame updates).
    @ObservedObject var monitor: LiveMonitor
    @Environment(\.dismiss) private var dismiss

    init(camera: CameraManager) {
        self.camera = camera
        self._monitor = ObservedObject(wrappedValue: camera.monitor)
    }

    /// Rec.709 luma of an RGB code triplet.
    private func luma(_ c: SIMD3<Float>) -> Float { 0.2126*c.x + 0.7152*c.y + 0.0722*c.z }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    statusRow("Apple Log engaged",
                              camera.isAppleLogActive ? "YES" : "NO — FALLBACK",
                              ok: camera.isAppleLogActive)
                    statusRow("Pixel format", camera.signalFormatText, ok: camera.isAppleLogActive)
                } header: {
                    Text("Sensor signal")
                } footer: {
                    Text(camera.isAppleLogActive
                         ? "The feed is tagged Apple Log. Confirm the code values below land where Apple Log says they should."
                         : "Apple Log is NOT active — the pipeline is receiving display-referred video and treating it as log. This alone explains a contrasty / not-log look.")
                }

                Section {
                    let c = monitor.liveCenterCode
                    HStack(spacing: 14) {
                        RoundedRectangle(cornerRadius: 8)
                            .fill(Color(red: Double(c.x), green: Double(c.y), blue: Double(c.z)))
                            .frame(width: 52, height: 52)
                            .overlay(RoundedRectangle(cornerRadius: 8).stroke(.secondary.opacity(0.4)))
                        VStack(alignment: .leading, spacing: 3) {
                            Text(String(format: "R %.3f   G %.3f   B %.3f", c.x, c.y, c.z))
                                .font(.callout.monospacedDigit())
                            Text(String(format: "luma %.3f  →  %.2f linear", luma(c),
                                        AppleLogTransfer.decode(luma(c))))
                                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Text("Center patch · raw code value")
                } footer: {
                    Text("Aim the CENTER at an 18% gray card (or any neutral mid-tone). Real Apple Log "
                       + "reads ≈ 0.49 (→ 0.18 linear). If it reads much higher/contrasty, or R/G/B "
                       + "diverge on a neutral surface, the feed isn't clean Apple Log.")
                }

                Section("Apple Log reference points") {
                    refRow("Black (0%)", "≈ 0.000")
                    refRow("18% gray", "≈ 0.489")
                    refRow("90% white", "≈ 0.682")
                    refRow("Peak (~12 stops)", "1.000")
                }
            }
            .navigationTitle("Signal Check")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .preferredColorScheme(.dark)
        .presentationDetents([.medium, .large])
        .onAppear { camera.signalProbeWanted = true }
        .onDisappear { camera.signalProbeWanted = false }
    }

    private func statusRow(_ label: String, _ value: String, ok: Bool) -> some View {
        HStack {
            Text(label)
            Spacer()
            Text(value).foregroundStyle(ok ? .green : .orange)
                .font(.callout.weight(.semibold))
        }
    }
    private func refRow(_ label: String, _ value: String) -> some View {
        HStack { Text(label).foregroundStyle(.secondary); Spacer()
            Text(value).font(.callout.monospacedDigit()) }
    }
}
