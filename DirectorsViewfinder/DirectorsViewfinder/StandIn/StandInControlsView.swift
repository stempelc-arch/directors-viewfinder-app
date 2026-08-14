//
//  StandInControlsView.swift
//  DirectorsViewfinder
//
//  HUD overlay for the Stand In AR feature.
//
//  Layout:
//   Top-left:  X close button
//   Top-right: trash (clear all)
//   Top-centre: title + count
//   Right side: + button to enter placement mode, delete selected figure button
//   Bottom:    height control | silhouette picker | D-pad (when figure selected)
//

import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

/// Controls-only overlay — sits on top of the persistent StandInARView in the viewfinder.
struct StandInControlsOverlay: View {
    @ObservedObject var manager: StandInManager
    @EnvironmentObject var units: UnitsManager
    /// Persistent reminder under the title while a grade is selected — the AR
    /// live view is ungraded but the LUT is still baked into every capture.
    var lutNote: String? = nil
    let onDismiss: () -> Void

    var body: some View {
        // Use real UIKit window insets — SwiftUI safe area is bypassed by ignoresSafeArea parents
        WindowSafeAreaReader { safe in
            AnyView(
                ZStack {
                    // Top bar + bottom bar
                    VStack(spacing: 0) {
                        topBar
                            .padding(.top, safe.top + 6)
                            .padding(.horizontal, safe.leading + 16)
                            .padding(.trailing, safe.trailing + 16)
                        Spacer()
                        if manager.isPlacing {
                            placementHint.padding(.bottom, 8)
                        } else if !manager.hasSelection && manager.figureCount > 0 {
                            tapHint.padding(.bottom, 8)
                        }
                        bottomBar
                            .padding(.horizontal, safe.leading + 16)
                            .padding(.trailing, safe.trailing + 16)
                            .padding(.bottom, safe.bottom + 6)
                    }

                    // Left-side action buttons — padded by real leading inset
                    HStack(alignment: .center, spacing: 0) {
                        VStack(spacing: 16) {
                            Spacer()
                            circleButton(icon: "plus",
                                         color: manager.isPlacing ? Color.dvAmber : .white,
                                         iconColor: .black) {
                                manager.isPlacing.toggle()
                            }
                            if manager.hasSelection {
                                circleButton(icon: "person.fill.xmark",
                                             color: .red.opacity(0.85),
                                             iconColor: .white) {
                                    manager.deleteSelected()
                                }
                                .transition(.scale.combined(with: .opacity))
                            }
                            circleButton(icon: "power",
                                         color: .white.opacity(0.15),
                                         iconColor: .white) {
                                onDismiss()
                                manager.deactivate()
                            }
                            Spacer().frame(height: safe.bottom + 110)
                        }
                        .padding(.leading, safe.leading + 12)
                        .animation(.easeInOut(duration: 0.2), value: manager.hasSelection)
                        Spacer()
                    }
                }
                .ignoresSafeArea()
            )
        }
    }

    // MARK: - Top bar

    private var topBar: some View {
        HStack {
            // Hide controls (AR stays active)
            Button { onDismiss() } label: {
                Image(systemName: "chevron.down.circle.fill")
                    .font(.system(size: 30))
                    .foregroundStyle(.white.opacity(0.9))
                    .shadow(radius: 4)
            }
            Spacer()
            VStack(spacing: 2) {
                Text("STAND IN")
                    .font(.system(size: 12, weight: .bold)).kerning(1.5)
                    .foregroundStyle(Color.dvAmber)
                Text(manager.figureCount == 0 ? "tap floor to place" : "\(manager.figureCount) placed")
                    .font(.system(size: 10)).foregroundStyle(.white.opacity(0.6))
                if let note = lutNote {
                    Text(note)
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(Color.dvAmber.opacity(0.85))
                        .shadow(radius: 2)
                }
            }
            Spacer()
            // Clear figures only
            Button { manager.clearAll() } label: {
                Image(systemName: "trash.circle.fill")
                    .font(.system(size: 30))
                    .foregroundStyle(manager.figureCount > 0
                                     ? Color.red.opacity(0.8) : .white.opacity(0.2))
                    .shadow(radius: 4)
            }
            .disabled(manager.figureCount == 0)
        }
    }

    // MARK: - Hints

