// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import SwiftUI
import UniformTypeIdentifiers

struct ScriptsAndNetworkView: View {
    @ObservedObject var vm: BrowserViewModel
    @State private var subTab = 0 // 0: Userscripts, 1: Network Monitor

    @State private var isImportingFile = false
    @State private var isAddingScript = false
    @State private var newScriptCode = """
// ==UserScript==
// @name         Sample Helper
// @match        *://*/*
// @run-at       document-end
// ==/UserScript==

console.log('PocketDev Userscript loaded:', location.href);
"""
    @State private var selectedNetLog: NetworkLogEvent?

    var body: some View {
        VStack(spacing: 8) {
            Picker("タブ", selection: $subTab) {
                Text("Userscript (\(vm.userScripts.count))").tag(0)
                Text("通信監視 (\(vm.networkLogs.count))").tag(1)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 12)
            .padding(.top, 8)

            if subTab == 0 {
                scriptsSection
            } else {
                networkSection
            }
        }
        .fileImporter(
            isPresented: $isImportingFile,
            allowedContentTypes: [.javaScript, .plainText, .sourceCode],
            allowsMultipleSelection: false
        ) { result in
            if case .success(let urls) = result, let url = urls.first {
                let accessed = url.startAccessingSecurityScopedResource()
                defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                if let content = try? String(contentsOf: url, encoding: .utf8) {
                    vm.addUserScript(rawCode: content, fallbackName: url.deletingPathExtension().lastPathComponent)
                }
            }
        }
        .sheet(isPresented: $isAddingScript) {
            NavigationStack {
                VStack {
                    TextEditor(text: $newScriptCode)
                        .font(.caption.monospaced())
                        .padding(8)
                }
                .navigationTitle(".user.js を追加")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) { Button("キャンセル") { isAddingScript = false } }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("保存") {
                            vm.addUserScript(rawCode: newScriptCode)
                            isAddingScript = false
                        }
                    }
                }
            }
        }
        .sheet(item: $selectedNetLog) { log in
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("\(log.kind) \(log.method) [\(log.status)] (\(log.durationMs)ms)")
                            .font(.subheadline.bold())
                        Text(log.url)
                            .font(.caption.monospaced())
                            .foregroundColor(.blue)
                        Divider()
                        Text("Response Preview")
                            .font(.caption.bold())
                        Text(log.preview)
                            .font(.caption2.monospaced())
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding()
                }
                .navigationTitle("通信詳細")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("閉じる") { selectedNetLog = nil }
                    }
                }
            }
        }
    }

    private var scriptsSection: some View {
        VStack(spacing: 6) {
            HStack {
                Button {
                    isImportingFile = true
                } label: {
                    Label(".user.js読込", systemImage: "doc.badge.plus")
                        .font(.caption.bold())
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                Button {
                    isAddingScript = true
                } label: {
                    Label("貼り付け作成", systemImage: "plus")
                        .font(.caption.bold())
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Spacer()
            }
            .padding(.horizontal, 12)

            Text("Tampermonkey の .user.js をインポート可能 (@match / @run-at / GM_getValue / GM_setValue / GM_addStyle 対応)")
                .font(.caption2)
                .foregroundColor(.secondary)
                .padding(.horizontal, 12)

            List {
                if vm.userScripts.isEmpty {
                    Text("ユーザースクリプトはまだ登録されていません")
                        .font(.caption)
                        .foregroundColor(.secondary)
                } else {
                    ForEach(vm.userScripts) { script in
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(script.name)
                                    .font(.subheadline.bold())
                                Text(script.matches.joined(separator: ", "))
                                    .font(.caption2.monospaced())
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                                Text("run-at: \(script.runAt)")
                                    .font(.caption2)
                                    .foregroundColor(.blue)
                            }
                            Spacer()
                            Toggle("", isOn: Binding(
                                get: { script.isEnabled },
                                set: { _ in vm.toggleUserScript(script) }
                            ))
                            .labelsHidden()
                        }
                        .swipeActions {
                            Button(role: .destructive) {
                                vm.deleteUserScript(script)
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

    private var networkSection: some View {
        VStack(spacing: 6) {
            HStack {
                Text("fetch / XHR 通信ログ")
                    .font(.caption.bold())
                    .foregroundColor(.secondary)
                Spacer()
                Button("ログ消去") { vm.networkLogs.removeAll() }
                    .font(.caption)
            }
            .padding(.horizontal, 12)

            List(vm.networkLogs) { log in
                Button {
                    selectedNetLog = log
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(log.method)
                                .font(.system(size: 10, weight: .bold))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(Color.blue.opacity(0.18))
                                .clipShape(Capsule())
                            Text("\(log.status)")
                                .font(.caption2.bold())
                                .foregroundColor((200..<300).contains(log.status) ? .green : .red)
                            Text("\(log.durationMs)ms")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                            Spacer()
                            Text(log.kind)
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                        Text(log.url)
                            .font(.caption2.monospaced())
                            .foregroundColor(.primary)
                            .lineLimit(2)
                    }
                }
            }
            .listStyle(.plain)
        }
    }
}
