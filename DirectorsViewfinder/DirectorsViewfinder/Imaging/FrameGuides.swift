//
//  FrameGuides.swift
//  DirectorsViewfinder
//
//  Frame guide overlays that sit on top of the main framing overlay.
//  Guides are independent of the primary aspect ratio — they show secondary
//  reference frames (social cuts, rule-of-thirds, centre marks, etc.) as
//  dashed lines drawn inside the active cinema frame.
//
//  Usage:
//    FrameGuideOverlay(guides: selectedGuides, activeFrame: frameRect, colors: palette)
//
//  AspectRatioPickerSheet and FrameGuidePickerSheet are also defined here.
//

import SwiftUI

// MARK: - Frame Guide Definition

struct FrameGuide: Identifiable, Hashable {
    let id: String
    let name: String
    let subtitle: String
    let category: String

    /// Returns the rect of this guide inside a given active-frame rect.
    /// The guide is always centred within the active frame.
    func guideRect(in frame: CGRect) -> CGRect? {
        switch id {
        case "9:16":
            // Vertical 9:16 centred in the frame
            let h = frame.height
            let w = h * 9 / 16
            guard w <= frame.width else { return nil }
            return CGRect(x: frame.midX - w/2, y: frame.minY, width: w, height: h)
        case "4:5":
            let h = frame.height
            let w = h * 4 / 5
            guard w <= frame.width else { return nil }
            return CGRect(x: frame.midX - w/2, y: frame.minY, width: w, height: h)
        case "1:1":
            let s = min(frame.width, frame.height)
            return CGRect(x: frame.midX - s/2, y: frame.midY - s/2, width: s, height: s)
        case "4:3":
            let h = frame.height
            let w = h * 4 / 3
            guard w <= frame.width else { return nil }
            return CGRect(x: frame.midX - w/2, y: frame.minY, width: w, height: h)
        case "16:9":
            // If main ratio is wider than 16:9, show 16:9 inset
            let w = frame.width
            let h = w * 9 / 16
            guard h <= frame.height else { return nil }
            return CGRect(x: frame.minX, y: frame.midY - h/2, width: w, height: h)
        default:
            return nil  // non-rect guides handled separately in draw
        }
    }

    static let all: [FrameGuide] = [
        // Social / vertical
        FrameGuide(id: "9:16",   name: "9:16 Vertical",    subtitle: "TikTok · Reels · Shorts",   category: "Social"),
        FrameGuide(id: "4:5",    name: "4:5 Portrait",     subtitle: "Instagram feed portrait",     category: "Social"),
        FrameGuide(id: "1:1",    name: "1:1 Square",       subtitle: "Instagram / social square",   category: "Social"),
        // Reference frames
        FrameGuide(id: "4:3",    name: "4:3 Reference",    subtitle: "Academy / broadcast SD",      category: "Reference"),
        FrameGuide(id: "16:9",   name: "16:9 Reference",   subtitle: "HD broadcast inset",          category: "Reference"),
        // Composition aids
        FrameGuide(id: "thirds", name: "Rule of Thirds",   subtitle: "3×3 composition grid",        category: "Composition"),
        FrameGuide(id: "center", name: "Centre Cross",     subtitle: "Horizontal + vertical axis",  category: "Composition"),
        FrameGuide(id: "phi",    name: "Phi Grid",         subtitle: "Golden ratio grid",           category: "Composition"),
    ]
}

// MARK: - Per-guide colours

/// Session-only guide colours. Every guide starts with a distinct high-contrast colour.
enum FrameGuideColorStore {
    static let defaults: [String: String] = [
        "9:16":   "#FF9F0A", // orange
        "4:5":    "#FF375F", // pink-red
        "1:1":    "#BF5AF2", // purple
        "4:3":    "#64D2FF", // cyan
        "16:9":   "#0A84FF", // blue
        "thirds": "#30D158", // green
        "center": "#FFD60A", // yellow
        "phi":    "#FF66CC", // magenta
    ]

