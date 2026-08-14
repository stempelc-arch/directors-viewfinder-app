//
//  ProductionLogoPicker.swift
//  DirectorsViewfinder
//
//  Row for uploading / previewing / removing a project's production logo. Binds
//  to the rasterized PNG bytes stored on `Project.productionLogoData`. Accepts
//  PNG / JPEG / SVG (SVG is rasterized to PNG by `LogoImporter`).
//

import SwiftUI

struct ProductionLogoPicker: View {
    @Binding var logoData: Data?

    @State private var showImporter = false
    @State private var importError: String?
    @State private var isImporting = false

    private var logoImage: UIImage? { logoData.flatMap { UIImage(data: $0) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8).fill(Color.gray.opacity(0.15))
                    if let img = logoImage {
                        Image(uiImage: img).resizable().scaledToFit().padding(6)
                    } else {
                        Image(systemName: "photo.badge.plus")
                            .font(.title2).foregroundStyle(.secondary)
                    }
                }
                .frame(width: 64, height: 64)

                VStack(alignment: .leading, spacing: 2) {
                    Text(logoData == nil ? "No logo" : "Logo added")
                        .font(.subheadline).fontWeight(.medium)
                    Text("PNG or SVG").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if isImporting { ProgressView() }
            }

            HStack(spacing: 8) {
                Button(logoData == nil ? "Upload Logo" : "Replace") { showImporter = true }
                    .buttonStyle(.bordered)
                if logoData != nil {
                    Button(role: .destructive) { logoData = nil } label: { Text("Remove") }
                        .buttonStyle(.bordered)
                }
            }

            if let importError {
                Text(importError).font(.caption).foregroundStyle(.red)
            }
        }
        .fileImporter(isPresented: $showImporter,
                      allowedContentTypes: LogoImporter.contentTypes,
                      allowsMultipleSelection: false,
                      onCompletion: handleImport)
    }

    private func handleImport(_ result: Result<[URL], Error>) {
        switch result {
        case .failure(let err):
            importError = err.localizedDescription
        case .success(let urls):
            guard let url = urls.first else { return }
            isImporting = true
            importError = nil
            Task { @MainActor in
                do {
                    logoData = try await LogoImporter.pngData(from: url)
                } catch {
                    importError = error.localizedDescription
                }
                isImporting = false
            }
        }
    }
}
