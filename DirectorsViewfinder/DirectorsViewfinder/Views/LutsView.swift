//
//  LutsView.swift
//  DirectorsViewfinder
//
//  The "Luts" tab — a browse-only `LutBrowserView` (no commit). The same layout backs
//  the viewfinder LUT picker and the project Default-Look picker.
//

import SwiftUI

struct LutsView: View {
    var body: some View {
        NavigationStack {
            LutBrowserView(title: "LUTs")
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        NavigationLink {
                            PipelineCheckView()
                        } label: {
                            Image(systemName: "checkmark.seal")
                        }
                        .accessibilityLabel("Pipeline Check")
                    }
                }
        }
        .preferredColorScheme(.dark)
    }
}
