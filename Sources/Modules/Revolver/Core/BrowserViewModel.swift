// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import Combine
import Foundation
import SwiftUI
import WebKit

@MainActor
final class BrowserViewModel: NSObject, ObservableObject {
    // MARK: - Integrated Module Controllers
    let drbcManager = DRBCManager()

    // MARK: - Tool Activation Toggles (Persisted)
    @Published var apiWatcherEnabled: Bool = false
    @Published var debugToolsEnabled: Bool = true
    @Published var userscriptsEnabled: Bool = true

    // MARK: - Multi-Tab & Navigation
    @Published var tabs: [BrowserTab] = []
    @Published var activeTabID: UUID = UUID()
    @Published var webView: WKWebView!
    @Published var urlText: String = "https://www.google.com"
    @Published var currentTitle: String = ""
    @Published var currentURL: URL?
    @Published var canGoBack: Bool = false
    @Published var canGoForward: Bool = false
    @Published var isLoading: Bool = false
    @Published var estimatedProgress: Double = 0.0

    // MARK: - Bookmarks & History
    @Published var bookmarks: [BookmarkItem] = []
    @Published var history: [HistoryEntry] = []

    // MARK: - Profile & UA
    @Published var activeProfile: BrowserProfile = .defaultProfile
    @Published var userAgentMode: UserAgentMode = .mobile

    // MARK: - Storage & Snapshots
    @Published var storageArea: StorageArea = .local
    @Published var storageEntries: [StorageEntry] = []
    @Published var snapshots: [StorageSnapshot] = []
    @Published var storageDiffs: [StorageDiffEvent] = []

    // MARK: - Cookies & IndexedDB
    @Published var cookies: [CookieItem] = []
    @Published var idbDatabases: [IDBDatabaseInfo] = []
    @Published var idbRecords: [IDBRecordItem] = []

    // MARK: - Scanner & Console
    @Published var scanResults: [ScanResultItem] = []
    @Published var consoleLogs: [ConsoleLogEvent] = []
    @Published var lastEvalOutput: String = ""

    // MARK: - Downloaded JS Inspector & Patcher
    @Published var loadedScripts: [LoadedScriptInfo] = []
    @Published var selectedScriptURL: String = ""
    @Published var extractedConstants: [ExtractedJSConstant] = []
    @Published var isAnalyzingScript: Bool = false
    @Published var jsPatchRules: [JSPatchRule] = []
    @Published var isPatchedPageActive: Bool = false
    @Published var isDownloadingJS: Bool = false
    @Published var lastDownloadedJSFileURL: URL?

    // MARK: - Network Monitor
    @Published var networkLogs: [NetworkLogEvent] = []

    // MARK: - Modes & Advanced Random Control
    @Published var speedMultiplier: Double = 1.0
    @Published var timeOffsetHours: Double = 0.0
    @Published var randomMode: RandomMode = .normal
    @Published var fixedRandomValue: Double = 0.001
    @Published var fixedRandomText: String = "0.001"
    @Published var randomMinValue: Double = 0.0
    @Published var randomMaxValue: Double = 0.05
    @Published var randomBiasPower: Double = 3.0
    @Published var randomSequenceText: String = "0.0001, 0.01, 0.5, 0.999"
    @Published var hookCryptoRandom: Bool = true
    @Published var randomLogEnabled: Bool = false
    @Published var randomLogs: [RandomLogEntry] = []

    @Published var clickerSelector: String = ""
    @Published var clickerIntervalMs: Double = 200
    @Published var isClickerRunning: Bool = false
    @Published var isPickerWaiting: Bool = false

    // MARK: - Userscripts
    @Published var userScripts: [UserScriptItem] = []

    // MARK: - Status Toast
    @Published var toastMessage: String?

    private var webViewObservations: [NSKeyValueObservation] = []
    private var cancellables = Set<AnyCancellable>()
    private let snapshotsKey = "Revolver.Snapshots.v1"
    private let scriptsKey = "Revolver.UserScripts.v1"
    private let jsPatchesKey = "Revolver.JSPatches.v1"
    private let bookmarksKey = "Revolver.Bookmarks.v1"
    private let historyKey = "Revolver.History.v1"
    private let lastURLKey = "Revolver.LastVisitedURL.v1"
    private let toolTogglesKey = "Revolver.ToolToggles.v1"

    var isCurrentPageBookmarked: Bool {
        guard let urlStr = currentURL?.absoluteString else { return false }
        return bookmarks.contains { $0.url == urlStr }
    }

    override init() {
        super.init()
        loadPersistedData()

        drbcManager.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        drbcManager.onToast = { [weak self] msg in
            self?.showToast(msg)
        }

        let initialURL = loadLastVisitedURL() ?? URL(string: "https://www.google.com")!
        self.urlText = initialURL.absoluteString
        openNewTab(url: initialURL, switchTo: true)
    }

    // MARK: - WebView Factory & Multi-Tab Management

    private func makeWebView() -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []

