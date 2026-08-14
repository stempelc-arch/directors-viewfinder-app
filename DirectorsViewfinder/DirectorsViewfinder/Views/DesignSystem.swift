//
//  DesignSystem.swift
//  DirectorsViewfinder
//
//  Shared design tokens and reusable components for a premium dark-cinematic UI.
//

import SwiftUI

// MARK: - Gallery arrangement

/// Shared ordering used by the camera Gallery and the iPad Tether gallery.
/// Keeping the comparison here prevents the two apps from drifting apart.
enum GalleryArrangeOrder: String, CaseIterable, Identifiable {
    case scene = "Scene"
    case newest = "Newest"
    case oldest = "Oldest"

    var id: String { rawValue }

    func sorted<Item>(
        _ items: [Item],
        scene: (Item) -> String,
        shot: (Item) -> String,
        createdAt: (Item) -> Date,
        id: (Item) -> UUID
    ) -> [Item] {
        items.sorted { lhs, rhs in
            switch self {
            case .newest:
                if createdAt(lhs) != createdAt(rhs) { return createdAt(lhs) > createdAt(rhs) }
            case .oldest:
                if createdAt(lhs) != createdAt(rhs) { return createdAt(lhs) < createdAt(rhs) }
            case .scene:
                let lhsScene = normalized(scene(lhs))
                let rhsScene = normalized(scene(rhs))
                let lhsShot = normalized(shot(lhs))
                let rhsShot = normalized(shot(rhs))
                let lhsIncomplete = lhsScene.isEmpty || lhsShot.isEmpty
                let rhsIncomplete = rhsScene.isEmpty || rhsShot.isEmpty

                // A capture missing either slate field stays ahead of fully
                // slated captures, as requested. Within each tier, use natural
                // ordering so Scene 2 precedes Scene 10.
                if lhsIncomplete != rhsIncomplete { return lhsIncomplete }
                let sceneResult = lhsScene.localizedStandardCompare(rhsScene)
                if sceneResult != .orderedSame { return sceneResult == .orderedAscending }
                let shotResult = lhsShot.localizedStandardCompare(rhsShot)
                if shotResult != .orderedSame { return shotResult == .orderedAscending }
                if createdAt(lhs) != createdAt(rhs) { return createdAt(lhs) > createdAt(rhs) }
            }
            return id(lhs).uuidString < id(rhs).uuidString
        }
    }

