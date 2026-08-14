//
//  ContactSheetExporter.swift
//  DirectorsViewfinder
//
//  Renders a composite UIImage combining a still frame with a formatted
//  metadata strip — production title, slate, lens, GPS, crew — for export
//  to Photos or sharing.
//
//  Two layout options:
//    • .topStrip     — full-width still on top, info strip below
//    • .sideBySide   — still on left half, data panel on right (landscape)
//

import UIKit
import CoreLocation

enum ContactSheetLayout {
    case topStrip
    case sideBySide
}

/// All metadata needed to render a contact sheet.
struct ContactSheetInfo {
    // Slate
    var scene:      String = ""
    var shot:       String = ""
    var intExt:     String = ""
    var dayNight:   String = ""
    var directorNote: String = ""
    var sceneLabel: String = ""   // free label (legacy / fallback)

    // Lens / camera
    var lensName:       String = ""
    var focalLengthMM:  Double = 0
    var lensSetName:    String = ""

    // Location
    var latitude:     Double? = nil
    var longitude:    Double? = nil
    var headingDeg:   Double? = nil
    var locationNote: String = ""

    // Production / crew
    var productionTitle:   String = ""
    var productionCompany: String = ""
    var projectName:       String = ""
    var director:          String = ""
    var dp:                String = ""
    var firstAC:           String = ""
    var gaffer:            String = ""
    var keyGrip:           String = ""
    var scriptSupervisor:  String = ""
    var productionDesigner: String = ""
    var artDirector:       String = ""

    // Date
    var captureDate: Date = .now
}

enum ContactSheetExporter {

    // MARK: - Public entry point

    static func render(image: UIImage, info: ContactSheetInfo,
                       layout: ContactSheetLayout) -> UIImage {
        switch layout {
        case .topStrip:   return renderTopStrip(image: image, info: info)
        case .sideBySide: return renderSideBySide(image: image, info: info)
        }
    }

    // MARK: - Top Strip layout

    private static func renderTopStrip(image: UIImage, info: ContactSheetInfo) -> UIImage {
        let imgW = image.size.width
        let imgH = image.size.height
        let scale = image.scale

        // Strip height scales with image width so it reads at any resolution.
        let stripH: CGFloat = max(260, imgW * 0.18)
        let totalH = imgH + stripH

        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        let renderer = UIGraphicsImageRenderer(
            size: CGSize(width: imgW, height: totalH), format: format)

        return renderer.image { ctx in
            let cgCtx = ctx.cgContext

            // Background
            UIColor.black.setFill()
            cgCtx.fill(CGRect(x: 0, y: 0, width: imgW, height: totalH))

            // Still
            image.draw(in: CGRect(x: 0, y: 0, width: imgW, height: imgH))

            // Thin accent line
            UIColor(white: 0.25, alpha: 1).setFill()
            cgCtx.fill(CGRect(x: 0, y: imgH, width: imgW, height: 1.5 * scale))

            // Info strip
            let stripRect = CGRect(x: 0, y: imgH + 1.5 * scale,
                                   width: imgW, height: stripH)
            drawInfoStrip(in: stripRect, info: info, ctx: cgCtx, scale: scale)
        }
    }

    // MARK: - Side-by-side layout

    private static func renderSideBySide(image: UIImage, info: ContactSheetInfo) -> UIImage {
        let imgW = image.size.width
        let imgH = image.size.height
        let scale = image.scale
        let panelW: CGFloat = max(420, imgW * 0.4)
        let totalW = imgW + panelW

        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        let renderer = UIGraphicsImageRenderer(
            size: CGSize(width: totalW, height: imgH), format: format)

        return renderer.image { ctx in
            let cgCtx = ctx.cgContext

            UIColor.black.setFill()
            cgCtx.fill(CGRect(x: 0, y: 0, width: totalW, height: imgH))

            image.draw(in: CGRect(x: 0, y: 0, width: imgW, height: imgH))

            UIColor(white: 0.25, alpha: 1).setFill()
            cgCtx.fill(CGRect(x: imgW, y: 0, width: 1.5 * scale, height: imgH))

            let panelRect = CGRect(x: imgW + 1.5 * scale, y: 0,
                                   width: panelW, height: imgH)
            drawInfoStrip(in: panelRect, info: info, ctx: cgCtx, scale: scale)
        }
    }

    // MARK: - Info strip renderer

