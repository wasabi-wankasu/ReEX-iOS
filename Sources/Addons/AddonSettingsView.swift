// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import SwiftUI
import UniformTypeIdentifiers

struct AddonSettingsView: View {
    @ObservedObject private var addonManager = ReEXAddonManager.shared
    @Environment(\.dismiss) private var dismiss

    @State private var showFileImporter = false
    @State private var editingAddon: InstalledReEXAddon?
    @State private var bannerMessage: String?
    @State private var isErrorBanner = false

    private var allowedTypes: [UTType] {
        var types: [UTType] = [.json, .data]
        if let custom = UTType(filenameExtension: "reexpack") {
            types.insert(custom, at: 0)
        }
        return types
    }

    var body: some View {
        NavigationStack {
            List {
                if let msg = bannerMessage {
                    Section {
                        HStack(spacing: 8) {
                            Image(systemName: isErrorBanner ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                                .foregroundStyle(isErrorBanner ? ReEXTheme.danger : ReEXTheme.success)
                            Text(msg)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.white)
                        }
                    }
                    .listRowBackground(ReEXTheme.surfaceElevated)
                }

                Section {
                    Button {
                        showFileImporter = true
                    } label: {
                        Label(".reexpack パックを読み込む", systemImage: "plus.circle.fill")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(ReEXTheme.accent)
                    }

                    Button {
                        addonManager.loadAndActivateAll()
                        bannerMessage = "Documents/Addons/ を再スキャンしました"
                        isErrorBanner = false
                    } label: {
                        Label("Addons フォルダを再スキャン", systemImage: "arrow.clockwise")
                            .font(.subheadline)
                            .foregroundStyle(.white)
                    }
                } header: {
                    Text("追加コンテンツのインポート")
                } footer: {
                    Text("iOS「ファイル」アプリで .reexpack をタップして Re:EX で開くか、Documents/Addons/ へ配置するだけで機能を追加できます。認証情報はパックに含めず端末内 Keychain に安全保存されます。")
                }
                .listRowBackground(ReEXTheme.surface)

                Section("インストール済み (\(addonManager.installedAddons.count))") {
                    if addonManager.installedAddons.isEmpty {
                        Text("追加コンテンツはまだありません")
                            .font(.caption)
                            .foregroundStyle(ReEXTheme.textSecondary)
                    } else {
                        ForEach(addonManager.installedAddons) { item in
                            VStack(alignment: .leading, spacing: 8) {
                                HStack(spacing: 10) {
                                    Image(systemName: item.manifest.iconName)
                                        .font(.title3)
                                        .foregroundStyle(Color(hex: item.manifest.accentHex))
                                        .frame(width: 28)

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.manifest.name)
                                            .font(.subheadline.weight(.bold))
                                            .foregroundStyle(.white)
                                        Text("\(item.manifest.kind.targetModuleLabel) · v\(item.manifest.version)")
                                            .font(.caption2)
                                            .foregroundStyle(ReEXTheme.textSecondary)
                                    }

                                    Spacer()

                                    Toggle("", isOn: Binding(
                                        get: { item.isEnabled },
                                        set: { addonManager.setEnabled($0, for: item.id) }
                                    ))
                                    .labelsHidden()
                                    .tint(ReEXTheme.accent)
                                }

                                if !item.manifest.subtitle.isEmpty {
                                    Text(item.manifest.subtitle)
                                        .font(.caption)
                                        .foregroundStyle(ReEXTheme.textSecondary)
                                }

                                HStack(spacing: 12) {
                                    if item.manifest.kind != .galleryCollector {
                                        Button {
                                            editingAddon = item
                                        } label: {
                                            Label("接続先・認証を設定", systemImage: "key.fill")
                                                .font(.caption.weight(.semibold))
                                                .foregroundStyle(ReEXTheme.accent)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                    Spacer()
                                    Button(role: .destructive) {
                                        addonManager.removeAddon(id: item.id)
                                    } label: {
                                        Label("削除", systemImage: "trash")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(ReEXTheme.danger)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.vertical, 4)
                        }
                    }
                }
                .listRowBackground(ReEXTheme.surface)
            }
            .scrollContentBackground(.hidden)
            .background(ReEXTheme.background.ignoresSafeArea())
            .navigationTitle("追加コンテンツ (.reexpack)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("閉じる") { dismiss() }
                        .foregroundStyle(ReEXTheme.accent)
                }
            }
            .fileImporter(isPresented: $showFileImporter, allowedContentTypes: allowedTypes) { result in
                switch result {
                case .success(let url):
                    do {
                        let imported = try addonManager.importPackFile(from: url)
                        bannerMessage = "\(imported.count) 件の追加コンテンツを読み込みました"
                        isErrorBanner = false
                    } catch {
                        bannerMessage = "読み込みエラー: \(error.localizedDescription)"
                        isErrorBanner = true
                    }
                case .failure(let err):
                    bannerMessage = err.localizedDescription
                    isErrorBanner = true
                }
            }
            .sheet(item: $editingAddon) { item in
                AddonCredentialsEditorSheet(addon: item)
            }
        }
    }
}

private struct AddonCredentialsEditorSheet: View {
    let addon: InstalledReEXAddon
    @Environment(\.dismiss) private var dismiss
    @State private var creds: ReEXAddonCredentials = ReEXAddonCredentials()

    var body: some View {
        NavigationStack {
            Form {
                Section("接続先・認証設定（端末 Keychain 保存）") {
                    TextField("サーバー Base URL (https://...)", text: $creds.baseURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("API トークン（任意）", text: $creds.apiToken)
                    TextField("管理者ユーザー名（任意）", text: $creds.adminUsername)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("管理者パスワード（任意）", text: $creds.adminPassword)
                }
            }
            .navigationTitle("\(addon.manifest.name) 接続設定")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("キャンセル") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存") {
                        ReEXAddonCredentialsStore.save(creds, addonID: addon.id)
                        ReEXAddonManager.shared.loadAndActivateAll()
                        ReEXToastManager.shared.show("接続設定を保存しました")
                        dismiss()
                    }
                    .fontWeight(.bold)
                }
            }
            .onAppear {
                creds = ReEXAddonCredentialsStore.load(addonID: addon.id)
            }
        }
    }
}
