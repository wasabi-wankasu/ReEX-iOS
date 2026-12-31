// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import SwiftUI
import SwiftData

struct HomeView: View {
    @EnvironmentObject private var player: PlayerManager
    @EnvironmentObject private var router: AppRouter
    @EnvironmentObject private var preferences: AppPreferences

    @Query(sort: \MediaItem.lastPlayedAt, order: .reverse) private var recentPlayed: [MediaItem]
    @Query(sort: \MediaItem.addedAt, order: .reverse) private var recentlyAdded: [MediaItem]
    @Query(sort: \MediaItem.playCount, order: .reverse) private var topTracks: [MediaItem]
    @Query(sort: \PlaylistItem.updatedAt, order: .reverse) private var playlists: [PlaylistItem]
    @Query(sort: \FolderItem.createdAt, order: .reverse) private var folders: [FolderItem]
    @Query(sort: \CreatorProfile.updatedAt, order: .reverse) private var creators: [CreatorProfile]

    @State private var localSearchText = ""

    private var lockedFolderUIDs: Set<String> {
        Set(folders.filter { $0.isLocked }.map { $0.uid })
    }

    private func isVisibleOnHome(_ track: MediaItem) -> Bool {
        guard !track.isInTrash else { return false }
        if let fid = track.folderUID, lockedFolderUIDs.contains(fid) {
            return false
        }
        return true
    }

    private var visibleRecentPlayed: [MediaItem] {
        recentPlayed.filter(isVisibleOnHome)
    }

    private var visibleRecentlyAdded: [MediaItem] {
        recentlyAdded.filter(isVisibleOnHome)
    }

    private var visibleTopTracks: [MediaItem] {
        topTracks.filter(isVisibleOnHome)
    }

    private var favoriteTracks: [MediaItem] {
        visibleRecentlyAdded.filter { $0.isFavorite }
    }

    private func buildTrackMap() -> [String: MediaItem] {
        Dictionary(visibleRecentlyAdded.map { ($0.uid, $0) }, uniquingKeysWith: { first, _ in first })
    }

    private func mosaicURLs(for playlist: PlaylistItem, map: [String: MediaItem]) -> [URL] {
        var urls: [URL] = []
        urls.reserveCapacity(4)
        for uid in playlist.trackUIDs {
            if let url = map[uid]?.activeArtworkURL {
                urls.append(url)
                if urls.count >= 4 { break }
            }
        }
        return urls
    }

    private var sortedCreators: [CreatorProfile] {
        creators.sorted { a, b in
            if a.isFollowed != b.isFollowed { return a.isFollowed }
            return a.updatedAt > b.updatedAt
        }
    }

    private var searchMatchedTracks: [MediaItem] {
        guard !localSearchText.isEmpty else { return [] }
        return visibleRecentlyAdded.filter {
            $0.title.localizedCaseInsensitiveContains(localSearchText) ||
            $0.artist.localizedCaseInsensitiveContains(localSearchText) ||
            $0.uid.localizedCaseInsensitiveContains(localSearchText)
        }
    }

    private var searchMatchedCreators: [CreatorProfile] {
        guard !localSearchText.isEmpty else { return [] }
        return sortedCreators.filter {
            $0.name.localizedCaseInsensitiveContains(localSearchText)
        }
    }

