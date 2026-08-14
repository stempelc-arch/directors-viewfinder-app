//
//  DirectorsViewfinderApp.swift
//  DirectorsViewfinder
//

import SwiftUI
import SwiftData
import UIKit

// MARK: - Root view
//
// Custom tab bar built in SwiftUI so we have full control over visibility.
// The Viewfinder tab gets the full screen with no tab bar chrome.

/// Single source of truth for the app's destinations. Both the bottom tab bar
/// AND the viewfinder's nav menu read from this, so they can never drift out of
/// sync. `order` defines tab-bar position; `rawValue` is the stable index used
/// by `onNavigate`.
enum AppTab: Int, CaseIterable, Identifiable {
    case projects = 0
    case viewfinder = 1
    case lenses = 2
    case luts = 3
    case gallery = 4

    var id: Int { rawValue }

    /// Label shown in the tab bar.
    var tabLabel: String {
        switch self {
        case .projects: return "Projects"
        case .viewfinder: return "Viewfinder"
        case .lenses: return "Lenses"
        case .luts: return "Luts"
        case .gallery: return "Gallery"
        }
    }

    /// Label shown in the viewfinder nav menu (slightly more descriptive).
    var menuLabel: String {
        switch self {
        case .projects: return "Projects"
        case .viewfinder: return "Viewfinder"
        case .lenses: return "Lenses"
        case .luts: return "LUTs"
        case .gallery: return "Gallery"
        }
    }

    var icon: String {
        switch self {
        case .projects: return "film.stack"
        case .viewfinder: return "viewfinder"
        case .lenses: return "camera.aperture"
        case .luts: return "camera.filters"
        case .gallery: return "photo.on.rectangle.angled"
        }
    }

    /// Destinations shown in the viewfinder's nav menu — every tab EXCEPT the
    /// viewfinder itself (you're already there, so it'd be redundant).
    static var menuDestinations: [AppTab] {
        allCases.filter { $0 != .viewfinder }
    }
}

struct RootView: View {
    @State private var selectedTab = AppTab.projects.rawValue
    @State private var pendingViewfinderLaunchID: UUID?
    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var companionSync = CompanionSyncHub.shared

    private let tabs = AppTab.allCases

    var body: some View {
        Group {
            if companionSync.role == .companion {
                if let service = companionSync.service {
                    CompanionDashboardView(sync: service)
                } else {
                    ProgressView("Finding camera...")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color.dvBg.ignoresSafeArea())
                        .preferredColorScheme(.dark)
                }
            } else {
                cameraApp
            }
        }
        .onAppear {
            companionSync.startIfNeeded(context: context)
        }
    }

    private var cameraApp: some View {
        ZStack(alignment: .bottom) {
            // ── Tab content ──────────────────────────────────────────────
            Group {
                switch selectedTab {
                case 0:
                    ProjectListView()
                case 1:
                    QuickViewfinderView(onNavigate: { selectTab(rawValue: $0) })
                        .ignoresSafeArea()
                case 2:
                    LensesView()
                case 3:
                    LutsView()
                case 4:
                    GalleryView()
                default:
                    EmptyView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            // ── Custom tab bar — hidden on the Viewfinder tab ──────────
            if selectedTab != AppTab.viewfinder.rawValue {
                customTabBar
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .ignoresSafeArea(edges: .bottom)
        .animation(.easeInOut(duration: 0.2), value: selectedTab)
        .preferredColorScheme(.dark)
        // onChange doesn't fire for the initial tab, so assert the launch tab's
        // orientation lock here — the requestGeometryUpdate settles the window
        // into landscape immediately instead of whenever UIKit gets around to it.
        .onAppear {
            OrientationManager.shared.setLandscapeOnly(selectedTab == AppTab.viewfinder.rawValue)
            consumeCameraControlLaunch()
        }
        .onChange(of: selectedTab) { _, newTab in
            // The viewfinder is landscape-only; everything else allows rotation.
            OrientationManager.shared.setLandscapeOnly(newTab == AppTab.viewfinder.rawValue)
        }
        // Slate widget deep links: dvf://project/<uuid>/(gallery|viewfinder).
        // The router holds the destination; ProjectListView pushes the project.
        .onOpenURL { url in
            if SlateDeepLinkRouter.shared.handle(url) {
                selectedTab = AppTab.projects.rawValue
            }
        }
        // Keep the widget's capture count fresh — re-snapshot the last-opened
        // project whenever the app leaves the foreground.
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background: SlateWidgetBridge.refresh(using: context)
            // The Camera Control intent sets its flag before the app is active;
            // check on every activation so a warm launch routes too. onAppear
            // catches the cold-launch case where the flag beat the first appear.
            case .active: consumeCameraControlLaunch()
            default: break
            }
        }
    }

    /// If the iPhone 16 Camera Control button launched the app, route straight to
    /// the viewfinder of the last-opened project — the same destination as the
    /// widget's REC button, via the same deep-link router.
    private func consumeCameraControlLaunch() {
        guard let link = CameraControlLaunch.consumePendingLaunch() else { return }
        if SlateDeepLinkRouter.shared.handle(link.url) {
            selectedTab = AppTab.projects.rawValue
        }
    }

    private var customTabBar: some View {
        HStack(spacing: 0) {
            ForEach(tabs) { tab in
                Button {
                    selectTab(rawValue: tab.rawValue)
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: tab.icon)
                            .font(.system(size: 20, weight: selectedTab == tab.rawValue ? .semibold : .regular))
                        Text(tab.tabLabel)
                            .font(.system(size: 10, weight: .medium))
                    }
                    .foregroundStyle(selectedTab == tab.rawValue ? Color.dvAmber : .white.opacity(0.45))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                }
            }
        }
        .padding(.bottom, 20)   // safe area inset
        .background(
            Color(red: 0.07, green: 0.07, blue: 0.08)
                .ignoresSafeArea(edges: .bottom)
        )
        .overlay(alignment: .top) {
            Divider().background(Color.white.opacity(0.08))
        }
    }

    /// Landscape is a prerequisite for constructing the viewfinder. If the tab
    /// is swapped first, SwiftUI lays it out in portrait for a frame while UIKit
    /// is still applying the geometry request, producing a visible rotation of
    /// the entire camera UI.
    private func selectTab(rawValue: Int) {
        guard rawValue == AppTab.viewfinder.rawValue else {
            pendingViewfinderLaunchID = nil
            selectedTab = rawValue
            return
        }

        guard selectedTab != rawValue else { return }
        let launchID = UUID()
        pendingViewfinderLaunchID = launchID
        OrientationManager.shared.setLandscapeOnly(true)

        Task { @MainActor in
            await OrientationManager.shared.waitUntilLandscape()
            guard pendingViewfinderLaunchID == launchID else { return }
            pendingViewfinderLaunchID = nil
            selectedTab = rawValue
        }
    }
}

