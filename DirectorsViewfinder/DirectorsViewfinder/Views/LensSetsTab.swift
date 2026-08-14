//
//  LensSetsTab.swift
//  DirectorsViewfinder
//
//  Hosts the shared lens create/edit sheet. (The old "My Lenses" tab was folded into
//  the unified Lenses tab — see LensesView.swift.)
//

import SwiftUI
import SwiftData

// MARK: - Lens edit / create sheet

struct LensEditSheet: View {
    let lens: Lens?
    let onSave: (Lens) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var name: String
    @State private var manufacturer: String
    @State private var focalLengthMM: Double
    @State private var maxAperture: Double
    @State private var minAperture: Double
    @State private var mount: String
    @State private var isAnamorphic: Bool
    @State private var anamorphicSqueeze: Double
    @State private var imageCircleMM: Double

    private let mountOptions = ["PL", "LPL", "EF", "E", "MFT", "ARRI LPL", "Other"]

    init(lens: Lens?, onSave: @escaping (Lens) -> Void) {
        self.lens = lens
        self.onSave = onSave
        _name              = State(initialValue: lens?.name ?? "")
        _manufacturer      = State(initialValue: lens?.manufacturer ?? "Custom")
        _focalLengthMM     = State(initialValue: lens?.focalLengthMM ?? 35)
        _maxAperture       = State(initialValue: lens?.maxAperture ?? 2.0)
        _minAperture       = State(initialValue: lens?.minAperture ?? 22.0)
        _mount             = State(initialValue: lens?.mount ?? "PL")
        _isAnamorphic      = State(initialValue: lens?.isAnamorphic ?? false)
        _anamorphicSqueeze = State(initialValue: lens?.anamorphicSqueeze ?? 2.0)
        // Default to Super-35 coverage so the value is always set for new custom lenses.
        _imageCircleMM     = State(initialValue: lens?.imageCircleMM ?? 31.5)
    }

    private var specsValid: Bool {
        LensSpecValidator.isValid(focalLengthMM: focalLengthMM,
                                  imageCircleMM: imageCircleMM,
                                  isAnamorphic: isAnamorphic,
                                  anamorphicSqueeze: anamorphicSqueeze)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Identity") {
                    TextField("Lens name", text: $name)
                    TextField("Manufacturer", text: $manufacturer)
                }
                .textInputAutocapitalization(.words)
                Section {
                    Stepper("\(Int(focalLengthMM))mm", value: $focalLengthMM, in: 4...2000, step: 1)
                    Stepper("Image circle \(String(format: "%.1f", imageCircleMM))mm",
                            value: $imageCircleMM, in: 5...80, step: 0.5)
                    Stepper("Max ƒ\(String(format: "%.1f", maxAperture))", value: $maxAperture, in: 0.7...8, step: 0.1)
                    Stepper("Min ƒ\(String(format: "%.0f", minAperture))", value: $minAperture, in: 8...64, step: 1)
                    Picker("Mount", selection: $mount) {
                        ForEach(mountOptions, id: \.self) { Text($0) }
                    }
                } header: {
                    Text("Specs")
                } footer: {
                    Text("Focal length and image circle are required to drive the viewfinder. Image circle ≈ 31.5mm Super-35, 43.3mm full-frame, 46.5mm large-format.")
                        .font(.caption2)
                }
                Section("Anamorphic") {
                    Toggle("Anamorphic", isOn: $isAnamorphic)
                    if isAnamorphic {
                        Stepper("\(String(format: "%.1f", anamorphicSqueeze))× squeeze",
                                value: $anamorphicSqueeze, in: 1.25...2.0, step: 0.25)
                    }
                }
            }
            .navigationTitle(lens == nil ? "Add Lens" : "Edit Lens")
            .navigationBarTitleDisplayMode(.inline)
            .preferredColorScheme(.dark)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let l = Lens(
                            name: name.isEmpty ? "\(Int(focalLengthMM))mm" : name,
                            manufacturer: manufacturer,
                            focalLengthMM: focalLengthMM,
                            maxAperture: maxAperture,
                            minAperture: minAperture,
                            mount: mount,
                            isAnamorphic: isAnamorphic,
                            anamorphicSqueeze: anamorphicSqueeze,
                            isUserDefined: true,
                            imageCircleMM: imageCircleMM
                        )
                        onSave(l)
                        dismiss()
                    }
                    .disabled(!specsValid)
                }
            }
        }
    }
}
