// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import SwiftUI

struct JSPatchView: View {
    @ObservedObject var vm: BrowserViewModel
    let dismissSheet: () -> Void

    @State private var subTab = 0 // 0: JSファイル解析, 1: 適用中パッチ
    @State private var searchQuery = ""
    @State private var editingConstant: ExtractedJSConstant?
    @State private var isAddingCustomRule = false

    private var filteredConstants: [ExtractedJSConstant] {
        if searchQuery.isEmpty { return vm.extractedConstants }
        return vm.extractedConstants.filter {
            $0.name.localizedCaseInsensitiveContains(searchQuery) ||
            $0.value.localizedCaseInsensitiveContains(searchQuery) ||
            $0.contextSnippet.localizedCaseInsensitiveContains(searchQuery)
        }
    }

    private var currentHostRules: [JSPatchRule] {
        let host = vm.currentURL?.host ?? ""
        return vm.jsPatchRules.filter { $0.host == "*" || $0.host == host }
    }

    var body: some View {
        VStack(spacing: 8) {
            Picker("モード", selection: $subTab) {
                Text("JS内の数値を抽出").tag(0)
                Text("パッチ一覧 (\(currentHostRules.count))").tag(1)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 12)
            .padding(.top, 8)

            if subTab == 0 {
                analyzerSection
            } else {
                rulesSection
            }

            Divider()

            Button {
                vm.reloadWithJSPatches()
                dismissSheet()
            } label: {
                Label("パッチを適用してゲームを再起動", systemImage: "play.circle.fill")
                    .font(.subheadline.bold())
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
            }
            .buttonStyle(.borderedProminent)
            .disabled(currentHostRules.filter(\.isEnabled).isEmpty)
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
        }
        .onAppear { vm.refreshLoadedScripts() }
        .sheet(item: $editingConstant) { item in
            ConstantPatchModal(constant: item) { newVal in
                let replacedMatch = replaceLastOccurrence(in: item.fullMatch, target: item.value, replacement: newVal)
                let filename = URL(string: item.scriptURL)?.lastPathComponent ?? "*"
                vm.addJSPatchRule(
                    scriptFilter: filename,
                    label: "\(item.name): \(item.value) → \(newVal)",
                    findText: item.fullMatch,
                    replaceText: replacedMatch
                )
            }
        }
        .sheet(isPresented: $isAddingCustomRule) {
            CustomPatchRuleModal { scriptFilter, label, findText, replaceText in
                vm.addJSPatchRule(
                    scriptFilter: scriptFilter,
                    label: label.isEmpty ? "\(findText) → \(replaceText)" : label,
                    findText: findText,
                    replaceText: replaceText
                )
            }
        }
    }

    private var analyzerSection: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Text("実行中 JS ファイル (\(vm.loadedScripts.count))")
                    .font(.caption.bold())
                    .foregroundColor(.secondary)
                Spacer()
                if vm.isDownloadingJS {
                    ProgressView()
                        .scaleEffect(0.7)
                }
                if !vm.loadedScripts.isEmpty {
                    Button {
                        Task { _ = await vm.downloadAllLoadedScripts() }
                    } label: {
                        Label("全JS保存", systemImage: "arrow.down.circle.fill")
                            .font(.caption2.bold())
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .disabled(vm.isDownloadingJS)
                }
                Button("再取得") { vm.refreshLoadedScripts() }
                    .font(.caption)
            }
            .padding(.horizontal, 12)

