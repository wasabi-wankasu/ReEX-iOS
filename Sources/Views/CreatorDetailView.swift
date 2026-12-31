// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import SwiftUI
import SwiftData

/// Clean local creator profile detail view showing all locally stored tracks for a CreatorProfile.
struct CreatorDetailView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var player: PlayerManager
    @EnvironmentObject private var router: AppRouter
    @Query(sort: \MediaItem.addedAt, order: .reverse) private var allMedia: [MediaItem]

    let creator: CreatorProfile

    private var creatorTracks: [MediaItem] {
        allMedia.filter { item in
            guard !item.isInTrash else { return false }
            if item.creatorUID == creator.uid { return true }
            if item.artist.localizedCaseInsensitiveCompare(creator.name) == .orderedSame { return true }
            return false
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    // Header banner + avatar
                    HStack(spacing: 14) {
                        ArtworkThumbnailView(
                            imagePath: creator.avatarFileURL?.path,
                            remoteURL: nil,
                            fallbackIcon: "person.fill",
                            size: 72,
                            cornerRadius: 36
                        )
                        VStack(alignment: .leading, spacing: 4) {
                            Text(creator.name)
                                .font(.title3.weight(.bold))
                                .foregroundStyle(.white)
                                .lineLimit(2)
                            Text("保存済みトラック: \(creatorTracks.count) 件")
                                .font(.caption)
                                .foregroundStyle(ReEXTheme.textSecondary)
                        }
                        Spacer()
                    }
                    .padding(14)
                    .background(ReEXTheme.surface)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

                    if !creatorTracks.isEmpty {
                        HStack(spacing: 10) {
                            Button {
                                player.play(track: creatorTracks[0], in: creatorTracks)
                                dismiss()
                            } label: {
                                Label("すべて再生", systemImage: "play.fill")
                                    .font(.subheadline.weight(.bold))
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 40)
                                    .background(ReEXTheme.accentGradient)
                                    .foregroundStyle(.white)
                                    .clipShape(RoundedRectangle(cornerRadius: 10))
                            }
                            .buttonStyle(.plain)

                            Button {
                                let shuffled = creatorTracks.shuffled()
                                if let first = shuffled.first {
                                    player.play(track: first, in: shuffled)
                                    dismiss()
                                }
                            } label: {
                                Label("シャッフル", systemImage: "shuffle")
                                    .font(.subheadline.weight(.bold))
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 40)
                                    .background(ReEXTheme.surfaceElevated)
                                    .foregroundStyle(.white)
                                    .clipShape(RoundedRectangle(cornerRadius: 10))
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    LazyVStack(spacing: 8) {
                        ForEach(creatorTracks) { track in
                            Button {
                                player.play(track: track, in: creatorTracks)
                                dismiss()
                            } label: {
                                HStack(spacing: 12) {
                                    ArtworkThumbnailView(
                                        imagePath: track.artworkFileURL?.path,
                                        remoteURL: nil,
                                        fallbackIcon: track.isVideo ? "play.rectangle.fill" : "music.note",
                                        size: 46,
                                        cornerRadius: 8
                                    )
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(track.title)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(player.currentTrack?.id == track.id ? ReEXTheme.accent : .white)
                                            .lineLimit(1)
                                        Text(track.album.isEmpty ? track.artist : track.album)
                                            .font(.caption)
                                            .foregroundStyle(ReEXTheme.textSecondary)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                }
                                .padding(8)
                                .background(ReEXTheme.surface)
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
            .background(ReEXTheme.background.ignoresSafeArea())
            .navigationTitle(creator.name)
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