    private var placementHint: some View {
        Text("Tap the floor to place a stand-in")
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(.white.opacity(0.85))
            .padding(.horizontal, 20).padding(.vertical, 8)
            .background(Color.dvAmber.opacity(0.85))
            .clipShape(Capsule())
            .shadow(radius: 4)
    }

    private var tapHint: some View {
        Group {
            if manager.figureCount > 0 {
                Text("Tap a figure to select it")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.5))
                    .padding(.horizontal, 16).padding(.vertical, 6)
                    .background(.ultraThinMaterial)
                    .clipShape(Capsule())
            }
        }
    }

    // MARK: - Bottom bar

    private var bottomBar: some View {
        VStack(spacing: 10) {
            if manager.hasSelection {
                dpad.transition(.move(edge: .bottom).combined(with: .opacity))
            }

            VStack(spacing: 10) {
                // Height row
                HStack(spacing: 12) {
                    heightControl
                    Spacer()
                }

                Divider().background(Color.dvDivider)

                // Silhouette picker row
                silhouettePicker
            }
            .padding(14)
            .background(.ultraThinMaterial)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .animation(.easeInOut(duration: 0.2), value: manager.hasSelection)
    }

    // MARK: - Silhouette picker

    private var silhouettePicker: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                // Built-in image silhouettes
                ForEach(StandInManager.builtInSilhouettes) { sil in
                    let isSelected = manager.customImage == nil
                                  && manager.selectedBuiltInIndex == sil.id
                    Button {
                        manager.customImage = nil
                        manager.selectedBuiltInIndex = sil.id
                    } label: {
                        VStack(spacing: 4) {
                            Image(uiImage: sil.thumbnail)
                                .resizable()
                                .scaledToFit()
                                .frame(width: 32, height: 44)
                                .background(Color.white.opacity(0.05))
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6)
                                        .strokeBorder(isSelected ? Color.dvAmber : .clear, lineWidth: 2)
                                )
                            Text(sil.name)
                                .font(.system(size: 9, weight: .medium))
                                .foregroundStyle(isSelected ? Color.dvAmber : .white.opacity(0.5))
                                .lineLimit(1)
                        }
                        .frame(width: 48)
                    }
                }

                // Custom image slot
                if let custom = manager.customImage {
                    Button { manager.customImage = nil;  } label: {
                        VStack(spacing: 4) {
                            Image(uiImage: custom)
                                .resizable()
                                .scaledToFit()
                                .frame(width: 32, height: 44)
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6)
                                        .strokeBorder(Color.dvAmber, lineWidth: 2)
                                )
                                .overlay(alignment: .topTrailing) {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.system(size: 12))
                                        .foregroundStyle(.white)
                                        .offset(x: 4, y: -4)
                                }
                            Text("Custom")
                                .font(.system(size: 9, weight: .medium))
                                .foregroundStyle(Color.dvAmber)
                        }
                        .frame(width: 48)
                    }
                }

                // Divider
                Rectangle().fill(Color.dvDivider).frame(width: 1, height: 40)

                // Import from Photos
                PhotosPickerButton(manager: manager)

                // Import from Files
                FilePickerButton(manager: manager)
            }
        }
    }

    // MARK: - D-pad

    private var dpad: some View {
        VStack(spacing: 0) {
            dpadButton(icon: "chevron.up")    { manager.nudge(SIMD3(0, 0,  0.10)) }
            HStack(spacing: 0) {
                dpadButton(icon: "chevron.left")  { manager.nudge(SIMD3(-0.10, 0, 0)) }
                // Centre label
                Text("MOVE")
                    .font(.system(size: 9, weight: .bold)).kerning(1)
                    .foregroundStyle(.white.opacity(0.5))
                    .frame(width: 48, height: 48)
                dpadButton(icon: "chevron.right") { manager.nudge(SIMD3( 0.10, 0, 0)) }
            }
            dpadButton(icon: "chevron.down")  { manager.nudge(SIMD3(0, 0, -0.10)) }
        }
        .background(.ultraThinMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .frame(maxWidth: 150)
        .frame(maxWidth: .infinity, alignment: .center)
    }

    private func dpadButton(icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Color.dvAmber)
                .frame(width: 48, height: 48)
        }
    }

    // MARK: - Height control

    private var heightControl: some View {
        HStack(spacing: 10) {
            Image(systemName: "person.fill")
                .font(.system(size: 13)).foregroundStyle(Color.dvAmber)

            Button {
                if units.isMetric { manager.adjustHeightCM(by: -1) }
                else { let t = totalInches - 1; if t >= 36 { manager.setHeight(feet: t/12, inches: t%12) } }
            } label: {
                Image(systemName: "minus").font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white).frame(width: 28, height: 28)
                    .background(Color.white.opacity(0.12)).clipShape(Circle())
            }

            Text(units.isMetric
                 ? String(format: "%.0fcm", manager.activeHeightCM)
                 : "\(manager.heightFeet)′\(manager.heightInches)″")
                .font(.system(size: 15, weight: .bold).monospacedDigit())
                .foregroundStyle(Color.dvAmber)
                .frame(minWidth: 52, alignment: .center)

            Button {
                if units.isMetric { manager.adjustHeightCM(by: 1) }
                else { let t = totalInches + 1; if t <= 108 { manager.setHeight(feet: t/12, inches: t%12) } }
            } label: {
                Image(systemName: "plus").font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white).frame(width: 28, height: 28)
                    .background(Color.white.opacity(0.12)).clipShape(Circle())
            }
        }
    }

    private var totalInches: Int { manager.heightFeet * 12 + manager.heightInches }

    // MARK: - Helper

    private func circleButton(icon: String, color: Color, iconColor: Color,
                               action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(iconColor)
                .frame(width: 44, height: 44)
                .background(color)
                .clipShape(Circle())
                .shadow(radius: 4)
        }
    }
}

