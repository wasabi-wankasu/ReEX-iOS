// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import SwiftUI
import SwiftData
import UIKit

// MARK: - Integrated Swift App Module Protocol

/// Conform any standalone SwiftUI app to `ReEXIntegratedAppModule` and register it in
/// `AppHubManager` to integrate it seamlessly into Re:EX's swipe-out App Library drawer.
@MainActor
protocol ReEXIntegratedAppModule {
    var id: String { get }
    var name: String { get }
    var subtitle: String { get }
    var iconName: String { get }
    var accentHex: UInt32 { get }
    func makeRootView() -> AnyView
}

/// Persisted external-app or web shortcut tile that can be added directly from the UI.
struct AppHubShortcut: Identifiable, Codable, Equatable {
    var id: String = UUID().uuidString
    var name: String
    var urlString: String
    var iconName: String
    var accentHex: UInt32
}

/// Descriptor for any Swift module (or Re:EX itself) displayed in the App Library grid.
struct AppHubModuleItem: Identifiable {
    let id: String
    let name: String
    let subtitle: String
    let iconName: String
    let accentHex: UInt32
    let isCoreReEX: Bool
    let isBuiltInManager: Bool
    let viewBuilder: @MainActor () -> AnyView
}

// MARK: - Isolated 120Hz Drawer Motion Store (Zero Re-renders of Underlying Apps)

@MainActor
final class AppHubDrawerMotion: ObservableObject {
    static let shared = AppHubDrawerMotion()

    /// Whether the drawer view hierarchy is mounted on screen (during drag or while open).
    @Published var isPresented: Bool = false
    /// Whether the drawer is logically in its open resting state.
    @Published var isOpen: Bool = false
    /// Horizontal offset from open docked position (`0` = fully open, `drawerSpan` = off-screen right).
    @Published var offsetX: CGFloat = 400
    /// Reference span (`drawerWidth + trailingMargin`) used to compute 0...1 progress.
    @Published var drawerSpan: CGFloat = 384

    private var unmountTask: Task<Void, Never>?

    private init() {}

    var openProgress: CGFloat {
        guard drawerSpan > 1 else { return isOpen ? 1 : 0 }
        return min(max(1.0 - (offsetX / drawerSpan), 0), 1)
    }

    func beginInteractiveDrag(span: CGFloat) -> CGFloat {
        unmountTask?.cancel()
        drawerSpan = span
        if !isPresented {
            offsetX = span
            isPresented = true
            UIImpactFeedbackGenerator(style: .soft).impactOccurred()
        }
        return offsetX
    }

    func updateInteractiveDrag(rawOffset: CGFloat) {
        if rawOffset < 0 {
            // Subtle elastic rubber-band when pulled slightly past full open
            offsetX = rawOffset * 0.16
        } else {
            offsetX = min(rawOffset, drawerSpan)
        }
    }

    func finishInteractiveDrag(shouldOpen: Bool) {
        if shouldOpen {
            open(span: drawerSpan)
        } else {
            close()
        }
    }

    func open(span: CGFloat? = nil) {
        unmountTask?.cancel()
        if let span, span > 0 {
            drawerSpan = span
        }
        if !isPresented {
            offsetX = drawerSpan
            isPresented = true
        }
        isOpen = true
        withAnimation(.interpolatingSpring(stiffness: 360, damping: 33)) {
            offsetX = 0
        }
    }

    func close() {
        guard isPresented || isOpen else { return }
        unmountTask?.cancel()
        isOpen = false
        let target = drawerSpan
        withAnimation(.interpolatingSpring(stiffness: 380, damping: 35)) {
            offsetX = target
        }
        unmountTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 280_000_000)
            guard !Task.isCancelled, let self, !self.isOpen else { return }
            self.isPresented = false
        }
    }

    func toggle() {
        if isOpen {
            close()
        } else {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            open()
        }
    }
}

// MARK: - App Hub State Manager

@MainActor
final class AppHubManager: ObservableObject {
    static let shared = AppHubManager()

    static let coreReEXID = "reex.core"
    static let hubManagerID = "reex.hub.manager"

    @Published var activeModuleID: String = AppHubManager.coreReEXID
    @Published var visitedModuleIDs: Set<String> = [AppHubManager.coreReEXID]
    @Published var showAddShortcutSheet: Bool = false
    @Published var shortcuts: [AppHubShortcut] = []

    /// All registered in-process Swift modules compiled into this single IPA.
    private(set) var integratedModules: [any ReEXIntegratedAppModule] = []

    private let shortcutsKey = "reex_apphub_custom_shortcuts_v1"
    private var idleUnloadTasks: [String: Task<Void, Never>] = [:]
    private var memoryWarningObserver: NSObjectProtocol?
    private var backgroundPurgeObserver: NSObjectProtocol?

