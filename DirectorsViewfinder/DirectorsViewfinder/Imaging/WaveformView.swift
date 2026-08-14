//
//  WaveformView.swift
//  DirectorsViewfinder
//

import SwiftUI

enum WaveformMode: String, CaseIterable {
    case luma    = "LUMA"
    case rgb     = "RGB OVERLAY"
}

struct WaveformView: View {
    /// Prebuilt trace images (rendered off the main thread by CameraManager).
    let lumaImage: CGImage?
    let rgbImage: CGImage?
    @Binding var mode: WaveformMode

    private var traceImage: CGImage? {
        mode == .luma ? lumaImage : rgbImage
    }

    var body: some View {
        GeometryReader { _ in
            ZStack(alignment: .topLeading) {
                Canvas { ctx, size in
                    drawGraticule(ctx, size: size)
                    if let img = traceImage {
                        let image = Image(decorative: img, scale: 1, orientation: .up)
                        var layer = ctx
                        layer.blendMode = .plusLighter
                        layer.draw(image, in: CGRect(origin: .zero, size: size))
                    }
                }

                // Label + tap hint
                VStack {
                    HStack {
                        Text(mode.rawValue)
                            .font(ScopeStyle.titleFont())
                            .foregroundStyle(ScopeStyle.labelColor)
                            .padding(6)
                        Spacer()
                        Text("TAP TO TOGGLE")
                            .font(ScopeStyle.subFont())
                            .foregroundStyle(.white.opacity(0.25))
                            .padding(6)
                    }
                    Spacer()
                }
            }
        }
        .onTapGesture {
            mode = mode == .luma ? .rgb : .luma
        }
    }

    // MARK: - Graticule

    private func drawGraticule(_ ctx: GraphicsContext, size: CGSize) {
        var path = Path()
        for (level, label) in ScopeStyle.levels {
            let y = size.height - level * size.height
            path.move(to: CGPoint(x: 0, y: y))
            path.addLine(to: CGPoint(x: size.width, y: y))

            let attrs = AttributeContainer([
                .font: ScopeStyle.graticuleUIFont(),
                .foregroundColor: ScopeStyle.graticuleLabel
            ])
            ctx.draw(Text(AttributedString(label, attributes: attrs)),
                     at: CGPoint(x: 18, y: y - 6))
        }
        ctx.stroke(path, with: .color(ScopeStyle.gridFaint), lineWidth: 0.5)
    }
}