// MARK: - Orientation manager

/// Shared singleton that AppDelegate queries for supported orientations.
/// Set `landscapeOnly = true` when the viewfinder tab is active.
final class OrientationManager {
    static let shared = OrientationManager()
    var landscapeOnly = false  // Projects is the launch tab — start unlocked

    var supportedOrientations: UIInterfaceOrientationMask {
        landscapeOnly ? .landscape : [.portrait, .landscape]
    }

    /// Set the supported orientations and force the live geometry update so the
    /// system rotates immediately. Used by the tab switch AND by the project
    /// viewfinder (which is pushed outside the tab bar, so the tab-based lock in
    /// `RootView` never fires for it).
    func setLandscapeOnly(_ on: Bool) {
        landscapeOnly = on
        let mask: UIInterfaceOrientationMask = on ? .landscape : [.portrait, .landscape]
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .forEach { scene in
                scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask))
                scene.keyWindow?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
            }
    }

    /// Wait briefly for an asynchronous geometry request to become observable.
    /// Presentation still proceeds after the timeout so an unusual scene setup
    /// can never make the Viewfinder button appear unresponsive.
    @MainActor
    func waitUntilLandscape(maximumFrameCount: Int = 45) async {
        for _ in 0..<maximumFrameCount {
            let scenes = UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .filter { $0.activationState != .unattached }

            if scenes.isEmpty || scenes.allSatisfy({ $0.interfaceOrientation.isLandscape }) {
                return
            }
            guard !Task.isCancelled else { return }
            try? await Task.sleep(for: .milliseconds(16))
        }
    }
}

// MARK: - AppDelegate

class AppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        OrientationManager.shared.supportedOrientations
    }
}

// MARK: - App

@main
struct DirectorsViewfinderApp: App {

    @UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    let container: ModelContainer

    init() {
        Self.prepareSharedApplicationSupportDirectory()
        do {
            container = try ModelContainer(
                for: Project.self, LensSet.self, Lens.self, Capture.self, CameraBody.self,
                ProjectLocation.self
            )
        } catch {
            fatalError("Failed to create ModelContainer: \(error)")
        }

        PresetLibrary.seedIfNeeded(container.mainContext)
        DemoProjectSeeder.maintain(container.mainContext)
        DemoProjectSeeder.seed(container.mainContext)
        configureAppearance()

        // Prime the heavy LUT / Core Image caches off the main thread so the first
        // cold-start lens/LUT interaction isn't paying for bundle scans, cube parsing,
        // and GPU kernel compilation all at once.
        ColdStartWarmer.warmInBackground()
    }

    private static func prepareSharedApplicationSupportDirectory() {
        guard let groupURL = FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: SlateWidgetStore.appGroupID)
        else { return }

        let supportURL = groupURL
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Application Support", isDirectory: true)
        try? FileManager.default.createDirectory(at: supportURL, withIntermediateDirectories: true)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(UnitsManager.shared)
        }
        .modelContainer(container)
    }

    // MARK: - UIKit appearance

    private func configureAppearance() {
        // Navigation bar — dark, no translucency
        let navAppearance = UINavigationBarAppearance()
        navAppearance.configureWithOpaqueBackground()
        navAppearance.backgroundColor = UIColor(red: 0.07, green: 0.07, blue: 0.08, alpha: 1)
        navAppearance.titleTextAttributes = [
            .foregroundColor: UIColor.white,
            .font: UIFont.systemFont(ofSize: 17, weight: .semibold)
        ]
        navAppearance.largeTitleTextAttributes = [
            .foregroundColor: UIColor.white,
            .font: UIFont.systemFont(ofSize: 34, weight: .bold)
        ]
        navAppearance.shadowColor = .clear
        UINavigationBar.appearance().standardAppearance = navAppearance
        UINavigationBar.appearance().scrollEdgeAppearance = navAppearance
        UINavigationBar.appearance().compactAppearance = navAppearance
        UINavigationBar.appearance().tintColor = UIColor(red: 1, green: 0.62, blue: 0.1, alpha: 1)

        // Table/list views — dark background
        UITableView.appearance().backgroundColor = UIColor(red: 0.07, green: 0.07, blue: 0.08, alpha: 1)
        UITableView.appearance().separatorColor = UIColor.white.withAlphaComponent(0.08)
    }
}