    private static func drawInfoStrip(in rect: CGRect, info: ContactSheetInfo,
                                      ctx: CGContext, scale: CGFloat) {
        let pad: CGFloat = rect.width * 0.04
        let colW = (rect.width - pad * 3) / 2   // two columns

        // Build the data rows
        var leftRows:  [(String, String)] = []
        var rightRows: [(String, String)] = []

        // ── Slate ──────────────────────────────────────────────────────────
        let slateID = [info.scene, info.shot.isEmpty ? nil : info.shot]
            .compactMap { $0 }.joined(separator: " / ")
        if !slateID.isEmpty {
            leftRows.append(("SLATE", slateID))
        }
        let intExtDay = [info.intExt, info.dayNight].filter { !$0.isEmpty }.joined(separator: " · ")
        if !intExtDay.isEmpty { leftRows.append(("", intExtDay)) }
        if !info.sceneLabel.isEmpty && slateID.isEmpty {
            leftRows.append(("SCENE", info.sceneLabel))
        }

        // ── Lens ───────────────────────────────────────────────────────────
        if !info.lensName.isEmpty { leftRows.append(("LENS", info.lensName)) }
        let focalStr = info.focalLengthMM > 0 ? "\(Int(info.focalLengthMM))mm" : ""
        if !focalStr.isEmpty { leftRows.append(("", focalStr)) }
        if !info.lensSetName.isEmpty { leftRows.append(("SET", info.lensSetName)) }

        // ── Location ───────────────────────────────────────────────────────
        if let lat = info.latitude, let lon = info.longitude {
            let latStr = String(format: "%+.5f", lat)
            let lonStr = String(format: "%+.5f", lon)
            leftRows.append(("GPS", "\(latStr), \(lonStr)"))
        } else if !info.locationNote.isEmpty {
            leftRows.append(("LOCATION", info.locationNote))
        }
        if let hdg = info.headingDeg {
            leftRows.append(("HEADING", String(format: "%.0f° %@", hdg, compassPoint(hdg))))
        }

        // ── Date ───────────────────────────────────────────────────────────
        let df = DateFormatter()
        df.dateFormat = "dd MMM yyyy  HH:mm"
        leftRows.append(("DATE", df.string(from: info.captureDate)))

        // ── Production ─────────────────────────────────────────────────────
        if !info.productionTitle.isEmpty   { rightRows.append(("PRODUCTION", info.productionTitle)) }
        if !info.productionCompany.isEmpty { rightRows.append(("COMPANY",    info.productionCompany)) }
        if !info.projectName.isEmpty && info.productionTitle.isEmpty {
            rightRows.append(("PROJECT", info.projectName))
        }

        // ── Crew ───────────────────────────────────────────────────────────
        if !info.director.isEmpty          { rightRows.append(("DIRECTOR",   info.director)) }
        if !info.dp.isEmpty                { rightRows.append(("DP",         info.dp)) }
        if !info.firstAC.isEmpty           { rightRows.append(("1ST AC",     info.firstAC)) }
        if !info.gaffer.isEmpty            { rightRows.append(("GAFFER",     info.gaffer)) }
        if !info.keyGrip.isEmpty           { rightRows.append(("KEY GRIP",   info.keyGrip)) }
        if !info.productionDesigner.isEmpty { rightRows.append(("PD",        info.productionDesigner)) }
        if !info.artDirector.isEmpty       { rightRows.append(("ART DIR",    info.artDirector)) }
        if !info.scriptSupervisor.isEmpty  { rightRows.append(("SCRIPT SUP", info.scriptSupervisor)) }

        // ── Director's note ────────────────────────────────────────────────
        let hasNote = !info.directorNote.isEmpty

        // ── Font sizes (relative to strip width) ───────────────────────────
        let labelSize = max(16, rect.width * 0.022) * (1.0 / scale)
        let valueSize = max(18, rect.width * 0.028) * (1.0 / scale)
        let labelFont = UIFont.monospacedSystemFont(ofSize: labelSize, weight: .regular)
        let valueFont = UIFont.monospacedSystemFont(ofSize: valueSize, weight: .medium)
        let labelColor = UIColor(white: 0.5, alpha: 1)
        let valueColor = UIColor(white: 0.92, alpha: 1)
        let accentColor = UIColor(red: 0.95, green: 0.75, blue: 0.2, alpha: 1)  // amber

        let lineH = valueSize * 1.6

        // ── Draw left column ───────────────────────────────────────────────
        var y = rect.minY + pad
        let leftX = rect.minX + pad
        let rightX = rect.minX + pad + colW + pad

        for (label, value) in leftRows {
            if !label.isEmpty {
                drawText(label, at: CGPoint(x: leftX, y: y),
                         font: labelFont, color: labelColor, ctx: ctx)
            }
            drawText(value, at: CGPoint(x: leftX, y: y + labelSize * 1.1),
                     font: valueFont, color: valueColor, maxWidth: colW, ctx: ctx)
            y += lineH + labelSize * 1.1
        }

        // ── Draw right column ──────────────────────────────────────────────
        y = rect.minY + pad
        for (label, value) in rightRows {
            if !label.isEmpty {
                drawText(label, at: CGPoint(x: rightX, y: y),
                         font: labelFont, color: labelColor, ctx: ctx)
            }
            drawText(value, at: CGPoint(x: rightX, y: y + labelSize * 1.1),
                     font: valueFont, color: valueColor, maxWidth: colW, ctx: ctx)
            y += lineH + labelSize * 1.1
        }

        // ── Director's note — full width at bottom ─────────────────────────
        if hasNote {
            let noteY = rect.maxY - pad - valueSize * 3
            // Amber label
            drawText("DIR. NOTE", at: CGPoint(x: leftX, y: noteY),
                     font: labelFont, color: accentColor, ctx: ctx)
            drawText(info.directorNote,
                     at: CGPoint(x: leftX, y: noteY + labelSize * 1.2),
                     font: valueFont, color: UIColor(white: 0.88, alpha: 1),
                     maxWidth: rect.width - pad * 2, ctx: ctx)
        }

        // ── Thin top separator inside strip ───────────────────────────────
        UIColor(white: 0.18, alpha: 1).setFill()
        ctx.fill(CGRect(x: rect.minX + pad, y: rect.minY + pad * 0.5,
                        width: rect.width - pad * 2, height: 0.5 * scale))

        // ── Center divider between columns ────────────────────────────────
        UIColor(white: 0.15, alpha: 1).setFill()
        ctx.fill(CGRect(x: rightX - pad * 0.5, y: rect.minY + pad,
                        width: 0.5 * scale, height: rect.height - pad * 2))
    }

