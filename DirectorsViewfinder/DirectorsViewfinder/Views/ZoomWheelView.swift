//
//  ZoomWheelView.swift
//  DirectorsViewfinder
//
//  A horizontal scrub wheel for zoom lenses.
//  Drag left → tele, drag right → wide.
//  Tick marks evenly spaced; an amber needle marks the current focal length.
//

import SwiftUI

struct ZoomWheelView: View {
    let wideEndMM: Double
    let teleEndMM: Double
    /// Current focal length — caller owns the state via binding.
    @Binding var focalLengthMM: Double
    /// Focals below this are unusable (e.g. wider than Stand In's AR camera):
    /// the drag clamps here instead of at the wide end, and the blocked
    /// segment of the track renders red. nil = full range usable.
    var restrictedBelowMM: Double? = nil

    // Scales the drag translation to mm — lower = slower/finer control.
    // Range mapped across ~280pt (typical landscape panel width) feels natural.
    private var sensitivity: Double { (teleEndMM - wideEndMM) / 280.0 }

    @GestureState private var dragStartFocal: Double? = nil

    /// Lowest focal the drag may reach — the restriction floor when one is set.
    private var effectiveWideMM: Double {
        guard let floor = restrictedBelowMM else { return wideEndMM }
        return min(max(floor, wideEndMM), teleEndMM)
    }

    private var fraction: Double {
        guard teleEndMM > wideEndMM else { return 0 }
        return (focalLengthMM - wideEndMM) / (teleEndMM - wideEndMM)
    }

    /// Track fraction covered by the blocked (too-wide) segment.
    private var restrictedFraction: Double {
        guard teleEndMM > wideEndMM, restrictedBelowMM != nil else { return 0 }
        return (effectiveWideMM - wideEndMM) / (teleEndMM - wideEndMM)
    }

    var body: some View {
        VStack(spacing: 6) {
            // ── Readout ──────────────────────────────────────────────────
            HStack(spacing: 4) {
                Text("\(Int(wideEndMM))")
                    .font(.system(size: 10, weight: .medium).monospacedDigit())
                    .foregroundStyle(Color.dvMuted)
                Spacer()
                Text("\(Int(focalLengthMM))mm")
                    .font(.system(size: 17, weight: .bold).monospacedDigit())
                    .foregroundStyle(Color.dvAmber)
                    .contentTransition(.numericText())
                    .animation(.easeOut(duration: 0.08), value: Int(focalLengthMM))
                Spacer()
                Text("\(Int(teleEndMM))")
                    .font(.system(size: 10, weight: .medium).monospacedDigit())
                    .foregroundStyle(Color.dvMuted)
            }
            .padding(.horizontal, 6)

            // ── Wheel track ──────────────────────────────────────────────
            GeometryReader { geo in
                let w = geo.size.width
                ZStack(alignment: .leading) {

                    // Track background
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(Color.white.opacity(0.08))
                        .frame(height: 36)

                    // Filled portion
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(Color.dvAmber.opacity(0.18))
                        .frame(width: max(8, CGFloat(fraction) * w), height: 36)

                    // Blocked segment (below the restriction floor) — red zone
                    // with a divider at the floor. Drawn over the amber fill so
                    // the unusable range always reads red.
                    if restrictedFraction > 0 {
                        Rectangle()
                            .fill(Color.red.opacity(0.22))
                            .frame(width: CGFloat(restrictedFraction) * w, height: 36)
                        Rectangle()
                            .fill(Color.red.opacity(0.8))
                            .frame(width: 2, height: 36)
                            .offset(x: CGFloat(restrictedFraction) * (w - 2))
                    }

                    // Tick marks
                    tickMarks(width: w)

                    // Needle
                    Rectangle()
                        .fill(Color.dvAmber)
                        .frame(width: 2, height: 36)
                        .offset(x: CGFloat(fraction) * (w - 2))
                        .animation(.easeOut(duration: 0.05), value: fraction)
                }
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                .gesture(
                    DragGesture(minimumDistance: 1)
                        .updating($dragStartFocal) { _, state, _ in
                            if state == nil { state = focalLengthMM }
                        }
                        .onChanged { value in
                            let base = dragStartFocal ?? focalLengthMM
                            let delta = value.translation.width * sensitivity
                            focalLengthMM = (base + delta).clamped(to: effectiveWideMM...teleEndMM)
                        }
                )
            }
            .frame(height: 36)
        }
    }

    // MARK: - Tick marks

    @ViewBuilder
    private func tickMarks(width: CGFloat) -> some View {
        // Draw ~12 ticks across the range
        let count = 12
        Canvas { context, size in
            for i in 0...count {
                let x = CGFloat(i) / CGFloat(count) * size.width
                let isMajor = i == 0 || i == count || i == count / 2
                let h: CGFloat = isMajor ? 14 : 8
                let path = Path { p in
                    p.move(to:    CGPoint(x: x, y: (size.height - h) / 2))
                    p.addLine(to: CGPoint(x: x, y: (size.height + h) / 2))
                }
                context.stroke(path,
                               with: .color(Color.white.opacity(isMajor ? 0.3 : 0.15)),
                               lineWidth: isMajor ? 1.5 : 1)
            }
        }
        .frame(height: 36)
        .allowsHitTesting(false)
    }
}

// MARK: - Comparable clamp helper

extension Comparable {
    fileprivate func clamped(to range: ClosedRange<Self>) -> Self {
        min(max(self, range.lowerBound), range.upperBound)
    }
}

// MARK: - Preview

#Preview {
    @Previewable @State var focal: Double = 35
    ZoomWheelView(wideEndMM: 18, teleEndMM: 80, focalLengthMM: $focal)
        .padding()
        .background(Color.black)
}
