// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import Foundation
import SwiftUI
import WebKit
import AVFoundation
import UIKit

// MARK: - Re:Tube Navigation & Overlay Models

enum ReTubeTab: String, CaseIterable, Identifiable {
    case home
    case shorts
    case subscriptions
    case library

    var id: String { rawValue }

    var label: String {
        switch self {
        case .home: return "ホーム"
        case .shorts: return "ショート"
        case .subscriptions: return "登録CH"
        case .library: return "マイページ"
        }
    }

    var icon: String {
        switch self {
        case .home: return "house"
        case .shorts: return "bolt.square"
        case .subscriptions: return "rectangle.stack"
        case .library: return "person.crop.circle"
        }
    }

    var activeIcon: String {
        switch self {
        case .home: return "house.fill"
        case .shorts: return "bolt.square.fill"
        case .subscriptions: return "rectangle.stack.fill"
        case .library: return "person.crop.circle.fill"
        }
    }

    var urlString: String {
        switch self {
        case .home: return "https://m.youtube.com"
        case .shorts: return "https://m.youtube.com/shorts"
        case .subscriptions: return "https://m.youtube.com/feed/subscriptions"
        case .library: return "https://m.youtube.com/feed/library"
        }
    }
}

struct ReTubeSponsorSegment: Decodable, Sendable, Equatable {
    let segment: [Double]
    let category: String
    let UUID: String?

    var startTime: Double { segment.first ?? 0 }
    var endTime: Double { segment.count > 1 ? segment[1] : startTime }

    var categoryLabel: String {
        switch category {
        case "sponsor": return "スポンサー提供"
        case "selfpromo": return "自己宣伝"
        case "interaction": return "チャンネル登録催促"
        case "intro": return "イントロ"
        case "outro": return "エンディング"
        case "preview": return "予告・振り返り"
        case "music_offtopic": return "非音楽パート"
        default: return "スポンサー区間"
        }
    }
}

struct ReTubeDislikeStats: Decodable, Sendable, Equatable {
    let id: String?
    let likes: Int?
    let dislikes: Int?
    let viewCount: Int?

    static func formatCompactJP(_ value: Int) -> String {
        if value >= 100_000_000 {
            return String(format: "%.1f億", Double(value) / 100_000_000.0)
        } else if value >= 10_000 {
            let man = Double(value) / 10_000.0
            return man >= 100 ? "\(Int(man))万" : String(format: "%.1f万", man)
        }
        return NumberFormatter.localizedString(from: NSNumber(value: value), number: .decimal)
    }
}

struct ReTubeSeekHUD: Equatable {
    let isForward: Bool
    let totalSeconds: Int
}

// MARK: - Weak Script Message Proxies

private final class ReTubeScriptMessageProxy: NSObject, WKScriptMessageHandler {
    private weak var target: ReTubeViewModel?

    init(target: ReTubeViewModel) {
        self.target = target
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        let name = message.name
        let body = message.body
        Task { @MainActor [weak target] in
            if name == RevolverPasskeyManager.handlerName {
                target?.handlePasskeyMessage(body)
            } else {
                target?.handleScriptMessage(body)
            }
        }
    }
}

// MARK: - Re:Tube Native-Feel Engine

@MainActor
final class ReTubeViewModel: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate, UIScrollViewDelegate {
    static weak var sharedActiveInstance: ReTubeViewModel?

    @Published var activeTab: ReTubeTab = .home
    @Published var isOnShortsPage: Bool = false
    @Published var isOnWatchPage: Bool = false
    @Published var isTopBarHidden: Bool = false
    @Published var canGoBack: Bool = false
    @Published var canGoForward: Bool = false
    @Published var isLoading: Bool = false
    @Published var estimatedProgress: Double = 0
    @Published var currentURLString: String = "https://m.youtube.com"
    @Published var currentVideoID: String? = nil
    @Published var currentVideoTitle: String = ""
    @Published var currentChannelName: String = ""
    @Published var isWebMediaPlaying: Bool = false
    @Published var dislikeStats: ReTubeDislikeStats? = nil
    @Published var activeSponsorSegmentCount: Int = 0
    @Published var bannerToast: String? = nil
    @Published var seekHUD: ReTubeSeekHUD? = nil
    @Published var isHoldBoost2xActive: Bool = false
    @Published var isVideoZoomFilled: Bool = false

    private struct ReTubeSettingsDTO: Codable {
        var adBlockEnabled: Bool = true
        var sponsorBlockEnabled: Bool = true
        var hideShortsEnabled: Bool = false
        var backgroundPlayEnabled: Bool = true
        var returnDislikeEnabled: Bool = true
        var hideAppUpsellEnabled: Bool = true
        var nativeGesturesEnabled: Bool = true
        var seekStepSeconds: Int = 10
        var defaultPlaybackRate: Double = 1.0
    }

    private var isBootstrapping = true

    @Published var adBlockEnabled: Bool {
        didSet { persistAndSync() ; applyContentRuleListState() }
    }
    @Published var sponsorBlockEnabled: Bool {
        didSet {
            persistAndSync()
            if sponsorBlockEnabled, let vid = currentVideoID {
                fetchMetadataOverlays(for: vid)
            }
        }
    }
    @Published var hideShortsEnabled: Bool {
        didSet { persistAndSync() }
    }
    @Published var backgroundPlayEnabled: Bool {
        didSet { persistAndSync() }
    }
    @Published var returnDislikeEnabled: Bool {
        didSet {
            persistAndSync()
            if !returnDislikeEnabled {
                dislikeStats = nil
            } else if let vid = currentVideoID {
                fetchMetadataOverlays(for: vid)
            }
        }
    }
    @Published var hideAppUpsellEnabled: Bool {
        didSet { persistAndSync() }
    }
    @Published var nativeGesturesEnabled: Bool {
        didSet { persistAndSync() }
    }
    @Published var seekStepSeconds: Int {
        didSet { persistAndSync() }
    }
    @Published var defaultPlaybackRate: Double {
        didSet {
            persistAndSync()
            applyPlaybackRateToPage(defaultPlaybackRate)
        }
    }

    var onPlaybackStartedInReTube: (() -> Void)?

    let webView: WKWebView
    let refreshControl = UIRefreshControl()

    private var compiledAdRuleList: WKContentRuleList?
    private var progressObservation: NSKeyValueObservation?
    private var urlObservation: NSKeyValueObservation?
    private var backObservation: NSKeyValueObservation?
    private var forwardObservation: NSKeyValueObservation?
    private var overlayFetchTask: Task<Void, Never>?
    private var toastDismissTask: Task<Void, Never>?
    private var seekHUDDismissTask: Task<Void, Never>?
    private var lastScrollOffsetY: CGFloat = 0