    /// Deliberately finite: the guide picker shows only this clean colour grid.
    static let palette: [String] = [
        "#FFFFFF", "#D1D1D6", "#8E8E93", "#48484A", "#FFD60A", "#FF9F0A",
        "#FF453A", "#FF375F", "#FF66CC", "#BF5AF2", "#5E5CE6", "#0A84FF",
        "#64D2FF", "#40C8E0", "#30D158", "#63E6BE", "#ACD46A", "#A2845E",
    ]

    static func color(for guideID: String, in colors: [String: String]) -> Color {
        Color(frameGuideHex: colors[guideID] ?? defaults[guideID] ?? "#FFFFFF")
    }

    static func uiColor(for guideID: String, in colors: [String: String]) -> UIColor {
        let hex = colors[guideID] ?? defaults[guideID] ?? "#FFFFFF"
        let value = UInt64(hex.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16) ?? 0xFFFFFF
        return UIColor(
            red: CGFloat((value >> 16) & 0xFF) / 255,
            green: CGFloat((value >> 8) & 0xFF) / 255,
            blue: CGFloat(value & 0xFF) / 255,
            alpha: 1
        )
    }
}

// MARK: - Raster guide renderer (gallery exports and PDF reports)

enum FrameGuideRasterRenderer {
    static func draw(guides: [FrameGuide], colors: [String: String], in rect: CGRect,
                     context: CGContext) {
        context.saveGState()
        defer { context.restoreGState() }

        let lineWidth = max(1, rect.width / 1_200)
        for guide in guides {
            let color = FrameGuideColorStore.uiColor(for: guide.id, in: colors)
                .withAlphaComponent(0.8)
            context.setStrokeColor(color.cgColor)
            context.setLineWidth(lineWidth)
            context.setLineDash(phase: 0, lengths: [lineWidth * 6, lineWidth * 5])

            switch guide.id {
            case "thirds":
                drawGrid(fractions: [1.0 / 3.0, 2.0 / 3.0], in: rect, context: context)
            case "center":
                context.move(to: CGPoint(x: rect.minX, y: rect.midY))
                context.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
                context.move(to: CGPoint(x: rect.midX, y: rect.minY))
                context.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
                context.strokePath()
            case "phi":
                drawGrid(fractions: [0.382, 0.618], in: rect, context: context)
            default:
                if let guideRect = guide.guideRect(in: rect) {
                    context.stroke(guideRect)
                }
            }
        }

        drawLegend(guides: guides, colors: colors, in: rect, context: context)
    }

    private static func drawGrid(fractions: [CGFloat], in rect: CGRect, context: CGContext) {
        for fraction in fractions {
            let x = rect.minX + rect.width * fraction
            let y = rect.minY + rect.height * fraction
            context.move(to: CGPoint(x: x, y: rect.minY))
            context.addLine(to: CGPoint(x: x, y: rect.maxY))
            context.move(to: CGPoint(x: rect.minX, y: y))
            context.addLine(to: CGPoint(x: rect.maxX, y: y))
        }
        context.strokePath()
    }

    private static func drawLegend(guides: [FrameGuide], colors: [String: String], in rect: CGRect,
                                   context: CGContext) {
        guard !guides.isEmpty else { return }
        let fontSize = max(9, rect.width * 0.011)
        let rowHeight = fontSize * 1.65
        let left = rect.minX + fontSize
        var y = rect.minY + fontSize

        for guide in guides {
            let font = UIFont.monospacedSystemFont(ofSize: fontSize, weight: .semibold)
            let text = guide.name as NSString
            let textSize = text.size(withAttributes: [.font: font])
            let pillRect = CGRect(x: left, y: y, width: textSize.width + fontSize * 2.4,
                                  height: rowHeight)
            UIColor.black.withAlphaComponent(0.58).setFill()
            UIBezierPath(roundedRect: pillRect, cornerRadius: rowHeight / 2).fill()

            let dotRect = CGRect(x: pillRect.minX + fontSize * 0.6,
                                 y: pillRect.midY - fontSize * 0.3,
                                 width: fontSize * 0.6, height: fontSize * 0.6)
            FrameGuideColorStore.uiColor(for: guide.id, in: colors).setFill()
            UIBezierPath(ovalIn: dotRect).fill()
            text.draw(at: CGPoint(x: pillRect.minX + fontSize * 1.5,
                                  y: pillRect.midY - textSize.height / 2),
                      withAttributes: [.font: font, .foregroundColor: UIColor.white.withAlphaComponent(0.9)])
            y += rowHeight + fontSize * 0.3
        }
    }
}

