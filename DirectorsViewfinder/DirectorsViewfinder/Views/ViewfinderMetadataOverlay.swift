//
//  ViewfinderMetadataOverlay.swift
//  DirectorsViewfinder
//
//  Blackmagic-style metadata HUD drawn inside the active crop frame.
//  Top-left: camera + format + aspect.
//  Top-right: time + date.
//  Bottom-left: focal + lens.
//  Bottom-right: DOF near/far + focus distance.
//

import SwiftUI

struct ViewfinderMetadataOverlay: View {

    struct Info {
        var cameraName: String       // e.g. "ARRI ALEXA Mini LF"
        var formatName: String       // e.g. "LF Open Gate"
        var aspectRatio: String      // e.g. "1.85:1"
        var focalLengthMM: Double
        var hFOVDeg: Double
        var zoomFactor: Double
        var isZoomClamped: Bool
        // Lens identity for bottom-left
        var lensName: String = ""
        // Slate fields for bottom-right
        var slateScene: String = ""
        var slateShot: String  = ""
        var slateDirector: String = ""
        var slateDp: String = ""
        var slateProduction: String = ""
    }

    let info: Info
    let frameRect: CGRect        // the active crop rect in screen coordinates
    let showClock: Bool

    private let font = Font.system(size: 11, weight: .semibold).monospacedDigit()
    private let labelFont = Font.system(size: 9, weight: .semibold)

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1.0 / 30.0)) { tl in
        overlayContent(now: tl.date)
        }
    }

    private func overlayContent(now: Date) -> some View {
        ZStack(alignment: .topLeading) {
            // Top-left — camera identity
            VStack(alignment: .leading, spacing: 3) {
                metaLine(info.cameraName, isLabel: false)
                metaLine(info.formatName, isLabel: false)
                metaLine(info.aspectRatio, isLabel: false)
            }
            .position(x: frameRect.minX + padding + columnWidth / 2,
                      y: frameRect.minY + padding + 28)

            // Top-right — running clock + date
            if showClock {
                VStack(alignment: .trailing, spacing: 3) {
                    metaLine(timeString(now), isLabel: false)
                    metaLine(dateString(now), isLabel: false)
                }
                .position(x: frameRect.maxX - padding - columnWidth / 2,
                          y: frameRect.minY + padding + 20)
            }

            // Bottom-left — focal length on top, lens name below
            VStack(alignment: .leading, spacing: 3) {
                metaLine("\(Int(info.focalLengthMM))mm", isLabel: false)
                if !info.lensName.isEmpty {
                    metaLine(info.lensName, isLabel: false)
                }
            }
            .position(x: frameRect.minX + padding + columnWidth / 2,
                      y: frameRect.maxY - padding - 20)

            // Bottom-right — slate info
            VStack(alignment: .trailing, spacing: 3) {
                if !info.slateProduction.isEmpty {
                    metaLine(info.slateProduction, isLabel: false)
                }
                if !info.slateDirector.isEmpty {
                    metaLine("DIR  \(info.slateDirector)", isLabel: false)
                }
                if !info.slateDp.isEmpty {
                    metaLine("DP  \(info.slateDp)", isLabel: false)
                }
                if !info.slateScene.isEmpty || !info.slateShot.isEmpty {
                    let sceneShot = [
                        info.slateScene.isEmpty ? nil : "SC \(info.slateScene)",
                        info.slateShot.isEmpty  ? nil : info.slateShot
                    ].compactMap { $0 }.joined(separator: "  ")
                    metaLine(sceneShot, isLabel: false, color: Color.dvAmber)
                }
            }
            .position(x: frameRect.maxX - padding - columnWidth / 2,
                      y: frameRect.maxY - padding - 28)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
    }

    // MARK: - Helpers

    private let padding: CGFloat = 10
    private let columnWidth: CGFloat = 150

    private func metaLine(_ text: String, isLabel: Bool, color: Color = .white) -> some View {
        Text(text)
            .font(isLabel ? labelFont : font)
            .foregroundStyle(color.opacity(0.90))
            .shadow(color: .black.opacity(0.9), radius: 2, x: 0, y: 1)
            .fixedSize()
    }

    private func timeString(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SS"
        return f.string(from: date)
    }

    private func dateString(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }
}

// MARK: - Burned overlay renderer

/// Renders the metadata overlay onto a UIImage (for saving burned-in stills).
enum MetadataRenderer {

