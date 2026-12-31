// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import SwiftUI

struct ScannerAndConsoleView: View {
    @ObservedObject var vm: BrowserViewModel
    @State private var subTab = 0 // 0: Variable Scanner, 1: JS Console

    // Scanner states
    @State private var scanQuery = ""
    @State private var sourceFilter = "すべて"
    @State private var selectedItem: ScanResultItem?

    // Console states
    @State private var jsInput = "Object.keys(localStorage)"

    private let filters = ["すべて", "React", "Vue", "JSON", "RPGMaker", "window"]

    private var filteredScanResults: [ScanResultItem] {
        if sourceFilter == "すべて" { return vm.scanResults }
        return vm.scanResults.filter { $0.source == sourceFilter }
    }

    var body: some View {
        VStack(spacing: 8) {
            Picker("ツール", selection: $subTab) {
                Text("JSゲーム変数 (\(vm.scanResults.count))").tag(0)
                Text("JSコンソール").tag(1)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 12)
            .padding(.top, 8)

            if subTab == 0 {
                scannerSection
            } else {
                consoleSection
            }
        }
        .sheet(item: $selectedItem) { item in
            LiveVariableEditSheet(item: item) { newVal in
                vm.setScannedVariable(item: item, newValue: newVal)
            }
        }
    }

    private var scannerSection: some View {
        VStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 6) {
                Text("React / Vue / RPGツクール / JSON.parse / window のゲーム内変数を検出＆リアルタイム書き換え")
                    .font(.caption2)
                    .foregroundColor(.secondary)

                HStack(spacing: 6) {
                    TextField("値で検索 (例: 1000)", text: $scanQuery)
                        .textFieldStyle(.roundedBorder)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)

                    Button("検索") {
                        vm.runInitialScan(query: scanQuery)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(scanQuery.isEmpty)

                    Button("絞り込み") {
                        vm.runRefineScan(query: scanQuery)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(scanQuery.isEmpty || vm.scanResults.isEmpty)
                }

                HStack {
                    Button {
                        vm.runAutoDiscover()
                    } label: {
                        Label("ゲーム変数を自動検出", systemImage: "sparkles")
                            .font(.caption.bold())
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Spacer()

                    if !vm.scanResults.isEmpty {
                        Button("クリア") {
                            vm.scanResults.removeAll()
                        }
                        .font(.caption)
                    }
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(filters, id: \.self) { f in
                            Button(f) {
                                sourceFilter = f
                            }
                            .font(.caption2.bold())
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(sourceFilter == f ? Color.blue : Color(.secondarySystemBackground))
                            .foregroundColor(sourceFilter == f ? .white : .primary)
                            .clipShape(Capsule())
                        }
                    }
                }
            }
            .padding(.horizontal, 12)

            List {
                if filteredScanResults.isEmpty {
                    Text("「ゲーム変数を自動検出」または現在の数値で「検索」を押してください")
                        .font(.caption)
                        .foregroundColor(.secondary)
                } else {
                    ForEach(filteredScanResults) { item in
                        Button {
                            selectedItem = item
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 6) {
                                    Text(item.source)
                                        .font(.system(size: 10, weight: .bold))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(sourceColor(item.source).opacity(0.2))
                                        .foregroundColor(sourceColor(item.source))
                                        .clipShape(Capsule())
                                    Text(item.path)
                                        .font(.caption.bold().monospaced())
                                        .foregroundColor(.primary)
                                        .lineLimit(1)
                                    Spacer()
                                    Text(item.valueType)
                                        .font(.caption2)
                                        .foregroundColor(.secondary)
                                }
                                Text("= \(item.valuePreview)")
                                    .font(.caption2.monospaced())
                                    .foregroundColor(.green)
                                    .lineLimit(2)
                            }
                        }
                    }
                }
            }
            .listStyle(.plain)
        }
    }

    private func sourceColor(_ source: String) -> Color {
        switch source {
        case "React": return .cyan
        case "Vue": return .green
        case "RPGMaker": return .purple
        case "JSON": return .orange
        default: return .blue
        }
    }

    private var consoleSection: some View {
        VStack(spacing: 8) {
            HStack {
                Text("JavaScript 実行")
                    .font(.caption.bold())
                    .foregroundColor(.secondary)
                Spacer()
                Button {
                    vm.toggleEruda()
                } label: {
                    Label("Eruda起動/切替", systemImage: "wrench.and.screwdriver")
                        .font(.caption.bold())
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(.horizontal, 12)

            TextEditor(text: $jsInput)
                .font(.caption.monospaced())
                .frame(height: 84)
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.3)))
                .padding(.horizontal, 12)

            HStack {
                Button("実行") {
                    vm.evaluateConsoleJS(jsInput)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                Button("クリア") {
                    jsInput = ""
                    vm.lastEvalOutput = ""
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Spacer()
                Button("ログ消去") { vm.consoleLogs.removeAll() }
                    .font(.caption)
            }
            .padding(.horizontal, 12)

            if !vm.lastEvalOutput.isEmpty {
                ScrollView {
                    Text(vm.lastEvalOutput)
                        .font(.caption2.monospaced())
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                }
                .frame(maxHeight: 90)
                .background(Color(.secondarySystemBackground))
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .padding(.horizontal, 12)
            }

            List(vm.consoleLogs) { log in
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(log.level.uppercased())
                            .font(.system(size: 9, weight: .bold))
                            .foregroundColor(log.level == "error" ? .red : (log.level == "warn" ? .orange : .blue))
                        Spacer()
                        Text(log.timestamp, style: .time)
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                    Text(log.message)
                        .font(.caption2.monospaced())
                }
            }
            .listStyle(.plain)
        }
    }
}

