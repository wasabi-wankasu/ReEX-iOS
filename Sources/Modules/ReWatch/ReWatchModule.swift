// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import SwiftUI
import SwiftData
import AVKit
import AVFoundation
import MediaPlayer
import UIKit
import UniformTypeIdentifiers

// MARK: - Re:watch Document Picker (Allows MKV, M3U8, MP4, MOV, WebM, TS directly without full copy)

private struct ReWatchMediaFilePicker: UIViewControllerRepresentable {
    let onPick: ([URL]) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick)
    }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        var types: [UTType] = [.movie, .video, .mpeg4Movie, .quickTimeMovie, .data, .item]
        for ext in ["mkv", "m3u8", "webm", "avi", "ts"] {
            if let t = UTType(filenameExtension: ext) {
                types.append(t)
            }
        }
        let picker = UIDocumentPickerViewController(
            forOpeningContentTypes: types,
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

// MARK: - Re:watch Root View (Theater Library + Watchlist)

struct ReWatchRootView: View {
    enum FilterTab: String, CaseIterable {
        case all = "すべて"
        case watching = "視聴中"
        case files = "ファイル"
        case watchlist = "URL / 配信"
    }

    @ObservedObject private var store = ReWatchStore.shared
    @ObservedObject private var downloader = ReWatchDownloadManager.shared
    @ObservedObject private var extensionRegistry = ReEXExtensionRegistry.shared
    @EnvironmentObject private var player: PlayerManager
    @Query(sort: \MediaItem.addedAt, order: .reverse) private var allReEXMedia: [MediaItem]

    @State private var selectedTab: FilterTab = .all
    @State private var searchText = ""
    @State private var showFilePicker = false
    @State private var showAddURLSheet = false
    @State private var showDownloadSheet = false
    @State private var activeCatalogProviderID: String? = nil
    @State private var showReEXVideoPicker = false
    @State private var showClearAllConfirm = false

    private static let accent = Color(hex: 0xF59E0B)

    private var filteredItems: [ReWatchItem] {
        var list = store.items
        switch selectedTab {
        case .all: break
        case .watching: list = list.filter { $0.status == .watching }
        case .files: list = list.filter { $0.sourceKind == .localFile || $0.sourceKind == .reexMedia }
        case .watchlist: list = list.filter { $0.sourceKind == .remoteURL || $0.sourceKind == .remoteStream }
        }
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !q.isEmpty {
            list = list.filter {
                $0.title.localizedCaseInsensitiveContains(q) ||
                $0.seriesName.localizedCaseInsensitiveContains(q) ||
                $0.urlString.localizedCaseInsensitiveContains(q)
            }
        }
        return list
    }

    private var reexVideos: [MediaItem] {
        allReEXMedia.filter { !$0.isInTrash && $0.isVideo && !$0.localFileName.isEmpty }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                quickActionBar
                filterSegmentBar

                ScrollView {
                    LazyVStack(spacing: 10) {
                        if !downloader.jobs.isEmpty {
                            downloadQueueSection
                        }

                        if filteredItems.isEmpty {
                            emptyStateCard
                        } else {
                            ForEach(filteredItems) { item in
                                watchItemCard(item)
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.top, 8)
                    .padding(.bottom, 100)
                }
            }
            .background(ReEXTheme.background.ignoresSafeArea())
            .navigationTitle("Re:watch")
            .searchable(text: $searchText, prompt: "動画・シリーズ・URLを検索")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        ForEach(extensionRegistry.catalogProviders(for: .rewatch), id: \.id) { provider in
                            Button {
                                activeCatalogProviderID = provider.id
                            } label: {
                                Label(provider.title, systemImage: provider.iconName)
                            }
                        }
                        Button {
                            showDownloadSheet = true
                        } label: {
                            Label("リンクから動画保存 (本体/SD)", systemImage: "arrow.down.circle")
                        }
                        Divider()
                        Button {
                            store.removeCompletedItems()
                        } label: {
                            Label("視聴済みを履歴から削除", systemImage: "checkmark.circle.badge.xmark")
                        }
                        Button {
                            store.resetAllWatchHistory()
                        } label: {
                            Label("再生位置・視聴履歴をリセット", systemImage: "arrow.counterclockwise")
                        }
                        Button(role: .destructive) {
                            showClearAllConfirm = true
                        } label: {
                            Label("履歴・一覧をすべて削除", systemImage: "trash")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .font(.title3)
                            .foregroundStyle(Self.accent)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                }
            }
            .confirmationDialog("Re:watch の履歴をすべて削除しますか？", isPresented: $showClearAllConfirm, titleVisibility: .visible) {
                Button("すべて削除（元ファイルは消えません）", role: .destructive) {
                    store.clearAllItems()
                }
                Button("キャンセル", role: .cancel) {}
            }
            .sheet(isPresented: $showFilePicker) {
                ReWatchMediaFilePicker { urls in
                    guard !urls.isEmpty else { return }
                    if player.isPlaying { player.pause() }
                    store.addLocalFiles(urls, autoPlayFirst: true)
                }
            }
            .sheet(isPresented: $showAddURLSheet) {
                ReWatchAddURLSheet { url, title, series, playNow in
                    if playNow && player.isPlaying { player.pause() }
                    store.addRemoteURL(urlString: url, title: title, seriesName: series, autoPlay: playNow)
                }
                .presentationDetents([.medium])
            }
            .sheet(isPresented: $showDownloadSheet) {
                ReWatchDownloadSheet(downloader: downloader)
                    .presentationDetents([.medium, .large])
            }
            .sheet(isPresented: Binding(
                get: { activeCatalogProviderID != nil },
                set: { if !$0 { activeCatalogProviderID = nil } }
            )) {
                if let pid = activeCatalogProviderID,
                   let provider = extensionRegistry.catalogProviders(for: .rewatch).first(where: { $0.id == pid }) {
                    provider.makeView(onWillStartPlayback: {
                        if player.isPlaying { player.pause() }
                    })
                }
            }
            .sheet(isPresented: $showReEXVideoPicker) {
                ReWatchReEXVideoPickerSheet(videos: reexVideos) { media in
                    if player.isPlaying { player.pause() }
                    store.addFromReEXMedia(
                        title: media.title,
                        fileURL: media.localFileURL,
                        duration: media.durationSeconds
                    )
                }
                .presentationDetents([.medium, .large])
            }
            .fullScreenCover(isPresented: $store.isTheaterPresented) {
                ReWatchTheaterView(store: store)
            }
        }
    }

    private var quickActionBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(extensionRegistry.catalogProviders(for: .rewatch), id: \.id) { provider in
                    Button {
                        activeCatalogProviderID = provider.id
                    } label: {
                        Label(provider.title, systemImage: provider.iconName)
                            .font(.caption.weight(.bold))
                            .padding(.horizontal, 12)
                            .frame(height: 38)
                            .background(Color(hex: provider.accentHex))
                            .foregroundStyle(.white)
                            .clipShape(Capsule())
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    showFilePicker = true
                } label: {
                    Label("ファイル再生 (MKV/m3u8/MP4)", systemImage: "folder.badge.plus")
                        .font(.caption.weight(.bold))
                        .padding(.horizontal, 12)
                        .frame(height: 38)
                        .background(Self.accent)
                        .foregroundStyle(.black)
                        .clipShape(Capsule())
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Button {
                    showDownloadSheet = true
                } label: {
                    Label("リンクから保存", systemImage: "arrow.down.circle.fill")
                        .font(.caption.weight(.bold))
                        .padding(.horizontal, 12)
                        .frame(height: 38)
                        .background(Color(hex: 0x10B981))
                        .foregroundStyle(.black)
                        .clipShape(Capsule())
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Button {
                    showAddURLSheet = true
                } label: {
                    Label("m3u8 / URL再生", systemImage: "link.badge.plus")
                        .font(.caption.weight(.bold))
                        .padding(.horizontal, 12)
                        .frame(height: 38)
                        .background(ReEXTheme.surfaceElevated)
                        .foregroundStyle(.white)
                        .clipShape(Capsule())
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if !reexVideos.isEmpty {
                    Button {
                        showReEXVideoPicker = true
                    } label: {
                        Label("Re:EX動画 (\(reexVideos.count))", systemImage: "film")
                            .font(.caption.weight(.bold))
                            .padding(.horizontal, 12)
                            .frame(height: 38)
                            .background(ReEXTheme.surfaceElevated)
                            .foregroundStyle(ReEXTheme.accent)
                            .clipShape(Capsule())
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
    }

    private var downloadQueueSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("ダウンロード保存 (\(downloader.jobs.count))", systemImage: "arrow.down.circle.fill")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(Color(hex: 0x10B981))
                Spacer()
                if downloader.jobs.contains(where: { $0.state == .completed || $0.state == .cancelled }) {
                    Button("完了済みを消去") {
                        downloader.clearFinishedJobs()
                    }
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(ReEXTheme.textSecondary)
                }
            }

            ForEach(downloader.jobs) { job in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(job.title)
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                            HStack(spacing: 6) {
                                Text(job.destination == .sdCard ? "SDカード" : "本体")
                                    .font(.system(size: 9, weight: .bold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.white.opacity(0.12))
                                    .foregroundStyle(.white)
                                    .clipShape(Capsule())
                                Text(job.statusText)
                                    .font(.caption2)
                                    .foregroundStyle(job.state == .failed ? .red : ReEXTheme.textSecondary)
                                    .lineLimit(1)
                            }
                        }
                        Spacer(minLength: 4)

                        if job.state == .downloading {
                            Button {
                                downloader.pause(jobID: job.id)
                            } label: {
                                Image(systemName: "pause.circle.fill")
                                    .font(.title3)
                                    .foregroundStyle(Self.accent)
                                    .frame(width: 36, height: 36)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        } else if job.state == .paused || job.state == .failed {
                            Button {
                                downloader.resume(jobID: job.id)
                            } label: {
                                Image(systemName: "play.circle.fill")
                                    .font(.title3)
                                    .foregroundStyle(Color(hex: 0x10B981))
                                    .frame(width: 36, height: 36)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }

                        Button {
                            downloader.cancelAndRemove(jobID: job.id)
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.title3)
                                .foregroundStyle(.red.opacity(0.85))
                                .frame(width: 36, height: 36)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }

                    if job.state == .downloading || job.state == .paused {
                        ProgressView(value: job.progress)
                            .tint(job.state == .downloading ? Color(hex: 0x10B981) : Self.accent)
                    }
                }
                .padding(10)
                .background(ReEXTheme.surfaceElevated)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }
        .padding(10)
        .background(ReEXTheme.surface)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var filterSegmentBar: some View {
        HStack(spacing: 4) {
            ForEach(FilterTab.allCases, id: \.self) { tab in
                let isSelected = selectedTab == tab
                Button {
                    withAnimation(.easeOut(duration: 0.16)) {
                        selectedTab = tab
                    }
                } label: {
                    Text(tab.rawValue)
                        .font(.caption.weight(.bold))
                        .foregroundStyle(isSelected ? .black : .white.opacity(0.85))
                        .frame(maxWidth: .infinity)
                        .frame(height: 34)
                        .background(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(isSelected ? Self.accent : Color.clear)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .background(ReEXTheme.surface)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(.horizontal, 12)
        .padding(.bottom, 6)
    }

    private func watchItemCard(_ item: ReWatchItem) -> some View {
        let expired = item.isExpired == true
        return Button {
            guard !expired else {
                ReEXToastManager.shared.show("保存期限切れのため再生できません (410 Gone)", icon: "exclamationmark.triangle")
                return
            }
            if player.isPlaying { player.pause() }
            store.openTheater(for: item)
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill((expired ? Color.gray : (item.sourceKind == .remoteStream ? Color(hex: 0x6366F1) : Self.accent)).opacity(0.18))
                            .frame(width: 52, height: 52)
                        Image(systemName: item.sourceKind == .remoteStream ? "server.rack" : (item.sourceKind == .remoteURL ? "globe" : "play.rectangle.fill"))
                            .font(.title3.weight(.bold))
                            .foregroundStyle(expired ? .gray : (item.sourceKind == .remoteStream ? Color(hex: 0x818CF8) : Self.accent))
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        if !item.seriesName.isEmpty {
                            Text(item.seriesName)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(expired ? .gray : Self.accent)
                                .lineLimit(1)
                        }
                        Text(item.title)
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(expired ? .gray : .white)
                            .lineLimit(2)

                        HStack(spacing: 6) {
                            Text(item.badgeLabel)
                                .font(.system(size: 9.5, weight: .bold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background((expired ? Color.red : Self.accent).opacity(0.2))
                                .foregroundStyle(expired ? .red : Self.accent)
                                .clipShape(Capsule())

                            Text(item.status.rawValue)
                                .font(.system(size: 9.5, weight: .bold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(statusColor(item.status).opacity(0.2))
                                .foregroundStyle(statusColor(item.status))
                                .clipShape(Capsule())

                            if item.durationSeconds > 1 {
                                Text("\(Self.formatDuration(item.lastPositionSeconds)) / \(Self.formatDuration(item.durationSeconds))")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(ReEXTheme.textSecondary)
                            }
                        }
                    }

                    Spacer(minLength: 4)

                    Image(systemName: expired ? "clock.badge.xmark" : "play.circle.fill")
                        .font(.title2)
                        .foregroundStyle(expired ? .gray : Self.accent)
                }

                if item.progressRatio > 0.01 {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.white.opacity(0.1))
                            Capsule()
                                .fill(Self.accent)
                                .frame(width: geo.size.width * CGFloat(item.progressRatio))
                        }
                    }
                    .frame(height: 3.5)
                }
            }
            .padding(12)
            .background(ReEXTheme.surface)
            .opacity(expired ? 0.58 : 1.0)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(Color.white.opacity(0.06), lineWidth: 0.7)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button {
                if player.isPlaying { player.pause() }
                store.openTheater(for: item)
            } label: {
                Label("続きから再生", systemImage: "play.fill")
            }
            Button {
                store.setStatus(.completed, for: item.id)
            } label: {
                Label("視聴済みにする", systemImage: "checkmark.circle")
            }
            Button {
                store.setStatus(.unwatched, for: item.id)
            } label: {
                Label("再生位置をリセット", systemImage: "arrow.counterclockwise")
            }
            Button(role: .destructive) {
                store.deleteItem(id: item.id)
            } label: {
                Label("リストから削除", systemImage: "trash")
            }
        }
    }

    private var emptyStateCard: some View {
        VStack(spacing: 12) {
            Image(systemName: "film.stack.fill")
                .font(.system(size: 38))
                .foregroundStyle(Self.accent)
            Text("大容量 MKV・m3u8・MP4 シアター")
                .font(.headline.weight(.bold))
                .foregroundStyle(.white)
            Text("「ファイル」アプリや SD カードから直接動画を選択して分割読み込み再生できます。大きな MKV ファイルも本体へ丸ごとコピーせず即再生できます。")
                .font(.caption)
                .foregroundStyle(ReEXTheme.textSecondary)
                .multilineTextAlignment(.center)
            Button {
                showFilePicker = true
            } label: {
                Label("動画ファイルを選んで再生", systemImage: "folder.badge.plus")
                    .font(.subheadline.weight(.bold))
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                    .background(Self.accent)
                    .foregroundStyle(.black)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.plain)
            .padding(.top, 4)
        }
        .padding(20)
        .background(ReEXTheme.surface)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .padding(.top, 16)
    }

    private func statusColor(_ status: ReWatchStatus) -> Color {
        switch status {
        case .unwatched: return ReEXTheme.textSecondary
        case .watching: return Self.accent
        case .completed: return ReEXTheme.success
        }
    }

    fileprivate static func formatDuration(_ sec: Double) -> String {
        guard sec.isFinite && sec >= 0 else { return "0:00" }
        let total = Int(sec)
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 { return String(format: "%d:%02d:%02d", h, m, s) }
        return String(format: "%d:%02d", m, s)
    }
}

// MARK: - Full-Screen Theater Player with VLC Gestures & PiP

private struct ReWatchAVPlayerSurface: UIViewRepresentable {
    let player: AVPlayer
    let aspectFill: Bool
    let onPiPControllerReady: (AVPictureInPictureController?) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onPiPControllerReady: onPiPControllerReady)
    }

    func makeUIView(context: Context) -> ReWatchPlayerHostUIView {
        let view = ReWatchPlayerHostUIView()
        view.playerLayer.videoGravity = aspectFill ? .resizeAspectFill : .resizeAspect
        context.coordinator.attach(to: view, player: player)
        return view
    }

    func updateUIView(_ uiView: ReWatchPlayerHostUIView, context: Context) {
        uiView.playerLayer.videoGravity = aspectFill ? .resizeAspectFill : .resizeAspect
        context.coordinator.ensureAttached(player: player)
    }

    static func dismantleUIView(_ uiView: ReWatchPlayerHostUIView, coordinator: Coordinator) {
        coordinator.teardown(view: uiView)
    }

    final class Coordinator: NSObject, AVPictureInPictureControllerDelegate {
        let onPiPControllerReady: (AVPictureInPictureController?) -> Void
        weak var hostView: ReWatchPlayerHostUIView?
        weak var player: AVPlayer?
        var pipController: AVPictureInPictureController?
        private var isDetachedForBackground = false
        private var isPiPStartingOrActive = false
        private var readyObs: NSKeyValueObservation?
        private var timeControlObs: NSKeyValueObservation?
        private var bgObserver: NSObjectProtocol?
        private var fgObserver: NSObjectProtocol?
        private var activeObserver: NSObjectProtocol?
        private var watchdogTask: Task<Void, Never>?

        init(onPiPControllerReady: @escaping (AVPictureInPictureController?) -> Void) {
            self.onPiPControllerReady = onPiPControllerReady
        }

        @MainActor
        func attach(to view: ReWatchPlayerHostUIView, player: AVPlayer) {
            self.hostView = view
            self.player = player
            self.isDetachedForBackground = false
            view.playerLayer.player = player

            if AVPictureInPictureController.isPictureInPictureSupported() {
                let pip = AVPictureInPictureController(playerLayer: view.playerLayer)
                pip?.delegate = self
                pip?.canStartPictureInPictureAutomaticallyFromInline = true
                self.pipController = pip
                DispatchQueue.main.async { [onPiPControllerReady] in
                    onPiPControllerReady(pip)
                }
            }

            readyObs = view.playerLayer.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self] layer, _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if layer.isReadyForDisplay {
                        self.watchdogTask?.cancel()
                        self.watchdogTask = nil
                    } else {
                        self.scheduleBlackFrameCheck()
                    }
                }
            }

            timeControlObs = player.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in
                    self?.scheduleBlackFrameCheck()
                }
            }

            bgObserver = NotificationCenter.default.addObserver(
                forName: UIApplication.didEnterBackgroundNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, let view = self.hostView else { return }
                    let inPiP = self.isPiPStartingOrActive || (self.pipController?.isPictureInPictureActive ?? false)
                    guard !inPiP else { return }
                    self.watchdogTask?.cancel()
                    self.watchdogTask = nil
                    self.isDetachedForBackground = true
                    view.playerLayer.player = nil
                }
            }

            fgObserver = NotificationCenter.default.addObserver(
                forName: UIApplication.willEnterForegroundNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.reattachAfterForeground()
                }
            }

            activeObserver = NotificationCenter.default.addObserver(
                forName: UIApplication.didBecomeActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.reattachAfterForeground()
                }
            }

            scheduleBlackFrameCheck()
        }

        @MainActor
        func ensureAttached(player: AVPlayer) {
            self.player = player
            guard let view = hostView else { return }
            if !isDetachedForBackground && view.playerLayer.player !== player {
                view.playerLayer.player = player
                scheduleBlackFrameCheck()
            }
        }

        @MainActor
        func teardown(view: ReWatchPlayerHostUIView) {
            watchdogTask?.cancel()
            watchdogTask = nil
            readyObs?.invalidate()
            readyObs = nil
            timeControlObs?.invalidate()
            timeControlObs = nil
            if let bgObserver { NotificationCenter.default.removeObserver(bgObserver) }
            if let fgObserver { NotificationCenter.default.removeObserver(fgObserver) }
            if let activeObserver { NotificationCenter.default.removeObserver(activeObserver) }
            bgObserver = nil
            fgObserver = nil
            activeObserver = nil

            let keepLayerForPiP = isPiPStartingOrActive || (pipController?.isPictureInPictureActive ?? false)
            if !keepLayerForPiP {
                view.playerLayer.player = nil
                pipController?.delegate = nil
                pipController = nil
                DispatchQueue.main.async { [onPiPControllerReady] in
                    onPiPControllerReady(nil)
                }
            }
            hostView = nil
        }

        deinit {
            watchdogTask?.cancel()
            readyObs?.invalidate()
            timeControlObs?.invalidate()
            if let bgObserver { NotificationCenter.default.removeObserver(bgObserver) }
            if let fgObserver { NotificationCenter.default.removeObserver(fgObserver) }
            if let activeObserver { NotificationCenter.default.removeObserver(activeObserver) }
        }

        @MainActor
        private func reattachAfterForeground() {
            guard let view = hostView, let player else { return }
            let wasDetached = isDetachedForBackground
            isDetachedForBackground = false
            if wasDetached || view.playerLayer.player !== player {
                view.playerLayer.player = player
                view.setNeedsLayout()
            }
            scheduleBlackFrameCheck()
        }

        @MainActor
        private func scheduleBlackFrameCheck() {
            watchdogTask?.cancel()
            watchdogTask = nil
            guard !isDetachedForBackground,
                  let view = hostView,
                  let player,
                  !view.playerLayer.isReadyForDisplay,
                  let initialItem = player.currentItem else { return }

            let startSec = CMTimeGetSeconds(player.currentTime())
            let baselineSec = startSec.isFinite ? startSec : 0

            watchdogTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                guard !Task.isCancelled, let self,
                      !self.isDetachedForBackground,
                      let view = self.hostView,
                      let player = self.player,
                      view.window != nil,
                      let item = player.currentItem,
                      item === initialItem,
                      !view.playerLayer.isReadyForDisplay,
                      item.status == .readyToPlay,
                      player.timeControlStatus == .playing else { return }

                let afterSec = CMTimeGetSeconds(player.currentTime())
                guard afterSec.isFinite && afterSec > baselineSec + 0.35 else { return }

                for track in item.tracks where track.assetTrack?.mediaType == .video && !track.isEnabled {
                    track.isEnabled = true
                }
                view.playerLayer.player = nil
                view.playerLayer.player = player
                view.setNeedsLayout()
                let cur = player.currentTime()
                if cur.isValid && !cur.isIndefinite {
                    let tol = CMTime(seconds: 0.25, preferredTimescale: 600)
                    _ = await player.seek(to: cur, toleranceBefore: tol, toleranceAfter: tol)
                }
                if player.timeControlStatus == .paused {
                    player.play()
                }
            }
        }

        func pictureInPictureControllerWillStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
            isPiPStartingOrActive = true
        }

        func pictureInPictureControllerDidStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
            isPiPStartingOrActive = true
        }

        func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, failedToStartPictureInPictureWithError error: Error) {
            isPiPStartingOrActive = false
        }

        func pictureInPictureControllerDidStopPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
            isPiPStartingOrActive = false
            Task { @MainActor [weak self] in
                self?.reattachAfterForeground()
            }
        }
    }
}

