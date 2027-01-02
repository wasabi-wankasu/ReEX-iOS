// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import UIKit
import SwiftUI
import SwiftData
import UniformTypeIdentifiers

struct SettingsView: View {
    private enum BackupFileImportKind {
        case zip
        case json
    }

    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var preferences: AppPreferences
    @EnvironmentObject private var player: PlayerManager

    @State private var showEqualizer = false
    @State private var showSpatialAudio = false
    @State private var showTitleCleanup = false
    @State private var showAddons = false
    @State private var showPathsSettings = false
    @ObservedObject private var addonManager = ReEXAddonManager.shared
    @ObservedObject private var spatial = SpatialAudioSettings.shared
    @State private var creatorJSONURL = ""
    @State private var creatorRawJSON = ""
    @State private var exportedJSON = ""
    @State private var showExportSheet = false
    @State private var showPasteBackupSheet = false
    @State private var pasteBackupJSONText = ""
    @State private var showBackupFileImporter = false
    @State private var backupFileImportKind: BackupFileImportKind = .zip
    @State private var includeCookiesInZip = false
    @State private var isArchiveBusy = false
    @State private var archiveProgress: ArchiveTransferProgress? = nil
    @State private var lastExportedZipURL: URL? = nil
    @State private var backupJSONCount: Int = 0
    @State private var statusMessage: String?
    @State private var cookieText = CookieStore.load()
    @State private var cookiesEnabled = CookieStore.isEnabled
    @State private var showCookieBrowser = false
    @State private var domainCounts: [(domain: String, count: Int)] = CookieStore.savedDomainCounts()
    @State private var storage = StorageBreakdown()
    @State private var isRepairing = false
    @State private var isRepairingVideos = false
    @State private var videoRepairProgress: String? = nil

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    if let statusMessage {
                        HStack(spacing: 8) {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(ReEXTheme.accent)
                            Text(statusMessage)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(ReEXTheme.accent)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .background(ReEXTheme.accent.opacity(0.14))
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .transition(.opacity.combined(with: .move(edge: .top)))
                        .task(id: statusMessage) {
                            try? await Task.sleep(nanoseconds: 2_800_000_000)
                            withAnimation(.easeOut(duration: 0.25)) {
                                self.statusMessage = nil
                            }
                        }
                    }

                    // 0. Spatial Audio, Title Cleanup & Dynamic Add-on Packs (.reexpack)
                    settingsCard(title: "立体音響・曲名整理・追加コンテンツ") {
                        Button {
                            showSpatialAudio = true
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "hifispeaker.2.fill")
                                    .foregroundStyle(spatial.isEnabled ? ReEXTheme.accent : ReEXTheme.textSecondary)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("立体音響 (5.1ch 仮想サラウンド)")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.white)
                                    Text(spatial.isEnabled ? "ON: \(spatial.preset.rawValue)" : "OFF（音楽・ローカルMP4動画に対応）")
                                        .font(.caption2)
                                        .foregroundStyle(ReEXTheme.textSecondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption)
                                    .foregroundStyle(ReEXTheme.textSecondary)
                            }
                            .frame(minHeight: 42)
                        }
                        .buttonStyle(.plain)

                        Divider().overlay(Color.white.opacity(0.06))

                        Button {
                            showTitleCleanup = true
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "wand.and.stars")
                                    .foregroundStyle(ReEXTheme.accent)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("曲名の一括クリーニング")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.white)
                                    Text("ノイズ除去・iTunes/YT Music/MusicBrainz照合・実ファイル名同期")
                                        .font(.caption2)
                                        .foregroundStyle(ReEXTheme.textSecondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption)
                                    .foregroundStyle(ReEXTheme.textSecondary)
                            }
                            .frame(minHeight: 42)
                        }
                        .buttonStyle(.plain)

                        Divider().overlay(Color.white.opacity(0.06))

                        Button {
                            showAddons = true
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "puzzlepiece.extension.fill")
                                    .foregroundStyle(ReEXTheme.accent)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("追加コンテンツ (.reexpack)")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.white)
                                    Text("導入済み: \(addonManager.installedAddons.count) 件 · ファイルから後付け追加")
                                        .font(.caption2)
                                        .foregroundStyle(ReEXTheme.textSecondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption)
                                    .foregroundStyle(ReEXTheme.textSecondary)
                            }
                            .frame(minHeight: 42)
                        }
                        .buttonStyle(.plain)
                    }

                    // 1. Playback & Download Settings (with Custom ReEXToggle!)
                    settingsCard(title: "再生・ダウンロード基本設定") {
                        HStack {
                            Text("基本ダウンロード音質")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                            Spacer()
                            Picker("", selection: $preferences.defaultAudioFormat) {
                                ForEach(AudioOutputFormat.allCases) { fmt in
                                    Text(fmt.rawValue).tag(fmt)
                                }
                            }
                            .tint(ReEXTheme.accent)
                        }
                        .frame(minHeight: 42)

                        Divider().overlay(Color.white.opacity(0.06))

                        HStack {
                            Text("基本ダウンロード画質")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                            Spacer()
                            Picker("", selection: $preferences.defaultVideoQuality) {
                                ForEach(VideoQualityOption.allCases) { q in
                                    Text(q.rawValue).tag(q)
                                }
                            }
                            .tint(ReEXTheme.accent)
                        }
                        .frame(minHeight: 42)

                        Divider().overlay(Color.white.opacity(0.06))

                        ReEXToggle(title: "動画もジャケット表示を基本にする", isOn: $preferences.openVideosAsJacketByDefault)
                        Divider().overlay(Color.white.opacity(0.06))
                        ReEXToggle(
                            title: "ストリーミングは最初から動画付きで再生",
                            subtitle: "ON: 動画タブへ0秒切替 / OFF: 音声のみで最速・通信節約（動画タブ時に切替）",
                            isOn: $preferences.streamWithVideoByDefault
                        )
                        Divider().overlay(Color.white.opacity(0.06))
                        ReEXToggle(title: "シャッフル再生に動画を含める", isOn: $preferences.includeVideosInMusicShuffle)
                        Divider().overlay(Color.white.opacity(0.06))
                        ReEXToggle(title: "同期歌詞を自動取得・表示", isOn: $preferences.lyricsEnabled)
                        Divider().overlay(Color.white.opacity(0.06))
                        ReEXToggle(title: "オフラインモード（ローカルのみ）", isOn: $preferences.offlineModeEnabled)
                        Divider().overlay(Color.white.opacity(0.06))
                        ReEXToggle(
                            title: "自動ラウドネス揃え (-14 LUFS)",
                            subtitle: "曲ごとの元音量差を自動で均一化",
                            isOn: $preferences.autoLoudnessNormalizationEnabled
                        ) { _ in
                            player.applyCurrentTrackGain()
                        }
                        Divider().overlay(Color.white.opacity(0.06))
                        ReEXToggle(
                            title: "エンドレス自動キュー再生",
                            subtitle: "キュー終端でプレイリスト/全体/関連曲から自動補充",
                            isOn: $preferences.endlessQueueEnabled
                        )
                        Divider().overlay(Color.white.opacity(0.06))
                        ReEXToggle(
                            title: "省電力・低発熱モード",
                            subtitle: "OLED黒背景・立体音響エコDSP・裏タブ/WebView休止・10秒無音休止・自動同期間引き",
                            isOn: $preferences.powerSaverModeEnabled
                        )
                        Divider().overlay(Color.white.opacity(0.06))
                        ReEXToggle(
                            title: "省電力時、オンライン動画を最大720pに制限",
                            subtitle: "ストリーミング動画再生時の発熱とバッテリー消費を大幅削減",
                            isOn: $preferences.limitOnlineVideoTo720pInPowerSaver
                        )
                        Divider().overlay(Color.white.opacity(0.06))
                        ReEXToggle(
                            title: "ロック画面のジャケット全画面表示を防ぐ",
                            subtitle: "ロック画面をコンパクト再生・停止コントロールに固定（バッテリーも節約）",
                            isOn: $preferences.hideLockScreenArtwork
                        )
                        Divider().overlay(Color.white.opacity(0.06))

                        Button {
                            showEqualizer = true
                        } label: {
                            HStack {
                                Label("イコライザー (6バンド)", systemImage: "slider.vertical.3")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.white)
                                Spacer()
                                Text(EqualizerSettings.shared.isEnabled ? EqualizerSettings.shared.preset.rawValue : "OFF")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(EqualizerSettings.shared.isEnabled ? ReEXTheme.accent : ReEXTheme.textSecondary)
                                Image(systemName: "chevron.right")
                                    .font(.caption)
                                    .foregroundStyle(ReEXTheme.textSecondary)
                            }
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }

                    // 2. Storage Breakdown & Cache Cleaner
                    settingsCard(title: "ストレージ管理・自動修復") {
                        HStack {
                            Text("Re:EX 合計使用量")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(.white)
                            Spacer()
                            Text(StorageBreakdown.formatBytes(storage.totalBytes))
                                .font(.subheadline.monospacedDigit().weight(.bold))
                                .foregroundStyle(ReEXTheme.accent)
                        }

                        storageBar

                        VStack(spacing: 6) {
                            storageRow(color: ReEXTheme.accent, label: "音楽ファイル", bytes: storage.audioBytes)
                            storageRow(color: Color(hex: 0x7B61FF), label: "動画ファイル", bytes: storage.videoBytes)
                            storageRow(color: ReEXTheme.success, label: "ジャケット・アイコン", bytes: storage.artworkBytes)
                            storageRow(color: ReEXTheme.warning, label: "一時キャッシュ", bytes: storage.cacheBytes)
                        }
                        .padding(.vertical, 4)

                        Divider().overlay(Color.white.opacity(0.06))

                        HStack(spacing: 8) {
                            Button {
                                LibraryMaintenanceService.shared.clearTemporaryCaches()
                                Task {
                                    storage = await LibraryMaintenanceService.shared.computeStorageBreakdown()
                                    statusMessage = "一時キャッシュを掃除しました"
                                }
                            } label: {
                                Label("キャッシュ掃除", systemImage: "trash.slash")
                                    .font(.caption.weight(.bold))
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 40)
                                    .background(ReEXTheme.surfaceElevated)
                                    .foregroundStyle(ReEXTheme.accent)
                                    .clipShape(RoundedRectangle(cornerRadius: 10))
                            }
                            .buttonStyle(.plain)

                            Button {
                                isRepairing = true
                                Task {
                                    let n = await LibraryMaintenanceService.shared.runDailyAutoRepairIfNeeded(
                                        context: modelContext,
                                        force: true
                                    )
                                    storage = await LibraryMaintenanceService.shared.computeStorageBreakdown()
                                    isRepairing = false
                                    statusMessage = n > 0
                                        ? "\(n)件の曲データ（長さ・チャンネル名）を修復しました"
                                        : "修復が必要なデータはありませんでした（毎日自動チェック中）"
                                }
                            } label: {
                                HStack(spacing: 4) {
                                    if isRepairing { ProgressView().scaleEffect(0.7).tint(.black) }
                                    Text("今すぐ修復")
                                }
                                .font(.caption.weight(.bold))
                                .frame(maxWidth: .infinity)
                                .frame(height: 40)
                                .background(ReEXTheme.accentGradient)
                                .foregroundStyle(.black)
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                            }
                            .buttonStyle(.plain)
                            .disabled(isRepairing)
                        }

                        Button {
                            guard !isRepairingVideos else { return }
                            isRepairingVideos = true
                            videoRepairProgress = "保存済み動画のコーデックを検査中..."
                            Task {
                                let result = await LibraryMaintenanceService.shared.repairIncompatibleVideos(
                                    context: modelContext
                                ) { msg in
                                    videoRepairProgress = msg
                                }
                                storage = await LibraryMaintenanceService.shared.computeStorageBreakdown()
                                isRepairingVideos = false
                                videoRepairProgress = nil
                                let summary = result.repaired > 0
                                    ? "黒画面動画 \(result.repaired)件 をiOS互換H.264に修復しました"
                                    : "検査完了（\(result.checked)件すべて正常再生可能な動画です）"
                                ReEXToastManager.shared.show(summary, icon: "film.stack")
                                statusMessage = summary
                            }
                        } label: {
                            HStack(spacing: 8) {
                                if isRepairingVideos {
                                    ProgressView()
                                        .scaleEffect(0.78)
                                        .tint(ReEXTheme.accent)
                                } else {
                                    Image(systemName: "film.stack")
                                        .foregroundStyle(ReEXTheme.accent)
                                }
                                Text(isRepairingVideos ? (videoRepairProgress ?? "黒画面動画を修復中...") : "黒画面・再生不可の動画を検出して修復")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                Spacer()
                            }
                            .padding(.horizontal, 12)
                            .frame(minHeight: 44)
                            .background(ReEXTheme.surfaceElevated)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .stroke(ReEXTheme.accent.opacity(0.28), lineWidth: 0.8)
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(isRepairingVideos)

                        Text("曲の長さズレや「- Topic」の修復は1日1回自動実行。VP9/AV1等の黒画面動画もDL時に自動変換されます。")
                            .font(.caption2)
                            .foregroundStyle(ReEXTheme.textSecondary)
                    }

                    // 3. Data Migration, Uncompressed ZIP Backup & JSON Restore
                    settingsCard(title: "データ移行・完全バックアップ / 復元") {
                        if let prog = archiveProgress, isArchiveBusy {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(prog.phase)
                                        .font(.caption.weight(.bold))
                                        .foregroundStyle(ReEXTheme.accent)
                                    Spacer()
                                    Text("\(prog.completedFiles) / \(max(prog.totalFiles, 1))")
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(ReEXTheme.textSecondary)
                                }
                                ProgressView(value: prog.fraction)
                                    .tint(ReEXTheme.accent)
                                HStack {
                                    Text(prog.currentFileName)
                                        .font(.caption2)
                                        .foregroundStyle(.white.opacity(0.85))
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    Spacer()
                                    if prog.totalBytes > 0 {
                                        Text("\(StorageBreakdown.formatBytes(prog.processedBytes)) / \(StorageBreakdown.formatBytes(prog.totalBytes))")
                                            .font(.caption2.monospacedDigit())
                                            .foregroundStyle(ReEXTheme.textSecondary)
                                    }
                                }
                            }
                            .padding(10)
                            .background(ReEXTheme.surfaceElevated)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }

                        // Full Uncompressed (STORE) ZIP Export & Import
                        HStack(spacing: 8) {
                            Button {
                                guard !isArchiveBusy else { return }
                                isArchiveBusy = true
                                Task {
                                    defer {
                                        isArchiveBusy = false
                                        archiveProgress = nil
                                    }
                                    do {
                                        let url = try await FullBackupArchiveService.shared.exportFullUncompressedBackup(
                                            context: modelContext,
                                            includeCookies: includeCookiesInZip
                                        ) { prog in
                                            archiveProgress = prog
                                        }
                                        lastExportedZipURL = url
                                        backupJSONCount = DataFolderService.shared.listBackupJSONFiles().count
                                        storage = await LibraryMaintenanceService.shared.computeStorageBreakdown()
                                        let msg = "無圧縮ZIP書き出し完了: \(url.lastPathComponent)"
                                        statusMessage = msg
                                        ReEXToastManager.shared.show(msg, icon: "archivebox.fill")
                                    } catch {
                                        statusMessage = "ZIP書き出し失敗: \(error.localizedDescription)"
                                    }
                                }
                            } label: {
                                Label("無圧縮ZIP書き出し", systemImage: "archivebox.fill")
                                    .font(.caption.weight(.bold))
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 42)
                                    .background(ReEXTheme.accentGradient)
                                    .foregroundStyle(.black)
                                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .disabled(isArchiveBusy)

                            Button {
                                guard !isArchiveBusy else { return }
                                backupFileImportKind = .zip
                                showBackupFileImporter = true
                            } label: {
                                Label("ZIPから全復元", systemImage: "square.and.arrow.down.on.square")
                                    .font(.caption.weight(.bold))
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 42)
                                    .background(ReEXTheme.surfaceElevated)
                                    .foregroundStyle(ReEXTheme.accent)
                                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .stroke(ReEXTheme.accent.opacity(0.35), lineWidth: 1)
                                    )
                            }
                            .buttonStyle(.plain)
                            .disabled(isArchiveBusy)
                        }

                        if let zipURL = lastExportedZipURL, FileManager.default.fileExists(atPath: zipURL.path) {
                            ShareLink(item: zipURL) {
                                Label("書き出したZIPを共有 / 別場所へ保存 (\(zipURL.lastPathComponent))", systemImage: "square.and.arrow.up")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(ReEXTheme.success)
                                    .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
                                    .padding(.horizontal, 10)
                                    .background(ReEXTheme.success.opacity(0.12))
                                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }

                        ReEXToggle(
                            title: "ZIP書き出しに認証Cookieも含める",
                            subtitle: "端末移行用（他人と共有するZIPではOFF推奨）",
                            isOn: $includeCookiesInZip
                        )

                        Divider().overlay(Color.white.opacity(0.06))

                        // Backup JSON Import Options
                        Button {
                            guard !isArchiveBusy else { return }
                            backupFileImportKind = .json
                            showBackupFileImporter = true
                        } label: {
                            Label("ファイルからバックアップJSONをインポート", systemImage: "doc.badge.arrow.up")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(ReEXTheme.accent)
                                .frame(maxWidth: .infinity, minHeight: 42, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(isArchiveBusy)

                        Divider().overlay(Color.white.opacity(0.06))

                        Button {
                            guard !isArchiveBusy else { return }
                            if let latest = DataFolderService.shared.findLatestValidBackupJSON() {
                                do {
                                    let report = try CreatorJSONService.shared.importLibraryJSON(
                                        from: latest.data,
                                        context: modelContext
                                    )
                                    DataFolderService.shared.saveAutoBackupSnapshot(context: modelContext, force: true)
                                    statusMessage = "\(latest.url.lastPathComponent) から\(report.summaryText)"
                                    ReEXToastManager.shared.show(report.summaryText, icon: "checkmark.circle.fill")
                                } catch {
                                    statusMessage = "JSON復元失敗: \(error.localizedDescription)"
                                }
                            } else {
                                statusMessage = "ReEXBackup フォルダに有効なバックアップJSONが見つかりませんでした"
                            }
                        } label: {
                            HStack {
                                Label("ReEXBackup フォルダの最新JSONから復元", systemImage: "clock.arrow.circlepath")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.white)
                                Spacer()
                                if backupJSONCount > 0 {
                                    Text("\(backupJSONCount)件")
                                        .font(.caption2.weight(.bold))
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 3)
                                        .background(ReEXTheme.accent.opacity(0.2))
                                        .foregroundStyle(ReEXTheme.accent)
                                        .clipShape(Capsule())
                                }
                            }
                            .frame(maxWidth: .infinity, minHeight: 42, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(isArchiveBusy)

                        Divider().overlay(Color.white.opacity(0.06))

                        Button {
                            pasteBackupJSONText = ""
                            showPasteBackupSheet = true
                        } label: {
                            Label("バックアップJSONを貼り付けて復元", systemImage: "doc.on.clipboard")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity, minHeight: 42, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(isArchiveBusy)

                        Divider().overlay(Color.white.opacity(0.06))

                        Button {
                            do {
                                let url = try DataFolderService.shared.exportBackupToFolder(context: modelContext)
                                backupJSONCount = DataFolderService.shared.listBackupJSONFiles().count
                                statusMessage = "バックアップ保存完了: \(url.lastPathComponent)"
                            } catch {
                                statusMessage = "バックアップ失敗: \(error.localizedDescription)"
                            }
                        } label: {
                            Label("ReEXBackup フォルダにJSONを保存", systemImage: "externaldrive.badge.plus")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(ReEXTheme.accent)
                                .frame(maxWidth: .infinity, minHeight: 42, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        Divider().overlay(Color.white.opacity(0.06))

                        Button {
                            do {
                                exportedJSON = try CreatorJSONService.shared.exportLibraryJSON(context: modelContext)
                                showExportSheet = true
                            } catch {
                                statusMessage = "エクスポート失敗: \(error.localizedDescription)"
                            }
                        } label: {
                            Label("全UID・トラック・作者情報をJSON表示", systemImage: "square.and.arrow.up")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity, minHeight: 42, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        Divider().overlay(Color.white.opacity(0.06))

                        Button {
                            Task {
                                let count = await DataFolderService.shared.syncDataFolders(context: modelContext)
                                storage = await LibraryMaintenanceService.shared.computeStorageBreakdown()
                                statusMessage = count > 0
                                    ? "\(count)件の新しいメディアをライブラリに取り込みました"
                                    : "新しいファイルはありませんでした（ReEXImport / ReEXMedia をスキャン済み）"
                            }
                        } label: {
                            Label("データフォルダを今すぐスキャン", systemImage: "folder.badge.gearshape")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(ReEXTheme.accent)
                                .frame(maxWidth: .infinity, minHeight: 42, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        Divider().overlay(Color.white.opacity(0.06))

                        Button {
                            showPathsSettings = true
                        } label: {
                            HStack {
                                Label("システムフォルダ名・パス設定 (アプリ別)", systemImage: "folder.badge.person.crop")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.white)
                                Spacer()
                                Text("Paths.json")
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(ReEXTheme.accent)
                                Image(systemName: "chevron.right")
                                    .font(.caption)
                                    .foregroundStyle(ReEXTheme.textSecondary)
                            }
                            .frame(maxWidth: .infinity, minHeight: 42, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        Text("全アプリのデータ（ReEX / Revolver / ReZIP / ReTube / ReWatch / ReVoice）をアプリ別フォルダへ整理し、歌詞(.lrc)・UserJS(.user.js)・ブックマーク・再生状態・統計もすべてファイルとして管理します。フォルダ名や相対パスも上の設定から自由に変更できます。")
                            .font(.caption2)
                            .foregroundStyle(ReEXTheme.textSecondary)
                    }

                    // 4. Auth Cookies
                    settingsCard(title: "Web 認証 Cookie 設定") {
                        ReEXToggle(title: "ダウンロード時に Cookie を使用", isOn: $cookiesEnabled) { val in
                            CookieStore.isEnabled = val
                        }

                        Button {
                            showCookieBrowser = true
                        } label: {
                            Label("内蔵ブラウザでログインして Cookie を取得", systemImage: "safari")
                                .font(.caption.weight(.bold))
                                .frame(maxWidth: .infinity)
                                .frame(height: 40)
                                .background(ReEXTheme.surfaceElevated)
                                .foregroundStyle(ReEXTheme.accent)
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                        }
                        .buttonStyle(.plain)

                        if !domainCounts.isEmpty {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("取得済み Cookie:")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(ReEXTheme.success)
                                ForEach(domainCounts, id: \.domain) { item in
                                    Text("• \(item.domain): \(item.count) 件")
                                        .font(.caption2)
                                        .foregroundStyle(ReEXTheme.textSecondary)
                                }
                            }
                        }

                        TextEditor(text: $cookieText)
                            .frame(height: 76)
                            .font(.caption2.monospaced())
                            .scrollContentBackground(.hidden)
                            .background(ReEXTheme.surfaceElevated)
                            .clipShape(RoundedRectangle(cornerRadius: 8))

                        HStack {
                            Button("Cookie を保存") {
                                do {
                                    try CookieStore.save(cookieText)
                                    cookiesEnabled = true
                                    domainCounts = CookieStore.savedDomainCounts()
                                    statusMessage = "Cookie を保存しました"
                                } catch {
                                    statusMessage = "Cookie 保存失敗: \(error.localizedDescription)"
                                }
                            }
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(ReEXTheme.accent)
                            .frame(minHeight: 40)
                            Spacer()
                            Button("削除", role: .destructive) {
                                CookieStore.delete()
                                cookieText = ""
                                cookiesEnabled = false
                                domainCounts = []
                                statusMessage = "Cookie を削除しました"
                            }
                            .font(.subheadline.weight(.semibold))
                            .frame(minHeight: 40)
                        }
                    }

                    // 5. Creator JSON Import
                    settingsCard(title: "作者情報 JSON インポート") {
                        TextField("リモートJSON URL (https://.../creators.json)", text: $creatorJSONURL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .padding(10)
                            .background(ReEXTheme.surfaceElevated)
                            .clipShape(RoundedRectangle(cornerRadius: 8))

                        Button("URLから作者JSONを取得") {
                            Task {
                                do {
                                    let n = try await CreatorJSONService.shared.fetchCreatorsFromRemoteJSON(
                                        urlString: creatorJSONURL,
                                        context: modelContext
                                    )
                                    statusMessage = "\(n)件の作者情報を取得・更新しました"
                                } catch {
                                    statusMessage = "取得失敗: \(error.localizedDescription)"
                                }
                            }
                        }
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(ReEXTheme.accent)
                        .frame(minHeight: 40)
                        .disabled(creatorJSONURL.isEmpty)
                    }

                    // 6. URL Schemes
                    settingsCard(title: "拡張連携 & URL スキーム") {
                        HStack {
                            Text("URL 取得").font(.caption).foregroundStyle(ReEXTheme.textSecondary)
                            Spacer()
                            Text("reex://open?url=...").font(.caption.monospaced()).foregroundStyle(.white)
                        }
                        HStack {
                            Text("UID 直接再生").font(.caption).foregroundStyle(ReEXTheme.textSecondary)
                            Spacer()
                            Text("reex://play?uid=...").font(.caption.monospaced()).foregroundStyle(.white)
                        }
                        HStack {
                            Text("フォルダ取込").font(.caption).foregroundStyle(ReEXTheme.textSecondary)
                            Spacer()
                            Text("reex://import").font(.caption.monospaced()).foregroundStyle(.white)
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 12)
            }
            .background(ReEXTheme.background.ignoresSafeArea())
            .navigationTitle("設定")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("閉じる") { dismiss() }
                        .foregroundStyle(ReEXTheme.accent)
                }
            }
            .task {
                backupJSONCount = DataFolderService.shared.listBackupJSONFiles().count
                storage = await LibraryMaintenanceService.shared.computeStorageBreakdown()
            }
            .fileImporter(
                isPresented: $showBackupFileImporter,
                allowedContentTypes: backupFileImportKind == .zip ? [.zip, .json] : [.json, .zip],
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .failure(let error):
                    statusMessage = "ファイル選択エラー: \(error.localizedDescription)"
                case .success(let urls):
                    guard let pickedURL = urls.first else { return }
                    let ext = pickedURL.pathExtension.lowercased()
                    if ext == "zip" || (ext != "json" && backupFileImportKind == .zip) {
                        isArchiveBusy = true
                        Task {
                            defer {
                                isArchiveBusy = false
                                archiveProgress = nil
                            }
                            do {
                                let report = try await FullBackupArchiveService.shared.importFullBackupArchive(
                                    from: pickedURL,
                                    context: modelContext
                                ) { prog in
                                    archiveProgress = prog
                                }
                                backupJSONCount = DataFolderService.shared.listBackupJSONFiles().count
                                storage = await LibraryMaintenanceService.shared.computeStorageBreakdown()
                                cookieText = CookieStore.load()
                                cookiesEnabled = CookieStore.isEnabled
                                domainCounts = CookieStore.savedDomainCounts()
                                statusMessage = report.summaryText
                                ReEXToastManager.shared.show(report.summaryText, icon: "checkmark.circle.fill")
                            } catch {
                                statusMessage = "ZIP復元失敗: \(error.localizedDescription)"
                            }
                        }
                    } else {
                        do {
                            let report = try CreatorJSONService.shared.importLibraryJSON(
                                from: pickedURL,
                                context: modelContext
                            )
                            DataFolderService.shared.saveAutoBackupSnapshot(context: modelContext, force: true)
                            backupJSONCount = DataFolderService.shared.listBackupJSONFiles().count
                            statusMessage = report.summaryText
                            ReEXToastManager.shared.show(report.summaryText, icon: "checkmark.circle.fill")
                        } catch {
                            statusMessage = "JSON復元失敗: \(error.localizedDescription)"
                        }
                    }
                }
            }
            .sheet(isPresented: $showPasteBackupSheet) {
                NavigationStack {
                    VStack(spacing: 12) {
                        Text("バックアップJSONの内容をそのまま貼り付けて「復元を実行」を押すと、作品と作者の紐付け・プレイリスト・フォルダ・再生履歴を復元します。")
                            .font(.caption)
                            .foregroundStyle(ReEXTheme.textSecondary)
                            .frame(maxWidth: .infinity, alignment: .leading)

                        TextEditor(text: $pasteBackupJSONText)
                            .font(.caption2.monospaced())
                            .scrollContentBackground(.hidden)
                            .padding(8)
                            .background(ReEXTheme.surfaceElevated)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                        HStack(spacing: 10) {
                            Button {
                                if let pasted = UIPasteboard.general.string {
                                    pasteBackupJSONText = pasted
                                }
                            } label: {
                                Label("貼り付け", systemImage: "doc.on.clipboard")
                                    .font(.caption.weight(.bold))
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 44)
                                    .background(ReEXTheme.surfaceElevated)
                                    .foregroundStyle(.white)
                                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }
                            .buttonStyle(.plain)

                            Button {
                                guard let data = pasteBackupJSONText.data(using: .utf8), !data.isEmpty else {
                                    statusMessage = "JSONテキストが空です"
                                    return
                                }
                                do {
                                    let report = try CreatorJSONService.shared.importLibraryJSON(
                                        from: data,
                                        context: modelContext
                                    )
                                    DataFolderService.shared.saveAutoBackupSnapshot(context: modelContext, force: true)
                                    backupJSONCount = DataFolderService.shared.listBackupJSONFiles().count
                                    showPasteBackupSheet = false
                                    statusMessage = report.summaryText
                                    ReEXToastManager.shared.show(report.summaryText, icon: "checkmark.circle.fill")
                                } catch {
                                    statusMessage = "JSON復元失敗: \(error.localizedDescription)"
                                }
                            } label: {
                                Label("復元を実行", systemImage: "arrow.counterclockwise.circle.fill")
                                    .font(.caption.weight(.bold))
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 44)
                                    .background(ReEXTheme.accentGradient)
                                    .foregroundStyle(.white)
                                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .disabled(pasteBackupJSONText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                    .padding()
                    .background(ReEXTheme.background.ignoresSafeArea())
                    .navigationTitle("バックアップJSONから復元")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("閉じる") { showPasteBackupSheet = false }
                                .foregroundStyle(ReEXTheme.accent)
                        }
                    }
                }
            }
            .sheet(isPresented: $showCookieBrowser, onDismiss: {
                cookieText = CookieStore.load()
                cookiesEnabled = CookieStore.isEnabled
                domainCounts = CookieStore.savedDomainCounts()
            }) {
                CookieBrowserView()
            }
            .sheet(isPresented: $showEqualizer) {
                EqualizerView()
                    .environmentObject(player)
                    .presentationDetents([.medium, .large])
            }
            .sheet(isPresented: $showSpatialAudio) {
                SpatialAudioSheetView()
                    .presentationDetents([.large])
            }
            .sheet(isPresented: $showTitleCleanup) {
                TitleCleanupSheetView()
            }
            .sheet(isPresented: $showAddons) {
                AddonSettingsView()
            }
            .sheet(isPresented: $showPathsSettings) {
                SystemPathsSettingsView()
                    .environmentObject(player)
            }
            .sheet(isPresented: $showExportSheet) {
                NavigationStack {
                    ScrollView {
                        Text(exportedJSON)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                            .padding()
                    }
                    .navigationTitle("Re:EX JSON エクスポート")
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button("コピー") { UIPasteboard.general.string = exportedJSON }
                        }
                        ToolbarItem(placement: .topBarTrailing) {
                            ShareLink(item: exportedJSON)
                        }
                    }
                }
            }
        }
    }

    private func settingsCard<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.caption.weight(.bold))
                .foregroundStyle(ReEXTheme.accent)
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ReEXTheme.surface)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var storageBar: some View {
        let total = max(Double(storage.totalBytes), 1)
        return GeometryReader { geo in
            HStack(spacing: 2) {
                if storage.audioBytes > 0 {
                    Rectangle().fill(ReEXTheme.accent)
                        .frame(width: max(4, geo.size.width * Double(storage.audioBytes) / total))
                }
                if storage.videoBytes > 0 {
                    Rectangle().fill(Color(hex: 0x7B61FF))
                        .frame(width: max(4, geo.size.width * Double(storage.videoBytes) / total))
                }
                if storage.artworkBytes > 0 {
                    Rectangle().fill(ReEXTheme.success)
                        .frame(width: max(4, geo.size.width * Double(storage.artworkBytes) / total))
                }
                if storage.cacheBytes > 0 {
                    Rectangle().fill(ReEXTheme.warning)
                        .frame(width: max(4, geo.size.width * Double(storage.cacheBytes) / total))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.white.opacity(0.08))
            .clipShape(Capsule())
        }
        .frame(height: 10)
    }

    private func storageRow(color: Color, label: String, bytes: Int64) -> some View {
        HStack(spacing: 8) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(label)
                .font(.caption)
                .foregroundStyle(ReEXTheme.textSecondary)
            Spacer()
            Text(StorageBreakdown.formatBytes(bytes))
                .font(.caption.monospacedDigit().weight(.semibold))
                .foregroundStyle(.white)
        }
    }
}