        switch activeProfile {
        case .defaultProfile:
            config.websiteDataStore = .default()
        case .ephemeral:
            config.websiteDataStore = .nonPersistent()
        case .slot2, .slot3:
            if #available(iOS 17.0, *), let id = activeProfile.storeIdentifier {
                config.websiteDataStore = WKWebsiteDataStore(forIdentifier: id)
            } else {
                config.websiteDataStore = .default()
            }
        }

        let contentController = WKUserContentController()
        let weakHandler = WeakScriptMessageHandler(delegate: self)
        let weakReplyHandler = WeakScriptMessageHandlerWithReply(delegate: self)

        contentController.add(weakHandler, name: "pdbBridge")
        contentController.add(weakHandler, name: "drbcBridge")
        contentController.add(weakHandler, name: RevolverPasskeyManager.handlerName)
        contentController.addScriptMessageHandler(weakReplyHandler, contentWorld: .page, name: "gmBridge")

        // 0. Native Passkey / WebAuthn Bridge (.atDocumentStart, All Frames)
        let passkeyScript = WKUserScript(
            source: RevolverPasskeyManager.injectedScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false
        )
        contentController.addUserScript(passkeyScript)

        // 1. PocketDev Core Runtime (.atDocumentStart)
        let coreScript = WKUserScript(
            source: InjectedScripts.coreRuntimeJS,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false
        )
        contentController.addUserScript(coreScript)

        // 2. API Watcher Native Bridge (.atDocumentStart, All Frames)
        let drbcScript = WKUserScript(
            source: DRBCInjectedScript.source,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false
        )
        contentController.addUserScript(drbcScript)

        // 3. Optional Registered Browser Extensions (via ReEXExtensionRegistry)
        for ext in ReEXExtensionRegistry.shared.browserExtensions {
            for handlerName in ext.scriptMessageHandlerNames {
                contentController.add(weakHandler, name: handlerName)
            }
            for script in ext.userScripts {
                contentController.addUserScript(script)
            }
        }

        // 4. Enabled UserScripts (gated by userscriptsEnabled toggle)
        if userscriptsEnabled {
            for script in userScripts where script.isEnabled {
                let js = UserscriptParser.buildExecutableJS(for: script)
                let injectionTime: WKUserScriptInjectionTime = script.runAt == "document-start" ? .atDocumentStart : .atDocumentEnd
                let wkScript = WKUserScript(source: js, injectionTime: injectionTime, forMainFrameOnly: false)
                contentController.addUserScript(wkScript)
            }
        }

        config.userContentController = contentController

        let wv = WKWebView(frame: .zero, configuration: config)
        wv.navigationDelegate = self
        wv.uiDelegate = self
        wv.allowsBackForwardNavigationGestures = true
        wv.customUserAgent = userAgentMode.customUserAgent
        return wv
    }

    @discardableResult
    func openNewTab(url: URL? = nil, switchTo: Bool = true) -> BrowserTab {
        let wv = makeWebView()
        let targetURL = url ?? URL(string: "https://www.google.com")!
        let tab = BrowserTab(webView: wv, title: targetURL.host ?? "新しいタブ", url: targetURL)
        tabs.append(tab)
        wv.load(URLRequest(url: targetURL))

        if switchTo || tabs.count == 1 {
            selectTab(tab.id)
        }
        return tab
    }

    func selectTab(_ id: UUID) {
        guard let tab = tabs.first(where: { $0.id == id }) else { return }
        activeTabID = tab.id
        tab.lastActiveAt = Date()

        // Wake sleeping tab seamlessly by reloading its preserved URL
        if tab.isSleeping {
            tab.isSleeping = false
            if let savedURL = tab.url {
                tab.webView.load(URLRequest(url: savedURL))
            }
        }
        tab.webView.setAllMediaPlaybackSuspended(false)

        // Suspend media on every background tab and auto-sleep tabs beyond the 2 most recent in Power Saver mode
        for other in tabs where other.id != tab.id {
            other.webView.setAllMediaPlaybackSuspended(true)
        }
        sleepExcessBackgroundTabsIfNeeded(keepAwakeCount: 2)

        attachActiveWebView(tab.webView)
        isPatchedPageActive = tab.isPatchedPageActive
        syncNavState()
        drbcManager.syncConfigToWebView(tab.webView, isToolEnabled: apiWatcherEnabled)
    }

    func sleepExcessBackgroundTabsIfNeeded(keepAwakeCount: Int = 2) {
        guard AppPreferences.shared.powerSaverModeEnabled else { return }
        let sorted = tabs.sorted { $0.lastActiveAt > $1.lastActiveAt }
        let keepIDs = Set(sorted.prefix(max(1, keepAwakeCount)).map(\.id))
        for tab in tabs where tab.id != activeTabID && !keepIDs.contains(tab.id) && !tab.isSleeping {
            if let liveURL = tab.webView.url, liveURL.absoluteString != "about:blank" {
                tab.url = liveURL
            }
            if let liveTitle = tab.webView.title, !liveTitle.isEmpty {
                tab.title = liveTitle
            }
            tab.webView.setAllMediaPlaybackSuspended(true)
            tab.webView.stopLoading()
            tab.webView.loadHTMLString("", baseURL: nil)
            tab.isSleeping = true
        }
    }

    func setBrowserVisible(_ visible: Bool) {
        if visible {
            if let active = tabs.first(where: { $0.id == activeTabID }) {
                active.webView.setAllMediaPlaybackSuspended(false)
            }
        } else {
            for tab in tabs {
                tab.webView.setAllMediaPlaybackSuspended(true)
            }
            sleepExcessBackgroundTabsIfNeeded(keepAwakeCount: 2)
        }
    }

    func closeTab(_ id: UUID) {
        guard let idx = tabs.firstIndex(where: { $0.id == id }) else { return }
        let removing = tabs[idx]
        removing.webView.stopLoading()
        removing.webView.navigationDelegate = nil
        removing.webView.uiDelegate = nil
        tabs.remove(at: idx)

        if tabs.isEmpty {
            openNewTab(url: URL(string: "https://www.google.com")!, switchTo: true)
            return
        }
        if activeTabID == id {
            let nextIdx = min(idx, tabs.count - 1)
            selectTab(tabs[nextIdx].id)
        }
    }

    func closeAllTabs() {
        for t in tabs {
            t.webView.stopLoading()
            t.webView.navigationDelegate = nil
            t.webView.uiDelegate = nil
        }
        tabs.removeAll()
        openNewTab(url: URL(string: "https://www.google.com")!, switchTo: true)
    }

    func rebuildWebView(initialURL: URL? = nil) {
        let newWV = makeWebView()
        let targetURL = initialURL ?? currentURL ?? URL(string: urlText) ?? URL(string: "https://www.google.com")!

        if let idx = tabs.firstIndex(where: { $0.id == activeTabID }) {
            let oldWV = tabs[idx].webView
            oldWV.stopLoading()
            oldWV.navigationDelegate = nil
            oldWV.uiDelegate = nil
            tabs[idx].webView = newWV
            tabs[idx].url = targetURL
            tabs[idx].isPatchedPageActive = false
        } else {
            let tab = BrowserTab(webView: newWV, title: targetURL.host ?? "新しいタブ", url: targetURL)
            tabs.append(tab)
            activeTabID = tab.id
        }

        attachActiveWebView(newWV)
        newWV.load(URLRequest(url: targetURL))
    }

    private func attachActiveWebView(_ wv: WKWebView) {
        webViewObservations.forEach { $0.invalidate() }
        webViewObservations = [
            wv.observe(\.estimatedProgress, options: [.new]) { [weak self] webView, _ in
                Task { @MainActor in
                    guard let self, self.webView === webView else { return }
                    self.estimatedProgress = webView.estimatedProgress
                    if let tab = self.tabs.first(where: { $0.webView === webView }) {
                        tab.estimatedProgress = webView.estimatedProgress
                    }
                }
            },
            wv.observe(\.url, options: [.new]) { [weak self] webView, _ in
                Task { @MainActor in
                    guard let self, self.webView === webView else { return }
                    self.updateTabMetadata(for: webView)
                    self.syncNavState()
                    if webView.url != nil {
                        self.saveLastURL()
                        self.drbcManager.syncConfigToWebView(webView, isToolEnabled: self.apiWatcherEnabled)
                    }
                }
            },
            wv.observe(\.title, options: [.new]) { [weak self] webView, _ in
                Task { @MainActor in
                    guard let self, self.webView === webView else { return }
                    self.updateTabMetadata(for: webView)
                    self.currentTitle = webView.title ?? ""
                }
            },
            wv.observe(\.canGoBack, options: [.new]) { [weak self] webView, _ in
                Task { @MainActor in
                    guard let self, self.webView === webView else { return }
                    self.canGoBack = webView.canGoBack
                }
            },
            wv.observe(\.canGoForward, options: [.new]) { [weak self] webView, _ in
                Task { @MainActor in
                    guard let self, self.webView === webView else { return }
                    self.canGoForward = webView.canGoForward
                }
            },
            wv.observe(\.isLoading, options: [.new]) { [weak self] webView, _ in
                Task { @MainActor in
                    guard let self, self.webView === webView else { return }
                    self.isLoading = webView.isLoading
                    if !webView.isLoading, let rc = webView.scrollView.refreshControl, rc.isRefreshing {
                        rc.endRefreshing()
                    }
                }
            }
        ]
        self.webView = wv
    }

    func selectAdjacentTab(offset: Int) {
        guard tabs.count > 1,
              let idx = tabs.firstIndex(where: { $0.id == activeTabID }) else { return }
        let nextIdx = idx + offset
        guard nextIdx >= 0 && nextIdx < tabs.count else { return }
        selectTab(tabs[nextIdx].id)
    }

    func backForwardHistory(back: Bool) -> [WKBackForwardListItem] {
        guard let wv = webView else { return [] }
        let list = back ? Array(wv.backForwardList.backList.reversed()) : wv.backForwardList.forwardList
        return Array(list.prefix(12))
    }

    func go(to item: WKBackForwardListItem) {
        webView?.go(to: item)
    }

    func fetchCookiesForCurrentTab() async -> [HTTPCookie] {
        guard let store = webView?.configuration.websiteDataStore.httpCookieStore else {
            return []
        }
        return await withCheckedContinuation { continuation in
            store.getAllCookies { cookies in
                continuation.resume(returning: cookies)
            }
        }
    }

    func switchProfile(to profile: BrowserProfile) {
        guard profile != activeProfile else { return }
        activeProfile = profile
        let urlToKeep = currentURL ?? URL(string: urlText)
        rebuildWebView(initialURL: urlToKeep)
        showToast("プロファイルを「\(profile.rawValue)」に切り替えました")
    }

    func switchUserAgent(to mode: UserAgentMode) {
        userAgentMode = mode
        for tab in tabs {
            tab.webView.customUserAgent = mode.customUserAgent
        }
        webView.reload()
        showToast("UAを「\(mode.rawValue)」に変更しました")
    }

    // MARK: - Navigation Actions

    func load(url: URL) {
        isPatchedPageActive = false
        urlText = url.absoluteString
        webView.load(URLRequest(url: url))
    }

    func navigate(to input: String) {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let targetURL: URL?
        if trimmed.contains("://") {
            targetURL = URL(string: trimmed)
        } else if trimmed.contains(".") && !trimmed.contains(" ") {
            targetURL = URL(string: "https://\(trimmed)")
        } else {
            let q = trimmed.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? trimmed
            targetURL = URL(string: "https://www.google.com/search?q=\(q)")
        }

        if let url = targetURL {
            load(url: url)
        }
    }

    func goBack() { webView.goBack() }
    func goForward() { webView.goForward() }
    func reloadOrStop() {
        if isLoading {
            webView.stopLoading()
        } else {
            isPatchedPageActive = false
            webView.reload()
        }
    }

    // MARK: - Bookmarks & History

    func toggleCurrentPageBookmark() {
        guard let url = currentURL else { return }
        let urlStr = url.absoluteString
        if let existing = bookmarks.first(where: { $0.url == urlStr }) {
            removeBookmark(existing.id)
            showToast("ブックマークから削除しました")
        } else {
            addBookmark(url: urlStr, title: currentTitle.isEmpty ? (url.host ?? urlStr) : currentTitle)
        }
    }

    func addBookmark(url: String, title: String) {
        guard !bookmarks.contains(where: { $0.url == url }) else {
            showToast("既にブックマーク済みです")
            return
        }
        let item = BookmarkItem(title: title.isEmpty ? url : title, url: url)
        bookmarks.insert(item, at: 0)
        persistBookmarks()
        showToast("ブックマークに追加しました")
    }

    func removeBookmark(_ id: UUID) {
        bookmarks.removeAll { $0.id == id }
        persistBookmarks()
    }

    private func recordHistory(url: URL, title: String) {
        let urlStr = url.absoluteString
        guard urlStr != "about:blank",
              let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https") else { return }
        if let first = history.first, first.url == urlStr {
            history[0].title = title.isEmpty ? first.title : title
            history[0].visitedAt = Date()
        } else {
            history.insert(HistoryEntry(title: title.isEmpty ? (url.host ?? urlStr) : title, url: urlStr), at: 0)
            if history.count > 500 {
                history.removeLast(history.count - 500)
            }
        }
        persistHistory()
    }

    func removeHistoryEntry(_ id: UUID) {
        history.removeAll { $0.id == id }
        persistHistory()
    }

    func clearHistory() {
        history.removeAll()
        persistHistory()
        showToast("履歴をクリアしました")
    }

    private struct RevolverSettingsDTO: Codable {
        var lastURL: String?
        var apiWatcher: Bool
        var debugTools: Bool
        var userscripts: Bool
    }

    private func revolverDataFile(_ name: String) -> URL {
        AppPathConfig.shared.fileURL(in: .revolverData, fileName: name)
    }

    private func revolverUserScriptsDir() -> URL {
        AppPathConfig.shared.directoryURL(for: .revolverUserScripts)
    }

    func saveLastURL() {
        guard let url = currentURL,
              let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https") else { return }
        UserDefaults.standard.set(url.absoluteString, forKey: lastURLKey)
        persistToolToggles()
    }

    private func loadLastVisitedURL() -> URL? {
        if let data = try? Data(contentsOf: revolverDataFile("settings.json")),
           let dto = try? JSONDecoder().decode(RevolverSettingsDTO.self, from: data),
           let raw = dto.lastURL,
           let url = URL(string: raw),
           let scheme = url.scheme?.lowercased(),
           (scheme == "http" || scheme == "https") {
            return url
        }
        guard let raw = UserDefaults.standard.string(forKey: lastURLKey),
              let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https") else { return nil }
        return url
    }

    private func persistBookmarks() {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(bookmarks) {
            try? data.write(to: revolverDataFile("bookmarks.json"), options: .atomic)
            UserDefaults.standard.set(data, forKey: bookmarksKey)
        }
    }

    private func persistHistory() {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(history) {
            try? data.write(to: revolverDataFile("history.json"), options: .atomic)
            UserDefaults.standard.set(data, forKey: historyKey)
        }
    }

    // MARK: - Storage API

    func refreshStorage() {
        let js = "window.__PDB__ ? window.__PDB__.getStorage('\(storageArea.rawValue)') : '{}'"
        webView.evaluateJavaScript(js) { [weak self] result, _ in
            guard let self, let jsonStr = result as? String,
                  let data = jsonStr.data(using: .utf8),
                  let dict = try? JSONSerialization.jsonObject(with: data) as? [String: String] else {
                return
            }
            Task { @MainActor in
                self.storageEntries = dict.keys.sorted().map { StorageEntry(key: $0, value: dict[$0] ?? "") }
            }
        }
    }

    func setStorageValue(key: String, value: String, reloadAfter: Bool = false) {
        guard let kJSON = encodeJSONString(key), let vJSON = encodeJSONString(value) else { return }
        let js = "window.__PDB__ && window.__PDB__.setStorage('\(storageArea.rawValue)', \(kJSON), \(vJSON))"
        webView.evaluateJavaScript(js) { [weak self] _, _ in
            Task { @MainActor in
                self?.refreshStorage()
                if reloadAfter { self?.webView.reload() }
                self?.showToast("保存しました: \(key)")
            }
        }
    }

    func deleteStorageKey(_ key: String) {
        guard let kJSON = encodeJSONString(key) else { return }
        let js = "window.__PDB__ && window.__PDB__.removeStorage('\(storageArea.rawValue)', \(kJSON))"
        webView.evaluateJavaScript(js) { [weak self] _, _ in
            Task { @MainActor in
                self?.refreshStorage()
            }
        }
    }

    func clearCurrentStorage() {
        let js = "window.__PDB__ && window.__PDB__.clearStorage('\(storageArea.rawValue)')"
        webView.evaluateJavaScript(js) { [weak self] _, _ in
            Task { @MainActor in
                self?.refreshStorage()
                self?.showToast("\(self?.storageArea.rawValue ?? "") をクリアしました")
            }
        }
    }

    // MARK: - Snapshots (Save Slots)

    func saveSnapshot(name: String) {
        let js = """
        JSON.stringify({
          local: JSON.parse(window.__PDB__ ? window.__PDB__.getStorage('localStorage') : '{}'),
          session: JSON.parse(window.__PDB__ ? window.__PDB__.getStorage('sessionStorage') : '{}')
        })
        """
        webView.evaluateJavaScript(js) { [weak self] result, _ in
            guard let self, let jsonStr = result as? String,
                  let data = jsonStr.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: [String: String]] else {
                return
            }
            Task { @MainActor in
                let snap = StorageSnapshot(
                    name: name.isEmpty ? "Slot \(self.snapshots.count + 1)" : name,
                    url: self.currentURL?.absoluteString ?? self.urlText,
                    localStorage: obj["local"] ?? [:],
                    sessionStorage: obj["session"] ?? [:]
                )
                self.snapshots.insert(snap, at: 0)
                self.persistSnapshots()
                self.showToast("スナップショット保存: \(snap.name)")
            }
        }
    }

    func restoreSnapshot(_ snapshot: StorageSnapshot, reloadAfter: Bool = true) {
        guard let localData = try? JSONSerialization.data(withJSONObject: snapshot.localStorage),
              let sessionData = try? JSONSerialization.data(withJSONObject: snapshot.sessionStorage),
              let localJSON = String(data: localData, encoding: .utf8),
              let sessionJSON = String(data: sessionData, encoding: .utf8) else {
            return
        }
        let js = "window.__PDB__ && window.__PDB__.restoreSnapshot(\(localJSON), \(sessionJSON))"
        webView.evaluateJavaScript(js) { [weak self] _, _ in
            Task { @MainActor in
                self?.refreshStorage()
                if reloadAfter { self?.webView.reload() }
                self?.showToast("復元しました: \(snapshot.name)")
            }
        }
    }

    func deleteSnapshot(_ snapshot: StorageSnapshot) {
        snapshots.removeAll { $0.id == snapshot.id }
        persistSnapshots()
    }

    // MARK: - Cookies (WKHTTPCookieStore)

    func refreshCookies() {
        let store = webView.configuration.websiteDataStore.httpCookieStore
        store.getAllCookies { [weak self] httpCookies in
            let currentHost = self?.currentURL?.host?.lowercased()
            let mapped = httpCookies.map { c in
                CookieItem(
                    name: c.name,
                    value: c.value,
                    domain: c.domain,
                    path: c.path,
                    isSecure: c.isSecure,
                    isHTTPOnly: c.isHTTPOnly,
                    expiresDate: c.expiresDate
                )
            }.sorted { lhs, rhs in
                let lMatch = currentHost.map { lhs.domain.lowercased().contains($0) || $0.contains(lhs.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))) } ?? false
                let rMatch = currentHost.map { rhs.domain.lowercased().contains($0) || $0.contains(rhs.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))) } ?? false
                if lMatch != rMatch { return lMatch }
                return lhs.name < rhs.name
            }
            Task { @MainActor in
                self?.cookies = mapped
            }
        }
    }

    func saveCookie(_ item: CookieItem) {
        var props: [HTTPCookiePropertyKey: Any] = [
            .name: item.name,
            .value: item.value,
            .domain: item.domain.isEmpty ? (currentURL?.host ?? "") : item.domain,
            .path: item.path.isEmpty ? "/" : item.path
        ]
        if item.isSecure {
            props[.secure] = "TRUE"
        }
        if let expires = item.expiresDate {
            props[.expires] = expires
        }
        guard let cookie = HTTPCookie(properties: props) else { return }
        webView.configuration.websiteDataStore.httpCookieStore.setCookie(cookie) { [weak self] in
            Task { @MainActor in
                self?.refreshCookies()
                self?.showToast("Cookie保存: \(item.name)")
            }
        }
    }

    func deleteCookie(_ item: CookieItem) {
        let store = webView.configuration.websiteDataStore.httpCookieStore
        store.getAllCookies { [weak self] all in
            guard let target = all.first(where: { $0.name == item.name && $0.domain == item.domain && $0.path == item.path }) else { return }
            store.delete(target) {
                Task { @MainActor in
                    self?.refreshCookies()
                    self?.showToast("Cookie削除: \(item.name)")
                }
            }
        }
    }

    // MARK: - IndexedDB

    func refreshIDBDatabases() {
        let js = "return window.__PDB__ ? await window.__PDB__.listIDB() : '[]';"
        webView.callAsyncJavaScript(js, arguments: [:], in: nil, in: .page) { [weak self] result in
            guard let self else { return }
            if case .success(let value) = result,
               let jsonStr = value as? String,
               let data = jsonStr.data(using: .utf8),
               let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
                let dbs = arr.compactMap { dict -> IDBDatabaseInfo? in
                    guard let name = dict["name"] as? String else { return nil }
                    let version = dict["version"] as? Int ?? 1
                    let stores = dict["stores"] as? [String] ?? []
                    return IDBDatabaseInfo(name: name, version: version, stores: stores)
                }
                Task { @MainActor in
                    self.idbDatabases = dbs
                }
            }
        }
    }

    func loadIDBRecords(dbName: String, storeName: String) {
        let js = "return window.__PDB__ ? await window.__PDB__.readIDB(dbName, storeName) : '[]';"
        webView.callAsyncJavaScript(js, arguments: ["dbName": dbName, "storeName": storeName], in: nil, in: .page) { [weak self] result in
            guard let self else { return }
            if case .success(let value) = result,
               let jsonStr = value as? String,
               let data = jsonStr.data(using: .utf8),
               let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
                let recs = arr.compactMap { dict -> IDBRecordItem? in
                    guard let id = dict["id"] as? String,
                          let keyJSON = dict["keyJSON"] as? String,
                          let valueJSON = dict["valueJSON"] as? String else { return nil }
                    return IDBRecordItem(id: id, keyJSON: keyJSON, valueJSON: valueJSON)
                }
                Task { @MainActor in
                    self.idbRecords = recs
                }
            }
        }
    }

    func updateIDBRecord(dbName: String, storeName: String, keyJSON: String, valueJSON: String) {
        let js = "return window.__PDB__ ? await window.__PDB__.writeIDB(dbName, storeName, keyJSON, valueJSON) : false;"
        webView.callAsyncJavaScript(
            js,
            arguments: ["dbName": dbName, "storeName": storeName, "keyJSON": keyJSON, "valueJSON": valueJSON],
            in: nil,
            in: .page
        ) { [weak self] _ in
            Task { @MainActor in
                self?.loadIDBRecords(dbName: dbName, storeName: storeName)
                self?.showToast("IDBレコードを更新しました")
            }
        }
    }

    func deleteIDBRecord(dbName: String, storeName: String, keyJSON: String) {
        let js = "return window.__PDB__ ? await window.__PDB__.deleteIDB(dbName, storeName, keyJSON) : false;"
        webView.callAsyncJavaScript(
            js,
            arguments: ["dbName": dbName, "storeName": storeName, "keyJSON": keyJSON],
            in: nil,
            in: .page
        ) { [weak self] _ in
            Task { @MainActor in
                self?.loadIDBRecords(dbName: dbName, storeName: storeName)
            }
        }
    }

    // MARK: - Downloaded JS Inspector & Patcher

    func refreshLoadedScripts() {
        webView.evaluateJavaScript("window.__PDB__ ? window.__PDB__.listLoadedScripts() : '[]'") { [weak self] res, _ in
            guard let self, let jsonStr = res as? String,
                  let data = jsonStr.data(using: .utf8),
                  let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return }
            let items = arr.compactMap { d -> LoadedScriptInfo? in
                guard let urlStr = d["url"] as? String, let u = URL(string: urlStr) else { return nil }
                let isMod = d["isModule"] as? Bool ?? false
                let fname = u.lastPathComponent.isEmpty ? urlStr : u.lastPathComponent
                return LoadedScriptInfo(url: urlStr, filename: fname, isModule: isMod)
            }
            Task { @MainActor in
                self.loadedScripts = items
            }
        }
    }

    func analyzeDownloadedScript(_ script: LoadedScriptInfo) {
        selectedScriptURL = script.url
        isAnalyzingScript = true
        extractedConstants = []
        Task {
            do {
                let source = try await JSScriptPatcher.fetchText(from: script.url)
                let constants = JSScriptPatcher.extractConstants(from: source, scriptURL: script.url)
                self.extractedConstants = constants
                self.isAnalyzingScript = false
                self.showToast("\(script.filename) から \(constants.count)件の数値を抽出")
            } catch {
                self.isAnalyzingScript = false
                self.showToast("JSの取得に失敗しました")
            }
        }
    }

    func addJSPatchRule(scriptFilter: String, label: String, findText: String, replaceText: String) {
        let host = currentURL?.host ?? "*"
        let rule = JSPatchRule(
            host: host,
            scriptFilter: scriptFilter,
            label: label,
            findText: findText,
            replaceText: replaceText,
            isEnabled: true
        )
        jsPatchRules.insert(rule, at: 0)
        persistJSPatches()
        showToast("JSパッチ追加: \(label)")
    }

    func toggleJSPatchRule(_ rule: JSPatchRule) {
        guard let idx = jsPatchRules.firstIndex(where: { $0.id == rule.id }) else { return }
        jsPatchRules[idx].isEnabled.toggle()
        persistJSPatches()
    }

    func deleteJSPatchRule(_ rule: JSPatchRule) {
        jsPatchRules.removeAll { $0.id == rule.id }
        persistJSPatches()
    }

    func reloadWithJSPatches() {
        guard let targetURL = currentURL ?? URL(string: urlText) else { return }
        let host = targetURL.host ?? ""
        let matchingRules = jsPatchRules.filter { $0.isEnabled && ($0.host == "*" || $0.host == host) }
        guard !matchingRules.isEmpty else {
            showToast("有効なJSパッチがありません")
            return
        }
        Task {
            do {
                let (patchedHTML, count) = try await JSScriptPatcher.buildPatchedHTML(for: targetURL, rules: matchingRules)
                self.isPatchedPageActive = count > 0
                self.webView.loadHTMLString(patchedHTML, baseURL: targetURL)
                self.showToast("JSパッチ \(count)件を適用して再読み込みしました")
            } catch {
                self.showToast("パッチ適用に失敗しました: \(error.localizedDescription)")
            }
        }
    }

    // MARK: - Tool Activation Toggles

    func setToolEnabled(_ kind: RevolverToolKind, enabled: Bool) {
        switch kind {
        case .apiWatcher:
            apiWatcherEnabled = enabled
            for tab in tabs {
                drbcManager.syncConfigToWebView(tab.webView, isToolEnabled: enabled)
            }
            showToast(enabled ? "API監視をONにしました" : "API監視をOFFにしました")
        case .debugTools:
            debugToolsEnabled = enabled
            if !enabled {
                if isClickerRunning { toggleAutoClicker() }
                if speedMultiplier != 1.0 || timeOffsetHours != 0.0 { resetTimeControls() }
            }
            showToast(enabled ? "デバッグツールをONにしました" : "デバッグツールをOFFにしました")
        case .userscripts:
            userscriptsEnabled = enabled
            rebuildWebView(initialURL: currentURL)
            showToast(enabled ? "UserscriptをONにしました" : "UserscriptをOFFにしました")
        }
        persistToolToggles()
    }

    private func persistToolToggles() {
        let dict: [String: Bool] = [
            "apiWatcher": apiWatcherEnabled,
            "debugTools": debugToolsEnabled,
            "userscripts": userscriptsEnabled
        ]
        UserDefaults.standard.set(dict, forKey: toolTogglesKey)
        let dto = RevolverSettingsDTO(
            lastURL: currentURL?.absoluteString ?? UserDefaults.standard.string(forKey: lastURLKey),
            apiWatcher: apiWatcherEnabled,
            debugTools: debugToolsEnabled,
            userscripts: userscriptsEnabled
        )
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(dto) {
            try? data.write(to: revolverDataFile("settings.json"), options: .atomic)
        }
    }

    // MARK: - Executed JS Downloader

    private func sanitizeJSFilename(_ raw: String, fallbackIndex: Int) -> String {
        var name = raw.components(separatedBy: "?").first ?? raw
        name = name.components(separatedBy: "#").first ?? name
        let invalid = CharacterSet(charactersIn: "/:\\*?\"<>|")
        name = name.components(separatedBy: invalid).joined(separator: "_")
        name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty {
            name = "script_\(fallbackIndex).js"
        }
        if !name.lowercased().hasSuffix(".js") && !name.lowercased().hasSuffix(".mjs") {
            name += ".js"
        }
        return name
    }

    private func jsDownloadDirectory(for host: String) -> URL {
        let safeHost = host.isEmpty ? "unknown_host" : host.replacingOccurrences(of: ":", with: "_")
        let dir = AppPathConfig.shared.directoryURL(for: .revolverDownloadedJS)
            .appendingPathComponent(safeHost, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func fetchScriptData(from urlString: String, cookies: [HTTPCookie]) async throws -> Data {
        guard let url = URL(string: urlString) else {
            throw URLError(.badURL)
        }
        var req = URLRequest(url: url, timeoutInterval: 20)
        if let ua = userAgentMode.customUserAgent {
            req.setValue(ua, forHTTPHeaderField: "User-Agent")
        }
        if let referer = currentURL?.absoluteString {
            req.setValue(referer, forHTTPHeaderField: "Referer")
        }
        let matchingCookies = cookies.filter { cookie in
            guard let host = url.host?.lowercased() else { return false }
            let dom = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
            return host == dom || host.hasSuffix("." + dom)
        }
        if !matchingCookies.isEmpty {
            let headers = HTTPCookie.requestHeaderFields(with: matchingCookies)
            for (k, v) in headers {
                req.setValue(v, forHTTPHeaderField: k)
            }
        }
        let (data, response) = try await URLSession.shared.data(for: req)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw URLError(.badServerResponse)
        }
        return data
    }

    @discardableResult
    func downloadScript(_ script: LoadedScriptInfo) async -> URL? {
        isDownloadingJS = true
        defer { isDownloadingJS = false }
        let cookies = await fetchCookiesForCurrentTab()
        let host = URL(string: script.url)?.host ?? currentURL?.host ?? "unknown"
        let dir = jsDownloadDirectory(for: host)
        let filename = sanitizeJSFilename(script.filename, fallbackIndex: 1)
        let dest = dir.appendingPathComponent(filename)
        do {
            let data = try await fetchScriptData(from: script.url, cookies: cookies)
            try data.write(to: dest, options: .atomic)
            lastDownloadedJSFileURL = dest
            showToast("保存完了: DownloadedJS/\(host)/\(filename)")
            return dest
        } catch {
            showToast("JS保存失敗: \(script.filename)")
            return nil
        }
    }

    @discardableResult
    func downloadAllLoadedScripts() async -> Int {
        guard !loadedScripts.isEmpty else {
            showToast("保存対象のJSがありません")
            return 0
        }
        isDownloadingJS = true
        defer { isDownloadingJS = false }
        let cookies = await fetchCookiesForCurrentTab()
        let pageHost = currentURL?.host ?? "unknown"
        let dir = jsDownloadDirectory(for: pageHost)
        var savedCount = 0
        var lastURL: URL?

        for (idx, script) in loadedScripts.enumerated() {
            let base = sanitizeJSFilename(script.filename, fallbackIndex: idx + 1)
            var dest = dir.appendingPathComponent(base)
            if FileManager.default.fileExists(atPath: dest.path) {
                let stem = (base as NSString).deletingPathExtension
                let ext = (base as NSString).pathExtension
                dest = dir.appendingPathComponent("\(stem)_\(idx + 1).\(ext)")
            }
            if let data = try? await fetchScriptData(from: script.url, cookies: cookies),
               (try? data.write(to: dest, options: .atomic)) != nil {
                savedCount += 1
                lastURL = dest
            }
        }
        if let lastURL {
            lastDownloadedJSFileURL = lastURL
        }
        showToast("実行JSを \(savedCount)/\(loadedScripts.count)件 保存しました (DownloadedJS/\(pageHost))")
        return savedCount
    }

    // MARK: - Variable Scanner & JS Console

    func runAutoDiscover() {
        webView.evaluateJavaScript("window.__PDB__ ? window.__PDB__.autoDiscover() : '[]'") { [weak self] res, _ in
            self?.parseScanResults(res)
        }
    }

    func runInitialScan(query: String) {
        guard let q = encodeJSONString(query) else { return }
        webView.evaluateJavaScript("window.__PDB__ ? window.__PDB__.scan(\(q)) : '[]'") { [weak self] res, _ in
            self?.parseScanResults(res)
        }
    }

    func runRefineScan(query: String) {
        guard let q = encodeJSONString(query) else { return }
        webView.evaluateJavaScript("window.__PDB__ ? window.__PDB__.refine(\(q)) : '[]'") { [weak self] res, _ in
            self?.parseScanResults(res)
        }
    }

    func setScannedVariable(item: ScanResultItem, newValue: String) {
        guard let idJSON = encodeJSONString(item.id), let v = encodeJSONString(newValue) else { return }
        webView.evaluateJavaScript("window.__PDB__ && window.__PDB__.setScannedById(\(idJSON), \(v))") { [weak self] _, _ in
            Task { @MainActor in
                if let idx = self?.scanResults.firstIndex(where: { $0.id == item.id }) {
                    self?.scanResults[idx] = ScanResultItem(
                        id: item.id,
                        source: item.source,
                        path: item.path,
                        valueType: item.valueType,
                        valuePreview: newValue
                    )
                }
                self?.showToast("書き換え完了: \(item.path)")
            }
        }
    }

    private func parseScanResults(_ result: Any?) {
        guard let jsonStr = result as? String,
              let data = jsonStr.data(using: .utf8),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return }
        let items = arr.compactMap { d -> ScanResultItem? in
            guard let id = d["id"] as? String,
                  let path = d["path"] as? String,
                  let vt = d["valueType"] as? String,
                  let prev = d["valuePreview"] as? String else { return nil }
            let source = d["source"] as? String ?? "window"
            return ScanResultItem(id: id, source: source, path: path, valueType: vt, valuePreview: prev)
        }
        Task { @MainActor in
            self.scanResults = items
            self.showToast("\(items.count)件の変数を検出しました")
        }
    }

    func evaluateConsoleJS(_ code: String) {
        let wrapped = """
        (function() {
          try {
            var __r = eval(\(encodeJSONString(code) ?? "''"));
            if (__r === undefined) return 'undefined';
            if (typeof __r === 'object') return JSON.stringify(__r, null, 2);
            return String(__r);
          } catch (e) {
            return 'Error: ' + (e && e.message ? e.message : String(e));
          }
        })();
        """
        webView.evaluateJavaScript(wrapped) { [weak self] res, err in
            Task { @MainActor in
                if let err {
                    self?.lastEvalOutput = "Error: \(err.localizedDescription)"
                } else {
                    self?.lastEvalOutput = String(describing: res ?? "undefined")
                }
            }
        }
    }

    func toggleEruda() {
        webView.evaluateJavaScript("window.__PDB__ && window.__PDB__.toggleEruda()") { [weak self] _, _ in
            Task { @MainActor in
                self?.showToast("Erudaを切り替えました")
            }
        }
    }

    // MARK: - Modes (Speed / Time / Advanced Random / Auto-Clicker)

    func applySpeed(_ multiplier: Double) {
        speedMultiplier = multiplier
        webView.evaluateJavaScript("window.__PDB__ && window.__PDB__.setSpeed(\(multiplier))", completionHandler: nil)
    }

    func jumpTime(hours: Double) {
        timeOffsetHours += hours
        let deltaMs = hours * 3600.0 * 1000.0
        webView.evaluateJavaScript("window.__PDB__ && window.__PDB__.addTimeOffsetMs(\(deltaMs))", completionHandler: nil)
        showToast("仮想時刻を \(hours > 0 ? "+" : "")\(Int(hours))時間 進めました")
    }

    func resetTimeControls() {
        speedMultiplier = 1.0
        timeOffsetHours = 0.0
        webView.evaluateJavaScript("window.__PDB__ && window.__PDB__.resetTime()", completionHandler: nil)
        showToast("時間設定をリセットしました")
    }

    func applyRandomMode() {
        if let parsedFixed = Double(fixedRandomText) {
            fixedRandomValue = min(0.999999999, max(0.0, parsedFixed))
        }
        let seqValues: [Double] = randomSequenceText
            .split(separator: ",")
            .compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            .map { min(0.999999999, max(0.0, $0)) }

        let payload: [String: Any] = [
            "mode": randomMode.jsKey,
            "fixedValue": fixedRandomValue,
            "minValue": randomMinValue,
            "maxValue": randomMaxValue,
            "biasPower": randomBiasPower,
            "sequence": seqValues.isEmpty ? [0.001] : seqValues,
            "hookCrypto": hookCryptoRandom,
            "logEnabled": randomLogEnabled
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8) else { return }
        webView.evaluateJavaScript("window.__PDB__ && window.__PDB__.setRandomConfig(\(json))", completionHandler: nil)
    }

    func resetRandomCounter() {
        randomLogs.removeAll()
        webView.evaluateJavaScript("window.__PDB__ && window.__PDB__.resetRandomCounter()", completionHandler: nil)
    }

    func startElementPicker() {
        isPickerWaiting = true
        webView.evaluateJavaScript("window.__PDB__ && window.__PDB__.startPicker()", completionHandler: nil)
        showToast("画面上の連打したい要素をタップしてください")
    }

    func toggleAutoClicker() {
        if isClickerRunning {
            webView.evaluateJavaScript("window.__PDB__ && window.__PDB__.stopClicker()", completionHandler: nil)
            isClickerRunning = false
            showToast("オートクリッカー停止")
        } else {
            guard !clickerSelector.isEmpty, let sel = encodeJSONString(clickerSelector) else {
                showToast("先に要素を選択するかCSSセレクタを入力してください")
                return
            }
            webView.evaluateJavaScript("window.__PDB__ && window.__PDB__.startClicker(\(sel), \(Int(clickerIntervalMs)))", completionHandler: nil)
            isClickerRunning = true
            showToast("オートクリッカー開始 (\(Int(clickerIntervalMs))ms)")
        }
    }

    // MARK: - Userscripts

    func addUserScript(rawCode: String, fallbackName: String = "New Script") {
        let parsed = UserscriptParser.parse(rawCode: rawCode, fallbackName: fallbackName)
        userScripts.insert(parsed, at: 0)
        persistUserScripts()
        rebuildWebView(initialURL: currentURL)
        showToast("スクリプト追加: \(parsed.name)")
    }

    func toggleUserScript(_ script: UserScriptItem) {
        guard let idx = userScripts.firstIndex(where: { $0.id == script.id }) else { return }
        userScripts[idx].isEnabled.toggle()
        persistUserScripts()
        rebuildWebView(initialURL: currentURL)
    }

    func deleteUserScript(_ script: UserScriptItem) {
        userScripts.removeAll { $0.id == script.id }
        persistUserScripts()
        rebuildWebView(initialURL: currentURL)
    }

    // MARK: - Helpers & Persistence

    func showToast(_ message: String) {
        toastMessage = message
        Task {
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            if self.toastMessage == message {
                self.toastMessage = nil
            }
        }
    }

    private func encodeJSONString(_ string: String) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: [string]),
              let arrStr = String(data: data, encoding: .utf8),
              arrStr.count >= 2 else { return nil }
        return String(arrStr.dropFirst().dropLast())
    }

    private func userScriptFileName(for script: UserScriptItem) -> String {
        let invalid = CharacterSet(charactersIn: "/\\:*?\"<>|\0\r\n\t")
        let cleaned = script.name
            .components(separatedBy: invalid)
            .joined(separator: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = String((cleaned.isEmpty ? "script" : cleaned).prefix(48))
        let shortId = String(script.id.uuidString.prefix(8)).lowercased()
        return "\(prefix) [\(shortId)].user.js"
    }

    private func persistSnapshots() {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(snapshots) {
            try? data.write(to: revolverDataFile("snapshots.json"), options: .atomic)
            UserDefaults.standard.set(data, forKey: snapshotsKey)
        }
    }

    private func persistUserScripts() {
        let dir = revolverUserScriptsDir()
        let fm = FileManager.default
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(userScripts) {
            try? data.write(to: dir.appendingPathComponent("index.json"), options: .atomic)
            UserDefaults.standard.set(data, forKey: scriptsKey)
        }

        // Write each UserScript as an editable `.user.js` file inside Revolver/UserScripts/
        var activeFileNames = Set<String>()
        for script in userScripts {
            let fileName = userScriptFileName(for: script)
            activeFileNames.insert(fileName)
            let url = dir.appendingPathComponent(fileName)
            if (try? String(contentsOf: url, encoding: .utf8)) != script.code {
                try? script.code.write(to: url, atomically: true, encoding: .utf8)
            }
        }
        // Clean up deleted managed `.user.js` files that have our `[xxxxxxxx].user.js` suffix
        if let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            for f in files where f.lastPathComponent.hasSuffix("].user.js") && !activeFileNames.contains(f.lastPathComponent) {
                try? fm.removeItem(at: f)
            }
        }
    }

    private func persistJSPatches() {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(jsPatchRules) {
            try? data.write(to: revolverDataFile("js_patches.json"), options: .atomic)
            UserDefaults.standard.set(data, forKey: jsPatchesKey)
        }
    }

    private func loadPersistedData() {
        // 1. Snapshots
        if let data = try? Data(contentsOf: revolverDataFile("snapshots.json")),
           let decoded = try? JSONDecoder().decode([StorageSnapshot].self, from: data) {
            snapshots = decoded
        } else if let data = UserDefaults.standard.data(forKey: snapshotsKey),
                  let decoded = try? JSONDecoder().decode([StorageSnapshot].self, from: data) {
            snapshots = decoded
            persistSnapshots()
        }

        // 2. UserScripts (index.json + UserDefaults migration + externally dropped/edited `.user.js` files)
        let scriptsDir = revolverUserScriptsDir()
        var migratedScripts = false
        if let data = try? Data(contentsOf: scriptsDir.appendingPathComponent("index.json")),
           let decoded = try? JSONDecoder().decode([UserScriptItem].self, from: data) {
            userScripts = decoded
        } else if let data = UserDefaults.standard.data(forKey: scriptsKey),
                  let decoded = try? JSONDecoder().decode([UserScriptItem].self, from: data) {
            userScripts = decoded
            migratedScripts = true
        }

        // Sync any user-edited or newly dropped `.user.js` files from Revolver/UserScripts/
        if let files = try? FileManager.default.contentsOfDirectory(at: scriptsDir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            let existingByFileName = Dictionary(uniqueKeysWithValues: userScripts.enumerated().map { (userScriptFileName(for: $1), $0) })
            for url in files where url.lastPathComponent.lowercased().hasSuffix(".user.js") || url.pathExtension.lowercased() == "js" {
                guard let code = try? String(contentsOf: url, encoding: .utf8),
                      !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                let fileName = url.lastPathComponent
                if let idx = existingByFileName[fileName] {
                    if userScripts[idx].code != code {
                        let reparsed = UserscriptParser.parse(rawCode: code, fallbackName: userScripts[idx].name)
                        userScripts[idx].name = reparsed.name
                        userScripts[idx].descriptionText = reparsed.descriptionText
                        userScripts[idx].matches = reparsed.matches
                        userScripts[idx].runAt = reparsed.runAt
                        userScripts[idx].code = code
                        migratedScripts = true
                    }
                } else {
                    let fallback = fileName
                        .replacingOccurrences(of: ".user.js", with: "")
                        .replacingOccurrences(of: ".js", with: "")
                    let parsed = UserscriptParser.parse(rawCode: code, fallbackName: fallback)
                    if !userScripts.contains(where: { $0.code == parsed.code }) {
                        userScripts.append(parsed)
                        migratedScripts = true
                    }
                }
            }
        }
        if migratedScripts || !userScripts.isEmpty {
            persistUserScripts()
        }

        // 3. JS Patches
        if let data = try? Data(contentsOf: revolverDataFile("js_patches.json")),
           let decoded = try? JSONDecoder().decode([JSPatchRule].self, from: data) {
            jsPatchRules = decoded
        } else if let data = UserDefaults.standard.data(forKey: jsPatchesKey),
                  let decoded = try? JSONDecoder().decode([JSPatchRule].self, from: data) {
            jsPatchRules = decoded
            persistJSPatches()
        }

        // 4. Bookmarks
        if let data = try? Data(contentsOf: revolverDataFile("bookmarks.json")),
           let decoded = try? JSONDecoder().decode([BookmarkItem].self, from: data) {
            bookmarks = decoded
        } else if let data = UserDefaults.standard.data(forKey: bookmarksKey),
                  let decoded = try? JSONDecoder().decode([BookmarkItem].self, from: data) {
            bookmarks = decoded
            persistBookmarks()
        }

        // 5. History
        if let data = try? Data(contentsOf: revolverDataFile("history.json")),
           let decoded = try? JSONDecoder().decode([HistoryEntry].self, from: data) {
            history = decoded
        } else if let data = UserDefaults.standard.data(forKey: historyKey),
                  let decoded = try? JSONDecoder().decode([HistoryEntry].self, from: data) {
            history = decoded
            persistHistory()
        }

        // 6. Tool Toggles & Settings
        if let data = try? Data(contentsOf: revolverDataFile("settings.json")),
           let dto = try? JSONDecoder().decode(RevolverSettingsDTO.self, from: data) {
            apiWatcherEnabled = dto.apiWatcher
            debugToolsEnabled = dto.debugTools
            userscriptsEnabled = dto.userscripts
        } else if let toggles = UserDefaults.standard.dictionary(forKey: toolTogglesKey) as? [String: Bool] {
            apiWatcherEnabled = toggles["apiWatcher"] ?? false
            debugToolsEnabled = toggles["debugTools"] ?? true
            userscriptsEnabled = toggles["userscripts"] ?? true
            persistToolToggles()
        } else {
            persistToolToggles()
        }
    }
}