private final class ReWatchPlayerHostUIView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

private struct ReWatchTheaterView: View {
    @ObservedObject var store: ReWatchStore

    @State private var showHUD = true
    @State private var showEpisodeSheet = false
    @State private var aspectFill = false
    @State private var pipController: AVPictureInPictureController? = nil
    @State private var gestureFeedback: String? = nil
    @State private var dragStartVolume: Float = 0.5
    @State private var dragStartBrightness: CGFloat = 0.5
    @State private var dragStartTime: Double = 0
    @State private var activeDragMode: Int = 0 // 0=none, 1=brightness, 2=volume, 3=seek

    private let rates: [Float] = [0.75, 1.0, 1.25, 1.5, 2.0]
    private static let accent = Color(hex: 0xF59E0B)

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            ReWatchAVPlayerSurface(player: store.player, aspectFill: aspectFill) { pip in
                pipController = pip
            }
            .ignoresSafeArea()

            // VLC Gesture Touch Layer
            GeometryReader { geo in
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) { loc in
                        if loc.x < geo.size.width * 0.45 {
                            store.skip(by: -10)
                            flashGesture("-10秒")
                        } else if loc.x > geo.size.width * 0.55 {
                            store.skip(by: 10)
                            flashGesture("+10秒")
                        } else {
                            store.togglePlayPause()
                        }
                    }
                    .onTapGesture(count: 1) {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            showHUD.toggle()
                        }
                    }
                    .gesture(
                        DragGesture(minimumDistance: 14)
                            .onChanged { value in
                                let dx = value.translation.width
                                let dy = value.translation.height
                                if activeDragMode == 0 {
                                    if abs(dx) > abs(dy) * 1.2 {
                                        activeDragMode = 3
                                        dragStartTime = store.progress.currentTime
                                    } else if value.startLocation.x < geo.size.width * 0.5 {
                                        activeDragMode = 1
                                        dragStartBrightness = UIScreen.main.brightness
                                    } else {
                                        activeDragMode = 2
                                        dragStartVolume = AVAudioSession.sharedInstance().outputVolume
                                    }
                                }
                                switch activeDragMode {
                                case 1:
                                    let next = min(max(dragStartBrightness - dy / 260, 0.05), 1.0)
                                    UIScreen.main.brightness = next
                                    gestureFeedback = "明るさ \(Int(next * 100))%"
                                case 2:
                                    let next = min(max(dragStartVolume - Float(dy / 260), 0.0), 1.0)
                                    Self.setSystemVolume(next)
                                    gestureFeedback = "音量 \(Int(next * 100))%"
                                case 3:
                                    let delta = Double(dx / 3.2)
                                    let target = max(0, min(dragStartTime + delta, max(store.progress.duration, dragStartTime + delta)))
                                    gestureFeedback = "\(ReWatchRootView.formatDuration(target)) (\(delta >= 0 ? "+" : "")\(Int(delta))秒)"
                                default:
                                    break
                                }
                            }
                            .onEnded { value in
                                if activeDragMode == 3 {
                                    let delta = Double(value.translation.width / 3.2)
                                    store.seek(to: dragStartTime + delta)
                                }
                                activeDragMode = 0
                                withAnimation(.easeOut(duration: 0.2)) {
                                    gestureFeedback = nil
                                }
                            }
                    )
            }
            .ignoresSafeArea()

            // Isolated WebVTT Subtitle Overlay
            if store.subtitlesEnabled && !store.activeSubtitles.isEmpty {
                VStack {
                    Spacer()
                    ReWatchSubtitleOverlay(store: store, progress: store.progress)
                        .padding(.horizontal, 20)
                        .padding(.bottom, showHUD ? 128 : 28)
                }
                .allowsHitTesting(false)
            }

            // Center gesture HUD / loading / error
            if let feedback = gestureFeedback {
                Text(feedback)
                    .font(.headline.monospacedDigit().weight(.bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                    .background(Color.black.opacity(0.75))
                    .clipShape(Capsule())
                    .allowsHitTesting(false)
            } else if store.isPreparingStream {
                VStack(spacing: 12) {
                    ProgressView()
                        .tint(Self.accent)
                        .scaleEffect(1.2)
                    Text(store.preparingMessage)
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                    Button("キャンセル") {
                        store.closeTheater()
                    }
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 18)
                    .frame(height: 36)
                    .background(Color.white.opacity(0.18))
                    .clipShape(Capsule())
                }
                .padding(18)
                .background(Color.black.opacity(0.78))
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            } else if let err = store.playbackError {
                VStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.title2)
                        .foregroundStyle(Self.accent)
                    Text(err)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                    HStack(spacing: 10) {
                        if store.activeItem?.sourceKind == .remoteStream && store.activeItem?.isExpired != true {
                            Button("オフライン保存") {
                                store.downloadActiveRemoteItem(destination: .device)
                                store.closeTheater()
                            }
                            .font(.caption.weight(.bold))
                            .padding(.horizontal, 16)
                            .padding(.vertical, 9)
                            .background(Color(hex: 0x10B981))
                            .foregroundStyle(.black)
                            .clipShape(Capsule())
                        }
                        Button("閉じる") {
                            store.closeTheater()
                        }
                        .font(.caption.weight(.bold))
                        .padding(.horizontal, 18)
                        .padding(.vertical, 9)
                        .background(Self.accent)
                        .foregroundStyle(.black)
                        .clipShape(Capsule())
                    }
                }
                .padding(18)
                .background(Color.black.opacity(0.86))
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .padding(.horizontal, 28)
            }

            // Top & Bottom HUD Controls
            if showHUD {
                VStack {
                    theaterTopBar
                    Spacer()
                    theaterBottomBar
                }
                .transition(.opacity)
            }
        }
        .statusBarHidden(!showHUD)
        .sheet(isPresented: $showEpisodeSheet) {
            NavigationStack {
                List {
                    ForEach(Array(store.episodeQueue.enumerated()), id: \.element.id) { idx, ep in
                        Button {
                            showEpisodeSheet = false
                            store.jumpToEpisode(index: idx)
                        } label: {
                            HStack(spacing: 10) {
                                Text("\(idx + 1)")
                                    .font(.caption.monospacedDigit().weight(.bold))
                                    .foregroundStyle(idx == store.currentEpisodeIndex ? Self.accent : .secondary)
                                    .frame(width: 24)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(ep.title)
                                        .font(.subheadline.weight(idx == store.currentEpisodeIndex ? .bold : .regular))
                                        .foregroundStyle(idx == store.currentEpisodeIndex ? Self.accent : .primary)
                                        .lineLimit(2)
                                    if ep.durationSeconds > 1 {
                                        Text(ReWatchRootView.formatDuration(ep.durationSeconds))
                                            .font(.caption2.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                if idx == store.currentEpisodeIndex {
                                    Image(systemName: "speaker.wave.2.fill")
                                        .foregroundStyle(Self.accent)
                                }
                            }
                        }
                    }
                }
                .navigationTitle("エピソード (\(store.currentEpisodeIndex + 1)/\(store.episodeQueue.count))")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("閉じる") { showEpisodeSheet = false }
                    }
                }
            }
            .presentationDetents([.medium, .large])
        }
    }

    private var theaterTopBar: some View {
        HStack(spacing: 8) {
            Button {
                store.closeTheater()
            } label: {
                Image(systemName: "xmark")
                    .font(.headline.weight(.bold))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .background(Color.black.opacity(0.5))
                    .clipShape(Circle())
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            VStack(alignment: .leading, spacing: 2) {
                Text(store.activeItem?.title ?? "Re:watch")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                if store.isUsingChunkedMKVMode {
                    Text("分割HLSストリーム再生中")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Self.accent)
                } else if store.episodeQueue.count > 1 {
                    Text("エピソード \(store.currentEpisodeIndex + 1) / \(store.episodeQueue.count)")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Self.accent)
                }
            }
            Spacer()

            if !store.activeSubtitles.isEmpty {
                Button {
                    store.subtitlesEnabled.toggle()
                } label: {
                    Image(systemName: store.subtitlesEnabled ? "captions.bubble.fill" : "captions.bubble")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(store.subtitlesEnabled ? Self.accent : .white)
                        .frame(width: 40, height: 40)
                        .background(Color.black.opacity(0.5))
                        .clipShape(Circle())
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            if store.episodeQueue.count > 1 {
                Button {
                    showEpisodeSheet = true
                } label: {
                    Image(systemName: "list.number")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(width: 40, height: 40)
                        .background(Color.black.opacity(0.5))
                        .clipShape(Circle())
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            Button {
                aspectFill.toggle()
            } label: {
                Image(systemName: aspectFill ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.white)
                    .frame(width: 40, height: 40)
                    .background(Color.black.opacity(0.5))
                    .clipShape(Circle())
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if let pip = pipController, pip.isPictureInPicturePossible {
                Button {
                    if pip.isPictureInPictureActive {
                        pip.stopPictureInPicture()
                    } else {
                        pip.startPictureInPicture()
                    }
                } label: {
                    Image(systemName: "pip.enter")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(width: 40, height: 40)
                        .background(Color.black.opacity(0.5))
                        .clipShape(Circle())
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .background(
            LinearGradient(colors: [Color.black.opacity(0.75), Color.clear], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea(edges: .top)
        )
    }

    private var theaterBottomBar: some View {
        VStack(spacing: 10) {
            ReWatchIsolatedSeekSlider(progress: store.progress) { target in
                store.seek(to: target)
            }

            HStack(spacing: 12) {
                Button {
                    let next: Float
                    if let idx = rates.firstIndex(where: { abs($0 - store.playbackRate) < 0.03 }) {
                        next = rates[(idx + 1) % rates.count]
                    } else {
                        next = 1.0
                    }
                    store.setRate(next)
                } label: {
                    Text(String(format: "%.2gx", store.playbackRate))
                        .font(.caption.monospacedDigit().weight(.bold))
                        .foregroundStyle(abs(store.playbackRate - 1.0) > 0.03 ? Self.accent : .white)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Spacer()

                if store.episodeQueue.count > 1 {
                    Button {
                        store.playPreviousEpisode()
                    } label: {
                        Image(systemName: "backward.end.fill")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(store.hasPreviousEpisode ? .white : .white.opacity(0.3))
                            .frame(width: 38, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!store.hasPreviousEpisode)
                }

                Button {
                    store.skip(by: -10)
                } label: {
                    Image(systemName: "gobackward.10")
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Button {
                    store.togglePlayPause()
                } label: {
                    Image(systemName: store.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size: 46))
                        .foregroundStyle(Self.accent)
                        .frame(width: 56, height: 52)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Button {
                    store.skip(by: 10)
                } label: {
                    Image(systemName: "goforward.10")
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if store.episodeQueue.count > 1 {
                    Button {
                        store.playNextEpisode()
                    } label: {
                        Image(systemName: "forward.end.fill")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(store.hasNextEpisode ? .white : .white.opacity(0.3))
                            .frame(width: 38, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!store.hasNextEpisode)
                }

                Spacer()

                if store.activeItem?.sourceKind == .remoteStream && store.activeItem?.isExpired != true {
                    Button {
                        store.downloadActiveRemoteItem(destination: .device)
                    } label: {
                        Image(systemName: "arrow.down.circle")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                } else {
                    Color.clear.frame(width: 44, height: 44)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(
            LinearGradient(colors: [Color.clear, Color.black.opacity(0.84)], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea(edges: .bottom)
        )
    }

    private func flashGesture(_ text: String) {
        gestureFeedback = text
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 700_000_000)
            if gestureFeedback == text {
                withAnimation(.easeOut(duration: 0.2)) { gestureFeedback = nil }
            }
        }
    }

    private static func setSystemVolume(_ value: Float) {
        let volumeView = MPVolumeView()
        if let slider = volumeView.subviews.first(where: { $0 is UISlider }) as? UISlider {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.01) {
                slider.value = value
            }
        }
    }
}

private struct ReWatchSubtitleOverlay: View {
    @ObservedObject var store: ReWatchStore
    @ObservedObject var progress: ReWatchProgressStore

    var body: some View {
        if let text = store.currentSubtitleText(at: progress.currentTime) {
            Text(text)
                .font(.body.weight(.semibold))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .shadow(color: .black, radius: 3, x: 0, y: 1)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color.black.opacity(0.68))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
    }
}

private struct ReWatchIsolatedSeekSlider: View {
    @ObservedObject var progress: ReWatchProgressStore
    let onSeek: (Double) -> Void

    @State private var isScrubbing = false
    @State private var scrubTime: Double = 0

    var body: some View {
        let total = max(progress.duration, 1)
        let current = isScrubbing ? scrubTime : progress.currentTime

        VStack(spacing: 4) {
            Slider(
                value: Binding(
                    get: { min(max(current, 0), total) },
                    set: { newVal in
                        isScrubbing = true
                        scrubTime = newVal
                    }
                ),
                in: 0...total,
                onEditingChanged: { editing in
                    if !editing {
                        isScrubbing = false
                        onSeek(scrubTime)
                    }
                }
            )
            .tint(Color(hex: 0xF59E0B))

            HStack {
                Text(ReWatchRootView.formatDuration(current))
                    .font(.caption2.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.white.opacity(0.9))
                Spacer()
                Text(progress.duration > 0 ? ReWatchRootView.formatDuration(progress.duration) : "--:--")
                    .font(.caption2.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.white.opacity(0.75))
            }
        }
    }
}

// MARK: - Add URL / Watchlist Sheet & Re:EX Video Picker

private struct ReWatchAddURLSheet: View {
    let onAdd: (String, String, String, Bool) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var urlText = ""
    @State private var titleText = ""
    @State private var seriesText = ""

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("m3u8 / MP4 / 動画直リンク URL")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(ReEXTheme.textSecondary)
                    TextField("https://.../playlist.m3u8", text: $urlText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .padding(12)
                        .background(ReEXTheme.surface)
                        .foregroundStyle(.white)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                    Text("タイトル（任意）")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(ReEXTheme.textSecondary)
                    TextField("例: 第1話", text: $titleText)
                        .padding(12)
                        .background(ReEXTheme.surface)
                        .foregroundStyle(.white)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                    Text("シリーズ / フォルダ名（任意）")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(ReEXTheme.textSecondary)
                    TextField("例: アニメ名", text: $seriesText)
                        .padding(12)
                        .background(ReEXTheme.surface)
                        .foregroundStyle(.white)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                    HStack(spacing: 10) {
                        Button {
                            onAdd(urlText, titleText, seriesText, false)
                            dismiss()
                        } label: {
                            Text("ウォッチリスト追加")
                                .font(.subheadline.weight(.bold))
                                .frame(maxWidth: .infinity, minHeight: 46)
                                .background(ReEXTheme.surfaceElevated)
                                .foregroundStyle(.white)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .buttonStyle(.plain)

                        Button {
                            onAdd(urlText, titleText, seriesText, true)
                            dismiss()
                        } label: {
                            Text("今すぐ再生")
                                .font(.subheadline.weight(.bold))
                                .frame(maxWidth: .infinity, minHeight: 46)
                                .background(Color(hex: 0xF59E0B))
                                .foregroundStyle(.black)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                    .disabled(urlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .padding(.top, 4)
                }
                .padding(14)
            }
            .background(ReEXTheme.background.ignoresSafeArea())
            .navigationTitle("URL / ストリーム追加")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("閉じる") { dismiss() }
                }
            }
        }
    }
}

private struct ReWatchReEXVideoPickerSheet: View {
    let videos: [MediaItem]
    let onSelect: (MediaItem) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(videos) { v in
                        Button {
                            onSelect(v)
                            dismiss()
                        } label: {
                            HStack(spacing: 12) {
                                ArtworkThumbnailView(url: v.activeArtworkURL, cornerRadius: 8, fallbackIcon: "film.fill")
                                    .frame(width: 52, height: 40)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(v.title)
                                        .font(.subheadline.weight(.bold))
                                        .foregroundStyle(.white)
                                        .lineLimit(1)
                                    Text(v.artist)
                                        .font(.caption2)
                                        .foregroundStyle(ReEXTheme.textSecondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                                Image(systemName: "play.fill")
                                    .foregroundStyle(Color(hex: 0xF59E0B))
                            }
                            .padding(10)
                            .background(ReEXTheme.surface)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(12)
            }
            .background(ReEXTheme.background.ignoresSafeArea())
            .navigationTitle("Re:EX 動画から再生")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("閉じる") { dismiss() }
                }
            }
        }
    }
}

// MARK: - Re:watch SD Folder Picker & Link Download Sheet

private struct ReWatchSDFolderPicker: UIViewControllerRepresentable {
    let onPick: (URL) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onPick: onPick) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder], asCopy: false)
        picker.allowsMultipleSelection = false
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: (URL) -> Void
        init(onPick: @escaping (URL) -> Void) { self.onPick = onPick }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            if let first = urls.first {
                onPick(first)
            }
        }
    }
}

private struct ReWatchDownloadSheet: View {
    @ObservedObject var downloader: ReWatchDownloadManager
    @Environment(\.dismiss) private var dismiss

    @State private var urlText = ""
    @State private var titleText = ""
    @State private var destination: ReWatchDownloadDestination = .device
    @State private var showSDPicker = false

    private static let accent = Color(hex: 0x10B981)

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("ダウンロード URL（直リンク MP4 / MKV / m3u8 等）")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(ReEXTheme.textSecondary)
                        HStack(spacing: 8) {
                            TextField("https://...", text: $urlText)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .keyboardType(.URL)
                                .padding(12)
                                .background(ReEXTheme.surface)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .foregroundStyle(.white)
                            Button {
                                if let s = UIPasteboard.general.string {
                                    urlText = s
                                }
                            } label: {
                                Image(systemName: "doc.on.clipboard")
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(Self.accent)
                                    .frame(width: 44, height: 44)
                                    .background(ReEXTheme.surface)
                                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text("保存ファイル名（任意・空欄なら自動）")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(ReEXTheme.textSecondary)
                        TextField("例: 映画タイトル", text: $titleText)
                            .padding(12)
                            .background(ReEXTheme.surface)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .foregroundStyle(.white)
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("保存先")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(ReEXTheme.textSecondary)

                        HStack(spacing: 8) {
                            ForEach(ReWatchDownloadDestination.allCases) { dest in
                                let active = destination == dest
                                Button {
                                    destination = dest
                                } label: {
                                    HStack(spacing: 6) {
                                        Image(systemName: dest == .sdCard ? "externaldrive.fill" : "iphone")
                                        Text(dest == .sdCard ? "SDカード" : "本体")
                                            .font(.caption.weight(.bold))
                                    }
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 44)
                                    .background(active ? Self.accent : ReEXTheme.surface)
                                    .foregroundStyle(active ? .black : .white)
                                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        if destination == .sdCard {
                            HStack(spacing: 8) {
                                Image(systemName: "externaldrive.fill")
                                    .foregroundStyle(Self.accent)
                                Text(downloader.sdDestinationURL?.lastPathComponent ?? "SDカードフォルダ未選択")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(downloader.sdDestinationURL == nil ? ReEXTheme.warning : .white)
                                    .lineLimit(1)
                                Spacer()
                                Button(downloader.sdDestinationURL == nil ? "選択" : "変更") {
                                    showSDPicker = true
                                }
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.black)
                                .padding(.horizontal, 12)
                                .frame(height: 32)
                                .background(Self.accent)
                                .clipShape(Capsule())
                            }
                            .padding(10)
                            .background(ReEXTheme.surface)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                    }

                    Text("• Re:EX / Re:Tube / Re:ZIP など他モジュールへ切り替えても裏でダウンロード継続します。\n• 通信切断や一時停止・アプリ終了後でも、続きからレジューム再開できます。")
                        .font(.caption2)
                        .foregroundStyle(ReEXTheme.textSecondary)

                    Button {
                        if destination == .sdCard && downloader.sdDestinationURL == nil {
                            showSDPicker = true
                            return
                        }
                        downloader.enqueueDownload(urlString: urlText, title: titleText, destination: destination)
                        dismiss()
                    } label: {
                        Label("ダウンロード保存を開始", systemImage: "arrow.down.circle.fill")
                            .font(.subheadline.weight(.bold))
                            .frame(maxWidth: .infinity)
                            .frame(height: 48)
                            .background(Self.accent)
                            .foregroundStyle(.black)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(urlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .padding(16)
            }
            .background(ReEXTheme.background.ignoresSafeArea())
            .navigationTitle("リンクから保存")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("閉じる") { dismiss() }
                }
            }
            .sheet(isPresented: $showSDPicker) {
                ReWatchSDFolderPicker { folderURL in
                    downloader.setSDDestination(folderURL)
                }
            }
        }
    }
}

// MARK: - ReEXIntegratedAppModule Conformance

@MainActor
struct ReWatchIntegratedModule: ReEXIntegratedAppModule {
    static let moduleID = "reex.module.rewatch"

    let id: String = Self.moduleID
    let name: String = "Re:watch"
    let subtitle: String = "MKV・HLSシアター"
    let iconName: String = "film.stack.fill"
    let accentHex: UInt32 = 0xF59E0B

    func makeRootView() -> AnyView {
        AnyView(ReWatchRootView())
    }
}