    private var searchMatchedPlaylists: [PlaylistItem] {
        guard !localSearchText.isEmpty else { return [] }
        return playlists.filter {
            $0.name.localizedCaseInsensitiveContains(localSearchText)
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                if !localSearchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    localSearchResultsView
                } else {
                    homeContent
                }
            }
            .background(ReEXTheme.background.ignoresSafeArea())
            .navigationTitle("Re:EX")
            .searchable(text: $localSearchText, prompt: "ライブラリ内の曲・作者・プレイリストを検索")
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        preferences.offlineModeEnabled.toggle()
                        ReEXToastManager.shared.show(
                            preferences.offlineModeEnabled ? "オフラインモード ON（ローカルのみ）" : "オンラインモード ON",
                            icon: preferences.offlineModeEnabled ? "wifi.slash" : "wifi"
                        )
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: preferences.offlineModeEnabled ? "wifi.slash" : "wifi")
                                .font(.caption.weight(.bold))
                            Text(preferences.offlineModeEnabled ? "オフライン" : "オンライン")
                                .font(.caption2.weight(.bold))
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(preferences.offlineModeEnabled ? ReEXTheme.warning.opacity(0.22) : ReEXTheme.accent.opacity(0.2))
                        .foregroundStyle(preferences.offlineModeEnabled ? ReEXTheme.warning : ReEXTheme.accent)
                        .clipShape(Capsule())
                    }
                    .accessibilityLabel("オンライン・オフライン切替")

                    Button {
                        router.showStatsSheet = true
                    } label: {
                        Image(systemName: "chart.bar.xaxis")
                            .foregroundStyle(.white)
                    }
                    .accessibilityLabel("統計")

                    Button {
                        router.showSettingsSheet = true
                    } label: {
                        Image(systemName: "gearshape.fill")
                            .foregroundStyle(.white)
                    }
                    .accessibilityLabel("設定")
                }
            }
            .navigationDestination(for: CreatorProfile.self) { creator in
                CreatorDetailView(creator: creator)
            }
            .navigationDestination(for: PlaylistItem.self) { pl in
                PlaylistDetailView(playlist: pl)
            }
            .navigationDestination(for: FolderItem.self) { folder in
                FolderDetailView(folder: folder)
            }
        }
    }

    private var homeContent: some View {
        let map = playlists.isEmpty ? [:] : buildTrackMap()
        let recentQueue = Array(visibleRecentPlayed)
        let addedQueue = Array(visibleRecentlyAdded)
        let topQueue = Array(visibleTopTracks)

        return LazyVStack(alignment: .leading, spacing: 24) {
            if preferences.offlineModeEnabled {
                HStack(spacing: 8) {
                    Image(systemName: "airplane.circle.fill")
                        .foregroundStyle(ReEXTheme.accent)
                    Text("オフラインモード中（ローカルライブラリのみ表示）")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                    Spacer()
                    Button("解除") {
                        preferences.offlineModeEnabled = false
                    }
                    .font(.caption.weight(.bold))
                    .foregroundStyle(ReEXTheme.accent)
                }
                .padding(10)
                .background(ReEXTheme.surface)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .padding(.horizontal)
            }

            heroHeader

            if !favoriteTracks.isEmpty {
                favoritesBanner
            }

            if !sortedCreators.isEmpty {
                sectionHeader("アーティスト / チャンネル")
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 16) {
                        ForEach(sortedCreators.prefix(14)) { creator in
                            NavigationLink(value: creator) {
                                VStack(spacing: 6) {
                                    CreatorAvatarView(creator: creator, size: 74)
                                        .overlay(
                                            Circle()
                                                .stroke(creator.isFollowed ? ReEXTheme.accent : Color.white.opacity(0.12), lineWidth: creator.isFollowed ? 2 : 1)
                                        )
                                    Text(creator.name)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.white)
                                        .lineLimit(1)
                                }
                                .frame(width: 82)
                            }
                        }
                    }
                    .padding(.horizontal)
                }
            }

            if !recentQueue.isEmpty {
                sectionHeader("最近再生したトラック")
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 14) {
                        ForEach(recentQueue.prefix(12)) { track in
                            trackCard(track: track, queue: recentQueue)
                        }
                    }
                    .padding(.horizontal)
                }
            }

            if !playlists.isEmpty {
                sectionHeader("マイプレイリスト")
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 12) {
                        ForEach(playlists.prefix(10)) { pl in
                            let urls = mosaicURLs(for: pl, map: map)
                            NavigationLink(value: pl) {
                                VStack(alignment: .leading, spacing: 6) {
                                    PlaylistArtworkMosaicView(artworkURLs: urls, cornerRadius: 12)
                                        .frame(width: 128, height: 128)
                                    Text(pl.name)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.white)
                                        .lineLimit(1)
                                    Text("\(pl.trackUIDs.count)曲")
                                        .font(.caption)
                                        .foregroundStyle(ReEXTheme.textSecondary)
                                }
                                .frame(width: 128)
                            }
                        }
                    }
                    .padding(.horizontal)
                }
            }

            if !addedQueue.isEmpty {
                sectionHeader("最近追加したトラック")
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 14) {
                        ForEach(addedQueue.prefix(12)) { track in
                            trackCard(track: track, queue: addedQueue)
                        }
                    }
                    .padding(.horizontal)
                }
            }

            if !folders.isEmpty {
                sectionHeader("フォルダ")
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                    ForEach(folders.prefix(6)) { folder in
                        NavigationLink(value: folder) {
                            HStack(spacing: 10) {
                                Image(systemName: folder.isLocked ? "lock.fill" : folder.iconName)
                                    .foregroundStyle(folder.isLocked ? ReEXTheme.warning : Color(hex: folder.colorHex))
                                Text(folder.name)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                Spacer()
                            }
                            .padding(12)
                            .background(ReEXTheme.surface)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                    }
                }
                .padding(.horizontal)
            }

            if !topQueue.isEmpty {
                sectionHeader("よく聴く曲")
                VStack(spacing: 8) {
                    ForEach(topQueue.prefix(6)) { track in
                        HStack(spacing: 12) {
                            ArtworkThumbnailView(url: track.activeArtworkURL, cornerRadius: 8)
                                .frame(width: 50, height: 50)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(track.title)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                Text("\(track.artist) • \(track.playCount)回再生")
                                    .font(.caption)
                                    .foregroundStyle(ReEXTheme.textSecondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            if track.isFavorite {
                                Image(systemName: "heart.fill")
                                    .font(.caption)
                                    .foregroundStyle(ReEXTheme.accent)
                            }
                            Image(systemName: "play.circle.fill")
                                .font(.title2)
                                .foregroundStyle(ReEXTheme.accent)
                        }
                        .padding(10)
                        .background(ReEXTheme.surface)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .onTapGesture {
                            player.play(track: track, in: topQueue)
                        }
                    }
                }
                .padding(.horizontal)
            }
        }
        .padding(.bottom, 120)
    }

    private var localSearchResultsView: some View {
        let map = searchMatchedPlaylists.isEmpty ? [:] : buildTrackMap()
        return VStack(alignment: .leading, spacing: 20) {
            if !searchMatchedCreators.isEmpty {
                sectionHeader("アーティスト / チャンネル")
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 14) {
                        ForEach(searchMatchedCreators) { creator in
                            NavigationLink(value: creator) {
                                VStack(spacing: 6) {
                                    CreatorAvatarView(creator: creator, size: 64)
                                    Text(creator.name)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.white)
                                        .lineLimit(1)
                                }
                                .frame(width: 76)
                            }
                        }
                    }
                    .padding(.horizontal)
                }
            }

            if !searchMatchedPlaylists.isEmpty {
                sectionHeader("プレイリスト")
                VStack(spacing: 8) {
                    ForEach(searchMatchedPlaylists) { pl in
                        let urls = mosaicURLs(for: pl, map: map)
                        NavigationLink(value: pl) {
                            HStack(spacing: 12) {
                                PlaylistArtworkMosaicView(artworkURLs: urls, cornerRadius: 8)
                                    .frame(width: 46, height: 46)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(pl.name).font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                                    Text("\(pl.trackUIDs.count)曲").font(.caption).foregroundStyle(ReEXTheme.textSecondary)
                                }
                                Spacer()
                            }
                            .padding(10)
                            .background(ReEXTheme.surface)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                        }
                    }
                }
                .padding(.horizontal)
            }

            if !searchMatchedTracks.isEmpty {
                sectionHeader("ライブラリ内の曲・動画 (\(searchMatchedTracks.count))")
                VStack(spacing: 8) {
                    ForEach(searchMatchedTracks) { track in
                        HStack(spacing: 12) {
                            ArtworkThumbnailView(
                                url: track.activeArtworkURL,
                                cornerRadius: 8,
                                fallbackIcon: track.isVideo ? "play.rectangle.fill" : "music.note"
                            )
                            .frame(width: 48, height: 48)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(track.title)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                Text("\(track.artist) • \(track.formatLabel)")
                                    .font(.caption)
                                    .foregroundStyle(ReEXTheme.textSecondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Image(systemName: "play.circle.fill")
                                .font(.title3)
                                .foregroundStyle(ReEXTheme.accent)
                        }
                        .padding(10)
                        .background(ReEXTheme.surface)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .contentShape(Rectangle())
                        .onTapGesture {
                            player.play(track: track, in: searchMatchedTracks)
                        }
                    }
                }
                .padding(.horizontal)
            }

            if searchMatchedTracks.isEmpty && searchMatchedCreators.isEmpty && searchMatchedPlaylists.isEmpty {
                VStack(spacing: 12) {
                    Text("ライブラリ内に一致する項目がありません")
                        .font(.subheadline)
                        .foregroundStyle(ReEXTheme.textSecondary)
                    Button {
                        router.selectedTab = .search
                    } label: {
                        Label("検索タブでオンライン検索する", systemImage: "magnifyingglass")
                            .font(.subheadline.weight(.bold))
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .background(ReEXTheme.accentGradient)
                            .foregroundStyle(.black)
                            .clipShape(Capsule())
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 40)
            }
        }
        .padding(.bottom, 120)
    }

    private func trackCard(track: MediaItem, queue: [MediaItem]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ArtworkThumbnailView(
                url: track.activeArtworkURL,
                cornerRadius: 12,
                fallbackIcon: track.isVideo ? "play.rectangle.fill" : "music.note"
            )
            .frame(width: 136, height: 136)
            Text(track.title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
            Text(track.artist)
                .font(.caption)
                .foregroundStyle(ReEXTheme.textSecondary)
                .lineLimit(1)
        }
        .frame(width: 136)
        .onTapGesture {
            player.play(track: track, in: queue)
        }
    }

    private var heroHeader: some View {
        HStack(spacing: 10) {
            Button {
                player.playShuffled(list: Array(recentlyAdded))
            } label: {
                Label("全曲シャッフル", systemImage: "shuffle")
                    .font(.subheadline.weight(.bold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(ReEXTheme.accentGradient)
                    .foregroundStyle(.black)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .disabled(recentlyAdded.isEmpty)

            Button {
                router.selectedTab = .search
            } label: {
                Label("オンライン検索", systemImage: "magnifyingglass")
                    .font(.subheadline.weight(.bold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(ReEXTheme.surfaceElevated)
                    .foregroundStyle(.white)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }
        .padding(.horizontal)
        .padding(.top, 6)
    }

    private var favoritesBanner: some View {
        Button {
            player.playShuffled(list: favoriteTracks)
        } label: {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(ReEXTheme.accentGradient)
                        .frame(width: 46, height: 46)
                    Image(systemName: "heart.fill")
                        .font(.title3)
                        .foregroundStyle(.black)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("お気に入りミックス")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.white)
                    Text("\(favoriteTracks.count)曲をシャッフル再生")
                        .font(.caption)
                        .foregroundStyle(ReEXTheme.textSecondary)
                }
                Spacer()
                Image(systemName: "play.fill")
                    .foregroundStyle(ReEXTheme.accent)
            }
            .padding(12)
            .background(ReEXTheme.surface)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .padding(.horizontal)
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.title3.weight(.bold))
            .foregroundStyle(.white)
            .padding(.horizontal)
    }
}
