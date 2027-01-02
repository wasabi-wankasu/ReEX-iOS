// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import SwiftUI
import WebKit

// MARK: - Re:Tube WebView Host

private struct ReTubeWebViewRepresentable: UIViewRepresentable {
    let webView: WKWebView
    let isAttached: Bool

    func makeUIView(context: Context) -> UIView {
        let container = UIView()
        container.backgroundColor = UIColor(red: 0.059, green: 0.059, blue: 0.059, alpha: 1.0)
        if isAttached {
            embedWebView(in: container)
        }
        return container
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        if isAttached {
            if webView.superview !== uiView {
                webView.removeFromSuperview()
                embedWebView(in: uiView)
            }
        } else if webView.superview === uiView {
            // Detach from UIWindow when hidden so WebKit throttles WebContent & GPU to ~0% CPU
            webView.removeFromSuperview()
        }
    }

    private func embedWebView(in container: UIView) {
        webView.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(webView)
        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: container.topAnchor),
            webView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: container.trailingAnchor)
        ])
    }
}

// MARK: - Re:Tube Native-Feel Root View

struct ReTubeRootView: View {
    @StateObject private var vm = ReTubeViewModel()
    @ObservedObject private var hub = AppHubManager.shared
    @EnvironmentObject private var player: PlayerManager
    @EnvironmentObject private var downloadManager: DownloadManager
    @EnvironmentObject private var preferences: AppPreferences

    @State private var showSettings = false
    @State private var showHandoffSheet = false
    @State private var isSearchActive = false
    @State private var searchQuery = ""
    @FocusState private var isSearchFocused: Bool

    private static let accent = Color(hex: 0xFF2D55)
    private var bgColor: Color {
        preferences.powerSaverModeEnabled ? Color.black : Color(hex: 0x0F0F0F)
    }

    private var shouldKeepWebViewInWindow: Bool {
        if hub.activeModuleID == ReTubeIntegratedModule.moduleID {
            return true
        }
        if !preferences.powerSaverModeEnabled {
            return true
        }
        return vm.isWebMediaPlaying && vm.backgroundPlayEnabled
    }

    var body: some View {
        ZStack(alignment: .top) {
            bgColor.ignoresSafeArea()

            VStack(spacing: 0) {
                if !vm.isTopBarHidden || isSearchActive {
                    nativeTopBar
                        .transition(.move(edge: .top).combined(with: .opacity))
                }

                ZStack(alignment: .top) {
                    ReTubeWebViewRepresentable(
                        webView: vm.webView,
                        isAttached: shouldKeepWebViewInWindow
                    )
                    .ignoresSafeArea(.container, edges: .horizontal)

                    // Slim non-shifting loading indicator
                    ProgressView(value: vm.estimatedProgress)
                        .progressViewStyle(.linear)
                        .tint(Self.accent)
                        .frame(height: 2)
                        .opacity(vm.isLoading && vm.estimatedProgress < 1.0 ? 1 : 0)
                        .animation(.easeOut(duration: 0.16), value: vm.isLoading)
                        .allowsHitTesting(false)

                    overlayHUDLayer
                }

                nativeBottomTabBar
            }
        }
        .animation(.easeOut(duration: 0.2), value: vm.isTopBarHidden)
        .onAppear {
            vm.onPlaybackStartedInReTube = { [weak player] in
                if player?.isPlaying == true {
                    player?.pause()
                }
            }
        }
        .onChange(of: shouldKeepWebViewInWindow) { _, keepAlive in
            vm.webView.setAllMediaPlaybackSuspended(!keepAlive)
        }
        .sheet(isPresented: $showSettings) {
            ReTubeSettingsSheet(vm: vm)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showHandoffSheet) {
            ReTubeHandoffSheet(
                vm: vm,
                onStreamInReEX: { item in
                    vm.pauseWebPlayback()
                    player.playOnlineItem(item)
                    ReEXToastManager.shared.show("Re:EX で「\(item.title)」を再生開始", icon: "waveform")
                },
                onDownloadToReEX: { item, mode in
                    Task {
                        _ = await vm.syncCookiesToReEX()
                        downloadManager.enqueueOnlineItem(
                            item,
                            mode: mode,
                            videoQuality: preferences.defaultVideoQuality,
                            audioFormat: preferences.defaultAudioFormat
                        )
                        ReEXToastManager.shared.show(
                            mode == .audio ? "Re:EX 音声DLを即開始しました" : "Re:EX 動画DLを即開始しました",
                            icon: "arrow.down.circle.fill"
                        )
                    }
                }
            )
            .presentationDetents([.height(310)])
            .presentationDragIndicator(.visible)
        }
    }

