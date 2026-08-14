//
//  StandInLibrary.swift
//  DirectorsViewfinder
//
//  Resource manager for stand-in reference images:
//  - Built-in figures (Resources/StandIns, from the licensed stock sheet)
//  - User-imported images
//  - Preview generation
//  - Selection UI
//

import Foundation
import UIKit
import SwiftUI

class StandInLibrary: ObservableObject {
    static let shared = StandInLibrary()

    @Published var bundledImages: [StandInImage] = []
    @Published var userImages: [StandInImage] = []
    @Published var selectedImage: StandInImage?

    private init() {
        loadBundledImages()
        loadUserImages()
    }

    /// All available stand-in images (bundled + user)
    var allImages: [StandInImage] {
        bundledImages + userImages
    }

    /// Find image by ID
    func image(withID id: String) -> StandInImage? {
        allImages.first { $0.id == id }
    }

    // MARK: - Bundled Images

    private func loadBundledImages() {
        // Built-in stand-ins are the bundled Adobe Stock figures — the same
        // set the Stand In picker offers. `image` stays LAZY (autoclosure):
        // the 4096px masters decode only when actually composited.
        let images = BuiltInSilhouette.all.map { sil in
            StandInImage(
                id: sil.filename,
                name: sil.name,
                image: sil.image,
                thumbnail: { sil.thumbnail },
                source: .bundled,
                isUserDefined: false
            )
        }

        DispatchQueue.main.async {
            self.bundledImages = images
        }
    }

    // MARK: - User Imported Images

    private func loadUserImages() {
        let fileManager = FileManager.default
        let docDir = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first!
        let standinDir = docDir.appendingPathComponent("StandInImages")

        // Create directory if it doesn't exist
        try? fileManager.createDirectory(at: standinDir, withIntermediateDirectories: true)

        // Load PNG/JPG files
        var images: [StandInImage] = []

        do {
            let files = try fileManager.contentsOfDirectory(
                at: standinDir,
                includingPropertiesForKeys: [.contentModificationDateKey]
            )

            let imageFiles = files.filter { url in
                let ext = url.pathExtension.lowercased()
                return ext == "png" || ext == "jpg" || ext == "jpeg"
            }

            for url in imageFiles {
                if let image = UIImage(contentsOfFile: url.path) {
                    let standInImage = StandInImage(
                        id: url.lastPathComponent,
                        name: url.deletingPathExtension().lastPathComponent,
                        image: image,
                        source: .userImported,
                        isUserDefined: true,
                        fileURL: url
                    )
                    images.append(standInImage)
                }
            }
        } catch {
            // Directory doesn't exist or couldn't be read
        }

        DispatchQueue.main.async {
            self.userImages = images
        }
    }

    /// Import a stand-in image from the file system
    func importImage(from url: URL) -> StandInImage? {
        guard url.startAccessingSecurityScopedResource() else { return nil }
        defer { url.stopAccessingSecurityScopedResource() }

        guard let data = try? Data(contentsOf: url),
              let image = UIImage(data: data) else { return nil }

        let fileManager = FileManager.default
        let docDir = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first!
        let standinDir = docDir.appendingPathComponent("StandInImages")

        try? fileManager.createDirectory(at: standinDir, withIntermediateDirectories: true)

        // Copy to app documents with unique name
        let filename = UUID().uuidString + "." + url.pathExtension
        let destURL = standinDir.appendingPathComponent(filename)

        do {
            try data.write(to: destURL)

            let standinImage = StandInImage(
                id: filename,
                name: url.deletingPathExtension().lastPathComponent,
                image: image,
                source: .userImported,
                isUserDefined: true,
                fileURL: destURL
            )

            DispatchQueue.main.async {
                self.userImages.append(standinImage)
            }

            return standinImage
        } catch {
            return nil
        }
    }

    /// Delete a user-imported stand-in image
    func deleteImage(_ image: StandInImage) {
        guard image.isUserDefined, let fileURL = image.fileURL else { return }

        do {
            try FileManager.default.removeItem(at: fileURL)
            DispatchQueue.main.async {
                self.userImages.removeAll { $0.id == image.id }
                if self.selectedImage?.id == image.id {
                    self.selectedImage = nil
                }
            }
        } catch {
            // Failed to delete
        }
    }

    // MARK: - Helpers

    private func formatName(_ filename: String) -> String {
        filename
            .replacingOccurrences(of: "standin_", with: "")
            .replacingOccurrences(of: "_", with: " ")
            .split(separator: Character(".")).first.map(String.init) ?? filename
            .capitalized
    }

    func selectImage(_ image: StandInImage) {
        DispatchQueue.main.async {
            self.selectedImage = image
        }
    }

    func deselectImage() {
        DispatchQueue.main.async {
            self.selectedImage = nil
        }
    }
}

// MARK: - Stand-In Image Model

struct StandInImage: Identifiable {
    enum Source {
        case bundled
        case userImported
    }

    let id: String
    let name: String
    let source: Source
    let isUserDefined: Bool
    let fileURL: URL?

    /// Full-resolution image, resolved lazily — bundled figures are 4096px
    /// masters and must not decode until actually composited.
    private let imageProvider: () -> UIImage
    var image: UIImage { imageProvider() }

    /// Small render for list rows; falls back to the full image.
    private let thumbnailProvider: (() -> UIImage)?
    var thumbnail: UIImage { thumbnailProvider?() ?? imageProvider() }

    init(
        id: String,
        name: String,
        image: @autoclosure @escaping () -> UIImage,
        thumbnail: (() -> UIImage)? = nil,
        source: Source,
        isUserDefined: Bool,
        fileURL: URL? = nil
    ) {
        self.id = id
        self.name = name
        self.imageProvider = image
        self.thumbnailProvider = thumbnail
        self.source = source
        self.isUserDefined = isUserDefined
        self.fileURL = fileURL
    }

    /// Display label for UI
    var displayLabel: String {
        "\(name)\(isUserDefined ? "" : " (Bundled)")"
    }

    /// Icon to show in picker
    var icon: String {
        isUserDefined ? "photo" : "photo.stack"
    }
}
