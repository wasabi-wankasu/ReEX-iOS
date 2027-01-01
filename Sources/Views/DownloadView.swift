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
    @State private var showExternalImportSheet = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 10) {
                    downloadInputCard
                    quickBrowserButton
                    downloadQueueSection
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
            .sheet(isPresented: $showExternalImportSheet) {
                ExternalImportSheetView(initialURL: StreamingImportService.isExternalMusicServiceURL(urlInput) ? urlInput : "")
                    .environmentObject(downloader)
                    .environmentObject(preferences)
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

    @ViewBuilder
    private var downloadInputCard: some View {
        VStack(spacing: 8) {
            urlInputRow
            detectedPlatformRow
            modeAndFormatRow
            folderAndPlaylistRow
            startDownloadButton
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
    }

    private var urlInputRow: some View {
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
    }

    @ViewBuilder
    private var detectedPlatformRow: some View {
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
    }

    private var modeAndFormatRow: some View {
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
    }

    private var folderAndPlaylistRow: some View {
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
    }

    private var startDownloadButton: some View {
        let trimmed = urlInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let isDisabled = trimmed.isEmpty
        return Button {
            let target = urlInput
            urlInput = ""
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            Task {
                await downloader.enqueueFromURL(
                    urlString: target,
                    mode: mode,
                    videoQuality: videoQuality,
                    audioFormat: audioFormat,
                    folderUID: selectedFolderUID,
                    playlistUID: selectedPlaylistUID
                )
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "arrow.down.circle.fill")
                Text("ダウンロード開始")
            }
            .font(.subheadline.weight(.bold))
            .frame(maxWidth: .infinity)
            .frame(height: 40)
            .background(ReEXTheme.accentGradient)
            .foregroundStyle(.white)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .opacity(isDisabled ? 0.45 : 1.0)
        .disabled(isDisabled)
    }

    private var quickBrowserButton: some View {
        HStack(spacing: 8) {
            Button {
                if let clip = UIPasteboard.general.string, !clip.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    Task {
                        await downloader.enqueueFromURL(
                            urlString: clip,
                            mode: mode,
                            videoQuality: videoQuality,
                            audioFormat: audioFormat,
                            folderUID: selectedFolderUID,
                            playlistUID: selectedPlaylistUID
                        )
                    }
                } else {
                    ReEXToastManager.shared.show("クリップボードにURLがありません", icon: "doc.on.clipboard")
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "bolt.fill")
                    Text("コピー中のURLを即DL")
                        .lineLimit(1)
                }
                .font(.caption.weight(.bold))
                .frame(maxWidth: .infinity)
                .frame(height: 36)
                .background(ReEXTheme.surface)
                .foregroundStyle(.white)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(.plain)

            Button {
                showCookieBrowser = true
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "safari.fill")
                    Text("ブラウザ / Cookie")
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

            Button {
                showExternalImportSheet = true
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "square.and.arrow.down.on.square")
                    Text("外部曲リスト")
                        .lineLimit(1)
                }
                .font(.caption.weight(.bold))
                .frame(maxWidth: .infinity)
                .frame(height: 36)
                .background(ReEXTheme.surface)
                .foregroundStyle(.white)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(.plain)
        }
    }

    @ViewBuilder
    private var downloadQueueSection: some View {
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
                    downloadJobRow(job)
                }
            }
        }
    }

    private func downloadJobRow(_ job: DownloadJob) -> some View {
        let tintColor: Color = job.errorMessage != nil
            ? ReEXTheme.danger
            : (job.isCompleted ? ReEXTheme.success : ReEXTheme.accent)
        return VStack(alignment: .leading, spacing: 4) {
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
                .tint(tintColor)
                .animation(.linear(duration: 0.14), value: job.progress)
            HStack(spacing: 6) {
                Text(job.errorMessage ?? job.statusText)
                    .font(.caption2)
                    .foregroundStyle(job.errorMessage != nil ? ReEXTheme.danger : ReEXTheme.textSecondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if !job.speedText.isEmpty && !job.isCompleted && job.errorMessage == nil {
                    Text(job.speedText)
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(ReEXTheme.accent)
                        .lineLimit(1)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(ReEXTheme.surface)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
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