    static func burn(
        onto image: UIImage,
        info: ViewfinderMetadataOverlay.Info,
        aspectRatio: AspectRatio
    ) -> UIImage {
        let size = image.size
        let scale = image.scale

        UIGraphicsBeginImageContextWithOptions(size, false, scale)
        defer { UIGraphicsEndImageContext() }

        image.draw(at: .zero)

        // Compute frame rect in image coordinates
        let frameRect = FOVEngine.cropRect(for: aspectRatio, in: size)

        // Attributes
        let shadow = NSShadow()
        shadow.shadowColor = UIColor.black.withAlphaComponent(0.85)
        shadow.shadowBlurRadius = 3
        shadow.shadowOffset = CGSize(width: 0, height: 1)

        let attrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.monospacedSystemFont(ofSize: 22, weight: .semibold),
            .foregroundColor: UIColor.white,
            .shadow: shadow
        ]
        let amberAttrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.monospacedSystemFont(ofSize: 22, weight: .semibold),
            .foregroundColor: UIColor(red: 1, green: 0.62, blue: 0.1, alpha: 1),
            .shadow: shadow
        ]

        let pad: CGFloat = 30
        let lineH: CGFloat = 30
        let now = Date()
        let tf = DateFormatter(); tf.dateFormat = "HH:mm:ss"
        let df = DateFormatter(); df.dateFormat = "yyyy-MM-dd"

        // Top-left lines
        let topLeftLines = [
            info.cameraName,
            info.formatName,
            info.aspectRatio
        ]
        for (i, line) in topLeftLines.enumerated() {
            let pt = CGPoint(x: frameRect.minX + pad,
                             y: frameRect.minY + pad + CGFloat(i) * lineH)
            (line as NSString).draw(at: pt, withAttributes: attrs)
        }

        // Top-right — time/date
        let timeStr = tf.string(from: now)
        let dateStr = df.string(from: now)
        for (i, line) in [timeStr, dateStr].enumerated() {
            let nsLine = line as NSString
            let w = nsLine.size(withAttributes: attrs).width
            let pt = CGPoint(x: frameRect.maxX - pad - w,
                             y: frameRect.minY + pad + CGFloat(i) * lineH)
            nsLine.draw(at: pt, withAttributes: attrs)
        }

        // Bottom-left — focal length, then lens name
        var bottomLeftLines: [(String, [NSAttributedString.Key: Any])] = [
            ("\(Int(info.focalLengthMM))mm", attrs)
        ]
        if !info.lensName.isEmpty {
            bottomLeftLines.append((info.lensName, attrs))
        }
        for (i, (line, lineAttrs)) in bottomLeftLines.enumerated() {
            let pt = CGPoint(x: frameRect.minX + pad,
                             y: frameRect.maxY - pad - CGFloat(bottomLeftLines.count - i) * lineH)
            (line as NSString).draw(at: pt, withAttributes: lineAttrs)
        }

        // Bottom-right — slate info
        var slateLines: [(String, [NSAttributedString.Key: Any])] = []
        if !info.slateProduction.isEmpty { slateLines.append((info.slateProduction, attrs)) }
        if !info.slateDirector.isEmpty   { slateLines.append(("DIR  \(info.slateDirector)", attrs)) }
        if !info.slateDp.isEmpty         { slateLines.append(("DP  \(info.slateDp)", attrs)) }
        let sceneShot = [
            info.slateScene.isEmpty ? nil : "SC \(info.slateScene)",
            info.slateShot.isEmpty  ? nil : info.slateShot
        ].compactMap { $0 }.joined(separator: "  ")
        if !sceneShot.isEmpty { slateLines.append((sceneShot, amberAttrs)) }

        for (i, (line, lineAttrs)) in slateLines.enumerated() {
            let nsLine = line as NSString
            let w = nsLine.size(withAttributes: lineAttrs).width
            let pt = CGPoint(x: frameRect.maxX - pad - w,
                             y: frameRect.maxY - pad - CGFloat(slateLines.count - i) * lineH)
            nsLine.draw(at: pt, withAttributes: lineAttrs)
        }

        return UIGraphicsGetImageFromCurrentImageContext() ?? image
    }
}

// MARK: - Black bars compositor

/// When the cinema lens is wider than the iPhone can capture, the iPhone image
/// represents only the centre portion of the cinema frame. This renderer
/// composites the iPhone image into a black canvas sized to the full cinema
/// frame, so the exported still shows exactly what the cinema camera sees —
/// with black bars for the areas the phone couldn't capture.
///
/// - Parameters:
///   - image: The raw still from the iPhone sensor.
///   - fovRatio: cinemaCameraHFOV / iPhoneHFOV. Must be > 1 to have any effect.
///   - aspectRatio: The target cinema aspect ratio (used to letterbox vertically).
enum BarsRenderer {

    static func composite(
        image: UIImage,
        fovRatio: Double,
        aspectRatio: AspectRatio
    ) -> UIImage {
        guard fovRatio > 1.0 else { return image }

        let srcSize  = image.size
        let scale    = image.scale

        // The output canvas matches the iPhone image dimensions (full sensor output).
        // Inside that canvas the iPhone image is shrunk to 1/fovRatio of the width,
        // centred, with black filling the rest — replicating what FramingOverlay shows.
        let canvasSize = srcSize

        // Scale factor: the iPhone image fills only 1/fovRatio of the canvas width.
        let imgScale = CGFloat(1.0 / fovRatio)
        let scaledW  = srcSize.width  * imgScale
        let scaledH  = srcSize.height * imgScale
        let originX  = (canvasSize.width  - scaledW) / 2
        let originY  = (canvasSize.height - scaledH) / 2
        let destRect = CGRect(x: originX, y: originY, width: scaledW, height: scaledH)

        UIGraphicsBeginImageContextWithOptions(canvasSize, true, scale)
        defer { UIGraphicsEndImageContext() }

        // Black background — this is the "extra frame" the cinema camera captures
        UIColor.black.setFill()
        UIRectFill(CGRect(origin: .zero, size: canvasSize))

        // Draw the iPhone image centred and scaled
        image.draw(in: destRect)

        return UIGraphicsGetImageFromCurrentImageContext() ?? image
    }
}
