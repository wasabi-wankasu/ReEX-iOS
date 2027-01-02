// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import SwiftUI
import SwiftData
import UniformTypeIdentifiers
import AVFoundation
import LocalAuthentication

struct LibraryView: View {
    enum Segment: String, CaseIterable {
        case tracks = "トラック"
        case playlists = "プレイリスト"
        case folders = "フォルダ"
        case creators = "作者 (UID)"
    }

    enum MediaKindFilter: String, CaseIterable {
        case all = "全種類"
        case audioOnly = "音楽"
        case videoOnly = "動画"
    }

    enum TrackSortOrder: String, CaseIterable {
        case addedNewest = "追加が新しい順"
        case titleAsc = "曲名順 (A-Z)"
        case artistAsc = "アーティスト順"
        case mostPlayed = "再生回数が多い順"
    }

    @Environment(\.modelContext) private var modelContext
    @EnvironmentObject private var player: PlayerManager
    @EnvironmentObject private var router: AppRouter
    @EnvironmentObject private var downloadManager: DownloadManager

    @Query(sort: \MediaItem.addedAt, order: .reverse) private var tracks: [MediaItem]
    @Query(sort: \PlaylistItem.updatedAt, order: .reverse) private var playlists: [PlaylistItem]
    @Query(sort: \FolderItem.createdAt, order: .reverse) private var folders: [FolderItem]
    @Query(sort: \CreatorProfile.name) private var creators: [CreatorProfile]

    @State private var segment: Segment = .tracks
    @State private var mediaKindFilter: MediaKindFilter = .all
    @State private var sortOrder: TrackSortOrder = .addedNewest
    @State private var favoritesOnly = false
    @State private var searchText = ""
    @State private var showNewPlaylistAlert = false
    @State private var showNewFolderAlert = false
    @State private var folderToRename: FolderItem? = nil
    @State private var renameFolderText = ""
    @State private var showLocalFileImporter = false
    @State private var showTrashSheet = false
    @State private var newItemName = ""
    @State private var editingTrack: MediaItem?
    @Namespace private var segmentNS
    @State private var trackToLinkCreator: MediaItem?
    @State private var trackToAddToPlaylist: MediaItem?
    @State private var trackToMoveFolder: MediaItem?
    @State private var visitedSegments: Set<Segment> = [.tracks]
    @State private var selectedSmartPlaylist: SmartAutoPlaylistKind?

    private var activeTracks: [MediaItem] {
        tracks.filter { !$0.isInTrash }
    }

    private var trashedTracks: [MediaItem] {
        tracks
            .filter { $0.isInTrash }
            .sorted { ($0.deletedAt ?? .distantPast) > ($1.deletedAt ?? .distantPast) }
    }

    private var lockedFolderUIDs: Set<String> {
        Set(folders.filter { $0.isLocked }.map { $0.uid })
    }

    private func smartPlaylistTracks(for kind: SmartAutoPlaylistKind) -> [MediaItem] {
        let locked = lockedFolderUIDs
        let unlocked = activeTracks.filter { track in
            if let fid = track.folderUID, locked.contains(fid) { return false }
            return true
        }
        switch kind {
        case .mostPlayed:
            return Array(
                unlocked
                    .filter { $0.playCount > 0 }
                    .sorted { lhs, rhs in
                        if lhs.playCount != rhs.playCount { return lhs.playCount > rhs.playCount }
                        return (lhs.lastPlayedAt ?? .distantPast) > (rhs.lastPlayedAt ?? .distantPast)
                    }
                    .prefix(25)
            )
        case .recentlyAdded:
            return Array(unlocked.prefix(30))
        case .favorites:
            return unlocked.filter { $0.isFavorite }
        }
    }

    private func buildTrackMap() -> [String: MediaItem] {
        Dictionary(activeTracks.map { ($0.uid, $0) }, uniquingKeysWith: { first, _ in first })
    }

    private func buildFolderTrackCounts() -> [String: Int] {
        var counts: [String: Int] = [:]
        for t in activeTracks {
            if let fid = t.folderUID { counts[fid, default: 0] += 1 }
        }
        return counts
    }