// MARK: - WKUIDelegate (New Tab + Native JS alert/confirm/prompt)

extension BrowserViewModel: WKUIDelegate {
    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if navigationAction.targetFrame == nil, let url = navigationAction.request.url {
            openNewTab(url: url, switchTo: true)
        }
        return nil
    }

    private func topPresenter() -> UIViewController? {
        guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
              let root = scene.windows.first(where: { $0.isKeyWindow })?.rootViewController else {
            return nil
        }
        var top = root
        while let presented = top.presentedViewController {
            top = presented
        }
        return top
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptAlertPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping () -> Void
    ) {
        guard let presenter = topPresenter() else {
            completionHandler()
            return
        }
        let alert = UIAlertController(title: frame.request.url?.host ?? "Re:volver", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler() })
        presenter.present(alert, animated: true)
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptConfirmPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping (Bool) -> Void
    ) {
        guard let presenter = topPresenter() else {
            completionHandler(false)
            return
        }
        let alert = UIAlertController(title: frame.request.url?.host ?? "Re:volver", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel) { _ in completionHandler(false) })
        alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler(true) })
        presenter.present(alert, animated: true)
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptTextInputPanelWithPrompt prompt: String,
        defaultText: String?,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping (String?) -> Void
    ) {
        guard let presenter = topPresenter() else {
            completionHandler(nil)
            return
        }
        let alert = UIAlertController(title: frame.request.url?.host ?? "Re:volver", message: prompt, preferredStyle: .alert)
        alert.addTextField { tf in
            tf.text = defaultText
        }
        alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel) { _ in completionHandler(nil) })
        alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in
            completionHandler(alert.textFields?.first?.text)
        })
        presenter.present(alert, animated: true)
    }
}

