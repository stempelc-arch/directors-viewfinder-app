//
//  SlateCardComponents.swift
//  DirectorsViewfinder
//
//  Shared film-clapper "slate" styling for editing a capture's production
//  metadata — used by the post-capture Review screen AND the iPad Tether
//  companion editor, so the two stay visually and behaviorally identical by
//  construction: a style or field-option change here updates both at once.
//

import SwiftUI

// MARK: - Clapper stripe header

/// Diagonal black/white clapperboard stripes drawn across the top of a slate card.
struct SlateClapperStripes: View {
    var body: some View {
        Canvas { ctx, size in
            let w = size.height            // 45° slope, stripe ≈ one bar high
            let count = Int((size.width + size.height) / w) + 2
            for i in 0..<count {
                let x = CGFloat(i) * w - size.height
                var p = Path()
                p.move(to: CGPoint(x: x, y: size.height))
                p.addLine(to: CGPoint(x: x + size.height, y: 0))
                p.addLine(to: CGPoint(x: x + size.height + w, y: 0))
                p.addLine(to: CGPoint(x: x + w, y: size.height))
                p.closeSubpath()
                ctx.fill(p, with: .color(i % 2 == 0 ? .white : .black))
            }
        }
        .frame(maxWidth: .infinity)
    }
}

// MARK: - Card chrome

/// The clapperboard card: stripe header + a dark rounded panel for the fields.
struct SlateCard<Content: View>: View {
    private let content: Content
    init(@ViewBuilder content: () -> Content) { self.content = content() }

    var body: some View {
        VStack(spacing: 0) {
            SlateClapperStripes().frame(height: 26)
            VStack(alignment: .leading, spacing: 18) { content }
                .padding(18)
        }
        .background(Color(white: 0.10))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .stroke(Color.white.opacity(0.12), lineWidth: 1))
    }
}

// MARK: - Field label

struct SlateFieldLabel: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .bold, design: .monospaced))
            .tracking(1.5)
            .foregroundStyle(.white.opacity(0.55))
    }
}

// MARK: - Read-only header field (Production / Director / DP)