    private func buildCreatorTrackCounts() -> [String: Int] {
        var counts: [String: Int] = [:]
        for t in activeTracks {
            if let cid = t.creatorUID { counts[cid, default: 0] += 1 }
        }
        return counts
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

    var filteredTracks: [MediaItem] {
        let locked = lockedFolderUIDs
        let isSearching = !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        // Tracks moved to a folder disappear from the main Tracks list;
        // when searching, non-locked folder tracks remain searchable while locked folders stay hidden.
        var result = activeTracks.filter { track in
            if let fid = track.folderUID {
                if locked.contains(fid) { return false }
                return isSearching
            }
            return true
        }
        if favoritesOnly {
            result = result.filter { $0.isFavorite }
        }
        switch mediaKindFilter {
        case .all: break
        case .audioOnly: result = result.filter { !$0.isVideo }
        case .videoOnly: result = result.filter { $0.isVideo }
        }
        if isSearching {
            result = result.filter {
                $0.title.localizedCaseInsensitiveContains(searchText) ||
                $0.artist.localizedCaseInsensitiveContains(searchText) ||
                $0.uid.localizedCaseInsensitiveContains(searchText)
            }
        }
        switch sortOrder {
        case .addedNewest:
            return result
        case .titleAsc:
            return result.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        case .artistAsc:
            return result.sorted { $0.artist.localizedCaseInsensitiveCompare($1.artist) == .orderedAscending }
        case .mostPlayed:
            return result.sorted { $0.playCount > $1.playCount }
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // Docked full-width segment bar: animate ONLY the pill, never the list swap!
                HStack(spacing: 4) {
                    ForEach(Segment.allCases, id: \.self) { seg in
                        Button {
                            visitedSegments.insert(seg)
                            segment = seg
                        } label: {
                            ZStack {
                                if segment == seg {
                                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                                        .fill(ReEXTheme.accent)
                                        .matchedGeometryEffect(id: "libSegPill", in: segmentNS)
                                }
                                Text(seg.rawValue)
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(segment == seg ? .black : .white.opacity(0.85))
                            }
                            .frame(maxWidth: .infinity)
                            .frame(height: 36)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .animation(.easeOut(duration: 0.16), value: segment)
                .padding(4)
                .background(ReEXTheme.surface)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .padding(.horizontal, 10)
                .padding(.top, 4)
                .padding(.bottom, 8)
                .background(ReEXTheme.background)

                // Persistent ZStack keeps each visited segment alive -> 1-frame instant switching & preserved scroll position!
                ZStack {
                    if visitedSegments.contains(.tracks) {
                        tracksScrollView
                            .opacity(segment == .tracks ? 1 : 0)
                            .allowsHitTesting(segment == .tracks)
                            .zIndex(segment == .tracks ? 1 : 0)
                    }
                    if visitedSegments.contains(.playlists) {
                        playlistsScrollView
                            .opacity(segment == .playlists ? 1 : 0)
                            .allowsHitTesting(segment == .playlists)
                            .zIndex(segment == .playlists ? 1 : 0)
                    }
                    if visitedSegments.contains(.folders) {
                        foldersScrollView
                            .opacity(segment == .folders ? 1 : 0)
                            .allowsHitTesting(segment == .folders)
                            .zIndex(segment == .folders ? 1 : 0)
                    }
                    if visitedSegments.contains(.creators) {
                        creatorsScrollView
                            .opacity(segment == .creators ? 1 : 0)
                            .allowsHitTesting(segment == .creators)
                            .zIndex(segment == .creators ? 1 : 0)
                    }
                }
                .transaction { $0.animation = nil }
            }
            .background(ReEXTheme.background.ignoresSafeArea())
            .navigationTitle("ライブラリ")
            .searchable(text: $searchText, prompt: "曲名・作者・UIDで検索")
            .navigationDestination(for: PlaylistItem.self) { pl in
                PlaylistDetailView(playlist: pl)
            }
            .navigationDestination(for: FolderItem.self) { fl in
                FolderDetailView(folder: fl)
            }
            .navigationDestination(for: CreatorProfile.self) { creator in
                CreatorDetailView(creator: creator)
            }
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        showTrashSheet = true
                    } label: {
                        ZStack(alignment: .topTrailing) {
                            Image(systemName: "trash")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(trashedTracks.isEmpty ? ReEXTheme.textSecondary : .white)
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                            if !trashedTracks.isEmpty {
                                Text("\(trashedTracks.count)")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Color.red)
                                    .clipShape(Capsule())
                                    .offset(x: -2, y: 4)
                            }
                        }
                    }
                    .accessibilityLabel("ゴミ箱")

                    Menu {
                        Button {
                            router.showDownloadSheet = true
                        } label: {
                            Label(
                                downloadManager.activeJobCount > 0
                                    ? "URLから取得 / キュー (\(downloadManager.activeJobCount)件進行中)"
                                    : "URLから取得 / キュー",
                                systemImage: "arrow.down.circle.fill"
                            )
                        }
                        Divider()
                        Button {
                            newItemName = ""
                            showNewPlaylistAlert = true
                        } label: {
                            Label("新規プレイリスト", systemImage: "music.note.list")
                        }
                        Button {
                            newItemName = ""
                            showNewFolderAlert = true
                        } label: {
                            Label("新規フォルダ (システム同化)", systemImage: "folder.badge.plus")
                        }
                        Divider()
                        Button {
                            showLocalFileImporter = true
                        } label: {
                            Label("ローカル音声/動画をインポート", systemImage: "square.and.arrow.down")
                        }
                        Divider()
                        Button {
                            showTrashSheet = true
                        } label: {
                            Label("ゴミ箱 (\(trashedTracks.count))", systemImage: "trash")
                        }
                    } label: {
                        ZStack(alignment: .topTrailing) {
                            Image(systemName: "plus.circle.fill")
                                .font(.title3)
                                .foregroundStyle(ReEXTheme.accent)
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                            if downloadManager.activeJobCount > 0 {
                                Text("\(downloadManager.activeJobCount)")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(.black)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(ReEXTheme.accent)
                                    .clipShape(Capsule())
                                    .offset(x: -2, y: 4)
                            }
                        }
                    }
                }
            }
            .fileImporter(
                isPresented: $showLocalFileImporter,
                allowedContentTypes: [.audio, .movie, .mpeg4Movie, .mp3],
                allowsMultipleSelection: true
            ) { result in
                if case .success(let urls) = result {
                    importLocalMediaFiles(urls)
                }
            }
            .sheet(isPresented: $showTrashSheet) {
                ReEXTrashSheet(trashedTracks: trashedTracks)
            }
            .sheet(item: $trackToLinkCreator) { track in
                CreatorLinkSheet(track: track)
            }
            .sheet(item: $editingTrack) { track in
                TrackMetadataEditSheet(track: track)
                    .presentationDetents([.medium])
            }
            .sheet(item: $trackToAddToPlaylist) { track in
                TrackPlaylistPickerSheet(track: track, playlists: playlists)
                    .presentationDetents([.medium, .large])
            }
            .sheet(item: $trackToMoveFolder) { track in
                TrackFolderPickerSheet(track: track, folders: folders)
                    .presentationDetents([.medium])
            }
            .sheet(item: $selectedSmartPlaylist) { kind in
                SmartPlaylistDetailSheet(kind: kind, tracks: smartPlaylistTracks(for: kind))
            }
            .alert("新規プレイリスト", isPresented: $showNewPlaylistAlert) {
                TextField("プレイリスト名", text: $newItemName)
                Button("作成") {
                    guard !newItemName.trimmingCharacters(in: .whitespaces).isEmpty else { return }
                    modelContext.insert(PlaylistItem(name: newItemName))
                    try? modelContext.save()
                }
                Button("キャンセル", role: .cancel) {}
            }
            .alert("新規フォルダ", isPresented: $showNewFolderAlert) {
                TextField("フォルダ名", text: $newItemName)
                Button("作成") {
                    let trimmed = newItemName.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return }
                    let created = DataFolderService.shared.createFolder(name: trimmed, context: modelContext)
                    ReEXToastManager.shared.show("フォルダ「\(created.name)」を作成しました", icon: "folder.badge.plus")
                }
                Button("キャンセル", role: .cancel) {}
            }
            .alert(
                "フォルダ名を変更",
                isPresented: Binding(
                    get: { folderToRename != nil },
                    set: { if !$0 { folderToRename = nil } }
                )
            ) {
                TextField("新しいフォルダ名", text: $renameFolderText)
                Button("変更") {
                    if let target = folderToRename {
                        DataFolderService.shared.renameFolder(target, to: renameFolderText, context: modelContext)
                        ReEXToastManager.shared.show("フォルダ名を「\(target.name)」へ変更しました", icon: "folder")
                    }
                    folderToRename = nil
                }
                Button("キャンセル", role: .cancel) { folderToRename = nil }
            }
        }
    }

    // MARK: - Full-Width Edge-to-Edge Tracks View (Zero List Gesture Conflicts!)
    private var tracksScrollView: some View {
        let items = filteredTracks
        return ScrollView {
            LazyVStack(spacing: 0) {
                // Quick Play + Shuffle + Filter Controls
                VStack(spacing: 10) {
                    HStack(spacing: 8) {
                        Button {
                            if let first = items.first {
                                player.play(track: first, in: items)
                            }
                        } label: {
                            Label("再生", systemImage: "play.fill")
                                .font(.subheadline.weight(.bold))
                                .frame(maxWidth: .infinity)
                                .frame(height: 44)
                                .background(ReEXTheme.accentGradient)
                                .foregroundStyle(.black)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(items.isEmpty)

                        Button {
                            player.playShuffled(list: items)
                        } label: {
                            Label("シャッフル", systemImage: "shuffle")
                                .font(.subheadline.weight(.bold))
                                .frame(maxWidth: .infinity)
                                .frame(height: 44)
                                .background(ReEXTheme.surfaceElevated)
                                .foregroundStyle(.white)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(items.isEmpty)
                    }
                    .padding(.horizontal, 10)

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(MediaKindFilter.allCases, id: \.self) { kind in
                                Button {
                                    mediaKindFilter = kind
                                } label: {
                                    Text(kind.rawValue)
                                        .font(.caption.weight(.bold))
                                        .padding(.horizontal, 14)
                                        .frame(height: 36)
                                        .background(mediaKindFilter == kind ? ReEXTheme.accent : ReEXTheme.surfaceElevated)
                                        .foregroundStyle(mediaKindFilter == kind ? .black : .white)
                                        .clipShape(Capsule())
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }

                            Button {
                                favoritesOnly.toggle()
                            } label: {
                                Label("お気に入り", systemImage: favoritesOnly ? "heart.fill" : "heart")
                                    .font(.caption.weight(.bold))
                                    .padding(.horizontal, 14)
                                    .frame(height: 36)
                                    .background(favoritesOnly ? ReEXTheme.accent : ReEXTheme.surfaceElevated)
                                    .foregroundStyle(favoritesOnly ? .black : .white)
                                    .clipShape(Capsule())
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            Menu {
                                ForEach(TrackSortOrder.allCases, id: \.self) { order in
                                    Button {
                                        sortOrder = order
                                    } label: {
                                        HStack {
                                            Text(order.rawValue)
                                            if sortOrder == order {
                                                Image(systemName: "checkmark")
                                            }
                                        }
                                    }
                                }
                            } label: {
                                Label(sortOrder.rawValue, systemImage: "arrow.up.arrow.down")
                                    .font(.caption.weight(.bold))
                                    .padding(.horizontal, 14)
                                    .frame(height: 36)
                                    .background(ReEXTheme.surfaceElevated)
                                    .foregroundStyle(ReEXTheme.accent)
                                    .clipShape(Capsule())
                                    .contentShape(Rectangle())
                            }
                        }
                        .padding(.horizontal, 10)
                    }
                }
                .padding(.top, 4)
                .padding(.bottom, 10)

                if !activeTracks.isEmpty && searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    smartPlaylistsStrip
                        .padding(.bottom, 12)
                }

                HStack {
                    Text("トラック (\(items.count))")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(ReEXTheme.textSecondary)
                    Spacer()
                    Text("右スワイプ: 次に再生 / 左スワイプ: 操作")
                        .font(.caption2)
                        .foregroundStyle(ReEXTheme.textSecondary.opacity(0.75))
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 6)

                if items.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "music.note.list")
                            .font(.largeTitle)
                            .foregroundStyle(ReEXTheme.textSecondary.opacity(0.5))
                        Text("該当するトラックがありません")
                            .font(.subheadline)
                            .foregroundStyle(ReEXTheme.textSecondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 60)
                } else {
                    ForEach(items) { track in
                        ReEXSwipeTrackRow(
                            isFavorite: track.isFavorite,
                            onTap: {
                                player.play(track: track, in: items)
                            },
                            onPlayNext: {
                                player.enqueueNext(track)
                                ReEXToastManager.shared.show("「\(track.title)」を次に再生へ追加しました", icon: "text.insert")
                            },
                            onToggleFavorite: {
                                track.isFavorite.toggle()
                                try? modelContext.save()
                            },
                            onDelete: {
                                LibraryMaintenanceService.shared.moveToTrash(track, context: modelContext)
                                ReEXToastManager.shared.show("「\(track.title)」をゴミ箱へ移動しました（30日間保持）", icon: "trash")
                            }
                        ) {
                            HStack(spacing: 12) {
                                ArtworkThumbnailView(
                                    url: track.activeArtworkURL,
                                    cornerRadius: 8,
                                    fallbackIcon: track.isVideo ? "play.rectangle.fill" : "music.note",
                                    maxPixelSize: 140
                                )
                                .frame(width: 52, height: 52)

                                VStack(alignment: .leading, spacing: 3) {
                                    Text(track.title)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.white)
                                        .lineLimit(1)
                                    HStack(spacing: 6) {
                                        Text(track.artist)
                                            .font(.caption)
                                            .foregroundStyle(ReEXTheme.textSecondary)
                                            .lineLimit(1)
                                        Text(track.formatLabel)
                                            .font(.caption2.weight(.bold))
                                            .foregroundStyle(ReEXTheme.accent)
                                            .lineLimit(1)
                                    }
                                }
                                Spacer(minLength: 4)

                                Button {
                                    track.isFavorite.toggle()
                                    try? modelContext.save()
                                } label: {
                                    Image(systemName: track.isFavorite ? "heart.fill" : "heart")
                                        .font(.body)
                                        .foregroundStyle(track.isFavorite ? ReEXTheme.accent : ReEXTheme.textSecondary)
                                        .frame(width: 44, height: 44)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                Menu {
                                    Button { player.enqueueNext(track) } label: {
                                        Label("次に再生", systemImage: "text.insert")
                                    }
                                    Button { editingTrack = track } label: {
                                        Label("曲名・アーティスト名を編集", systemImage: "pencil")
                                    }
                                    Button { trackToLinkCreator = track } label: {
                                        Label("作者を紐付け", systemImage: "person.crop.circle.badge.plus")
                                    }
                                    if !playlists.isEmpty {
                                        Button { trackToAddToPlaylist = track } label: {
                                            Label("プレイリストに追加...", systemImage: "music.note.list")
                                        }
                                    }
                                    if !folders.isEmpty {
                                        Button { trackToMoveFolder = track } label: {
                                            Label("フォルダへ移動...", systemImage: "folder")
                                        }
                                    }
                                    Button(role: .destructive) {
                                        LibraryMaintenanceService.shared.moveToTrash(track, context: modelContext)
                                        ReEXToastManager.shared.show("「\(track.title)」をゴミ箱へ移動しました（30日間保持）", icon: "trash")
                                    } label: {
                                        Label("ゴミ箱へ移動", systemImage: "trash")
                                    }
                                } label: {
                                    Image(systemName: "ellipsis")
                                        .font(.body)
                                        .foregroundStyle(ReEXTheme.textSecondary)
                                        .frame(width: 44, height: 44)
                                        .contentShape(Rectangle())
                                }
                            }
                            .padding(.leading, 12)
                            .padding(.trailing, 4)
                            .padding(.vertical, 8)
                        }

                        Divider()
                            .overlay(Color.white.opacity(0.06))
                            .padding(.leading, 76)
                    }
                }
            }
            .padding(.bottom, 110)
        }
    }

    private var smartPlaylistsStrip: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("スマートプレイリスト")
                .font(.caption.weight(.bold))
                .foregroundStyle(ReEXTheme.textSecondary)
                .padding(.horizontal, 12)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(SmartAutoPlaylistKind.allCases) { kind in
                        let list = smartPlaylistTracks(for: kind)
                        Button {
                            selectedSmartPlaylist = kind
                        } label: {
                            HStack(spacing: 10) {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(kind.tintColor.opacity(0.22))
                                    Image(systemName: kind.icon)
                                        .font(.system(size: 16, weight: .bold))
                                        .foregroundStyle(kind.tintColor)
                                }
                                .frame(width: 38, height: 38)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(kind.title)
                                        .font(.caption.weight(.bold))
                                        .foregroundStyle(.white)
                                        .lineLimit(1)
                                    Text("\(list.count)曲")
                                        .font(.caption2)
                                        .foregroundStyle(ReEXTheme.textSecondary)
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(ReEXTheme.surface)
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .stroke(kind.tintColor.opacity(0.28), lineWidth: 1)
                            )
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10)
            }
        }
    }

    private var playlistsScrollView: some View {
        // Compute lookup dictionary ONCE outside ForEach (eliminates O(playlists * tracks^2) stutter!)
        let map = buildTrackMap()
        return ScrollView {
            LazyVStack(spacing: 0) {
                HStack {
                    Text("スマートプレイリスト（自動更新）")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(ReEXTheme.textSecondary)
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.top, 8)
                .padding(.bottom, 6)

                ForEach(SmartAutoPlaylistKind.allCases) { kind in
                    let list = smartPlaylistTracks(for: kind)
                    Button {
                        selectedSmartPlaylist = kind
                    } label: {
                        HStack(spacing: 12) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(kind.tintColor.opacity(0.22))
                                Image(systemName: kind.icon)
                                    .font(.title3.weight(.bold))
                                    .foregroundStyle(kind.tintColor)
                            }
                            .frame(width: 52, height: 52)

                            VStack(alignment: .leading, spacing: 3) {
                                Text(kind.title)
                                    .font(.headline)
                                    .foregroundStyle(.white)
                                Text("\(kind.subtitle) · \(list.count)曲")
                                    .font(.caption)
                                    .foregroundStyle(ReEXTheme.textSecondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundStyle(ReEXTheme.textSecondary)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    Divider()
                        .overlay(Color.white.opacity(0.06))
                        .padding(.leading, 76)
                }

                HStack {
                    Text("マイプレイリスト (\(playlists.count))")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(ReEXTheme.textSecondary)
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.top, 14)
                .padding(.bottom, 6)

                ForEach(playlists) { pl in
                    let urls = mosaicURLs(for: pl, map: map)
                    NavigationLink(value: pl) {
                        HStack(spacing: 12) {
                            PlaylistArtworkMosaicView(artworkURLs: urls, cornerRadius: 8)
                                .frame(width: 52, height: 52)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(pl.name)
                                    .font(.headline)
                                    .foregroundStyle(.white)
                                Text("\(pl.trackUIDs.count)曲")
                                    .font(.caption)
                                    .foregroundStyle(ReEXTheme.textSecondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundStyle(ReEXTheme.textSecondary)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button(role: .destructive) {
                            modelContext.delete(pl)
                            try? modelContext.save()
                        } label: {
                            Label("プレイリストを削除", systemImage: "trash")
                        }
                    }
                    Divider().overlay(Color.white.opacity(0.06)).padding(.leading, 76)
                }
            }
            .padding(.bottom, 110)
        }
    }

    private var foldersScrollView: some View {
        // Compute folder track counts ONCE outside ForEach
        let counts = buildFolderTrackCounts()
        return ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(folders) { fl in
                    NavigationLink(value: fl) {
                        HStack(spacing: 12) {
                            Image(systemName: fl.isLocked ? "lock.fill" : fl.iconName)
                                .font(.title2)
                                .foregroundStyle(fl.isLocked ? ReEXTheme.warning : Color(hex: fl.colorHex))
                                .frame(width: 48, height: 48)
                                .background(ReEXTheme.surfaceElevated)
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(fl.name)
                                        .font(.headline)
                                        .foregroundStyle(.white)
                                    if fl.isLocked {
                                        Text("非表示ロック")
                                            .font(.system(size: 10, weight: .bold))
                                            .foregroundStyle(ReEXTheme.warning)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(ReEXTheme.warning.opacity(0.18))
                                            .clipShape(Capsule())
                                    }
                                }
                                let count = counts[fl.uid] ?? 0
                                let folderByUID = Dictionary(folders.map { ($0.uid, $0) }, uniquingKeysWith: { f, _ in f })
                                let relPath = "\(AppPathConfig.shared.relativePath(for: .reexMedia))/\(DataFolderService.relativeFolderPath(for: fl, folderByUID: folderByUID))"
                                Text("\(count)アイテム • \(relPath)")
                                    .font(.caption2)
                                    .foregroundStyle(ReEXTheme.textSecondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundStyle(ReEXTheme.textSecondary)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button {
                            renameFolderText = fl.name
                            folderToRename = fl
                        } label: {
                            Label("フォルダ名を変更 (実フォルダ同期)", systemImage: "pencil")
                        }
                        Button {
                            fl.isLocked.toggle()
                            try? modelContext.save()
                            ReEXToastManager.shared.show(
                                fl.isLocked ? "「\(fl.name)」をロック（検索・ホームから非表示）" : "「\(fl.name)」のロックを解除しました",
                                icon: fl.isLocked ? "lock.fill" : "lock.open.fill"
                            )
                        } label: {
                            Label(fl.isLocked ? "ロックを解除" : "ロックして検索/ホームから隠す", systemImage: fl.isLocked ? "lock.open" : "lock.fill")
                        }
                        Button(role: .destructive) {
                            DataFolderService.shared.deleteFolder(fl, context: modelContext)
                            ReEXToastManager.shared.show("フォルダを削除し、中の曲をトラック一覧へ戻しました", icon: "folder.badge.minus")
                        } label: {
                            Label("フォルダを削除", systemImage: "trash")
                        }
                    }
                    Divider().overlay(Color.white.opacity(0.06)).padding(.leading, 72)
                }
            }
            .padding(.bottom, 110)
        }
    }

    private var creatorsScrollView: some View {
        // Compute creator track counts ONCE outside ForEach
        let counts = buildCreatorTrackCounts()
        return ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(creators) { creator in
                    NavigationLink(value: creator) {
                        HStack(spacing: 12) {
                            CreatorAvatarView(creator: creator, size: 48)
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(creator.name)
                                        .font(.headline)
                                        .foregroundStyle(.white)
                                    if creator.isFollowed {
                                        Image(systemName: "checkmark.seal.fill")
                                            .font(.caption)
                                            .foregroundStyle(ReEXTheme.accent)
                                    }
                                }
                                let count = counts[creator.uid] ?? 0
                                Text("\(count)曲保存済み")
                                    .font(.caption)
                                    .foregroundStyle(ReEXTheme.textSecondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundStyle(ReEXTheme.textSecondary)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    Divider().overlay(Color.white.opacity(0.06)).padding(.leading, 72)
                }
            }
            .padding(.bottom, 110)
        }
    }

    private func importLocalMediaFiles(_ urls: [URL]) {
        Task {
            var imported = 0
            for url in urls {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }

                let uid = "trk-\(UUID().uuidString.lowercased())"
                let ext = url.pathExtension.isEmpty ? "m4a" : url.pathExtension.lowercased()
                let title = url.deletingPathExtension().lastPathComponent
                let destName = DataFolderService.makeSafeMediaFileName(title: title, uid: uid, ext: ext)
                let destURL = StoragePaths.mediaDirectory.appendingPathComponent(destName)
                do {
                    try FileManager.default.copyItem(at: url, to: destURL)
                    let size = (try? FileManager.default.attributesOfItem(atPath: destURL.path)[.size] as? Int64) ?? 0
                    let exactDur = await LibraryMaintenanceService.preciseDuration(of: destURL)
                    let isVideo = DataFolderService.supportedVideoExtensions.contains(ext)
                    let item = MediaItem(
                        uid: uid,
                        title: title,
                        artist: "ローカルファイル",
                        localFileName: destName,
                        isVideo: isVideo,
                        formatLabel: ext.uppercased(),
                        durationSeconds: exactDur,
                        fileSizeBytes: size
                    )
                    modelContext.insert(item)
                    imported += 1
                } catch {
                    continue
                }
            }
            try? modelContext.save()
            if imported > 0 {
                ReEXToastManager.shared.show("\(imported)件のローカルファイルをライブラリに追加しました", icon: "square.and.arrow.down")
            }
        }
    }
}

private struct TrackPlaylistPickerSheet: View {
    let track: MediaItem
    let playlists: [PlaylistItem]
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(playlists) { pl in
                        let alreadyIn = pl.trackUIDs.contains(track.uid)
                        Button {
                            if !alreadyIn {
                                pl.trackUIDs.append(track.uid)
                                pl.updatedAt = Date()
                                try? modelContext.save()
                                ReEXToastManager.shared.show("「\(pl.name)」に追加しました", icon: "music.note.list")
                            }
                            dismiss()
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: alreadyIn ? "checkmark.circle.fill" : "plus.circle")
                                    .foregroundStyle(alreadyIn ? ReEXTheme.accent : .white)
                                Text(pl.name)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.white)
                                Spacer()
                                Text("\(pl.trackUIDs.count)曲")
                                    .font(.caption)
                                    .foregroundStyle(ReEXTheme.textSecondary)
                            }
                            .padding(.horizontal, 16)
                            .frame(minHeight: 48)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        Divider().overlay(Color.white.opacity(0.06)).padding(.leading, 16)
                    }
                }
            }
            .background(ReEXTheme.background.ignoresSafeArea())
            .navigationTitle("プレイリストに追加")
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

