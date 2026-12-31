// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import SwiftUI
import SwiftData
import WebKit
import UniformTypeIdentifiers

// MARK: - Persistent WKWebView Host (Keeps Both Ch.A and Ch.B Live Simultaneously)

private struct ReVoiceSlotWebViewHost: UIViewRepresentable {
    let webView: WKWebView
    let isModuleActive: Bool
    let keepAliveInBackground: Bool

    func makeUIView(context: Context) -> UIView {
        let container = UIView()
        container.backgroundColor = UIColor(red: 0.05, green: 0.06, blue: 0.09, alpha: 1.0)
        return container
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        let shouldAttach = isModuleActive || keepAliveInBackground || !AppPreferences.shared.powerSaverModeEnabled
        if shouldAttach {
            if webView.superview !== uiView {
                webView.removeFromSuperview()
                webView.translatesAutoresizingMaskIntoConstraints = false
                uiView.addSubview(webView)
                NSLayoutConstraint.activate([
                    webView.leadingAnchor.constraint(equalTo: uiView.leadingAnchor),
                    webView.trailingAnchor.constraint(equalTo: uiView.trailingAnchor),
                    webView.topAnchor.constraint(equalTo: uiView.topAnchor),
                    webView.bottomAnchor.constraint(equalTo: uiView.bottomAnchor)
                ])
            }
        } else if webView.superview === uiView {
            webView.removeFromSuperview()
        }
    }
}

// MARK: - Custom SFX Audio File Picker

private struct ReVoiceAudioPicker: UIViewControllerRepresentable {
    let onPick: ([URL]) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onPick: onPick) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(
            forOpeningContentTypes: [.audio, .mp3, .mpeg4Audio, .wav],
            asCopy: false
        )
        picker.allowsMultipleSelection = true
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: ([URL]) -> Void
        init(onPick: @escaping ([URL]) -> Void) { self.onPick = onPick }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            onPick(urls)
        }
    }
}

// MARK: - Re:voice Root View (Dual-Slot Ch.A <-> Ch.B WebRTC Bridge + BGM + SFX)

struct ReVoiceRootView: View {
    enum MixerTab: String, CaseIterable {
        case bridge = "相互中継"
        case bgm = "BGM"
        case sfx = "効果音"
    }

    @StateObject private var engine = ReVoiceEngine()
    @ObservedObject private var hub = AppHubManager.shared
    @EnvironmentObject private var player: PlayerManager
    @Query(sort: \MediaItem.addedAt, order: .reverse) private var allReEXTracks: [MediaItem]

    @State private var roomInput = ""
    @State private var showMixerPanel = true
    @State private var mixerTab: MixerTab = .bridge
    @State private var showBGMPicker = false
    @State private var showSFXFilePicker = false

    private static let accent = Color(hex: 0x10B981)

    private var isModuleActive: Bool {
        hub.activeModuleID == ReVoiceIntegratedModule.moduleID
    }

    private var reexAudioTracks: [MediaItem] {
        allReEXTracks.filter { !$0.isInTrash && !$0.localFileName.isEmpty }
    }