struct SlateHeaderField: View {
    let label: String
    let value: String
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            SlateFieldLabel(text: label)
            Text(value.isEmpty ? "—" : value)
                .font(.system(size: 16, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Scene / shot stepping math

/// Pure scene/shot counters shared by the viewfinder slate sheet and Review:
/// scenes are numeric strings (minimum 1), shots are base-26 letter counters
/// (A→B … Z→AA). One implementation so every surface steps the same way.
enum SlateCounter {

    /// A→B, B→C … Z→AA, AA→AB …; empty → "A".
    static func advanceShot(_ shot: String) -> String {
        guard !shot.isEmpty else { return "A" }
        var chars = Array(shot.uppercased())
        var i = chars.count - 1
        while i >= 0 {
            guard let ascii = chars[i].asciiValue else { return shot }
            if chars[i] < "Z" {
                chars[i] = Character(UnicodeScalar(ascii + 1))
                return String(chars)
            }
            chars[i] = "A"
            i -= 1
        }
        return "A" + String(chars)
    }

    /// B→A, AA→Z …; "A" stays "A" (can't go below A), empty stays empty.
    static func decrementShot(_ shot: String) -> String {
        guard !shot.isEmpty else { return shot }
        let upper = shot.uppercased()
        if upper == "A" { return upper }
        var chars = Array(upper)
        var i = chars.count - 1
        while i >= 0 {
            guard let ascii = chars[i].asciiValue else { return shot }
            if chars[i] > "A" {
                chars[i] = Character(UnicodeScalar(ascii - 1))
                return String(chars)
            }
            chars[i] = "Z"
            i -= 1
        }
        // All letters rolled under (e.g. AA→Z): drop the leading digit.
        return chars.count > 1 ? String(chars.dropFirst()) : upper
    }

    /// "12"→"13"; empty → "1".
    static func advanceScene(_ scene: String) -> String {
        let n = Int(scene.trimmingCharacters(in: .whitespaces)) ?? 0
        return "\(n + 1)"
    }

    /// "13"→"12", floored at 1.
    static func decrementScene(_ scene: String) -> String {
        let n = Int(scene.trimmingCharacters(in: .whitespaces)) ?? 1
        return "\(max(1, n - 1))"
    }
}

// MARK: - Big digit entry with −/+ steppers (Scene / Shot)

/// The big clapper digit box with inline −/+ stepper buttons — type a value
/// or step it (via `SlateCounter`). Shared by the viewfinder slate sheet and
/// Review so scene/shot entry looks and behaves the same everywhere.
struct SlateStepperDigitField: View {
    let label: String
    @Binding var text: String
    var placeholder: String = ""
    var keyboard: UIKeyboardType = .default
    var onIncrement: () -> Void
    var onDecrement: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SlateFieldLabel(text: label)
            HStack(spacing: 0) {
                TextField(placeholder, text: $text)
                    .keyboardType(keyboard)
                    .textInputAutocapitalization(.characters)
                    .disableAutocorrection(true)
                    .font(.system(size: 30, weight: .heavy, design: .rounded))
                    .foregroundStyle(.white)
                    .tint(Color.dvAmber)
                    .padding(.leading, 12)
                stepButton("minus", action: onDecrement)
                Rectangle()
                    .fill(Color.white.opacity(0.10))
                    .frame(width: 1, height: 24)
                stepButton("plus", action: onIncrement)
                    .padding(.trailing, 4)
            }
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(Color.black.opacity(0.35))
            .clipShape(RoundedRectangle(cornerRadius: 8))
        }
    }

    private func stepButton(_ systemName: String, action: @escaping () -> Void) -> some View {
        Button {
            action()
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        } label: {
            Image(systemName: systemName)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white.opacity(0.7))
                .frame(width: 40, height: 52)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Big-digit dropdown (Scene / Shot on the companion — pick an already-
// used value rather than free-type, with a "New…" escape hatch for a value
// that hasn't been shot yet)

/// Same big rounded digit box as `SlateStepperDigitField`, but the value is chosen
/// from a `confirmationDialog` (not typed) — for a companion device picking
/// among scene/shot numbers the camera has already recorded. A "New…" entry
/// (when `customEntry` is set) prompts for a value not in the list yet, via
/// `.alert` (matches the pattern `SlateChipSheet` uses to add a location).
/// Uses `confirmationDialog`, not `Menu`, for the same ScrollView hit-testing
/// reason documented on `SlateDialogField`.
struct SlateDigitDropdownField: View {
    struct CustomEntry {
        var buttonTitle: String = "New…"
        var promptTitle: String
        var placeholder: String = ""
        var keyboard: UIKeyboardType = .default
    }

    let label: String
    @Binding var value: String
    var placeholder: String = ""
    var noneTitle: String = "—"
    let options: [String]
    var dialogTitle: String = ""
    var customEntry: CustomEntry? = nil

    @State private var showDialog = false
    @State private var showCustomAlert = false
    @State private var customText = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SlateFieldLabel(text: label)
            Button {
                showDialog = true
            } label: {
                Text(value.isEmpty ? placeholder : value)
                    .font(.system(size: 30, weight: .heavy, design: .rounded))
                    .foregroundStyle(value.isEmpty ? .white.opacity(0.3) : .white)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                    .background(Color.black.opacity(0.35))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .confirmationDialog(dialogTitle.isEmpty ? label : dialogTitle, isPresented: $showDialog, titleVisibility: .visible) {
                Button(noneTitle) { value = "" }
                ForEach(options, id: \.self) { option in
                    Button(option) { value = option }
                }
                if let customEntry {
                    Button(customEntry.buttonTitle) {
                        customText = ""
                        showCustomAlert = true
                    }
                }
            }
            .alert(customEntry?.promptTitle ?? "New Value", isPresented: $showCustomAlert) {
                TextField(customEntry?.placeholder ?? "", text: $customText)
                    .keyboardType(customEntry?.keyboard ?? .default)
                Button("Cancel", role: .cancel) {}
                Button("Set") {
                    let trimmed = customText.trimmingCharacters(in: .whitespaces)
                    if !trimmed.isEmpty { value = trimmed }
                }
            }
        }
    }
}

// MARK: - Pill-segmented selection (INT/EXT, TIME)

struct SlatePillField: View {
    let label: String
    @Binding var selection: String
    /// (display title, stored value)
    let options: [(String, String)]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SlateFieldLabel(text: label)
            HStack(spacing: 6) {
                ForEach(options, id: \.1) { title, value in
                    Button {
                        selection = value
                    } label: {
                        Text(title)
                            .font(.system(size: 14, weight: .bold, design: .rounded))
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .allowsTightening(true)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(selection == value ? Color.dvAmber : Color.black.opacity(0.35))
                            .foregroundStyle(selection == value ? .black : .white)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }
}

// MARK: - Dropdown via confirmationDialog (Location)

/// A full-width value + chevron row that opens a `confirmationDialog` action
/// sheet, NOT a `Menu`: a full-width Menu label with a Spacer hit-tests
/// unreliably inside a ScrollView (both Review and the Tether companion host
/// this field in one).
struct SlateDialogField: View {
    let label: String
    @Binding var value: String
    var noneTitle: String = "None"
    let options: [String]
    var dialogTitle: String = ""
    /// Optional trailing dialog entry (e.g. "Add New…") that runs a caller
    /// action instead of picking a value. nil hides it.
    var customTitle: String = "Add New…"
    var onCustom: (() -> Void)? = nil
    /// Called before the dialog opens (e.g. to dismiss the keyboard).
    var onOpen: () -> Void = {}

    @State private var showDialog = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SlateFieldLabel(text: label)
            Button {
                onOpen()
                showDialog = true
            } label: {
                HStack {
                    Text(value.isEmpty ? "—" : value)
                        .font(.system(size: 16, weight: .semibold, design: .rounded))
                        .foregroundStyle(value.isEmpty ? .white.opacity(0.5) : .white)
                        .lineLimit(1)
                    Spacer()
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.5))
                }
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, minHeight: 48)
                .background(Color.black.opacity(0.35))
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .confirmationDialog(dialogTitle.isEmpty ? label : dialogTitle, isPresented: $showDialog, titleVisibility: .visible) {
                Button(noneTitle) { value = "" }
                ForEach(options, id: \.self) { option in
                    Button(option) { value = option }
                }
                if let onCustom {
                    Button(customTitle) { onCustom() }
                }
            }
        }
    }
}

// MARK: - Multi-line note field (Director's Note)

struct SlateNoteField: View {
    let label: String
    @Binding var text: String
    var placeholder: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SlateFieldLabel(text: label)
            TextField(placeholder, text: $text, axis: .vertical)
                .font(.system(size: 16, design: .rounded))
                .foregroundStyle(.white)
                .lineLimit(1...3)
                .disableAutocorrection(true)
                .padding(.horizontal, 12).padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.black.opacity(0.35))
                .clipShape(RoundedRectangle(cornerRadius: 8))
        }
    }
}
