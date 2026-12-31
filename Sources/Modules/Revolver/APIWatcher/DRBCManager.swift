// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import Foundation
import WebKit

/// Api監視.js (v5.0.1) のネイティブ Swift 統括マネージャー
/// - 高速 O(1) 重複排除 + 古い順保存
/// - ルール収集 / リダイレクトブロックの2モード対応
/// - iframe 検出ドメインの集約と即時反映
@MainActor
final class DRBCManager: ObservableObject {
    static let maxNetLogs = 150

    @Published var config = DRBCConfig()
    @Published var links = DRBCLinksStore()
    @Published var netLogs: [DRBCNetLog] = []
    @Published var detectedHosts: [String] = []
    @Published var statusToast: String?

    private var linkSetsRedirect = Set<String>()
    private var linkSetsRules = Set<String>()
    private var detectedHostSet = Set<String>()
    private var compiledRegex: [String: NSRegularExpression] = [:]

    private var storageDir: URL {
        AppPathConfig.shared.directoryURL(for: .revolverAPIWatcher)
    }
    private var exportsDir: URL {
        let dir = storageDir.appendingPathComponent("Exports", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    var onToast: ((String) -> Void)?

    init() {
        _ = storageDir
        _ = exportsDir
        loadAll()
        rebuildCaches()
    }

    // MARK: - Current Mode Helpers

    var currentLinks: [DRBCLinkEntry] {
        config.mode == .rules ? links.rules : links.redirect
    }

    var activeConditionCount: Int {
        config.mode == .rules ? config.rules.filter(\.enabled).count : config.domains.count
    }

    var isPrimaryActive: Bool {
        config.mode == .rules ? config.autoCaptureEnabled : config.blockEnabled
    }

    func fabBadgeText(isToolEnabled: Bool) -> String {
        let count = currentLinks.count
        if !isToolEnabled || !isPrimaryActive {
            return "OFF \(count)"
        }
        return config.mode == .rules ? "URL \(count)" : "BLK \(count)"
    }

    // MARK: - Config Sync to WKWebView

    func syncConfigToWebView(_ webView: WKWebView?, isToolEnabled: Bool) {
        guard let webView = webView else { return }
        let payload: [String: Any] = [
            "enabled": isToolEnabled,
            "blockEnabled": config.blockEnabled,
            "autoCaptureEnabled": config.autoCaptureEnabled,
            "domains": config.domains
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8) else { return }
        let js = "window.__REV_DRBC_SET_CONFIG__ && window.__REV_DRBC_SET_CONFIG__(\(json));"
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

    // MARK: - Native Redirect Policy Check (for WKNavigationDelegate)

    func shouldBlockNavigation(url: URL, isToolEnabled: Bool) -> Bool {
        guard isToolEnabled, config.blockEnabled, !config.domains.isEmpty else { return false }
        return matchesTargetDomains(url.absoluteString)
    }

    // MARK: - Incoming JS Bridge Message Handler

    func handleBridgeMessage(_ body: [String: Any], isToolEnabled: Bool) {
        if let frameUrl = body["frameUrl"] as? String {
            addDetectedHost(from: frameUrl)
        }
        guard let type = body["type"] as? String else { return }
        let payload = body["payload"] as? [String: Any] ?? [:]

        switch type {
        case "HELLO":
            if let host = payload["host"] as? String {
                addDetectedHost(from: host)
            }

        case "BLOCK":
            guard isToolEnabled, let url = payload["url"] as? String else { return }
            let kind = payload["kind"] as? String ?? "redirect"
            let res = recordUrl(url, kind: kind, mode: .redirect, matchedRule: "", silentDup: false)
            if res == "added" {
                notify("リダイレクトをブロック保存")
            }

        case "NET":
            guard isToolEnabled, let url = payload["url"] as? String else { return }
            let kind = payload["kind"] as? String ?? "fetch"
            let method = payload["method"] as? String ?? ""
            let status = payload["status"] as? String ?? ""
            let blocked = payload["blocked"] as? Bool ?? false
            let extracted = payload["extractedUrls"] as? [String] ?? []

            addDetectedHost(from: url)
            for u in extracted.prefix(6) {
                addDetectedHost(from: u)
            }

            if config.autoCaptureEnabled {
                if let matchedReq = findMatchedRule(url: url, source: .request) {
                    let r = recordUrl(url, kind: "\(kind):req", mode: .rules, matchedRule: matchedReq.label, silentDup: true)
                    if r == "added" { notify("自動保存 [\(matchedReq.label)]") }
                }
                for eu in extracted {
                    if let matchedRes = findMatchedRule(url: eu, source: .response) {
                        let r = recordUrl(eu, kind: "\(kind):res", mode: .rules, matchedRule: matchedRes.label, silentDup: true)
                        if r == "added" { notify("自動保存 [\(matchedRes.label)]") }
                    }
                }
            }

            let entry = DRBCNetLog(
                kind: kind,
                url: url,
                method: method,
                status: status,
                blocked: blocked,
                extractedUrls: extracted,
                timestamp: Date()
            )
            netLogs.append(entry)
            if netLogs.count > Self.maxNetLogs {
                netLogs.removeFirst(netLogs.count - Self.maxNetLogs)
            }

        default:
            break
        }
    }

    // MARK: - Mode & Toggle Mutations

    func setMode(_ mode: DRBCMode, webView: WKWebView?, isToolEnabled: Bool) {
        config.mode = mode
        saveConfig()
        syncConfigToWebView(webView, isToolEnabled: isToolEnabled)
    }

    func togglePrimary(webView: WKWebView?, isToolEnabled: Bool) {
        if config.mode == .rules {
            config.autoCaptureEnabled.toggle()
            notify(config.autoCaptureEnabled ? "自動登録: ON" : "自動登録: OFF")
        } else {
            config.blockEnabled.toggle()
            notify(config.blockEnabled ? "ブロック: ON" : "ブロック: OFF")
        }
        saveConfig()
        syncConfigToWebView(webView, isToolEnabled: isToolEnabled)
    }

    func toggleFilterOnlyMatched() {
        config.filterOnlyMatched.toggle()
        saveConfig()
        notify(config.filterOnlyMatched ? "通信: 条件一致のみ" : "通信: すべて表示")
    }

    // MARK: - Rules, Excludes, Domains

    func addRule(type: DRBCRuleType, source: DRBCRuleSource, value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "パターンを入力してください" }
        if type == .regex {
            guard (try? NSRegularExpression(pattern: trimmed, options: [.caseInsensitive])) != nil else {
                return "正規表現エラー"
            }
        }
        if config.rules.contains(where: { $0.type == type && $0.value == trimmed && $0.source == source }) {
            return "同じルールがあります"
        }
        let rule = DRBCRule(type: type, value: trimmed, source: source, enabled: true)
        config.rules.append(rule)
        rebuildCompiledRegex()
        saveConfig()
        notify("追加: \(type.label) \(trimmed)")
        return nil
    }

    func toggleRule(_ id: String) {
        guard let idx = config.rules.firstIndex(where: { $0.id == id }) else { return }
        config.rules[idx].enabled.toggle()
        saveConfig()
    }

    func removeRule(_ id: String) {
        config.rules.removeAll { $0.id == id }
        compiledRegex.removeValue(forKey: id)
        saveConfig()
    }

    func addExcludes(commaSeparated raw: String) {
        let parts = raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter { !$0.isEmpty }
        guard !parts.isEmpty else { return }
        var set = Set(config.excludes)
        for p in parts where set.insert(p).inserted {
            config.excludes.append(p)
        }
        saveConfig()
        notify("除外ワードを追加しました")
    }

    func removeExclude(_ word: String) {
        config.excludes.removeAll { $0 == word }
        saveConfig()
    }

    func addDomain(_ raw: String, webView: WKWebView?, isToolEnabled: Bool) -> String? {
        let d = Self.normalizeDomain(raw)
        guard !d.isEmpty else { return "有効なドメインを入力してください" }
        if config.domains.contains(d) { return "登録済みです" }
        config.domains.append(d)
        saveConfig()
        syncConfigToWebView(webView, isToolEnabled: isToolEnabled)
        notify("指定: \(d)")
        return nil
    }

    func removeDomain(_ domain: String, webView: WKWebView?, isToolEnabled: Bool) {
        config.domains.removeAll { $0 == domain }
        saveConfig()
        syncConfigToWebView(webView, isToolEnabled: isToolEnabled)
    }

    func refreshFrames(on webView: WKWebView?) {
        guard let host = webView?.url?.host else { return }
        addDetectedHost(from: host)
        notify("検出ドメインを更新しました")
    }

    // MARK: - Link Recording & Cleanup

    @discardableResult
    func recordUrl(_ rawUrl: String, kind: String, mode: DRBCMode, matchedRule: String, silentDup: Bool) -> String {
        let abs = rawUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !abs.isEmpty else { return "invalid" }

        if mode == .redirect {
            if linkSetsRedirect.contains(abs) {
                if !silentDup { notify("重複のためスキップしました") }
                return "duplicate"
            }
            let lastTs = links.redirect.last?.blockedAt ?? 0
            let ts = max(Date().timeIntervalSince1970 * 1000, lastTs + 1)
            links.redirect.append(DRBCLinkEntry(url: abs, blockedAt: ts, kind: kind, matchedRule: matchedRule))
            linkSetsRedirect.insert(abs)
        } else {
            if linkSetsRules.contains(abs) {
                if !silentDup { notify("重複のためスキップしました") }
                return "duplicate"
            }
            let lastTs = links.rules.last?.blockedAt ?? 0
            let ts = max(Date().timeIntervalSince1970 * 1000, lastTs + 1)
            links.rules.append(DRBCLinkEntry(url: abs, blockedAt: ts, kind: kind, matchedRule: matchedRule))
            linkSetsRules.insert(abs)
        }
        saveLinks()
        return "added"
    }

    func removeLink(url: String, mode: DRBCMode) {
        if mode == .redirect {
            links.redirect.removeAll { $0.url == url }
            linkSetsRedirect.remove(url)
        } else {
            links.rules.removeAll { $0.url == url }
            linkSetsRules.remove(url)
        }
        saveLinks()
    }

    func clearLinks(mode: DRBCMode) {
        if mode == .redirect {
            links.redirect.removeAll()
            linkSetsRedirect.removeAll()
        } else {
            links.rules.removeAll()
            linkSetsRules.removeAll()
        }
        saveLinks()
        notify("全消去しました")
    }

    // MARK: - Filtering & Export

    func filteredNetLogs(searchQuery: String) -> [DRBCNetLog] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var arr = netLogs
        if config.filterOnlyMatched {
            if config.mode == .rules {
                arr = arr.filter { entry in
                    findMatchedRule(url: entry.url, source: .request) != nil ||
                    entry.extractedUrls.contains { findMatchedRule(url: $0, source: .response) != nil }
                }
            } else {
                arr = config.domains.isEmpty ? [] : arr.filter { entry in
                    matchesTargetDomains(entry.url) || entry.extractedUrls.contains { matchesTargetDomains($0) }
                }
            }
        }
        if !q.isEmpty {
            arr = arr.filter { entry in
                entry.url.lowercased().contains(q) || entry.extractedUrls.contains { $0.lowercased().contains(q) }
            }
        }
        return arr
    }

    func filteredResponseUrls(for entry: DRBCNetLog) -> [String] {
        let base: [String]
        if config.filterOnlyMatched {
            if config.mode == .rules {
                base = entry.extractedUrls.filter { findMatchedRule(url: $0, source: .response) != nil }
            } else {
                base = entry.extractedUrls.filter { matchesTargetDomains($0) }
            }
        } else {
            base = entry.extractedUrls
        }
        return Array(base.prefix(12))
    }

    func buildExportText(format: DRBCExportFormat) -> String {
        let items = currentLinks
        guard !items.isEmpty else { return "" }
        switch format {
        case .plain:
            return items.map(\.url).joined(separator: "\n")
        case .numbered:
            return items.enumerated().map { "\($0.offset + 1). \($0.element.url)" }.joined(separator: "\n")
        case .withTime:
            return items.map { "[\(Self.formatTimestamp($0.blockedAt))] \($0.url)" }.joined(separator: "\n")
        case .json:
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
            if let data = try? enc.encode(items), let str = String(data: data, encoding: .utf8) {
                return str
            }
            return "[]"
        }
    }

    func saveExportFile(format: DRBCExportFormat) -> URL? {
        let text = buildExportText(format: format)
        guard !text.isEmpty else { return nil }
        let ext = format == .json ? "json" : "txt"
        let prefix = config.mode == .redirect ? "redirect" : "rule"
        let ts = Int(Date().timeIntervalSince1970)
        let url = exportsDir.appendingPathComponent("\(prefix)_links_\(ts).\(ext)")
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
            notify("保存しました: \(url.lastPathComponent)")
            return url
        } catch {
            notify("保存に失敗しました")
            return nil
        }
    }

