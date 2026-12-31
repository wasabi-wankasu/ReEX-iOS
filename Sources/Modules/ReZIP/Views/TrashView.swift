// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import SwiftUI

struct TrashView: View {
    @ObservedObject var vm: ReaderViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var items: [LibraryWork] = []
    @State private var showEmptyConfirm: Bool = false

    private var accent: Color { vm.settings.accentColor }

    var body: some View {
        NavigationStack {
            Group {
                if items.isEmpty {
                    ContentUnavailableView(
                        "ゴミ箱は空です",
                        systemImage: "trash",
                        description: Text("目次内で削除したファイルはここに移動されます。")
                    )
                } else {
                    List {
                        ForEach(items) { item in
                            HStack(spacing: 12) {
                                Image(systemName: item.isDirectory ? "folder.fill" : "doc.zipper")
                                    .font(.title3)
                                    .foregroundStyle(.secondary)
                                    .frame(width: 34)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(item.name)
                                        .font(.subheadline.weight(.semibold))
                                        .lineLimit(1)
                                    Text(ByteCountFormatter.string(fromByteCount: item.totalBytes, countStyle: .file))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                            }
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) {
                                    try? StorageManager.shared.deleteWork(at: item.url)
                                    reload()
                                } label: {
                                    Label("完全に削除", systemImage: "trash.slash")
                                }
                                Button {
                                    restoreItem(item)
                                } label: {
                                    Label("戻す", systemImage: "arrow.uturn.backward")
                                }
                                .tint(accent)
                            }
                            .contextMenu {
                                Button { restoreItem(item) } label: {
                                    Label("ライブラリへ戻す", systemImage: "arrow.uturn.backward")
                                }
                                Button(role: .destructive) {
                                    try? StorageManager.shared.deleteWork(at: item.url)
                                    reload()
                                } label: {
                                    Label("完全に削除", systemImage: "trash.slash")
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("ゴミ箱")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if !items.isEmpty {
                        Button("空にする", role: .destructive) {
                            showEmptyConfirm = true
                        }
                        .foregroundStyle(.red)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("閉じる") { dismiss() }
                }
            }
            .alert("ゴミ箱を空にしますか？", isPresented: $showEmptyConfirm) {
                Button("キャンセル", role: .cancel) {}
                Button("すべて完全に削除", role: .destructive) {
                    StorageManager.shared.emptyTrash()
                    reload()
                    vm.showToast("ゴミ箱を空にしました")
                }
            } message: {
                Text("ゴミ箱内のすべてのファイルが完全に削除され、元に戻せなくなります。")
            }
            .onAppear { reload() }
        }
        .tint(accent)
    }

    private func reload() {
        items = StorageManager.shared.listTrash()
    }

    private func restoreItem(_ item: LibraryWork) {
        do {
            _ = try StorageManager.shared.moveItem(at: item.url, to: StorageManager.shared.libraryDir)
            vm.refreshAllLists()
            reload()
            vm.showToast("「\(item.name)」をライブラリへ戻しました")
        } catch {
            vm.errorMessage = "復元に失敗しました: \(error.localizedDescription)"
        }
    }
}
