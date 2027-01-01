// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import SwiftUI
import PhotosUI
import SwiftData

struct FullPlayerView: View {
    enum StageMode: String, Hashable {
        case jacket = "ジャケット"
        case lyrics = "歌詞"
        case video = "動画"
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @EnvironmentObject private var player: PlayerManager
    @EnvironmentObject private var downloadManager: DownloadManager
    @EnvironmentObject private var preferences: AppPreferences

    @State private var stageMode: StageMode = .jacket
    @State private var showQueueSheet = false
    @State private var showSleepTimerSheet = false
    @State private var showEqualizerSheet = false
    @State private var showSpatialSheet = false
    @State private var showTrackInfoSheet = false
    @ObservedObject private var spatial = SpatialAudioSettings.shared
    @State private var showLyricsEditorSheet = false
    @State private var showLyricsPickerSheet = false
    @State private var lyricsDraftText = ""
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var enqueuedStreamID: String?

    // Unified HUD & VLC state
    @State private var showControls = true
    @State private var isScreenLocked = false
    @State private var aspectMode: VLCVideoAspectMode = .fit
    @State private var isScrubbing = false
    @State private var scrubValue: Double = 0
    @State private var hideControlsTask: Task<Void, Never>?

    // Center gesture HUD
    @State private var hudIcon: String?
    @State private var hudTitle: String?
    @State private var hudSubtitle: String?
    @State private var hudHideTask: Task<Void, Never>?

    private let playbackRates: [Float] = [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0]

    private var isVideoMode: Bool {
        player.isCurrentItemVideo && stageMode == .video
    }

    private var availableModes: [StageMode] {
        var modes: [StageMode] = [.jacket]
        if preferences.lyricsEnabled {
            modes.append(.lyrics)
        }
        if player.isCurrentItemVideo {
            modes.append(.video)
        }
        return modes
    }

