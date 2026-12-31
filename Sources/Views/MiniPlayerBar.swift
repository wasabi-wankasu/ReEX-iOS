// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import SwiftUI

struct MiniPlayerBar: View {
    @EnvironmentObject private var player: PlayerManager
    @EnvironmentObject private var router: AppRouter

    var body: some View {
        if player.hasActivePlayback {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    ArtworkThumbnailView(
                        url: player.displayArtworkURL,
                        cornerRadius: 8,
                        fallbackIcon: player.isCurrentItemVideo ? "play.rectangle.fill" : "music.note"
                    )
                    .frame(width: 46, height: 46)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(player.displayTitle)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        HStack(spacing: 6) {
                            Text(player.displayArtist)
                                .font(.caption)
                                .foregroundStyle(ReEXTheme.textSecondary)
                                .lineLimit(1)
                            Text(player.displayFormatLabel)
                                .font(.caption2.weight(.bold))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(ReEXTheme.accent.opacity(0.2))
                                .foregroundStyle(ReEXTheme.accent)
                                .clipShape(Capsule())
                        }
                    }

                    Spacer(minLength: 4)

                    if player.isLoadingStream {
                        ProgressView()
                            .tint(ReEXTheme.accent)
                            .frame(width: 44, height: 44)
                    } else {
                        Button {
                            player.togglePlayPause()
                        } label: {
                            Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                                .font(.title3)
                                .foregroundStyle(.white)
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }

                    Button {
                        player.nextTrack()
                    } label: {
                        Image(systemName: "forward.fill")
                            .font(.body)
                            .foregroundStyle(.white)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)

                MiniPlayerProgressBar(progress: player.progress)
            }
            .background(
                LinearGradient(
                    colors: [player.dynamicAccentBackground.opacity(0.95), ReEXTheme.surface],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            )
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(Color.white.opacity(0.1), lineWidth: 0.7)
            )
            .shadow(color: .black.opacity(0.45), radius: 12, y: 6)
            .contentShape(Rectangle())
            .onTapGesture {
                router.showFullPlayer = true
            }
        }
    }
}

private struct MiniPlayerProgressBar: View {
    @ObservedObject var progress: PlaybackProgressStore

    var body: some View {
        GeometryReader { geo in
            let ratio = progress.duration > 0 ? min(max(progress.currentTime / progress.duration, 0), 1) : 0
            ZStack(alignment: .leading) {
                Rectangle().fill(Color.white.opacity(0.12))
                Rectangle()
                    .fill(ReEXTheme.accent)
                    .frame(width: geo.size.width * ratio)
            }
        }
        .frame(height: 2.5)
    }
}
