// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import SwiftUI

/// iOS「ファイル」アプリ風の階層フォルダ選択シート（ファイル移動・/watch 保存先指定の両方で共用）
struct LibraryFolderPickerSheet: View {
    let title: String
    let confirmButtonTitle: String
    let excludedURLs: [URL]
    let accent: Color
    let allowResetToAuto: Bool
    let onSelect: (URL) -> Void
    let onResetToAuto: (() -> Void)?

    @Environment(\.dismiss) private var dismiss

    @State private var currentDir: URL
    @State private var pathStack: [URL]
    @State private var subfolders: [LibraryWork] = []
    @State private var showNewFolderAlert: Bool = false
    @State private var newFolderName: String = ""

    init(
        title: String = "移動先を選択",
        confirmButtonTitle: String = "ここに移動",
        excludedURLs: [URL] = [],
        accent: Color = .blue,
        initialDir: URL? = nil,
        allowResetToAuto: Bool = false,
        onSelect: @escaping (URL) -> Void,
        onResetToAuto: (() -> Void)? = nil
    ) {
        self.title = title
        self.confirmButtonTitle = confirmButtonTitle
        self.excludedURLs = excludedURLs
        self.accent = accent
        self.allowResetToAuto = allowResetToAuto
        self.onSelect = onSelect
        self.onResetToAuto = onResetToAuto

        let root = StorageManager.shared.libraryDir.standardizedFileURL
        let start = (initialDir ?? root).standardizedFileURL
        var stack: [URL] = [root]
        if start.path.hasPrefix(root.path + "/") {
            let rel = String(start.path.dropFirst(root.path.count + 1))
            var cur = root
            for comp in rel.split(separator: "/") {
                cur = cur.appendingPathComponent(String(comp), isDirectory: true)
                stack.append(cur)
            }
        }
        _currentDir = State(initialValue: stack.last ?? root)
        _pathStack = State(initialValue: stack)
    }

    private var isAtRoot: Bool {
        pathStack.count <= 1
    }

    private var currentDisplayName: String {
        isAtRoot ? "ライブラリ" : currentDir.lastPathComponent
    }

    private var breadcrumbText: String {
        if isAtRoot { return "ライブラリ" }
        let names = pathStack.dropFirst().map { $0.lastPathComponent }
        return (["ライブラリ"] + names).joined(separator: " › ")
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // 階層パンくず＆戻るバー
                HStack(spacing: 8) {
                    if !isAtRoot {
                        Button {
                            goBack()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "chevron.left")
                                Text("戻る")
                            }
                            .font(.subheadline.weight(.semibold))
                        }
                    }
                    Text(breadcrumbText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.head)
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Color.secondary.opacity(0.08))

                // フォルダ一覧
                if subfolders.isEmpty {
                    VStack(spacing: 10) {
                        Spacer()
                        Image(systemName: "folder")
                            .font(.system(size: 40))
                            .foregroundStyle(.secondary.opacity(0.6))
                        Text("このフォルダ内にサブフォルダはありません")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Text("下のボタンで「\(currentDisplayName)」を選択できます")
                            .font(.caption)
                            .foregroundStyle(.secondary.opacity(0.8))
                        Spacer()
                    }
                    .frame(maxWidth: .infinity)
                } else {
                    List {
                        ForEach(subfolders) { folder in
                            Button {
                                enterFolder(folder.url)
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "folder.fill")
                                        .font(.title2)
                                        .foregroundStyle(accent)
                                        .frame(width: 32)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(folder.name)
                                            .font(.body.weight(.medium))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        Text("\(folder.itemCount) 項目")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.tertiary)
                                }
                                .padding(.vertical, 4)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .listStyle(.plain)
                }

                // 下部アクションバー
                VStack(spacing: 8) {
                    Divider()
                    VStack(spacing: 8) {
                        Button {
                            onSelect(currentDir)
                            dismiss()
                        } label: {
                            HStack {
                                Image(systemName: "folder.badge.checkmark")
                                Text("\(confirmButtonTitle)（\(currentDisplayName)）")
                                    .fontWeight(.bold)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(accent)

                        if allowResetToAuto, let onResetToAuto {
                            Button {
                                onResetToAuto()
                                dismiss()
                            } label: {
                                Text("自動（作品名フォルダ）に戻す")
                                    .font(.subheadline.weight(.semibold))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 6)
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                }
                .background(.ultraThinMaterial)
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("キャンセル") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        newFolderName = ""
                        showNewFolderAlert = true
                    } label: {
                        Image(systemName: "folder.badge.plus")
                    }
                }
            }
            .onAppear { reloadSubfolders() }
            .alert("新規フォルダを作成", isPresented: $showNewFolderAlert) {
                TextField("フォルダ名", text: $newFolderName)
                Button("キャンセル", role: .cancel) {}
                Button("作成") {
                    let trimmed = newFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return }
                    if let created = try? StorageManager.shared.createFolder(in: currentDir, name: trimmed) {
                        reloadSubfolders()
                        enterFolder(created)
                    }
                }
            }
        }
        .tint(accent)
        .presentationDetents([.medium, .large])
    }

    private func reloadSubfolders() {
        let excludedPaths = Set(excludedURLs.map { $0.standardizedFileURL.path })
        let items = StorageManager.shared.listWorks(in: currentDir)
        subfolders = items.filter { item in
            guard item.isDirectory else { return false }
            let p = item.url.standardizedFileURL.path
            return !excludedPaths.contains(where: { ex in p == ex || p.hasPrefix(ex + "/") })
        }
    }

    private func enterFolder(_ url: URL) {
        withAnimation(.easeInOut(duration: 0.2)) {
            let std = url.standardizedFileURL
            pathStack.append(std)
            currentDir = std
            reloadSubfolders()
        }
    }

    private func goBack() {
        guard pathStack.count > 1 else { return }
        withAnimation(.easeInOut(duration: 0.2)) {
            pathStack.removeLast()
            currentDir = pathStack.last ?? StorageManager.shared.libraryDir.standardizedFileURL
            reloadSubfolders()
        }
    }
}