    var body: some View {
        ZStack {
            backgroundLayer
            gestureHUDOverlay
            activeControlsLayer
        }
        .statusBarHidden(isVideoMode && !showControls)
        .onAppear {
            player.isFullPlayerPresented = true
            player.isFullPlayerControlsVisible = showControls
            stageMode = (player.isCurrentItemVideo && player.showVideoSurface) ? .video : .jacket
            if isVideoMode {
                player.handleVideoSurfaceVisibilityChanged(true)
                scheduleAutoHideIfVideo()
            }
        }
        .onChange(of: showControls) { _, visible in
            player.isFullPlayerControlsVisible = visible
        }
        .onChange(of: stageMode) { _, newMode in
            let wantVideo = (newMode == .video)
            if player.showVideoSurface != wantVideo {
                player.showVideoSurface = wantVideo
            }
            if wantVideo {
                player.handleVideoSurfaceVisibilityChanged(true)
            }
            showControls = true
            isScreenLocked = false
            if wantVideo {
                scheduleAutoHideIfVideo()
            } else {
                hideControlsTask?.cancel()
            }
        }
        .onChange(of: player.showVideoSurface) { _, isVideo in
            if isVideo && player.isCurrentItemVideo && stageMode != .video {
                stageMode = .video
            } else if !isVideo && stageMode == .video {
                stageMode = .jacket
            }
        }
        .onChange(of: preferences.lyricsEnabled) { _, enabled in
            if !enabled && stageMode == .lyrics {
                stageMode = .jacket
            }
        }
        .onDisappear {
            player.isFullPlayerPresented = false
            player.isFullPlayerControlsVisible = true
            hideControlsTask?.cancel()
            hudHideTask?.cancel()
        }
        .sheet(isPresented: $showQueueSheet) {
            QueueSheetView()
                .environmentObject(player)
                .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showSleepTimerSheet) {
            SleepTimerSheetView()
                .environmentObject(player)
                .presentationDetents([.height(340)])
        }
        .sheet(isPresented: $showEqualizerSheet) {
            EqualizerView()
                .environmentObject(player)
                .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showSpatialSheet) {
            SpatialAudioSheetView()
                .presentationDetents([.large])
        }
        .sheet(isPresented: $showTrackInfoSheet) {
            if let track = player.currentTrack {
                TrackUIDInfoSheet(track: track)
                    .presentationDetents([.medium])
            }
        }
        .sheet(isPresented: $showLyricsPickerSheet) {
            LyricsSearchPickerSheet(player: player)
        }
        .sheet(isPresented: $showLyricsEditorSheet) {
            NavigationStack {
                VStack(alignment: .leading, spacing: 8) {
                    Text("LRC形式 (`[00:12.34] 歌詞`) またはプレーンテキストを入力できます。")
                        .font(.caption)
                        .foregroundStyle(ReEXTheme.textSecondary)
                        .padding(.horizontal)
                        .padding(.top, 8)
                    TextEditor(text: $lyricsDraftText)
                        .font(.subheadline.monospaced())
                        .padding(.horizontal, 12)
                }
                .background(ReEXTheme.background)
                .navigationTitle("歌詞を編集")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("キャンセル") { showLyricsEditorSheet = false }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("保存") {
                            player.saveManualLyrics(lyricsDraftText)
                            showLyricsEditorSheet = false
                        }
                        .fontWeight(.bold)
                        .foregroundStyle(ReEXTheme.accent)
                    }
                }
            }
            .presentationDetents([.medium, .large])
        }
        .onChange(of: selectedPhotoItem) { _, newItem in
            guard let newItem, let track = player.currentTrack else { return }
            Task {
                if let data = try? await newItem.loadTransferable(type: Data.self) {
                    let fileName = "\(track.uid)_custom_\(Int(Date().timeIntervalSince1970)).jpg"
                    let url = StoragePaths.artworkDirectory.appendingPathComponent(fileName)
                    try? data.write(to: url)
                    track.artworkFileNames.append(fileName)
                    track.activeArtworkIndex = track.artworkFileNames.count - 1
                    try? modelContext.save()
                    player.refreshDynamicArtworkColor()
                }
            }
        }
    }

    // MARK: - Unified Top Bar (identical positions across Jacket, Lyrics, and Video modes)

    @ViewBuilder
    private var backgroundLayer: some View {
            // 1. Background Layer (Full-bleed Video Surface OR Dynamic Gradient)
            if isVideoMode {
                ZStack {
                    VLCVideoStageView(
                        aspectMode: aspectMode,
                        isScreenLocked: isScreenLocked,
                        isScrubbing: $isScrubbing,
                        scrubValue: $scrubValue,
                        onSingleTap: {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                showControls.toggle()
                            }
                            if showControls { scheduleAutoHideIfVideo() }
                        },
                        onHUDUpdate: { icon, title, subtitle, shouldAutoDismiss in
                            if let icon, let title {
                                hudHideTask?.cancel()
                                hudIcon = icon
                                hudTitle = title
                                hudSubtitle = subtitle
                            }
                            if shouldAutoDismiss {
                                scheduleHUDHide()
                            }
                        }
                    )
                    .environmentObject(player)

                    videoStreamLoadingOverlay
                }
            } else {
                LinearGradient(
                    colors: [player.dynamicAccentBackground, ReEXTheme.background, ReEXTheme.background],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .ignoresSafeArea()
            }
    }

    @ViewBuilder
    private var videoStreamLoadingOverlay: some View {
        if player.isStreamingOnline && (player.isLoadingStream || player.isUpgradingToVideoStream) {
            VStack(spacing: 10) {
                ProgressView()
                    .tint(ReEXTheme.accent)
                    .scaleEffect(1.15)
                Text(player.isUpgradingToVideoStream ? "動画ストリームへ切替中..." : "動画を読み込み中...")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
            .background(Color(hex: 0x0E141D).opacity(0.88))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(Color.white.opacity(0.12), lineWidth: 0.7)
            )
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private var gestureHUDOverlay: some View {
            // 2. Center Gesture HUD (Brightness / Volume / Seek / Skip / Aspect / Speed)
            if let icon = hudIcon, let title = hudTitle {
                VStack(spacing: 6) {
                    Image(systemName: icon)
                        .font(.system(size: 28, weight: .semibold))
                        .foregroundStyle(.white)
                    Text(title)
                        .font(.headline.monospacedDigit())
                        .foregroundStyle(.white)
                    if let sub = hudSubtitle {
                        Text(sub)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.white.opacity(0.8))
                    }
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 14)
                .background(Color(hex: 0x0E141D).opacity(0.88))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(Color.white.opacity(0.12), lineWidth: 0.7)
                )
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .transition(.opacity.combined(with: .scale(scale: 0.94)))
                .allowsHitTesting(false)
                .zIndex(5)
            }
    }

    @ViewBuilder
    private var activeControlsLayer: some View {
            // 3. Unified Controls Layout (ZERO button position shift across Jacket, Lyrics, and Video modes!)
            if player.hasActivePlayback {
                if isVideoMode && isScreenLocked {
                    if showControls {
                        lockedOverlay
                    }
                } else if !isVideoMode || showControls {
                    VStack(spacing: 16) {
                        topBar

                        // Center Stage: Jacket | Synced Lyrics | Transparent VLC touch area
                        switch stageMode {
                        case .video where player.isCurrentItemVideo:
                            Spacer(minLength: 80)
                                .allowsHitTesting(false)
                        case .lyrics where preferences.lyricsEnabled:
                            FullPlayerLyricsStage(
                                player: player,
                                progress: player.progress,
                                onEditLyrics: {
                                    lyricsDraftText = player.rawLyricsText
                                    showLyricsEditorSheet = true
                                },
                                onSearchLyrics: {
                                    showLyricsPickerSheet = true
                                }
                            )
                        default:
                            Spacer(minLength: 4)
                            jacketStage
                            Spacer(minLength: 4)
                        }

                        // Unified Lower Control Deck (identical geometry across all 3 modes)
                        VStack(spacing: 16) {
                            trackHeader
                            FullPlayerSeekSection(
                                progress: player.progress,
                                isScrubbing: $isScrubbing,
                                scrubValue: $scrubValue,
                                onBeginScrub: { hideControlsTask?.cancel() },
                                onCommitScrub: { val in
                                    player.seek(to: val)
                                    scheduleAutoHideIfVideo()
                                }
                            )
                            transportControls
                            bottomActionRow
                        }
                        .padding(.horizontal, 22)
                        .padding(.top, isVideoMode ? 18 : 0)
                        .padding(.bottom, 14)
                        .background(
                            Group {
                                if isVideoMode {
                                    LinearGradient(
                                        colors: [.clear, .black.opacity(0.78), .black.opacity(0.92)],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                                    .ignoresSafeArea(edges: .bottom)
                                }
                            }
                        )
                    }
                    .transition(.opacity)
                }
            } else {
                VStack(spacing: 12) {
                    Text("再生中のトラックがありません")
                        .foregroundStyle(ReEXTheme.textSecondary)
                    Button("閉じる") { dismiss() }
                        .foregroundStyle(ReEXTheme.accent)
                }
            }
    }

    private var topBar: some View {
        HStack {
            Button { dismiss() } label: {
                Image(systemName: "chevron.down")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
            }

            Spacer()

            if availableModes.count > 1 {
                HStack(spacing: 0) {
                    ForEach(availableModes, id: \.self) { mode in
                        Button {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                stageMode = mode
                            }
                        } label: {
                            Text(mode.rawValue)
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(stageMode == mode ? ReEXTheme.accent : .clear)
                                .foregroundStyle(stageMode == mode ? .black : .white)
                                .clipShape(Capsule())
                        }
                    }
                }
                .padding(3)
                .background(Color.white.opacity(0.14))
                .clipShape(Capsule())
            } else {
                Text("Re:EX PLAYER")
                    .font(.caption.weight(.bold))
                    .tracking(1.5)
                    .foregroundStyle(ReEXTheme.accent)
            }

            Spacer()

            Menu {
                if isVideoMode {
                    Button {
                        withAnimation { isScreenLocked = true }
                        scheduleAutoHideIfVideo()
                    } label: {
                        Label("画面タッチをロック", systemImage: "lock.fill")
                    }
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            aspectMode = aspectMode.next
                        }
                        flashHUD(icon: aspectMode.icon, title: aspectMode.label, subtitle: "画面サイズ")
                        scheduleAutoHideIfVideo()
                    } label: {
                        Label("画面サイズ切替 (現在: \(aspectMode.label))", systemImage: aspectMode.icon)
                    }
                }
                if player.isStreamingOnline {
                    Button {
                        player.reloadCurrentStream()
                        flashHUD(icon: "arrow.clockwise", title: "再読み込み", subtitle: "ストリーム")
                    } label: {
                        Label("ストリームを再読み込み", systemImage: "arrow.clockwise")
                    }
                }
                if preferences.lyricsEnabled {
                    Button {
                        lyricsDraftText = player.rawLyricsText
                        showLyricsEditorSheet = true
                    } label: {
                        Label("歌詞を編集 / ペースト", systemImage: "text.quote")
                    }
                }
                if let track = player.currentTrack {
                    Button {
                        showTrackInfoSheet = true
                    } label: {
                        Label("UID / メタデータ詳細", systemImage: "info.circle")
                    }
                    if track.artworkFileNames.count > 1 {
                        Button {
                            player.cycleCurrentTrackArtwork()
                        } label: {
                            Label("次のジャケットに切替 (\(track.activeArtworkIndex + 1)/\(track.artworkFileNames.count))", systemImage: "photo.on.rectangle.angled")
                        }
                    }
                    ShareLink(item: track.localFileURL) {
                        Label("ファイルを共有 / 保存", systemImage: "square.and.arrow.up")
                    }
                } else if let online = player.activeOnlineItem {
                    Button {
                        downloadManager.enqueueOnlineItem(online, mode: .audio)
                        enqueuedStreamID = online.id
                        flashHUD(icon: "arrow.down.circle.fill", title: "音声DL開始", subtitle: preferences.defaultAudioFormat.rawValue)
                    } label: {
                        Label("音声で保存 (\(preferences.defaultAudioFormat.rawValue))", systemImage: "music.note")
                    }
                    Button {
                        downloadManager.enqueueOnlineItem(online, mode: .video)
                        enqueuedStreamID = online.id
                        flashHUD(icon: "film.fill", title: "動画DL開始", subtitle: preferences.defaultVideoQuality.rawValue)
                    } label: {
                        Label("動画で保存 (\(preferences.defaultVideoQuality.rawValue))", systemImage: "film")
                    }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.title3)
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
            }
        }
        .padding(.horizontal, 22)
        .padding(.top, 12)
        .padding(.bottom, isVideoMode ? 14 : 0)
        .background(
            Group {
                if isVideoMode {
                    LinearGradient(colors: [.black.opacity(0.75), .clear], startPoint: .top, endPoint: .bottom)
                        .ignoresSafeArea(edges: .top)
                }
            }
        )
    }

    // MARK: - Strict 1:1 Center-Cropped Jacket Stage
    private var jacketStage: some View {
        ZStack(alignment: .bottomTrailing) {
            ArtworkThumbnailView(
                url: player.displayArtworkURL,
                cornerRadius: 18,
                fallbackIcon: player.isCurrentItemVideo ? "play.rectangle.fill" : "music.note",
                maxPixelSize: 900
            )
            .frame(width: 310, height: 310)
            .shadow(color: .black.opacity(0.55), radius: 22, y: 12)
            .onTapGesture {
                if let track = player.currentTrack, track.artworkFileNames.count > 1 {
                    withAnimation { player.cycleCurrentTrackArtwork() }
                }
            }

            if player.isLoadingStream {
                ZStack {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(Color.black.opacity(0.55))
                    VStack(spacing: 10) {
                        ProgressView()
                            .tint(ReEXTheme.accent)
                            .scaleEffect(1.2)
                        Text("ストリーム読込中...")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                    }
                }
                .frame(width: 310, height: 310)
            } else if let err = player.streamingError {
                ZStack {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(Color.black.opacity(0.74))
                    VStack(spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.title2)
                            .foregroundStyle(ReEXTheme.warning)
                        Text(err)
                            .font(.caption)
                            .foregroundStyle(.white)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 18)
                        if player.isStreamingOnline {
                            Button {
                                player.reloadCurrentStream()
                            } label: {
                                Label("再読み込み", systemImage: "arrow.clockwise")
                                    .font(.caption.weight(.bold))
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 7)
                                    .background(ReEXTheme.accent)
                                    .foregroundStyle(.black)
                                    .clipShape(Capsule())
                            }
                            .padding(.top, 2)
                        }
                    }
                }
                .frame(width: 310, height: 310)
            }

            if let track = player.currentTrack {
                HStack(spacing: 8) {
                    if track.artworkFileNames.count > 1 {
                        Button {
                            withAnimation { player.cycleCurrentTrackArtwork() }
                        } label: {
                            Label("\(track.activeArtworkIndex + 1)/\(track.artworkFileNames.count)", systemImage: "arrow.triangle.2.circlepath")
                                .font(.caption2.weight(.bold))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 6)
                                .background(Color.black.opacity(0.68))
                                .clipShape(Capsule())
                        }
                    }
                    PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                        Image(systemName: "photo.badge.plus")
                            .font(.caption.weight(.bold))
                            .padding(8)
                            .background(Color.black.opacity(0.68))
                            .clipShape(Circle())
                    }
                }
                .padding(10)
            }
        }
        .frame(width: 310, height: 310)
    }

    // MARK: - Synced Lyrics Stage (same center area as Jacket)
    private var lyricsStage: some View {
        let activeIdx = player.activeLyricLineIndex()
        return VStack(spacing: 8) {
            if player.isLoadingLyrics {
                Spacer()
                ProgressView("歌詞を検索中...")
                    .tint(ReEXTheme.accent)
                    .foregroundStyle(ReEXTheme.textSecondary)
                Spacer()
            } else if player.lyricLines.isEmpty {
                Spacer()
                VStack(spacing: 12) {
                    Image(systemName: "text.quote")
                        .font(.system(size: 36))
                        .foregroundStyle(ReEXTheme.textSecondary.opacity(0.6))
                    Text("同期歌詞が見つかりませんでした")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                    Text("手動で歌詞やLRCを貼り付けるとオフラインでも表示できます")
                        .font(.caption)
                        .foregroundStyle(ReEXTheme.textSecondary)
                        .multilineTextAlignment(.center)
                    Button {
                        lyricsDraftText = player.rawLyricsText
                        showLyricsEditorSheet = true
                    } label: {
                        Label("歌詞を追加 / 編集", systemImage: "pencil")
                            .font(.caption.weight(.bold))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(ReEXTheme.accent)
                            .foregroundStyle(.black)
                            .clipShape(Capsule())
                    }
                }
                .padding(.horizontal, 28)
                Spacer()
            } else {
                ScrollViewReader { proxy in
                    ScrollView(showsIndicators: false) {
                        LazyVStack(alignment: .leading, spacing: 14) {
                            ForEach(Array(player.lyricLines.enumerated()), id: \.element.id) { idx, line in
                                let isActive = (activeIdx == idx)
                                Text(line.text)
                                    .font(isActive ? .title3.weight(.bold) : .body.weight(.medium))
                                    .foregroundStyle(isActive ? .white : .white.opacity(0.45))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                                    .onTapGesture {
                                        if let t = line.time {
                                            player.seek(to: t)
                                        }
                                    }
                                    .id(idx)
                            }
                        }
                        .padding(.horizontal, 26)
                        .padding(.vertical, 20)
                    }
                    .onChange(of: activeIdx) { _, newIdx in
                        if let newIdx {
                            withAnimation(.easeInOut(duration: 0.35)) {
                                proxy.scrollTo(newIdx, anchor: .center)
                            }
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Unified Track Header
    private var trackHeader: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 4) {
                Text(player.displayTitle)
                    .font(.title3.weight(.bold))
                    .foregroundStyle(.white)
                    .lineLimit(isVideoMode ? 1 : 2)

                HStack(spacing: 8) {
                    Text(player.displayArtist)
                        .font(.subheadline)
                        .foregroundStyle(ReEXTheme.textSecondary)
                        .lineLimit(1)

                    Text(player.displayFormatLabel)
                        .font(.caption2.weight(.bold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(ReEXTheme.accent.opacity(0.22))
                        .foregroundStyle(ReEXTheme.accent)
                        .clipShape(Capsule())
                }
            }
            Spacer()

            if let track = player.currentTrack {
                Button {
                    track.isFavorite.toggle()
                    try? modelContext.save()
                    scheduleAutoHideIfVideo()
                } label: {
                    Image(systemName: track.isFavorite ? "heart.fill" : "heart")
                        .font(.title2)
                        .foregroundStyle(track.isFavorite ? ReEXTheme.accent : .white.opacity(0.75))
                }
            } else if let online = player.activeOnlineItem {
                Button {
                    downloadManager.enqueueOnlineItem(online, mode: .audio)
                    enqueuedStreamID = online.id
                    flashHUD(icon: "arrow.down.circle.fill", title: "音声DL開始", subtitle: preferences.defaultAudioFormat.rawValue)
                } label: {
                    Image(systemName: enqueuedStreamID == online.id ? "checkmark.circle.fill" : "arrow.down.circle.fill")
                        .font(.title2)
                        .foregroundStyle(enqueuedStreamID == online.id ? ReEXTheme.success : ReEXTheme.accent)
                }
                .contextMenu {
                    Button {
                        downloadManager.enqueueOnlineItem(online, mode: .audio)
                        enqueuedStreamID = online.id
                    } label: {
                        Label("音声で保存 (\(preferences.defaultAudioFormat.rawValue))", systemImage: "music.note")
                    }
                    Button {
                        downloadManager.enqueueOnlineItem(online, mode: .video)
                        enqueuedStreamID = online.id
                    } label: {
                        Label("動画で保存 (\(preferences.defaultVideoQuality.rawValue))", systemImage: "film")
                    }
                }
            }
        }
    }

    // MARK: - Unified Seek Bar
    private var seekSection: some View {
        VStack(spacing: 4) {
            Slider(
                value: Binding(
                    get: { isScrubbing ? scrubValue : player.currentTime },
                    set: { scrubValue = $0 }
                ),
                in: 0...max(player.duration, 1),
                onEditingChanged: { editing in
                    isScrubbing = editing
                    if editing {
                        hideControlsTask?.cancel()
                    } else {
                        player.seek(to: scrubValue)
                        scheduleAutoHideIfVideo()
                    }
                }
            )
            .tint(ReEXTheme.accent)

            HStack {
                Text(TimeFormatterUtil.mmss(isScrubbing ? scrubValue : player.currentTime))
                Spacer()
                Text("-\(TimeFormatterUtil.mmss(max(0, player.duration - (isScrubbing ? scrubValue : player.currentTime))))")
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(ReEXTheme.textSecondary)
        }
    }

    // MARK: - Unified Transport Controls (Exact same order & position in ALL modes!)
    private var transportControls: some View {
        HStack(spacing: 0) {
            Button {
                player.toggleShuffle()
                scheduleAutoHideIfVideo()
            } label: {
                Image(systemName: "shuffle")
                    .font(.title3)
                    .foregroundStyle(player.isShuffleEnabled ? ReEXTheme.accent : .white.opacity(0.75))
                    .frame(width: 40, height: 40)
            }
            Spacer()
            Button {
                player.previousTrack()
                scheduleAutoHideIfVideo()
            } label: {
                Image(systemName: "backward.end.fill")
                    .font(.title)
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
            }
            Spacer()
            Button {
                player.togglePlayPause()
                scheduleAutoHideIfVideo()
            } label: {
                ZStack {
                    Circle()
                        .fill(ReEXTheme.accentGradient)
                        .frame(width: 68, height: 68)
                    if player.isLoadingStream {
                        ProgressView()
                            .tint(.black)
                    } else {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.title.weight(.bold))
                            .foregroundStyle(.black)
                    }
                }
            }
            Spacer()
            Button {
                player.nextTrack()
                scheduleAutoHideIfVideo()
            } label: {
                Image(systemName: "forward.end.fill")
                    .font(.title)
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
            }
            Spacer()
            Button {
                player.cycleRepeatMode()
                scheduleAutoHideIfVideo()
            } label: {
                Image(systemName: player.repeatMode.systemImage)
                    .font(.title3)
                    .foregroundStyle(player.repeatMode != .off ? ReEXTheme.accent : .white.opacity(0.75))
                    .frame(width: 40, height: 40)
            }
        }
    }

    // MARK: - Unified Bottom Action Row (Fixed slots across Jacket, Lyrics, and Video modes)
    private var bottomActionRow: some View {
        HStack {
            // Slot 1: Speed
            Menu {
                ForEach(playbackRates, id: \.self) { rate in
                    Button {
                        player.setPlaybackRate(rate)
                        flashHUD(icon: "gauge.with.dots.needle.67percent", title: String(format: "%.2gx", rate), subtitle: "再生速度")
                        scheduleAutoHideIfVideo()
                    } label: {
                        HStack {
                            Text(String(format: "%.2gx", rate))
                            if abs(player.playbackRate - rate) < 0.01 {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                Text(String(format: "%.2gx", player.playbackRate))
                    .font(.caption.monospacedDigit().weight(.bold))
                    .foregroundStyle(abs(player.playbackRate - 1.0) > 0.01 ? ReEXTheme.accent : ReEXTheme.textSecondary)
            }

            Spacer()

            // Slot 2: Equalizer
            Button {
                showEqualizerSheet = true
            } label: {
                Label("EQ", systemImage: "slider.vertical.3")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(EqualizerSettings.shared.isEnabled ? ReEXTheme.accent : ReEXTheme.textSecondary)
            }

            Spacer()

            // Slot 2.5: Spatial Audio 5.1ch (Tap = Sheet, Long-Press = Instant ON/OFF)
            HStack(spacing: 4) {
                Image(systemName: spatial.isEnabled ? "hifispeaker.2.fill" : "hifispeaker.2")
                Text(spatial.activeShortBadge)
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(spatial.isEnabled ? ReEXTheme.accent : ReEXTheme.textSecondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(spatial.isEnabled ? ReEXTheme.accent.opacity(0.16) : Color.clear)
            .clipShape(Capsule())
            .contentShape(Rectangle())
            .onTapGesture {
                showSpatialSheet = true
            }
            .onLongPressGesture(minimumDuration: 0.35) {
                let impact = UIImpactFeedbackGenerator(style: .medium)
                impact.impactOccurred()
                spatial.toggleQuick()
                flashHUD(
                    icon: spatial.isEnabled ? spatial.preset.systemImage : "speaker.slash.fill",
                    title: spatial.isEnabled ? spatial.preset.rawValue : "立体音響 OFF",
                    subtitle: spatial.isEnabled ? "5.1ch 仮想サラウンド" : "標準ステレオ"
                )
                scheduleAutoHideIfVideo()
            }

            Spacer()

            // Slot 3: Sleep Timer
            Button {
                showSleepTimerSheet = true
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "moon.zzz.fill")
                    if let rem = player.sleepRemainingSeconds {
                        Text(TimeFormatterUtil.mmss(Double(rem))).monospacedDigit()
                    } else if player.sleepTimerOption == .endOfTrack {
                        Text("曲終了")
                    } else {
                        Text("タイマー")
                    }
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(player.sleepTimerOption != .off ? ReEXTheme.accent : ReEXTheme.textSecondary)
            }

            Spacer()

            // Slot 3: PiP (if video-capable)
            if player.isCurrentItemVideo {
                Button {
                    if stageMode != .video {
                        stageMode = .video
                    }
                    player.togglePiP()
                } label: {
                    Label("PiP", systemImage: player.isPiPActive ? "pip.exit" : "pip.enter")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(player.isPiPActive ? ReEXTheme.accent : ReEXTheme.textSecondary)
                }
                Spacer()
            }

            // Slot 4: Queue
            Button {
                showQueueSheet = true
            } label: {
                Label("キュー (\(player.queue.count))", systemImage: "list.bullet")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(ReEXTheme.textSecondary)
            }
        }
        .padding(.top, 2)
    }

    private var lockedOverlay: some View {
        VStack {
            HStack {
                Button {
                    withAnimation { isScreenLocked = false }
                    scheduleAutoHideIfVideo()
                } label: {
                    Label("ロック解除", systemImage: "lock.fill")
                        .font(.caption.weight(.bold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(ReEXTheme.accent)
                        .foregroundStyle(.black)
                        .clipShape(Capsule())
                }
                Spacer()
            }
            .padding(20)
            Spacer()
        }
        .transition(.opacity)
    }

    // MARK: - Auto-hide & HUD helpers
    private func scheduleAutoHideIfVideo() {
        hideControlsTask?.cancel()
        guard isVideoMode && player.isPlaying else { return }
        hideControlsTask = Task {
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                if isVideoMode && player.isPlaying && !isScrubbing {
                    withAnimation(.easeOut(duration: 0.25)) {
                        showControls = false
                    }
                }
            }
        }
    }

    private func flashHUD(icon: String, title: String, subtitle: String?) {
        hudHideTask?.cancel()
        hudIcon = icon
        hudTitle = title
        hudSubtitle = subtitle
        scheduleHUDHide()
    }

    private func scheduleHUDHide() {
        hudHideTask?.cancel()
        hudHideTask = Task {
            try? await Task.sleep(nanoseconds: 900_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                withAnimation(.easeOut(duration: 0.2)) {
                    hudIcon = nil
                    hudTitle = nil
                    hudSubtitle = nil
                }
            }
        }
    }
}

struct QueueSheetView: View {
    @EnvironmentObject private var player: PlayerManager
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(Array(player.queue.enumerated()), id: \.element.uid) { idx, item in
                    HStack(spacing: 12) {
                        ArtworkThumbnailView(url: item.activeArtworkURL, cornerRadius: 6)
                            .frame(width: 42, height: 42)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title)
                                .font(.subheadline.weight(idx == player.currentIndex ? .bold : .regular))
                                .foregroundStyle(idx == player.currentIndex ? ReEXTheme.accent : .white)
                                .lineLimit(1)
                            Text(item.artist)
                                .font(.caption)
                                .foregroundStyle(ReEXTheme.textSecondary)
                                .lineLimit(1)
                        }
                        Spacer()
                        if idx == player.currentIndex {
                            Image(systemName: "waveform")
                                .foregroundStyle(ReEXTheme.accent)
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        player.play(track: item, in: player.queue)
                    }
                }
                .onMove { player.moveQueueItem(from: $0, to: $1) }
                .onDelete { player.removeQueueItem(at: $0) }
            }
            .navigationTitle("再生キュー")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { EditButton() }
                ToolbarItem(placement: .topBarTrailing) { Button("閉じる") { dismiss() } }
            }
        }
    }
}

struct SleepTimerSheetView: View {
    @EnvironmentObject private var player: PlayerManager
    @Environment(\.dismiss) private var dismiss

    let options: [SleepTimerOption] = [
        .off, .minutes(10), .minutes(15), .minutes(30), .minutes(45), .minutes(60), .endOfTrack
    ]

    var body: some View {
        NavigationStack {
            List(options) { option in
                Button {
                    player.setSleepTimer(option)
                    dismiss()
                } label: {
                    HStack {
                        Text(option.label)
                            .foregroundStyle(.white)
                        Spacer()
                        if player.sleepTimerOption == option {
                            Image(systemName: "checkmark")
                                .foregroundStyle(ReEXTheme.accent)
                        }
                    }
                }
            }
            .navigationTitle("スリープタイマー")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("閉じる") { dismiss() } }
            }
        }
    }
}

struct TrackUIDInfoSheet: View {
    let track: MediaItem
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                LabeledContent("Track UID", value: track.uid)
                LabeledContent("Creator UID", value: track.creatorUID ?? "未設定")
                LabeledContent("形式", value: track.formatLabel)
                LabeledContent("再生回数", value: "\(track.playCount)回")
                LabeledContent("累計再生時間", value: TimeFormatterUtil.humanDuration(track.totalListenedSeconds))
                LabeledContent("ジャケット数", value: "\(track.artworkFileNames.count)枚")
                if !track.sourceURL.isEmpty {
                    LabeledContent("ソースURL", value: track.sourceURL)
                }
            }
            .navigationTitle("メタデータ & UID")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("閉じる") { dismiss() } }
            }
        }
    }
}