// MARK: - WKNavigationDelegate

extension BrowserViewModel: WKNavigationDelegate {
    private static let downloadableMIMETypes: Set<String> = [
        "application/zip",
        "application/x-zip-compressed",
        "application/octet-stream",
        "application/x-rar-compressed",
        "application/vnd.rar",
        "application/x-7z-compressed",
        "application/x-tar",
        "application/gzip",
        "application/x-gzip",
        "application/x-bzip2",
        "application/x-xz",
        "application/x-apple-diskimage",
        "application/vnd.android.package-archive",
        "application/x-bittorrent",
        "application/epub+zip",
        "application/x-msdownload"
    ]

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        guard let url = navigationAction.request.url,
              let scheme = url.scheme?.lowercased() else {
            decisionHandler(.allow)
            return
        }
        if ["http", "https"].contains(scheme),
           drbcManager.shouldBlockNavigation(url: url, isToolEnabled: apiWatcherEnabled) {
            let res = drbcManager.recordUrl(url.absoluteString, kind: "navigation", mode: .redirect, matchedRule: "", silentDup: false)
            if res == "added" {
                showToast("リダイレクトをブロック保存")
            }
            decisionHandler(.cancel)
            return
        }
        // Download attribute (<a download>) or WebKit download trigger → True iOS Background URLSession
        if navigationAction.shouldPerformDownload {
            if ["http", "https"].contains(scheme) {
                RevolverBackgroundDownloadManager.shared.enqueueFromWebView(
                    url: url,
                    suggestedFileName: nil,
                    referer: webView.url?.absoluteString,
                    userAgent: webView.customUserAgent,
                    webView: webView
                )
                decisionHandler(.cancel)
            } else {
                decisionHandler(.download)
            }
            return
        }
        if ["http", "https", "about", "data", "blob", "javascript", "file"].contains(scheme) {
            decisionHandler(.allow)
            return
        }
        if UIApplication.shared.canOpenURL(url) {
            UIApplication.shared.open(url)
        }
        decisionHandler(.cancel)
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationResponse: WKNavigationResponse,
        decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void
    ) {
        let httpResp = navigationResponse.response as? HTTPURLResponse
        let contentDisposition = httpResp?.value(forHTTPHeaderField: "Content-Disposition") ?? ""
        let isAttachment = contentDisposition.lowercased().contains("attachment")
        let mime = (navigationResponse.response.mimeType ?? "").lowercased()
        let isBinaryDownload = Self.downloadableMIMETypes.contains(mime)
        let cannotDisplay = !navigationResponse.canShowMIMEType

        let shouldDownload = isAttachment || (navigationResponse.isForMainFrame && (cannotDisplay || isBinaryDownload))

        if shouldDownload, let respURL = navigationResponse.response.url {
            let scheme = respURL.scheme?.lowercased() ?? ""
            if ["http", "https"].contains(scheme) {
                let cdName = RevolverBackgroundDownloadManager.parseContentDispositionFilename(contentDisposition)
                let suggested = cdName ?? navigationResponse.response.suggestedFilename
                RevolverBackgroundDownloadManager.shared.enqueueFromWebView(
                    url: respURL,
                    suggestedFileName: suggested,
                    referer: webView.url?.absoluteString,
                    userAgent: webView.customUserAgent,
                    webView: webView
                )
                decisionHandler(.cancel)
                return
            } else {
                decisionHandler(.download)
                return
            }
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        download.delegate = self
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        download.delegate = self
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        if let tab = tabs.first(where: { $0.webView === webView }) {
            tab.isLoading = true
        }
        if webView === self.webView {
            isLoading = true
            isClickerRunning = false
            syncNavState()
        }
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        updateTabMetadata(for: webView)
        if webView === self.webView {
            syncNavState()
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if let tab = tabs.first(where: { $0.webView === webView }) {
            tab.isLoading = false
        }
        updateTabMetadata(for: webView)

        if let url = webView.url {
            recordHistory(url: url, title: webView.title ?? "")
            drbcManager.syncConfigToWebView(webView, isToolEnabled: apiWatcherEnabled)
            for ext in ReEXExtensionRegistry.shared.browserExtensions {
                ext.webViewDidFinishNavigation(webView, url: url)
            }
        }

        if webView === self.webView {
            isLoading = false
            syncNavState()
            saveLastURL()
            if speedMultiplier != 1.0 { applySpeed(speedMultiplier) }
            if randomMode != .normal || randomLogEnabled { applyRandomMode() }
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if let tab = tabs.first(where: { $0.webView === webView }) {
            tab.isLoading = false
        }
        if webView === self.webView {
            isLoading = false
            syncNavState()
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if let tab = tabs.first(where: { $0.webView === webView }) {
            tab.isLoading = false
        }
        if webView === self.webView {
            isLoading = false
            syncNavState()
        }
    }

    private func updateTabMetadata(for wv: WKWebView) {
        guard let tab = tabs.first(where: { $0.webView === wv }) else { return }
        tab.canGoBack = wv.canGoBack
        tab.canGoForward = wv.canGoForward
        if let title = wv.title, !title.isEmpty {
            tab.title = title
        }
        if let url = wv.url, url.absoluteString != "about:blank" {
            tab.url = url
        }
    }

    private func syncNavState() {
        guard let wv = webView else { return }
        canGoBack = wv.canGoBack
        canGoForward = wv.canGoForward
        currentTitle = wv.title ?? ""
        if let url = wv.url, url.absoluteString != "about:blank" {
            currentURL = url
            urlText = url.absoluteString
        } else if let tabURL = tabs.first(where: { $0.id == activeTabID })?.url {
            currentURL = tabURL
            urlText = tabURL.absoluteString
        }
    }
}

// MARK: - WKDownloadDelegate (Fallback for blob: / data: downloads)

extension BrowserViewModel: WKDownloadDelegate {
    func download(
        _ download: WKDownload,
        decideDestinationUsing response: URLResponse,
        suggestedFilename: String,
        completionHandler: @escaping (URL?) -> Void
    ) {
        let dir = AppPathConfig.shared.directoryURL(for: .revolverDownloads)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let resolvedName = RevolverBackgroundDownloadManager.resolveFileName(
            suggested: suggestedFilename,
            url: response.url ?? URL(string: "https://example.com/file.bin")!
        )
        let dest = RevolverBackgroundDownloadManager.uniqueDestinationURL(in: dir, preferredName: resolvedName)
        completionHandler(dest)
    }

    func downloadDidFinish(_ download: WKDownload) {
        showToast("ダウンロード完了 (Revolver/Downloads)")
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        showToast("ダウンロード失敗: \(error.localizedDescription)")
    }
}

// MARK: - WKScriptMessageHandler (pdbBridge + drbcBridge + revolverPasskey + Browser Extensions)

extension BrowserViewModel: WKScriptMessageHandler {
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        switch message.name {
        case RevolverPasskeyManager.handlerName:
            if let wv = message.webView ?? self.webView {
                RevolverPasskeyManager.shared.handleBridgeMessage(message.body, webView: wv)
            }

        case "drbcBridge":
            guard let body = message.body as? [String: Any] else { return }
            drbcManager.handleBridgeMessage(body, isToolEnabled: apiWatcherEnabled)

        case "pdbBridge":
            guard debugToolsEnabled else { return }
            guard let body = message.body as? [String: Any],
                  let type = body["type"] as? String,
                  let payload = body["payload"] as? [String: Any] else { return }
            handlePDBMessage(type: type, payload: payload)

        default:
            if let wv = message.webView ?? self.webView {
                for ext in ReEXExtensionRegistry.shared.browserExtensions
                where ext.scriptMessageHandlerNames.contains(message.name) {
                    ext.handleScriptMessage(name: message.name, body: message.body, webView: wv)
                }
            }
        }
    }

    private func handlePDBMessage(type: String, payload: [String: Any]) {
        switch type {
        case "storageDiff":
            let event = StorageDiffEvent(
                timestamp: Date(),
                area: payload["area"] as? String ?? "localStorage",
                action: payload["action"] as? String ?? "set",
                key: payload["key"] as? String ?? "",
                oldValue: payload["oldValue"] as? String,
                newValue: payload["newValue"] as? String
            )
            storageDiffs.insert(event, at: 0)
            if storageDiffs.count > 150 { storageDiffs.removeLast() }

        case "networkLog":
            let event = NetworkLogEvent(
                timestamp: Date(),
                kind: payload["kind"] as? String ?? "fetch",
                method: payload["method"] as? String ?? "GET",
                url: payload["url"] as? String ?? "",
                status: payload["status"] as? Int ?? 0,
                durationMs: payload["durationMs"] as? Int ?? 0,
                preview: payload["preview"] as? String ?? ""
            )
            networkLogs.insert(event, at: 0)
            if networkLogs.count > 150 { networkLogs.removeLast() }

        case "consoleLog":
            let event = ConsoleLogEvent(
                timestamp: Date(),
                level: payload["level"] as? String ?? "log",
                message: payload["message"] as? String ?? ""
            )
            consoleLogs.insert(event, at: 0)
            if consoleLogs.count > 150 { consoleLogs.removeLast() }

        case "randomLog":
            let entry = RandomLogEntry(
                index: payload["index"] as? Int ?? 0,
                api: payload["api"] as? String ?? "Math.random",
                value: payload["value"] as? String ?? ""
            )
            randomLogs.insert(entry, at: 0)
            if randomLogs.count > 80 { randomLogs.removeLast() }

        case "pickedSelector":
            if let sel = payload["selector"] as? String {
                clickerSelector = sel
                isPickerWaiting = false
                showToast("要素を選択しました: \(sel)")
            }

        default:
            break
        }
    }
}

// MARK: - WKScriptMessageHandlerWithReply (Native GM.*Value & GM_xmlhttpRequest)

extension BrowserViewModel: WKScriptMessageHandlerWithReply {
    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage,
        replyHandler: @escaping (Any?, String?) -> Void
    ) {
        guard message.name == "gmBridge",
              let body = message.body as? [String: Any],
              let op = body["op"] as? String else {
            replyHandler(nil, "Invalid gmBridge message")
            return
        }

        Task {
            switch op {
            case "getValue":
                let scriptId = body["scriptId"] as? String ?? "default"
                let key = body["key"] as? String ?? ""
                let val = await GMBridgeStore.shared.getValue(scriptId: scriptId, key: key)
                replyHandler(val, nil)

            case "setValue":
                let scriptId = body["scriptId"] as? String ?? "default"
                let key = body["key"] as? String ?? ""
                let value = body["value"] as? String ?? ""
                await GMBridgeStore.shared.setValue(scriptId: scriptId, key: key, jsonValue: value)
                replyHandler(true, nil)

            case "deleteValue":
                let scriptId = body["scriptId"] as? String ?? "default"
                let key = body["key"] as? String ?? ""
                await GMBridgeStore.shared.deleteValue(scriptId: scriptId, key: key)
                replyHandler(true, nil)

            case "listValues":
                let scriptId = body["scriptId"] as? String ?? "default"
                let keys = await GMBridgeStore.shared.listValues(scriptId: scriptId)
                replyHandler(keys, nil)

            case "xhr":
                let result = await GMBridgeStore.shared.xmlHttpRequest(payload: body)
                replyHandler(result, nil)

            default:
                replyHandler(nil, "Unknown op: \(op)")
            }
        }
    }
}
