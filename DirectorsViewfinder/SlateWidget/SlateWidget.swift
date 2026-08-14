//
//  SlateWidget.swift
//  SlateWidget
//
//  A production-slate home screen widget for the last-opened project.
//  Reads the SlateWidgetSnapshot the app writes into the App Group container;
//  the app pushes timeline reloads whenever the snapshot changes, so the
//  timeline policy is `.never`.
//
//  Tap targets: the captures cell links to the project gallery, the REC button
//  links straight into the project's viewfinder; anywhere else opens the gallery.
//

import SwiftUI
import WidgetKit

// MARK: - Timeline

struct SlateEntry: TimelineEntry {
    let date: Date
    let snapshot: SlateWidgetSnapshot?
    let logo: UIImage?
    let thumbnail: UIImage?

    static func current() -> SlateEntry {
        let snapshot = SlateWidgetStore.load()
        let logo = SlateWidgetStore.loadLogoPNG().flatMap(UIImage.init(data:))
        let thumbnail = SlateWidgetStore.loadThumbnailJPEG().flatMap(UIImage.init(data:))
        return SlateEntry(date: .now, snapshot: snapshot, logo: logo, thumbnail: thumbnail)
    }

    static var sample: SlateEntry {
        SlateEntry(
            date: .now,
            snapshot: SlateWidgetSnapshot(
                projectID: UUID(),
                productionTitle: "Midnight Run",
                captureCount: 24,
                updatedAt: .now
            ),
            logo: nil,
            thumbnail: nil
        )
    }
}

struct SlateProvider: TimelineProvider {
    func placeholder(in context: Context) -> SlateEntry { .sample }

    func getSnapshot(in context: Context, completion: @escaping (SlateEntry) -> Void) {
        completion(context.isPreview ? .sample : .current())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<SlateEntry>) -> Void) {
        completion(Timeline(entries: [.current()], policy: .never))
    }
}

// MARK: - Widget

struct SlateWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: SlateWidgetStore.widgetKind, provider: SlateProvider()) { entry in
            SlateWidgetView(entry: entry)
                .containerBackground(for: .widget) { Slate.background }
        }
        .configurationDisplayName("Production Slate")
        .description("The last project you opened — captures, crew, and a record button.")
        .supportedFamilies([.systemLarge])
        .contentMarginsDisabled()
    }
}

// MARK: - Palette

private enum Slate {
    // Lightened from near-black so all-black production logos stay visible.
    static let background = Color(red: 0.15, green: 0.15, blue: 0.16)
    static let amber = Color(red: 1.0, green: 0.62, blue: 0.10)
    static let recRed = Color(red: 0.95, green: 0.23, blue: 0.19)
    static let hairline = Color.white.opacity(0.14)
    static let label = Color.white.opacity(0.45)
    static let well = Color.white.opacity(0.06)
}

// MARK: - Root view

struct SlateWidgetView: View {
    let entry: SlateEntry

    var body: some View {
        VStack(spacing: 0) {
            ClapperBar(height: 26)
            if let snapshot = entry.snapshot {
                LargeSlate(snapshot: snapshot, logo: entry.logo, thumbnail: entry.thumbnail)
                    // Any tap outside the two Link regions opens the gallery.
                    .widgetURL(SlateDeepLink.gallery(projectID: snapshot.projectID).url)
            } else {
                emptySlate
            }
        }
    }

    private var emptySlate: some View {
        VStack(alignment: .leading, spacing: 8) {
            SlateRow(label: "PROD.", value: "—")
            Text("Open a project in Director's Viewfinder to fill the slate.")
                .font(.caption)
                .foregroundStyle(Slate.label)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
    }
}

// MARK: - Large

private struct LargeSlate: View {
    let snapshot: SlateWidgetSnapshot
    let logo: UIImage?
    let thumbnail: UIImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SlateHeaderRow(snapshot: snapshot, logo: logo, compact: false)
                .padding([.top, .horizontal], 16)

            // The whole middle belongs to the last capture: edge-to-edge width
            // (outside the content padding), centered vertically in whatever
            // space the header/footer leave. Tap opens the gallery.
            Link(destination: SlateDeepLink.gallery(projectID: snapshot.projectID).url) {
                CaptureThumbWell(thumbnail: thumbnail, height: 150, fullWidth: true)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .padding(.vertical, 10)

            HStack(spacing: 12) {
                Link(destination: SlateDeepLink.gallery(projectID: snapshot.projectID).url) {
                    CapturesCell(count: snapshot.captureCount, compact: false)
                }
                Spacer(minLength: 0)
                Link(destination: SlateDeepLink.viewfinder(projectID: snapshot.projectID).url) {
                    RecButton(compact: false)
                }
            }
            .padding([.horizontal, .bottom], 16)
        }
    }
}

// MARK: - Slate pieces

/// The striped clapper stick pair across the top.
private struct ClapperBar: View {
    let height: CGFloat

    var body: some View {
        VStack(spacing: 2) {
            StripeBand(phase: 0)
            StripeBand(phase: 0.5)
        }
        .frame(height: height)
        .background(Color.black)
    }
}

/// One band of 45° alternating charcoal/white stripes.
private struct StripeBand: View {
    /// Fraction of a stripe period to shift, so the two sticks interleave.
    let phase: CGFloat

    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.white.opacity(0.92)))
            let period = size.height * 2.4
            let slant = size.height   // 45° lean
            var x = -period + phase * period
            while x < size.width + period {
                var stripe = Path()
                stripe.move(to: CGPoint(x: x, y: size.height))
                stripe.addLine(to: CGPoint(x: x + slant, y: 0))
                stripe.addLine(to: CGPoint(x: x + slant + period / 2, y: 0))
                stripe.addLine(to: CGPoint(x: x + period / 2, y: size.height))
                stripe.closeSubpath()
                context.fill(stripe, with: .color(Slate.background))
                x += period
            }
        }
    }
}