private struct FullPlayerSeekSection: View {
    @ObservedObject var progress: PlaybackProgressStore
    @Binding var isScrubbing: Bool
    @Binding var scrubValue: Double
    let onBeginScrub: () -> Void
    let onCommitScrub: (Double) -> Void

    var body: some View {
        let safeDuration = max(progress.duration, 1)
        let displayedTime = min(max(0, isScrubbing ? scrubValue : progress.currentTime), safeDuration)
        VStack(spacing: 4) {
            Slider(
                value: Binding(
                    get: { displayedTime },
                    set: { scrubValue = $0 }
                ),
                in: 0...safeDuration,
                onEditingChanged: { editing in
                    isScrubbing = editing
                    if editing {
                        scrubValue = progress.currentTime
                        onBeginScrub()
                    } else {
                        onCommitScrub(scrubValue)
                    }
                }
            )
            .tint(ReEXTheme.accent)

            HStack {
                Text(TimeFormatterUtil.mmss(displayedTime))
                Spacer()
                Text("-\(TimeFormatterUtil.mmss(max(0, progress.duration - displayedTime)))")
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(ReEXTheme.textSecondary)
        }
    }
}

private struct FullPlayerLyricsStage: View {
    @ObservedObject var player: PlayerManager
    @ObservedObject var progress: PlaybackProgressStore
    let onEditLyrics: () -> Void
    let onSearchLyrics: () -> Void