private struct TrackFolderPickerSheet: View {
    let track: MediaItem
    let folders: [FolderItem]
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: 0) {
                    Button {
                        DataFolderService.shared.moveTrack(track, toFolder: nil, context: modelContext)
                        ReEXToastManager.shared.show("フォルダから外しました", icon: "folder")
                        dismiss()
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: track.folderUID == nil ? "checkmark.circle.fill" : "folder")
                                .foregroundStyle(track.folderUID == nil ? ReEXTheme.accent : ReEXTheme.textSecondary)
                            Text("フォルダなし (Media 直下)")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                            Spacer()
                        }
                        .padding(.horizontal, 16)
                        .frame(minHeight: 48)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    Divider().overlay(Color.white.opacity(0.06)).padding(.leading, 16)

                    ForEach(folders) { fl in
                        let isCurrent = track.folderUID == fl.uid
                        Button {
                            DataFolderService.shared.moveTrack(track, toFolder: fl, context: modelContext)
                            ReEXToastManager.shared.show("「\(fl.name)」へ移動しました", icon: "folder.fill")
                            dismiss()
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: fl.iconName)
                                    .foregroundStyle(Color(hex: fl.colorHex))
                                Text(fl.name)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.white)
                                Spacer()
                                if isCurrent {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(ReEXTheme.accent)
                                }
                            }
                            .padding(.horizontal, 16)
                            .frame(minHeight: 48)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        Divider().overlay(Color.white.opacity(0.06)).padding(.leading, 16)
                    }
                }
            }
            .background(ReEXTheme.background.ignoresSafeArea())
            .navigationTitle("フォルダへ移動")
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