/// Small "LABEL  VALUE" pair, slate-style.
private struct SlateRow: View {
    let label: String
    let value: String
    var big = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(label)
                .font(.system(size: big ? 11 : 9, weight: .semibold))
                .kerning(0.8)
                .foregroundStyle(Slate.label)
            Text(value.isEmpty ? "—" : value.uppercased())
                .font(.system(size: big ? 17 : 12, weight: .bold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
    }
}

/// The slate's header: PRODUCTION title + SCENE + SHOT as equal fields sitting
/// on ONE shared engraved rule (the line runs under all three), logo at the
/// right. Scene/shot are unboxed and match the title's size and font.
private struct SlateHeaderRow: View {
    let snapshot: SlateWidgetSnapshot
    let logo: UIImage?
    let compact: Bool

    private var hasSlateIDs: Bool {
        !(snapshot.scene ?? "").isEmpty || !(snapshot.shot ?? "").isEmpty
    }

    var body: some View {
        HStack(alignment: .top, spacing: compact ? 10 : 12) {
            VStack(alignment: .leading, spacing: compact ? 2 : 3) {
                // .bottom anchors every value to the shared rule below.
                HStack(alignment: .bottom, spacing: compact ? 12 : 16) {
                    field(label: compact ? "PROD." : "PRODUCTION",
                          value: snapshot.productionTitle, flexible: true)
                    Spacer(minLength: compact ? 8 : 10)
                    if hasSlateIDs {
                        field(label: "SCENE", value: snapshot.scene ?? "")
                        field(label: "SHOT", value: snapshot.shot ?? "")
                    }
                }
                Rectangle().fill(Slate.hairline).frame(height: 1)
            }
            LogoWell(logo: logo, side: compact ? 34 : 56)
        }
    }

    private func field(label: String, value: String, flexible: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: compact ? 1 : 2) {
            Text(label)
                .font(.system(size: 9, weight: .semibold))
                .kerning(1.0)
                .foregroundStyle(Slate.label)
            Text(value.isEmpty ? "—" : value.uppercased())
                .font(.system(size: compact ? 17 : 22, weight: .bold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(flexible ? 0.6 : 1)
        }
    }
}

/// The last-capture thumbnail, shown at the capture's OWN cinema aspect ratio
/// with square corners (it's a film frame, not an app card). A viewfinder
/// placeholder keeps the layout stable when the project has no captures yet.
private struct CaptureThumbWell: View {
    let thumbnail: UIImage?
    let height: CGFloat
    var fullWidth = false

    var body: some View {
        if let thumbnail {
            // fullWidth: width-led — spans the full widget, height follows the
            // capture's own aspect (scaledToFit still bounds it if space runs
            // out). Inline (medium): height-led beside the captures cell.
            Image(uiImage: thumbnail)
                .resizable()
                .scaledToFit()   // the image defines its shape — no crop, no letterbox
                .frame(maxWidth: fullWidth ? .infinity : nil,
                       maxHeight: fullWidth ? nil : height,
                       alignment: .center)
        } else {
            ZStack {
                Rectangle().fill(Slate.well)
                Image(systemName: "camera.viewfinder")
                    .font(.system(size: height * 0.4))
                    .foregroundStyle(Slate.label)
            }
            .frame(width: fullWidth ? nil : height * 16 / 9, height: height)
            .frame(maxWidth: fullWidth ? .infinity : nil)
        }
    }
}

/// Capture count cell — tap target for the project gallery.
private struct CapturesCell: View {
    let count: Int
    let compact: Bool

    var body: some View {
        HStack(spacing: 8) {
            Text("\(count)")
                .font(.system(size: compact ? 22 : 28, weight: .heavy))
                .foregroundStyle(Slate.amber)
            VStack(alignment: .leading, spacing: 1) {
                Text(count == 1 ? "CAPTURE" : "CAPTURES")
                    .font(.system(size: 9, weight: .semibold))
                    .kerning(0.8)
                    .foregroundStyle(.white)
                Text("View gallery")
                    .font(.system(size: 9))
                    .foregroundStyle(Slate.label)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, compact ? 6 : 9)
        .background(RoundedRectangle(cornerRadius: 10).fill(Slate.well))
    }
}

/// REC button — tap target for the project's viewfinder.
private struct RecButton: View {
    let compact: Bool

    var body: some View {
        HStack(spacing: 7) {
            Circle()
                .fill(Slate.recRed)
                .frame(width: compact ? 10 : 12, height: compact ? 10 : 12)
            Text("REC")
                .font(.system(size: compact ? 13 : 15, weight: .heavy))
                .kerning(1.0)
                .foregroundStyle(.white)
        }
        .padding(.horizontal, compact ? 14 : 18)
        .padding(.vertical, compact ? 9 : 12)
        .background(Capsule().fill(Slate.recRed.opacity(0.18)))
        .overlay(Capsule().stroke(Slate.recRed.opacity(0.7), lineWidth: 1))
    }
}

/// The production-logo spot: the uploaded logo drawn directly on the slate
/// (no backing well — the lightened background carries black logos), or a
/// placeholder film mark.
private struct LogoWell: View {
    let logo: UIImage?
    let side: CGFloat

    var body: some View {
        Group {
            if let logo {
                Image(uiImage: logo)
                    .resizable()
                    .scaledToFit()
            } else {
                Image(systemName: "film")
                    .font(.system(size: side * 0.4))
                    .foregroundStyle(Slate.label)
            }
        }
        .frame(width: side, height: side)
    }
}

