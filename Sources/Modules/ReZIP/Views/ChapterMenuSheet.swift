// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import SwiftUI

struct ChapterMenuSheet: View {
    @ObservedObject var vm: ReaderViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var isEditMode: Bool = false
    @State private var selectedIDs: Set<UUID> = []
    @State private var expandedRowID: UUID? = nil

    // ダイアログ状態
    @State private var renameTargetID: UUID? = nil
    @State private var renameText: String = ""
    @State private var showSingleRenameAlert: Bool = false

    @State private var bulkPrefix: String = ""
    @State private var showBulkRenameAlert: Bool = false

    @State private var bundleName: String = ""
    @State private var showBundleShareAlert: Bool = false

    private var theme: AppTheme { vm.settings.theme }
    private var accent: Color { vm.settings.accentColor }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if vm.currentExtractSourceURL != nil {
                    HStack(spacing: 10) {
                        Image(systemName: "tray.and.arrow.down.fill")
                            .foregroundStyle(accent)
                        Text("参照（解凍フォルダ）で閲覧中")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(theme.text)
                        Spacer()
                        Button("ライブラリへ移動") {
                            vm.moveCurrentExtractToLibrary()
                        }
                        .font(.caption.weight(.bold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(accent)
                        .foregroundStyle(.white)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(accent.opacity(0.12))
                }

                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 8) {
                            ForEach(Array(vm.chapters.enumerated()), id: \.element.id) { idx, ch in
                                chapterRow(ch: ch, index: idx)
                                    .id(ch.id)
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                    }
                    .onAppear {
                        if let activeID = vm.activeChapterID {
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                                proxy.scrollTo(activeID, anchor: .center)
                            }
                        }
                    }
                }

                if isEditMode {
                    bulkToolbar
                        .transition(.move(edge: .bottom))
                }
            }
            .background(theme.bg.ignoresSafeArea())
            .navigationTitle(vm.currentWorkTitle.isEmpty ? "話数一覧" : vm.currentWorkTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(isEditMode ? "完了" : "編集") {
                        withAnimation(.spring(response: 0.36, dampingFraction: 0.88)) {
                            isEditMode.toggle()
                            expandedRowID = nil
                            if !isEditMode { selectedIDs.removeAll() }
                        }
                    }
                    .fontWeight(.semibold)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("閉じる") { dismiss() }
                }
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .alert("ファイル名を変更", isPresented: $showSingleRenameAlert) {
            TextField("新しいファイル名", text: $renameText)
            Button("キャンセル", role: .cancel) {}
            Button("変更する") {
                if let id = renameTargetID {
                    vm.renameChapter(id: id, newName: renameText)
                }
            }
        } message: {
            Text("ライブラリ内の実ファイル名を変更します（未解体・リモート時は出力名のみ変更）。")
        }
        .alert("一括リネーム", isPresented: $showBulkRenameAlert) {
            TextField("特定ワード（作品名など）", text: $bulkPrefix)
            Button("キャンセル", role: .cancel) {}
            Button("適用する") {
                vm.bulkRename(ids: selectedIDs, prefix: bulkPrefix)
            }
        } message: {
            let digits = String(max(selectedIDs.count, vm.chapters.count)).count
            Text("選択した \(selectedIDs.count) 話を名前順に「<ワード>_\(String(format: "%0\(digits)d", 1)).zip」へ変換します。")
        }
        .alert("まとめ ZIP を作成して共有", isPresented: $showBundleShareAlert) {
            TextField("まとめZIPのファイル名", text: $bundleName)
            Button("キャンセル", role: .cancel) {}
            Button("作成して共有") {
                let orderedIDs = vm.chapters.filter { selectedIDs.contains($0.id) }.map(\.id)
                Task { await vm.shareChapters(ids: orderedIDs, bundleFileName: bundleName) }
            }
        } message: {
            Text("選択した \(selectedIDs.count) 話を無圧縮（STORE）で 1 つの ZIP にまとめます。")
        }
    }

    @ViewBuilder
    private func chapterRow(ch: ChapterItem, index: Int) -> some View {
        let isCurrent = ch.id == vm.activeChapterID
        let isSelected = selectedIDs.contains(ch.id)
        let isExpanded = !isEditMode && expandedRowID == ch.id

        HStack(spacing: 8) {
            // チェックボックス（編集モード時は高さ不変のまま左から出現）
            if isEditMode {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? accent : theme.muted)
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }

            Text("\(index + 1)")
                .font(.caption.weight(.bold).monospacedDigit())
                .foregroundStyle(accent)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(accent.opacity(0.16))
                .clipShape(RoundedRectangle(cornerRadius: 6))

            Text(ch.name)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(theme.text)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)

            // … を押すとファイル名の横に横スクロール可能なメニューが展開
            if isExpanded {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        actionChip(title: "共有", systemImage: "square.and.arrow.up", isPrimary: true) {
                            Task { await vm.shareChapters(ids: [ch.id], bundleFileName: nil) }
                        }
                        actionChip(title: "名前", systemImage: "pencil") {
                            renameTargetID = ch.id
                            renameText = ch.name
                            showSingleRenameAlert = true
                        }
                        actionChip(title: "削除", systemImage: "trash", isDanger: true) {
                            Task { await vm.deleteChapters(ids: [ch.id]) }
                        }
                        actionChip(title: "読む", systemImage: "book") {
                            dismiss()
                            if index != vm.currentChapterIndex {
                                Task { await vm.loadChapter(at: index, targetPage: 0) }
                            }
                        }
                    }
                }
                .frame(maxWidth: 220)
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }

            if !isEditMode {
                Button {
                    withAnimation(.spring(response: 0.42, dampingFraction: 0.88)) {
                        expandedRowID = (expandedRowID == ch.id) ? nil : ch.id
                    }
                } label: {
                    Image(systemName: isExpanded ? "xmark" : "ellipsis")
                        .font(.caption.weight(.bold))
                        .frame(width: 32, height: 32)
                        .background(isExpanded ? accent.opacity(0.18) : theme.surface)
                        .foregroundStyle(isExpanded ? accent : theme.muted)
                        .clipShape(RoundedRectangle(cornerRadius: 9))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 54) // 通常・編集モードで完全固定
        .background(isSelected ? accent.opacity(0.16) : theme.surface2)
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(isCurrent || isSelected ? accent : Color.white.opacity(0.08), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .contentShape(Rectangle())
        .onTapGesture {
            if isEditMode {
                if selectedIDs.contains(ch.id) { selectedIDs.remove(ch.id) }
                else { selectedIDs.insert(ch.id) }
            } else {
                dismiss()
                if index != vm.currentChapterIndex {
                    Task { await vm.loadChapter(at: index, targetPage: 0) }
                }
            }
        }
    }

    private var bulkToolbar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                let isAll = selectedIDs.count == vm.chapters.count && !vm.chapters.isEmpty
                actionChip(title: isAll ? "全解除" : "全選択", systemImage: isAll ? "circle" : "checkmark.circle") {
                    if isAll { selectedIDs.removeAll() }
                    else { selectedIDs = Set(vm.chapters.map(\.id)) }
                }

                actionChip(title: "一括共有", systemImage: "square.and.arrow.up", isPrimary: true) {
                    guard !selectedIDs.isEmpty else { return }
                    if selectedIDs.count == 1, let only = selectedIDs.first {
                        Task { await vm.shareChapters(ids: [only], bundleFileName: nil) }
                    } else {
                        bundleName = "\(vm.currentWorkTitle)_\(selectedIDs.count)話まとめ.zip"
                        showBundleShareAlert = true
                    }
                }
                .disabled(selectedIDs.isEmpty)

                actionChip(title: "一括リネーム", systemImage: "wand.and.stars") {
                    guard !selectedIDs.isEmpty else { return }
                    bulkPrefix = vm.currentWorkTitle
                    showBulkRenameAlert = true
                }
                .disabled(selectedIDs.isEmpty)

                actionChip(title: "削除", systemImage: "trash", isDanger: true) {
                    let targets = selectedIDs
                    selectedIDs.removeAll()
                    Task { await vm.deleteChapters(ids: targets) }
                }
                .disabled(selectedIDs.isEmpty)

                actionChip(title: "元に戻す", systemImage: "arrow.uturn.backward") {
                    Task { await vm.undo() }
                }
                .disabled(vm.undoStack.isEmpty)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .background(theme.surface)
        .overlay(alignment: .top) {
            Divider()
        }
    }

    private func actionChip(
        title: String,
        systemImage: String,
        isPrimary: Bool = false,
        isDanger: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 10)
                .frame(height: 32)
                .background(
                    isPrimary ? accent : (isDanger ? Color.red.opacity(0.14) : theme.surface)
                )
                .foregroundStyle(
                    isPrimary ? .white : (isDanger ? .red : theme.text)
                )
                .clipShape(RoundedRectangle(cornerRadius: 9))
        }
        .buttonStyle(.plain)
    }
}
