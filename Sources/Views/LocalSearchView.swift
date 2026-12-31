// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import SwiftUI
import SwiftData

/// Clean local library search hub across tracks, creators, playlists, and folders.
struct LocalSearchView: View {
    @EnvironmentObject private var player: PlayerManager
    @EnvironmentObject private var router: AppRouter
    @EnvironmentObject private var downloadManager: DownloadManager

    @Query(sort: \MediaItem.addedAt, order: .reverse) private var allMedia: [MediaItem]
    @Query(sort: \CreatorProfile.name) private var allCreators: [CreatorProfile]
    @Query(sort: \PlaylistItem.name) private var allPlaylists: [PlaylistItem]
    @Query(sort: \FolderItem.name) private var allFolders: [FolderItem]

    @State private var query = ""
    @State private var selectedCreator: CreatorProfile? = nil

    private var activeMedia: [MediaItem] {
        allMedia.filter { !$0.isInTrash }
    }

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var matchingTracks: [MediaItem] {
        guard !trimmedQuery.isEmpty else { return Array(activeMedia.prefix(20)) }
        return activeMedia.filter {
            $0.title.localizedCaseInsensitiveContains(trimmedQuery) ||
            $0.artist.localizedCaseInsensitiveContains(trimmedQuery) ||
            $0.album.localizedCaseInsensitiveContains(trimmedQuery)
        }
    }

    private var matchingCreators: [CreatorProfile] {
        guard !trimmedQuery.isEmpty else { return [] }
        return allCreators.filter {
            $0.name.localizedCaseInsensitiveContains(trimmedQuery)
        }
    }

    private var matchingPlaylists: [PlaylistItem] {
        guard !trimmedQuery.isEmpty else { return [] }
        return allPlaylists.filter {
            $0.name.localizedCaseInsensitiveContains(trimmedQuery)
        }
    }

    private var matchingFolders: [FolderItem] {
        guard !trimmedQuery.isEmpty else { return [] }
        return allFolders.filter {
            $0.name.localizedCaseInsensitiveContains(trimmedQuery)
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if trimmedQuery.isEmpty {
                        HStack {
                            Text("最近追加したメディア")
                                .font(.headline.weight(.bold))
                                .foregroundStyle(.white)
                            Spacer()
                            Text("\(activeMedia.count) 件")
                                .font(.caption)
                                .foregroundStyle(ReEXTheme.textSecondary)
                        }
                    }

                    if !matchingCreators.isEmpty {
                        sectionHeader("作者・アーティスト (\(matchingCreators.count))")
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 12) {
                                ForEach(matchingCreators) { creator in
                                    Button {
                                        selectedCreator = creator
                                    } label: {
                                        VStack(spacing: 6) {
                                            ArtworkThumbnailView(
                                                imagePath: creator.avatarFileURL?.path,
                                                remoteURL: nil,
                                                fallbackIcon: "person.fill",
                                                size: 62,
                                                cornerRadius: 31
                                            )
                                            Text(creator.name)
                                                .font(.caption.weight(.semibold))
                                                .foregroundStyle(.white)
                                                .lineLimit(1)
                                                .frame(width: 72)
                                        }
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }

                    if !matchingPlaylists.isEmpty {
                        sectionHeader("プレイリスト (\(matchingPlaylists.count))")
                        ForEach(matchingPlaylists) { pl in
                            HStack(spacing: 10) {
                                Image(systemName: "music.note.list")
                                    .foregroundStyle(ReEXTheme.accent)
                                Text(pl.name)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.white)
                                Spacer()
                                Text("\(pl.trackIDs.count)曲")
                                    .font(.caption)
                                    .foregroundStyle(ReEXTheme.textSecondary)
                            }
                            .padding(10)
                            .background(ReEXTheme.surface)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                        }
                    }

                    if !matchingFolders.isEmpty {
                        sectionHeader("フォルダ (\(matchingFolders.count))")
                        ForEach(matchingFolders) { folder in
                            HStack(spacing: 10) {
                                Image(systemName: "folder.fill")
                                    .foregroundStyle(ReEXTheme.accent)
                                Text(folder.name)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.white)
                                Spacer()
                            }
                            .padding(10)
                            .background(ReEXTheme.surface)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                        }
                    }

                    if !trimmedQuery.isEmpty {
                        sectionHeader("トラック (\(matchingTracks.count))")
                    }

                    if matchingTracks.isEmpty {
                        VStack(spacing: 10) {
                            Image(systemName: "magnifyingglass")
                                .font(.largeTitle)
                                .foregroundStyle(ReEXTheme.textSecondary)
                            Text(trimmedQuery.isEmpty ? "まだメディアがありません" : "一致する項目が見つかりません")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                            Button {
                                router.showDownloadSheet = true
                            } label: {
                                Label("URL / ファイルから追加", systemImage: "plus.circle.fill")
                                    .font(.caption.weight(.bold))
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 8)
                                    .background(ReEXTheme.accentGradient)
                                    .foregroundStyle(.white)
                                    .clipShape(Capsule())
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 40)
                    } else {
                        ForEach(matchingTracks) { track in
                            Button {
                                player.play(track: track, in: matchingTracks)
                            } label: {
                                HStack(spacing: 12) {
                                    ArtworkThumbnailView(
                                        imagePath: track.artworkFileURL?.path,
                                        remoteURL: nil,
                                        fallbackIcon: track.isVideo ? "play.rectangle.fill" : "music.note",
                                        size: 48,
                                        cornerRadius: 8
                                    )
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(track.title)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(player.currentTrack?.id == track.id ? ReEXTheme.accent : .white)
                                            .lineLimit(1)
                                        Text(track.artist)
                                            .font(.caption)
                                            .foregroundStyle(ReEXTheme.textSecondary)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    if track.isVideo {
                                        Text("VIDEO")
                                            .font(.system(size: 9, weight: .bold))
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(ReEXTheme.accent.opacity(0.2))
                                            .foregroundStyle(ReEXTheme.accent)
                                            .clipShape(Capsule())
                                    }
                                }
                                .padding(.vertical, 4)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.top, 10)
                .padding(.bottom, 120)
            }
            .background(ReEXTheme.background.ignoresSafeArea())
            .navigationTitle("検索")
            .searchable(text: $query, prompt: "曲名・作者・アルバム・フォルダを検索")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        router.showDownloadSheet = true
                    } label: {
                        Image(systemName: "arrow.down.circle")
                            .foregroundStyle(ReEXTheme.accent)
                    }
                }
            }
            .sheet(item: $selectedCreator) { creator in
                CreatorDetailView(creator: creator)
                    .environmentObject(player)
                    .environmentObject(router)
            }
        }
    }

    private func sectionHeader(_ text: String) -> some View {
        Text(text)
            .font(.caption.weight(.bold))
            .foregroundStyle(ReEXTheme.accent)
            .padding(.top, 4)
    }
}