    private func normalized(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Compact, brand-matched menu shared by both gallery toolbars.
struct DVArrangeByMenu: View {
    @Binding var selection: GalleryArrangeOrder
    var iconOnly = false
    var showsTitle = false

    var body: some View {
        Menu {
            ForEach(GalleryArrangeOrder.allCases) { option in
                Button {
                    selection = option
                } label: {
                    Label(option.rawValue,
                          systemImage: selection == option ? "checkmark" : optionIcon(option))
                }
            }
        } label: {
            if iconOnly {
                Image(systemName: "arrow.up.arrow.down.circle")
            } else {
                Label(showsTitle ? "Arrange by: \(selection.rawValue)" : selection.rawValue,
                      systemImage: "arrow.up.arrow.down")
                    .font(.system(size: 13, weight: .semibold))
            }
        }
        .foregroundStyle(Color.dvAmber)
        .accessibilityLabel("Arrange by")
        .accessibilityValue(selection.rawValue)
        .help("Arrange by \(selection.rawValue)")
    }

    private func optionIcon(_ option: GalleryArrangeOrder) -> String {
        switch option {
        case .scene: return "rectangle.3.group"
        case .newest: return "arrow.down"
        case .oldest: return "arrow.up"
        }
    }
}

// MARK: - Colors

extension Color {
    /// Warm amber accent — the primary brand colour.
    static let dvAmber   = Color(red: 1.0,  green: 0.62, blue: 0.10)
    /// Deep background — richer than pure black.
    static let dvBg      = Color(red: 0.07, green: 0.07, blue: 0.08)
    /// Slightly elevated surface (cards, sheets).
    static let dvSurface = Color(red: 0.12, green: 0.12, blue: 0.13)
    /// Subtle separator / divider.
    static let dvDivider = Color.white.opacity(0.08)
    /// Muted secondary label.
    static let dvMuted   = Color.white.opacity(0.45)
}

// MARK: - Typography modifiers

extension View {
    func dvTitle() -> some View {
        self.font(.system(.title2, design: .default, weight: .semibold))
            .foregroundStyle(.white)
    }
    func dvHeadline() -> some View {
        self.font(.system(.headline, design: .default, weight: .semibold))
            .foregroundStyle(.white)
    }
    func dvCaption() -> some View {
        self.font(.system(.caption, design: .default, weight: .medium))
            .foregroundStyle(Color.dvMuted)
    }
}

// MARK: - Card background

struct DVCard: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(Color.dvSurface)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

extension View {
    func dvCard() -> some View { modifier(DVCard()) }
}

// MARK: - Pill chip (for focal lengths, mode toggles, etc.)

struct DVChip: View {
    /// Extra color coding while a mode constrains the chip row (e.g. Stand In):
    /// `.enabled` = usable under the active mode (green), `.blocked` =
    /// unavailable (red). `.neutral` is the normal amber/white look.
    enum Tint { case neutral, enabled, blocked }

    let label: String
    let isSelected: Bool
    var tint: Tint = .neutral
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 13, weight: .semibold))
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(background)
                .foregroundStyle(foreground)
                .clipShape(Capsule())
                .overlay {
                    if tint != .neutral && !isSelected {
                        Capsule().strokeBorder(
                            tint == .enabled ? Color.green.opacity(0.45)
                                             : Color.red.opacity(0.4),
                            lineWidth: 1)
                    }
                }
        }
        .buttonStyle(.plain)
        .animation(.easeInOut(duration: 0.15), value: isSelected)
    }

    private var background: Color {
        if isSelected { return .dvAmber }
        switch tint {
        case .neutral: return .white.opacity(0.10)
        case .enabled: return .green.opacity(0.14)
        case .blocked: return .red.opacity(0.12)
        }
    }

    private var foreground: Color {
        if isSelected { return .black }
        return tint == .blocked ? .red.opacity(0.75) : .white
    }
}

// MARK: - Section header

struct DVSectionHeader: View {
    let title: String
    var body: some View {
        Text(title.uppercased())
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(Color.dvMuted)
            .kerning(1.2)
            .padding(.horizontal, 4)
    }
}

// MARK: - Shutter button

struct DVShutterButton: View {
    let diameter: CGFloat
    let isDisabled: Bool
    var action: () -> Void

    init(diameter: CGFloat = 72, isDisabled: Bool = false, action: @escaping () -> Void) {
        self.diameter = diameter
        self.isDisabled = isDisabled
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .stroke(Color.white.opacity(0.35), lineWidth: 3)
                    .frame(width: diameter + 12, height: diameter + 12)
                Circle()
                    .fill(.white)
                    .frame(width: diameter, height: diameter)
            }
        }
        .opacity(isDisabled ? 0.4 : 1)
        .disabled(isDisabled)
        .buttonStyle(.plain)
    }
}

// MARK: - Toast

struct DVToast: View {
    let message: String
    var body: some View {
        // Multi-line warnings (e.g. the Stand In lens list) read better in a
        // rounded rect; single lines keep the capsule look via a large radius.
        Text(message)
            .font(.system(size: 13, weight: .semibold))
            .multilineTextAlignment(.center)
            .padding(.horizontal, 18)
            .padding(.vertical, 11)
            .background(.ultraThinMaterial)
            .clipShape(RoundedRectangle(cornerRadius: message.contains("\n") ? 16 : 22,
                                        style: .continuous))
    }
}

// MARK: - Empty state

struct DVEmptyState: View {
    let icon: String
    let title: String
    let subtitle: String

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(Color.dvAmber.opacity(0.7))
            Text(title)
                .font(.system(.headline, weight: .semibold))
                .foregroundStyle(.white)
            Text(subtitle)
                .font(.caption)
                .foregroundStyle(Color.dvMuted)
                .multilineTextAlignment(.center)
        }
        .padding(40)
        .frame(maxWidth: .infinity)
    }
}
