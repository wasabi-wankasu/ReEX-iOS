// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import SwiftUI
import UIKit

struct SearchHubView: View {
    enum Scope: String, CaseIterable {
        case online = "オンライン"
        case local = "ローカル"
    }

    @EnvironmentObject private var player: PlayerManager
    @EnvironmentObject private var downloadManager: DownloadManager
    @EnvironmentObject private var router: AppRouter
    @EnvironmentObject private var preferences: AppPreferences

    @ObservedObject private var searchService = OnlineSearchService.shared

    @State private var scope: Scope = .online
    @State private var queryText: String = ""
    @State private var showExternalImportSheet = false
    @State private var externalImportInitialURL = ""
    @State private var selectedArtist: ArtistSheetTarget?

    private struct ArtistSheetTarget: Identifiable {
        let id = UUID()
        let name: String
        let channelId: String?
    }

    private var detectedURLString: String? {
        let trimmed = queryText.trimmingCharacters(in: .whitespacesAndNewlines)
        let extracted = YTDLPBackend.shared.extractHTTPURL(from: trimmed)
        let lower = extracted.lowercased()
        guard lower.hasPrefix("http://") || lower.hasPrefix("https://") else { return nil }
        return extracted
    }

    private var isExternalMusicURL: Bool {
        guard let urlStr = detectedURLString else { return false }
        return StreamingImportService.isExternalMusicServiceURL(urlStr)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                scopePickerHeader
                if scope == .local {
                    LocalSearchView()
                } else {
                    onlineSearchBody
                }
            }
            .background(ReEXTheme.background.ignoresSafeArea())
            .navigationTitle("検索")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        externalImportInitialURL = ""
                        showExternalImportSheet = true
                    } label: {
                        Label("外部インポート", systemImage: "square.and.arrow.down.on.square")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(ReEXTheme.accent)
                    }
                }
            }
            .sheet(isPresented: $showExternalImportSheet) {
                ExternalImportSheetView(initialURL: externalImportInitialURL)
                    .environmentObject(downloadManager)
                    .environmentObject(preferences)
            }
            .sheet(item: $selectedArtist) { target in
                ArtistChannelView(artistName: target.name, channelId: target.channelId)
                    .environmentObject(player)
                    .environmentObject(downloadManager)
                    .environmentObject(preferences)
            }
            .onChange(of: searchService.results.map(\.id)) { _, _ in
                player.prefetchOnlineTracks(searchService.results)
            }
        }
    }

    private var scopePickerHeader: some View {
        Picker("検索対象", selection: $scope) {
            ForEach(Scope.allCases, id: \.self) { s in
                Text(s.rawValue).tag(s)
            }
        }
        .pickerStyle(.segmented)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private var onlineSearchBody: some View {
        VStack(spacing: 10) {
            // Search input bar (supports keywords AND direct URLs!)
            HStack(spacing: 8) {
                Image(systemName: detectedURLString != nil ? "link.circle.fill" : "magnifyingglass")
                    .foregroundStyle(detectedURLString != nil ? ReEXTheme.accent : ReEXTheme.textSecondary)

                TextField("曲名・アーティスト・またはURLを貼り付け", text: $queryText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .onSubmit { handleSubmit() }

                if !queryText.isEmpty {
                    Button {
                        queryText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(ReEXTheme.textSecondary)
                    }
                } else {
                    Button {
                        if let paste = UIPasteboard.general.string {
                            queryText = paste.trimmingCharacters(in: .whitespacesAndNewlines)
                        }
                    } label: {
                        Image(systemName: "doc.on.clipboard")
                            .foregroundStyle(ReEXTheme.accent)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(ReEXTheme.surface)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .padding(.horizontal, 16)

            // Fixed 3-site selector: YT Music / YouTube / ニコニコ動画
            HStack(spacing: 8) {
                ForEach(OnlineSearchSource.allCases) { src in
                    let isSelected = searchService.selectedSource == src
                    Button {
                        searchService.selectedSource = src
                        if !queryText.isEmpty && detectedURLString == nil {
                            Task { await searchService.search(query: queryText, source: src) }
                        }
                    } label: {
                        Label(src.rawValue, systemImage: src.systemImage)
                            .font(.caption.weight(.bold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .background(isSelected ? ReEXTheme.accent : ReEXTheme.surface)
                            .foregroundStyle(isSelected ? .black : .white)
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)

            // Instant URL Direct Download / External Service Import Card
            if let urlStr = detectedURLString {
                detectedURLCard(urlString: urlStr)
                    .padding(.horizontal, 16)
            }

            // Results / Loading / Recent Queries
            if searchService.isSearching {
                Spacer()
                ProgressView("検索中...")
                    .tint(ReEXTheme.accent)
                Spacer()
            } else if !searchService.results.isEmpty {
                resultsList
            } else {
                idleDiscoveryView
            }
        }
    }

    private func detectedURLCard(urlString: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: isExternalMusicURL ? "music.note.list" : "arrow.down.circle.fill")
                    .foregroundStyle(ReEXTheme.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(isExternalMusicURL ? "\(StreamingImportService.detectServiceName(for: urlString)) のリンクを検出" : "ダウンロード可能な URL を検出")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                    Text(urlString)
                        .font(.caption2)
                        .foregroundStyle(ReEXTheme.textSecondary)
                        .lineLimit(1)
                }
                Spacer()
            }

            if isExternalMusicURL {
                Button {
                    externalImportInitialURL = urlString
                    showExternalImportSheet = true
                } label: {
                    Label("曲リストを自動抽出してインポート", systemImage: "sparkles")
                        .font(.subheadline.weight(.bold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(ReEXTheme.accentGradient)
                        .foregroundStyle(.black)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            } else {
                HStack(spacing: 8) {
                    Button {
                        startDirectDownload(urlString: urlString, mode: .audio)
                    } label: {
                        Label("音声DL", systemImage: "music.note")
                            .font(.caption.weight(.bold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                            .background(ReEXTheme.accentGradient)
                            .foregroundStyle(.black)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }

                    Button {
                        startDirectDownload(urlString: urlString, mode: .video)
                    } label: {
                        Label("動画DL", systemImage: "film")
                            .font(.caption.weight(.bold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                            .background(ReEXTheme.surfaceElevated)
                            .foregroundStyle(.white)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }

                    Button {
                        let item = OnlineTrackItem(
                            id: UUID().uuidString,
                            title: URL(string: urlString)?.host ?? "リモート再生",
                            artist: "リンク再生",
                            channelId: nil,
                            channelURL: nil,
                            webpageURL: urlString,
                            thumbnailURL: nil,
                            duration: 0,
                            platform: MediaSourcePlatform.detect(from: urlString),
                            viewCount: nil
                        )
                        player.playOnlineItem(item)
                    } label: {
                        Label("再生", systemImage: "play.fill")
                            .font(.caption.weight(.bold))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9)
                            .background(ReEXTheme.surfaceElevated)
                            .foregroundStyle(ReEXTheme.accent)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                }
            }
        }
        .padding(12)
        .background(ReEXTheme.surface)
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(ReEXTheme.accent.opacity(0.45), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var resultsList: some View {
        List {
            ForEach(searchService.results) { item in
                HStack(spacing: 12) {
                    AsyncImage(url: item.thumbnailURL) { phase in
                        switch phase {
                        case .success(let img):
                            img.resizable().scaledToFill()
                        default:
                            Color.white.opacity(0.08)
                                .overlay(Image(systemName: "music.note").foregroundStyle(ReEXTheme.textSecondary))
                        }
                    }
                    .frame(width: 52, height: 52)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .lineLimit(2)
                        HStack(spacing: 6) {
                            Button {
                                selectedArtist = ArtistSheetTarget(name: item.artist, channelId: item.channelId)
                            } label: {
                                Text(item.artist)
                                    .font(.caption)
                                    .foregroundStyle(ReEXTheme.accent)
                                    .lineLimit(1)
                            }
                            .buttonStyle(.plain)

                            if item.duration > 0 {
                                Text("· \(TimeFormatterUtil.mmss(item.duration))")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(ReEXTheme.textSecondary)
                            }
                        }
                    }

                    Spacer()

                    Menu {
                        Button {
                            downloadManager.enqueueOnlineItem(item, mode: .audio, audioFormat: preferences.defaultAudioFormat)
                            ReEXToastManager.shared.show("音声DLキューに追加しました")
                        } label: {
                            Label("音声で保存 (\(preferences.defaultAudioFormat.rawValue))", systemImage: "music.note")
                        }
                        Button {
                            downloadManager.enqueueOnlineItem(item, mode: .video, videoQuality: preferences.defaultVideoQuality)
                            ReEXToastManager.shared.show("動画DLキューに追加しました")
                        } label: {
                            Label("動画で保存 (\(preferences.defaultVideoQuality.rawValue))", systemImage: "film")
                        }
                        Button {
                            selectedArtist = ArtistSheetTarget(name: item.artist, channelId: item.channelId)
                        } label: {
                            Label("アーティストの他の曲を見る", systemImage: "person.wave.2")
                        }
                    } label: {
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.title3)
                            .foregroundStyle(ReEXTheme.accent)
                            .padding(4)
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    player.playOnlineItem(item, in: searchService.results)
                }
                .listRowBackground(ReEXTheme.surface)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .padding(.bottom, player.hasActivePlayback ? 72 : 0)
    }

    private var idleDiscoveryView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Button {
                    externalImportInitialURL = ""
                    showExternalImportSheet = true
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "square.and.arrow.down.on.square.fill")
                            .font(.title2)
                            .foregroundStyle(ReEXTheme.accent)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Spotify / Apple Music / Amazon Music からインポート")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(.white)
                            Text("プレイリストや曲リンクから YT Music 音源へ自動マッチ＆一括保存")
                                .font(.caption2)
                                .foregroundStyle(ReEXTheme.textSecondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption)
                            .foregroundStyle(ReEXTheme.textSecondary)
                    }
                    .padding(14)
                    .background(ReEXTheme.surface)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(.plain)

                if !searchService.recentQueries.isEmpty {
                    Text("最近の検索")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(ReEXTheme.textSecondary)
                    ForEach(searchService.recentQueries, id: \.self) { recent in
                        HStack {
                            Button {
                                queryText = recent
                                Task { await searchService.search(query: recent) }
                            } label: {
                                Label(recent, systemImage: "clock.arrow.circlepath")
                                    .font(.subheadline)
                                    .foregroundStyle(.white)
                            }
                            Spacer()
                            Button {
                                searchService.removeRecentQuery(recent)
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.caption)
                                    .foregroundStyle(ReEXTheme.textSecondary)
                            }
                        }
                        .padding(.vertical, 6)
                    }
                }

                if let err = searchService.lastError {
                    Text(err)
                        .font(.caption)
                        .foregroundStyle(ReEXTheme.textSecondary)
                }
            }
            .padding(16)
        }
    }

    private func handleSubmit() {
        if let urlStr = detectedURLString {
            if isExternalMusicURL {
                externalImportInitialURL = urlStr
                showExternalImportSheet = true
            } else {
                startDirectDownload(urlString: urlStr, mode: .audio)
            }
            return
        }
        Task {
            await searchService.search(query: queryText)
        }
    }

    private func startDirectDownload(urlString: String, mode: DownloadMode) {
        let videoQ = preferences.defaultVideoQuality
        let audioF = preferences.defaultAudioFormat
        Task {
            await downloadManager.enqueueFromURL(
                urlString: urlString,
                mode: mode,
                videoQuality: videoQ,
                audioFormat: audioF,
                folderUID: nil,
                playlistUID: nil
            )
        }
        let impact = UIImpactFeedbackGenerator(style: .light)
        impact.impactOccurred()
        ReEXToastManager.shared.show(mode == .audio ? "音声ダウンロードを開始しました" : "動画ダウンロードを開始しました")
        queryText = ""
    }
}