    private init() {
        loadShortcuts()
        register(ReTubeIntegratedModule())
        register(ReWatchIntegratedModule())
        register(ReVoiceIntegratedModule())
        register(ReZIPIntegratedModule())
        register(RevolverIntegratedModule())

        memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.purgeIdleBackgroundModules()
            }
        }

        backgroundPurgeObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard AppPreferences.shared.powerSaverModeEnabled else { return }
                self?.purgeIdleBackgroundModules()
            }
        }
    }

    func register(_ module: any ReEXIntegratedAppModule) {
        if !integratedModules.contains(where: { $0.id == module.id }) {
            integratedModules.append(module)
            objectWillChange.send()
        }
    }

    var allModules: [AppHubModuleItem] {
        var list: [AppHubModuleItem] = [
            AppHubModuleItem(
                id: Self.coreReEXID,
                name: "Re:EX",
                subtitle: "音楽・動画",
                iconName: "waveform",
                accentHex: 0x25D1DA,
                isCoreReEX: true,
                isBuiltInManager: false,
                viewBuilder: { AnyView(EmptyView()) }
            )
        ]

        for mod in integratedModules {
            list.append(
                AppHubModuleItem(
                    id: mod.id,
                    name: mod.name,
                    subtitle: mod.subtitle,
                    iconName: mod.iconName,
                    accentHex: mod.accentHex,
                    isCoreReEX: false,
                    isBuiltInManager: false,
                    viewBuilder: { mod.makeRootView() }
                )
            )
        }

        list.append(
            AppHubModuleItem(
                id: Self.hubManagerID,
                name: "統合ハブ",
                subtitle: "管理・連携",
                iconName: "square.grid.2x2.fill",
                accentHex: 0x7B61FF,
                isCoreReEX: false,
                isBuiltInManager: true,
                viewBuilder: { AnyView(AppHubManagerView()) }
            )
        )

        return list
    }

    var activeModule: AppHubModuleItem {
        allModules.first(where: { $0.id == activeModuleID }) ?? allModules[0]
    }

    var isShowingReEX: Bool {
        activeModuleID == Self.coreReEXID
    }

    func openDrawer() {
        AppHubDrawerMotion.shared.open()
    }

    func closeDrawer() {
        AppHubDrawerMotion.shared.close()
    }

    func switchToModule(_ id: String) {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        idleUnloadTasks[id]?.cancel()
        idleUnloadTasks[id] = nil
        visitedModuleIDs.insert(id)
        AppHubDrawerMotion.shared.close()

        let previousID = activeModuleID
        guard previousID != id else { return }
        withAnimation(.spring(response: 0.26, dampingFraction: 0.90)) {
            activeModuleID = id
        }
        scheduleIdleUnloadIfNeeded(for: previousID)
    }

    func unloadBackgroundModule(_ id: String) {
        guard id != Self.coreReEXID, id != activeModuleID else { return }
        idleUnloadTasks[id]?.cancel()
        idleUnloadTasks[id] = nil
        let targetName = allModules.first(where: { $0.id == id })?.name ?? "モジュール"
        visitedModuleIDs.remove(id)
        if id == ReZIPIntegratedModule.moduleID {
            ReZIPModuleBridge.shared.releaseMemory(force: true)
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        ReEXToastManager.shared.show("「\(targetName)」のバックグラウンドメモリを解放しました", icon: "memorychip")
    }

    private func isModuleSafeToAutoUnload(_ id: String) -> Bool {
        guard id != Self.coreReEXID, id != activeModuleID, visitedModuleIDs.contains(id) else {
            return false
        }
        if id == ReWatchIntegratedModule.moduleID,
           (ReWatchStore.shared.isTheaterPresented || ReWatchStore.shared.isPlaying || ReWatchDownloadManager.shared.hasActiveDownloads) {
            return false
        }
        if id == ReVoiceIntegratedModule.moduleID,
           let rv = ReVoiceEngine.sharedActiveInstance,
           (rv.isWebRTCMixerConnected || rv.isBGMPlaying) {
            return false
        }
        if id == ReZIPIntegratedModule.moduleID,
           ReZIPModuleBridge.shared.hasActiveSessionOrWork {
            return false
        }
        return true
    }

    private func scheduleIdleUnloadIfNeeded(for moduleID: String) {
        guard moduleID != Self.coreReEXID else { return }
        idleUnloadTasks[moduleID]?.cancel()
        guard AppPreferences.shared.powerSaverModeEnabled else { return }

        idleUnloadTasks[moduleID] = Task { @MainActor [weak self] in
            // Auto-release untouched background module after 60 seconds in Power Saver mode to stay cool
            try? await Task.sleep(nanoseconds: 60_000_000_000)
            guard !Task.isCancelled, let self else { return }
            guard AppPreferences.shared.powerSaverModeEnabled,
                  self.isModuleSafeToAutoUnload(moduleID) else { return }
            self.visitedModuleIDs.remove(moduleID)
            if moduleID == ReZIPIntegratedModule.moduleID {
                ReZIPModuleBridge.shared.releaseMemory(force: false)
            }
            self.idleUnloadTasks[moduleID] = nil
        }
    }

    private func purgeIdleBackgroundModules() {
        let candidates = Array(visitedModuleIDs)
        for id in candidates where isModuleSafeToAutoUnload(id) {
            idleUnloadTasks[id]?.cancel()
            idleUnloadTasks[id] = nil
            visitedModuleIDs.remove(id)
            if id == ReZIPIntegratedModule.moduleID {
                ReZIPModuleBridge.shared.releaseMemory(force: false)
            }
        }
    }

    func launchShortcut(_ shortcut: AppHubShortcut) {
        closeDrawer()
        guard let url = URL(string: shortcut.urlString.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            ReEXToastManager.shared.show("URLの形式が正しくありません", icon: "exclamationmark.triangle.fill")
            return
        }
        UIApplication.shared.open(url) { success in
            Task { @MainActor in
                if !success {
                    ReEXToastManager.shared.show("「\(shortcut.name)」を開けませんでした", icon: "exclamationmark.triangle.fill")
                }
            }
        }
    }

    func addShortcut(name: String, urlString: String, iconName: String, accentHex: UInt32) {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedURL = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty, !trimmedURL.isEmpty else { return }
        let item = AppHubShortcut(name: trimmedName, urlString: trimmedURL, iconName: iconName, accentHex: accentHex)
        shortcuts.append(item)
        saveShortcuts()
        ReEXToastManager.shared.show("「\(trimmedName)」をアプリライブラリに追加しました", icon: "sparkles")
    }

    func removeShortcut(id: String) {
        shortcuts.removeAll { $0.id == id }
        saveShortcuts()
    }

    private func loadShortcuts() {
        guard let data = UserDefaults.standard.data(forKey: shortcutsKey),
              let decoded = try? JSONDecoder().decode([AppHubShortcut].self, from: data) else {
            return
        }
        shortcuts = decoded
    }

    private func saveShortcuts() {
        if let data = try? JSONEncoder().encode(shortcuts) {
            UserDefaults.standard.set(data, forKey: shortcutsKey)
        }
    }
}

// MARK: - Tactile Pressable Button Style

private struct AppHubPressableStyle: ButtonStyle {
    var pressedScale: CGFloat = 0.93

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? pressedScale : 1.0)
            .opacity(configuration.isPressed ? 0.88 : 1.0)
            .animation(.easeOut(duration: 0.13), value: configuration.isPressed)
    }
}

// MARK: - Top-Level Passthrough Overlay UIWindow (Always Above All Modals & Full-Screen Views)

private final class AppHubPassthroughOverlayWindow: UIWindow {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        // When the App Library drawer is closed, 100% of touches pass straight through to underlying UI
        // (prevents any accidental taps on the right-edge handle while staying visually on top of every modal).
        guard AppHubDrawerMotion.shared.isPresented else {
            return nil
        }
        return super.hitTest(point, with: event)
    }
}

private struct AppHubTopLevelOverlayContent: View {
    @ObservedObject private var hub = AppHubManager.shared

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.clear
                .allowsHitTesting(false)

            // Always-on-top subtle right-edge handle cue (visual only; swipe-only activation)
            AppHubEdgeCuePill(accentHex: hub.activeModule.accentHex)
                .zIndex(15)

