// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import SwiftUI

struct SavesManagerView: View {
    @ObservedObject var vm: ReaderViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var editingRecord: SaveRecord? = nil
    @State private var editTitle: String = ""
    @State private var editWorkKey: String = ""
    @State private var editChapterNo: String = "1"
    @State private var editPageNo: String = "1"

    var body: some View {
        NavigationStack {
            Group {
                if vm.saveRecords.isEmpty {
                    ContentUnavailableView(
                        "セーブデータがありません",
                        systemImage: "bookmark.slash",
                        description: Text("リーダー画面のブックマークボタンから進捗を保存できます。")
                    )
                } else {
                    List {
                        ForEach(vm.saveRecords) { rec in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(rec.title)
                                        .font(.headline)
                                        .lineLimit(1)
                                    Spacer()
                                    Text("\(rec.chapterIndex + 1)話 / \(rec.pageIndex + 1)P")
                                        .font(.caption.weight(.bold).monospacedDigit())
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3)
                                        .background(vm.settings.accentColor.opacity(0.16))
                                        .foregroundStyle(vm.settings.accentColor)
                                        .clipShape(Capsule())
                                }
                                Text("キー: \(rec.workKey)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                if !rec.chapterName.isEmpty {
                                    Text("話名: \(rec.chapterName)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Text("更新: \(rec.updatedAt.formatted(date: .numeric, time: .shortened))")
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.vertical, 4)
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) {
                                    StorageManager.shared.deleteSave(fileName: rec.fileName)
                                    vm.refreshAllLists()
                                } label: {
                                    Label("削除", systemImage: "trash")
                                }
                                Button {
                                    startEditing(rec)
                                } label: {
                                    Label("編集", systemImage: "pencil")
                                }
                                .tint(vm.settings.accentColor)
                            }
                            .onTapGesture {
                                startEditing(rec)
                            }
                        }
                    }
                }
            }
            .navigationTitle("セーブデータ管理")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("閉じる") { dismiss() }
                }
            }
            .sheet(item: $editingRecord) { rec in
                NavigationStack {
                    Form {
                        Section("セーブ内容の変更") {
                            TextField("作品名", text: $editTitle)
                            TextField("判別キー", text: $editWorkKey)
                            TextField("話数（1始まり）", text: $editChapterNo)
                                .keyboardType(.numberPad)
                            TextField("ページ（1始まり）", text: $editPageNo)
                                .keyboardType(.numberPad)
                        }
                    }
                    .navigationTitle("セーブ編集")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button("キャンセル") { editingRecord = nil }
                        }
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("保存") {
                                let ch = max(1, Int(editChapterNo) ?? 1) - 1
                                let pg = max(1, Int(editPageNo) ?? 1) - 1
                                _ = try? StorageManager.shared.writeSave(
                                    workKey: editWorkKey.trimmingCharacters(in: .whitespacesAndNewlines),
                                    title: editTitle.trimmingCharacters(in: .whitespacesAndNewlines),
                                    chapterIndex: ch,
                                    chapterName: rec.chapterName,
                                    pageIndex: pg,
                                    oldFileName: rec.fileName
                                )
                                vm.refreshAllLists()
                                editingRecord = nil
                                vm.showToast("セーブ内容を更新しました")
                            }
                            .fontWeight(.bold)
                        }
                    }
                }
                .presentationDetents([.medium])
            }
        }
        .onAppear { vm.refreshAllLists() }
    }

    private func startEditing(_ rec: SaveRecord) {
        editTitle = rec.title
        editWorkKey = rec.workKey
        editChapterNo = "\(rec.chapterIndex + 1)"
        editPageNo = "\(rec.pageIndex + 1)"
        editingRecord = rec
    }
}