// MARK: - Photos picker

private struct PhotosPickerButton: View {
    @ObservedObject var manager: StandInManager
    @State private var item: PhotosPickerItem?

    var body: some View {
        PhotosPicker(selection: $item, matching: .images, photoLibrary: .shared()) {
            VStack(spacing: 4) {
                Image(systemName: "photo.on.rectangle")
                    .font(.system(size: 18))
                    .foregroundStyle(Color.dvAmber)
                    .frame(width: 32, height: 44)
                    .background(Color.dvAmber.opacity(0.12))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                Text("Photos")
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(.white.opacity(0.6))
            }
            .frame(width: 48)
        }
        .onChange(of: item) { _, newItem in
            Task {
                if let data = try? await newItem?.loadTransferable(type: Data.self),
                   let img = UIImage(data: data) {
                    await MainActor.run {
                        
                        manager.customImage = img
                    }
                }
            }
        }
    }
}

// MARK: - Files picker

private struct FilePickerButton: View {
    @ObservedObject var manager: StandInManager
    @State private var show = false

    var body: some View {
        Button { show = true } label: {
            VStack(spacing: 4) {
                Image(systemName: "folder")
                    .font(.system(size: 18))
                    .foregroundStyle(Color.dvAmber)
                    .frame(width: 32, height: 44)
                    .background(Color.dvAmber.opacity(0.12))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                Text("Files")
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(.white.opacity(0.6))
            }
            .frame(width: 48)
        }
        .sheet(isPresented: $show) {
            DocumentImagePicker { img in
                
                manager.customImage = img
            }
        }
    }
}

// MARK: - Document picker

struct DocumentImagePicker: UIViewControllerRepresentable {
    let onPick: (UIImage) -> Void
    func makeCoordinator() -> Coord { Coord(onPick: onPick) }
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let vc = UIDocumentPickerViewController(forOpeningContentTypes: [.png, .jpeg, .image])
        vc.delegate = context.coordinator
        vc.allowsMultipleSelection = false
        return vc
    }
    func updateUIViewController(_ vc: UIDocumentPickerViewController, context: Context) {}

    final class Coord: NSObject, UIDocumentPickerDelegate {
        let onPick: (UIImage) -> Void
        init(onPick: @escaping (UIImage) -> Void) { self.onPick = onPick }
        func documentPicker(_ c: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            guard let url = urls.first,
                  url.startAccessingSecurityScopedResource(),
                  let data = try? Data(contentsOf: url),
                  let img = UIImage(data: data) else { return }
            url.stopAccessingSecurityScopedResource()
            DispatchQueue.main.async { self.onPick(img) }
        }
    }
}
