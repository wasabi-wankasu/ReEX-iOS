// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import SwiftUI
import UIKit
import WebKit

struct RevolverRootView: View {
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var hub = AppHubManager.shared
    @ObservedObject private var reexPrefs = AppPreferences.shared
    @ObservedObject private var bgDownloader = RevolverBackgroundDownloadManager.shared
    @ObservedObject private var extensionRegistry = ReEXExtensionRegistry.shared
    @StateObject private var vm = BrowserViewModel()

    // Custom Floating Overlays (Mutually Exclusive - Zero UI Conflict)
    @State private var isToolboxPresented = false
    @State private var showDRBCPanel = false
    @State private var toolboxInitialTab: ToolboxTab = .storage
    @State private var isTabsPresented = false
    @State private var isBookmarksPresented = false
    @State private var showDownloadsPasskeysSheet = false
    @State private var downloadsSheetInitialTab: RevolverDownloadsAndPasskeysSheet.Tab = .downloads

    // URL Editing & Keyboard state
    @State private var isEditingURL = false
    @State private var addressInput = ""
    @State private var isKeyboardVisible = false
    @FocusState private var isURLFieldFocused: Bool

    private var shouldAttachWebView: Bool {
        if hub.activeModuleID == RevolverIntegratedModule.moduleID {
            return true
        }
        if !reexPrefs.powerSaverModeEnabled {
            return true
        }
        return vm.isClickerRunning
    }

    var body: some View {
        ZStack(alignment: .top) {
            VStack(spacing: 0) {
                // WebView + Non-shifting Progress Overlay + Contextual Overlays
                ZStack(alignment: .top) {
                    WebViewContainer(webView: vm.webView, isAttached: shouldAttachWebView)
                        .ignoresSafeArea(.container, edges: .horizontal)

                    // 読み込みプログレスバー（レイアウトシフト防止のためオーバーレイ配置）
                    ProgressView(value: vm.estimatedProgress)
                        .progressViewStyle(.linear)
                        .tint(.blue)
                        .frame(height: 2)
                        .opacity(vm.isLoading && vm.estimatedProgress < 1.0 ? 1 : 0)
                        .animation(.easeOut(duration: 0.2), value: vm.isLoading)
                        .allowsHitTesting(false)

                    // Active Background Download Progress Pill
                    if let dlSummary = bgDownloader.activeDownloadSummary, !isEditingURL {
                        HStack {
                            Spacer()
                            Button {
                                downloadsSheetInitialTab = .downloads
                                showDownloadsPasskeysSheet = true
                            } label: {
                                HStack(spacing: 6) {
                                    ProgressView()
                                        .scaleEffect(0.65)
                                        .tint(.white)
                                    Text(dlSummary)
                                        .font(.caption2.weight(.bold))
                                        .foregroundStyle(.white)
                                        .lineLimit(1)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(ReEXTheme.accent)
                                .clipShape(Capsule())
                                .shadow(color: .black.opacity(0.35), radius: 5, y: 2)
                            }
                            .padding(.top, 8)
                            .padding(.trailing, 10)
                        }
                        .transition(.move(edge: .top).combined(with: .opacity))
                    }

                    // URL編集中は背景タップで自然にキャンセルできる半透明レイヤー
                    if isEditingURL {
                        Color.black.opacity(0.25)
                            .ignoresSafeArea()
                            .onTapGesture {
                                dismissURLEditing()
                            }
                            .transition(.opacity)
                    }

                    // Optional Browser Extension Overlays (registered via ReEXExtensionRegistry)
                    if !isEditingURL && !isKeyboardVisible, let activeWV = vm.webView {
                        ForEach(extensionRegistry.browserExtensions, id: \.id) { ext in
                            if let overlay = ext.makeFloatingOverlay(webView: activeWV) {
                                overlay
                            }
                        }
                    }

                    // Native API監視: トグルON時のみ左下にコンパクトピル表示
                    if vm.apiWatcherEnabled && !isEditingURL && !isKeyboardVisible {
                        apiWatcherOverlay
                    }
                }

                safariBottomBar
            }

            if showDRBCPanel {
                DRBCFloatingPanel(vm: vm, drbc: vm.drbcManager) {
                    showDRBCPanel = false
                }
                .transition(.opacity.combined(with: .scale(scale: 0.97)))
                .zIndex(16)
            }

            if isToolboxPresented {
                ToolboxSheetView(
                    vm: vm,
                    isPresented: $isToolboxPresented,
                    selectedTab: toolboxInitialTab,
                    onOpenAPIWatcher: { openDRBCPanel() }
                )
                .transition(.opacity.combined(with: .scale(scale: 0.97)))
                .zIndex(17)
            }

            // Toast Notification
            if let toast = vm.toastMessage {
                Text(toast)
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Color.black.opacity(0.84))
                    .clipShape(Capsule())
                    .padding(.top, 10)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .zIndex(20)
            }

            // Auto-Clicker Element Picker Banner
            if vm.isPickerWaiting {
                HStack(spacing: 8) {
                    Image(systemName: "hand.tap.fill")
                    Text("連打したい要素をタップしてください")
                        .font(.caption.bold())
                    Button("キャンセル") {
                        vm.isPickerWaiting = false
                    }
                    .font(.caption.bold())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.white.opacity(0.2))
                    .clipShape(Capsule())
                }
                .foregroundColor(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Color.red.opacity(0.9))
                .clipShape(Capsule())
                .padding(.top, 12)
                .zIndex(21)
            }
        }
        .animation(.easeInOut(duration: 0.18), value: vm.toastMessage)
        .animation(.easeInOut(duration: 0.18), value: isEditingURL)

