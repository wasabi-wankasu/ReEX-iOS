// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import Foundation
import SwiftUI
import WebKit

// MARK: - Generic Route Extractor Models

struct GenericRouteStockItem: Identifiable, Codable, Equatable {
    var id: String { url }
    var url: String
    var title: String
    var thumbURL: String
    var metricText: String
    var addedAt: Date = Date()
}

struct GenericRouteBookmark: Identifiable, Codable, Equatable {
    var id: String = UUID().uuidString
    var url: String
    var title: String
    var createdAt: Date = Date()
}

// MARK: - Generic Route Extractor Runtime (Re:volver Browser Extension)

@MainActor
final class GenericRouteExtractorController: ObservableObject {
    let addonID: String
    let displayName: String
    let accentHex: UInt32
    let config: RouteExtractorAddonConfig

    @Published var isPageMatched = false
    @Published var isPanelExpanded = false
    @Published var isSelectMode = false
    @Published var isSending = false
    @Published var isBackgroundSearching = false
    @Published var bgSearchProgressText = ""
    @Published var statusMessage = ""
    @Published var currentURL: URL?

    @Published var rules: [RouteExtractorRuleConfig]
    @Published var presets: [RouteExtractorPresetConfig]
    @Published var selectedPresetID: String
    @Published var stock: [GenericRouteStockItem] = []
    @Published var bookmarks: [GenericRouteBookmark] = []
    @Published var credentials: ReEXAddonCredentials

    private var bgSearchTask: Task<Void, Never>?
    private var stateFileURL: URL {
        AppPathConfig.shared.directoryURL(for: .reexAddons)
            .appendingPathComponent("state_\(addonID).json")
    }

    private struct PersistedState: Codable {
        var rules: [RouteExtractorRuleConfig]
        var presets: [RouteExtractorPresetConfig]
        var selectedPresetID: String
        var stock: [GenericRouteStockItem]
        var bookmarks: [GenericRouteBookmark]
    }

    init(manifest: ReEXAddonManifest, config: RouteExtractorAddonConfig) {
        self.addonID = manifest.id
        self.displayName = manifest.name
        self.accentHex = manifest.accentHex
        self.config = config
        self.rules = config.activationRules
        self.presets = config.defaultPresets
        self.selectedPresetID = config.defaultPresets.first?.id ?? "default"
        self.credentials = ReEXAddonCredentialsStore.load(addonID: manifest.id)
        loadState()
    }

    func reloadCredentials() {
        credentials = ReEXAddonCredentialsStore.load(addonID: addonID)
    }

    func saveCredentials() {
        ReEXAddonCredentialsStore.save(credentials, addonID: addonID)
    }

    // MARK: - Rule Matching (Lightweight: dormant on non-matching pages)

    func matches(url: URL?) -> Bool {
        guard let url else { return false }
        let host = (url.host ?? "").lowercased()
        let full = url.absoluteString.lowercased()
        for rule in rules where rule.isEnabled {
            let pat = rule.pattern.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !pat.isEmpty else { continue }
            if pat == "*" || pat == "*://*/*" || pat == "<all_urls>" { return true }
            if pat.contains("*") {
                let regexPat = "^" + NSRegularExpression.escapedPattern(for: pat).replacingOccurrences(of: "\\*", with: ".*") + "$"
                if full.range(of: regexPat, options: .regularExpression) != nil { return true }
            } else if host == pat || host.hasSuffix("." + pat) || full.contains(pat) {
                return true
            }
        }
        return false
    }

    func handlePageFinished(webView: WKWebView, url: URL) {
        currentURL = url
        isPageMatched = matches(url: url)
        guard isPageMatched else {
            isSelectMode = false
            return
        }
        injectInteractiveSelector(into: webView)
        syncStockHighlights(into: webView)
    }

    func toggleSelectMode(webView: WKWebView) {
        isSelectMode.toggle()
        let enabledStr = isSelectMode ? "true" : "false"
        webView.evaluateJavaScript("window.__reexRouteSetSelect && window.__reexRouteSetSelect(\(enabledStr));")
    }