            // Always-on-top swipe-out App Library + Now Playing drawer
            AppHubDrawerOverlayHost()
                .zIndex(30)
        }
        .sheet(isPresented: $hub.showAddShortcutSheet) {
            AppHubAddShortcutSheet()
                .presentationDetents([.medium])
        }
    }
}

@MainActor
private final class AppHubOverlayWindowManager {
    static let shared = AppHubOverlayWindowManager()

    private var overlayWindow: AppHubPassthroughOverlayWindow?
    private weak var attachedScene: UIWindowScene?
    private var closePanRecognizer: UIPanGestureRecognizer?

    private init() {}

    func installIfNeeded(
        in windowScene: UIWindowScene,
        player: PlayerManager,
        router: AppRouter,
        closeTarget: AnyObject,
        closeAction: Selector,
        delegate: UIGestureRecognizerDelegate
    ) {
        if let existing = overlayWindow, attachedScene === windowScene {
            existing.isHidden = false
            return
        }

        let win = AppHubPassthroughOverlayWindow(windowScene: windowScene)
        win.windowLevel = UIWindow.Level(rawValue: UIWindow.Level.statusBar.rawValue + 10)
        win.backgroundColor = .clear
        win.isOpaque = false

        let rootView = AppHubTopLevelOverlayContent()
            .environmentObject(player)
            .environmentObject(router)
        let hostVC = UIHostingController(rootView: rootView)
        hostVC.view.backgroundColor = .clear
        hostVC.view.isOpaque = false
        win.rootViewController = hostVC
        win.isHidden = false

        let closePan = UIPanGestureRecognizer(target: closeTarget, action: closeAction)
        closePan.delaysTouchesBegan = false
        closePan.delaysTouchesEnded = false
        closePan.cancelsTouchesInView = true
        closePan.maximumNumberOfTouches = 1
        closePan.delegate = delegate
        win.addGestureRecognizer(closePan)

        self.overlayWindow = win
        self.attachedScene = windowScene
        self.closePanRecognizer = closePan
    }
}

// MARK: - Non-Blocking Window-Level Top-Right Swipe Recognizer (Works Over Every Sheet / FullScreenCover)

/// Attaches a zero-delay `UIPanGestureRecognizer` to the key `UIWindow` AND installs the top-level
/// `AppHubPassthroughOverlayWindow` so swiping right-to-left from the right edge opens the App Library
/// ABOVE any active UI (including full-screen video players, sheets, readers, and WebViews) without ever
/// blocking normal button taps or page scrolling.
private struct AppHubWindowSwipeInstaller: UIViewRepresentable {
    @EnvironmentObject private var player: PlayerManager
    @EnvironmentObject private var router: AppRouter

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> AppHubPassthroughProbeView {
        let view = AppHubPassthroughProbeView()
        view.onWindowAttached = { [weak coordinator = context.coordinator] window in
            coordinator?.attach(to: window, player: player, router: router)
        }
        return view
    }

    func updateUIView(_ uiView: AppHubPassthroughProbeView, context: Context) {
        if let window = uiView.window {
            context.coordinator.attach(to: window, player: player, router: router)
        }
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        private weak var attachedWindow: UIWindow?
        private var panRecognizer: UIPanGestureRecognizer?
        private var dragStartOffset: CGFloat = 0

        func attach(to window: UIWindow, player: PlayerManager, router: AppRouter) {
            if let scene = window.windowScene {
                AppHubOverlayWindowManager.shared.installIfNeeded(
                    in: scene,
                    player: player,
                    router: router,
                    closeTarget: self,
                    closeAction: #selector(handlePan(_:)),
                    delegate: self
                )
            }
            guard attachedWindow !== window else { return }
            if let oldPan = panRecognizer, let oldWin = attachedWindow {
                oldWin.removeGestureRecognizer(oldPan)
            }
            let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
            pan.delaysTouchesBegan = false
            pan.delaysTouchesEnded = false
            pan.cancelsTouchesInView = true
            pan.maximumNumberOfTouches = 1
            pan.delegate = self
            window.addGestureRecognizer(pan)
            self.attachedWindow = window
            self.panRecognizer = pan
        }

        private func computeDrawerSpan(in window: UIWindow) -> CGFloat {
            min(window.bounds.width - 24, 366) + 16
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer,
                  let window = (pan.view as? UIWindow) ?? attachedWindow else { return false }

            let location = pan.location(in: window)
            let velocity = pan.velocity(in: window)
            let motion = AppHubDrawerMotion.shared

            if !motion.isOpen {
                // Avoid hijacking active sliders / switches / active text editors
                if let hit = window.hitTest(location, with: nil) {
                    if hit is UISlider || hit is UISwitch {
                        return false
                    }
                    if (hit is UITextField || hit is UITextView), hit.isFirstResponder {
                        return false
                    }
                }
                // Opening (swipe-only, works even over sheets / fullScreenCovers / full-screen video):
                guard velocity.x < -25, abs(velocity.x) > abs(velocity.y) * 1.25 else {
                    return false
                }
                let safeTop = window.safeAreaInsets.top
                let w = window.bounds.width
                let inTitleBandRight = location.y >= (safeTop + 44) && location.y <= (safeTop + 118) && location.x >= (w * 0.42)
                let inRightEdgeHandle = location.x >= (w - 34) && location.y >= (safeTop + 34) && location.y <= (safeTop + 165)
                return inTitleBandRight || inRightEdgeHandle
            } else {
                // Closing: left-to-right horizontal swipe anywhere while drawer is open
                return velocity.x > 25 && abs(velocity.x) > abs(velocity.y) * 1.2
            }
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            false
        }

        @objc private func handlePan(_ pan: UIPanGestureRecognizer) {
            guard let window = (pan.view as? UIWindow) ?? attachedWindow else { return }
            let motion = AppHubDrawerMotion.shared
            let span = computeDrawerSpan(in: window)
            let translation = pan.translation(in: window)
            let velocity = pan.velocity(in: window)

            switch pan.state {
            case .began:
                dragStartOffset = motion.beginInteractiveDrag(span: span)

            case .changed:
                motion.updateInteractiveDrag(rawOffset: dragStartOffset + translation.x)

            case .ended, .cancelled, .failed:
                let projected = dragStartOffset + translation.x + (velocity.x * 0.16)
                let wasStartingClosed = dragStartOffset > (span * 0.5)
                let shouldOpen: Bool
                if pan.state == .cancelled || pan.state == .failed {
                    shouldOpen = !wasStartingClosed
                } else if wasStartingClosed {
                    shouldOpen = translation.x < -48 || velocity.x < -400 || projected < (span * 0.68)
                } else {
                    shouldOpen = !(translation.x > 48 || velocity.x > 400 || projected > (span * 0.36))
                }
                motion.finishInteractiveDrag(shouldOpen: shouldOpen)

            default:
                break
            }
        }
    }
}

