//
//  WindowSafeArea.swift
//  DirectorsViewfinder
//
//  Reads the real UIWindow safe area insets directly from UIKit.
//  Use this inside views that live inside .ignoresSafeArea() parents,
//  where SwiftUI's own safeAreaInsets environment value returns zero.
//

import SwiftUI
import UIKit

/// Returns the current key window's safe area insets as a SwiftUI EdgeInsets.
/// Always reflects the current device orientation.
struct WindowSafeAreaReader: View {
    let content: (EdgeInsets) -> AnyView

    var body: some View {
        GeometryReader { _ in
            content(currentInsets)
        }
    }

    private var currentInsets: EdgeInsets {
        let ui = UIApplication.shared
            .connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first?
            .windows
            .first { $0.isKeyWindow }?
            .safeAreaInsets ?? .zero

        return EdgeInsets(top: ui.top, leading: ui.left,
                          bottom: ui.bottom, trailing: ui.right)
    }
}