struct TrackMetadataEditSheet: View {
    @Bindable var track: MediaItem
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("トラック情報") {
                    TextField("曲名", text: $track.title)
                    TextField("アーティスト名", text: $track.artist)
                }
                Section("UID情報") {
                    LabeledContent("Track UID", value: track.uid)
                    LabeledContent("形式", value: track.formatLabel)
                }
            }
            .navigationTitle("メタデータ編集")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完了") {
                        try? modelContext.save()
                        dismiss()
                    }
                    .foregroundStyle(ReEXTheme.accent)
                }
            }
        }
    }
}

struct PlaylistDetailView: View {
    @Bindable var playlist: PlaylistItem
    @Environment(\.modelContext) private var modelContext
    @EnvironmentObject private var player: PlayerManager
    @Query private var allTracks: [MediaItem]

    var orderedTracks: [MediaItem] {
        let map = Dictionary(
            allTracks.filter { !$0.isInTrash }.map { ($0.uid, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        return playlist.trackUIDs.compactMap { map[$0] }
    }

    var body: some View {
        List {
            Section {
                HStack(spacing: 10) {
                    Button {
                        if let first = orderedTracks.first {
                            player.play(track: first, in: orderedTracks, context: .playlist(uid: playlist.uid))
                        }
                    } label: {
                        Label("再生", systemImage: "play.fill")
                            .frame(maxWidth: .infinity)
                            .frame(height: 44)
                            .background(ReEXTheme.accentGradient)
                            .foregroundStyle(.black)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                    }
                    .buttonStyle(.borderless)
                    Button {
                        player.playShuffled(list: orderedTracks, context: .playlist(uid: playlist.uid))
                    } label: {
                        Label("シャッフル", systemImage: "shuffle")
                            .frame(maxWidth: .infinity)
                            .frame(height: 44)
                            .background(ReEXTheme.surfaceElevated)
                            .foregroundStyle(.white)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                    }
                    .buttonStyle(.borderless)
                }
                .listRowBackground(Color.clear)
            }

            Section("トラック (\(orderedTracks.count))") {
                ForEach(orderedTracks) { track in
                    HStack(spacing: 10) {
                        ArtworkThumbnailView(url: track.activeArtworkURL, cornerRadius: 6, maxPixelSize: 120)
                            .frame(width: 44, height: 44)
                        VStack(alignment: .leading) {
                            Text(track.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                            Text(track.artist).font(.caption).foregroundStyle(ReEXTheme.textSecondary).lineLimit(1)
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { player.play(track: track, in: orderedTracks, context: .playlist(uid: playlist.uid)) }
                    .listRowBackground(ReEXTheme.surface)
                }
                .onMove { from, to in
                    playlist.trackUIDs.move(fromOffsets: from, toOffset: to)
                    playlist.updatedAt = Date()
                    try? modelContext.save()
                }
                .onDelete { offsets in
                    playlist.trackUIDs.remove(atOffsets: offsets)
                    playlist.updatedAt = Date()
                    try? modelContext.save()
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(ReEXTheme.background.ignoresSafeArea())
        .navigationTitle(playlist.name)
        .toolbar { EditButton() }
    }
}

struct FolderDetailView: View {
    @Bindable var folder: FolderItem
    @Environment(\.modelContext) private var modelContext
    @EnvironmentObject private var player: PlayerManager
    @Query private var allTracks: [MediaItem]
    @State private var isUnlocked = false

    var folderTracks: [MediaItem] {
        allTracks.filter { !$0.isInTrash && $0.folderUID == folder.uid }
    }

    private func authenticateUnlock() {
        let context = LAContext()
        var err: NSError?
        let reason = "ロックされたフォルダ「\(folder.name)」を開きます"
        if context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &err) {
            context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { success, _ in
                Task { @MainActor in
                    if success {
                        isUnlocked = true
                    }
                }
            }
        } else {
            isUnlocked = true
        }
    }

    var body: some View {
        Group {
            if folder.isLocked && !isUnlocked {
                VStack(spacing: 16) {
                    Image(systemName: "lock.shield.fill")
                        .font(.system(size: 48))
                        .foregroundStyle(ReEXTheme.warning)
                    Text("「\(folder.name)」はロックされています")
                        .font(.headline)
                        .foregroundStyle(.white)
                    Text("このフォルダ内のトラックはホーム・検索からも非表示です")
                        .font(.caption)
                        .foregroundStyle(ReEXTheme.textSecondary)
                        .multilineTextAlignment(.center)
                    Button {
                        authenticateUnlock()
                    } label: {
                        Label("Face ID / パスコードで解除", systemImage: "faceid")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 20)
                            .frame(height: 44)
                            .background(ReEXTheme.accentGradient)
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .onAppear {
                    authenticateUnlock()
                }
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        if !folderTracks.isEmpty {
                            HStack(spacing: 10) {
                                Button {
                                    if let first = folderTracks.first {
                                        player.play(track: first, in: folderTracks, context: .folder(uid: folder.uid))
                                    }
                                } label: {
                                    Label("フォルダ再生", systemImage: "play.fill")
                                        .font(.subheadline.weight(.bold))
                                        .frame(maxWidth: .infinity)
                                        .frame(height: 44)
                                        .background(ReEXTheme.accentGradient)
                                        .foregroundStyle(.black)
                                        .clipShape(RoundedRectangle(cornerRadius: 10))
                                }
                                .buttonStyle(.plain)
                                Button {
                                    player.playShuffled(list: folderTracks, context: .folder(uid: folder.uid))
                                } label: {
                                    Label("シャッフル", systemImage: "shuffle")
                                        .font(.subheadline.weight(.bold))
                                        .frame(maxWidth: .infinity)
                                        .frame(height: 44)
                                        .background(ReEXTheme.surfaceElevated)
                                        .foregroundStyle(.white)
                                        .clipShape(RoundedRectangle(cornerRadius: 10))
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(10)
                        }

                        ForEach(folderTracks) { track in
                            HStack(spacing: 10) {
                                ArtworkThumbnailView(url: track.activeArtworkURL, cornerRadius: 6, maxPixelSize: 120)
                                    .frame(width: 48, height: 48)
                                VStack(alignment: .leading) {
                                    Text(track.title).font(.subheadline.weight(.semibold)).foregroundStyle(.white).lineLimit(1)
                                    Text(track.artist).font(.caption).foregroundStyle(ReEXTheme.textSecondary).lineLimit(1)
                                }
                                Spacer()
                                Menu {
                                    Button {
                                        DataFolderService.shared.moveTrack(track, toFolder: nil, context: modelContext)
                                        ReEXToastManager.shared.show("「\(track.title)」をトラック一覧へ戻しました", icon: "folder.badge.minus")
                                    } label: {
                                        Label("フォルダから取り出す", systemImage: "folder.badge.minus")
                                    }
                                    Button(role: .destructive) {
                                        LibraryMaintenanceService.shared.moveToTrash(track, context: modelContext)
                                        ReEXToastManager.shared.show("「\(track.title)」をゴミ箱へ移動しました（30日間保持）", icon: "trash")
                                    } label: {
                                        Label("ゴミ箱へ移動", systemImage: "trash")
                                    }
                                } label: {
                                    Image(systemName: "ellipsis")
                                        .foregroundStyle(ReEXTheme.textSecondary)
                                        .frame(width: 44, height: 44)
                                        .contentShape(Rectangle())
                                }
                            }
                            .padding(.leading, 12)
                            .padding(.trailing, 4)
                            .padding(.vertical, 8)
                            .contentShape(Rectangle())
                            .onTapGesture { player.play(track: track, in: folderTracks, context: .folder(uid: folder.uid)) }

                            Divider().overlay(Color.white.opacity(0.06)).padding(.leading, 70)
                        }
                    }
                    .padding(.bottom, 110)
                }
            }
        }
        .background(ReEXTheme.background.ignoresSafeArea())
        .navigationTitle(folder.name)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    folder.isLocked.toggle()
                    if folder.isLocked { isUnlocked = true }
                    try? modelContext.save()
                    ReEXToastManager.shared.show(
                        folder.isLocked ? "ロックON（検索・ホームから非表示）" : "ロック解除しました",
                        icon: folder.isLocked ? "lock.fill" : "lock.open.fill"
                    )
                } label: {
                    Image(systemName: folder.isLocked ? "lock.fill" : "lock.open")
                        .foregroundStyle(folder.isLocked ? ReEXTheme.warning : ReEXTheme.textSecondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
            }
        }
    }
}

struct ReEXTrashSheet: View {
    let trashedTracks: [MediaItem]
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @State private var showEmptyConfirm = false

    var body: some View {
        NavigationStack {
            Group {
                if trashedTracks.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "trash.slash")
                            .font(.system(size: 44))
                            .foregroundStyle(ReEXTheme.textSecondary.opacity(0.5))
                        Text("ゴミ箱は空です")
                            .font(.headline)
                            .foregroundStyle(.white)
                        Text("削除したトラックはここに30日間保管され、いつでも復元できます。")
                            .font(.caption)
                            .foregroundStyle(ReEXTheme.textSecondary)
                            .multilineTextAlignment(.center)
                    }
                    .padding(32)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            HStack(spacing: 8) {
                                Image(systemName: "clock.arrow.circlepath")
                                    .foregroundStyle(ReEXTheme.warning)
                                Text("ゴミ箱内のトラックは30日経過すると自動的に完全削除されます")
                                    .font(.caption)
                                    .foregroundStyle(ReEXTheme.textSecondary)
                                Spacer()
                            }
                            .padding(12)
                            .background(ReEXTheme.surface)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                            .padding(12)

                            ForEach(trashedTracks) { track in
                                HStack(spacing: 12) {
                                    ArtworkThumbnailView(
                                        url: track.activeArtworkURL,
                                        cornerRadius: 8,
                                        fallbackIcon: track.isVideo ? "play.rectangle.fill" : "music.note",
                                        maxPixelSize: 120
                                    )
                                    .frame(width: 48, height: 48)
                                    .opacity(0.75)

                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(track.title)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(.white)
                                            .lineLimit(1)
                                        HStack(spacing: 6) {
                                            Text(track.artist)
                                                .font(.caption)
                                                .foregroundStyle(ReEXTheme.textSecondary)
                                                .lineLimit(1)
                                            Text("あと\(track.remainingTrashDays)日")
                                                .font(.caption2.weight(.bold))
                                                .foregroundStyle(ReEXTheme.warning)
                                        }
                                    }
                                    Spacer(minLength: 4)

                                    Button {
                                        LibraryMaintenanceService.shared.restoreFromTrash(track, context: modelContext)
                                        ReEXToastManager.shared.show("「\(track.title)」を復元しました", icon: "arrow.uturn.backward.circle.fill")
                                    } label: {
                                        Text("復元")
                                            .font(.caption.weight(.bold))
                                            .foregroundStyle(.black)
                                            .padding(.horizontal, 12)
                                            .frame(height: 36)
                                            .background(ReEXTheme.accent)
                                            .clipShape(Capsule())
                                    }
                                    .buttonStyle(.plain)

                                    Button {
                                        let name = track.title
                                        LibraryMaintenanceService.shared.permanentlyDelete(track, context: modelContext)
                                        ReEXToastManager.shared.show("「\(name)」を完全に削除しました", icon: "trash.fill")
                                    } label: {
                                        Image(systemName: "trash.fill")
                                            .font(.body)
                                            .foregroundStyle(.red)
                                            .frame(width: 40, height: 40)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)

                                Divider().overlay(Color.white.opacity(0.06)).padding(.leading, 72)
                            }
                        }
                        .padding(.bottom, 40)
                    }
                }
            }
            .background(ReEXTheme.background.ignoresSafeArea())
            .navigationTitle("ゴミ箱 (\(trashedTracks.count))")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("閉じる") { dismiss() }
                        .foregroundStyle(ReEXTheme.textSecondary)
                }
                if !trashedTracks.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("空にする", role: .destructive) {
                            showEmptyConfirm = true
                        }
                        .foregroundStyle(.red)
                    }
                }
            }
            .confirmationDialog("ゴミ箱を空にしますか？", isPresented: $showEmptyConfirm, titleVisibility: .visible) {
                Button("すべて完全に削除 (\(trashedTracks.count)件)", role: .destructive) {
                    let removed = LibraryMaintenanceService.shared.emptyTrash(context: modelContext)
                    ReEXToastManager.shared.show("\(removed)件のトラックを完全に削除しました", icon: "trash.fill")
                }
                Button("キャンセル", role: .cancel) {}
            } message: {
                Text("この操作は取り消せません。端末内のメディアファイルも完全に削除されます。")
            }
        }
    }
}