    private var activeIdx: Int? {
        guard !player.lyricLines.isEmpty else { return nil }
        var found: Int? = nil
        for (idx, line) in player.lyricLines.enumerated() {
            guard let t = line.time else { continue }
            if t <= progress.currentTime + 0.3 {
                found = idx
            } else {
                break
            }
        }
        return found
    }

    var body: some View {
        let currentActive = activeIdx
        VStack(spacing: 8) {
            if player.isLoadingLyrics {
                Spacer()
                ProgressView("歌詞を検索中...")
                    .tint(ReEXTheme.accent)
                    .foregroundStyle(ReEXTheme.textSecondary)
                Spacer()
            } else if player.lyricLines.isEmpty {
                Spacer()
                VStack(spacing: 12) {
                    Image(systemName: "text.quote")
                        .font(.system(size: 36))
                        .foregroundStyle(ReEXTheme.textSecondary.opacity(0.6))
                    Text("同期歌詞が見つかりませんでした")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                    Text("手動で歌詞やLRCを貼り付けるとオフラインでも表示できます")
                        .font(.caption)
                        .foregroundStyle(ReEXTheme.textSecondary)
                        .multilineTextAlignment(.center)
                    HStack(spacing: 10) {
                        Button {
                            onSearchLyrics()
                        } label: {
                            Label("LRCLIBで検索・選択", systemImage: "magnifyingglass")
                                .font(.caption.weight(.bold))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 9)
                                .background(ReEXTheme.accent)
                                .foregroundStyle(.black)
                                .clipShape(Capsule())
                        }
                        Button {
                            onEditLyrics()
                        } label: {
                            Label("手動入力", systemImage: "pencil")
                                .font(.caption.weight(.bold))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 9)
                                .background(ReEXTheme.surfaceElevated)
                                .foregroundStyle(.white)
                                .clipShape(Capsule())
                        }
                    }
                }
                .padding(.horizontal, 28)
                Spacer()
            } else {
                ScrollViewReader { proxy in
                    ScrollView(showsIndicators: false) {
                        LazyVStack(alignment: .leading, spacing: 14) {
                            ForEach(Array(player.lyricLines.enumerated()), id: \.element.id) { idx, line in
                                let isActive = (currentActive == idx)
                                Text(line.text)
                                    .font(isActive ? .title3.weight(.bold) : .body.weight(.medium))
                                    .foregroundStyle(isActive ? .white : .white.opacity(0.45))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                                    .onTapGesture {
                                        if let t = line.time {
                                            player.seek(to: t)
                                        }
                                    }
                                    .id(idx)
                            }
                        }
                        .padding(.horizontal, 24)
                        .padding(.vertical, 20)
                    }
                    .onChange(of: currentActive) { _, newIdx in
                        if let newIdx {
                            withAnimation(.easeInOut(duration: 0.35)) {
                                proxy.scrollTo(newIdx, anchor: .center)
                            }
                        }
                    }
                }
                HStack(spacing: 10) {
                    Button {
                        onSearchLyrics()
                    } label: {
                        Label("別の歌詞候補を選ぶ", systemImage: "magnifyingglass")
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Color.white.opacity(0.12))
                            .foregroundStyle(.white)
                            .clipShape(Capsule())
                    }
                    Button {
                        onEditLyrics()
                    } label: {
                        Label("手動編集", systemImage: "pencil")
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Color.white.opacity(0.12))
                            .foregroundStyle(.white)
                            .clipShape(Capsule())
                    }
                }
                .padding(.bottom, 4)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}


