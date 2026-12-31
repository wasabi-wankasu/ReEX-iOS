// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import SwiftUI

struct BookmarksHistorySheetView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var vm: BrowserViewModel

    enum Segment: String, CaseIterable, Identifiable {
        case bookmarks = "ブックマーク"
        case history = "履歴"
        var id: String { rawValue }
    }

    @State private var segment: Segment = .bookmarks
    @State private var searchText: String = ""

    private var filteredBookmarks: [BookmarkItem] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return vm.bookmarks }
        return vm.bookmarks.filter {
            $0.title.localizedCaseInsensitiveContains(q) || $0.url.localizedCaseInsensitiveContains(q)
        }
    }

    private var filteredHistory: [HistoryEntry] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return vm.history }
        return vm.history.filter {
            $0.title.localizedCaseInsensitiveContains(q) || $0.url.localizedCaseInsensitiveContains(q)
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("", selection: $segment) {
                    ForEach(Segment.allCases) { s in
                        Text(s.rawValue).tag(s)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)

                if segment == .bookmarks {
                    bookmarksList
                } else {
                    historyList
                }
            }
            .searchable(text: $searchText, prompt: "タイトル・URLで検索")
            .navigationTitle(segment.rawValue)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if segment == .bookmarks {
                        Button {
                            vm.toggleCurrentPageBookmark()
                        } label: {
                            Label(
                                vm.isCurrentPageBookmarked ? "登録済" : "現在頁を追加",
                                systemImage: vm.isCurrentPageBookmarked ? "star.fill" : "star"
                            )
                            .font(.subheadline)
                        }
                    } else if !vm.history.isEmpty {
                        Button("全消去", role: .destructive) {
                            vm.clearHistory()
                        }
                        .font(.subheadline)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("閉じる") { dismiss() }
                }
            }
        }
    }

    private var bookmarksList: some View {
        List {
            if filteredBookmarks.isEmpty {
                Text("ブックマークがありません")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            } else {
                ForEach(filteredBookmarks) { bm in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(bm.title)
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                            Text(bm.url)
                                .font(.caption2)
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                        Button {
                            if let url = URL(string: bm.url) {
                                vm.openNewTab(url: url, switchTo: true)
                                dismiss()
                            }
                        } label: {
                            Image(systemName: "plus.square.on.square")
                                .foregroundColor(.blue)
                        }
                        .buttonStyle(.plain)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        if let url = URL(string: bm.url) {
                            vm.load(url: url)
                            dismiss()
                        }
                    }
                }
                .onDelete { offsets in
                    for idx in offsets {
                        vm.removeBookmark(filteredBookmarks[idx].id)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
    }

    private var historyList: some View {
        List {
            if filteredHistory.isEmpty {
                Text("閲覧履歴がありません")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            } else {
                ForEach(filteredHistory) { item in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title)
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)
                            Text(item.url)
                                .font(.caption2)
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                        Button {
                            if let url = URL(string: item.url) {
                                vm.openNewTab(url: url, switchTo: true)
                                dismiss()
                            }
                        } label: {
                            Image(systemName: "plus.square.on.square")
                                .foregroundColor(.blue)
                        }
                        .buttonStyle(.plain)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        if let url = URL(string: item.url) {
                            vm.load(url: url)
                            dismiss()
                        }
                    }
                }
                .onDelete { offsets in
                    for idx in offsets {
                        vm.removeHistoryEntry(filteredHistory[idx].id)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
    }
}
