//
//  SlateView.swift
//  DirectorsViewfinder
//
//  Digital camera slate — production info attached to every capture.
//  `SlateData` persists Production / Director / DP for project-less captures;
//  `SlateChipSheet` is the pre-capture slate editor opened from the
//  viewfinder's drawer chip.
//

import SwiftUI

// MARK: - SlateData

/// Shared slate state. Persisted to UserDefaults so it survives app restarts.
/// Inject as @StateObject at the viewfinder level and pass down as @ObservedObject.
final class SlateData: ObservableObject {

    @Published var production: String = "" {
        didSet { UserDefaults.standard.set(production, forKey: "slate.production") }
    }
    @Published var director: String = "" {
        didSet { UserDefaults.standard.set(director, forKey: "slate.director") }
    }
    @Published var dp: String = "" {
        didSet { UserDefaults.standard.set(dp, forKey: "slate.dp") }
    }

    init() {
        production = UserDefaults.standard.string(forKey: "slate.production") ?? ""
        director   = UserDefaults.standard.string(forKey: "slate.director")   ?? ""
        dp         = UserDefaults.standard.string(forKey: "slate.dp")         ?? ""
    }

    /// True when every field is blank — used to show the reminder badge.
    var isEmpty: Bool {
        production.trimmingCharacters(in: .whitespaces).isEmpty &&
        director.trimmingCharacters(in: .whitespaces).isEmpty &&
        dp.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// True when at least one field has content — badge clears.
    var isPartiallyFilled: Bool { !isEmpty }

    func clear() {
        production = ""
        director   = ""
        dp         = ""
    }
}

// MARK: - SlateChipSheet
// Opened from the drawer chip. Visually matches the Review screen's slate
// (shared SlateCard components) and is condensed to fit the short landscape
// sheet without scrolling. Scene / Shot are ephemeral — not persisted between
// sessions. Production / Director / DP are deliberately NOT shown here —
// Project Settings (project mode) and the retired free-slate flow own those.

struct SlateChipSheet: View {
    // Ephemeral
    @Binding var scene: String
    @Binding var shot: String
    // Per-shot slate fields — persisted onto every Capture (same options as
    // Review / gallery detail / iPad companion).
    @Binding var intExt: String
    @Binding var dayNight: String
    /// Sun-finder-derived TIME value. Shown (and saved) when the user hasn't
    /// explicitly picked one; empty when the sun finder is off / no GPS.
    var autoDayNight: String = ""
    /// Camera movement for the next shot (`CameraMovement` raw value, "" = none).
    @Binding var movement: String
    // Location — project mode only. nil binding hides the picker (gallery mode).
    var locationBinding: Binding<String>? = nil
    var locationOptions: [String] = []
    var onAddLocation: (String) -> Void = { _ in }
    // Stepper callbacks
    var onAdvanceScene:   () -> Void = {}
    var onDecrementScene: () -> Void = {}
    var onAdvanceShot:    () -> Void = {}
    var onDecrementShot:  () -> Void = {}
    /// Called when the user taps Done — signals verification complete
    var onVerified: () -> Void = {}

    @Environment(\.dismiss) private var dismiss

    @State private var showAddLocation = false
    @State private var newLocationText = ""

    /// The value a capture actually records for a slate field with an auto
    /// fallback: an explicit user pick always wins; otherwise the derived
    /// (sun-finder) value. Pure — shared by the sheet display and the
    /// viewfinder save path so what you see is what gets stamped.
    static func effectiveDayNight(selected: String, auto: String) -> String {
        selected.isEmpty ? auto : selected
    }

    /// TIME is tracking the sun finder (no explicit pick, auto available).
    private var timeIsAuto: Bool { dayNight.isEmpty && !autoDayNight.isEmpty }

    var body: some View {
        VStack(spacing: 0) {
            // Compact header instead of a nav bar — saves ~50pt so the whole
            // slate fits the short landscape sheet without scrolling.
            HStack(spacing: 16) {
                Text("Slate")
                    .font(.headline)
                    .foregroundStyle(.white)
                if !scene.isEmpty || !shot.isEmpty {
                    Button {
                        scene = ""; shot = ""
                        onVerified()
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    } label: {
                        Text("Clear Scene & Shot")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.4))
                    }
                }
                Spacer()
                Button("Done") { onVerified(); dismiss() }
                    .font(.headline)
                    .foregroundStyle(Color.dvAmber)
            }
            .padding(.horizontal, 20)
            .padding(.top, 14)
            .padding(.bottom, 10)

            // ScrollView is a safety net for very short screens — the card is
            // condensed enough to fit without scrolling on current iPhones.
            ScrollView {
                SlateCard {
                    // SCENE | SHOT — the big clapper digits, with −/+ steppers.
                    HStack(alignment: .bottom, spacing: 12) {
                        SlateStepperDigitField(label: "SCENE", text: $scene, placeholder: "1",
                                               keyboard: .numbersAndPunctuation,
                                               onIncrement: onAdvanceScene, onDecrement: onDecrementScene)
                        SlateStepperDigitField(label: "SHOT", text: $shot, placeholder: "A",
                                               keyboard: .default,
                                               onIncrement: onAdvanceShot, onDecrement: onDecrementShot)
                    }

                    // INT/EXT and TIME — same pills as Review. TIME's first
                    // pill reads AUTO when the sun finder supplies a value.
                    HStack(alignment: .top, spacing: 12) {
                        SlatePillField(label: "INT / EXT", selection: $intExt,
                                       options: [("—", ""), ("INT", "INT"),
                                                 ("EXT", "EXT"), ("I/E", "INT/EXT")])
                        SlatePillField(label: timeIsAuto ? "TIME · AUTO \(autoDayNight)" : "TIME",
                                       selection: $dayNight,
                                       options: [(autoDayNight.isEmpty ? "—" : "AUTO", ""),
                                                 ("DAY", "DAY"), ("NIGHT", "NIGHT"),
                                                 ("MAGIC", "MAGIC HOUR")])
                    }

                    // LOCATION | MOVEMENT — paired on one row so the whole
                    // card still fits the landscape sheet without scrolling.
                    HStack(alignment: .top, spacing: 12) {
                        if let locBinding = locationBinding {
                            SlateDialogField(label: "LOCATION", value: locBinding, noneTitle: "None",
                                             options: locationOptions, dialogTitle: "Location",
                                             customTitle: "Add New…",
                                             onCustom: { showAddLocation = true })
                        }
                        SlateDialogField(label: "MOVEMENT", value: $movement, noneTitle: "None",
                                         options: CameraMovement.pickerOptions,
                                         dialogTitle: "Movement")
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 16)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .background(Color(red: 0.07, green: 0.07, blue: 0.09).ignoresSafeArea())
        .preferredColorScheme(.dark)
        .onTapGesture { dismissKeyboard() }
        .alert("New Location", isPresented: $showAddLocation) {
            TextField("Location name", text: $newLocationText)
                .textInputAutocapitalization(.words)
            Button("Cancel", role: .cancel) { newLocationText = "" }
            Button("Add") {
                let n = newLocationText.trimmingCharacters(in: .whitespaces)
                if !n.isEmpty { onAddLocation(n) }
                newLocationText = ""
            }
        }
    }

    private func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),
                                        to: nil, from: nil, for: nil)
    }
}