private final class AppHubPassthroughProbeView: UIView {
    var onWindowAttached: ((UIWindow) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if let window {
            onWindowAttached?(window)
        }
    }
}

// MARK: - Subtle Right-Edge Accent Handle (Positioned Below Toolbar Buttons per IMG_4769)

private struct AppHubEdgeCuePill: View {
    let accentHex: UInt32
    @State private var pulse = false

    var body: some View {
        Capsule()
            .fill(Color(hex: accentHex).opacity(pulse ? 0.92 : 0.55))
            .frame(width: 4, height: pulse ? 38 : 30)
            .shadow(color: AppPreferences.shared.powerSaverModeEnabled ? .clear : Color(hex: accentHex).opacity(pulse ? 0.65 : 0.25), radius: 4)
            .padding(.top, 58)
            .padding(.trailing, 2.5)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onChange(of: accentHex) { _, _ in
                withAnimation(.spring(response: 0.26, dampingFraction: 0.65)) {
                    pulse = true
                }
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 420_000_000)
                    withAnimation(.easeOut(duration: 0.35)) {
                        pulse = false
                    }
                }
            }
    }
}

// MARK: - Root Host Container (Persistent ZStack Keeps All Visited Apps Alive)

struct ReEXRootHubView: View {
    @ObservedObject private var hub = AppHubManager.shared
    @ObservedObject private var rezipBridge = ReZIPModuleBridge.shared
    @EnvironmentObject private var player: PlayerManager

    private var effectiveColorScheme: ColorScheme? {
        if hub.activeModuleID == ReZIPIntegratedModule.moduleID {
            return rezipBridge.preferredColorScheme
        }
        if hub.activeModuleID == RevolverIntegratedModule.moduleID {
            return nil
        }
        return .dark
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            // Core Re:EX stays mounted underneath so audio playback & scroll state never reset
            MainTabView()
                .opacity(hub.isShowingReEX ? 1 : 0)
                .allowsHitTesting(hub.isShowingReEX)
                .accessibilityHidden(!hub.isShowingReEX)
                .zIndex(hub.isShowingReEX ? 2 : 0)

            // Integrated Swift modules & Hub Manager stay persistently mounted after first visit
            ForEach(hub.allModules.filter { !$0.isCoreReEX }) { mod in
                if hub.visitedModuleIDs.contains(mod.id) {
                    let isActive = hub.activeModuleID == mod.id
                    mod.viewBuilder()
                        .opacity(isActive ? 1 : 0)
                        .allowsHitTesting(isActive)
                        .accessibilityHidden(!isActive)
                        .zIndex(isActive ? 3 : 1)
                }
            }

            // Installs the top-level passthrough UIWindow (handle + drawer) & swipe recognizer
            AppHubWindowSwipeInstaller()
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
        }
        .preferredColorScheme(effectiveColorScheme)
        .onAppear {
            player.isReEXVisibleOnScreen = hub.isShowingReEX
        }
        .onChange(of: hub.activeModuleID) { _, newID in
            player.isReEXVisibleOnScreen = (newID == AppHubManager.coreReEXID)
        }
    }
}

// MARK: - Isolated Drawer Overlay Host

private struct AppHubDrawerOverlayHost: View {
    @ObservedObject private var motion = AppHubDrawerMotion.shared
    @EnvironmentObject private var player: PlayerManager

    var body: some View {
        Group {
            if motion.isPresented {
                GeometryReader { geo in
                    let panelWidth = min(geo.size.width - 24, 366)
                    let span = panelWidth + 16
                    let progress = motion.openProgress

                    ZStack(alignment: .trailing) {
                        // Lightweight dimmed backdrop (no live blur over WKWebView -> zero GPU stutter)
                        Color.black
                            .opacity(0.54 * Double(progress))
                            .ignoresSafeArea()
                            .onTapGesture {
                                motion.close()
                            }

                        AppHubDrawerCardView(panelWidth: panelWidth)
                            .padding(.trailing, 10)
                            .padding(.vertical, 8)
                            .offset(x: motion.offsetX)
                    }
                    .onAppear {
                        if abs(motion.drawerSpan - span) > 1 {
                            motion.drawerSpan = span
                        }
                    }
                }
            }
        }
        .onChange(of: motion.isPresented) { _, isShown in
            player.isAppHubDrawerVisible = isShown
        }
    }
}

// MARK: - Android App Library + Now Playing Floating Drawer Card

private struct AppHubDrawerCardView: View {
    let panelWidth: CGFloat

    @ObservedObject private var hub = AppHubManager.shared
    @EnvironmentObject private var player: PlayerManager
    @EnvironmentObject private var router: AppRouter

