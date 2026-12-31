// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import SwiftUI
import UIKit

struct ReZIPSettingsView: View {
    @ObservedObject var vm: ReaderViewModel
    @ObservedObject private var lockManager = LockManager.shared
    @Environment(\.dismiss) private var dismiss

    @State private var accentColorState: Color = .blue
    @State private var currentIconName: String? = UIApplication.shared.alternateIconName
    @State private var showPasscodeSetup: Bool = false

    private let presetHexes = ["#6366F1", "#8B5CF6", "#0A84FF", "#10B981", "#F59E0B", "#F43F5E"]

    private let iconOptions: [(id: String?, label: String, resource: String)] = [
        (nil, "Default", "AppIcon"),
        ("Icon1", "Icon 1", "Icon1"),
        ("Icon2", "Icon 2", "Icon2"),
        ("Icon3", "Icon 3", "Icon3"),
        ("Icon4", "Icon 4", "Icon4"),
        ("Icon5", "Icon 5", "Icon5"),
    ]

    var body: some View {
        NavigationStack {
            Form {
                Section("外観・テーマ") {
                    Picker("背景テーマ", selection: $vm.settings.theme) {
                        ForEach(AppTheme.allCases) { t in
                            Text(t.displayName).tag(t)
                        }
                    }
                    .pickerStyle(.segmented)

                    VStack(alignment: .leading, spacing: 10) {
                        Text("アクセントカラー")
                            .font(.subheadline)
                        HStack(spacing: 12) {
                            ForEach(presetHexes, id: \.self) { hex in
                                Circle()
                                    .fill(Color(hex: hex))
                                    .frame(width: 28, height: 28)
                                    .overlay(
                                        Circle()
                                            .stroke(Color.primary, lineWidth: vm.settings.accentHex.uppercased() == hex ? 2.5 : 0)
                                    )
                                    .onTapGesture {
                                        withAnimation(.spring(response: 0.3, dampingFraction: 0.75)) {
                                            vm.settings.accentHex = hex
                                            accentColorState = Color(hex: hex)
                                        }
                                    }
                            }
                            Spacer()
                            ColorPicker("", selection: $accentColorState, supportsOpacity: false)
                                .labelsHidden()
                                .onChange(of: accentColorState) { _, newColor in
                                    vm.settings.accentHex = newColor.toHex()
                                }
                        }
                    }
                    .padding(.vertical, 4)
                }

                if hasAlternateIconsConfigured {
                    Section {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 12) {
                                ForEach(iconOptions, id: \.resource) { opt in
                                    let isSelected = currentIconName == opt.id
                                    VStack(spacing: 6) {
                                        appIconPreview(resourceName: opt.resource)
                                            .frame(width: 56, height: 56)
                                            .clipShape(RoundedRectangle(cornerRadius: 13))
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 13)
                                                    .stroke(isSelected ? vm.settings.accentColor : Color.secondary.opacity(0.25), lineWidth: isSelected ? 2.5 : 1)
                                            )
                                        Text(opt.label)
                                            .font(.caption2.weight(isSelected ? .bold : .regular))
                                            .foregroundStyle(isSelected ? vm.settings.accentColor : .secondary)
                                    }
                                    .onTapGesture {
                                        applyAppIcon(opt.id)
                                    }
                                }
                            }
                            .padding(.vertical, 6)
                        }
                    } header: {
                        Text("アプリアイコン切替")
                    } footer: {
                        Text("リポジトリの Resources/AppIcons/ に 1024×1024 PNG を差し替えてビルドすると自作アイコンに置き換わります。")
                    }
                }

                Section("ロックフォルダ・セキュリティ") {
                    Button {
                        showPasscodeSetup = true
                    } label: {
                        Label(
                            lockManager.hasPasscode ? "パスコードを変更" : "パスコードを設定",
                            systemImage: "key.fill"
                        )
                    }

                    Toggle("Face ID / Touch ID を併用", isOn: $lockManager.useBiometrics)

                    if !lockManager.unlockedSessionPaths.isEmpty {
                        Button("解除中のフォルダを今すぐ再ロック") {
                            lockManager.relockAll()
                            vm.showToast("すべてのロックフォルダを再施錠しました")
                        }
                        .foregroundStyle(.orange)
                    }
                }

                Section("リーダー・アニメーション") {
                    Picker("ページめくり演出", selection: $vm.settings.pageTurnStyle) {
                        ForEach(PageTurnStyle.allCases) { style in
                            Text(style.displayName).tag(style)
                        }
                    }

                    Picker("メニュー表示アニメーション", selection: $vm.settings.menuAnim) {
                        ForEach(MenuAnimStyle.allCases) { style in
                            Text(style.displayName).tag(style)
                        }
                    }

                    Toggle("ピンチズーム＆ダブルタップ拡大", isOn: $vm.settings.pinchZoomEnabled)

                    Picker("綴じ方向", selection: $vm.settings.readingDirection) {
                        ForEach(ReadingDirection.allCases) { dir in
                            Text(dir.displayName).tag(dir)
                        }
                    }

                    Toggle("iPad で見開き表示", isOn: $vm.settings.iPadSpreadEnabled)
                    if vm.settings.iPadSpreadEnabled {
                        Toggle("見開き時に 1 ページ目を表紙表示", isOn: $vm.settings.spreadFirstPageSingle)
                    }
                }

                Section("リモート通信設定") {
                    Picker("リモート ZIP 通信方式", selection: $vm.settings.fetchMode) {
                        ForEach(FetchMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }

                    Picker("Range（省メモリ）読込", selection: $vm.settings.rangePolicy) {
                        ForEach(RangePolicy.allCases) { policy in
                            Text(policy.displayName).tag(policy)
                        }
                    }

                    if vm.settings.rangePolicy == .threshold {
                        Stepper("しきい値: \(vm.settings.thresholdMB) MB", value: $vm.settings.thresholdMB, in: 10...2000, step: 50)
                    }

                    TextField("カスタム API ベース URL (任意)", text: $vm.settings.apiBaseURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                }

                Section("外部連携 URL スキーム") {
                    Text("rezip://open?url=<URL>&mode=stream|download")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }

                Section("キャッシュ") {
                    Button("表紙サムネイルキャッシュをクリア") {
                        ThumbnailService.shared.clearCache()
                        vm.showToast("サムネイルキャッシュを消去しました")
                    }
                }
            }
            .navigationTitle("設定")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完了") { dismiss() }
                        .fontWeight(.bold)
                }
            }
            .onAppear {
                accentColorState = vm.settings.accentColor
                currentIconName = UIApplication.shared.alternateIconName
            }
            .sheet(isPresented: $showPasscodeSetup) {
                PasscodeSheetView(mode: .setup, accent: vm.settings.accentColor) {
                    vm.showToast("パスコードを設定しました")
                }
            }
        }
    }

    @ViewBuilder
    private func appIconPreview(resourceName: String) -> some View {
        if let url = Bundle.main.url(forResource: resourceName, withExtension: "png"),
           let uiImg = UIImage(contentsOfFile: url.path) {
            Color.clear
                .overlay {
                    Image(uiImage: uiImg)
                        .resizable()
                        .scaledToFill()
                }
                .clipped()
        } else {
            ZStack {
                Color.secondary.opacity(0.2)
                Image(systemName: "app.fill")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var hasAlternateIconsConfigured: Bool {
        guard let icons = Bundle.main.object(forInfoDictionaryKey: "CFBundleIcons") as? [String: Any],
              let alternates = icons["CFBundleAlternateIcons"] as? [String: Any] else {
            return false
        }
        return !alternates.isEmpty
    }

    private func applyAppIcon(_ iconName: String?) {
        guard UIApplication.shared.supportsAlternateIcons, hasAlternateIconsConfigured else {
            vm.showToast("この環境ではアプリアイコン切替に未対応です")
            return
        }
        UIApplication.shared.setAlternateIconName(iconName) { error in
            Task { @MainActor in
                if let error {
                    vm.errorMessage = "アイコン変更エラー: \(error.localizedDescription)"
                } else {
                    currentIconName = iconName
                    vm.showToast("アプリアイコンを変更しました")
                }
            }
        }
    }
}
