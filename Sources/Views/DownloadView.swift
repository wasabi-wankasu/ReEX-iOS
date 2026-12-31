// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import UIKit
import SwiftUI
import SwiftData

struct DownloadView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var downloader: DownloadManager
    @EnvironmentObject private var router: AppRouter
    @EnvironmentObject private var preferences: AppPreferences

    @Query(sort: \FolderItem.createdAt, order: .reverse) private var folders: [FolderItem]
    @Query(sort: \PlaylistItem.updatedAt, order: .reverse) private var playlists: [PlaylistItem]

    @State private var urlInput: String = ""
    @State private var mode: DownloadMode = .audio
    @State private var videoQuality: VideoQualityOption = .p1080
    @State private var audioFormat: AudioOutputFormat = .flacLossless
    @State private var didSyncDefaults = false
    @State private var selectedFolderUID: String? = nil
    @State private var selectedPlaylistUID: String? = nil
    @State private var showCookieBrowser = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 10) {
                    // Compact Unified Download Input Card
                    VStack(spacing: 8) {
                        // Row 1: URL bar + Paste + Clear
                        HStack(spacing: 6) {
                            Image(systemName: "link")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(ReEXTheme.textSecondary)
                            TextField("メディアURL / HLS (.m3u8) を貼り付け", text: $urlInput)
                                .font(.subheadline)
                                .foregroundStyle(.white)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                            if !urlInput.isEmpty {
                                Button {
                                    urlInput = ""
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.subheadline)
                                        .foregroundStyle(ReEXTheme.textSecondary)
                                }
                                .buttonStyle(.plain)
                            }
                            Button {
                                if let clip = UIPasteboard.general.string {
                                    urlInput = clip
                                }
                            } label: {
                                HStack(spacing: 3) {
                                    Image(systemName: "doc.on.clipboard")
                                    Text("貼付")
                                }
                                .font(.caption2.weight(.bold))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(ReEXTheme.accent.opacity(0.18))
                                .foregroundStyle(ReEXTheme.accent)
                                .clipShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 10)
                        .frame(height: 40)
                        .background(ReEXTheme.surfaceElevated)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                        // Inline platform & cookie status badge (only when URL entered)
                        if !urlInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            let detected = MediaSourcePlatform.detect(from: urlInput)
                            HStack(spacing: 6) {
                                Image(systemName: detected.systemImage)
                                    .font(.caption2)
                                    .foregroundStyle(ReEXTheme.accent)
                                Text(detected.rawValue)
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(ReEXTheme.accent)
                                Spacer()
                                if CookieStore.isEnabled && CookieStore.hasCookieFile {
                                    Text("Cookie有効")
                                        .font(.system(size: 10, weight: .bold))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(ReEXTheme.success.opacity(0.2))
                                        .foregroundStyle(ReEXTheme.success)
                                        .clipShape(Capsule())
                                }
                            }
                            .padding(.horizontal, 2)
                        }

                        // Row 2: Mode toggle + Format/Quality picker side-by-side
                        HStack(spacing: 8) {
                            HStack(spacing: 2) {
                                ForEach(DownloadMode.allCases) { m in
                                    Button {
                                        mode = m
                                    } label: {
                                        Text(m == .audio ? "音声" : "動画")
                                            .font(.caption.weight(.bold))
                                            .frame(maxWidth: .infinity)
                                            .frame(height: 32)
                                            .background(mode == m ? ReEXTheme.accent : Color.clear)
                                            .foregroundStyle(mode == m ? .white : .white.opacity(0.8))
                                            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(2)
                            .frame(width: 118)
                            .background(ReEXTheme.surfaceElevated)
                            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))

                            if mode == .video {
                                Menu {
                                    ForEach(VideoQualityOption.allCases) { q in
                                        Button {
                                            videoQuality = q
                                        } label: {
                                            if videoQuality == q {
                                                Label(q.rawValue, systemImage: "checkmark")
                                            } else {
                                                Text(q.rawValue)
                                            }
                                        }
                                    }
                                } label: {
                                    compactPickerLabel(icon: "sparkles.tv", title: videoQuality.rawValue)
                                }
                            } else {
                                Menu {
                                    ForEach(AudioOutputFormat.allCases) { f in
                                        Button {
                                            audioFormat = f
                                        } label: {
                                            if audioFormat == f {
                                                Label(f.rawValue, systemImage: "checkmark")
                                            } else {
                                                Text(f.rawValue)
                                            }
                                        }
                                    }
                                } label: {
                                    compactPickerLabel(icon: "waveform", title: audioFormat.rawValue)
                                }
                            }
                        }

                        // Row 3: Folder + Playlist pickers side-by-side
                        HStack(spacing: 8) {
                            Menu {
                                Button {
                                    selectedFolderUID = nil
                                } label: {
                                    if selectedFolderUID == nil {
                                        Label("フォルダなし", systemImage: "checkmark")
                                    } else {
                                        Text("フォルダなし")
                                    }
                                }
                                ForEach(folders) { fl in
                                    Button {
                                        selectedFolderUID = fl.uid
                                    } label: {
                                        if selectedFolderUID == fl.uid {
                                            Label(fl.name, systemImage: "checkmark")
                                        } else {
                                            Text(fl.name)
                                        }
                                    }
                                }
                            } label: {
                                let name = folders.first(where: { $0.uid == selectedFolderUID })?.name ?? "フォルダ: なし"
                                compactPickerLabel(icon: "folder", title: name)
                            }

                            Menu {
                                Button {
                                    selectedPlaylistUID = nil
                                } label: {
                                    if selectedPlaylistUID == nil {
                                        Label("PL: 自動", systemImage: "checkmark")
                                    } else {
                                        Text("PL: 自動")
                                    }
                                }
                                ForEach(playlists) { pl in
                                    Button {
                                        selectedPlaylistUID = pl.uid
                                    } label: {
                                        if selectedPlaylistUID == pl.uid {
                                            Label(pl.name, systemImage: "checkmark")
                                        } else {
                                            Text(pl.name)
                                        }
                                    }
                                }
                            } label: {
                                let name = playlists.first(where: { $0.uid == selectedPlaylistUID })?.name ?? "PL: 自動"
                                compactPickerLabel(icon: "music.note.list", title: name)
                            }
                        }

                        // Row 4: Primary Start Button
                        Button {
                            Task {
                                await downloader.enqueueFromURL(
                                    urlString: urlInput,
                                    mode: mode,
                                    videoQuality: videoQuality,
                                    audioFormat: audioFormat,
                                    folderUID: selectedFolderUID,
                                    playlistUID: selectedPlaylistUID
                                )
                            }
                        } label: {
                            HStack(spacing: 6) {
                                if downloader.isFetchingMetadata {
                                    ProgressView().scaleEffect(0.8).tint(.white)
                                    Text("解析中...")
                                } else {
                                    Image(systemName: "arrow.down.circle.fill")
                                    Text("ダウンロード開始")
                                }
                            }
                            .font(.subheadline.weight(.bold))
                            .frame(maxWidth: .infinity)
                            .frame(height: 40)
                            .background(ReEXTheme.accentGradient)
                            .foregroundStyle(.white)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .opacity(urlInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || downloader.isFetchingMetadata ? 0.45 : 1.0)
                        .disabled(urlInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || downloader.isFetchingMetadata)

                        if let err = downloader.lastError {
                            Text(err)
                                .font(.caption2)
                                .foregroundStyle(ReEXTheme.danger)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(10)
                    .background(ReEXTheme.surface)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

                    // Compact Quick Tool: Web Login / Cookie Browser
                    Button {
                        showCookieBrowser = true
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "safari.fill")
                            Text("WebブラウザでURLを開く / Cookie取得")
                                .lineLimit(1)
                        }
                        .font(.caption.weight(.bold))
                        .frame(maxWidth: .infinity)
                        .frame(height: 36)
                        .background(ReEXTheme.surface)
                        .foregroundStyle(ReEXTheme.accent)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.plain)

                    // Compact Download Queue
                    if !downloader.jobs.isEmpty {
                        VStack(spacing: 6) {
                            HStack {
                                Text("ダウンロードキュー (\(downloader.jobs.count))")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(ReEXTheme.textSecondary)
                                Spacer()
                                Button("完了済みをクリア") {
                                    downloader.clearFinishedJobs()
                                }
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(ReEXTheme.accent)
                            }
                            .padding(.horizontal, 4)

                            ForEach(downloader.jobs) { job in
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 6) {
                                        Text(job.title)
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(.white)
                                            .lineLimit(1)
                                        Spacer()
                                        if job.errorMessage != nil && !job.isCompleted {
                                            Button("再試行") { downloader.retryJob(job.id) }
                                                .font(.caption2.weight(.bold))
                                                .foregroundStyle(ReEXTheme.accent)
                                        } else if !job.isCompleted {
                                            Button("中止") { downloader.cancelJob(job.id) }
                                                .font(.caption2.weight(.semibold))
                                                .foregroundStyle(ReEXTheme.danger)
                                        }
                                    }
                                    ProgressView(value: job.progress)
                                        .tint(job.errorMessage != nil ? ReEXTheme.danger : (job.isCompleted ? ReEXTheme.success : ReEXTheme.accent))
                                    Text(job.errorMessage ?? job.statusText)
                                        .font(.caption2)
                                        .foregroundStyle(job.errorMessage != nil ? ReEXTheme.danger : ReEXTheme.textSecondary)
                                        .lineLimit(1)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 8)
                                .background(ReEXTheme.surface)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
            }
            .background(ReEXTheme.background.ignoresSafeArea())
            .navigationTitle("URL取得 / キュー")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("閉じる") { dismiss() }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(ReEXTheme.accent)
                }
            }
            .sheet(isPresented: $showCookieBrowser) {
                CookieBrowserView { pickedURL in
                    urlInput = pickedURL
                }
            }
            .onChange(of: router.incomingSharedURL) { _, shared in
                if !shared.isEmpty {
                    urlInput = shared
                    router.incomingSharedURL = ""
                }
            }
            .onAppear {
                if !didSyncDefaults {
                    audioFormat = preferences.defaultAudioFormat
                    videoQuality = preferences.defaultVideoQuality
                    didSyncDefaults = true
                }
                if !router.incomingSharedURL.isEmpty {
                    urlInput = router.incomingSharedURL
                    router.incomingSharedURL = ""
                }
            }
        }
    }

    private func compactPickerLabel(icon: String, title: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.caption2)
                .foregroundStyle(ReEXTheme.accent)
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
            Spacer(minLength: 2)
            Image(systemName: "chevron.up.chevron.down")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(ReEXTheme.textSecondary)
        }
        .padding(.horizontal, 9)
        .frame(maxWidth: .infinity)
        .frame(height: 36)
        .background(ReEXTheme.surfaceElevated)
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
    }
}
