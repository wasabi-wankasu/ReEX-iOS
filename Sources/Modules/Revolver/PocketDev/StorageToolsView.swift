// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import SwiftUI

struct StorageToolsView: View {
    @ObservedObject var vm: BrowserViewModel
    @State private var subTab = 0 // 0: Editor, 1: Snapshots, 2: Diff Monitor
    @State private var searchText = ""
    @State private var editingEntry: StorageEntry?
    @State private var isAddingNew = false
    @State private var snapshotName = ""

    var filteredEntries: [StorageEntry] {
        if searchText.isEmpty { return vm.storageEntries }
        return vm.storageEntries.filter {
            $0.key.localizedCaseInsensitiveContains(searchText) ||
            $0.value.localizedCaseInsensitiveContains(searchText)
        }
    }

    var body: some View {
        VStack(spacing: 8) {
            Picker("モード", selection: $subTab) {
                Text("エディタ").tag(0)
                Text("セーブスロット").tag(1)
                Text("差分ログ (\(vm.storageDiffs.count))").tag(2)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 12)
            .padding(.top, 8)

            if subTab == 0 {
                storageEditorSection
            } else if subTab == 1 {
                snapshotsSection
            } else {
                diffMonitorSection
            }
        }
        .onAppear { vm.refreshStorage() }
        .sheet(item: $editingEntry) { entry in
            StructuredValueEditorSheet(
                title: entry.key,
                key: entry.key,
                initialValue: entry.value,
                isKeyEditable: false,
                showReloadButton: true
            ) { k, v, reload in
                vm.setStorageValue(key: k, value: v, reloadAfter: reload)
            }
        }
        .sheet(isPresented: $isAddingNew) {
            StructuredValueEditorSheet(
                title: "新規キー追加",
                key: "",
                initialValue: "{}",
                isKeyEditable: true,
                showReloadButton: true
            ) { k, v, reload in
                vm.setStorageValue(key: k, value: v, reloadAfter: reload)
            }
        }
    }

    private var storageEditorSection: some View {
        VStack(spacing: 6) {
            HStack {
                Picker("Area", selection: $vm.storageArea) {
                    ForEach(StorageArea.allCases) { area in
                        Text(area.shortLabel).tag(area)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 150)
                .onChange(of: vm.storageArea) { _ in vm.refreshStorage() }

                Spacer()

                Button { vm.refreshStorage() } label: {
                    Image(systemName: "arrow.clockwise")
                }
                Button {
                    isAddingNew = true
                } label: {
                    Image(systemName: "plus.circle.fill")
                }
                Button(role: .destructive) {
                    vm.clearCurrentStorage()
                } label: {
                    Image(systemName: "trash")
                }
            }
            .padding(.horizontal, 12)

            TextField("キーや値で検索...", text: $searchText)
                .textFieldStyle(.roundedBorder)
                .padding(.horizontal, 12)

            List {
                if filteredEntries.isEmpty {
                    Text("データがありません")
                        .foregroundColor(.secondary)
                        .font(.caption)
                } else {
                    ForEach(filteredEntries) { entry in
                        Button {
                            editingEntry = entry
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(entry.key)
                                        .font(.caption.bold())
                                        .foregroundColor(.primary)
                                    if let node = JSONNode.parse(from: entry.value), node.isContainer {
                                        Text(node.typeBadge)
                                            .font(.system(size: 9, weight: .bold))
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1)
                                            .background(Color.blue.opacity(0.15))
                                            .foregroundColor(.blue)
                                            .clipShape(Capsule())
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.caption2)
                                        .foregroundColor(.secondary)
                                }
                                Text(entry.value)
                                    .font(.caption2.monospaced())
                                    .foregroundColor(.secondary)
                                    .lineLimit(2)
                            }
                        }
                        .swipeActions {
                            Button(role: .destructive) {
                                vm.deleteStorageKey(entry.key)
                            } label: {
                                Label("削除", systemImage: "trash")
                            }
                        }
                    }
                }
            }
            .listStyle(.plain)
        }
    }

    private var snapshotsSection: some View {
        VStack(spacing: 8) {
            HStack {
                TextField("スロット名 (例: ガチャ前)", text: $snapshotName)
                    .textFieldStyle(.roundedBorder)
                Button("保存") {
                    vm.saveSnapshot(name: snapshotName)
                    snapshotName = ""
                }
                .buttonStyle(.borderedProminent)
            }
            .padding(.horizontal, 12)

            List {
                if vm.snapshots.isEmpty {
                    Text("スナップショットはまだありません")
                        .font(.caption)
                        .foregroundColor(.secondary)
                } else {
                    ForEach(vm.snapshots) { snap in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(snap.name)
                                    .font(.subheadline.bold())
                                Spacer()
                                Button("復元") {
                                    vm.restoreSnapshot(snap, reloadAfter: true)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                            Text("Local: \(snap.localStorage.count)件 / Session: \(snap.sessionStorage.count)件")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                            Text(snap.url)
                                .font(.caption2)
                                .foregroundColor(.blue)
                                .lineLimit(1)
                        }
                        .swipeActions {
                            Button(role: .destructive) {
                                vm.deleteSnapshot(snap)
                            } label: {
                                Label("削除", systemImage: "trash")
                            }
                        }
                    }
                }
            }
            .listStyle(.plain)
        }
    }

    private var diffMonitorSection: some View {
        VStack(spacing: 6) {
            HStack {
                Text("リアルタイム書き換え監視")
                    .font(.caption.bold())
                    .foregroundColor(.secondary)
                Spacer()
                Button("ログ消去") {
                    vm.storageDiffs.removeAll()
                }
                .font(.caption)
            }
            .padding(.horizontal, 12)

            List(vm.storageDiffs) { diff in
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(diff.action.uppercased())
                            .font(.system(size: 10, weight: .bold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(diff.action == "set" ? Color.green.opacity(0.2) : Color.red.opacity(0.2))
                            .clipShape(Capsule())
                        Text(diff.key)
                            .font(.caption.bold())
                        Spacer()
                        Text(diff.timestamp, style: .time)
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                    if let oldVal = diff.oldValue {
                        Text("- \(oldVal)")
                            .font(.caption2.monospaced())
                            .foregroundColor(.red)
                            .lineLimit(2)
                    }
                    if let newVal = diff.newValue {
                        Text("+ \(newVal)")
                            .font(.caption2.monospaced())
                            .foregroundColor(.green)
                            .lineLimit(2)
                    }
                }
            }
            .listStyle(.plain)
        }
    }
}