    func exportConfigJSON() -> String {
        let portable = DRBCPortableConfig(domains: config.domains, rules: config.rules, excludes: config.excludes)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        if let data = try? enc.encode(portable), let str = String(data: data, encoding: .utf8) {
            return str
        }
        return "{}"
    }

    func importConfigJSON(_ raw: String, webView: WKWebView?, isToolEnabled: Bool) -> Bool {
        guard let data = raw.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(DRBCPortableConfig.self, from: data) else {
            notify("JSON形式エラー")
            return false
        }
        if let d = decoded.domains {
            config.domains = Array(Set(d.map(Self.normalizeDomain).filter { !$0.isEmpty })).sorted()
        }
        if let r = decoded.rules {
            config.rules = r
            rebuildCompiledRegex()
        }
        if let ex = decoded.excludes {
            config.excludes = Array(Set(ex.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter { !$0.isEmpty }))
        }
        saveConfig()
        syncConfigToWebView(webView, isToolEnabled: isToolEnabled)
        notify("設定を読み込みました")
        return true
    }

    // MARK: - Matching Logic

    func findMatchedRule(url: String, source: DRBCRuleSource) -> DRBCRule? {
        guard !url.isEmpty, !isExcluded(url) else { return nil }
        for r in config.rules where r.enabled {
            if r.source != .all && r.source != source { continue }
            switch r.type {
            case .endsWith:
                if url.hasSuffix(r.value) { return r }
            case .includes:
                if url.contains(r.value) { return r }
            case .startsWith:
                if url.hasPrefix(r.value) { return r }
            case .regex:
                if let re = compiledRegex[r.id] {
                    let range = NSRange(location: 0, length: (url as NSString).length)
                    if re.firstMatch(in: url, options: [], range: range) != nil { return r }
                }
            case .domain:
                let d = Self.normalizeDomain(r.value)
                let h = Self.extractHost(from: url)
                if !d.isEmpty && (h == d || h.hasSuffix("." + d) || url.lowercased().contains(d)) { return r }
            }
        }
        return nil
    }