    func addCurrentPageCards(webView: WKWebView) async {
        let js = """
        (function(){
          var cards = document.querySelectorAll(\(jsLiteral(config.cardSelector)));
          var out = [];
          var seen = {};
          cards.forEach(function(c){
            var a = c.matches('a[href]') ? c : c.querySelector(\(jsLiteral(config.linkSelector)));
            if (!a || !a.href) return;
            var href = a.href;
            if (seen[href]) return;
            seen[href] = 1;
            var tEl = c.querySelector(\(jsLiteral(config.titleSelector)));
            var imgEl = c.querySelector(\(jsLiteral(config.thumbSelector)));
            var lEl = c.querySelector(\(jsLiteral(config.likesSelector)));
            out.push({
              url: href,
              title: ((tEl && tEl.textContent) || a.title || a.textContent || href).trim(),
              thumb: (imgEl && (imgEl.getAttribute('data-src') || imgEl.src)) || '',
              metric: (lEl && lEl.textContent || '').trim()
            });
          });
          return out.slice(0, 200);
        })();
        """
        let raw = await evalJS(webView, js) as? [[String: String]] ?? []
        var added = 0
        for item in raw {
            guard let u = item["url"], !u.isEmpty else { continue }
            if !stock.contains(where: { $0.url == u }) {
                stock.append(GenericRouteStockItem(
                    url: u,
                    title: item["title"] ?? u,
                    thumbURL: item["thumb"] ?? "",
                    metricText: item["metric"] ?? ""
                ))
                added += 1
            }
        }
        saveState()
        syncStockHighlights(into: webView)
        statusMessage = "\(added) 件をストックに追加（合計 \(stock.count) 件）"
    }

    func toggleStock(url: String, title: String, thumb: String, metric: String, webView: WKWebView?) {
        if let idx = stock.firstIndex(where: { $0.url == url }) {
            stock.remove(at: idx)
        } else {
            stock.append(GenericRouteStockItem(url: url, title: title.isEmpty ? url : title, thumbURL: thumb, metricText: metric))
        }
        saveState()
        if let webView { syncStockHighlights(into: webView) }
    }

    func clearStock(webView: WKWebView?) {
        stock.removeAll()
        saveState()
        if let webView { syncStockHighlights(into: webView) }
        statusMessage = "ストックをクリアしました"
    }

    func addCurrentBookmark(webView: WKWebView) {
        guard let url = webView.url?.absoluteString, !url.isEmpty else { return }
        if !bookmarks.contains(where: { $0.url == url }) {
            bookmarks.insert(GenericRouteBookmark(url: url, title: webView.title ?? url), at: 0)
            saveState()
            statusMessage = "ブックマークに追加しました"
        }
    }

    // MARK: - Background Multi-Page HTML Extraction

    func startBackgroundCrawl(webView: WKWebView, maxPages: Int = 5) {
        guard let startURL = webView.url else { return }
        stopBackgroundCrawl()
        isBackgroundSearching = true
        bgSearchProgressText = "1/\(maxPages) ページ取得中..."

        bgSearchTask = Task { [weak self] in
            guard let self else { return }
            let cookies = await withCheckedContinuation { (cont: CheckedContinuation<[HTTPCookie], Never>) in
                webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { list in cont.resume(returning: list) }
            }
            var nextURL: URL? = startURL
            var totalAdded = 0
            for page in 1...maxPages {
                if Task.isCancelled { break }
                guard let url = nextURL else { break }
                bgSearchProgressText = "\(page)/\(maxPages) ページ解析中..."
                guard let html = await fetchHTML(url: url, cookies: cookies) else { break }
                let links = extractLinksFromHTML(html: html, baseURL: url)
                for link in links {
                    if !stock.contains(where: { $0.url == link.url }) {
                        stock.append(link)
                        totalAdded += 1
                    }
                }
                nextURL = findNextPageURL(in: html, baseURL: url)
                try? await Task.sleep(nanoseconds: 450_000_000)
            }
            saveState()
            syncStockHighlights(into: webView)
            isBackgroundSearching = false
            bgSearchProgressText = ""
            statusMessage = "バックグラウンド探索完了（+\(totalAdded) 件）"
        }
    }

    func stopBackgroundCrawl() {
        bgSearchTask?.cancel()
        bgSearchTask = nil
        isBackgroundSearching = false
        bgSearchProgressText = ""
    }

    // MARK: - Dispatch Stock to Configured Endpoint

