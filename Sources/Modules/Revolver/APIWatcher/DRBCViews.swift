// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import SwiftUI
import UIKit

// MARK: - Compact Floating Pill (Matches Api監視.js v5.0.1 FAB)

struct DRBCFloatingButton: View {
    @ObservedObject var drbc: DRBCManager
    let isToolEnabled: Bool
    let onTap: () -> Void

    private var bgColor: Color {
        if !isToolEnabled || !drbc.isPrimaryActive {
            return Color(red: 0.23, green: 0.23, blue: 0.24)
        }
        return drbc.config.mode == .rules
            ? Color(red: 0.19, green: 0.82, blue: 0.35)
            : Color(red: 1.0, green: 0.62, blue: 0.04)
    }

    private var fgColor: Color {
        (!isToolEnabled || !drbc.isPrimaryActive) ? .white : .black
    }

    var body: some View {
        Button(action: onTap) {
            Text(drbc.fabBadgeText(isToolEnabled: isToolEnabled))
                .font(.system(size: 12, weight: .heavy, design: .rounded))
                .foregroundColor(fgColor)
                .padding(.horizontal, 12)
                .frame(height: 40)
                .background(bgColor.opacity(0.95))
                .clipShape(Capsule())
                .shadow(color: .black.opacity(0.38), radius: 5, y: 2)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Main API Watcher Sheet Content (Api監視.js v5.0.1 Layout)

struct DRBCPanelContentView: View {
    @ObservedObject var vm: BrowserViewModel
    @ObservedObject var drbc: DRBCManager
    var dismissParent: (() -> Void)?

    enum SubTab: String, CaseIterable, Identifiable {
        case saved = "保存"
        case net = "通信"
        case export = "出力・コピー"
        var id: String { rawValue }
    }

    @State private var activeTab: SubTab = .saved
    @State private var isSettingsOpen: Bool = false
    @State private var searchQuery: String = ""
    @State private var exportFormat: DRBCExportFormat = .plain

    // Rule / Exclude / Domain inputs
    @State private var newRuleType: DRBCRuleType = .endsWith
    @State private var newRuleSource: DRBCRuleSource = .all
    @State private var newRuleValue: String = ""
    @State private var newExcludeText: String = ""
    @State private var newDomainText: String = ""

    // Import JSON modal
    @State private var showImportSheet = false
    @State private var importJSONText = ""
    @State private var showClearConfirm = false

    private var accentColor: Color {
        drbc.config.mode == .rules ? Color.green : Color.orange
    }

    var body: some View {
        let filteredNet = drbc.filteredNetLogs(searchQuery: searchQuery)

        VStack(spacing: 8) {
            // 1-line Topbar: Mode switcher + Settings drawer toggle
            HStack(spacing: 6) {
                HStack(spacing: 4) {
                    modeButton(.rules, title: "ルール (\(drbc.links.rules.count))")
                    modeButton(.redirect, title: "リダイレクト (\(drbc.links.redirect.count))")
                }
                .padding(3)
                .background(Color(.tertiarySystemBackground))
                .clipShape(RoundedRectangle(cornerRadius: 10))

                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        isSettingsOpen.toggle()
                        if isSettingsOpen {
                            drbc.refreshFrames(on: vm.webView)
                        }
                    }
                } label: {
                    Text(isSettingsOpen ? "⚙ 閉じる" : "⚙ 設定(\(drbc.activeConditionCount))")
                        .font(.caption.bold())
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(isSettingsOpen ? Color.blue : Color(.tertiarySystemBackground))
                        .foregroundColor(isSettingsOpen ? .white : .primary)
                        .clipShape(RoundedRectangle(cornerRadius: 9))
                }

                if let close = dismissParent {
                    Button(action: close) {
                        Image(systemName: "xmark")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(.secondary)
                            .frame(width: 28, height: 28)
                            .background(Color(red: 0.17, green: 0.17, blue: 0.18))
                            .clipShape(Circle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, 10)

            // Collapsible Settings Drawer (default closed)
            if isSettingsOpen {
                settingsDrawer
                    .padding(.horizontal, 10)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }

            // Custom 3 Tabs (Api監視.js v5.0.1 Dark Style)
            HStack(spacing: 4) {
                drbcTabPill(.saved, label: "保存 (\(drbc.currentLinks.count))")
                drbcTabPill(.net, label: "通信 (\(filteredNet.count))")
                drbcTabPill(.export, label: "出力・コピー")
            }
            .padding(3)
            .background(Color(red: 0.11, green: 0.11, blue: 0.12))
            .clipShape(RoundedRectangle(cornerRadius: 9))
            .padding(.horizontal, 10)

            // Search bar (hidden in export tab)
            if activeTab != .export {
                TextField("URL絞り込み...", text: $searchQuery)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(Color(.secondarySystemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .padding(.horizontal, 10)
            }

            // Main content area
            Group {
                switch activeTab {
                case .saved:
                    savedTab
                case .net:
                    netTab(filteredNet)
                case .export:
                    exportTab
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .alert("このモードの保存リストを全消去しますか？", isPresented: $showClearConfirm) {
            Button("キャンセル", role: .cancel) {}
            Button("全消去 (\(drbc.currentLinks.count)件)", role: .destructive) {
                drbc.clearLinks(mode: drbc.config.mode)
            }
        }
        .sheet(isPresented: $showImportSheet) {
            NavigationStack {
                VStack(spacing: 10) {
                    TextEditor(text: $importJSONText)
                        .font(.caption.monospaced())
                        .padding(6)
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(.separator)))
                }
                .padding()
                .navigationTitle("設定JSON読込")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("キャンセル") { showImportSheet = false }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("読み込む") {
                            if drbc.importConfigJSON(importJSONText, webView: vm.webView, isToolEnabled: vm.apiWatcherEnabled) {
                                importJSONText = ""
                                showImportSheet = false
                            }
                        }
                    }
                }
            }
        }
    }

    private func modeButton(_ mode: DRBCMode, title: String) -> some View {
        let isOn = drbc.config.mode == mode
        let bg: Color = isOn ? (mode == .rules ? .green : .orange) : .clear
        let fg: Color = isOn ? .black : .secondary
        return Button {
            drbc.setMode(mode, webView: vm.webView, isToolEnabled: vm.apiWatcherEnabled)
        } label: {
            Text(title)
                .font(.caption.bold())
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                .background(bg)
                .foregroundColor(fg)
                .clipShape(RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
    }

    private func drbcTabPill(_ tab: SubTab, label: String) -> some View {
        let on = activeTab == tab
        return Button {
            activeTab = tab
        } label: {
            Text(label)
                .font(.system(size: 11, weight: .bold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                .background(on ? Color(red: 0.22, green: 0.22, blue: 0.24) : Color.clear)
                .foregroundColor(on ? .white : .secondary)
                .clipShape(RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Collapsible Settings Drawer

    private var settingsDrawer: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                // Primary toggle + Filter toggle
                HStack(spacing: 6) {
                    Button {
                        drbc.togglePrimary(webView: vm.webView, isToolEnabled: vm.apiWatcherEnabled)
                    } label: {
                        Text(drbc.config.mode == .rules
                             ? "自動登録: \(drbc.config.autoCaptureEnabled ? "ON" : "OFF")"
                             : "ブロック: \(drbc.config.blockEnabled ? "ON" : "OFF")")
                            .font(.caption.bold())
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 7)
                            .background(drbc.isPrimaryActive ? accentColor : Color(.tertiarySystemFill))
                            .foregroundColor(drbc.isPrimaryActive ? .black : .primary)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                    }

                    Button {
                        drbc.toggleFilterOnlyMatched()
                    } label: {
                        Text(drbc.config.mode == .rules
                             ? (drbc.config.filterOnlyMatched ? "通信: 一致のみ" : "通信: 全表示")
                             : (drbc.config.filterOnlyMatched ? "通信: 指定のみ" : "通信: 全表示"))
                            .font(.caption.bold())
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 7)
                            .background(drbc.config.filterOnlyMatched ? Color.blue : Color(.tertiarySystemFill))
                            .foregroundColor(drbc.config.filterOnlyMatched ? .white : .primary)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                }

                if drbc.config.mode == .rules {
                    // Rule type & source pickers
                    HStack(spacing: 6) {
                        Picker("条件", selection: $newRuleType) {
                            ForEach(DRBCRuleType.allCases) { t in Text("条件: \(t.label)").tag(t) }
                        }
                        .pickerStyle(.menu)
                        .frame(maxWidth: .infinity)
                        .background(Color(.systemBackground))
                        .clipShape(RoundedRectangle(cornerRadius: 7))

                        Picker("対象", selection: $newRuleSource) {
                            ForEach(DRBCRuleSource.allCases) { s in Text("対象: \(s.label)").tag(s) }
                        }
                        .pickerStyle(.menu)
                        .frame(maxWidth: .infinity)
                        .background(Color(.systemBackground))
                        .clipShape(RoundedRectangle(cornerRadius: 7))
                    }

                    HStack(spacing: 6) {
                        TextField("パターン (例: ?=v2, .mp4)", text: $newRuleValue)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .font(.caption)
                            .padding(7)
                            .background(Color(.systemBackground))
                            .clipShape(RoundedRectangle(cornerRadius: 7))
                        Button("追加") {
                            if let err = drbc.addRule(type: newRuleType, source: newRuleSource, value: newRuleValue) {
                                vm.showToast(err)
                            } else {
                                newRuleValue = ""
                            }
                        }
                        .font(.caption.bold())
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(Color.green)
                        .foregroundColor(.black)
                        .clipShape(RoundedRectangle(cornerRadius: 7))
                    }

                    // Active Rule Chips
                    FlowChipsView {
                        ForEach(drbc.config.rules) { r in
                            HStack(spacing: 4) {
                                Button {
                                    drbc.toggleRule(r.id)
                                } label: {
                                    Text("\(r.enabled ? "●" : "○") [\(r.type.label)/\(r.source.label)] \(r.value)")
                                        .font(.caption2.bold())
                                        .foregroundColor(r.enabled ? .green : .secondary)
                                }
                                .buttonStyle(.plain)
                                Button {
                                    drbc.removeRule(r.id)
                                } label: {
                                    Text("×").font(.caption.bold()).foregroundColor(.red)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(r.enabled ? Color.green.opacity(0.18) : Color(.tertiarySystemFill))
                            .clipShape(Capsule())
                        }
                    }

                    // Exclude words
                    HStack(spacing: 6) {
                        TextField("除外ワード (カンマ区切り)", text: $newExcludeText)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .font(.caption)
                            .padding(7)
                            .background(Color(.systemBackground))
                            .clipShape(RoundedRectangle(cornerRadius: 7))
                        Button("除外") {
                            drbc.addExcludes(commaSeparated: newExcludeText)
                            newExcludeText = ""
                        }
                        .font(.caption.bold())
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(Color(.tertiarySystemFill))
                        .clipShape(RoundedRectangle(cornerRadius: 7))
                    }

                    if !drbc.config.excludes.isEmpty {
                        FlowChipsView {
                            ForEach(drbc.config.excludes, id: \.self) { ex in
                                HStack(spacing: 4) {
                                    Text("除外:\(ex)").font(.caption2.bold())
                                    Button {
                                        drbc.removeExclude(ex)
                                    } label: {
                                        Text("×").font(.caption.bold()).foregroundColor(.red)
                                    }
                                    .buttonStyle(.plain)
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Color(.tertiarySystemFill))
                                .clipShape(Capsule())
                            }
                        }
                    }
                } else {
                    // Redirect block domains
                    HStack(spacing: 6) {
                        TextField("ブロックするドメイン (例: example.com)", text: $newDomainText)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .font(.caption)
                            .padding(7)
                            .background(Color(.systemBackground))
                            .clipShape(RoundedRectangle(cornerRadius: 7))
                        Button("追加") {
                            if let err = drbc.addDomain(newDomainText, webView: vm.webView, isToolEnabled: vm.apiWatcherEnabled) {
                                vm.showToast(err)
                            } else {
                                newDomainText = ""
                            }
                        }
                        .font(.caption.bold())
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(Color.blue)
                        .foregroundColor(.white)
                        .clipShape(RoundedRectangle(cornerRadius: 7))
                    }

                    if !drbc.config.domains.isEmpty {
                        FlowChipsView {
                            ForEach(drbc.config.domains, id: \.self) { d in
                                HStack(spacing: 4) {
                                    Text(d).font(.caption2.bold())
                                    Button {
                                        drbc.removeDomain(d, webView: vm.webView, isToolEnabled: vm.apiWatcherEnabled)
                                    } label: {
                                        Text("×").font(.caption.bold()).foregroundColor(.red)
                                    }
                                    .buttonStyle(.plain)
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Color.orange.opacity(0.2))
                                .clipShape(Capsule())
                            }
                        }
                    }

                    HStack {
                        Text("検出ドメイン（タップで追加）")
                            .font(.caption2.bold())
                            .foregroundColor(.secondary)
                        Spacer()
                        Button("再取得") {
                            drbc.refreshFrames(on: vm.webView)
                        }
                        .font(.caption2.bold())
                    }

                    let candidates = drbc.detectedHosts.filter { !drbc.config.domains.contains($0) }.prefix(12)
                    FlowChipsView {
                        ForEach(Array(candidates), id: \.self) { h in
                            Button {
                                _ = drbc.addDomain(h, webView: vm.webView, isToolEnabled: vm.apiWatcherEnabled)
                            } label: {
                                Text("+ \(h)")
                                    .font(.caption2.bold())
                                    .foregroundColor(.cyan)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(Color(.systemBackground))
                                    .clipShape(Capsule())
                                    .overlay(Capsule().stroke(Color(.separator), lineWidth: 0.8))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(9)
        }
        .frame(maxHeight: 260)
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 11))
    }

    // MARK: - Saved Tab

    private var savedTab: some View {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let items = q.isEmpty
            ? drbc.currentLinks
            : drbc.currentLinks.filter {
                $0.url.lowercased().contains(q) || $0.matchedRule.lowercased().contains(q)
            }

        return Group {
            if items.isEmpty {
                VStack(spacing: 6) {
                    Spacer()
                    Text(drbc.currentLinks.isEmpty
                         ? "保存リンクはまだありません。\n上の「⚙ 設定」からルールやドメインを調整できます。"
                         : "一致するリンクがありません。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                    Spacer()
                }
            } else {
                ScrollView {
                    LazyVStack(spacing: 7) {
                        ForEach(Array(items.enumerated()), id: \.element.id) { idx, item in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text("#\(idx + 1) \(item.matchedRule.isEmpty ? item.kind : item.matchedRule)")
                                        .font(.system(size: 10, weight: .bold))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(accentColor)
                                        .foregroundColor(.black)
                                        .clipShape(RoundedRectangle(cornerRadius: 5))
                                    Spacer()
                                    Text(DRBCManager.formatTimestamp(item.blockedAt))
                                        .font(.caption2)
                                        .foregroundColor(.secondary)
                                }

                                Text(item.url)
                                    .font(.caption)
                                    .foregroundColor(.cyan)
                                    .textSelection(.enabled)

                                HStack(spacing: 6) {
                                    Button {
                                        UIPasteboard.general.string = item.url
                                        vm.showToast("コピーしました")
                                    } label: {
                                        Text("コピー")
                                            .font(.caption.bold())
                                            .frame(maxWidth: .infinity)
                                            .padding(.vertical, 6)
                                            .background(Color(.tertiarySystemFill))
                                            .clipShape(RoundedRectangle(cornerRadius: 7))
                                    }
                                    .buttonStyle(.plain)

                                    Button {
                                        drbc.removeLink(url: item.url, mode: drbc.config.mode)
                                    } label: {
                                        Text("削除")
                                            .font(.caption.bold())
                                            .foregroundColor(.red)
                                            .frame(width: 68)
                                            .padding(.vertical, 6)
                                            .background(Color.red.opacity(0.16))
                                            .clipShape(RoundedRectangle(cornerRadius: 7))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(9)
                            .background(Color(.secondarySystemBackground))
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.bottom, 10)
                }
            }
        }
    }

    // MARK: - Network Tab

    private func netTab(_ entries: [DRBCNetLog]) -> some View {
        Group {
            if entries.isEmpty {
                VStack(spacing: 6) {
                    Spacer()
                    Text("該当する通信はまだありません。\n全通信を見たい場合は「⚙ 設定」から「通信: 全表示」にしてください。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                    Spacer()
                }
            } else {
                ScrollView {
                    LazyVStack(spacing: 7) {
                        ForEach(Array(entries.enumerated()), id: \.element.id) { idx, entry in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    let label = "#\(idx + 1) \(entry.kind)" +
                                        (entry.method.isEmpty ? "" : " \(entry.method)") +
                                        (entry.status.isEmpty ? "" : " \(entry.status)")
                                    Text(label)
                                        .font(.system(size: 10, weight: .bold))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(entry.blocked ? Color.orange : Color(.tertiarySystemFill))
                                        .foregroundColor(entry.blocked ? .black : .primary)
                                        .clipShape(RoundedRectangle(cornerRadius: 5))
                                    Spacer()
                                    Text(DRBCManager.formatTimestamp(entry.timestamp.timeIntervalSince1970 * 1000))
                                        .font(.caption2)
                                        .foregroundColor(.secondary)
                                }

                                Text(entry.url)
                                    .font(.caption)
                                    .foregroundColor(.cyan)
                                    .textSelection(.enabled)

                                HStack(spacing: 6) {
                                    Button {
                                        let r = drbc.recordUrl(entry.url, kind: "\(entry.kind):manual", mode: drbc.config.mode, matchedRule: "manual", silentDup: false)
                                        if r == "added" { vm.showToast("保存リストへ登録しました") }
                                    } label: {
                                        Text("登録")
                                            .font(.caption.bold())
                                            .foregroundColor(.black)
                                            .frame(maxWidth: .infinity)
                                            .padding(.vertical, 6)
                                            .background(Color.green)
                                            .clipShape(RoundedRectangle(cornerRadius: 7))
                                    }
                                    .buttonStyle(.plain)

                                    Button {
                                        UIPasteboard.general.string = entry.url
                                        vm.showToast("コピーしました")
                                    } label: {
                                        Text("コピー")
                                            .font(.caption.bold())
                                            .frame(maxWidth: .infinity)
                                            .padding(.vertical, 6)
                                            .background(Color(.tertiarySystemFill))
                                            .clipShape(RoundedRectangle(cornerRadius: 7))
                                    }
                                    .buttonStyle(.plain)
                                }

                                // Extracted Response URLs
                                ForEach(drbc.filteredResponseUrls(for: entry), id: \.self) { bu in
                                    let matched = drbc.findMatchedRule(url: bu, source: .response)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text("↳ \(bu)")
                                            .font(.caption2)
                                            .foregroundColor(matched != nil ? .green : .yellow)
                                            .textSelection(.enabled)
                                        HStack(spacing: 6) {
                                            Button {
                                                let r = drbc.recordUrl(bu, kind: "\(entry.kind):res", mode: drbc.config.mode, matchedRule: matched?.label ?? "manual", silentDup: false)
                                                if r == "added" { vm.showToast("レスポンスURLを登録しました") }
                                            } label: {
                                                Text("レスポンスURL登録")
                                                    .font(.caption2.bold())
                                                    .foregroundColor(.black)
                                                    .frame(maxWidth: .infinity)
                                                    .padding(.vertical, 5)
                                                    .background(Color.green)
                                                    .clipShape(RoundedRectangle(cornerRadius: 6))
                                            }
                                            .buttonStyle(.plain)

                                            Button {
                                                UIPasteboard.general.string = bu
                                                vm.showToast("コピーしました")
                                            } label: {
                                                Text("コピー")
                                                    .font(.caption2.bold())
                                                    .frame(width: 64)
                                                    .padding(.vertical, 5)
                                                    .background(Color(.tertiarySystemFill))
                                                    .clipShape(RoundedRectangle(cornerRadius: 6))
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }
                                    .padding(6)
                                    .background(Color(.systemBackground))
                                    .clipShape(RoundedRectangle(cornerRadius: 7))
                                }
                            }
                            .padding(9)
                            .background(Color(.secondarySystemBackground))
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.bottom, 10)
                }
            }
        }
    }

    // MARK: - Export Tab

    private var exportTab: some View {
        let text = drbc.buildExportText(format: exportFormat)
        let count = drbc.currentLinks.count

        return VStack(spacing: 8) {
            Picker("形式", selection: $exportFormat) {
                ForEach(DRBCExportFormat.allCases) { f in
                    Text(f.rawValue).tag(f)
                }
            }
            .pickerStyle(.segmented)

            TextEditor(text: .constant(text.isEmpty ? "（保存されたリンクはまだありません）" : text))
                .font(.caption.monospaced())
                .padding(6)
                .background(Color(.secondarySystemBackground))
                .clipShape(RoundedRectangle(cornerRadius: 9))

            Button {
                guard count > 0 else {
                    vm.showToast("コピー対象がありません")
                    return
                }
                UIPasteboard.general.string = text
                vm.showToast("\(count)件をコピーしました")
            } label: {
                Text("古い順に一括コピー (\(count)件)")
                    .font(.subheadline.bold())
                    .foregroundColor(.black)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(Color.green)
                    .clipShape(RoundedRectangle(cornerRadius: 9))
            }

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 6) {
                Button {
                    _ = drbc.saveExportFile(format: exportFormat)
                } label: {
                    Text(exportFormat == .json ? ".json保存" : ".txt保存")
                        .font(.caption.bold())
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(Color.blue)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                }
                .disabled(count == 0)

                if count > 0 {
                    ShareLink(item: text) {
                        Text("iOS共有")
                            .font(.caption.bold())
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .background(Color(.tertiarySystemFill))
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                } else {
                    Text("iOS共有")
                        .font(.caption.bold())
                        .foregroundColor(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(Color(.tertiarySystemFill))
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                }

                Button {
                    UIPasteboard.general.string = drbc.exportConfigJSON()
                    vm.showToast("設定をコピーしました")
                } label: {
                    Text("設定JSONコピー")
                        .font(.caption.bold())
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(Color(.tertiarySystemFill))
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                }

                Button {
                    importJSONText = ""
                    showImportSheet = true
                } label: {
                    Text("設定JSON読込")
                        .font(.caption.bold())
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(Color(.tertiarySystemFill))
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                }
            }

            Button(role: .destructive) {
                if count > 0 { showClearConfirm = true }
            } label: {
                Text("このモードの保存リストを全消去")
                    .font(.caption.bold())
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(Color.red.opacity(0.16))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            }
            .disabled(count == 0)
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 10)
    }
}

// MARK: - Simple Horizontal Wrapping Chips Helper

private struct FlowChipsView<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 5) {
                content
            }
        }
    }
}


// MARK: - Custom Floating Dark Overlay Panel (Matches Api監視.js v5.0.1)

struct DRBCFloatingPanel: View {
    @ObservedObject var vm: BrowserViewModel
    @ObservedObject var drbc: DRBCManager
    let onClose: () -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.38)
                .ignoresSafeArea()
                .onTapGesture { onClose() }

            DRBCPanelContentView(vm: vm, drbc: drbc, dismissParent: onClose)
                .frame(maxWidth: 460)
                .frame(maxHeight: 540)
                .background(Color(red: 0.07, green: 0.07, blue: 0.08))
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(Color.white.opacity(0.14), lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.55), radius: 18, y: 8)
                .padding(.horizontal, 12)
                .padding(.vertical, 16)
                .preferredColorScheme(.dark)
        }
    }
}
