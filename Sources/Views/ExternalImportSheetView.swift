// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import SwiftUI
import SwiftData
import UIKit

struct ExternalImportSheetView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @EnvironmentObject private var downloadManager: DownloadManager
    @EnvironmentObject private var preferences: AppPreferences

    @ObservedObject private var importer = StreamingImportService.shared

    let initialURL: String

    @State private var inputMode: Int = 0 // 0 = URL, 1 = Text list
    @State private var urlText: String = ""
    @State private var listText: String = ""
    @State private var playlistName: String = ""
    @State private var createPlaylist = true
    @State private var tracks: [ImportedExternalTrack] = []
    @State private var completedBanner: String?

    init(initialURL: String = "") {
        self.initialURL = initialURL
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                headerControls

                if let banner = completedBanner {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(ReEXTheme.success)
                        Text(banner)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                        Spacer()
                    }
                    .padding(12)
                    .background(ReEXTheme.surfaceElevated)
                }

                if importer.isExtracting || importer.isMatching {
                    VStack(spacing: 10) {
                        if importer.isMatching {
                            ProgressView(value: importer.progress)
                                .tint(ReEXTheme.accent)
                        } else {
                            ProgressView()
                                .tint(ReEXTheme.accent)
                        }
                        Text(importer.statusText)
                            .font(.caption)
                            .foregroundStyle(ReEXTheme.textSecondary)
                    }
                    .padding(24)
                    Spacer()
                } else if tracks.isEmpty {
                    emptyHintView
                } else {
                    trackPreviewList
                }
            }
            .background(ReEXTheme.background.ignoresSafeArea())
            .navigationTitle("外部サービスからインポート")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("閉じる") { dismiss() }
                        .foregroundStyle(ReEXTheme.textSecondary)
                }
                if !tracks.isEmpty {
                    let selectedReady = tracks.filter { $0.isSelected && $0.matchedSource != nil }.count
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("一括保存 (\(selectedReady))") {
                            enqueueMatchedTracks()
                        }
                        .fontWeight(.bold)
                        .foregroundStyle(ReEXTheme.accent)
                        .disabled(selectedReady == 0)
                    }
                }
            }
            .onAppear {
                if !initialURL.isEmpty && urlText.isEmpty {
                    urlText = initialURL
                    Task { await runURLImport() }
                }
            }
        }
    }

    private var headerControls: some View {
        VStack(spacing: 10) {
            Picker("入力方式", selection: $inputMode) {
                Text("リンク (Spotify / Apple / Amazon)").tag(0)
                Text("曲名テキスト貼り付け").tag(1)
            }
            .pickerStyle(.segmented)

            if inputMode == 0 {
                HStack(spacing: 8) {
                    TextField("Spotify / Apple Music / Amazon Music のURL", text: $urlText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.subheadline)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(ReEXTheme.surfaceElevated)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                    Button {
                        if let paste = UIPasteboard.general.string {
                            urlText = paste.trimmingCharacters(in: .whitespacesAndNewlines)
                        }
                    } label: {
                        Image(systemName: "doc.on.clipboard")
                            .padding(9)
                            .background(ReEXTheme.surfaceElevated)
                            .foregroundStyle(ReEXTheme.accent)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                }

                Button {
                    Task { await runURLImport() }
                } label: {
                    Label("曲リストを取得して YT Music で自動照合", systemImage: "sparkles")
                        .font(.subheadline.weight(.bold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(ReEXTheme.accentGradient)
                        .foregroundStyle(.black)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .disabled(urlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || importer.isExtracting || importer.isMatching)
            } else {
                TextEditor(text: $listText)
                    .frame(height: 86)
                    .font(.caption.monospaced())
                    .padding(6)
                    .background(ReEXTheme.surfaceElevated)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(alignment: .topLeading) {
                        if listText.isEmpty {
                            Text("1行1曲で貼り付け（例: アイドル - YOASOBI）")
                                .font(.caption)
                                .foregroundStyle(ReEXTheme.textSecondary)
                                .padding(12)
                                .allowsHitTesting(false)
                        }
                    }

                Button {
                    Task { await runTextImport() }
                } label: {
                    Label("テキストから YT Music で自動照合", systemImage: "text.magnifyingglass")
                        .font(.subheadline.weight(.bold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(ReEXTheme.accentGradient)
                        .foregroundStyle(.black)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .disabled(listText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || importer.isMatching)
            }

            if !tracks.isEmpty {
                VStack(spacing: 8) {
                    Toggle("インポートした曲で Re:EX プレイリストを自動作成", isOn: $createPlaylist)
                        .font(.caption.weight(.semibold))
                        .tint(ReEXTheme.accent)

                    if createPlaylist {
                        TextField("プレイリスト名", text: $playlistName)
                            .font(.subheadline)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(ReEXTheme.surfaceElevated)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                }
            }
        }
        .padding(14)
        .background(ReEXTheme.surface)
    }

    private var emptyHintView: some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: "music.note.list")
                .font(.system(size: 40))
                .foregroundStyle(ReEXTheme.accent.opacity(0.8))
            Text("Spotify / Apple Music / Amazon Music 対応")
                .font(.headline)
                .foregroundStyle(.white)
            Text("公開ページ（HTML / JSON-LD / WebView）から曲名・アーティストを取得し、YT Music（フォールバック YouTube）の音源へ自動照合します。\n保存時は元のサービスの正式な曲名・アーティスト名をそのまま採用します。")
                .font(.caption)
                .multilineTextAlignment(.center)
                .foregroundStyle(ReEXTheme.textSecondary)
                .padding(.horizontal, 26)
            if !importer.statusText.isEmpty {
                Text(importer.statusText)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.orange)
                    .padding(.top, 4)
            }
            Spacer()
        }
    }

    private var trackPreviewList: some View {
        List {
            Section("抽出・照合結果 (\(tracks.count)曲)") {
                ForEach($tracks) { $item in
                    HStack(spacing: 10) {
                        Button {
                            item.isSelected.toggle()
                        } label: {
                            Image(systemName: item.isSelected && item.matchedSource != nil ? "checkmark.circle.fill" : "circle")
                                .font(.title3)
                                .foregroundStyle(item.isSelected && item.matchedSource != nil ? ReEXTheme.accent : ReEXTheme.textSecondary)
                        }
                        .buttonStyle(.plain)
                        .disabled(item.matchedSource == nil)

                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.officialTitle)
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                            HStack(spacing: 6) {
                                Text(item.officialArtist.isEmpty ? "Unknown Artist" : item.officialArtist)
                                    .font(.caption)
                                    .foregroundStyle(ReEXTheme.textSecondary)
                                    .lineLimit(1)
                                Spacer()
                                Text(item.matchStatus)
                                    .font(.system(size: 10, weight: .bold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(item.matchedSource != nil ? ReEXTheme.success.opacity(0.2) : ReEXTheme.danger.opacity(0.2))
                                    .foregroundStyle(item.matchedSource != nil ? ReEXTheme.success : ReEXTheme.danger)
                                    .clipShape(Capsule())
                            }
                        }
                    }
                    .listRowBackground(ReEXTheme.surface)
                }
            }
        }
        .scrollContentBackground(.hidden)
    }

    private func runURLImport() async {
        completedBanner = nil
        tracks = []
        let extracted = await importer.extractTracks(from: urlText)
        playlistName = extracted.playlistTitle
        guard !extracted.tracks.isEmpty else { return }
        tracks = await importer.matchTracksToPlayableSources(extracted.tracks)
    }

    private func runTextImport() async {
        completedBanner = nil
        tracks = []
        let extracted = importer.parseTextTrackList(listText, playlistTitle: playlistName.isEmpty ? "インポートプレイリスト" : playlistName)
        if playlistName.isEmpty {
            playlistName = extracted.playlistTitle
        }
        guard !extracted.tracks.isEmpty else { return }
        tracks = await importer.matchTracksToPlayableSources(extracted.tracks)
    }

    private func enqueueMatchedTracks() {
        let ready = tracks.filter { $0.isSelected && $0.matchedSource != nil }
        guard !ready.isEmpty else { return }

        var targetPlaylistUID: String? = nil
        if createPlaylist {
            let trimmedName = playlistName.trimmingCharacters(in: .whitespacesAndNewlines)
            let pl = PlaylistItem(name: trimmedName.isEmpty ? "インポートプレイリスト" : trimmedName)
            modelContext.insert(pl)
            try? modelContext.save()
            targetPlaylistUID = pl.uid
        }

        for item in ready {
            guard let src = item.matchedSource else { continue }
            downloadManager.enqueueOnlineItem(
                src,
                mode: .audio,
                audioFormat: preferences.defaultAudioFormat,
                playlistUID: targetPlaylistUID,
                preferredOfficialTitle: item.officialTitle,
                preferredOfficialArtist: item.officialArtist
            )
        }

        completedBanner = "\(ready.count) 曲のダウンロードを開始しました"
        Task {
            try? await Task.sleep(nanoseconds: 1_100_000_000)
            dismiss()
        }
    }
}