    func sendStockToEndpoint(webView: WKWebView?) async {
        let base = credentials.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !base.isEmpty else {
            statusMessage = "先に設定画面でサーバーURLを入力してください"
            return
        }
        guard !stock.isEmpty else {
            statusMessage = "送信するストックがありません"
            return
        }
        guard let endpoint = URL(string: base + (config.sendJobsPath.hasPrefix("/") ? config.sendJobsPath : "/\(config.sendJobsPath)")) else {
            statusMessage = "送信先URLが不正です"
            return
        }

        isSending = true
        defer { isSending = false }

        let activePreset = presets.first(where: { $0.id == selectedPresetID })
        var payload: [String: Any] = [
            config.jobsURLField: stock.map(\.url)
        ]
        if let mode = activePreset?.mode, !mode.isEmpty {
            payload[config.jobsModeField] = mode
        }
        if let extra = activePreset?.extraParams {
            for (k, v) in extra { payload[k] = v }
        }

        var req = URLRequest(url: endpoint)
        req.httpMethod = "POST"
        req.timeoutInterval = 25
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !credentials.apiToken.isEmpty {
            let headerName = config.authHeaderName.isEmpty ? "Authorization" : config.authHeaderName
            let val = config.authHeaderPrefix.isEmpty ? credentials.apiToken : "\(config.authHeaderPrefix) \(credentials.apiToken)"
            req.setValue(val, forHTTPHeaderField: headerName)
        }
        req.httpBody = try? JSONSerialization.data(withJSONObject: payload)

        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if (200...299).contains(code) {
                let sentCount = stock.count
                stock.removeAll()
                saveState()
                if let webView { syncStockHighlights(into: webView) }
                statusMessage = "\(sentCount) 件を正常送信しました (HTTP \(code))"
                ReEXToastManager.shared.show("\(displayName): \(sentCount) 件送信完了")
            } else {
                let msg = String(data: data, encoding: .utf8) ?? "HTTP \(code)"
                statusMessage = "送信エラー (\(code)): \(msg.prefix(80))"
            }
        } catch {
            statusMessage = "通信エラー: \(error.localizedDescription)"
        }
    }

    // MARK: - JS Bridge Helpers

    var handlerName: String { "reexRoute_\(addonID.replacingOccurrences(of: "[^a-zA-Z0-9_]", with: "_", options: .regularExpression))" }

    func handleBridgeMessage(_ body: Any, webView: WKWebView) {
        guard let dict = body as? [String: Any],
              let action = dict["action"] as? String else { return }
        if action == "toggleStock", let url = dict["url"] as? String {
            toggleStock(
                url: url,
                title: dict["title"] as? String ?? url,
                thumb: dict["thumb"] as? String ?? "",
                metric: dict["metric"] as? String ?? "",
                webView: webView
            )
        }
    }

    private func injectInteractiveSelector(into webView: WKWebView) {
        let js = """
        (function(){
          if (window.__reexRouteInit_\(handlerName)) return;
          window.__reexRouteInit_\(handlerName) = true;
          var selectMode = false;
          var stocked = new Set();
          var style = document.createElement('style');
          style.textContent = '.reex-route-stocked{outline:3px solid #38BDF8 !important; outline-offset:-2px !important; box-shadow:0 0 12px rgba(56,189,248,0.5) !important;}';
          document.head && document.head.appendChild(style);
          window.__reexRouteSetSelect = function(flag){ selectMode = !!flag; };
          window.__reexRouteSync = function(urls){
            stocked = new Set(urls || []);
            document.querySelectorAll(\(jsLiteral(config.cardSelector))).forEach(function(c){
              var a = c.matches('a[href]') ? c : c.querySelector(\(jsLiteral(config.linkSelector)));
              if (!a || !a.href) return;
              if (stocked.has(a.href)) c.classList.add('reex-route-stocked');
              else c.classList.remove('reex-route-stocked');
            });
          };
          document.addEventListener('click', function(ev){
            if (!selectMode) return;
            var card = ev.target && ev.target.closest ? ev.target.closest(\(jsLiteral(config.cardSelector))) : null;
            if (!card) return;
            var a = card.matches('a[href]') ? card : card.querySelector(\(jsLiteral(config.linkSelector)));
            if (!a || !a.href) return;
            ev.preventDefault();
            ev.stopPropagation();
            var tEl = card.querySelector(\(jsLiteral(config.titleSelector)));
            var imgEl = card.querySelector(\(jsLiteral(config.thumbSelector)));
            var lEl = card.querySelector(\(jsLiteral(config.likesSelector)));
            window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers[\(jsLiteral(handlerName))] &&
              window.webkit.messageHandlers[\(jsLiteral(handlerName))].postMessage({
                action: 'toggleStock',
                url: a.href,
                title: ((tEl && tEl.textContent) || a.title || a.textContent || a.href).trim(),
                thumb: (imgEl && (imgEl.getAttribute('data-src') || imgEl.src)) || '',
                metric: (lEl && lEl.textContent || '').trim()
              });
          }, true);
        })();
        """
        webView.evaluateJavaScript(js)
    }

    private func syncStockHighlights(into webView: WKWebView) {
        let urls = stock.map(\.url)
        guard let data = try? JSONSerialization.data(withJSONObject: urls),
              let jsonStr = String(data: data, encoding: .utf8) else { return }
        webView.evaluateJavaScript("window.__reexRouteSync && window.__reexRouteSync(\(jsonStr));")
    }

    private func fetchHTML(url: URL, cookies: [HTTPCookie]) async -> String? {
        var req = URLRequest(url: url)
        req.timeoutInterval = 12
        let matching = cookies.filter { url.host?.hasSuffix($0.domain.trimmingCharacters(in: CharacterSet(charactersIn: "."))) == true }
        let headers = HTTPCookie.requestHeaderFields(with: matching)
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private func extractLinksFromHTML(html: String, baseURL: URL) -> [GenericRouteStockItem] {
        guard let regex = try? NSRegularExpression(pattern: "<a[^>]+href=[\"']([^\"']+)[\"'][^>]*>([\\s\\S]*?)</a>", options: .caseInsensitive) else {
            return []
        }
        let ns = html as NSString
        var out: [GenericRouteStockItem] = []
        var seen = Set<String>()
        for m in regex.matches(in: html, range: NSRange(location: 0, length: ns.length)) where m.numberOfRanges >= 3 {
            let href = ns.substring(with: m.range(at: 1))
            guard let resolved = URL(string: href, relativeTo: baseURL)?.absoluteURL else { continue }
            guard matches(url: resolved), resolved.path.count > 4 else { continue }
            let rawText = ns.substring(with: m.range(at: 2))
                .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if seen.insert(resolved.absoluteString).inserted {
                out.append(GenericRouteStockItem(url: resolved.absoluteString, title: rawText.isEmpty ? resolved.lastPathComponent : rawText, thumbURL: "", metricText: ""))
            }
            if out.count >= 80 { break }
        }
        return out
    }

    private func findNextPageURL(in html: String, baseURL: URL) -> URL? {
        let patterns = [
            "<a[^>]+rel=[\"']next[\"'][^>]+href=[\"']([^\"']+)[\"']",
            "<a[^>]+href=[\"']([^\"']+)[\"'][^>]+rel=[\"']next[\"']"
        ]
        for pat in patterns {
            if let regex = try? NSRegularExpression(pattern: pat, options: .caseInsensitive) {
                let ns = html as NSString
                if let m = regex.firstMatch(in: html, range: NSRange(location: 0, length: ns.length)), m.numberOfRanges >= 2 {
                    return URL(string: ns.substring(with: m.range(at: 1)), relativeTo: baseURL)?.absoluteURL
                }
            }
        }
        return nil
    }

    private func evalJS(_ webView: WKWebView, _ js: String) async -> Any? {
        await withCheckedContinuation { cont in
            webView.evaluateJavaScript(js) { res, _ in cont.resume(returning: res) }
        }
    }

    private func jsLiteral(_ s: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: [s]),
              let arrStr = String(data: data, encoding: .utf8),
              arrStr.count >= 2 else { return "\"\"" }
        return String(arrStr.dropFirst().dropLast())
    }

    private func loadState() {
        guard let data = try? Data(contentsOf: stateFileURL),
              let state = try? JSONDecoder().decode(PersistedState.self, from: data) else { return }
        if !state.rules.isEmpty { rules = state.rules }
        if !state.presets.isEmpty { presets = state.presets }
        selectedPresetID = state.selectedPresetID
        stock = state.stock
        bookmarks = state.bookmarks
    }

    func saveState() {
        let state = PersistedState(rules: rules, presets: presets, selectedPresetID: selectedPresetID, stock: stock, bookmarks: bookmarks)
        if let data = try? JSONEncoder().encode(state) {
            try? data.write(to: stateFileURL, options: .atomic)
        }
    }
}