    private let gridColumns = [
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10)
    ]

    var body: some View {
        HStack(spacing: 0) {
            // Subtle vertical grabber pill on left edge of drawer
            Capsule()
                .fill(Color.white.opacity(0.22))
                .frame(width: 4, height: 38)
                .padding(.leading, 7)
                .padding(.trailing, 3)

            VStack(spacing: 12) {
                drawerHeader
                appLibraryGridSection
                Divider().overlay(Color.white.opacity(0.08))
                AppHubNowPlayingDeck()
            }
            .padding(.leading, 6)
            .padding(.trailing, 14)
            .padding(.vertical, 14)
        }
        .frame(width: panelWidth)
        .frame(maxHeight: .infinity)
        .background(
            ZStack {
                Color(hex: 0x0D131C).opacity(0.96)
                LinearGradient(
                    colors: [
                        Color(hex: hub.activeModule.accentHex).opacity(0.14),
                        Color.clear,
                        player.hasActivePlayback ? player.dynamicAccentBackground.opacity(0.24) : Color.clear
                    ],
                    startPoint: .topTrailing,
                    endPoint: .bottomLeading
                )
            }
        )
        .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .stroke(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(0.20),
                            Color(hex: hub.activeModule.accentHex).opacity(0.32),
                            Color.white.opacity(0.08)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1
                )
        )
        .shadow(color: .black.opacity(0.55), radius: 22, x: -6, y: 8)
        .environment(\.colorScheme, .dark)
    }

    // MARK: Header

    private var drawerHeader: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("アプリライブラリ")
                    .font(.headline.weight(.bold))
                    .foregroundStyle(.white)
                HStack(spacing: 5) {
                    Circle()
                        .fill(Color(hex: hub.activeModule.accentHex))
                        .frame(width: 6, height: 6)
                    Text("\(hub.activeModule.name) を表示中")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(ReEXTheme.textSecondary)
                }
            }

            Spacer()

            Button {
                hub.switchToModule(AppHubManager.hubManagerID)
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(width: 38, height: 38)
                    .background(Color.white.opacity(0.08))
                    .clipShape(Circle())
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(AppHubPressableStyle())
            .accessibilityLabel("統合ハブ管理")

            Button {
                hub.closeDrawer()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(width: 38, height: 38)
                    .background(Color.white.opacity(0.08))
                    .clipShape(Circle())
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(AppHubPressableStyle())
            .accessibilityLabel("メニューを閉じる")
        }
    }

    // MARK: Upper Section — Android App Library Grid

    private var appLibraryGridSection: some View {
        ScrollView(.vertical, showsIndicators: false) {
            LazyVGrid(columns: gridColumns, spacing: 12) {
                ForEach(hub.allModules.filter { !$0.isBuiltInManager }) { mod in
                    moduleGridTile(mod)
                }

                ForEach(hub.shortcuts) { sc in
                    shortcutGridTile(sc)
                }

                addShortcutGridTile
            }
            .padding(.vertical, 4)
        }
        .frame(maxHeight: .infinity)
    }

    private func moduleGridTile(_ mod: AppHubModuleItem) -> some View {
        let isActive = hub.activeModuleID == mod.id
        let isRunning = mod.isCoreReEX || hub.visitedModuleIDs.contains(mod.id)
        let accent = Color(hex: mod.accentHex)

        return Button {
            hub.switchToModule(mod.id)
        } label: {
            VStack(spacing: 6) {
                ZStack(alignment: .topTrailing) {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(
                            isActive
                                ? LinearGradient(
                                    colors: [accent, accent.opacity(0.72)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                                : LinearGradient(
                                    colors: [Color(hex: 0x1A2330), Color(hex: 0x131A24)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                        )
                        .frame(width: 56, height: 56)
                        .overlay(
                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .stroke(
                                    isActive ? Color.white.opacity(0.45) : accent.opacity(0.38),
                                    lineWidth: isActive ? 1.5 : 1.0
                                )
                        )
                        .shadow(color: accent.opacity(isActive ? 0.42 : 0.12), radius: isActive ? 10 : 4, y: 3)

                    Image(systemName: mod.iconName)
                        .font(.system(size: 22, weight: .bold))
                        .foregroundStyle(isActive ? .black : accent)
                        .frame(width: 56, height: 56)

                    if isRunning {
                        Circle()
                            .fill(isActive ? Color.white : ReEXTheme.success)
                            .frame(width: 8, height: 8)
                            .overlay(Circle().stroke(Color(hex: 0x0D131C), lineWidth: 1.5))
                            .offset(x: 2, y: -2)
                    }
                }

                VStack(spacing: 1) {
                    Text(mod.name)
                        .font(.caption.weight(.bold))
                        .foregroundStyle(isActive ? accent : .white)
                        .lineLimit(1)
                    Text(mod.subtitle)
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(ReEXTheme.textSecondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .padding(.horizontal, 4)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(isActive ? accent.opacity(0.11) : Color.white.opacity(0.025))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(AppHubPressableStyle())
        .contextMenu {
            Button {
                hub.switchToModule(mod.id)
            } label: {
                Label("「\(mod.name)」を開く", systemImage: "arrow.right.circle")
            }

            if !mod.isCoreReEX && !isActive && hub.visitedModuleIDs.contains(mod.id) {
                Button(role: .destructive) {
                    hub.unloadBackgroundModule(mod.id)
                } label: {
                    Label("バックグラウンド終了（メモリ解放）", systemImage: "memorychip")
                }
            }
        }
    }

    private func shortcutGridTile(_ sc: AppHubShortcut) -> some View {
        let accent = Color(hex: sc.accentHex)
        return Button {
            hub.launchShortcut(sc)
        } label: {
            VStack(spacing: 6) {
                ZStack(alignment: .bottomTrailing) {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(Color(hex: 0x17202C))
                        .frame(width: 56, height: 56)
                        .overlay(
                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .stroke(accent.opacity(0.45), lineWidth: 1)
                        )

                    Image(systemName: sc.iconName)
                        .font(.system(size: 21, weight: .bold))
                        .foregroundStyle(accent)
                        .frame(width: 56, height: 56)

                    Image(systemName: "arrow.up.right.circle.fill")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(accent)
                        .background(Circle().fill(Color(hex: 0x0D131C)))
                        .offset(x: 3, y: 3)
                }

                VStack(spacing: 1) {
                    Text(sc.name)
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text("外部リンク")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(ReEXTheme.textSecondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .padding(.horizontal, 4)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color.white.opacity(0.025))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(AppHubPressableStyle())
        .contextMenu {
            Button(role: .destructive) {
                hub.removeShortcut(id: sc.id)
            } label: {
                Label("ショートカットを削除", systemImage: "trash")
            }
        }
    }

    private var addShortcutGridTile: some View {
        Button {
            hub.closeDrawer()
            hub.showAddShortcutSheet = true
        } label: {
            VStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Color.white.opacity(0.04))
                    .frame(width: 56, height: 56)
                    .overlay(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .strokeBorder(style: StrokeStyle(lineWidth: 1.2, dash: [5, 4]))
                            .foregroundStyle(ReEXTheme.accent.opacity(0.65))
                    )
                    .overlay(
                        Image(systemName: "plus")
                            .font(.system(size: 20, weight: .bold))
                            .foregroundStyle(ReEXTheme.accent)
                    )

                VStack(spacing: 1) {
                    Text("連携を追加")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(ReEXTheme.accent)
                        .lineLimit(1)
                    Text("URLスキーム")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(ReEXTheme.textSecondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .padding(.horizontal, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(AppHubPressableStyle())
    }
}

// MARK: - Lower Section — Rich Now Playing Control Deck (Works From Any App)

private struct AppHubNowPlayingDeck: View {
    @ObservedObject private var hub = AppHubManager.shared
    @EnvironmentObject private var player: PlayerManager
    @EnvironmentObject private var router: AppRouter
    @EnvironmentObject private var preferences: AppPreferences
    @Environment(\.modelContext) private var modelContext

    private let rateCycle: [Float] = [1.0, 1.25, 1.5, 2.0, 0.75]

    var body: some View {
        if player.hasActivePlayback {
            activePlayerCard
        } else {
            idlePlayerCard
        }
    }

    private var activePlayerCard: some View {
        VStack(spacing: 10) {
            // 1. Artwork + Title + Favorite + Expand to Full Player
            HStack(spacing: 10) {
                Button {
                    openFullPlayer()
                } label: {
                    ArtworkThumbnailView(
                        url: player.displayArtworkURL,
                        cornerRadius: 11,
                        fallbackIcon: player.isCurrentItemVideo ? "play.rectangle.fill" : "music.note"
                    )
                    .frame(width: 50, height: 50)
                    .shadow(color: .black.opacity(0.35), radius: 6, y: 2)
                }
                .buttonStyle(AppHubPressableStyle())

                VStack(alignment: .leading, spacing: 2) {
                    Text(player.displayTitle)
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)

                    HStack(spacing: 5) {
                        Text(player.displayArtist)
                            .font(.caption)
                            .foregroundStyle(ReEXTheme.textSecondary)
                            .lineLimit(1)

                        if !player.displayFormatLabel.isEmpty {
                            Text(player.displayFormatLabel)
                                .font(.system(size: 9, weight: .bold))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(ReEXTheme.accent.opacity(0.2))
                                .foregroundStyle(ReEXTheme.accent)
                                .clipShape(Capsule())
                                .lineLimit(1)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture {
                    openFullPlayer()
                }

                if let track = player.currentTrack {
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        track.isFavorite.toggle()
                        try? modelContext.save()
                    } label: {
                        Image(systemName: track.isFavorite ? "heart.fill" : "heart")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(track.isFavorite ? Color(hex: 0xFF375F) : .white.opacity(0.75))
                            .frame(width: 38, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(AppHubPressableStyle())
                }

                Button {
                    openFullPlayer()
                } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white.opacity(0.9))
                        .frame(width: 34, height: 34)
                        .background(Color.white.opacity(0.10))
                        .clipShape(Circle())
                        .frame(width: 40, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(AppHubPressableStyle())
                .accessibilityLabel("フルプレイヤーを開く")
            }

            // 2. Isolated Seek Bar (ONLY this subview observes 4Hz PlaybackProgressStore)
            AppHubIsolatedSeekBar(progress: player.progress) { targetSeconds in
                player.seek(to: targetSeconds)
            }

            // 3. Full Transport Controls
            HStack(spacing: 0) {
                transportIconButton(
                    icon: "shuffle",
                    isActive: player.isShuffleEnabled
                ) {
                    player.toggleShuffle()
                }

                Spacer()

                transportIconButton(icon: "backward.fill", fontSize: 18) {
                    player.previousTrack()
                }

                Spacer()

                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    player.togglePlayPause()
                } label: {
                    ZStack {
                        Circle()
                            .fill(ReEXTheme.accentGradient)
                            .frame(width: 48, height: 48)
                            .shadow(color: ReEXTheme.accent.opacity(0.42), radius: 8, y: 3)

                        if player.isLoadingStream {
                            ProgressView()
                                .tint(.black)
                        } else {
                            Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: 19, weight: .bold))
                                .foregroundStyle(.black)
                                .offset(x: player.isPlaying ? 0 : 1.5)
                        }
                    }
                    .frame(width: 54, height: 50)
                    .contentShape(Rectangle())
                }
                .buttonStyle(AppHubPressableStyle())

                Spacer()

                transportIconButton(icon: "forward.fill", fontSize: 18) {
                    player.nextTrack()
                }

                Spacer()

                transportIconButton(
                    icon: player.repeatMode.systemImage,
                    isActive: player.repeatMode != .off
                ) {
                    player.cycleRepeatMode()
                }
            }

            // 4. Quick Utility Pills (Speed Cycle & Jump to Re:EX)
            HStack(spacing: 8) {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    let nextRate: Float
                    if let idx = rateCycle.firstIndex(where: { abs($0 - player.playbackRate) < 0.03 }) {
                        nextRate = rateCycle[(idx + 1) % rateCycle.count]
                    } else {
                        nextRate = 1.0
                    }
                    player.setPlaybackRate(nextRate)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "gauge.with.dots.needle.67percent")
                            .font(.system(size: 11, weight: .bold))
                        Text(String(format: "%.2gx", player.playbackRate))
                            .font(.caption2.monospacedDigit().weight(.bold))
                    }
                    .foregroundStyle(abs(player.playbackRate - 1.0) > 0.03 ? ReEXTheme.accent : .white.opacity(0.85))
                    .padding(.horizontal, 10)
                    .frame(height: 30)
                    .background(Color.white.opacity(0.08))
                    .clipShape(Capsule())
                    .frame(minHeight: 38)
                    .contentShape(Rectangle())
                }
                .buttonStyle(AppHubPressableStyle())

                Spacer()

                if !hub.isShowingReEX {
                    Button {
                        hub.switchToModule(AppHubManager.coreReEXID)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "waveform")
                                .font(.system(size: 11, weight: .bold))
                            Text("Re:EX へ移動")
                                .font(.caption2.weight(.bold))
                        }
                        .foregroundStyle(ReEXTheme.accent)
                        .padding(.horizontal, 11)
                        .frame(height: 30)
                        .background(ReEXTheme.accent.opacity(0.16))
                        .clipShape(Capsule())
                        .frame(minHeight: 38)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(AppHubPressableStyle())
                }
            }
        }
        .padding(12)
        .background(
            LinearGradient(
                colors: [
                    player.dynamicAccentBackground.opacity(0.72),
                    Color(hex: 0x151D28).opacity(0.95)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        )
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(Color.white.opacity(0.12), lineWidth: 0.8)
        )
    }

    private var idlePlayerCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(ReEXTheme.accent.opacity(0.15))
                        .frame(width: 42, height: 42)
                    Image(systemName: "music.quarternote.3")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(ReEXTheme.accent)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text("再生中の曲はありません")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.white)
                    Text("今の画面のままBGMを再生できます")
                        .font(.caption2)
                        .foregroundStyle(ReEXTheme.textSecondary)
                }
                Spacer()
            }

            HStack(spacing: 8) {
                Button {
                    startInstantLibraryShuffle()
                } label: {
                    Label("シャッフル再生", systemImage: "shuffle")
                        .font(.caption.weight(.bold))
                        .frame(maxWidth: .infinity)
                        .frame(height: 40)
                        .background(ReEXTheme.accentGradient)
                        .foregroundStyle(.black)
                        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(AppHubPressableStyle())

                if !hub.isShowingReEX {
                    Button {
                        hub.switchToModule(AppHubManager.coreReEXID)
                    } label: {
                        Text("Re:EXを開く")
                            .font(.caption.weight(.bold))
                            .padding(.horizontal, 12)
                            .frame(height: 40)
                            .background(Color.white.opacity(0.08))
                            .foregroundStyle(.white)
                            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(AppHubPressableStyle())
                }
            }
        }
        .padding(12)
        .background(Color(hex: 0x151D28).opacity(0.92))
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(Color.white.opacity(0.09), lineWidth: 0.8)
        )
    }

    private func transportIconButton(
        icon: String,
        fontSize: CGFloat = 14,
        isActive: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            action()
        } label: {
            Image(systemName: icon)
                .font(.system(size: fontSize, weight: .bold))
                .foregroundStyle(isActive ? ReEXTheme.accent : .white.opacity(0.9))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(AppHubPressableStyle())
    }

    private func openFullPlayer() {
        hub.closeDrawer()
        if !hub.isShowingReEX {
            withAnimation(.spring(response: 0.26, dampingFraction: 0.90)) {
                hub.activeModuleID = AppHubManager.coreReEXID
            }
        }
        router.showFullPlayer = true
    }

    private func startInstantLibraryShuffle() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        let all = (try? modelContext.fetch(FetchDescriptor<MediaItem>())) ?? []
        let candidates = preferences.includeVideosInMusicShuffle ? all : all.filter { !$0.isVideo }
        let pool = candidates.isEmpty ? all : candidates
        guard !pool.isEmpty else {
            ReEXToastManager.shared.show("ライブラリにまだ曲がありません", icon: "music.note")
            hub.switchToModule(AppHubManager.coreReEXID)
            return
        }
        player.playShuffled(list: pool, context: .allLibrary)
    }
}

// MARK: - Isolated 4Hz Progress Seek Bar (Preserves 120fps Drawer & App Grid)

private struct AppHubIsolatedSeekBar: View {
    @ObservedObject var progress: PlaybackProgressStore
    let onSeek: (Double) -> Void

    @State private var isScrubbing = false
    @State private var scrubRatio: Double = 0

    var body: some View {
        let total = max(progress.duration, 0)
        let liveRatio = total > 0 ? min(max(progress.currentTime / total, 0), 1) : 0
        let activeRatio = isScrubbing ? scrubRatio : liveRatio
        let displayedTime = isScrubbing ? (scrubRatio * total) : progress.currentTime

        VStack(spacing: 5) {
            GeometryReader { geo in
                let width = max(geo.size.width, 1)
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(0.15))
                        .frame(height: isScrubbing ? 7 : 4.5)

                    Capsule()
                        .fill(ReEXTheme.accent)
                        .frame(width: width * CGFloat(activeRatio), height: isScrubbing ? 7 : 4.5)

                    Circle()
                        .fill(Color.white)
                        .frame(width: isScrubbing ? 14 : 9, height: isScrubbing ? 14 : 9)
                        .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
                        .offset(x: min(max(width * CGFloat(activeRatio) - (isScrubbing ? 7 : 4.5), 0), width - (isScrubbing ? 14 : 9)))
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            guard total > 0 else { return }
                            if !isScrubbing {
                                isScrubbing = true
                                UIImpactFeedbackGenerator(style: .soft).impactOccurred()
                            }
                            scrubRatio = min(max(Double(value.location.x / width), 0), 1)
                        }
                        .onEnded { value in
                            guard total > 0 else {
                                isScrubbing = false
                                return
                            }
                            let finalRatio = min(max(Double(value.location.x / width), 0), 1)
                            isScrubbing = false
                            onSeek(finalRatio * total)
                        }
                )
            }
            .frame(height: 20)
            .animation(.easeOut(duration: 0.14), value: isScrubbing)

            HStack {
                Text(Self.formatTime(displayedTime))
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(isScrubbing ? ReEXTheme.accent : ReEXTheme.textSecondary)
                Spacer()
                Text(total > 0 ? Self.formatTime(total) : "--:--")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(ReEXTheme.textSecondary)
            }
        }
    }

    private static func formatTime(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds >= 0 else { return "0:00" }
        let total = Int(seconds)
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%d:%02d", m, s)
    }
}

// MARK: - Built-in App Integration Manager Screen

struct AppHubManagerView: View {
    @ObservedObject private var hub = AppHubManager.shared

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: 14) {
                    // Swipe Guide Banner
                    HStack(spacing: 10) {
                        Image(systemName: "hand.draw.fill")
                            .font(.title3)
                            .foregroundStyle(ReEXTheme.accent)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("タイトル横の右端バーから左スワイプでいつでも切替")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.white)
                            Text("どのアプリを開いていても、右上ボタン下の端バー位置から左へスワイプするとアプリライブラリと再生コントロールを引き出せます。タイル長押しでメモリ解放も可能です。")
                                .font(.caption2)
                                .foregroundStyle(ReEXTheme.textSecondary)
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(ReEXTheme.accent.opacity(0.11))
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

                    // Integrated Swift Modules Card
                    VStack(alignment: .leading, spacing: 10) {
                        Text("統合済み Swift アプリ（同一IPA内）")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(ReEXTheme.textSecondary)

                        ForEach(hub.allModules.filter { !$0.isBuiltInManager }) { mod in
                            let isLoaded = mod.isCoreReEX || hub.visitedModuleIDs.contains(mod.id)
                            HStack(spacing: 12) {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(Color(hex: mod.accentHex).opacity(0.2))
                                        .frame(width: 44, height: 44)
                                    Image(systemName: mod.iconName)
                                        .font(.title3.weight(.bold))
                                        .foregroundStyle(Color(hex: mod.accentHex))
                                }

                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(mod.name)
                                            .font(.subheadline.weight(.bold))
                                            .foregroundStyle(.white)
                                        if isLoaded {
                                            Text("起動中")
                                                .font(.system(size: 9, weight: .bold))
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background(ReEXTheme.success.opacity(0.18))
                                                .foregroundStyle(ReEXTheme.success)
                                                .clipShape(Capsule())
                                        }
                                    }
                                    Text(mod.subtitle)
                                        .font(.caption)
                                        .foregroundStyle(ReEXTheme.textSecondary)
                                }

                                Spacer()

                                if !mod.isCoreReEX && isLoaded {
                                    Button {
                                        hub.unloadBackgroundModule(mod.id)
                                    } label: {
                                        Image(systemName: "memorychip")
                                            .font(.caption.weight(.bold))
                                            .foregroundStyle(ReEXTheme.warning)
                                            .frame(width: 36, height: 36)
                                            .background(ReEXTheme.warning.opacity(0.16))
                                            .clipShape(Circle())
                                            .frame(width: 44, height: 44)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(AppHubPressableStyle())
                                    .accessibilityLabel("メモリ解放")
                                }

                                Button {
                                    hub.switchToModule(mod.id)
                                } label: {
                                    Text("開く")
                                        .font(.caption.weight(.bold))
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 8)
                                        .background(Color(hex: mod.accentHex).opacity(0.22))
                                        .foregroundStyle(Color(hex: mod.accentHex))
                                        .clipShape(Capsule())
                                        .frame(minHeight: 44)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(AppHubPressableStyle())
                            }
                            .frame(minHeight: 54)
                        }
                    }
                    .padding(14)
                    .background(ReEXTheme.surface)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

                    // Custom App / URL-Scheme Shortcuts Card
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("外部アプリ / URLスキーム連携")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(ReEXTheme.textSecondary)
                            Spacer()
                            Button {
                                hub.showAddShortcutSheet = true
                            } label: {
                                Label("追加", systemImage: "plus.circle.fill")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(ReEXTheme.accent)
                                    .frame(minWidth: 44, minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }

                        if hub.shortcuts.isEmpty {
                            Text("まだ外部連携タイルはありません。「追加」から他アプリの URL スキーム（例: `shortcuts://` など）を登録できます。")
                                .font(.caption)
                                .foregroundStyle(ReEXTheme.textSecondary)
                        } else {
                            ForEach(hub.shortcuts) { sc in
                                HStack(spacing: 12) {
                                    ZStack {
                                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                                            .fill(Color(hex: sc.accentHex).opacity(0.2))
                                            .frame(width: 40, height: 40)
                                        Image(systemName: sc.iconName)
                                            .foregroundStyle(Color(hex: sc.accentHex))
                                    }
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(sc.name)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(.white)
                                        Text(sc.urlString)
                                            .font(.caption2)
                                            .foregroundStyle(ReEXTheme.textSecondary)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    Button {
                                        hub.launchShortcut(sc)
                                    } label: {
                                        Image(systemName: "arrow.up.right.circle.fill")
                                            .font(.title3)
                                            .foregroundStyle(Color(hex: sc.accentHex))
                                            .frame(width: 44, height: 44)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)

                                    Button {
                                        hub.removeShortcut(id: sc.id)
                                    } label: {
                                        Image(systemName: "trash")
                                            .font(.subheadline)
                                            .foregroundStyle(ReEXTheme.danger)
                                            .frame(width: 44, height: 44)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                }
                                Divider().overlay(Color.white.opacity(0.06))
                            }
                        }
                    }
                    .padding(14)
                    .background(ReEXTheme.surface)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

                    Button {
                        hub.switchToModule(AppHubManager.coreReEXID)
                    } label: {
                        Label("Re:EX（音楽・動画）に戻る", systemImage: "waveform")
                            .font(.subheadline.weight(.bold))
                            .frame(maxWidth: .infinity)
                            .frame(height: 46)
                            .background(ReEXTheme.accentGradient)
                            .foregroundStyle(.black)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(AppHubPressableStyle())
                }
                .padding(.horizontal, 12)
                .padding(.top, 8)
                .padding(.bottom, 100)
            }
            .background(ReEXTheme.background.ignoresSafeArea())
            .navigationTitle("アプリ統合ハブ")
        }
    }
}