// MARK: - Smart Auto-Playlists (よく聴く Top 25 / 最近追加した曲 / お気に入り)

enum SmartAutoPlaylistKind: String, CaseIterable, Identifiable {
    case mostPlayed
    case recentlyAdded
    case favorites

    var id: String { rawValue }

    var title: String {
        switch self {
        case .mostPlayed: return "よく聴く Top 25"
        case .recentlyAdded: return "最近追加した曲"
        case .favorites: return "お気に入り"
        }
    }

    var subtitle: String {
        switch self {
        case .mostPlayed: return "再生回数が多い順"
        case .recentlyAdded: return "最新 30 曲"
        case .favorites: return "ハートを付けた曲"
        }
    }

    var icon: String {
        switch self {
        case .mostPlayed: return "flame.fill"
        case .recentlyAdded: return "clock.badge.checkmark.fill"
        case .favorites: return "heart.fill"
        }
    }

    var tintColor: Color {
        switch self {
        case .mostPlayed: return Color(hex: 0xFF6B35)
        case .recentlyAdded: return ReEXTheme.accent
        case .favorites: return Color(hex: 0xFF3B7F)
        }
    }
}

struct SmartPlaylistDetailSheet: View {
    let kind: SmartAutoPlaylistKind
    let tracks: [MediaItem]

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @EnvironmentObject private var player: PlayerManager

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: 0) {
                    // Header Card
                    VStack(spacing: 12) {
                        HStack(spacing: 14) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .fill(kind.tintColor.opacity(0.22))
                                Image(systemName: kind.icon)
                                    .font(.system(size: 28, weight: .bold))
                                    .foregroundStyle(kind.tintColor)
                            }
                            .frame(width: 64, height: 64)

                            VStack(alignment: .leading, spacing: 4) {
                                Text(kind.title)
                                    .font(.title3.weight(.bold))
                                    .foregroundStyle(.white)
                                Text("\(kind.subtitle) · \(tracks.count)曲")
                                    .font(.caption)
                                    .foregroundStyle(ReEXTheme.textSecondary)
                            }
                            Spacer()
                        }

                        HStack(spacing: 10) {
                            Button {
                                if let first = tracks.first {
                                    player.play(track: first, in: tracks)
                                }
                            } label: {
                                Label("すべて再生", systemImage: "play.fill")
                                    .font(.subheadline.weight(.bold))
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 44)
                                    .background(ReEXTheme.accentGradient)
                                    .foregroundStyle(.black)
                                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .disabled(tracks.isEmpty)

                            Button {
                                player.playShuffled(list: tracks)
                            } label: {
                                Label("シャッフル", systemImage: "shuffle")
                                    .font(.subheadline.weight(.bold))
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 44)
                                    .background(ReEXTheme.surfaceElevated)
                                    .foregroundStyle(.white)
                                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .disabled(tracks.isEmpty)
                        }
                    }
                    .padding(14)

                    if tracks.isEmpty {
                        VStack(spacing: 10) {
                            Image(systemName: kind.icon)
                                .font(.largeTitle)
                                .foregroundStyle(kind.tintColor.opacity(0.45))
                            Text("該当する曲がまだありません")
                                .font(.subheadline)
                                .foregroundStyle(ReEXTheme.textSecondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 60)
                    } else {
                        ForEach(Array(tracks.enumerated()), id: \.element.uid) { idx, track in
                            HStack(spacing: 12) {
                                if kind == .mostPlayed {
                                    Text("\(idx + 1)")
                                        .font(.caption.weight(.bold).monospacedDigit())
                                        .foregroundStyle(idx < 3 ? kind.tintColor : ReEXTheme.textSecondary)
                                        .frame(width: 22)
                                }

                                ArtworkThumbnailView(
                                    url: track.activeArtworkURL,
                                    cornerRadius: 8,
                                    fallbackIcon: track.isVideo ? "play.rectangle.fill" : "music.note",
                                    maxPixelSize: 120
                                )
                                .frame(width: 48, height: 48)

                                VStack(alignment: .leading, spacing: 3) {
                                    Text(track.title)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.white)
                                        .lineLimit(1)
                                    HStack(spacing: 6) {
                                        Text(track.artist)
                                            .font(.caption)
                                            .foregroundStyle(ReEXTheme.textSecondary)
                                            .lineLimit(1)
                                        if kind == .mostPlayed {
                                            Text("· \(track.playCount)回再生")
                                                .font(.caption2.weight(.semibold))
                                                .foregroundStyle(kind.tintColor)
                                        }
                                    }
                                }
                                Spacer(minLength: 4)

                                Button {
                                    track.isFavorite.toggle()
                                    try? modelContext.save()
                                } label: {
                                    Image(systemName: track.isFavorite ? "heart.fill" : "heart")
                                        .font(.body)
                                        .foregroundStyle(track.isFavorite ? ReEXTheme.accent : ReEXTheme.textSecondary)
                                        .frame(width: 40, height: 40)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                player.play(track: track, in: tracks)
                            }

                            Divider()
                                .overlay(Color.white.opacity(0.06))
                                .padding(.leading, kind == .mostPlayed ? 96 : 72)
                        }
                    }
                }
                .padding(.bottom, 40)
            }
            .background(ReEXTheme.background.ignoresSafeArea())
            .navigationTitle(kind.title)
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