// MARK: - Floating Overlay View & Plugin Adapter

struct GenericRouteExtractorOverlayView: View {
    @ObservedObject var controller: GenericRouteExtractorController
    let webView: WKWebView
    @State private var showSettings = false

    private var accent: Color { Color(hex: controller.accentHex) }

    var body: some View {
        if controller.isPageMatched {
            VStack(alignment: .trailing, spacing: 8) {
                if controller.isPanelExpanded {
                    expandedPanel
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }

                HStack(spacing: 8) {
                    if controller.isSelectMode {
                        Button {
                            controller.toggleSelectMode(webView: webView)
                        } label: {
                            Label("選択中", systemImage: "checkmark.circle.fill")
                                .font(.caption2.weight(.bold))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .background(accent)
                                .foregroundStyle(.black)
                                .clipShape(Capsule())
                        }
                    }

                    Button {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                            controller.isPanelExpanded.toggle()
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: controller.isPanelExpanded ? "xmark" : "paperplane.circle.fill")
                            Text(controller.stock.isEmpty ? controller.displayName : "\(controller.stock.count)")
                                .font(.caption.weight(.bold).monospacedDigit())
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(accent)
                        .foregroundStyle(.black)
                        .clipShape(Capsule())
                        .shadow(color: .black.opacity(0.35), radius: 6, y: 3)
                    }
                }
            }
            .padding(.trailing, 12)
            .padding(.bottom, 64)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            .sheet(isPresented: $showSettings) {
                GenericRouteExtractorSettingsSheet(controller: controller)
            }
        }
    }

    private var expandedPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(controller.displayName)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white)
                Spacer()
                Button {
                    showSettings = true
                } label: {
                    Image(systemName: "gearshape.fill")
                        .foregroundStyle(accent)
                }
            }

            if !controller.presets.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(controller.presets) { preset in
                            let sel = controller.selectedPresetID == preset.id
                            Button {
                                controller.selectedPresetID = preset.id
                                controller.saveState()
                            } label: {
                                Text(preset.name)
                                    .font(.caption2.weight(.bold))
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 5)
                                    .background(sel ? accent : ReEXTheme.surfaceElevated)
                                    .foregroundStyle(sel ? .black : .white)
                                    .clipShape(Capsule())
                            }
                        }
                    }
                }
            }

            HStack(spacing: 6) {
                Button {
                    controller.toggleSelectMode(webView: webView)
                } label: {
                    Label(controller.isSelectMode ? "選択終了" : "選択モード", systemImage: "hand.tap")
                        .font(.caption2.weight(.bold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .background(controller.isSelectMode ? accent : ReEXTheme.surfaceElevated)
                        .foregroundStyle(controller.isSelectMode ? .black : .white)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                }

                Button {
                    Task { await controller.addCurrentPageCards(webView: webView) }
                } label: {
                    Label("ページ一括", systemImage: "plus.rectangle.on.rectangle")
                        .font(.caption2.weight(.bold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .background(ReEXTheme.surfaceElevated)
                        .foregroundStyle(.white)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                }
            }

            HStack(spacing: 6) {
                Button {
                    if controller.isBackgroundSearching {
                        controller.stopBackgroundCrawl()
                    } else {
                        controller.startBackgroundCrawl(webView: webView)
                    }
                } label: {
                    Label(controller.isBackgroundSearching ? "停止" : "BG探索", systemImage: controller.isBackgroundSearching ? "stop.fill" : "magnifyingglass")
                        .font(.caption2.weight(.bold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .background(ReEXTheme.surfaceElevated)
                        .foregroundStyle(.white)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                }

                Button {
                    controller.addCurrentBookmark(webView: webView)
                } label: {
                    Image(systemName: "bookmark.fill")
                        .font(.caption)
                        .padding(7)
                        .background(ReEXTheme.surfaceElevated)
                        .foregroundStyle(accent)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                }

                Button {
                    controller.clearStock(webView: webView)
                } label: {
                    Image(systemName: "trash")
                        .font(.caption)
                        .padding(7)
                        .background(ReEXTheme.surfaceElevated)
                        .foregroundStyle(ReEXTheme.danger)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                }
            }

            Button {
                Task { await controller.sendStockToEndpoint(webView: webView) }
            } label: {
                HStack {
                    if controller.isSending {
                        ProgressView().tint(.black).scaleEffect(0.8)
                    } else {
                        Image(systemName: "paperplane.fill")
                    }
                    Text("ストックを送信 (\(controller.stock.count)件)")
                        .font(.caption.weight(.bold))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 9)
                .background(accent)
                .foregroundStyle(.black)
                .clipShape(RoundedRectangle(cornerRadius: 10))
            }
            .disabled(controller.isSending || controller.stock.isEmpty)

            if !controller.bgSearchProgressText.isEmpty {
                Text(controller.bgSearchProgressText)
                    .font(.caption2)
                    .foregroundStyle(accent)
            }
            if !controller.statusMessage.isEmpty {
                Text(controller.statusMessage)
                    .font(.caption2)
                    .foregroundStyle(ReEXTheme.textSecondary)
                    .lineLimit(2)
            }
        }
        .padding(12)
        .frame(width: 264)
        .background(ReEXTheme.surface.opacity(0.96))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.white.opacity(0.12), lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .shadow(color: .black.opacity(0.45), radius: 10, y: 4)
    }
}

struct GenericRouteExtractorSettingsSheet: View {
    @ObservedObject var controller: GenericRouteExtractorController
    @Environment(\.dismiss) private var dismiss
    @State private var newPattern = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("接続先（端末ローカル保存）") {
                    TextField(controller.config.baseURLPlaceholder, text: $controller.credentials.baseURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("API トークン（任意）", text: $controller.credentials.apiToken)
                    Button("接続設定を保存") {
                        controller.saveCredentials()
                        ReEXToastManager.shared.show("接続設定を保存しました")
                    }
                    .foregroundStyle(ReEXTheme.accent)
                }

                Section("有効化URLルール") {
                    ForEach($controller.rules) { $rule in
                        Toggle(rule.pattern, isOn: $rule.isEnabled)
                            .onChange(of: rule.isEnabled) { _, _ in controller.saveState() }
                    }
                    .onDelete { idx in
                        controller.rules.remove(atOffsets: idx)
                        controller.saveState()
                    }
                    HStack {
                        TextField("ドメインまたはワイルドカード", text: $newPattern)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Button("追加") {
                            let trimmed = newPattern.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !trimmed.isEmpty else { return }
                            controller.rules.append(RouteExtractorRuleConfig(label: trimmed, pattern: trimmed))
                            controller.saveState()
                            newPattern = ""
                        }
                    }
                }
            }
            .navigationTitle("\(controller.displayName) 設定")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完了") {
                        controller.saveCredentials()
                        dismiss()
                    }
                }
            }
        }
    }
}

@MainActor
final class GenericRouteExtractorBrowserPlugin: ReEXBrowserExtensionPlugin {
    let id: String
    let displayName: String
    let controller: GenericRouteExtractorController

    init(manifest: ReEXAddonManifest, config: RouteExtractorAddonConfig) {
        self.id = manifest.id
        self.displayName = manifest.name
        self.controller = GenericRouteExtractorController(manifest: manifest, config: config)
    }

    var scriptMessageHandlerNames: [String] { [controller.handlerName] }

    func handleScriptMessage(name: String, body: Any, webView: WKWebView) {
        guard name == controller.handlerName else { return }
        controller.handleBridgeMessage(body, webView: webView)
    }

    func webViewDidFinishNavigation(_ webView: WKWebView, url: URL) {
        controller.handlePageFinished(webView: webView, url: url)
    }

    func makeFloatingOverlay(webView: WKWebView) -> AnyView? {
        AnyView(GenericRouteExtractorOverlayView(controller: controller, webView: webView))
    }

    func makeSettingsSheet() -> AnyView? {
        AnyView(GenericRouteExtractorSettingsSheet(controller: controller))
    }
}
