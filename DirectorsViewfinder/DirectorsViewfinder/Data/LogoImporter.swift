//
//  LogoImporter.swift
//  DirectorsViewfinder
//
//  Loads a user-picked production-logo file (PNG / JPEG / SVG) into PNG `Data`
//  suitable for storing on `Project.productionLogoData` and drawing in reports.
//  SVGs are rasterized to PNG once — here, at import time — so the report
//  renderer (and every other consumer) only ever deals with a ready-to-draw
//  raster with its alpha preserved.
//

import UIKit
import WebKit
import UniformTypeIdentifiers

@MainActor
enum LogoImporter {

    /// File types the logo picker accepts.
    static var contentTypes: [UTType] {
        [.png, .svg, .jpeg].compactMap { $0 }
    }

    enum LogoError: LocalizedError {
        case unreadable
        case rasterizeFailed

        var errorDescription: String? {
            switch self {
            case .unreadable:      return "Couldn’t read that image — use a PNG, JPEG, or SVG."
            case .rasterizeFailed: return "Couldn’t render that SVG — try exporting it as a PNG."
            }
        }
    }

    /// Reads a security-scoped `url` and returns PNG data (alpha preserved).
    static func pngData(from url: URL) async throws -> Data {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        let raw = try Data(contentsOf: url)

        if url.pathExtension.lowercased() == "svg" {
            guard let image = await rasterizeSVG(raw),
                  let png = image.pngData() else { throw LogoError.rasterizeFailed }
            return png
        }

        // Raster formats (png/jpeg/heic/…) → normalize to PNG so alpha is kept and
        // a giant upload doesn't bloat the store / PDF.
        guard let image = UIImage(data: raw) else { throw LogoError.unreadable }
        guard let png = downscaled(image, maxDimension: 2048).pngData() else {
            throw LogoError.unreadable
        }
        return png
    }

    #if DEBUG
    /// Test hook: rasterize raw SVG bytes the same way the `.svg` branch of
    /// `pngData(from:)` does. Returns the normalized PNG, or nil if the SVG can't
    /// be rendered. Used to verify the importer emits real (non-blank) pixels.
    static func rasterizedPNGForTesting(svg data: Data) async -> Data? {
        await rasterizeSVG(data)?.pngData()
    }
    #endif

    /// Caps the longest side so a huge source image doesn't bloat storage.
    private static func downscaled(_ image: UIImage, maxDimension: CGFloat) -> UIImage {
        let longest = max(image.size.width, image.size.height)
        guard longest > maxDimension, longest > 0 else { return image }
        let scale = maxDimension / longest
        let size = CGSize(width: (image.size.width * scale).rounded(),
                          height: (image.size.height * scale).rounded())
        let fmt = UIGraphicsImageRendererFormat.default()
        fmt.opaque = false
        return UIGraphicsImageRenderer(size: size, format: fmt).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
    }

    // MARK: - SVG rasterization (WebKit)

    /// Rasterizes SVG bytes into a transparent-background UIImage.
    ///
    /// Rather than snapshotting the rendered `WKWebView` — which only paints
    /// reliably when the view is on-screen, and was producing blank images here —
    /// this loads the SVG into an `<img>`, draws it into an HTML `<canvas>`, and
    /// reads the pixels back out as a PNG data URL via JavaScript. The
    /// rasterization happens entirely inside the web-content process, so it does
    /// NOT depend on the view being in a window, on a visible alpha, or on paint
    /// timing — and a genuinely unloadable SVG rejects (→ nil) instead of yielding
    /// a silent blank. WebKit is main-actor only; this runs at import, never in
    /// the render loop.
    private static func rasterizeSVG(_ data: Data, maxDimension: CGFloat = 1024) async -> UIImage? {
        let base64 = data.base64EncodedString()
        let html = """
        <!DOCTYPE html><html><head>
        <meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1">
        <style>*{margin:0;padding:0}html,body{background:transparent}</style></head>
        <body><img id="logo" src="data:image/svg+xml;base64,\(base64)"></body></html>
        """

        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: maxDimension, height: maxDimension))
        webView.isOpaque = false
        webView.backgroundColor = .clear

        let delegate = LoadDelegate()
        webView.navigationDelegate = delegate

        webView.loadHTMLString(html, baseURL: nil)
        await delegate.waitForLoad()

        // Wait for the <img> to actually load + decode, size a canvas to the SVG's
        // intrinsic aspect (longest side = maxDimension), draw it, and hand back the
        // PNG as a base64 data URL. `callAsyncJavaScript` awaits the async body, so
        // by the time it returns the canvas is fully painted. A failed image load
        // rejects the promise → `try?` yields nil → caller surfaces a real error.
        let js = """
        const img = document.getElementById('logo');
        if (!img.complete) {
            await new Promise((resolve, reject) => { img.onload = resolve; img.onerror = reject; });
        }
        try { await img.decode(); } catch (e) {}
        let nw = img.naturalWidth, nh = img.naturalHeight;
        if (!nw || !nh) { const r = img.getBoundingClientRect(); nw = r.width; nh = r.height; }
        if (!nw || !nh) { nw = target; nh = target; }
        let cw, ch;
        if (nw >= nh) { cw = target; ch = Math.max(1, Math.round(target * nh / nw)); }
        else          { ch = target; cw = Math.max(1, Math.round(target * nw / nh)); }
        const canvas = document.createElement('canvas');
        canvas.width = cw; canvas.height = ch;
        const ctx = canvas.getContext('2d');
        ctx.clearRect(0, 0, cw, ch);
        ctx.drawImage(img, 0, 0, cw, ch);
        return canvas.toDataURL('image/png');
        """
        let result = try? await webView.callAsyncJavaScript(
            js, arguments: ["target": Double(maxDimension)], in: nil, contentWorld: .page)

        guard let dataURL = result as? String,
              let comma = dataURL.firstIndex(of: ","),
              let png = Data(base64Encoded: String(dataURL[dataURL.index(after: comma)...])),
              let image = UIImage(data: png) else { return nil }
        return image
    }

    /// Bridges WKWebView's delegate `didFinish` to async/await.
    private final class LoadDelegate: NSObject, WKNavigationDelegate {
        private var continuation: CheckedContinuation<Void, Never>?
        private var finished = false

        func waitForLoad() async {
            await withCheckedContinuation { cont in
                if finished { cont.resume() } else { continuation = cont }
            }
        }
        private func finish() {
            guard !finished else { return }
            finished = true
            continuation?.resume()
            continuation = nil
        }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finish() }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { finish() }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { finish() }
    }
}