            if vm.loadedScripts.isEmpty {
                Text("外部JSファイルが見つかりません")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .padding(.vertical, 12)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(vm.loadedScripts) { script in
                            let selected = (vm.selectedScriptURL == script.url)
                            HStack(spacing: 4) {
                                Button {
                                    vm.analyzeDownloadedScript(script)
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: "doc.text")
                                            .font(.caption2)
                                        Text(script.filename)
                                            .font(.caption2.bold())
                                            .lineLimit(1)
                                    }
                                }
                                .buttonStyle(.plain)

                                Button {
                                    Task { _ = await vm.downloadScript(script) }
                                } label: {
                                    Image(systemName: "arrow.down.circle")
                                        .font(.caption)
                                }
                                .buttonStyle(.plain)
                                .disabled(vm.isDownloadingJS)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(selected ? Color.blue : Color(.secondarySystemBackground))
                            .foregroundColor(selected ? .white : .primary)
                            .clipShape(Capsule())
                        }
                    }
                    .padding(.horizontal, 12)
                }

                if let savedURL = vm.lastDownloadedJSFileURL {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundColor(.green)
                            .font(.caption)
                        Text("保存済み: \(savedURL.lastPathComponent)")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                        Spacer()
                        ShareLink(item: savedURL) {
                            Label("共有", systemImage: "square.and.arrow.up")
                                .font(.caption2.bold())
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                    .padding(.horizontal, 12)
                }
            }

            if vm.isAnalyzingScript {
                ProgressView("JSをダウンロードしてシステム定数を解析中...")
                    .font(.caption)
                    .padding(.vertical, 20)
                Spacer()
            } else {
                TextField("変数名や数値で検索 (例: rate, 0.01, cost, 1000)", text: $searchQuery)
                    .textFieldStyle(.roundedBorder)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                    .padding(.horizontal, 12)

                List {
                    if filteredConstants.isEmpty {
                        Text("上のJSファイルをタップすると、コード内の確率・コスト・定数などの数値を自動抽出します")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    } else {
                        ForEach(filteredConstants) { item in
                            Button {
                                editingConstant = item
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Text(item.name)
                                            .font(.caption.bold().monospaced())
                                            .foregroundColor(.primary)
                                        Text("= \(item.value)")
                                            .font(.caption.bold().monospaced())
                                            .foregroundColor(.orange)
                                        Spacer()
                                        Text(item.kind)
                                            .font(.system(size: 9, weight: .bold))
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 2)
                                            .background(Color.blue.opacity(0.15))
                                            .foregroundColor(.blue)
                                            .clipShape(Capsule())
                                    }
                                    Text(item.contextSnippet)
                                        .font(.caption2.monospaced())
                                        .foregroundColor(.secondary)
                                        .lineLimit(2)
                                }
                            }
                        }
                    }
                }
                .listStyle(.plain)
            }
        }
    }

    private var rulesSection: some View {
        VStack(spacing: 6) {
            HStack {
                Text("このサイトのJSパッチルール")
                    .font(.caption.bold())
                    .foregroundColor(.secondary)
                Spacer()
                Button {
                    isAddingCustomRule = true
                } label: {
                    Label("自由置換を追加", systemImage: "plus")
                        .font(.caption.bold())
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(.horizontal, 12)

            List {
                if currentHostRules.isEmpty {
                    Text("まだパッチはありません。「JS内の数値を抽出」から変更したい数値をタップして追加してください。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                } else {
                    ForEach(currentHostRules) { rule in
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(rule.label)
                                    .font(.subheadline.bold())
                                Text("対象: \(rule.scriptFilter)")
                                    .font(.caption2)
                                    .foregroundColor(.blue)
                                Text("\(rule.findText)  →  \(rule.replaceText)")
                                    .font(.caption2.monospaced())
                                    .foregroundColor(.secondary)
                                    .lineLimit(2)
                            }
                            Spacer()
                            Toggle("", isOn: Binding(
                                get: { rule.isEnabled },
                                set: { _ in vm.toggleJSPatchRule(rule) }
                            ))
                            .labelsHidden()
                        }
                        .swipeActions {
                            Button(role: .destructive) {
                                vm.deleteJSPatchRule(rule)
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

    private func replaceLastOccurrence(in text: String, target: String, replacement: String) -> String {
        guard let range = text.range(of: target, options: .backwards) else { return text }
        var copy = text
        copy.replaceSubrange(range, with: replacement)
        return copy
    }
}

private struct ConstantPatchModal: View {
    let constant: ExtractedJSConstant
    let onSave: (String) -> Void

    @State private var newValue: String
    @Environment(\.dismiss) private var dismiss

    init(constant: ExtractedJSConstant, onSave: @escaping (String) -> Void) {
        self.constant = constant
        self.onSave = onSave
        _newValue = State(initialValue: constant.value)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("元のコード") {
                    Text(constant.fullMatch)
                        .font(.subheadline.bold().monospaced())
                        .foregroundColor(.orange)
                    Text(constant.contextSnippet)
                        .font(.caption2.monospaced())
                        .foregroundColor(.secondary)
                }

                Section("書き換え後の数値") {
                    TextField("新しい数値", text: $newValue)
                        .keyboardType(.numbersAndPunctuation)
                        .font(.body.monospaced())

                    HStack(spacing: 8) {
                        Button("0") { newValue = "0" }.buttonStyle(.bordered).controlSize(.small)
                        Button("1") { newValue = "1" }.buttonStyle(.bordered).controlSize(.small)
                        Button("0.5") { newValue = "0.5" }.buttonStyle(.bordered).controlSize(.small)
                        Button("100") { newValue = "100" }.buttonStyle(.bordered).controlSize(.small)
                        Button("999999") { newValue = "999999" }.buttonStyle(.bordered).controlSize(.small)
                    }
                }
            }
            .navigationTitle(constant.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("キャンセル") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("パッチ追加") {
                        onSave(newValue)
                        dismiss()
                    }
                    .bold()
                    .disabled(newValue.isEmpty)
                }
            }
        }
    }
}

private struct CustomPatchRuleModal: View {
    let onSave: (_ scriptFilter: String, _ label: String, _ findText: String, _ replaceText: String) -> Void

    @State private var scriptFilter = "*"
    @State private var label = ""
    @State private var findText = ""
    @State private var replaceText = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("対象ファイル (* ですべてのJS)") {
                    TextField("例: index-abc123.js または *", text: $scriptFilter)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                }
                Section("ラベル (任意)") {
                    TextField("例: SSR確率を50%に変更", text: $label)
                }
                Section("検索文字列 (完全一致)") {
                    TextField("例: ssrRate:0.01", text: $findText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .font(.caption.monospaced())
                }
                Section("置換後の文字列") {
                    TextField("例: ssrRate:0.5", text: $replaceText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .font(.caption.monospaced())
                }
            }
            .navigationTitle("自由置換パッチ")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("キャンセル") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("追加") {
                        onSave(scriptFilter.isEmpty ? "*" : scriptFilter, label, findText, replaceText)
                        dismiss()
                    }
                    .disabled(findText.isEmpty)
                }
            }
        }
    }
}
