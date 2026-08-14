//
//  PipelineCheckView.swift
//  DirectorsViewfinder
//
//  In-app proof that the still CAPTURE grade matches the Luts library PREVIEW. For each
//  LUT it shows the input log it conforms to and the measured preview-vs-capture ΔRGB on
//  one standardized frame — a number, not a vibe. Tap a row to see the two renders side
//  by side. Backed by `PipelineCheckEngine` (the same data the parity test asserts).
//

import SwiftUI

struct PipelineCheckView: View {
    @State private var results: [PipelineCheckEngine.Result] = []
    @State private var loading = true

    var body: some View {
        List {
            Section {
                summaryRow
            } footer: {
                Text("Same standardized frame through the capture grade path and the Luts "
                   + "preview. Δ is the per-pixel RGB difference (0–255). On a real scene the "
                   + "look depends on exposure & white balance — this isolates the pipeline.")
            }

            Section("Per-LUT parity") {
                ForEach(results) { r in
                    NavigationLink { detail(r) } label: { row(r) }
                }
            }
        }
        .navigationTitle("Pipeline Check")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            // Off the main actor — rendering every LUT is heavy.
            let computed = await Task.detached(priority: .userInitiated) {
                PipelineCheckEngine.results()
            }.value
            results = computed
            loading = false
        }
        .overlay { if loading { ProgressView("Rendering…") } }
    }

    private var summaryRow: some View {
        let allMatch = !results.isEmpty && results.allSatisfy(\.matches)
        let worst = results.max { $0.maxDelta < $1.maxDelta }
        return HStack {
            Image(systemName: allMatch ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(allMatch ? .green : .orange)
            VStack(alignment: .leading) {
                Text(allMatch ? "Capture matches preview" : "Drift detected")
                    .font(.headline)
                if let worst {
                    Text("\(results.count) LUTs · worst Δmax \(worst.maxDelta) (\(worst.name))")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func row(_ r: PipelineCheckEngine.Result) -> some View {
        HStack(spacing: 12) {
            Circle().fill(r.matches ? .green : .orange).frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 2) {
                Text(r.name)
                Text(r.inputSpace).font(.caption2).foregroundStyle(.secondary)
            }
            Spacer()
            Text("Δ \(r.maxDelta)")
                .font(.system(.callout, design: .monospaced))
                .foregroundStyle(r.matches ? Color.secondary : Color.orange)
        }
    }

    private func detail(_ r: PipelineCheckEngine.Result) -> some View {
        ScrollView {
            VStack(spacing: 16) {
                Text(r.name).font(.headline)
                Text("Input log: \(r.inputSpace)  ·  Δmean \(String(format: "%.2f", r.meanDelta))  ·  Δmax \(r.maxDelta)")
                    .font(.caption).foregroundStyle(.secondary)
                labelled("Luts preview", r.previewImage)
                labelled("Capture grade path", r.captureImage)
            }
            .padding()
        }
        .navigationTitle("Parity")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func labelled(_ title: String, _ image: UIImage?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.subheadline.bold())
            if let image {
                Image(uiImage: image).resizable().scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            } else {
                RoundedRectangle(cornerRadius: 8).fill(.secondary.opacity(0.2)).frame(height: 120)
                    .overlay(Text("unavailable").foregroundStyle(.secondary))
            }
        }
    }
}