    // MARK: - Native App Top Header + Search Bar

    private var nativeTopBar: some View {
        HStack(spacing: 8) {
            if isSearchActive {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(ReEXTheme.textSecondary)
                    TextField("Re:Tube で検索...", text: $searchQuery)
                        .font(.subheadline)
                        .foregroundStyle(.white)
                        .submitLabel(.search)
                        .focused($isSearchFocused)
                        .onSubmit {
                            vm.performSearch(searchQuery)
                            isSearchActive = false
                            isSearchFocused = false
                        }
                    if !searchQuery.isEmpty {
                        Button {
                            searchQuery = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(ReEXTheme.textSecondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10)
                .frame(height: 36)
                .background(Color.white.opacity(0.10))
                .clipShape(Capsule())

                Button("キャンセル") {
                    withAnimation(.easeOut(duration: 0.16)) {
                        isSearchActive = false
                        isSearchFocused = false
                    }
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white.opacity(0.85))
            } else {
                if vm.canGoBack {
                    Button {
                        vm.goBack()
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 34, height: 34)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }

                // App Brand Mark
                HStack(spacing: 5) {
                    Image(systemName: "play.rectangle.fill")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(Self.accent)
                    Text("Re:Tube")
                        .font(.system(size: 16, weight: .heavy, design: .rounded))
                        .foregroundStyle(.white)
                }

                Spacer(minLength: 4)

                // Speed Pill (when watching a video)
                if vm.isOnWatchPage {
                    Button {
                        vm.cyclePlaybackRate()
                    } label: {
                        let rateText = vm.defaultPlaybackRate == floor(vm.defaultPlaybackRate)
                            ? "\(Int(vm.defaultPlaybackRate))x"
                            : String(format: "%.2gx", vm.defaultPlaybackRate)
                        Text(rateText)
                            .font(.caption2.monospacedDigit().weight(.bold))
                            .foregroundStyle(abs(vm.defaultPlaybackRate - 1.0) > 0.05 ? Self.accent : .white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(Color.white.opacity(0.10))
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)

                    Button {
                        vm.togglePictureInPicture()
                    } label: {
                        Image(systemName: "pip.enter")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 34, height: 34)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    withAnimation(.easeOut(duration: 0.16)) {
                        isSearchActive = true
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                        isSearchFocused = true
                    }
                } label: {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 34, height: 34)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    showSettings = true
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 34, height: 34)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(bgColor.opacity(0.98))
        .overlay(
            Rectangle()
                .fill(Color.white.opacity(0.07))
                .frame(height: 0.5),
            alignment: .bottom
        )
    }

    // MARK: - Gesture HUD, 2x Boost Pill, Toast, & Dislike/SB Badges

    private var overlayHUDLayer: some View {
        ZStack {
            // Double-tap Left / Right Seek HUD
            if let seek = vm.seekHUD {
                HStack {
                    if seek.isForward { Spacer() }
                    VStack(spacing: 4) {
                        Image(systemName: seek.isForward ? "goforward" : "gobackward")
                            .font(.system(size: 24, weight: .bold))
                        Text(seek.isForward ? "+\(seek.totalSeconds)秒" : "-\(seek.totalSeconds)秒")
                            .font(.caption.monospacedDigit().weight(.bold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 14)
                    .background(Color.black.opacity(0.72))
                    .clipShape(Capsule())
                    .padding(.horizontal, 26)
                    if !seek.isForward { Spacer() }
                }
                .padding(.top, 72)
                .frame(maxHeight: .infinity, alignment: .top)
                .transition(.scale(scale: 0.9).combined(with: .opacity))
                .allowsHitTesting(false)
            }

            VStack(spacing: 8) {
                if vm.isHoldBoost2xActive {
                    HStack(spacing: 5) {
                        Image(systemName: "forward.fill")
                            .font(.caption2.weight(.bold))
                        Text("2.0x 早送り再生中")
                            .font(.caption.weight(.bold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(Color.black.opacity(0.84))
                    .overlay(Capsule().stroke(Self.accent.opacity(0.7), lineWidth: 1))
                    .clipShape(Capsule())
                    .transition(.move(edge: .top).combined(with: .opacity))
                } else if let toast = vm.bannerToast {
                    Text(toast)
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Color.black.opacity(0.86))
                        .overlay(Capsule().stroke(Self.accent.opacity(0.55), lineWidth: 1))
                        .clipShape(Capsule())
                        .shadow(color: .black.opacity(0.35), radius: 8, y: 3)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }

                Spacer()

                if vm.currentVideoID != nil,
                   !vm.isOnShortsPage,
                   (vm.dislikeStats?.dislikes != nil || vm.activeSponsorSegmentCount > 0) {
                    HStack(spacing: 8) {
                        if let dislikes = vm.dislikeStats?.dislikes {
                            HStack(spacing: 4) {
                                if let likes = vm.dislikeStats?.likes {
                                    Image(systemName: "hand.thumbsup.fill")
                                        .font(.system(size: 10, weight: .bold))
                                        .foregroundStyle(ReEXTheme.success)
                                    Text(ReTubeDislikeStats.formatCompactJP(likes))
                                        .font(.caption2.monospacedDigit().weight(.bold))
                                        .foregroundStyle(.white)
                                    Text("·")
                                        .foregroundStyle(ReEXTheme.textSecondary)
                                }
                                Image(systemName: "hand.thumbsdown.fill")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(Self.accent)
                                Text(ReTubeDislikeStats.formatCompactJP(dislikes))
                                    .font(.caption2.monospacedDigit().weight(.bold))
                                    .foregroundStyle(.white)
                            }
                        }

                        if vm.activeSponsorSegmentCount > 0 {
                            HStack(spacing: 3) {
                                Image(systemName: "forward.end.alt.fill")
                                    .font(.system(size: 9, weight: .bold))
                                    .foregroundStyle(ReEXTheme.accent)
                                Text("SB \(vm.activeSponsorSegmentCount)")
                                    .font(.caption2.monospacedDigit().weight(.bold))
                                    .foregroundStyle(ReEXTheme.accent)
                            }
                        }
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(Color(hex: 0x111620).opacity(0.88))
                    .clipShape(Capsule())
                    .overlay(Capsule().stroke(Color.white.opacity(0.12), lineWidth: 0.7))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 12)
                    .padding(.bottom, 10)
                    .allowsHitTesting(false)
                    .transition(.opacity)
                }
            }
            .padding(.top, 8)
            .allowsHitTesting(false)
        }
    }

    // MARK: - Native App 5-Tab Bottom Bar

    private var nativeBottomTabBar: some View {
        HStack(spacing: 0) {
            tabButton(.home)
            if !vm.hideShortsEnabled {
                tabButton(.shorts)
            }
            tabButton(.subscriptions)
            tabButton(.library)

            // 1-Tap Re:EX Save / Stream Bridge
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                if vm.buildCurrentOnlineTrackItem() != nil {
                    showHandoffSheet = true
                } else {
                    vm.showBannerToast("動画・ショートを開いた状態でタップしてください")
                }
            } label: {
                VStack(spacing: 3) {
                    Image(systemName: vm.currentVideoID != nil ? "arrow.down.circle.fill" : "arrow.down.circle")
                        .font(.system(size: 19, weight: .semibold))
                    Text("Re:EX保存")
                        .font(.system(size: 9, weight: .bold))
                        .lineLimit(1)
                }
                .foregroundStyle(vm.currentVideoID != nil ? ReEXTheme.accent : Color.white.opacity(0.55))
                .frame(maxWidth: .infinity, minHeight: 48)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 4)
        .padding(.top, 4)
        .padding(.bottom, 4)
        .background(vm.isOnShortsPage ? Color.black.opacity(0.94) : bgColor.opacity(0.98))
        .overlay(
            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(height: 0.5),
            alignment: .top
        )
    }

    private func tabButton(_ tab: ReTubeTab) -> some View {
        let isActive = (vm.activeTab == tab && !vm.isOnWatchPage)
        return Button {
            vm.selectTab(tab)
        } label: {
            VStack(spacing: 3) {
                Image(systemName: isActive ? tab.activeIcon : tab.icon)
                    .font(.system(size: 19, weight: isActive ? .bold : .regular))
                Text(tab.label)
                    .font(.system(size: 9, weight: isActive ? .bold : .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(isActive ? .white : Color.white.opacity(0.58))
            .frame(maxWidth: .infinity, minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Re:Tube Settings Sheet

private struct ReTubeSettingsSheet: View {
    @ObservedObject var vm: ReTubeViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var cookieSyncStatus: String? = nil

    var body: some View {
        NavigationStack {
            List {
                Section("アプリ版ジェスチャー & 再生") {
                    Toggle(isOn: $vm.nativeGesturesEnabled) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("ネイティブ操作ジェスチャー")
                            Text("左右ダブルタップ早送り/戻し・長押し2倍速・ピンチ拡大")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Picker("ダブルタップ移動秒数", selection: $vm.seekStepSeconds) {
                        Text("5秒").tag(5)
                        Text("10秒").tag(10)
                        Text("15秒").tag(15)
                        Text("30秒").tag(30)
                    }

                    Picker("デフォルト再生速度", selection: $vm.defaultPlaybackRate) {
                        Text("0.75x").tag(0.75)
                        Text("1.0x (標準)").tag(1.0)
                        Text("1.25x").tag(1.25)
                        Text("1.5x").tag(1.5)
                        Text("1.75x").tag(1.75)
                        Text("2.0x").tag(2.0)
                    }
                }

                Section("再生・快適化パッチ") {
                    Toggle("広告・プロモ非表示 & 自動スキップ", isOn: $vm.adBlockEnabled)
                    Toggle("バックグラウンド再生を維持", isOn: $vm.backgroundPlayEnabled)
                    Toggle("SponsorBlock（スポンサー区間スキップ）", isOn: $vm.sponsorBlockEnabled)
                    Toggle("高評価 / 低評価カウント表示", isOn: $vm.returnDislikeEnabled)
                    Toggle("アプリ起動バナーを非表示", isOn: $vm.hideAppUpsellEnabled)
                    Toggle("ショートタブ・枠を非表示", isOn: $vm.hideShortsEnabled)
                }

                Section("Re:EX 連携") {
                    Button {
                        Task {
                            let count = await vm.syncCookiesToReEX()
                            cookieSyncStatus = "Cookie \(count) 件を Re:EX と同期しました"
                        }
                    } label: {
                        Label("ログイン Cookie を Re:EX ダウンロードへ同期", systemImage: "key.horizontal.fill")
                    }

                    Button {
                        vm.reload()
                        dismiss()
                    } label: {
                        Label("ページを再読み込み", systemImage: "arrow.clockwise")
                    }

                    if let status = cookieSyncStatus {
                        Text(status)
                            .font(.caption)
                            .foregroundStyle(ReEXTheme.success)
                    }
                }
            }
            .navigationTitle("Re:Tube 設定")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完了") { dismiss() }
                        .fontWeight(.bold)
                }
            }
        }
    }
}

// MARK: - Re:Tube -> Re:EX Handoff Sheet

private struct ReTubeHandoffSheet: View {
    @ObservedObject var vm: ReTubeViewModel
    let onStreamInReEX: (OnlineTrackItem) -> Void
    let onDownloadToReEX: (OnlineTrackItem, DownloadMode) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                if let item = vm.buildCurrentOnlineTrackItem() {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.title)
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.white)
                            .lineLimit(2)
                        Text(item.artist)
                            .font(.caption)
                            .foregroundStyle(ReEXTheme.textSecondary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(ReEXTheme.surface)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                    HStack(spacing: 10) {
                        Button {
                            onDownloadToReEX(item, .audio)
                            dismiss()
                        } label: {
                            Label("音声で保存", systemImage: "music.note")
                                .font(.subheadline.weight(.bold))
                                .frame(maxWidth: .infinity)
                                .frame(height: 46)
                                .background(ReEXTheme.accentGradient)
                                .foregroundStyle(.white)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .buttonStyle(.plain)

                        Button {
                            onDownloadToReEX(item, .video)
                            dismiss()
                        } label: {
                            Label("動画で保存", systemImage: "film.fill")
                                .font(.subheadline.weight(.bold))
                                .frame(maxWidth: .infinity)
                                .frame(height: 46)
                                .background(ReEXTheme.surfaceElevated)
                                .foregroundStyle(.white)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }

                    Button {
                        onStreamInReEX(item)
                        dismiss()
                    } label: {
                        Label("Re:EX プレイヤーでバックグラウンド再生", systemImage: "waveform")
                            .font(.caption.weight(.bold))
                            .frame(maxWidth: .infinity)
                            .frame(height: 40)
                            .background(ReEXTheme.surface)
                            .foregroundStyle(ReEXTheme.accent)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.plain)
                } else {
                    Text("動画ページを開いた状態で実行してください")
                        .font(.subheadline)
                        .foregroundStyle(ReEXTheme.textSecondary)
                }
            }
            .padding(14)
            .background(ReEXTheme.background.ignoresSafeArea())
            .navigationTitle("Re:EX へ保存・連携")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("閉じる") { dismiss() }
                        .foregroundStyle(ReEXTheme.accent)
                }
            }
        }
    }
}

// MARK: - App Hub Registration

struct ReTubeIntegratedModule: ReEXIntegratedAppModule {
    static let moduleID = "reex.module.retube"

    let id = ReTubeIntegratedModule.moduleID
    let name = "Re:Tube"
    let subtitle = "動画アプリ"
    let iconName = "play.rectangle.fill"
    let accentHex: UInt32 = 0xFF2D55

    @MainActor
    func makeRootView() -> AnyView {
        AnyView(ReTubeRootView())
    }
}