// MARK: - Interactive LRCLIB Lyrics Search & Candidate Picker

private struct LyricsSearchPickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var player: PlayerManager

    @State private var titleQuery: String = ""
    @State private var artistQuery: String = ""
    @State private var candidates: [LRCLIBCandidate] = []
    @State private var isSearching = false
    @State private var hasSearched = false

    private var trackDuration: Double {
        player.duration > 0 ? player.duration : (player.currentTrack?.durationSeconds ?? player.activeOnlineItem?.duration ?? 0)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                VStack(spacing: 8) {
                    TextField("曲名（自動で作者・タグ除去済み）", text: $titleQuery)
                        .padding(10)
                        .background(ReEXTheme.surface)
                        .foregroundStyle(.white)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                    HStack(spacing: 8) {
                        TextField("アーティスト名（任意・空欄可）", text: $artistQuery)
                            .padding(10)
                            .background(ReEXTheme.surface)
                            .foregroundStyle(.white)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                        Button {
                            Task { await runSearch() }
                        } label: {
                            HStack(spacing: 4) {
                                if isSearching {
                                    ProgressView().tint(.black)
                                } else {
                                    Image(systemName: "magnifyingglass")
                                }
                                Text("検索")
                                    .font(.subheadline.weight(.bold))
                            }
                            .padding(.horizontal, 16)
                            .frame(height: 42)
                            .background(ReEXTheme.accent)
                            .foregroundStyle(.black)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                        .disabled(titleQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isSearching)
                    }

                    if trackDuration > 0 {
                        HStack {
                            Image(systemName: "clock")
                                .font(.caption2)
                            Text("この曲の長さ: \(TimeFormatterUtil.mmss(trackDuration))（長さが近い候補を優先表示）")
                                .font(.caption2)
                            Spacer()
                        }
                        .foregroundStyle(ReEXTheme.textSecondary)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.top, 8)

                ScrollView {
                    LazyVStack(spacing: 8) {
                        if isSearching {
                            ProgressView("LRCLIBを検索中...")
                                .tint(ReEXTheme.accent)
                                .foregroundStyle(ReEXTheme.textSecondary)
                                .padding(.top, 40)
                        } else if candidates.isEmpty && hasSearched {
                            VStack(spacing: 8) {
                                Text("一致する歌詞候補が見つかりませんでした")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.white)
                                Text("曲名を少し短くしたり、アーティスト名を空欄にして再検索してみてください")
                                    .font(.caption)
                                    .foregroundStyle(ReEXTheme.textSecondary)
                                    .multilineTextAlignment(.center)
                            }
                            .padding(.top, 40)
                            .padding(.horizontal, 20)
                        } else {
                            ForEach(candidates) { cand in
                                Button {
                                    player.saveManualLyrics(cand.bestLyricsText)
                                    ReEXToastManager.shared.show("「\(cand.trackName)」の歌詞を適用しました")
                                    dismiss()
                                } label: {
                                    VStack(alignment: .leading, spacing: 6) {
                                        HStack(alignment: .top) {
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(cand.trackName)
                                                    .font(.subheadline.weight(.bold))
                                                    .foregroundStyle(.white)
                                                    .lineLimit(1)
                                                Text(cand.artistName.isEmpty ? "不明なアーティスト" : cand.artistName)
                                                    .font(.caption)
                                                    .foregroundStyle(ReEXTheme.textSecondary)
                                                    .lineLimit(1)
                                            }
                                            Spacer()
                                            VStack(alignment: .trailing, spacing: 4) {
                                                if cand.hasSynced {
                                                    Text("同期LRC")
                                                        .font(.caption2.weight(.bold))
                                                        .padding(.horizontal, 6)
                                                        .padding(.vertical, 2)
                                                        .background(ReEXTheme.accent.opacity(0.22))
                                                        .foregroundStyle(ReEXTheme.accent)
                                                        .clipShape(Capsule())
                                                } else {
                                                    Text("通常歌詞")
                                                        .font(.caption2.weight(.semibold))
                                                        .padding(.horizontal, 6)
                                                        .padding(.vertical, 2)
                                                        .background(Color.white.opacity(0.1))
                                                        .foregroundStyle(ReEXTheme.textSecondary)
                                                        .clipShape(Capsule())
                                                }

                                                if cand.duration > 0 {
                                                    let diff = cand.durationDiff(from: trackDuration)
                                                    let isClose = (diff ?? 99) <= 3.0
                                                    Text(diff != nil
                                                         ? "\(TimeFormatterUtil.mmss(cand.duration)) (\(isClose ? "長さ一致" : String(format: "差 %.0f秒", diff!)))"
                                                         : TimeFormatterUtil.mmss(cand.duration))
                                                        .font(.caption2.monospacedDigit().weight(.semibold))
                                                        .foregroundStyle(isClose ? ReEXTheme.success : ReEXTheme.textSecondary)
                                                }
                                            }
                                        }

                                        let preview = cand.bestLyricsText
                                            .components(separatedBy: .newlines)
                                            .prefix(2)
                                            .joined(separator: " / ")
                                        if !preview.isEmpty {
                                            Text(preview)
                                                .font(.caption2)
                                                .foregroundStyle(.white.opacity(0.6))
                                                .lineLimit(2)
                                        }
                                    }
                                    .padding(12)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(ReEXTheme.surface)
                                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 20)
                }
            }
            .background(ReEXTheme.background.ignoresSafeArea())
            .navigationTitle("LRCLIB 歌詞検索・選択")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("閉じる") { dismiss() }
                        .foregroundStyle(ReEXTheme.accent)
                }
            }
            .onAppear {
                if titleQuery.isEmpty {
                    let hint = player.currentTrack?.searchQueryHint ?? ""
                    titleQuery = LyricsService.shared.cleanTrackTitle(
                        rawTitle: player.displayTitle,
                        artist: player.displayArtist,
                        searchHint: hint
                    )
                    artistQuery = LyricsService.shared.cleanArtistName(player.displayArtist)
                    Task { await runSearch() }
                }
            }
        }
    }

    private func runSearch() async {
        isSearching = true
        hasSearched = true
        let found = await LyricsService.shared.searchCandidates(
            query: titleQuery,
            artist: artistQuery,
            duration: trackDuration
        )
        candidates = found
        isSearching = false
    }
}