    // MARK: - Text drawing helper

    private static func drawText(_ text: String,
                                  at origin: CGPoint,
                                  font: UIFont,
                                  color: UIColor,
                                  maxWidth: CGFloat = .infinity,
                                  ctx: CGContext) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color
        ]
        let str = NSAttributedString(string: text, attributes: attrs)
        let boundingW = maxWidth == .infinity ? 2000 : maxWidth
        let bounds = str.boundingRect(
            with: CGSize(width: boundingW, height: 1000),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            context: nil)

        // UIKit text draws in flipped coords; we push/pop a transform.
        ctx.saveGState()
        ctx.translateBy(x: origin.x, y: origin.y + bounds.height)
        ctx.scaleBy(x: 1, y: -1)
        str.draw(with: CGRect(origin: .zero, size: CGSize(width: boundingW, height: bounds.height + 4)),
                 options: [.usesLineFragmentOrigin, .usesFontLeading],
                 context: nil)
        ctx.restoreGState()
    }

    // MARK: - Helpers

    private static func compassPoint(_ deg: Double) -> String {
        let dirs = ["N","NNE","NE","ENE","E","ESE","SE","SSE",
                    "S","SSW","SW","WSW","W","WNW","NW","NNW"]
        let idx = Int((deg / 22.5).rounded()) % 16
        return dirs[max(0, min(idx, 15))]
    }
}

// MARK: - Convenience builder from Capture + Project

extension ContactSheetInfo {
    init(capture: Capture, project: Project) {
        self.scene      = capture.scene
        self.shot       = capture.shot
        self.intExt     = capture.intExt
        self.dayNight   = capture.dayNight
        self.directorNote = capture.directorNote
        self.sceneLabel = capture.sceneLabel

        self.lensName       = capture.lensName
        self.focalLengthMM  = capture.focalLengthMM
        self.lensSetName    = capture.lensSetName

        self.latitude     = capture.latitude
        self.longitude    = capture.longitude
        self.headingDeg   = capture.headingDeg
        self.locationNote = project.locationNote

        self.productionTitle    = project.productionTitle
        self.productionCompany  = project.productionCompany
        self.projectName        = project.name
        self.director           = project.director
        self.dp                 = project.dp
        self.firstAC            = project.firstAC
        self.gaffer             = project.gaffer
        self.keyGrip            = project.keyGrip
        self.productionDesigner = project.productionDesigner
        self.artDirector        = project.artDirector
        self.scriptSupervisor   = project.scriptSupervisor

        self.captureDate = capture.createdAt
    }
}