        .sheet(isPresented: $isTabsPresented) {
            TabsSheetView(vm: vm)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $isBookmarksPresented) {
            BookmarksHistorySheetView(vm: vm)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showDownloadsPasskeysSheet) {
            RevolverDownloadsAndPasskeysSheet(
                initialTab: downloadsSheetInitialTab,
                currentBrowserURL: vm.currentURL
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        // キーボード表示監視
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            isKeyboardVisible = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            isKeyboardVisible = false
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .background {
                vm.saveLastURL()
                vm.setBrowserVisible(false)
            } else if newPhase == .active && hub.activeModuleID == RevolverIntegratedModule.moduleID {
                vm.setBrowserVisible(true)
            }
        }
        .onChange(of: hub.activeModuleID) { _, newID in
            vm.setBrowserVisible(newID == RevolverIntegratedModule.moduleID)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willTerminateNotification)) { _ in
            vm.saveLastURL()
        }
    }

    private func beginURLEditing() {
        addressInput = vm.urlText
        isEditingURL = true
        isURLFieldFocused = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            UIApplication.shared.sendAction(#selector(UIResponder.selectAll(_:)), to: nil, from: nil, for: nil)
        }
    }

    private func dismissURLEditing() {
        isEditingURL = false
        isURLFieldFocused = false
    }

    private func triggerLightHaptic() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    private func closeAllFloatingPanels() {
        isToolboxPresented = false
        showDRBCPanel = false
    }

    private func openDRBCPanel() {
        let next = !showDRBCPanel
        closeAllFloatingPanels()
        withAnimation(.easeInOut(duration: 0.16)) { showDRBCPanel = next }
    }

    private func openToolboxPanel() {
        let next = !isToolboxPresented
        closeAllFloatingPanels()
        withAnimation(.easeInOut(duration: 0.16)) { isToolboxPresented = next }
    }

    // MARK: - Native API Watcher Contextual Overlay (Bottom-Left, Non-Overlapping)

    private var apiWatcherOverlay: some View {
        VStack {
            Spacer()
            HStack {
                DRBCFloatingButton(drbc: vm.drbcManager, isToolEnabled: vm.apiWatcherEnabled) {
                    openDRBCPanel()
                }
                .padding(.leading, 12)
                .padding(.bottom, 14)
                Spacer()
            }
        }
    }

    // MARK: - Safari-Style Bottom Bar

    private var safariBottomBar: some View {
        VStack(spacing: 6) {
            Divider()

            // Address Pill with Active Status Badges + Swipe to Switch Tabs + Context Menu
            HStack(spacing: 6) {
                if !isEditingURL {
                    if vm.isPatchedPageActive {
                        badgePill("PATCH", color: .green)
                    }
                    if vm.randomMode != .normal {
                        badgePill("RNG", color: .pink)
                    }
                    if vm.activeProfile != .defaultProfile {
                        badgePill(vm.activeProfile.rawValue, color: .purple)
                    }
                    if vm.speedMultiplier != 1.0 {
                        badgePill("\(String(format: "%.1fx", vm.speedMultiplier))", color: .orange)
                    }
                    if vm.apiWatcherEnabled {
                        badgePill("API", color: vm.drbcManager.config.mode == .rules ? .green : .orange)
                    }
                }

                if isEditingURL {
                    TextField("URLまたは検索語を入力", text: $addressInput)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .keyboardType(.webSearch)
                        .submitLabel(.go)
                        .focused($isURLFieldFocused)
                        .font(.subheadline)
                        .onSubmit {
                            vm.navigate(to: addressInput)
                            dismissURLEditing()
                        }

                    if !addressInput.isEmpty {
                        Button {
                            addressInput = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundColor(.secondary)
                        }
                    }

                    Button("キャンセル") {
                        dismissURLEditing()
                    }
                    .font(.subheadline)
                    .foregroundColor(.blue)
                } else {
                    Button {
                        beginURLEditing()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: vm.currentURL?.scheme == "https" ? "lock.fill" : "globe")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                            Text(displayHost)
                                .font(.subheadline)
                                .foregroundColor(.primary)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .contextMenu {
                        if let url = vm.currentURL {
                            Button {
                                UIPasteboard.general.string = url.absoluteString
                                vm.showToast("URLをコピーしました")
                            } label: {
                                Label("URLをコピー", systemImage: "doc.on.doc")
                            }
                            ShareLink(item: url) {
                                Label("共有", systemImage: "square.and.arrow.up")
                            }
                            Button {
                                RevolverPasskeyManager.shared.openInSafariPasskeySheet(url: url)
                            } label: {
                                Label("Safariでパスキーログイン", systemImage: "person.badge.key.fill")
                            }
                            if ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
                                Button {
                                    bgDownloader.enqueueFromWebView(
                                        url: url,
                                        suggestedFileName: nil,
                                        referer: url.absoluteString,
                                        userAgent: vm.webView.customUserAgent,
                                        webView: vm.webView
                                    )
                                } label: {
                                    Label("このURLをBGダウンロード", systemImage: "arrow.down.circle")
                                }
                            }
                        }
                        Button {
                            vm.toggleCurrentPageBookmark()
                            triggerLightHaptic()
                        } label: {
                            Label(
                                vm.isCurrentPageBookmarked ? "ブックマークから削除" : "ブックマークに追加",
                                systemImage: vm.isCurrentPageBookmarked ? "star.slash" : "star"
                            )
                        }
                        Button {
                            vm.openNewTab(url: URL(string: "https://www.google.com")!, switchTo: true)
                            triggerLightHaptic()
                        } label: {
                            Label("新しいタブを開く", systemImage: "plus.square")
                        }
                    }

                    Button {
                        vm.reloadOrStop()
                    } label: {
                        Image(systemName: vm.isLoading ? "xmark" : "arrow.clockwise")
                            .font(.subheadline)
                            .foregroundColor(.primary)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(Color(.secondarySystemBackground))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .padding(.horizontal, 12)
            .padding(.bottom, isEditingURL ? 6 : 0)
            .gesture(
                DragGesture(minimumDistance: 36, coordinateSpace: .local)
                    .onEnded { value in
                        guard !isEditingURL, abs(value.translation.width) > abs(value.translation.height) else { return }
                        if value.translation.width < -36 {
                            vm.selectAdjacentTab(offset: 1)
                            triggerLightHaptic()
                        } else if value.translation.width > 36 {
                            vm.selectAdjacentTab(offset: -1)
                            triggerLightHaptic()
                        }
                    }
            )

            // Safari-style Action Row (Hidden while URL keyboard is active)
            if !isEditingURL {
                HStack {
                    // Back button with long-press back history menu
                    Button { vm.goBack() } label: {
                        Image(systemName: "chevron.backward")
                            .font(.title3)
                            .frame(maxWidth: .infinity, minHeight: 32)
                            .contentShape(Rectangle())
                    }
                    .disabled(!vm.canGoBack)
                    .contextMenu {
                        let items = vm.backForwardHistory(back: true)
                        if items.isEmpty {
                            Text("戻る履歴なし")
                        } else {
                            ForEach(items, id: \.self) { item in
                                Button {
                                    vm.go(to: item)
                                } label: {
                                    Text(item.title?.isEmpty == false ? item.title! : item.url.absoluteString)
                                }
                            }
                        }
                    }

                    // Forward button with long-press forward history menu
                    Button { vm.goForward() } label: {
                        Image(systemName: "chevron.forward")
                            .font(.title3)
                            .frame(maxWidth: .infinity, minHeight: 32)
                            .contentShape(Rectangle())
                    }
                    .disabled(!vm.canGoForward)
                    .contextMenu {
                        let items = vm.backForwardHistory(back: false)
                        if items.isEmpty {
                            Text("進む履歴なし")
                        } else {
                            ForEach(items, id: \.self) { item in
                                Button {
                                    vm.go(to: item)
                                } label: {
                                    Text(item.title?.isEmpty == false ? item.title! : item.url.absoluteString)
                                }
                            }
                        }
                    }

                    Button {
                        isBookmarksPresented = true
                    } label: {
                        Image(systemName: vm.isCurrentPageBookmarked ? "book.fill" : "book")
                            .font(.title3)
                            .foregroundColor(vm.isCurrentPageBookmarked ? .blue : .primary)
                            .frame(maxWidth: .infinity, minHeight: 32)
                            .contentShape(Rectangle())
                    }
                    .contextMenu {
                        Button {
                            vm.toggleCurrentPageBookmark()
                            triggerLightHaptic()
                        } label: {
                            Label(
                                vm.isCurrentPageBookmarked ? "ブックマークから削除" : "このページをブックマーク",
                                systemImage: vm.isCurrentPageBookmarked ? "star.slash" : "star"
                            )
                        }
                    }

                    // BG Downloads & Passkeys Button
                    Button {
                        downloadsSheetInitialTab = .downloads
                        showDownloadsPasskeysSheet = true
                    } label: {
                        ZStack(alignment: .topTrailing) {
                            Image(systemName: bgDownloader.activeCount > 0 ? "arrow.down.circle.fill" : "arrow.down.circle")
                                .font(.title3)
                                .foregroundColor(bgDownloader.activeCount > 0 ? .green : .primary)
                            if bgDownloader.activeCount > 0 {
                                Text("\(bgDownloader.activeCount)")
                                    .font(.system(size: 9, weight: .bold))
                                    .foregroundStyle(.black)
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 1)
                                    .background(ReEXTheme.accent)
                                    .clipShape(Capsule())
                                    .offset(x: 8, y: -5)
                            }
                        }
                        .frame(maxWidth: .infinity, minHeight: 32)
                        .contentShape(Rectangle())
                    }
                    .contextMenu {
                        Button {
                            downloadsSheetInitialTab = .downloads
                            showDownloadsPasskeysSheet = true
                        } label: {
                            Label("BGダウンロード一覧", systemImage: "arrow.down.circle")
                        }
                        Button {
                            downloadsSheetInitialTab = .passkeys
                            showDownloadsPasskeysSheet = true
                        } label: {
                            Label("パスキー管理", systemImage: "person.badge.key.fill")
                        }
                        if let url = vm.currentURL {
                            Button {
                                RevolverPasskeyManager.shared.openInSafariPasskeySheet(url: url)
                            } label: {
                                Label("Safariでパスキーログイン", systemImage: "safari")
                            }
                        }
                    }

                    Button {
                        isTabsPresented = true
                    } label: {
                        ZStack {
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .stroke(Color.primary, lineWidth: 1.7)
                                .frame(width: 22, height: 22)
                            Text("\(vm.tabs.count)")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundColor(.primary)
                        }
                        .frame(maxWidth: .infinity, minHeight: 32)
                        .contentShape(Rectangle())
                    }
                    .contextMenu {
                        Button {
                            vm.openNewTab(url: URL(string: "https://www.google.com")!, switchTo: true)
                            triggerLightHaptic()
                        } label: {
                            Label("新しいタブを開く", systemImage: "plus.square")
                        }
                        Button(role: .destructive) {
                            vm.closeTab(vm.activeTabID)
                            triggerLightHaptic()
                        } label: {
                            Label("このタブを閉じる", systemImage: "xmark.square")
                        }
                    }

                    Button {
                        vm.refreshStorage()
                        vm.refreshCookies()
                        vm.refreshLoadedScripts()
                        openToolboxPanel()
                    } label: {
                        Image(systemName: "ellipsis.circle.fill")
                            .font(.title2)
                            .foregroundColor(.blue)
                            .frame(maxWidth: .infinity, minHeight: 32)
                            .contentShape(Rectangle())
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 6)
            }
        }
        .background(.ultraThinMaterial)
    }

    private func badgePill(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 9, weight: .bold))
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(color.opacity(0.2))
            .foregroundColor(color)
            .clipShape(Capsule())
    }

    private var displayHost: String {
        if let host = vm.currentURL?.host, !host.isEmpty {
            return host
        }
        return vm.urlText.isEmpty ? "URLを入力" : vm.urlText
    }
}
