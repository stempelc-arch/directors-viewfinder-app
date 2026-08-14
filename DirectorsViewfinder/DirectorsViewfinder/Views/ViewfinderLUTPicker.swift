//
//  ViewfinderLUTPicker.swift
//  DirectorsViewfinder
//
//  The viewfinder's LUT picker, built on the shared `LutBrowserView` so it matches the
//  Luts tab. Tapping a LUT applies it to the live `ColorPipelineEngine` (and thereby the
//  captured grade); "None" shows the clean log view. Each row previews the LUT on the
//  standardized test frame — the same accurate render as the library.
//

import SwiftUI

struct ViewfinderLUTPicker: View {
    @ObservedObject var pipeline: ColorPipelineEngine
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            LutBrowserView(
                title: "LUT & Look",
                titleMode: .inline,
                includeNone: true,
                committedID: pipeline.capturedGradeLUTID ?? "",
                onSelect: { item in
                    if let item {
                        pipeline.enable(grade: LUTGrade.resolve(fromID: item.id))
                    } else {
                        pipeline.enable(grade: .none)   // None = clean log view
                    }
                }
            )
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    if pipeline.isEnabled {
                        Button("Clear", role: .destructive) { pipeline.disablePipeline() }
                            .foregroundStyle(.red)
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}