// MARK: - Add Custom Shortcut Sheet

private struct AppHubAddShortcutSheet: View {
    @ObservedObject private var hub = AppHubManager.shared
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var urlString = ""
    @State private var selectedIcon = "app.fill"
    @State private var selectedHex: UInt32 = 0x25D1DA

    private let iconOptions = [
        "app.fill", "safari.fill", "play.rectangle.fill", "terminal.fill",
        "gamecontroller.fill", "book.fill", "note.text", "wrench.and.screwdriver.fill",
        "bolt.fill", "sparkles"
    ]

    private let colorOptions: [UInt32] = [
        0x25D1DA, 0xFF2D55, 0x0A84FF, 0x7B61FF, 0x2EE59D, 0xFFB84D
    ]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("アプリ名")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(ReEXTheme.textSecondary)
                        TextField("例: ショートカット / メモ", text: $name)
                            .padding(12)
                            .background(ReEXTheme.surface)
                            .foregroundStyle(.white)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text("URLスキーム / URL")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(ReEXTheme.textSecondary)
                        TextField("例: shortcuts:// または https://...", text: $urlString)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .padding(12)
                            .background(ReEXTheme.surface)
                            .foregroundStyle(.white)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("アイコン")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(ReEXTheme.textSecondary)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 10) {
                                ForEach(iconOptions, id: \.self) { icon in
                                    Button {
                                        selectedIcon = icon
                                    } label: {
                                        Image(systemName: icon)
                                            .font(.title3)
                                            .foregroundStyle(selectedIcon == icon ? .black : .white)
                                            .frame(width: 44, height: 44)
                                            .background(selectedIcon == icon ? Color(hex: selectedHex) : ReEXTheme.surfaceElevated)
                                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("カラー")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(ReEXTheme.textSecondary)
                        HStack(spacing: 12) {
                            ForEach(colorOptions, id: \.self) { hex in
                                Button {
                                    selectedHex = hex
                                } label: {
                                    Circle()
                                        .fill(Color(hex: hex))
                                        .frame(width: 34, height: 34)
                                        .overlay(
                                            Circle()
                                                .stroke(.white, lineWidth: selectedHex == hex ? 2.5 : 0)
                                        )
                                        .frame(width: 44, height: 44)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    Button {
                        hub.addShortcut(name: name, urlString: urlString, iconName: selectedIcon, accentHex: selectedHex)
                        dismiss()
                    } label: {
                        Text("アプリライブラリに追加")
                            .font(.subheadline.weight(.bold))
                            .frame(maxWidth: .infinity)
                            .frame(height: 46)
                            .background(ReEXTheme.accentGradient)
                            .foregroundStyle(.black)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || urlString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .padding(14)
            }
            .background(ReEXTheme.background.ignoresSafeArea())
            .navigationTitle("連携アプリを追加")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("キャンセル") { dismiss() }
                        .foregroundStyle(ReEXTheme.textSecondary)
                }
            }
        }
    }
}