    private static let keyAdBlock = "retube_patch_adblock_v1"
    private static let keySponsorBlock = "retube_patch_sponsorblock_v1"
    private static let keyHideShorts = "retube_patch_hideshorts_v1"
    private static let keyBgPlay = "retube_patch_bgplay_v1"
    private static let keyRYD = "retube_patch_ryd_v1"
    private static let keyHideUpsell = "retube_patch_hideupsell_v1"
    private static let keyNativeGestures = "retube_native_gestures_v2"
    private static let keySeekStep = "retube_seek_step_v2"
    private static let keyPlaybackRate = "retube_default_rate_v2"
    private static let ruleListIdentifier = "ReTubeNativeAdBlockV2"

    override init() {
        let defaults = UserDefaults.standard
        let fileURL = AppPathConfig.shared.fileURL(in: .retubeData, fileName: "settings.json")
        let fileDTO = (try? Data(contentsOf: fileURL)).flatMap { try? JSONDecoder().decode(ReTubeSettingsDTO.self, from: $0) }

        let adBlock = fileDTO?.adBlockEnabled ?? (defaults.object(forKey: Self.keyAdBlock) as? Bool ?? true)
        let sponsorBlock = fileDTO?.sponsorBlockEnabled ?? (defaults.object(forKey: Self.keySponsorBlock) as? Bool ?? true)
        let hideShorts = fileDTO?.hideShortsEnabled ?? (defaults.object(forKey: Self.keyHideShorts) as? Bool ?? false)
        let bgPlay = fileDTO?.backgroundPlayEnabled ?? (defaults.object(forKey: Self.keyBgPlay) as? Bool ?? true)
        let ryd = fileDTO?.returnDislikeEnabled ?? (defaults.object(forKey: Self.keyRYD) as? Bool ?? true)
        let hideUpsell = fileDTO?.hideAppUpsellEnabled ?? (defaults.object(forKey: Self.keyHideUpsell) as? Bool ?? true)
        let gestures = fileDTO?.nativeGesturesEnabled ?? (defaults.object(forKey: Self.keyNativeGestures) as? Bool ?? true)
        let seekStep = fileDTO?.seekStepSeconds ?? (defaults.object(forKey: Self.keySeekStep) as? Int ?? 10)
        let rate = fileDTO?.defaultPlaybackRate ?? (defaults.object(forKey: Self.keyPlaybackRate) as? Double ?? 1.0)

        let clampedSeekStep = [5, 10, 15, 30].contains(seekStep) ? seekStep : 10
        let clampedRate = max(0.5, min(2.0, rate))

        self.adBlockEnabled = adBlock
        self.sponsorBlockEnabled = sponsorBlock
        self.hideShortsEnabled = hideShorts
        self.backgroundPlayEnabled = bgPlay
        self.returnDislikeEnabled = ryd
        self.hideAppUpsellEnabled = hideUpsell
        self.nativeGesturesEnabled = gestures
        self.seekStepSeconds = clampedSeekStep
        self.defaultPlaybackRate = clampedRate
        self.isBootstrapping = false

        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.allowsInlineMediaPlayback = true
        config.allowsPictureInPictureMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []

        let initialConfigJS = Self.makeConfigScript(
            adBlock: adBlock,
            sponsorBlock: sponsorBlock,
            hideShorts: hideShorts,
            bgPlay: bgPlay,
            hideUpsell: hideUpsell,
            nativeGestures: gestures,
            seekStep: clampedSeekStep,
            defaultRate: clampedRate
        )
        config.userContentController.addUserScript(
            WKUserScript(source: initialConfigJS, injectionTime: .atDocumentStart, forMainFrameOnly: false)
        )
        config.userContentController.addUserScript(
            WKUserScript(source: Self.appFeelCoreScript, injectionTime: .atDocumentStart, forMainFrameOnly: true)
        )
        config.userContentController.addUserScript(
            WKUserScript(source: RevolverPasskeyManager.injectedScript, injectionTime: .atDocumentStart, forMainFrameOnly: false)
        )

        let wv = WKWebView(frame: .zero, configuration: config)
        wv.isOpaque = true
        wv.backgroundColor = UIColor(red: 0.059, green: 0.059, blue: 0.059, alpha: 1.0) // #0F0F0F
        wv.scrollView.backgroundColor = UIColor(red: 0.059, green: 0.059, blue: 0.059, alpha: 1.0)
        wv.scrollView.contentInsetAdjustmentBehavior = .never
        wv.scrollView.decelerationRate = .normal
        wv.allowsBackForwardNavigationGestures = true
        wv.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_1 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.1 Mobile/15E148 Safari/604.1"
        self.webView = wv

        super.init()
        Self.sharedActiveInstance = self

        let proxy = ReTubeScriptMessageProxy(target: self)
        config.userContentController.add(proxy, name: "reTubeBridge")
        config.userContentController.add(proxy, name: RevolverPasskeyManager.handlerName)
        wv.navigationDelegate = self
        wv.uiDelegate = self
        wv.scrollView.delegate = self

        // Native iOS Pull-to-Refresh
        refreshControl.tintColor = UIColor(red: 1.0, green: 0.176, blue: 0.333, alpha: 1.0)
        refreshControl.addTarget(self, action: #selector(handlePullToRefresh), for: .valueChanged)
        wv.scrollView.refreshControl = refreshControl

        if fileDTO == nil {
            persistSettingsToFile()
        }
        setupKVO()
        injectDarkThemeCookieAndBoot()
    }

    private func persistAndSync() {
        guard !isBootstrapping else { return }
        let defaults = UserDefaults.standard
        defaults.set(adBlockEnabled, forKey: Self.keyAdBlock)
        defaults.set(sponsorBlockEnabled, forKey: Self.keySponsorBlock)
        defaults.set(hideShortsEnabled, forKey: Self.keyHideShorts)
        defaults.set(backgroundPlayEnabled, forKey: Self.keyBgPlay)
        defaults.set(returnDislikeEnabled, forKey: Self.keyRYD)
        defaults.set(hideAppUpsellEnabled, forKey: Self.keyHideUpsell)
        defaults.set(nativeGesturesEnabled, forKey: Self.keyNativeGestures)
        defaults.set(seekStepSeconds, forKey: Self.keySeekStep)
        defaults.set(defaultPlaybackRate, forKey: Self.keyPlaybackRate)
        persistSettingsToFile()
        syncConfigToPage()
    }

    private func persistSettingsToFile() {
        let dto = ReTubeSettingsDTO(
            adBlockEnabled: adBlockEnabled,
            sponsorBlockEnabled: sponsorBlockEnabled,
            hideShortsEnabled: hideShortsEnabled,
            backgroundPlayEnabled: backgroundPlayEnabled,
            returnDislikeEnabled: returnDislikeEnabled,
            hideAppUpsellEnabled: hideAppUpsellEnabled,
            nativeGesturesEnabled: nativeGesturesEnabled,
            seekStepSeconds: seekStepSeconds,
            defaultPlaybackRate: defaultPlaybackRate
        )
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(dto) {
            try? data.write(to: AppPathConfig.shared.fileURL(in: .retubeData, fileName: "settings.json"), options: .atomic)
        }
    }

    @objc private func handlePullToRefresh() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        webView.reload()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
            self?.refreshControl.endRefreshing()
        }
    }

    private func updatePullToRefreshAvailability() {
        if isOnShortsPage {
            if webView.scrollView.refreshControl != nil {
                refreshControl.endRefreshing()
                webView.scrollView.refreshControl = nil
            }
        } else if webView.scrollView.refreshControl == nil {
            webView.scrollView.refreshControl = refreshControl
        }
    }

    // MARK: - UIScrollViewDelegate (Native Auto-Hiding Header)

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        if isOnShortsPage || isOnWatchPage {
            lastScrollOffsetY = scrollView.contentOffset.y
            return
        }
        let y = scrollView.contentOffset.y
        let delta = y - lastScrollOffsetY
        if y <= 24 {
            if isTopBarHidden {
                withAnimation(.easeOut(duration: 0.18)) { isTopBarHidden = false }
            }
        } else if delta > 14 && y > 80 {
            if !isTopBarHidden {
                withAnimation(.easeOut(duration: 0.20)) { isTopBarHidden = true }
            }
        } else if delta < -14 {
            if isTopBarHidden {
                withAnimation(.easeOut(duration: 0.18)) { isTopBarHidden = false }
            }
        }
        lastScrollOffsetY = y
    }

    // MARK: - KVO

    private func setupKVO() {
        progressObservation = webView.observe(\.estimatedProgress, options: [.new]) { [weak self] wv, _ in
            let next = wv.estimatedProgress
            Task { @MainActor [weak self] in
                guard let self else { return }
                if next >= 0.99 || next <= 0.05 || abs(next - self.estimatedProgress) >= 0.06 {
                    self.estimatedProgress = next
                }
            }
        }
        backObservation = webView.observe(\.canGoBack, options: [.new]) { [weak self] wv, _ in
            let v = wv.canGoBack
            Task { @MainActor [weak self] in
                guard let self, self.canGoBack != v else { return }
                self.canGoBack = v
            }
        }
        forwardObservation = webView.observe(\.canGoForward, options: [.new]) { [weak self] wv, _ in
            let v = wv.canGoForward
            Task { @MainActor [weak self] in
                guard let self, self.canGoForward != v else { return }
                self.canGoForward = v
            }
        }
        urlObservation = webView.observe(\.url, options: [.new]) { [weak self] wv, _ in
            guard let urlStr = wv.url?.absoluteString else { return }
            Task { @MainActor [weak self] in
                self?.handleURLUpdate(urlStr)
            }
        }
    }

    // MARK: - Native App Navigation Actions

    func selectTab(_ tab: ReTubeTab) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if activeTab == tab && !isOnWatchPage {
            // Native iOS app feel: tapping the active tab smoothly scrolls to top (or reloads if already at top)
            if webView.scrollView.contentOffset.y > 40 {
                webView.scrollView.setContentOffset(.zero, animated: true)
                withAnimation(.easeOut(duration: 0.18)) { isTopBarHidden = false }
            } else {
                loadURL(tab.urlString)
            }
            return
        }
        activeTab = tab
        withAnimation(.easeOut(duration: 0.18)) { isTopBarHidden = (tab == .shorts) }
        loadURL(tab.urlString)
    }

    func performSearch(_ rawQuery: String) {
        let q = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty,
              let encoded = q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        loadURL("https://m.youtube.com/results?search_query=\(encoded)")
    }

    func goBack() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if webView.canGoBack { webView.goBack() }
    }

    func goForward() {
        if webView.canGoForward { webView.goForward() }
    }

    func reload() {
        webView.reload()
    }

    func openHome() {
        selectTab(.home)
    }

    func loadURL(_ urlString: String) {
        guard let url = URL(string: urlString) else { return }
        webView.load(URLRequest(url: url))
    }

    func cyclePlaybackRate() {
        let rates: [Double] = [1.0, 1.25, 1.5, 1.75, 2.0, 0.75]
        let idx = rates.firstIndex(where: { abs($0 - defaultPlaybackRate) < 0.05 }) ?? 0
        defaultPlaybackRate = rates[(idx + 1) % rates.count]
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        let label = defaultPlaybackRate == floor(defaultPlaybackRate)
            ? "\(Int(defaultPlaybackRate))x"
            : String(format: "%.2gx", defaultPlaybackRate)
        showBannerToast("再生速度: \(label)")
    }

    private func applyPlaybackRateToPage(_ rate: Double) {
        webView.evaluateJavaScript("window.__retubeSetRate && window.__retubeSetRate(\(rate));", completionHandler: nil)
    }

    func togglePictureInPicture() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        webView.evaluateJavaScript("window.__retubeTogglePiP && window.__retubeTogglePiP();") { [weak self] result, _ in
            Task { @MainActor [weak self] in
                if let status = result as? String, status == "no_video" {
                    self?.showBannerToast("再生中の動画が見つかりません")
                }
            }
        }
    }

    func pauseWebPlayback() {
        isWebMediaPlaying = false
        webView.evaluateJavaScript("window.__retubePause && window.__retubePause();", completionHandler: nil)
    }

    func syncCookiesToReEX() async -> Int {
        let cookies = await withCheckedContinuation { continuation in
            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { list in
                continuation.resume(returning: list)
            }
        }
        return (try? CookieStore.mergeHTTPCookies(cookies)) ?? 0
    }

    func buildCurrentOnlineTrackItem() -> OnlineTrackItem? {
        guard let vid = currentVideoID ?? Self.extractVideoID(from: currentURLString),
              !vid.isEmpty else {
            return nil
        }
        let cleanTitle = currentVideoTitle
            .replacingOccurrences(of: " - YouTube", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let title = cleanTitle.isEmpty ? "Video (\(vid))" : cleanTitle
        let artist = currentChannelName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "Re:Tube"
            : currentChannelName
        return OnlineTrackItem(
            id: vid,
            title: title,
            artist: artist,
            channelId: nil,
            channelURL: nil,
            webpageURL: "https://www.youtube.com/watch?v=\(vid)",
            thumbnailURL: URL(string: "https://i.ytimg.com/vi/\(vid)/hqdefault.jpg"),
            duration: 0,
            platform: .directURL,
            viewCount: dislikeStats?.viewCount
        )
    }

    // MARK: - Dark Theme Pre-Seed & Content Blocker

    private func injectDarkThemeCookieAndBoot() {
        let cookieStore = webView.configuration.websiteDataStore.httpCookieStore
        cookieStore.getAllCookies { [weak self] existing in
            let hasPref = existing.contains { $0.domain.contains("youtube.com") && $0.name == "PREF" }
            if !hasPref,
               let darkCookie = HTTPCookie(properties: [
                   .domain: ".youtube.com",
                   .path: "/",
                   .name: "PREF",
                   .value: "f6=400&tz=Asia.Tokyo",
                   .secure: "TRUE",
                   .expires: Date().addingTimeInterval(86400 * 365)
               ]) {
                cookieStore.setCookie(darkCookie) {
                    Task { @MainActor [weak self] in
                        self?.compileAndAttachContentBlockerAndLoad()
                    }
                }
            } else {
                Task { @MainActor [weak self] in
                    self?.compileAndAttachContentBlockerAndLoad()
                }
            }
        }
    }

    private func compileAndAttachContentBlockerAndLoad() {
        let store = WKContentRuleListStore.default()
        store?.lookUpContentRuleList(forIdentifier: Self.ruleListIdentifier) { [weak self] existing, _ in
            if let existing {
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.compiledAdRuleList = existing
                    self.applyContentRuleListState()
                    self.loadURL(ReTubeTab.home.urlString)
                }
                return
            }
            store?.compileContentRuleList(
                forIdentifier: Self.ruleListIdentifier,
                encodedContentRuleList: Self.nativeAdBlockRulesJSON
            ) { [weak self] compiled, _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.compiledAdRuleList = compiled
                    self.applyContentRuleListState()
                    self.loadURL(ReTubeTab.home.urlString)
                }
            }
        }
    }

    private func applyContentRuleListState() {
        let ucc = webView.configuration.userContentController
        ucc.removeAllContentRuleLists()
        if adBlockEnabled, let list = compiledAdRuleList {
            ucc.add(list)
        }
    }

    private func syncConfigToPage() {
        let js = Self.makeConfigScript(
            adBlock: adBlockEnabled,
            sponsorBlock: sponsorBlockEnabled,
            hideShorts: hideShortsEnabled,
            bgPlay: backgroundPlayEnabled,
            hideUpsell: hideAppUpsellEnabled,
            nativeGestures: nativeGesturesEnabled,
            seekStep: seekStepSeconds,
            defaultRate: defaultPlaybackRate
        ) + "window.__retubeApplyAttributes && window.__retubeApplyAttributes();"
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

    // MARK: - Passkey & Script Message Bridge

    fileprivate func handlePasskeyMessage(_ body: Any) {
        RevolverPasskeyManager.shared.handleBridgeMessage(body, webView: webView)
    }

    fileprivate func handleScriptMessage(_ body: Any) {
        guard let dict = body as? [String: Any],
              let type = dict["type"] as? String else { return }

        switch type {
        case "videoChanged":
            let vid = (dict["videoId"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let title = (dict["title"] as? String) ?? ""
            let author = (dict["author"] as? String) ?? ""
            if let url = dict["url"] as? String, !url.isEmpty {
                updateRouteFlags(for: url)
            }
            if !title.isEmpty, currentVideoTitle != title { currentVideoTitle = title }
            if !author.isEmpty, currentChannelName != author { currentChannelName = author }

            let normalizedVid = (vid?.isEmpty == false) ? vid : nil
            if normalizedVid != currentVideoID {
                currentVideoID = normalizedVid
                dislikeStats = nil
                activeSponsorSegmentCount = 0
                isVideoZoomFilled = false
                if let normalizedVid {
                    if !(isOnShortsPage && AppPreferences.shared.powerSaverModeEnabled) {
                        fetchMetadataOverlays(for: normalizedVid)
                    } else {
                        overlayFetchTask?.cancel()
                    }
                } else {
                    pushSponsorSegments([])
                }
            }

        case "metadataUpdated":
            if let title = dict["title"] as? String, !title.isEmpty, currentVideoTitle != title {
                currentVideoTitle = title
            }
            if let author = dict["author"] as? String, !author.isEmpty, currentChannelName != author {
                currentChannelName = author
            }

        case "playbackStarted":
            // Never call AVAudioSession.setActive(true) repeatedly during Shorts swipe (prevents pause loop!)
            if !isWebMediaPlaying {
                isWebMediaPlaying = true
                let session = AVAudioSession.sharedInstance()
                if session.category != .playback {
                    try? session.setCategory(.playback, mode: .default, options: [])
                }
                onPlaybackStartedInReTube?()
            }

        case "playbackPaused":
            if isWebMediaPlaying {
                isWebMediaPlaying = false
            }

        case "seekGesture":
            let isForward = (dict["forward"] as? Bool) ?? true
            let total = (dict["total"] as? Int) ?? seekStepSeconds
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            showSeekHUD(isForward: isForward, totalSeconds: total)

        case "holdBoostChanged":
            let active = (dict["active"] as? Bool) ?? false
            if active != isHoldBoost2xActive {
                if active {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                }
                withAnimation(.easeOut(duration: 0.16)) {
                    isHoldBoost2xActive = active
                }
            }

        case "zoomChanged":
            let filled = (dict["filled"] as? Bool) ?? false
            isVideoZoomFilled = filled
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            showBannerToast(filled ? "画面いっぱいに拡大" : "標準サイズに戻しました")

        case "sponsorSkipped":
            let cat = (dict["category"] as? String) ?? "sponsor"
            let seg = ReTubeSponsorSegment(segment: [0, 0], category: cat, UUID: nil)
            showBannerToast("⏭ \(seg.categoryLabel) を自動スキップ")

        case "adSkipped":
            showBannerToast("🛡 広告をスキップ")

        default:
            break
        }
    }

    private func handleURLUpdate(_ urlStr: String) {
        updateRouteFlags(for: urlStr)
        let extracted = Self.extractVideoID(from: urlStr)
        if extracted != currentVideoID {
            currentVideoID = extracted
            dislikeStats = nil
            activeSponsorSegmentCount = 0
            if let extracted {
                if !(isOnShortsPage && AppPreferences.shared.powerSaverModeEnabled) {
                    fetchMetadataOverlays(for: extracted)
                }
            } else {
                pushSponsorSegments([])
            }
        }
    }

    private func updateRouteFlags(for urlStr: String) {
        currentURLString = urlStr
        let lower = urlStr.lowercased()
        let shorts = lower.contains("/shorts")
        let watch = lower.contains("/watch") || lower.contains("/live/")
        if isOnShortsPage != shorts {
            isOnShortsPage = shorts
            updatePullToRefreshAvailability()
        }
        if isOnWatchPage != watch {
            isOnWatchPage = watch
        }
        if shorts {
            activeTab = .shorts
            if !isTopBarHidden { isTopBarHidden = true }
        } else if lower.contains("/feed/subscriptions") {
            activeTab = .subscriptions
            if isTopBarHidden { isTopBarHidden = false }
        } else if lower.contains("/feed/library") || lower.contains("/feed/you") || lower.contains("/feed/history") {
            activeTab = .library
            if isTopBarHidden { isTopBarHidden = false }
        } else if !watch {
            if lower.hasSuffix("youtube.com/") || lower.hasSuffix("youtube.com") {
                activeTab = .home
            }
            if isTopBarHidden { isTopBarHidden = false }
        } else {
            // Watch page: keep compact top header visible so Back / PiP / Speed / Search stay 1 tap away
            if isTopBarHidden { isTopBarHidden = false }
        }
    }

    private static func extractVideoID(from urlString: String) -> String? {
        guard let comps = URLComponents(string: urlString) else { return nil }
        if let v = comps.queryItems?.first(where: { $0.name == "v" })?.value, !v.isEmpty {
            return v
        }
        let parts = comps.path.split(separator: "/").map(String.init)
        if let shortsIdx = parts.firstIndex(of: "shorts"), parts.count > shortsIdx + 1 {
            return parts[shortsIdx + 1]
        }
        if let liveIdx = parts.firstIndex(of: "live"), parts.count > liveIdx + 1 {
            return parts[liveIdx + 1]
        }
        return nil
    }

    private func fetchMetadataOverlays(for videoID: String) {
        overlayFetchTask?.cancel()
        let wantSponsor = sponsorBlockEnabled
        let wantRYD = returnDislikeEnabled

        overlayFetchTask = Task { [weak self] in
            async let sponsorResult: [ReTubeSponsorSegment] = wantSponsor
                ? Self.fetchSponsorSegments(videoID: videoID)
                : []
            async let dislikeResult: ReTubeDislikeStats? = wantRYD
                ? Self.fetchDislikeStats(videoID: videoID)
                : nil

            let (segments, stats) = await (sponsorResult, dislikeResult)
            guard !Task.isCancelled, let self, self.currentVideoID == videoID else { return }

            self.activeSponsorSegmentCount = segments.count
            self.pushSponsorSegments(segments)
            self.dislikeStats = stats
        }
    }

    private func pushSponsorSegments(_ segments: [ReTubeSponsorSegment]) {
        let items = segments.map { seg -> String in
            let s = String(format: "%.2f", seg.startTime)
            let e = String(format: "%.2f", seg.endTime)
            let c = seg.category.replacingOccurrences(of: "\"", with: "")
            return "[\(s),\(e),\"\(c)\"]"
        }
        let encoded = "[\(items.joined(separator: ","))]"
        webView.evaluateJavaScript("window.__retubeSponsorSegments = \(encoded); window.__retubeSkippedSet = new Set();", completionHandler: nil)
    }

    func showBannerToast(_ text: String) {
        toastDismissTask?.cancel()
        withAnimation(.spring(response: 0.24, dampingFraction: 0.84)) {
            bannerToast = text
        }
        toastDismissTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_100_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.18)) {
                self?.bannerToast = nil
            }
        }
    }

    private func showSeekHUD(isForward: Bool, totalSeconds: Int) {
        seekHUDDismissTask?.cancel()
        withAnimation(.easeOut(duration: 0.12)) {
            seekHUD = ReTubeSeekHUD(isForward: isForward, totalSeconds: totalSeconds)
        }
        seekHUDDismissTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 850_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.2)) {
                self?.seekHUD = nil
            }
        }
    }

    nonisolated private static func fetchSponsorSegments(videoID: String) async -> [ReTubeSponsorSegment] {
        let categories = "%5B%22sponsor%22,%22selfpromo%22,%22interaction%22,%22intro%22,%22outro%22%5D"
        guard let url = URL(string: "https://sponsor.ajay.app/api/skipSegments?videoID=\(videoID)&categories=\(categories)") else {
            return []
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 5
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse,
              http.statusCode == 200,
              let decoded = try? JSONDecoder().decode([ReTubeSponsorSegment].self, from: data) else {
            return []
        }
        return decoded.filter { $0.endTime > $0.startTime + 0.5 }
    }

    nonisolated private static func fetchDislikeStats(videoID: String) async -> ReTubeDislikeStats? {
        guard let url = URL(string: "https://returnyoutubedislikeapi.com/votes?videoId=\(videoID)") else {
            return nil
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 5
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse,
              http.statusCode == 200 else {
            return nil
        }
        return try? JSONDecoder().decode(ReTubeDislikeStats.self, from: data)
    }

    // MARK: - WKNavigationDelegate & WKUIDelegate

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        isLoading = true
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isLoading = false
        refreshControl.endRefreshing()
        syncConfigToPage()
        if let t = webView.title, !t.isEmpty, currentVideoTitle.isEmpty {
            currentVideoTitle = t
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        isLoading = false
        refreshControl.endRefreshing()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        isLoading = false
        refreshControl.endRefreshing()
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        if let scheme = navigationAction.request.url?.scheme?.lowercased(),
           scheme == "vnd.youtube" || scheme == "youtube" {
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if navigationAction.targetFrame == nil, let url = navigationAction.request.url {
            webView.load(URLRequest(url: url))
        }
        return nil
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        if let url = URL(string: currentURLString) {
            webView.load(URLRequest(url: url))
        } else {
            loadURL(ReTubeTab.home.urlString)
        }
    }

    // MARK: - Scripts & Native ContentBlocker Rules

    private static func makeConfigScript(
        adBlock: Bool,
        sponsorBlock: Bool,
        hideShorts: Bool,
        bgPlay: Bool,
        hideUpsell: Bool,
        nativeGestures: Bool,
        seekStep: Int,
        defaultRate: Double
    ) -> String {
        """
        window.__retubeConfig = {
            adBlock: \(adBlock ? "true" : "false"),
            sponsorBlock: \(sponsorBlock ? "true" : "false"),
            hideShorts: \(hideShorts ? "true" : "false"),
            bgPlay: \(bgPlay ? "true" : "false"),
            hideUpsell: \(hideUpsell ? "true" : "false"),
            nativeGestures: \(nativeGestures ? "true" : "false"),
            seekStep: \(seekStep),
            defaultRate: \(defaultRate)
        };
        """
    }

    private static let nativeAdBlockRulesJSON = #"""
    [
      {
        "trigger": { "url-filter": "^https?://([a-z0-9-]+\\.)*doubleclick\\.net/" },
        "action": { "type": "block" }
      },
      {
        "trigger": { "url-filter": "^https?://([a-z0-9-]+\\.)*googlesyndication\\.com/" },
        "action": { "type": "block" }
      },
      {
        "trigger": { "url-filter": "^https?://([a-z0-9-]+\\.)*googleadservices\\.com/" },
        "action": { "type": "block" }
      },
      {
        "trigger": { "url-filter": "^https?://adservice\\.google\\." },
        "action": { "type": "block" }
      },
      {
        "trigger": { "url-filter": "^https?://([a-z0-9-]+\\.)*youtube\\.com/(pagead|ptracking|get_midroll_)" },
        "action": { "type": "block" }
      },
      {
        "trigger": { "url-filter": "^https?://([a-z0-9-]+\\.)*youtube\\.com/api/stats/ads" },
        "action": { "type": "block" }
      }
    ]
    """#

    private static let appFeelCoreScript = #"""
    (function() {
      if (window.__retubeInstalled) return;
      window.__retubeInstalled = true;
      window.__retubeSponsorSegments = window.__retubeSponsorSegments || [];
      window.__retubeSkippedSet = new Set();

      function post(payload) {
        try {
          if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.reTubeBridge) {
            window.webkit.messageHandlers.reTubeBridge.postMessage(payload);
          }
        } catch (_) {}
      }

      // 1. Background playback & tab-switch protection
      try {
        Object.defineProperty(document, 'hidden', { configurable: true, get: function() { return false; } });
        Object.defineProperty(document, 'webkitHidden', { configurable: true, get: function() { return false; } });
        Object.defineProperty(document, 'visibilityState', { configurable: true, get: function() { return 'visible'; } });
        const blockVis = function(e) {
          if (window.__retubeConfig && window.__retubeConfig.bgPlay) {
            e.stopImmediatePropagation();
          }
        };
        document.addEventListener('visibilitychange', blockVis, true);
        document.addEventListener('webkitvisibilitychange', blockVis, true);
        window.addEventListener('pagehide', blockVis, true);
      } catch (_) {}

      // 2. Native App Feel CSS (Dark Theme, Zero Tap Highlight, Hide Web Bottom Bar & Upsells, Viewport Lock)
      function lockViewport() {
        let meta = document.querySelector('meta[name="viewport"]');
        if (!meta) {
          meta = document.createElement('meta');
          meta.name = 'viewport';
          (document.head || document.documentElement).appendChild(meta);
        }
        meta.content = 'width=device-width, initial-scale=1.0, maximum-scale=1.0, user-scalable=no, viewport-fit=cover';
      }

      function injectStyles() {
        lockViewport();
        if (document.getElementById('__retube_app_css')) return;
        const style = document.createElement('style');
        style.id = '__retube_app_css';
        style.textContent = `
          :root { color-scheme: dark !important; }
          html, body {
            background-color: #0F0F0F !important;
            overscroll-behavior-x: none !important;
            -webkit-tap-highlight-color: transparent !important;
            touch-action: manipulation !important;
          }
          a, button, ytm-chip-cloud-chip-renderer, ytm-video-with-context-renderer, ytm-pivot-bar-renderer {
            -webkit-user-select: none !important;
            user-select: none !important;
            -webkit-touch-callout: none !important;
          }
          /* Hide mobile web bottom pivot bar — replaced by our native SwiftUI 5-tab bar */
          ytm-pivot-bar-renderer,
          .pivot-bar-item-tab {
            display: none !important;
            height: 0 !important;
          }
          /* Give feed lists breathing room at the bottom */
          ytm-app {
            padding-bottom: 18px !important;
          }
          /* Pinch-to-fill video mode */
          video.retube-zoom-fill {
            object-fit: cover !important;
          }
          /* Disable silent inline feed video previews (saves major battery & heat while scrolling) */
          ytm-video-preview,
          ytm-inline-player-overlay-renderer,
          .video-preview-container video {
            display: none !important;
          }
          /* Ad & Upsell suppression */
          html[data-retube-adblock="1"] ytm-promoted-sparkles-web-renderer,
          html[data-retube-adblock="1"] ytm-promoted-video-renderer,
          html[data-retube-adblock="1"] ytm-companion-ad-renderer,
          html[data-retube-adblock="1"] ytm-in-feed-ad-layout-renderer,
          html[data-retube-adblock="1"] ytm-ad-slot-renderer,
          html[data-retube-adblock="1"] ytd-ad-slot-renderer,
          html[data-retube-adblock="1"] .ytp-ad-overlay-container,
          html[data-retube-adblock="1"] .ytp-ad-message-container,
          html[data-retube-adblock="1"] .video-ads,
          html[data-retube-adblock="1"] #masthead-ad,
          html[data-retube-adblock="1"] [target-id="engagement-panel-ads"] {
            display: none !important;
          }
          html[data-retube-upsell="1"] ytm-mealbar-promo-renderer,
          html[data-retube-upsell="1"] ytm-statement-banner-renderer,
          html[data-retube-upsell="1"] ytm-app-promo-ad-renderer,
          html[data-retube-upsell="1"] .open-in-app-button,
          html[data-retube-upsell="1"] ytm-clarification-renderer,
          html[data-retube-upsell="1"] .ytm-autonav-bar-open-app {
            display: none !important;
          }
          html[data-retube-shorts="1"] ytm-reel-shelf-renderer,
          html[data-retube-shorts="1"] ytd-reel-shelf-renderer,
          html[data-retube-shorts="1"] ytm-rich-section-renderer:has(ytm-reel-shelf-renderer),
          html[data-retube-shorts="1"] ytm-shorts-lockup-view-model,
          html[data-retube-shorts="1"] a[href^="/shorts"] {
            display: none !important;
          }
        `;
        (document.head || document.documentElement).appendChild(style);
      }

      window.__retubeApplyAttributes = function() {
        const cfg = window.__retubeConfig || {};
        const root = document.documentElement;
        if (!root) return;
        root.setAttribute('data-retube-adblock', cfg.adBlock !== false ? '1' : '0');
        root.setAttribute('data-retube-shorts', cfg.hideShorts ? '1' : '0');
        root.setAttribute('data-retube-upsell', cfg.hideUpsell !== false ? '1' : '0');
        injectStyles();
      };

      function isShortsPage() {
        return location.pathname.indexOf('/shorts') === 0;
      }

      function activeVideoElement() {
        const vids = document.querySelectorAll('video');
        for (let i = 0; i < vids.length; i++) {
          if (!vids[i].paused && vids[i].readyState >= 2) return vids[i];
        }
        return vids[0] || null;
      }

      // 3. Native-App Video Gestures:
      //    - Double-tap Left / Right: accumulate -10s / +10s seek
      //    - Long-press Hold (320ms+): 2.0x speed boost while holding
      //    - 2-Finger Pinch: toggle Fill / Fit video aspect
      let lastTapTs = 0;
      let lastTapSide = '';
      let accumSeekSec = 0;
      let accumResetTimer = null;
      let holdTimer = null;
      let isHolding2x = false;
      let rateBeforeHold = 1.0;
      let touchStartX = 0, touchStartY = 0;
      let pinchStartDist = 0;
      let pinchHandled = false;

      function isInsideVideoStage(target) {
        if (!target || !target.closest) return false;
        if (target.closest('button, a, input, .ytp-chrome-bottom, .player-controls-bottom, .ytm-progress-bar')) {
          return false;
        }
        return !!(target.closest('#player-container-id, .html5-video-player, .player-container') || target.tagName === 'VIDEO');
      }

      document.addEventListener('touchstart', function(e) {
        const cfg = window.__retubeConfig || {};
        if (cfg.nativeGestures === false || isShortsPage()) return;
        if (!isInsideVideoStage(e.target)) return;

        if (e.touches.length === 2) {
          cancelHold();
          const dx = e.touches[0].clientX - e.touches[1].clientX;
          const dy = e.touches[0].clientY - e.touches[1].clientY;
          pinchStartDist = Math.hypot(dx, dy);
          pinchHandled = false;
          return;
        }

        if (e.touches.length !== 1) return;
        const t = e.touches[0];
        touchStartX = t.clientX;
        touchStartY = t.clientY;

        // Start 2.0x long-press boost timer
        cancelHold();
        holdTimer = setTimeout(function() {
          const v = activeVideoElement();
          if (!v || v.paused) return;
          isHolding2x = true;
          rateBeforeHold = v.playbackRate || cfg.defaultRate || 1.0;
          v.playbackRate = 2.0;
          post({ type: 'holdBoostChanged', active: true });
        }, 320);
      }, { passive: true, capture: true });

      document.addEventListener('touchmove', function(e) {
        if (e.touches.length === 2 && pinchStartDist > 0 && !pinchHandled) {
          const dx = e.touches[0].clientX - e.touches[1].clientX;
          const dy = e.touches[0].clientY - e.touches[1].clientY;
          const dist = Math.hypot(dx, dy);
          const ratio = dist / pinchStartDist;
          if (ratio > 1.24 || ratio < 0.78) {
            pinchHandled = true;
            const v = activeVideoElement();
            if (v) {
              const fill = ratio > 1.24;
              v.classList.toggle('retube-zoom-fill', fill);
              post({ type: 'zoomChanged', filled: fill });
            }
          }
          return;
        }
        if (e.touches.length === 1 && holdTimer) {
          const dx = Math.abs(e.touches[0].clientX - touchStartX);
          const dy = Math.abs(e.touches[0].clientY - touchStartY);
          if (dx > 16 || dy > 16) {
            cancelHold();
          }
        }
      }, { passive: true, capture: true });

      function cancelHold() {
        if (holdTimer) {
          clearTimeout(holdTimer);
          holdTimer = null;
        }
        if (isHolding2x) {
          isHolding2x = false;
          const v = activeVideoElement();
          const cfg = window.__retubeConfig || {};
          if (v) v.playbackRate = rateBeforeHold || cfg.defaultRate || 1.0;
          post({ type: 'holdBoostChanged', active: false });
        }
      }

      document.addEventListener('touchend', function(e) {
        pinchStartDist = 0;
        const wasHolding = isHolding2x;
        cancelHold();
        if (wasHolding) return;

        const cfg = window.__retubeConfig || {};
        if (cfg.nativeGestures === false || isShortsPage()) return;
        if (!isInsideVideoStage(e.target)) return;
        if (!e.changedTouches || e.changedTouches.length !== 1) return;

        const t = e.changedTouches[0];
        if (Math.abs(t.clientX - touchStartX) > 18 || Math.abs(t.clientY - touchStartY) > 18) return;

        const width = window.innerWidth || 390;
        const side = t.clientX < width * 0.36 ? 'left' : (t.clientX > width * 0.64 ? 'right' : 'center');
        if (side === 'center') {
          lastTapTs = 0;
          return;
        }

        const now = Date.now();
        if (now - lastTapTs < 300 && lastTapSide === side) {
          const v = activeVideoElement();
          if (v && isFinite(v.duration) && v.duration > 0) {
            const step = Number(cfg.seekStep || 10);
            const forward = (side === 'right');
            v.currentTime = Math.max(0, Math.min(v.duration, v.currentTime + (forward ? step : -step)));
            accumSeekSec = (accumResetTimer && lastTapSide === side) ? (accumSeekSec + step) : step;
            clearTimeout(accumResetTimer);
            accumResetTimer = setTimeout(function() { accumSeekSec = 0; accumResetTimer = null; }, 900);
            post({ type: 'seekGesture', forward: forward, total: accumSeekSec });
          }
          lastTapTs = now;
        } else {
          lastTapTs = now;
          lastTapSide = side;
        }
      }, { passive: true, capture: true });

      document.addEventListener('touchcancel', function() {
        pinchStartDist = 0;
        cancelHold();
      }, { passive: true, capture: true });

      // 4. Scoped Ad Skipper & SponsorBlock (Never false-positives on Shorts)
      let lastAdSkipTs = 0;
      function trySkipAd(video) {
        if (!window.__retubeConfig || window.__retubeConfig.adBlock === false || !video) return;
        const player = video.closest ? video.closest('.html5-video-player') : null;
        if (!player) return;
        const isAd = player.classList.contains('ad-showing') || player.classList.contains('ad-interrupting');
        if (!isAd) return;

        const skipBtn = player.querySelector('.ytp-ad-skip-button, .ytp-ad-skip-button-modern, .ytp-skip-ad-button, .ytp-ad-overlay-close-button');
        if (skipBtn) skipBtn.click();
        video.muted = true;
        if (isFinite(video.duration) && video.duration > 0 && video.duration < 300) {
          video.currentTime = video.duration;
        } else {
          video.playbackRate = 16.0;
        }
        const now = Date.now();
        if (now - lastAdSkipTs > 2500) {
          lastAdSkipTs = now;
          post({ type: 'adSkipped' });
        }
      }

      function applyPreferredRate(video) {
        if (!video || isHolding2x || isShortsPage()) return;
        const cfg = window.__retubeConfig || {};
        const target = Number(cfg.defaultRate || 1.0);
        if (target >= 0.5 && target <= 2.0 && Math.abs(video.playbackRate - target) > 0.02) {
          video.playbackRate = target;
        }
      }

      window.__retubeSetRate = function(rate) {
        const v = activeVideoElement();
        if (v && !isHolding2x) v.playbackRate = rate;
      };

      // Deduplicated playback state bridge (smooth Shorts swiping without pause loop)
      let lastReportedPlaying = false;
      function hasAnyPlayingVideo() {
        const vids = document.querySelectorAll('video');
        for (let i = 0; i < vids.length; i++) {
          if (!vids[i].paused && !vids[i].ended && vids[i].readyState >= 2) return true;
        }
        return false;
      }

      document.addEventListener('play', function(e) {
        const video = e.target;
        if (!video || video.tagName !== 'VIDEO') return;
        if (!lastReportedPlaying) {
          lastReportedPlaying = true;
          post({ type: 'playbackStarted' });
        }
        trySkipAd(video);
        applyPreferredRate(video);
        if (!isShortsPage()) reportMetadata();
      }, true);

      document.addEventListener('pause', function(e) {
        const video = e.target;
        if (!video || video.tagName !== 'VIDEO') return;
        setTimeout(function() {
          if (!hasAnyPlayingVideo() && lastReportedPlaying) {
            lastReportedPlaying = false;
            post({ type: 'playbackPaused' });
          }
        }, 380);
      }, true);

      document.addEventListener('ended', function(e) {
        const video = e.target;
        if (!video || video.tagName !== 'VIDEO') return;
        setTimeout(function() {
          if (!hasAnyPlayingVideo() && lastReportedPlaying) {
            lastReportedPlaying = false;
            post({ type: 'playbackPaused' });
          }
        }, 380);
      }, true);

      document.addEventListener('loadedmetadata', function(e) {
        const video = e.target;
        if (!video || video.tagName !== 'VIDEO') return;
        trySkipAd(video);
        applyPreferredRate(video);
        if (!isShortsPage()) reportMetadata();
      }, true);

      let lastTimeCheckTs = 0;
      document.addEventListener('timeupdate', function(e) {
        const video = e.target;
        if (!video || video.tagName !== 'VIDEO') return;
        const now = performance.now();
        if (now - lastTimeCheckTs < 750) return;
        lastTimeCheckTs = now;

        trySkipAd(video);
        if (isShortsPage()) return;
        const cfg = window.__retubeConfig;
        if (!cfg || !cfg.sponsorBlock) return;
        const segs = window.__retubeSponsorSegments;
        if (!segs || !segs.length) return;
        const t = video.currentTime;
        for (let i = 0; i < segs.length; i++) {
          const s = segs[i][0], eSeg = segs[i][1], cat = segs[i][2];
          const key = s + '-' + eSeg;
          if (t >= s && t < eSeg - 0.35 && !window.__retubeSkippedSet.has(key)) {
            window.__retubeSkippedSet.add(key);
            video.currentTime = eSeg;
            post({ type: 'sponsorSkipped', category: cat || 'sponsor' });
            break;
          }
        }
      }, true);

      // 5. SPA Route & Metadata Detection (Zero polling, zero MutationObserver overhead)
      let lastReportedHref = '';
      function extractVideoId(href) {
        try {
          const u = new URL(href);
          const v = u.searchParams.get('v');
          if (v) return v;
          const m = u.pathname.match(/\/(?:shorts|live)\/([A-Za-z0-9_-]{6,})/);
          return m ? m[1] : '';
        } catch (_) {
          return '';
        }
      }

      function readAuthorName() {
        const el = document.querySelector(
          'ytm-slim-owner-renderer .yt-core-attributed-string, .slim-owner-icon-and-title .yt-core-attributed-string, #owner-name a, ytd-channel-name a'
        );
        return el ? (el.textContent || '').trim() : '';
      }

      function reportMetadata() {
        const title = (document.title || '').replace(/\s*-\s*YouTube$/i, '').trim();
        const author = readAuthorName();
        if (title || author) {
          post({ type: 'metadataUpdated', title: title, author: author });
        }
      }

      function checkRouteChange() {
        const href = location.href;
        if (href === lastReportedHref) return;
        lastReportedHref = href;
        window.__retubeSponsorSegments = [];
        window.__retubeSkippedSet = new Set();
        const vid = extractVideoId(href);
        const title = (document.title || '').replace(/\s*-\s*YouTube$/i, '').trim();
        post({
          type: 'videoChanged',
          videoId: vid,
          title: title,
          author: readAuthorName(),
          url: href
        });
        if (!isShortsPage()) {
          setTimeout(reportMetadata, 650);
        }
      }

      const origPush = history.pushState;
      history.pushState = function() {
        const r = origPush.apply(this, arguments);
        checkRouteChange();
        return r;
      };
      const origReplace = history.replaceState;
      history.replaceState = function() {
        const r = origReplace.apply(this, arguments);
        checkRouteChange();
        return r;
      };
      window.addEventListener('popstate', checkRouteChange, { passive: true });
      document.addEventListener('yt-navigate-finish', function() {
        checkRouteChange();
        reportMetadata();
      }, { passive: true });

      function initOnceReady() {
        window.__retubeApplyAttributes();
        checkRouteChange();
      }
      if (document.readyState === 'loading') {
        document.addEventListener('DOMContentLoaded', initOnceReady, { once: true });
      } else {
        initOnceReady();
      }

      // 6. Native PiP & Pause Bridges
      window.__retubeTogglePiP = function() {
        const v = activeVideoElement();
        if (!v) return 'no_video';
        if (v.webkitSupportsPresentationMode && typeof v.webkitSetPresentationMode === 'function') {
          const next = v.webkitPresentationMode === 'picture-in-picture' ? 'inline' : 'picture-in-picture';
          v.webkitSetPresentationMode(next);
          return next;
        }
        if (document.pictureInPictureElement) {
          document.exitPictureInPicture();
          return 'inline';
        } else if (v.requestPictureInPicture) {
          v.requestPictureInPicture();
          return 'picture-in-picture';
        }
        return 'unsupported';
      };

      window.__retubePause = function() {
        const vids = document.querySelectorAll('video');
        for (let i = 0; i < vids.length; i++) {
          if (!vids[i].paused) vids[i].pause();
        }
      };
    })();
    """#
}