private extension Color {
    init(frameGuideHex hex: String) {
        let value = UInt64(hex.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16) ?? 0xFFFFFF
        self.init(
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255
        )
    }

}

// MARK: - Frame Guide Overlay

/// Draws all selected frame guides inside the given active frame rect.
struct FrameGuideOverlay: View {
    let guides: [FrameGuide]
    let activeFrame: CGRect   // the rect of the cinema frame on screen (from FOVEngine.cropRect)
    let colors: [String: String]

    var body: some View {
        Canvas { ctx, _ in
            for guide in guides {
                let color = guideColor(guide)
                switch guide.id {
                case "thirds":
                    drawGrid(ctx, frame: activeFrame, cols: 3, rows: 3,
                             color: color.opacity(0.55), lineWidth: 0.9)
                case "center":
                    drawCenterCross(ctx, frame: activeFrame, color: color)
                case "phi":
                    drawPhiGrid(ctx, frame: activeFrame, color: color)
                default:
                    if let rect = guide.guideRect(in: activeFrame) {
                        drawDashedRect(ctx, rect: rect, color: color, lineWidth: 1.35)
                    }
                }
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }

    // MARK: Drawing helpers

    private func guideColor(_ guide: FrameGuide) -> Color {
        FrameGuideColorStore.color(for: guide.id, in: colors)
    }

    private func drawDashedRect(_ ctx: GraphicsContext, rect: CGRect,
                                 color: Color, lineWidth: CGFloat) {
        ctx.stroke(
            Path(rect),
            with: .color(color.opacity(0.75)),
            style: StrokeStyle(lineWidth: lineWidth, dash: [6, 5])
        )
    }

    private func drawGrid(_ ctx: GraphicsContext, frame: CGRect,
                           cols: Int, rows: Int, color: Color, lineWidth: CGFloat) {
        var path = Path()
        for i in 1..<cols {
            let x = frame.minX + frame.width * CGFloat(i) / CGFloat(cols)
            path.move(to: CGPoint(x: x, y: frame.minY))
            path.addLine(to: CGPoint(x: x, y: frame.maxY))
        }
        for i in 1..<rows {
            let y = frame.minY + frame.height * CGFloat(i) / CGFloat(rows)
            path.move(to: CGPoint(x: frame.minX, y: y))
            path.addLine(to: CGPoint(x: frame.maxX, y: y))
        }
        ctx.stroke(path, with: .color(color), lineWidth: lineWidth)
    }

    private func drawCenterCross(_ ctx: GraphicsContext, frame: CGRect, color: Color) {
        var path = Path()
        path.move(to: CGPoint(x: frame.minX, y: frame.midY))
        path.addLine(to: CGPoint(x: frame.maxX, y: frame.midY))
        path.move(to: CGPoint(x: frame.midX, y: frame.minY))
        path.addLine(to: CGPoint(x: frame.midX, y: frame.maxY))
        ctx.stroke(path, with: .color(color.opacity(0.5)),
                   style: StrokeStyle(lineWidth: 0.75, dash: [4, 6]))
    }

    private func drawPhiGrid(_ ctx: GraphicsContext, frame: CGRect, color: Color) {
        // Phi (~0.618) vertical and horizontal lines — 4 lines total
        let phi: CGFloat = 0.618
        let offsets: [CGFloat] = [1 - phi, phi]
        var path = Path()
        for f in offsets {
            let x = frame.minX + frame.width  * f
            let y = frame.minY + frame.height * f
            path.move(to: CGPoint(x: x, y: frame.minY))
            path.addLine(to: CGPoint(x: x, y: frame.maxY))
            path.move(to: CGPoint(x: frame.minX, y: y))
            path.addLine(to: CGPoint(x: frame.maxX, y: y))
        }
        ctx.stroke(path, with: .color(color.opacity(0.5)),
                   style: StrokeStyle(lineWidth: 0.75, dash: [4, 6]))
    }
}

// MARK: - Aspect Ratio Picker Sheet

struct AspectRatioPickerSheet: View {
    @Binding var selected: AspectRatio
    /// When non-nil, only these ratios are offered (anamorphic hard lock). The
    /// first entry is the native desqueeze and is shown as the recommended default.
    var allowed: [AspectRatio]? = nil
    @Environment(\.dismiss) private var dismiss

    private var grouped: [(String, [AspectRatio])] {
        if let allowed {
            return [("Available for this lens", allowed)]
        }
        return Dictionary(grouping: AspectRatio.all, by: \.category)
            .sorted { categoryOrder($0.key) < categoryOrder($1.key) }
            .map { ($0.key, $0.value) }
    }

    private func categoryOrder(_ cat: String) -> Int {
        switch cat {
        case "Academy & Square": return 0
        case "Flat":             return 1
        case "Scope & Anamorphic": return 2
        default:                 return 9
        }
    }

    var body: some View {
        NavigationStack {
            List {
                ForEach(grouped, id: \.0) { category, ratios in
                    Section(category) {
                        ForEach(ratios) { ar in
                            Button {
                                selected = ar
                                dismiss()
                            } label: {
                                HStack(spacing: 16) {
                                    // Visual frame thumbnail
                                    let thumbW: CGFloat = 52
                                    let thumbH: CGFloat = max(thumbW / CGFloat(ar.ratio), 6)
                                    ZStack {
                                        RoundedRectangle(cornerRadius: 2)
                                            .fill(Color.dvAmber.opacity(0.12))
                                        RoundedRectangle(cornerRadius: 2)
                                            .stroke(Color.dvAmber.opacity(0.7), lineWidth: 1)
                                    }
                                    .frame(width: thumbW, height: min(thumbH, 38))
                                    .frame(width: thumbW, height: 38)

                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(ar.id.hasPrefix("ana")
                                             ? String(format: "%.2f:1", ar.ratio)
                                             : ar.id + ":1")
                                            .font(.system(size: 15, weight: .semibold))
                                            .foregroundStyle(.primary)
                                        Text(ar.name.components(separatedBy: "(").last?
                                            .replacingOccurrences(of: ")", with: "") ?? ar.name)
                                            .font(.system(size: 12))
                                            .foregroundStyle(.secondary)
                                    }

                                    Spacer()

                                    if selected.id == ar.id {
                                        Image(systemName: "checkmark")
                                            .foregroundStyle(Color.accentColor)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Aspect Ratio")
            .navigationBarTitleDisplayMode(.inline)
            .preferredColorScheme(.dark)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

// MARK: - Frame Guide Picker Sheet

struct FrameGuidePickerSheet: View {
    @Binding var selected: Set<String>   // set of guide IDs
    @Binding var colors: [String: String]
    @State private var editingColorGuideID: String?
    @Environment(\.dismiss) private var dismiss

    private let colorColumns = Array(repeating: GridItem(.flexible(), spacing: 6), count: 6)

    private var grouped: [(String, [FrameGuide])] {
        Dictionary(grouping: FrameGuide.all, by: \.category)
            .sorted { categoryOrder($0.key) < categoryOrder($1.key) }
            .map { ($0.key, $0.value) }
    }

    private func categoryOrder(_ cat: String) -> Int {
        switch cat {
        case "Social":      return 0
        case "Reference":   return 1
        case "Composition": return 2
        default:            return 9
        }
    }

    var body: some View {
        NavigationStack {
            List {
                ForEach(grouped, id: \.0) { category, guides in
                    Section(category) {
                        ForEach(guides) { guide in
                            VStack(spacing: 10) {
                                HStack(spacing: 12) {
                                    Button {
                                        if selected.contains(guide.id) {
                                            selected.remove(guide.id)
                                        } else {
                                            selected.insert(guide.id)
                                        }
                                    } label: {
                                        HStack(spacing: 14) {
                                            // Guide icon
                                            RoundedRectangle(cornerRadius: 3)
                                                .stroke(guideColor(guide).opacity(0.8),
                                                        style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                                                .frame(width: guideIconW(guide), height: 28)
                                                .frame(width: 40)

                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(guide.name)
                                                    .font(.system(size: 15, weight: .semibold))
                                                    .foregroundStyle(.primary)
                                                Text(guide.subtitle)
                                                    .font(.system(size: 12))
                                                    .foregroundStyle(.secondary)
                                            }

                                            Spacer()

                                            if selected.contains(guide.id) {
                                                Image(systemName: "checkmark")
                                                    .foregroundStyle(Color.accentColor)
                                            }
                                        }
                                    }
                                    .buttonStyle(.plain)

                                    Button {
                                        withAnimation(.easeInOut(duration: 0.18)) {
                                            editingColorGuideID = editingColorGuideID == guide.id
                                                ? nil : guide.id
                                        }
                                    } label: {
                                        RoundedRectangle(cornerRadius: 5)
                                            .fill(guideColor(guide))
                                            .frame(width: 28, height: 28)
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 5)
                                                    .stroke(.white.opacity(0.7), lineWidth: 1.5)
                                            )
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("Choose color for \(guide.name)")
                                }

                                if editingColorGuideID == guide.id {
                                    LazyVGrid(columns: colorColumns, spacing: 6) {
                                        ForEach(FrameGuideColorStore.palette, id: \.self) { hex in
                                            Button {
                                                colors[guide.id] = hex
                                                withAnimation(.easeInOut(duration: 0.18)) {
                                                    editingColorGuideID = nil
                                                }
                                            } label: {
                                                RoundedRectangle(cornerRadius: 4)
                                                    .fill(Color(frameGuideHex: hex))
                                                    .aspectRatio(1, contentMode: .fit)
                                                    .overlay {
                                                        if colors[guide.id] == hex {
                                                            RoundedRectangle(cornerRadius: 4)
                                                                .stroke(.white, lineWidth: 3)
                                                                .padding(2)
                                                        }
                                                    }
                                            }
                                            .buttonStyle(.plain)
                                            .accessibilityLabel("Set \(guide.name) color")
                                        }
                                    }
                                    .padding(.vertical, 6)
                                    .transition(.opacity.combined(with: .move(edge: .top)))
                                }
                            }
                        }
                    }
                }

                if !selected.isEmpty {
                    Section {
                        Button(role: .destructive) {
                            selected.removeAll()
                        } label: {
                            Label("Remove All Guides", systemImage: "xmark.circle")
                        }
                    }
                }

            }
            .navigationTitle("Frame Guides")
            .navigationBarTitleDisplayMode(.inline)
            .preferredColorScheme(.dark)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func guideColor(_ guide: FrameGuide) -> Color {
        FrameGuideColorStore.color(for: guide.id, in: colors)
    }

    private func guideIconW(_ guide: FrameGuide) -> CGFloat {
        switch guide.id {
        case "9:16":  return 16
        case "4:5":   return 22
        case "1:1":   return 28
        case "4:3":   return 37
        case "16:9":  return 40
        default:      return 40
        }
    }
}