private struct LiveVariableEditSheet: View {
    let item: ScanResultItem
    let onApply: (String) -> Void

    @State private var textValue: String
    @State private var boolValue: Bool
    @Environment(\.dismiss) private var dismiss

    init(item: ScanResultItem, onApply: @escaping (String) -> Void) {
        self.item = item
        self.onApply = onApply
        _textValue = State(initialValue: item.valuePreview)
        _boolValue = State(initialValue: item.valuePreview == "true")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("対象変数") {
                    HStack {
                        Text("検出元")
                        Spacer()
                        Text(item.source).foregroundColor(.secondary)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("パス").font(.caption).foregroundColor(.secondary)
                        Text(item.path).font(.caption.monospaced())
                    }
                }

                Section("新しい値 (\(item.valueType))") {
                    if item.valueType == "boolean" {
                        Toggle("値 (Boolean)", isOn: $boolValue)
                    } else {
                        TextField("新しい値", text: $textValue)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled(true)
                            .font(.body.monospaced())

                        if item.valueType == "number" {
                            HStack(spacing: 8) {
                                Button("+100") { addDelta(100) }.buttonStyle(.bordered).controlSize(.small)
                                Button("+1000") { addDelta(1000) }.buttonStyle(.bordered).controlSize(.small)
                                Button("999999") { textValue = "999999" }.buttonStyle(.bordered).controlSize(.small)
                                Button("0") { textValue = "0" }.buttonStyle(.bordered).controlSize(.small)
                            }
                        }
                    }
                }
            }
            .navigationTitle("変数を書き換え")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("キャンセル") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("適用") {
                        onApply(item.valueType == "boolean" ? (boolValue ? "true" : "false") : textValue)
                        dismiss()
                    }
                    .bold()
                }
            }
        }
    }

    private func addDelta(_ delta: Double) {
        let trimmed = textValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let cur = Double(trimmed), cur.isFinite else {
            textValue = JSONNode.formatNumber(delta, preferInt: true)
            return
        }
        let next = cur + delta
        guard next.isFinite else { return }
        textValue = JSONNode.formatNumber(next, preferInt: true)
    }
}
