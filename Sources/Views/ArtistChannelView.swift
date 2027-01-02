// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import SwiftUI

struct ArtistChannelView: View {
    let artistName: String
    let channelId: String?

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var player: PlayerManager
    @EnvironmentObject private var downloadManager: DownloadManager
    @EnvironmentObject private var preferences: AppPreferences

    @State private var tracks: [OnlineTrackItem] = []
    @State private var isLoading = true

    var body: some View {
        NavigationStack {
            Group {
                if isLoading {
                    VStack(spacing: 12) {
                        ProgressView().tint(ReEXTheme.accent)
                        Text("「\(artistName)」の楽曲を読み込み中...")
                            .font(.caption)
                            .foregroundStyle(ReEXTheme.textSecondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if tracks.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "person.wave.2")
                            .font(.largeTitle)
                            .foregroundStyle(ReEXTheme.textSecondary)
                        Text("楽曲が見つかりませんでした")
                            .font(.subheadline)
                            .foregroundStyle(ReEXTheme.textSecondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        Section {
                            HStack(spacing: 12) {
                                Button {
                                    if let first = tracks.first {
                                        player.playOnlineItem(first, in: tracks)
                                    }
                                } label: {
                                    Label("すべて再生", systemImage: "play.fill")
                                        .font(.subheadline.weight(.bold))
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 10)
                                        .background(ReEXTheme.accentGradient)
                                        .foregroundStyle(.black)
                                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                }
                                .buttonStyle(.plain)

                                Button {
                                    for t in tracks.prefix(15) {
                                        downloadManager.enqueueOnlineItem(t, mode: .audio, audioFormat: preferences.defaultAudioFormat)
                                    }
                                    ReEXToastManager.shared.show("上位 \(min(tracks.count, 15)) 曲の保存を開始")
                                } label: {
                                    Label("一括保存", systemImage: "arrow.down.circle.fill")
                                        .font(.subheadline.weight(.semibold))
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 10)
                                        .background(ReEXTheme.surfaceElevated)
                                        .foregroundStyle(ReEXTheme.accent)
                                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                }
                                .buttonStyle(.plain)
                            }
                            .listRowBackground(Color.clear)
                            .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                        }

                        Section("楽曲一覧 (\(tracks.count))") {
                            ForEach(tracks) { item in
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
                                    .frame(width: 48, height: 48)
                                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(item.title)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(.white)
                                            .lineLimit(1)
                                        Text(item.duration > 0 ? "\(item.artist) · \(TimeFormatterUtil.mmss(item.duration))" : item.artist)
                                            .font(.caption)
                                            .foregroundStyle(ReEXTheme.textSecondary)
                                            .lineLimit(1)
                                    }

                                    Spacer()

                                    Button {
                                        downloadManager.enqueueOnlineItem(item, mode: .audio, audioFormat: preferences.defaultAudioFormat)
                                        ReEXToastManager.shared.show("保存キューに追加しました")
                                    } label: {
                                        Image(systemName: "arrow.down.circle")
                                            .font(.title3)
                                            .foregroundStyle(ReEXTheme.accent)
                                    }
                                    .buttonStyle(.plain)
                                }
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    player.playOnlineItem(item, in: tracks)
                                }
                                .listRowBackground(ReEXTheme.surface)
                            }
                        }
                    }
                    .scrollContentBackground(.hidden)
                }
            }
            .background(ReEXTheme.background.ignoresSafeArea())
            .navigationTitle(artistName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("閉じる") { dismiss() }
                        .foregroundStyle(ReEXTheme.accent)
                }
            }
            .task {
                tracks = await InnerTubeService.shared.fetchChannelTracks(channelId: channelId, artistName: artistName)
                isLoading = false
                player.prefetchOnlineTracks(tracks)
            }
        }
    }
}
