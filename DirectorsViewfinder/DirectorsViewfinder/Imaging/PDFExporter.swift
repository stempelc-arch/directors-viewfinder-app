//
//  PDFExporter.swift
//  DirectorsViewfinder
//
//  Generates PDF files from contact sheet data.
//
//  Two public functions:
//    • exportContactSheet(image:info:) → URL?
//        Single-page PDF from a pre-rendered contact sheet UIImage.
//    • exportProject(project:captures:layout:) → URL?
//        Multi-page PDF — one page per still capture in the project,
//        ordered by capture date. Video captures are skipped.
//
//  Files are written to the app's Documents directory and returned as a URL
//  so the caller can present a UIActivityViewController share sheet.
//

import UIKit

enum PDFExporter {

    // MARK: - Single contact sheet

    /// Renders a pre-composed contact sheet image to a single-page PDF.
    @discardableResult
    static func exportContactSheet(image: UIImage, info: ContactSheetInfo) -> URL? {
        let pageRect = CGRect(origin: .zero,
                              size: CGSize(width: image.size.width, height: image.size.height))
        guard let data = renderPDF(pages: [(pageRect, image)]) else { return nil }

        let filename = pdfFilename(prefix: slatePrefix(info))
        return write(data: data, filename: filename)
    }

    /// Exports a contact sheet with optional layer composition.
    ///
    /// - Parameters:
    ///   - image: The base image to export
    ///   - info: Contact sheet metadata
    ///   - layerState: Which layers to render (if nil, no layer composition)
    ///   - layout: Contact sheet layout (topStrip or sideBySide)
    /// - Returns: URL to the saved PDF
    @discardableResult
    static func exportContactSheetWithLayers(
        image: UIImage,
        info: ContactSheetInfo,
        layerState: LayerState? = nil,
        layout: ContactSheetLayout = .topStrip
    ) -> URL? {
        let composite = ContactSheetExporter.render(image: image, info: info, layout: layout)
        return exportContactSheet(image: composite, info: info)
    }

    // MARK: - Full project PDF

    /// Builds a multi-page PDF — one page per still in the project.
    /// Captures are sorted oldest-first so the PDF reads like a shot log.
    @discardableResult
    static func exportProject(project: Project,
                               layout: ContactSheetLayout = .topStrip) -> URL? {
        let stills = project.captures
            .filter { $0.kind == "still" }
            .sorted { $0.createdAt < $1.createdAt }

        guard !stills.isEmpty else { return nil }

        var pages: [(CGRect, UIImage)] = []

        for cap in stills {
            // Load the processed image if available, fall back to original.
            let filename = cap.processedFilename ?? cap.originalFilename
            guard let img = CaptureStore.image(named: filename) else { continue }

            let info = ContactSheetInfo(capture: cap, project: project)
            let composite = ContactSheetExporter.render(image: img, info: info, layout: layout)
            let rect = CGRect(origin: .zero, size: composite.size)
            pages.append((rect, composite))
        }

        guard !pages.isEmpty else { return nil }

        guard let data = renderPDF(pages: pages) else { return nil }

        let safeName = project.name
            .components(separatedBy: .init(charactersIn: "/\\:*?\"<>|"))
            .joined(separator: "_")
        let filename = pdfFilename(prefix: safeName.isEmpty ? "project" : safeName)
        return write(data: data, filename: filename)
    }

    // MARK: - Core PDF renderer

    /// Renders an array of (pageRect, image) pairs into PDF data.
    private static func renderPDF(pages: [(CGRect, UIImage)]) -> Data? {
        guard !pages.isEmpty else { return nil }
        let data = NSMutableData()
        UIGraphicsBeginPDFContextToData(data, pages[0].0, nil)

        for (rect, image) in pages {
            UIGraphicsBeginPDFPageWithInfo(rect, nil)
            image.draw(in: rect)
        }

        UIGraphicsEndPDFContext()
        return data as Data
    }

    // MARK: - File helpers

    private static func pdfFilename(prefix: String) -> String {
        let df = DateFormatter()
        df.dateFormat = "yyyyMMdd_HHmmss"
        return "\(prefix)_\(df.string(from: Date())).pdf"
    }

    private static func slatePrefix(_ info: ContactSheetInfo) -> String {
        var parts: [String] = []
        if !info.productionTitle.isEmpty { parts.append(info.productionTitle) }
        else if !info.projectName.isEmpty { parts.append(info.projectName) }
        if !info.scene.isEmpty {
            var s = "Sc\(info.scene)"
            if !info.shot.isEmpty { s += info.shot }
            parts.append(s)
        }
        let raw = parts.joined(separator: "_")
        return raw.components(separatedBy: .init(charactersIn: "/\\:*?\"<>| "))
                  .joined(separator: "_")
                  .prefix(60)
                  .description
    }

    @discardableResult
    private static func write(data: Data, filename: String) -> URL? {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        let url = dir.appendingPathComponent(filename)
        do {
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }
}