    func matchesTargetDomains(_ url: String) -> Bool {
        guard !url.isEmpty, !config.domains.isEmpty else { return false }
        let h = Self.extractHost(from: url)
        let low = url.lowercased()
        for d in config.domains {
            if (!h.isEmpty && (h == d || h.hasSuffix("." + d))) || low.contains(d) {
                return true
            }
        }
        return false
    }

    private func isExcluded(_ url: String) -> Bool {
        guard !config.excludes.isEmpty else { return false }
        let low = url.lowercased()
        return config.excludes.contains { low.contains($0) }
    }

    private func addDetectedHost(from raw: String) {
        let h = Self.normalizeDomain(raw)
        guard !h.isEmpty, !detectedHostSet.contains(h) else { return }
        detectedHostSet.insert(h)
        detectedHosts.append(h)
    }

    private func rebuildCaches() {
        linkSetsRedirect = Set(links.redirect.map(\.url))
        linkSetsRules = Set(links.rules.map(\.url))
        rebuildCompiledRegex()
    }

    private func rebuildCompiledRegex() {
        var map: [String: NSRegularExpression] = [:]
        for r in config.rules where r.type == .regex {
            if let re = try? NSRegularExpression(pattern: r.value, options: [.caseInsensitive]) {
                map[r.id] = re
            }
        }
        compiledRegex = map
    }