    var body: some View {
        VStack(spacing: 0) {
            slotSwitchHeader
            ReVoiceSlotControlBar(
                slot: engine.activeSlot,
                roomInput: $roomInput,
                accent: Self.accent
            )

            // Dual mounted WebViews keep BOTH Ch.A and Ch.B WebRTC calls live simultaneously!
            ZStack(alignment: .top) {
                ReVoiceSlotWebViewHost(
                    webView: engine.slotA.webView,
                    isModuleActive: isModuleActive,
                    keepAliveInBackground: engine.slotA.isWebRTCConnected || engine.isBGMPlaying
                )
                .opacity(engine.activeSlotID == .slotA ? 1 : 0)
                .allowsHitTesting(engine.activeSlotID == .slotA)

                ReVoiceSlotWebViewHost(
                    webView: engine.slotB.webView,
                    isModuleActive: isModuleActive,
                    keepAliveInBackground: engine.slotB.isWebRTCConnected || engine.isBGMPlaying
                )
                .opacity(engine.activeSlotID == .slotB ? 1 : 0)
                .allowsHitTesting(engine.activeSlotID == .slotB)

                if let banner = engine.statusBanner {
                    Text(banner)
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Color.black.opacity(0.84))
                        .clipShape(Capsule())
                        .overlay(Capsule().stroke(Self.accent.opacity(0.6), lineWidth: 1))
                        .padding(.top, 10)
                        .transition(.move(edge: .top).combined(with: .opacity))
                        .allowsHitTesting(false)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            mixerDock
        }
        .background(ReEXTheme.background.ignoresSafeArea())
        .onAppear {
            engine.slotA.loadInitialIfBlank()
            if player.isPlaying {
                player.pause()
            }
        }
        .sheet(isPresented: $showBGMPicker) {
            ReVoiceBGMPickerSheet(tracks: reexAudioTracks) { track in
                engine.loadAndPlayBGM(title: track.title, fileURL: track.localFileURL)
            }
            .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showSFXFilePicker) {
            ReVoiceAudioPicker { urls in
                engine.importCustomSFX(from: urls)
            }
        }
    }

    // MARK: - Top Ch.A <-> Ch.B Slot Switcher

    private var slotSwitchHeader: some View {
        HStack(spacing: 8) {
            slotPill(slot: engine.slotA, isActive: engine.activeSlotID == .slotA) {
                engine.switchToSlot(.slotA)
                roomInput = ""
            }

            bridgeBadge

            slotPill(slot: engine.slotB, isActive: engine.activeSlotID == .slotB) {
                engine.switchToSlot(.slotB)
                roomInput = ""
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 8)
        .padding(.bottom, 6)
        .background(ReEXTheme.surface)
    }

    private func slotPill(slot: ReVoiceSlot, isActive: Bool, onTap: @escaping () -> Void) -> some View {
        ReVoiceSlotPillView(slot: slot, isActive: isActive, onTap: onTap)
    }

    private var bridgeBadge: some View {
        let label: String
        let active: Bool
        switch (engine.bridgeAToB, engine.bridgeBToA) {
        case (true, true): label = "A⇄B"; active = true
        case (true, false): label = "A→B"; active = true
        case (false, true): label = "B→A"; active = true
        case (false, false): label = "OFF"; active = false
        }
        return Button {
            if engine.bridgeAToB || engine.bridgeBToA {
                engine.bridgeAToB = false
                engine.bridgeBToA = false
            } else {
                engine.bridgeAToB = true
                engine.bridgeBToA = true
            }
            engine.showBanner(
                (engine.bridgeAToB || engine.bridgeBToA) ? "Ch.A ⇄ Ch.B 相互中継 ON" : "相互中継 OFF"
            )
        } label: {
            Text(label)
                .font(.system(size: 10.5, weight: .black, design: .rounded))
                .foregroundStyle(active ? .black : ReEXTheme.textSecondary)
                .padding(.horizontal, 9)
                .frame(height: 30)
                .background(active ? Self.accent : ReEXTheme.surfaceElevated)
                .clipShape(Capsule())
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Collapsible Live Bridge / BGM / SFX Dock

    private var mixerDock: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button {
                    engine.micMuted.toggle()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: engine.micMuted ? "mic.slash.fill" : "mic.fill")
                            .font(.caption.weight(.bold))
                        Text(engine.micMuted ? "ミュート" : "マイクON")
                            .font(.caption2.weight(.bold))
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 34)
                    .background(engine.micMuted ? Color.red.opacity(0.26) : Self.accent.opacity(0.22))
                    .foregroundStyle(engine.micMuted ? .red : Self.accent)
                    .clipShape(Capsule())
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if engine.isBGMPlaying {
                    Button {
                        engine.toggleBGMPlayPause()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "music.note")
                                .font(.caption2.weight(.bold))
                            Text(engine.currentBGMTitle)
                                .font(.caption2.weight(.semibold))
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 9)
                        .frame(height: 32)
                        .background(ReEXTheme.accent.opacity(0.18))
                        .foregroundStyle(ReEXTheme.accent)
                        .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }

                Spacer()

                Button {
                    withAnimation(.spring(response: 0.24, dampingFraction: 0.85)) {
                        showMixerPanel.toggle()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "slider.horizontal.3")
                        Text(showMixerPanel ? "閉じる" : "中継 / BGM / 効果音")
                            .font(.caption2.weight(.bold))
                        Image(systemName: showMixerPanel ? "chevron.down" : "chevron.up")
                            .font(.caption2)
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 34)
                    .background(ReEXTheme.surfaceElevated)
                    .foregroundStyle(.white)
                    .clipShape(Capsule())
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)

            if showMixerPanel {
                VStack(spacing: 10) {
                    HStack(spacing: 4) {
                        ForEach(MixerTab.allCases, id: \.self) { tab in
                            let selected = mixerTab == tab
                            Button {
                                mixerTab = tab
                            } label: {
                                Text(tab.rawValue)
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(selected ? .black : .white.opacity(0.85))
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 32)
                                    .background(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .fill(selected ? Self.accent : Color.clear)
                                    )
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(3)
                    .background(ReEXTheme.background)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                    switch mixerTab {
                    case .bridge:
                        bridgeControlsSection
                    case .bgm:
                        bgmControlsSection
                    case .sfx:
                        sfxControlsSection
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 12)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .background(ReEXTheme.surface)
        .overlay(alignment: .top) {
            Divider().overlay(Color.white.opacity(0.08))
        }
    }

    private var bridgeControlsSection: some View {
        VStack(spacing: 9) {
            Text("Ch.A と Ch.B で任意の WebRTC 通話ルームに入室すると、Re:voice を中継地点にして相互音声通信できます。ページ内を1回タップすると音声ミキサーが有効化されます。")
                .font(.caption2)
                .foregroundStyle(ReEXTheme.textSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)

            ReEXToggle(title: "Ch.A → Ch.B へ相手音声を中継", isOn: $engine.bridgeAToB)
            ReEXToggle(title: "Ch.B → Ch.A へ相手音声を中継", isOn: $engine.bridgeBToA)

            sliderRow(title: "中継音声レベル", value: $engine.bridgeGain, range: 0...2.0, tint: Self.accent)
            sliderRow(title: "自分のマイク音量", value: $engine.micGain, range: 0...2.0, tint: ReEXTheme.accent)
        }
    }

    private var sendTargetPicker: some View {
        HStack(spacing: 4) {
            Text("送出先")
                .font(.caption2.weight(.bold))
                .foregroundStyle(ReEXTheme.textSecondary)
            Spacer()
            ForEach(ReVoiceSendTarget.allCases) { target in
                let active = engine.sendTarget == target
                Button {
                    engine.sendTarget = target
                } label: {
                    Text(target.rawValue)
                        .font(.system(size: 10.5, weight: .bold))
                        .padding(.horizontal, 9)
                        .frame(height: 26)
                        .background(active ? Self.accent : ReEXTheme.surfaceElevated)
                        .foregroundStyle(active ? .black : .white.opacity(0.85))
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var bgmControlsSection: some View {
        VStack(spacing: 9) {
            sendTargetPicker

            HStack(spacing: 8) {
                Button {
                    showBGMPicker = true
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "music.note.list")
                        Text(engine.currentBGMTitle.isEmpty ? "Re:EX ライブラリから BGM 選曲" : engine.currentBGMTitle)
                            .lineLimit(1)
                    }
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 12)
                    .frame(maxWidth: .infinity)
                    .frame(height: 38)
                    .background(ReEXTheme.accent)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if engine.isBGMLoading {
                    ProgressView()
                        .tint(Self.accent)
                        .frame(width: 38, height: 38)
                } else if !engine.currentBGMTitle.isEmpty {
                    Button {
                        engine.toggleBGMPlayPause()
                    } label: {
                        Image(systemName: engine.isBGMPlaying ? "pause.fill" : "play.fill")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.white)
                            .frame(width: 40, height: 38)
                            .background(ReEXTheme.surfaceElevated)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.plain)

                    Button {
                        engine.stopBGM()
                    } label: {
                        Image(systemName: "stop.fill")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.red)
                            .frame(width: 40, height: 38)
                            .background(ReEXTheme.surfaceElevated)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }

            sliderRow(title: "相手へのBGM音量", value: $engine.bgmVolume, range: 0...1.5, tint: Self.accent)
            sliderRow(title: "自分のモニター音量", value: $engine.bgmMonitorVolume, range: 0...1.0, tint: ReEXTheme.accent)
            ReEXToggle(title: "BGMをループ再生", isOn: $engine.bgmLoopEnabled)
        }
    }

    private var sfxControlsSection: some View {
        VStack(spacing: 8) {
            sendTargetPicker

            HStack {
                sliderRow(title: "効果音音量", value: $engine.sfxVolume, range: 0...1.5, tint: Color(hex: 0xF59E0B))
                Button {
                    showSFXFilePicker = true
                } label: {
                    Label("追加", systemImage: "plus")
                        .font(.caption2.weight(.bold))
                        .padding(.horizontal, 10)
                        .frame(height: 30)
                        .background(ReEXTheme.surfaceElevated)
                        .foregroundStyle(Self.accent)
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
            }

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 6) {
                ForEach(ReVoiceBuiltInSFX.all) { sfx in
                    Button {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        engine.playBuiltInSFX(sfx.id)
                    } label: {
                        VStack(spacing: 3) {
                            Image(systemName: sfx.icon)
                                .font(.caption.weight(.bold))
                                .foregroundStyle(Color(hex: sfx.colorHex))
                            Text(sfx.label)
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 46)
                        .background(ReEXTheme.surfaceElevated)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .stroke(Color(hex: sfx.colorHex).opacity(0.35), lineWidth: 0.8)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }

            if !engine.customSFXList.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(engine.customSFXList) { sfx in
                            Button {
                                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                engine.playCustomSFX(sfx)
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "waveform")
                                        .font(.caption2)
                                        .foregroundStyle(Self.accent)
                                    Text(sfx.name)
                                        .font(.caption2.weight(.bold))
                                        .foregroundStyle(.white)
                                        .lineLimit(1)
                                }
                                .padding(.horizontal, 10)
                                .frame(height: 34)
                                .background(ReEXTheme.surfaceElevated)
                                .clipShape(Capsule())
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button(role: .destructive) {
                                    engine.removeCustomSFX(id: sfx.id)
                                } label: {
                                    Label("削除", systemImage: "trash")
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func sliderRow(title: String, value: Binding<Double>, range: ClosedRange<Double>, tint: Color) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(ReEXTheme.textSecondary)
                .frame(width: 104, alignment: .leading)
            Slider(value: value, in: range)
                .tint(tint)
            Text("\(Int(value.wrappedValue * 100))%")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.white)
                .frame(width: 38, alignment: .trailing)
        }
    }
}

// MARK: - Subviews Observing Individual Slot State (Zero Cross-Slot Redraws)

private struct ReVoiceSlotPillView: View {
    @ObservedObject var slot: ReVoiceSlot
    let isActive: Bool
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 6) {
                Circle()
                    .fill(slot.isWebRTCConnected ? Color(hex: 0x10B981) : (slot.webView.url != nil ? Color(hex: 0xF59E0B) : Color.gray.opacity(0.5)))
                    .frame(width: 7, height: 7)
                VStack(alignment: .leading, spacing: 1) {
                    Text("\(slot.slotID.displayName) · \(slot.selectedPreset.rawValue)")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(isActive ? .black : .white)
                        .lineLimit(1)
                    Text(slot.isReceivingRemoteAudio ? "相手音声受信中" : (slot.isWebRTCConnected ? "通話接続中" : "待機中"))
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(isActive ? .black.opacity(0.75) : ReEXTheme.textSecondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity)
            .frame(height: 38)
            .background(isActive ? Color(hex: slot.selectedPreset.accentHex) : ReEXTheme.surfaceElevated)
            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct ReVoiceSlotControlBar: View {
    @ObservedObject var slot: ReVoiceSlot
    @Binding var roomInput: String
    let accent: Color

    var body: some View {
        VStack(spacing: 5) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(ReVoiceServicePreset.allCases) { preset in
                        let active = slot.selectedPreset == preset
                        Button {
                            slot.selectPreset(preset)
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: preset.iconName)
                                    .font(.system(size: 10.5, weight: .bold))
                                Text(preset.rawValue)
                                    .font(.system(size: 11, weight: .bold))
                            }
                            .padding(.horizontal, 10)
                            .frame(height: 30)
                            .background(active ? Color(hex: preset.accentHex) : ReEXTheme.surfaceElevated)
                            .foregroundStyle(active ? .white : .white.opacity(0.8))
                            .clipShape(Capsule())
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10)
            }

            HStack(spacing: 5) {
                Button { slot.goBack() } label: {
                    Image(systemName: "chevron.left")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(slot.canGoBack ? .white : ReEXTheme.textSecondary.opacity(0.4))
                        .frame(width: 30, height: 32)
                }
                .disabled(!slot.canGoBack)

                Button { slot.reload() } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(width: 30, height: 32)
                }

                TextField("任意の WebRTC 通話 URL を入力 (https://...)", text: $roomInput)
                .font(.caption)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .frame(height: 32)
                .background(ReEXTheme.background)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .onSubmit {
                    slot.joinRoomOrURL(roomInput)
                }

                Button("開く") {
                    slot.joinRoomOrURL(roomInput)
                }
                .font(.caption2.weight(.bold))
                .foregroundStyle(.black)
                .padding(.horizontal, 10)
                .frame(height: 32)
                .background(accent)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                Button {
                    slot.toggleDesktopUA()
                } label: {
                    Text(slot.isDesktopUA ? "PC" : "携帯")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .frame(height: 32)
                        .background(ReEXTheme.surfaceElevated)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 5)

            if slot.isLoading && slot.estimatedProgress > 0 && slot.estimatedProgress < 1 {
                ProgressView(value: slot.estimatedProgress)
                    .tint(accent)
                    .scaleEffect(y: 0.5)
            }
        }
        .background(ReEXTheme.surface)
    }
}

// MARK: - Re:EX Library BGM Picker Sheet

private struct ReVoiceBGMPickerSheet: View {
    let tracks: [MediaItem]
    let onSelect: (MediaItem) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    private var filtered: [MediaItem] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return tracks }
        return tracks.filter {
            $0.title.localizedCaseInsensitiveContains(q) || $0.artist.localizedCaseInsensitiveContains(q)
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: 8) {
                    if filtered.isEmpty {
                        Text("Re:EX ライブラリに保存済みの曲がありません")
                            .font(.caption)
                            .foregroundStyle(ReEXTheme.textSecondary)
                            .padding(.top, 40)
                    } else {
                        ForEach(filtered) { track in
                            Button {
                                onSelect(track)
                                dismiss()
                            } label: {
                                HStack(spacing: 12) {
                                    ArtworkThumbnailView(
                                        url: track.activeArtworkURL,
                                        cornerRadius: 8,
                                        fallbackIcon: "music.note",
                                        maxPixelSize: 100
                                    )
                                    .frame(width: 44, height: 44)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(track.title)
                                            .font(.subheadline.weight(.bold))
                                            .foregroundStyle(.white)
                                            .lineLimit(1)
                                        Text(track.artist)
                                            .font(.caption2)
                                            .foregroundStyle(ReEXTheme.textSecondary)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    Image(systemName: "waveform.badge.plus")
                                        .foregroundStyle(Color(hex: 0x10B981))
                                }
                                .padding(10)
                                .background(ReEXTheme.surface)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(12)
            }
            .background(ReEXTheme.background.ignoresSafeArea())
            .navigationTitle("通話BGMを選曲")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, prompt: "曲名・アーティストで検索")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("閉じる") { dismiss() }
                }
            }
        }
    }
}

// MARK: - ReEXIntegratedAppModule Conformance

@MainActor
struct ReVoiceIntegratedModule: ReEXIntegratedAppModule {
    static let moduleID = "reex.module.revoice"

    let id: String = Self.moduleID
    let name: String = "Re:voice"
    let subtitle: String = "相互中継・BGM通話"
    let iconName: String = "mic.badge.plus"
    let accentHex: UInt32 = 0x10B981

    func makeRootView() -> AnyView {
        AnyView(ReVoiceRootView())
    }
}
