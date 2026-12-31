// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import SwiftUI
import SwiftData

/// Allows users to inspect and customize every app's system folder names and relative paths (`Documents/Paths.json`),
/// with optional automatic relocation of existing files.
struct SystemPathsSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @EnvironmentObject private var player: PlayerManager
    @ObservedObject private var pathConfig = AppPathConfig.shared

    @State private var moveFilesOnChange = true
    @State private var editingKey: SystemPathKey? = nil
    @State private var editingGroupRoot: AppFolderGroup? = nil
    @State private var draftPath = ""
    @State private var showResetConfirm = false
    @State private var toastText: String? = nil

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    if let toastText {
                        HStack(spacing: 8) {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(ReEXTheme.accent)
                            Text(toastText)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(ReEXTheme.accent)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .background(ReEXTheme.accent.opacity(0.14))
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }

                    // Top Controls Card
                    VStack(alignment: .leading, spacing: 10) {
                        ReEXToggle(
                            title: "パス変更時に既存ファイルを自動移動",
                            subtitle: "ON: フォルダ名/パスを変えると中身も新しい場所へ安全に移動します",
                            isOn: $moveFilesOnChange
                        )

                        Divider().overlay(Color.white.opacity(0.06))

                        HStack(spacing: 8) {
                            Button {
                                player.savePlaybackState()
                                AppPreferences.shared.persistToFile()
                                EqualizerSettings.shared.persistToFile()
                                DataFolderService.shared.saveAutoBackupSnapshot(context: modelContext, force: true)
                                _ = DataFolderService.shared.syncLyricsFiles(context: modelContext)
                                pathConfig.saveToDisk()
                                toastText = "全管理ファイル（library / playback / stats / eq / lyrics / Paths.json）を最新書き出ししました"
                            } label: {
                                Label("全ファイル同期", systemImage: "arrow.triangle.2.circlepath")
                                    .font(.caption.weight(.bold))
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 38)
                                    .background(ReEXTheme.accentGradient)
                                    .foregroundStyle(.black)
                                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                            }
                            .buttonStyle(.plain)

                            Button {
                                showResetConfirm = true
                            } label: {
                                Label("デフォルトに戻す", systemImage: "arrow.counterclockwise")
                                    .font(.caption.weight(.bold))
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 38)
                                    .background(ReEXTheme.surfaceElevated)
                                    .foregroundStyle(ReEXTheme.warning)
                                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }

                        Text("設定ファイル: Documents/Paths.json（ファイルアプリから直接編集・再読込も可能）")
                            .font(.caption2)
                            .foregroundStyle(ReEXTheme.textSecondary)
                    }
                    .padding(12)
                    .background(ReEXTheme.surface)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

                    // App-Separated Folder Groups
                    ForEach(AppFolderGroup.allCases) { group in
                        let keys = SystemPathKey.allCases.filter { $0.group == group }
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text(group.rawValue)
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(ReEXTheme.accent)
                                Spacer()
                                Button {
                                    let sample = keys.first.map { pathConfig.relativePath(for: $0) } ?? group.defaultRootName
                                    draftPath = sample.split(separator: "/").first.map(String.init) ?? group.defaultRootName
                                    editingGroupRoot = group
                                } label: {
                                    Label("親フォルダ名変更", systemImage: "folder.badge.gearshape")
                                        .font(.caption2.weight(.bold))
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                        .background(ReEXTheme.surfaceElevated)
                                        .foregroundStyle(ReEXTheme.accent)
                                        .clipShape(Capsule())
                                }
                                .buttonStyle(.plain)
                            }

                            ForEach(keys) { key in
                                let currentPath = pathConfig.relativePath(for: key)
                                Button {
                                    draftPath = currentPath
                                    editingKey = key
                                } label: {
                                    HStack(spacing: 8) {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(key.displayName)
                                                .font(.caption.weight(.semibold))
                                                .foregroundStyle(.white)
                                            Text("Documents/\(currentPath)")
                                                .font(.caption2.monospaced())
                                                .foregroundStyle(ReEXTheme.textSecondary)
                                                .lineLimit(1)
                                                .truncationMode(.middle)
                                        }
                                        Spacer()
                                        Image(systemName: "pencil")
                                            .font(.caption)
                                            .foregroundStyle(ReEXTheme.accent)
                                    }
                                    .padding(.vertical, 6)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                if key != keys.last {
                                    Divider().overlay(Color.white.opacity(0.06))
                                }
                            }
                        }
                        .padding(12)
                        .background(ReEXTheme.surface)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 10)
            }
            .background(ReEXTheme.background.ignoresSafeArea())
            .navigationTitle("システムフォルダ・パス設定")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("再読込") {
                        pathConfig.reloadFromDisk()
                        toastText = "Paths.json を再読み込みしました"
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(ReEXTheme.textSecondary)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("閉じる") { dismiss() }
                        .foregroundStyle(ReEXTheme.accent)
                }
            }
            .alert(
                editingKey?.displayName ?? "パスを変更",
                isPresented: Binding(
                    get: { editingKey != nil },
                    set: { if !$0 { editingKey = nil } }
                )
            ) {
                TextField("Documents からの相対パス (例: ReEX/Media)", text: $draftPath)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("変更") {
                    if let key = editingKey {
                        do {
                            let updated = try pathConfig.updatePath(for: key, to: draftPath, moveExistingFiles: moveFilesOnChange)
                            toastText = "\(key.displayName) → Documents/\(updated) に変更しました"
                        } catch {
                            toastText = "変更失敗: \(error.localizedDescription)"
                        }
                    }
                    editingKey = nil
                }
                Button("キャンセル", role: .cancel) { editingKey = nil }
            } message: {
                Text("Documents フォルダからの相対パスを指定してください（スラッシュ / で階層指定できます）。")
            }
            .alert(
                "\(editingGroupRoot?.rawValue ?? "") の親フォルダ名を変更",
                isPresented: Binding(
                    get: { editingGroupRoot != nil },
                    set: { if !$0 { editingGroupRoot = nil } }
                )
            ) {
                TextField("親フォルダ名 (例: Music)", text: $draftPath)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("一括変更") {
                    if let grp = editingGroupRoot {
                        do {
                            try pathConfig.renameAppGroupRoot(grp, to: draftPath, moveExistingFiles: moveFilesOnChange)
                            toastText = "\(grp.rawValue) の親フォルダ名を一括変更しました"
                        } catch {
                            toastText = "変更失敗: \(error.localizedDescription)"
                        }
                    }
                    editingGroupRoot = nil
                }
                Button("キャンセル", role: .cancel) { editingGroupRoot = nil }
            } message: {
                Text("このアプリに属するすべてのシステムフォルダの親フォルダ名をまとめて変更します。")
            }
            .alert("すべてのパスをデフォルトに戻しますか？", isPresented: $showResetConfirm) {
                Button("デフォルトに戻す", role: .destructive) {
                    do {
                        try pathConfig.resetAllToDefaults(moveExistingFiles: moveFilesOnChange)
                        toastText = "すべてのシステムフォルダパスをデフォルトに戻しました"
                    } catch {
                        toastText = "リセット失敗: \(error.localizedDescription)"
                    }
                }
                Button("キャンセル", role: .cancel) {}
            }
        }
    }
}