    private func notify(_ message: String) {
        statusToast = message
        onToast?(message)
    }

    // MARK: - Persistence

    private func loadAll() {
        if let data = try? Data(contentsOf: storageDir.appendingPathComponent("config.json")),
           let decoded = try? JSONDecoder().decode(DRBCConfig.self, from: data) {
            config = decoded
        }
        if let data = try? Data(contentsOf: storageDir.appendingPathComponent("links.json")),
           let decoded = try? JSONDecoder().decode(DRBCLinksStore.self, from: data) {
            links = decoded
        }
    }

    func saveConfig() {
        if let data = try? JSONEncoder().encode(config) {
            try? data.write(to: storageDir.appendingPathComponent("config.json"), options: .atomic)
        }
    }

    private func saveLinks() {
        if let data = try? JSONEncoder().encode(links) {
            try? data.write(to: storageDir.appendingPathComponent("links.json"), options: .atomic)
        }
    }

    // MARK: - Static Utilities

    static func normalizeDomain(_ input: String) -> String {
        var s = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !s.isEmpty else { return "" }
        if s.contains("://"), let host = URL(string: s)?.host?.lowercased() {
            s = host
        } else {
            s = s.components(separatedBy: "/").first ?? s
            s = s.components(separatedBy: ":").first ?? s
        }
        return s.trimmingCharacters(in: CharacterSet(charactersIn: "."))
    }

    static func extractHost(from urlString: String) -> String {
        URL(string: urlString)?.host?.lowercased() ?? ""
    }

    static func formatTimestamp(_ ms: Double) -> String {
        let d = Date(timeIntervalSince1970: ms / 1000.0)
        let df = DateFormatter()
        df.dateFormat = "MM/dd HH:mm:ss"
        return df.string(from: d)
    }
}
