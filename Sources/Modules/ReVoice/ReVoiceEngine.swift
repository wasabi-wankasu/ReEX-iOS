// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import Foundation
import SwiftUI
import WebKit
import AVFoundation
import ffmpegkit

// MARK: - Re:voice Service Presets & Routing Models

enum ReVoiceServicePreset: String, CaseIterable, Identifiable {
    case mobileWebRTC = "モバイル WebRTC"
    case desktopWebRTC = "PC版 WebRTC"

    var id: String { rawValue }

    var subtitle: String {
        switch self {
        case .mobileWebRTC: return "標準モバイルUA"
        case .desktopWebRTC: return "デスクトップUA"
        }
    }

    var iconName: String {
        switch self {
        case .mobileWebRTC: return "waveform.badge.mic"
        case .desktopWebRTC: return "desktopcomputer"
        }
    }

    var accentHex: UInt32 {
        switch self {
        case .mobileWebRTC: return 0x10B981
        case .desktopWebRTC: return 0x6366F1
        }
    }

    var homeURL: String {
        "about:blank"
    }

    var prefersDesktopUA: Bool {
        self == .desktopWebRTC
    }
}

enum ReVoiceSlotID: String, CaseIterable, Identifiable {
    case slotA = "A"
    case slotB = "B"
    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .slotA: return "Ch.A"
        case .slotB: return "Ch.B"
        }
    }
}

enum ReVoiceSendTarget: String, CaseIterable, Identifiable {
    case both = "A+B 両方"
    case onlyA = "Ch.A のみ"
    case onlyB = "Ch.B のみ"
    var id: String { rawValue }
}

struct ReVoiceBuiltInSFX: Identifiable {
    let id: String
    let label: String
    let icon: String
    let colorHex: UInt32

    static let all: [ReVoiceBuiltInSFX] = [
        .init(id: "clap", label: "拍手", icon: "hands.clap.fill", colorHex: 0xF59E0B),
        .init(id: "drumroll", label: "ドラムロール", icon: "music.note", colorHex: 0xEC4899),
        .init(id: "chime", label: "ピンポン", icon: "checkmark.circle.fill", colorHex: 0x10B981),
        .init(id: "buzzer", label: "ブブー", icon: "xmark.octagon.fill", colorHex: 0xEF4444),
        .init(id: "fanfare", label: "ファンファーレ", icon: "sparkles", colorHex: 0x8B5CF6),
        .init(id: "horn", label: "ホーン", icon: "megaphone.fill", colorHex: 0x3B82F6),
        .init(id: "bell", label: "チーン", icon: "bell.fill", colorHex: 0x14B8A6),
        .init(id: "pop", label: "ポップ", icon: "bubble.left.fill", colorHex: 0xF97316)
    ]
}

struct ReVoiceCustomSFX: Identifiable, Codable, Equatable {
    var id: String = UUID().uuidString
    var name: String
    var fileName: String
}

// MARK: - Weak WKScriptMessageHandler Proxy

private final class ReVoiceMessageProxy: NSObject, WKScriptMessageHandler {
    private weak var target: ReVoiceSlot?
    init(target: ReVoiceSlot) { self.target = target }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        let body = message.body
        Task { @MainActor [weak target] in
            target?.handleScriptMessage(body)
        }
    }
}

// MARK: - Independent WebRTC Browser Slot (Ch.A or Ch.B)

@MainActor
final class ReVoiceSlot: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate {
    let slotID: ReVoiceSlotID
    weak var engine: ReVoiceEngine?

    @Published var selectedPreset: ReVoiceServicePreset
    @Published var currentURLString: String
    @Published var isLoading: Bool = false
    @Published var estimatedProgress: Double = 0
    @Published var canGoBack: Bool = false
    @Published var canGoForward: Bool = false
    @Published var isDesktopUA: Bool
    @Published var isWebRTCConnected: Bool = false
    @Published var isReceivingRemoteAudio: Bool = false
    @Published var connectedHostName: String = ""
    @Published var audioUnlocked: Bool = false

    let webView: WKWebView
    private var progressObs: NSKeyValueObservation?
    private var backObs: NSKeyValueObservation?
    private var forwardObs: NSKeyValueObservation?
    private var urlObs: NSKeyValueObservation?
    private var remoteActivityResetTask: Task<Void, Never>?

    private static let mobileSafariUA = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_1 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.1 Mobile/15E148 Safari/604.1"
    private static let desktopSafariUA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 14_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

    init(slotID: ReVoiceSlotID, initialPreset: ReVoiceServicePreset) {
        self.slotID = slotID
        self.selectedPreset = initialPreset
        self.currentURLString = initialPreset.homeURL
        self.isDesktopUA = initialPreset.prefersDesktopUA

        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.allowsInlineMediaPlayback = true
        config.allowsPictureInPictureMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []

        // Inject our per-slot WebRTC getUserMedia + RTCPeerConnection remote-capture bridge script
        let scriptSource = ReVoiceEngine.makeWebRTCHookScript(slotTag: slotID.rawValue)
        config.userContentController.addUserScript(
            WKUserScript(
                source: scriptSource,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: false
            )
        )

        let wv = WKWebView(frame: .zero, configuration: config)
        wv.isOpaque = true
        wv.backgroundColor = UIColor(red: 0.05, green: 0.06, blue: 0.09, alpha: 1.0)
        wv.scrollView.backgroundColor = UIColor(red: 0.05, green: 0.06, blue: 0.09, alpha: 1.0)
        wv.allowsBackForwardNavigationGestures = true
        wv.customUserAgent = initialPreset.prefersDesktopUA ? Self.desktopSafariUA : Self.mobileSafariUA

        self.webView = wv
        super.init()

        config.userContentController.add(ReVoiceMessageProxy(target: self), name: "reVoiceBridge")
        wv.navigationDelegate = self
        wv.uiDelegate = self

        progressObs = wv.observe(\.estimatedProgress, options: [.new]) { [weak self] wv, _ in
            Task { @MainActor [weak self] in self?.estimatedProgress = wv.estimatedProgress }
        }
        backObs = wv.observe(\.canGoBack, options: [.new]) { [weak self] wv, _ in
            Task { @MainActor [weak self] in self?.canGoBack = wv.canGoBack }
        }
        forwardObs = wv.observe(\.canGoForward, options: [.new]) { [weak self] wv, _ in
            Task { @MainActor [weak self] in self?.canGoForward = wv.canGoForward }
        }
        urlObs = wv.observe(\.url, options: [.new]) { [weak self] wv, _ in
            Task { @MainActor [weak self] in
                if let abs = wv.url?.absoluteString, !abs.isEmpty {
                    self?.currentURLString = abs
                }
            }
        }
    }

    func loadInitialIfBlank() {
        if webView.url == nil {
            selectPreset(selectedPreset)
        }
    }

    func selectPreset(_ preset: ReVoiceServicePreset) {
        selectedPreset = preset
        isDesktopUA = preset.prefersDesktopUA
        webView.customUserAgent = isDesktopUA ? Self.desktopSafariUA : Self.mobileSafariUA
        if !currentURLString.isEmpty && currentURLString != "about:blank" {
            webView.reload()
        }
    }

    func joinRoomOrURL(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        webView.customUserAgent = isDesktopUA ? Self.desktopSafariUA : Self.mobileSafariUA
        if trimmed.lowercased().hasPrefix("http://") || trimmed.lowercased().hasPrefix("https://") {
            loadURL(trimmed)
        } else {
            loadURL("https://\(trimmed)")
        }
    }

    func loadURL(_ urlString: String) {
        guard let url = URL(string: urlString) else { return }
        currentURLString = urlString
        isWebRTCConnected = false
        isReceivingRemoteAudio = false
        webView.load(URLRequest(url: url))
    }

    func toggleDesktopUA() {
        isDesktopUA.toggle()
        webView.customUserAgent = isDesktopUA ? Self.desktopSafariUA : Self.mobileSafariUA
        webView.reload()
        engine?.showBanner("\(slotID.displayName) を \(isDesktopUA ? "PC版 Safari" : "モバイル版") UA で再読込")
    }

    func goBack() { if webView.canGoBack { webView.goBack() } }
    func goForward() { if webView.canGoForward { webView.goForward() } }
    func reload() { webView.reload() }

    func evalJS(_ script: String) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            self.webView.evaluateJavaScript(script) { _, _ in
                continuation.resume()
            }
        }
    }

    func fireJS(_ script: String) {
        webView.evaluateJavaScript(script, completionHandler: nil)
    }

    func injectBridgePCM(sampleRate: Int, base64Int16: String) {
        fireJS("window.__revoicePushBridgePCM && window.__revoicePushBridgePCM(\(sampleRate),'\(base64Int16)');")
    }

    // MARK: - Script Message Handler

    fileprivate func handleScriptMessage(_ body: Any) {
        guard let dict = body as? [String: Any],
              let type = dict["type"] as? String else { return }

        switch type {
        case "audioUnlocked":
            audioUnlocked = true

        case "mixerConnected":
            isWebRTCConnected = true
            connectedHostName = (dict["host"] as? String) ?? selectedPreset.rawValue
            engine?.syncAllMixerParams()
            engine?.showBanner("\(slotID.displayName) WebRTC ミキサー接続 (\(connectedHostName))")

        case "remotePCM":
            if !isReceivingRemoteAudio {
                isReceivingRemoteAudio = true
            }
            remoteActivityResetTask?.cancel()
            remoteActivityResetTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                guard !Task.isCancelled else { return }
                self?.isReceivingRemoteAudio = false
            }
            if let sr = dict["sr"] as? Int,
               let b64 = dict["b64"] as? String, !b64.isEmpty {
                engine?.relayRemotePCM(from: slotID, sampleRate: sr, base64Int16: b64)
            }

        case "bgmEnded":
            engine?.handleBGMEnded(from: slotID)

        default:
            break
        }
    }

    // MARK: - WKUIDelegate (Auto-Grant Mic & Camera Inside WKWebView)

    func webView(
        _ webView: WKWebView,
        requestMediaCapturePermissionFor origin: WKSecurityOrigin,
        initiatedByFrame frame: WKFrameInfo,
        type: WKMediaCaptureType,
        decisionHandler: @escaping (WKPermissionDecision) -> Void
    ) {
        decisionHandler(.grant)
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

    // MARK: - WKNavigationDelegate (Block External App Store / Intent Hijacks)

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        if let url = navigationAction.request.url {
            let scheme = (url.scheme ?? "").lowercased()
            let blockedSchemes: Set<String> = ["intent", "itms-apps", "itms-appss"]
            if blockedSchemes.contains(scheme) {
                decisionHandler(.cancel)
                return
            }
            if url.host?.lowercased().contains("apps.apple.com") == true {
                decisionHandler(.cancel)
                return
            }
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        isLoading = true
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isLoading = false
        engine?.syncAllMixerParams()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        isLoading = false
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        isLoading = false
    }
}

// MARK: - Re:voice Dual-Slot Cross-Service Bridge & Audio Mixer Coordinator

@MainActor
final class ReVoiceEngine: ObservableObject {
    static weak var sharedActiveInstance: ReVoiceEngine?

    let slotA: ReVoiceSlot
    let slotB: ReVoiceSlot

    @Published var activeSlotID: ReVoiceSlotID = .slotA

    // Cross-service bidirectional relay controls
    @Published var bridgeAToB: Bool = true { didSet { syncAllMixerParams() } }
    @Published var bridgeBToA: Bool = true { didSet { syncAllMixerParams() } }
    @Published var bridgeGain: Double = 1.0 { didSet { syncAllMixerParams() } }

    // Shared Mic / BGM / SFX mixer controls
    @Published var sendTarget: ReVoiceSendTarget = .both { didSet { syncAllMixerParams() } }
    @Published var micMuted: Bool = false { didSet { syncAllMixerParams() } }
    @Published var micGain: Double = 1.0 { didSet { syncAllMixerParams() } }
    @Published var bgmVolume: Double = 0.55 { didSet { syncAllMixerParams() } }
    @Published var bgmMonitorVolume: Double = 0.45 { didSet { syncAllMixerParams() } }
    @Published var sfxVolume: Double = 0.85 { didSet { syncAllMixerParams() } }
    @Published var bgmLoopEnabled: Bool = true { didSet { syncAllMixerParams() } }

    @Published var isBGMLoading: Bool = false
    @Published var isBGMPlaying: Bool = false
    @Published var currentBGMTitle: String = ""
    @Published var customSFXList: [ReVoiceCustomSFX] = []
    @Published var statusBanner: String? = nil

    private var bannerTask: Task<Void, Never>?
    private let customSFXKey = "revoice_custom_sfx_v1"
    private var didConfigureAudioSession = false

    var activeSlot: ReVoiceSlot {
        activeSlotID == .slotA ? slotA : slotB
    }

    var isWebRTCMixerConnected: Bool {
        slotA.isWebRTCConnected || slotB.isWebRTCConnected
    }

    private static var customSFXDir: URL {
        AppPathConfig.shared.directoryURL(for: .revoiceSFX)
    }

    init() {
        self.slotA = ReVoiceSlot(slotID: .slotA, initialPreset: .mobileWebRTC)
        self.slotB = ReVoiceSlot(slotID: .slotB, initialPreset: .desktopWebRTC)
        self.slotA.engine = self
        self.slotB.engine = self
        Self.sharedActiveInstance = self
        loadCustomSFX()
    }

    /// Gently enables mic/speaker mixing without forcing `.voiceChat` mode.
    func ensureGentleAudioSessionIfNeeded() {
        guard !didConfigureAudioSession else { return }
        didConfigureAudioSession = true
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(
            .playAndRecord,
            mode: .default,
            options: [.defaultToSpeaker, .allowBluetooth, .allowBluetoothA2DP, .mixWithOthers]
        )
        try? session.setActive(true)
    }

    func switchToSlot(_ id: ReVoiceSlotID) {
        activeSlotID = id
        if id == .slotA {
            slotA.loadInitialIfBlank()
        } else {
            slotB.loadInitialIfBlank()
        }
    }

    // MARK: - Cross-Slot PCM Relay (Ch.A <-> Ch.B)

    func relayRemotePCM(from source: ReVoiceSlotID, sampleRate: Int, base64Int16: String) {
        switch source {
        case .slotA:
            if bridgeAToB {
                slotB.injectBridgePCM(sampleRate: sampleRate, base64Int16: base64Int16)
            }
        case .slotB:
            if bridgeBToA {
                slotA.injectBridgePCM(sampleRate: sampleRate, base64Int16: base64Int16)
            }
        }
    }

    // MARK: - Synchronized Mixer Params Across Both Slots

    func syncAllMixerParams() {
        pushParams(to: slotA, captureRemoteForBridge: bridgeAToB, sendBGMAndSFX: sendTarget != .onlyB, monitorLocally: activeSlotID == .slotA || sendTarget == .onlyA)
        pushParams(to: slotB, captureRemoteForBridge: bridgeBToA, sendBGMAndSFX: sendTarget != .onlyA, monitorLocally: activeSlotID == .slotB && sendTarget != .onlyA)
    }

    private func pushParams(to slot: ReVoiceSlot, captureRemoteForBridge: Bool, sendBGMAndSFX: Bool, monitorLocally: Bool) {
        let effBGM = sendBGMAndSFX ? bgmVolume : 0.0
        let effSFX = sendBGMAndSFX ? sfxVolume : 0.0
        let effMon = monitorLocally ? bgmMonitorVolume : 0.0
        let js = """
        window.__revoiceSetParams && window.__revoiceSetParams({
            micMuted: \(micMuted ? "true" : "false"),
            micGain: \(String(format: "%.3f", micGain)),
            bgmVolume: \(String(format: "%.3f", effBGM)),
            bgmMonitorVolume: \(String(format: "%.3f", effMon)),
            sfxVolume: \(String(format: "%.3f", effSFX)),
            sfxMonitorEnabled: \(monitorLocally ? "true" : "false"),
            bridgeGain: \(String(format: "%.3f", bridgeGain)),
            bridgeCaptureEnabled: \(captureRemoteForBridge ? "true" : "false"),
            bgmLoop: \(bgmLoopEnabled ? "true" : "false")
        });
        """
        slot.fireJS(js)
    }

    private var targetSlotsForAudio: [ReVoiceSlot] {
        switch sendTarget {
        case .both:
            var list = [slotA]
            if slotB.webView.url != nil { list.append(slotB) }
            return list
        case .onlyA:
            return [slotA]
        case .onlyB:
            return [slotB]
        }
    }

    // MARK: - BGM & SFX Controls (Broadcast to Selected Slot(s))

    func playBuiltInSFX(_ id: String) {
        ensureGentleAudioSessionIfNeeded()
        syncAllMixerParams()
        let safeID = id.replacingOccurrences(of: "'", with: "")
        for slot in targetSlotsForAudio {
            slot.fireJS("window.__revoicePlaySynthSFX && window.__revoicePlaySynthSFX('\(safeID)');")
        }
    }

    func loadAndPlayBGM(title: String, fileURL: URL) {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            showBanner("音声ファイルが見つかりません")
            return
        }
        isBGMLoading = true
        currentBGMTitle = title
        ensureGentleAudioSessionIfNeeded()

        Task { [weak self] in
            guard let self else { return }
            do {
                let compactData = try await Self.prepareWebAudioData(from: fileURL, maxBytes: 7_500_000)
                let base64 = compactData.base64EncodedString()
                let chunkSize = 240_000
                let targets = self.targetSlotsForAudio

                for slot in targets {
                    await slot.evalJS("window.__revoiceBeginBGMUpload && window.__revoiceBeginBGMUpload();")
                }
                var offset = base64.startIndex
                while offset < base64.endIndex {
                    let end = base64.index(offset, offsetBy: chunkSize, limitedBy: base64.endIndex) ?? base64.endIndex
                    let chunk = String(base64[offset..<end])
                    for slot in targets {
                        await slot.evalJS("window.__revoicePushBGMChunk && window.__revoicePushBGMChunk('\(chunk)');")
                    }
                    offset = end
                }
                self.syncAllMixerParams()
                for slot in targets {
                    await slot.evalJS("window.__revoiceCommitAndPlayBGM && window.__revoiceCommitAndPlayBGM();")
                }
                self.isBGMLoading = false
                self.isBGMPlaying = true
                self.showBanner("BGM「\(title)」を \(self.sendTarget.rawValue) へ送出中")
            } catch {
                self.isBGMLoading = false
                self.showBanner("BGM読み込みエラー: \(error.localizedDescription)")
            }
        }
    }

    func toggleBGMPlayPause() {
        syncAllMixerParams()
        if isBGMPlaying {
            slotA.fireJS("window.__revoicePauseBGM && window.__revoicePauseBGM();")
            slotB.fireJS("window.__revoicePauseBGM && window.__revoicePauseBGM();")
            isBGMPlaying = false
        } else {
            for slot in targetSlotsForAudio {
                slot.fireJS("window.__revoiceResumeBGM && window.__revoiceResumeBGM();")
            }
            isBGMPlaying = true
        }
    }

    func stopBGM() {
        slotA.fireJS("window.__revoiceStopBGM && window.__revoiceStopBGM();")
        slotB.fireJS("window.__revoiceStopBGM && window.__revoiceStopBGM();")
        isBGMPlaying = false
    }

    fileprivate func handleBGMEnded(from slotID: ReVoiceSlotID) {
        if slotID == activeSlotID {
            isBGMPlaying = false
        }
    }

    // MARK: - Custom SFX Pads

    func importCustomSFX(from urls: [URL]) {
        let fm = FileManager.default
        var added = 0
        for src in urls {
            let scoped = src.startAccessingSecurityScopedResource()
            defer { if scoped { src.stopAccessingSecurityScopedResource() } }
            let ext = src.pathExtension.isEmpty ? "mp3" : src.pathExtension.lowercased()
            let fileName = "sfx_\(UUID().uuidString.prefix(8)).\(ext)"
            let dst = Self.customSFXDir.appendingPathComponent(fileName)
            do {
                try fm.copyItem(at: src, to: dst)
                let title = src.deletingPathExtension().lastPathComponent
                customSFXList.append(ReVoiceCustomSFX(name: title, fileName: fileName))
                added += 1
            } catch {
                continue
            }
        }
        saveCustomSFX()
        if added > 0 {
            showBanner("カスタム効果音を \(added)件 追加しました")
        }
    }

    func playCustomSFX(_ sfx: ReVoiceCustomSFX) {
        let fileURL = Self.customSFXDir.appendingPathComponent(sfx.fileName)
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            showBanner("効果音ファイルが見つかりません")
            return
        }
        ensureGentleAudioSessionIfNeeded()
        Task { [weak self] in
            guard let self else { return }
            do {
                let data = try await Self.prepareWebAudioData(from: fileURL, maxBytes: 2_500_000)
                let b64 = data.base64EncodedString()
                self.syncAllMixerParams()
                for slot in self.targetSlotsForAudio {
                    await slot.evalJS("window.__revoicePlayBase64SFX && window.__revoicePlayBase64SFX('\(b64)');")
                }
            } catch {
                self.showBanner("効果音再生エラー")
            }
        }
    }

    func removeCustomSFX(id: String) {
        if let target = customSFXList.first(where: { $0.id == id }) {
            let url = Self.customSFXDir.appendingPathComponent(target.fileName)
            try? FileManager.default.removeItem(at: url)
        }
        customSFXList.removeAll { $0.id == id }
        saveCustomSFX()
    }

    func showBanner(_ text: String) {
        bannerTask?.cancel()
        withAnimation(.spring(response: 0.26, dampingFraction: 0.82)) {
            statusBanner = text
        }
        bannerTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_600_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.2)) {
                self?.statusBanner = nil
            }
        }
    }

    nonisolated private static func prepareWebAudioData(from url: URL, maxBytes: Int) async throws -> Data {
        let ext = url.pathExtension.lowercased()
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attrs?[.size] as? Int) ?? Int.max
        if (ext == "mp3" || ext == "m4a" || ext == "aac" || ext == "wav") && size <= maxBytes {
            return try Data(contentsOf: url)
        }

        let tempOut = FileManager.default.temporaryDirectory
            .appendingPathComponent("revoice_mix_\(UUID().uuidString.lowercased()).m4a")
        defer { try? FileManager.default.removeItem(at: tempOut) }

        try await FFmpegSerialGate.shared.run {
            let cmd = "-y -i \"\(url.path)\" -vn -ac 2 -ar 44100 -c:a aac -b:a 128k \"\(tempOut.path)\""
            let session: FFmpegSession? = FFmpegKit.execute(cmd)
            guard ReturnCode.isSuccess(session?.getReturnCode()) else {
                throw FFmpegServiceError.executionFailed("通話BGM用の音声最適化に失敗しました")
            }
        }
        return try Data(contentsOf: tempOut)
    }

    private var customSFXFileURL: URL {
        AppPathConfig.shared.fileURL(in: .revoiceData, fileName: "custom_sfx.json")
    }

    private func loadCustomSFX() {
        if let data = try? Data(contentsOf: customSFXFileURL),
           let decoded = try? JSONDecoder().decode([ReVoiceCustomSFX].self, from: data) {
            customSFXList = decoded
            return
        }
        if let data = UserDefaults.standard.data(forKey: customSFXKey),
           let decoded = try? JSONDecoder().decode([ReVoiceCustomSFX].self, from: data) {
            customSFXList = decoded
            saveCustomSFX()
        }
    }

    private func saveCustomSFX() {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(customSFXList) {
            try? data.write(to: customSFXFileURL, options: .atomic)
            UserDefaults.standard.set(data, forKey: customSFXKey)
        }
    }

    // MARK: - Per-Slot Injected WebRTC Mixer + Cross-Slot Remote Audio Capture Script

    static func makeWebRTCHookScript(slotTag: String) -> String {
        return """
        (function() {
          if (window.__revoiceHooked) return;
          window.__revoiceHooked = true;
          const SLOT_TAG = '\(slotTag)';

          const state = {
            ctx: null,
            masterMixBus: null,
            micGain: null,
            bgmSendGain: null,
            bgmMonitorGain: null,
            sfxSendGain: null,
            sfxMonitorGain: null,
            bridgeSendGain: null,
            keepAliveOsc: null,
            remoteCaptureBus: null,
            remoteProcessor: null,
            remoteZeroSink: null,
            capturedTrackIds: new Set(),
            micSource: null,
            bgmBuffer: null,
            bgmSource: null,
            bgmOffset: 0,
            bgmStartedAt: 0,
            bgmPlaying: false,
            uploadChunks: [],
            bridgeNextPlayTime: 0,
            unlocked: false,
            params: {
              micMuted: false,
              micGain: 1.0,
              bgmVolume: 0.55,
              bgmMonitorVolume: 0.45,
              sfxVolume: 0.85,
              sfxMonitorEnabled: true,
              bridgeGain: 1.0,
              bridgeCaptureEnabled: true,
              bgmLoop: true
            }
          };

          function post(payload) {
            try {
              if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.reVoiceBridge) {
                window.webkit.messageHandlers.reVoiceBridge.postMessage(payload);
              }
            } catch (_) {}
          }

          function ensureContext() {
            if (!state.ctx) {
              const AC = window.AudioContext || window.webkitAudioContext;
              if (!AC) return null;
              try {
                state.ctx = new AC({ sampleRate: 48000 });
              } catch (_) {
                state.ctx = new AC();
              }
              state.masterMixBus = state.ctx.createGain();
              state.masterMixBus.gain.value = 1.0;

              // Microscopic keepalive signal so WebKit MediaStreamAudioDestinationNode never stalls RTP packets
              try {
                const osc = state.ctx.createOscillator();
                const kaGain = state.ctx.createGain();
                osc.frequency.value = 20;
                kaGain.gain.value = 0.00001;
                osc.connect(kaGain);
                kaGain.connect(state.masterMixBus);
                osc.start();
                state.keepAliveOsc = osc;
              } catch (_) {}

              state.micGain = state.ctx.createGain();
              state.micGain.connect(state.masterMixBus);

              state.bgmSendGain = state.ctx.createGain();
              state.bgmSendGain.connect(state.masterMixBus);

              state.bgmMonitorGain = state.ctx.createGain();
              state.bgmMonitorGain.connect(state.ctx.destination);

              state.sfxSendGain = state.ctx.createGain();
              state.sfxSendGain.connect(state.masterMixBus);

              state.sfxMonitorGain = state.ctx.createGain();
              state.sfxMonitorGain.connect(state.ctx.destination);

              state.bridgeSendGain = state.ctx.createGain();
              state.bridgeSendGain.connect(state.masterMixBus);

              // Remote peer audio capture pipeline (downsampled 16kHz Int16 PCM -> Swift -> Other Slot)
              state.remoteCaptureBus = state.ctx.createGain();
              state.remoteCaptureBus.gain.value = 1.0;
              state.remoteZeroSink = state.ctx.createGain();
              state.remoteZeroSink.gain.value = 0.0;
              state.remoteZeroSink.connect(state.ctx.destination);

              if (typeof state.ctx.createScriptProcessor === 'function') {
                const proc = state.ctx.createScriptProcessor(2048, 1, 1);
                const targetSR = 16000;
                proc.onaudioprocess = function(ev) {
                  if (!state.params.bridgeCaptureEnabled) return;
                  const input = ev.inputBuffer.getChannelData(0);
                  if (!input || input.length === 0) return;
                  // Noise gate to avoid idle IPC overhead & feedback
                  let sumSq = 0;
                  for (let i = 0; i < input.length; i += 4) {
                    const s = input[i];
                    sumSq += s * s;
                  }
                  const rms = Math.sqrt(sumSq / (input.length / 4));
                  if (rms < 0.0012) return;

                  const ratio = (state.ctx.sampleRate || 48000) / targetSR;
                  const outLen = Math.max(1, Math.floor(input.length / ratio));
                  const pcm16 = new Int16Array(outLen);
                  for (let j = 0; j < outLen; j++) {
                    const srcIdx = Math.min(input.length - 1, Math.floor(j * ratio));
                    const clamped = Math.max(-1, Math.min(1, input[srcIdx]));
                    pcm16[j] = clamped < 0 ? (clamped * 0x8000) : (clamped * 0x7FFF);
                  }
                  const u8 = new Uint8Array(pcm16.buffer);
                  let bin = '';
                  for (let k = 0; k < u8.length; k++) bin += String.fromCharCode(u8[k]);
                  post({
                    type: 'remotePCM',
                    slot: SLOT_TAG,
                    sr: targetSR,
                    b64: btoa(bin)
                  });
                };
                state.remoteCaptureBus.connect(proc);
                proc.connect(state.remoteZeroSink);
                state.remoteProcessor = proc;
              }

              applyParams();
            }
            if (state.ctx && state.ctx.state === 'suspended') {
              state.ctx.resume().catch(function(){});
            }
            return state.ctx;
          }

          // Unlock iOS WebKit AudioContext on the VERY FIRST touch/click anywhere inside the page!
          function unlockAudioOnGesture() {
            const ctx = ensureContext();
            if (!ctx) return;
            if (ctx.state === 'suspended') {
              ctx.resume().catch(function(){});
            }
            if (!state.unlocked) {
              try {
                const buf = ctx.createBuffer(1, 1, ctx.sampleRate || 48000);
                const src = ctx.createBufferSource();
                src.buffer = buf;
                src.connect(ctx.destination);
                src.start(0);
                state.unlocked = true;
                post({ type: 'audioUnlocked', slot: SLOT_TAG });
              } catch (_) {}
            }
            // Also ensure any muted/paused remote WebRTC <audio> elements resume cleanly
            try {
              document.querySelectorAll('audio').forEach(function(a) {
                if (a.srcObject && a.paused) {
                  a.play().catch(function(){});
                }
              });
            } catch (_) {}
          }

          ['touchstart', 'pointerdown', 'mousedown', 'click', 'keydown'].forEach(function(evName) {
            window.addEventListener(evName, unlockAudioOnGesture, { capture: true, passive: true });
          });

          function applyParams() {
            const p = state.params;
            if (state.micGain) state.micGain.gain.value = p.micMuted ? 0.0 : p.micGain;
            if (state.bgmSendGain) state.bgmSendGain.gain.value = p.bgmVolume;
            if (state.bgmMonitorGain) state.bgmMonitorGain.gain.value = p.bgmMonitorVolume;
            if (state.sfxSendGain) state.sfxSendGain.gain.value = p.sfxVolume;
            if (state.sfxMonitorGain) state.sfxMonitorGain.gain.value = p.sfxMonitorEnabled ? Math.min(1.0, p.sfxVolume * 0.75) : 0.0;
            if (state.bridgeSendGain) state.bridgeSendGain.gain.value = p.bridgeGain;
            if (state.bgmSource) state.bgmSource.loop = !!p.bgmLoop;
          }

          window.__revoiceSetParams = function(next) {
            if (!next) return;
            Object.assign(state.params, next);
            applyParams();
          };

          // Hook RTCPeerConnection to capture incoming remote peer audio for Ch.A <-> Ch.B bridging
          function attachRemoteTrackForBridge(track, streams) {
            if (!track || track.kind !== 'audio') return;
            if (state.capturedTrackIds.has(track.id)) return;
            state.capturedTrackIds.add(track.id);

            const ctx = ensureContext();
            if (!ctx || !state.remoteCaptureBus) return;
            try {
              const stream = (streams && streams.length > 0) ? streams[0] : new MediaStream([track]);
              const src = ctx.createMediaStreamSource(stream);
              src.connect(state.remoteCaptureBus);
              track.addEventListener('ended', function() {
                try { src.disconnect(); } catch (_) {}
                state.capturedTrackIds.delete(track.id);
              });
            } catch (_) {}
          }

          if (typeof window.RTCPeerConnection === 'function') {
            const OrigPC = window.RTCPeerConnection;
            const WrappedPC = function(config, constraints) {
              const pc = constraints !== undefined ? new OrigPC(config, constraints) : new OrigPC(config);
              pc.addEventListener('track', function(ev) {
                if (ev && ev.track && ev.track.kind === 'audio') {
                  attachRemoteTrackForBridge(ev.track, ev.streams);
                }
              });
              return pc;
            };
            WrappedPC.prototype = OrigPC.prototype;
            Object.setPrototypeOf(WrappedPC, OrigPC);
            window.RTCPeerConnection = WrappedPC;
          }

          // Receive bridged PCM from the other slot and inject seamlessly into our masterMixBus
          window.__revoicePushBridgePCM = function(sr, b64) {
            const ctx = ensureContext();
            if (!ctx || !state.bridgeSendGain) return;
            try {
              const bin = atob(b64);
              const bytes = new Uint8Array(bin.length);
              for (let i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i);
              const i16 = new Int16Array(bytes.buffer);
              if (i16.length === 0) return;

              const buf = ctx.createBuffer(1, i16.length, sr || 16000);
              const ch = buf.getChannelData(0);
              for (let j = 0; j < i16.length; j++) {
                ch[j] = i16[j] / 32768.0;
              }
              const src = ctx.createBufferSource();
              src.buffer = buf;
              src.connect(state.bridgeSendGain);

              const now = ctx.currentTime;
              if (state.bridgeNextPlayTime < now || state.bridgeNextPlayTime > now + 0.35) {
                state.bridgeNextPlayTime = now + 0.05;
              }
              src.start(state.bridgeNextPlayTime);
              state.bridgeNextPlayTime += buf.duration;
            } catch (_) {}
          };

          // Hook navigator.mediaDevices.getUserMedia with PER-CALL MediaStreamAudioDestinationNode
          // (Prevents web apps that call track.stop() on mic probe streams from muting the live mix bus)
          if (navigator.mediaDevices && typeof navigator.mediaDevices.getUserMedia === 'function') {
            const origGUM = navigator.mediaDevices.getUserMedia.bind(navigator.mediaDevices);
            navigator.mediaDevices.getUserMedia = async function(constraints) {
              const rawStream = await origGUM(constraints);
              if (!constraints || !constraints.audio) {
                return rawStream;
              }
              try {
                const ctx = ensureContext();
                if (!ctx || !state.masterMixBus) return rawStream;
                if (ctx.state === 'suspended') {
                  ctx.resume().catch(function(){});
                }

                const audioTracks = rawStream.getAudioTracks();
                if (audioTracks.length > 0) {
                  if (state.micSource) {
                    try { state.micSource.disconnect(); } catch (_) {}
                  }
                  const micOnlyStream = new MediaStream([audioTracks[0]]);
                  state.micSource = ctx.createMediaStreamSource(micOnlyStream);
                  state.micSource.connect(state.micGain);
                }

                // Fresh per-call destination so probe track.stop() never kills the live mix bus
                const perCallDest = ctx.createMediaStreamDestination();
                state.masterMixBus.connect(perCallDest);

                const mixedTrack = perCallDest.stream.getAudioTracks()[0];
                if (mixedTrack) {
                  const origStop = mixedTrack.stop.bind(mixedTrack);
                  mixedTrack.stop = function() {
                    try { state.masterMixBus.disconnect(perCallDest); } catch (_) {}
                    origStop();
                  };
                }

                const outStream = new MediaStream();
                if (mixedTrack) outStream.addTrack(mixedTrack);
                rawStream.getVideoTracks().forEach(function(vt) { outStream.addTrack(vt); });

                post({
                  type: 'mixerConnected',
                  slot: SLOT_TAG,
                  host: location.hostname || '',
                  hasVideo: rawStream.getVideoTracks().length > 0
                });
                return outStream;
              } catch (_) {
                return rawStream;
              }
            };
          }

          function b64ToArrayBuffer(b64) {
            const bin = atob(b64);
            const len = bin.length;
            const bytes = new Uint8Array(len);
            for (let i = 0; i < len; i++) bytes[i] = bin.charCodeAt(i);
            return bytes.buffer;
          }

          // BGM Direct Injection (Zero CORS / Zero CSP failures)
          window.__revoiceBeginBGMUpload = function() {
            state.uploadChunks = [];
          };
          window.__revoicePushBGMChunk = function(chunk) {
            state.uploadChunks.push(chunk);
          };
          window.__revoiceCommitAndPlayBGM = async function() {
            const ctx = ensureContext();
            if (!ctx) return;
            const fullB64 = state.uploadChunks.join('');
            state.uploadChunks = [];
            try {
              const ab = b64ToArrayBuffer(fullB64);
              const decoded = await ctx.decodeAudioData(ab);
              state.bgmBuffer = decoded;
              state.bgmOffset = 0;
              startBGMFrom(0);
            } catch (_) {}
          };

          function startBGMFrom(offset) {
            const ctx = ensureContext();
            if (!ctx || !state.bgmBuffer) return;
            if (state.bgmSource) {
              try { state.bgmSource.onended = null; state.bgmSource.stop(); state.bgmSource.disconnect(); } catch (_) {}
              state.bgmSource = null;
            }
            const src = ctx.createBufferSource();
            src.buffer = state.bgmBuffer;
            src.loop = !!state.params.bgmLoop;
            src.connect(state.bgmSendGain);
            src.connect(state.bgmMonitorGain);
            src.onended = function() {
              if (!src.loop && state.bgmSource === src) {
                state.bgmPlaying = false;
                state.bgmOffset = 0;
                post({ type: 'bgmEnded', slot: SLOT_TAG });
              }
            };
            const safeOffset = Math.max(0, Math.min(offset, Math.max(0, state.bgmBuffer.duration - 0.05)));
            src.start(0, safeOffset);
            state.bgmSource = src;
            state.bgmStartedAt = ctx.currentTime - safeOffset;
            state.bgmPlaying = true;
          }

          window.__revoicePauseBGM = function() {
            if (!state.bgmPlaying || !state.ctx) return;
            state.bgmOffset = Math.max(0, state.ctx.currentTime - state.bgmStartedAt);
            if (state.bgmBuffer && state.bgmBuffer.duration > 0) {
              state.bgmOffset = state.bgmOffset % state.bgmBuffer.duration;
            }
            if (state.bgmSource) {
              try { state.bgmSource.onended = null; state.bgmSource.stop(); state.bgmSource.disconnect(); } catch (_) {}
              state.bgmSource = null;
            }
            state.bgmPlaying = false;
          };

          window.__revoiceResumeBGM = function() {
            if (!state.bgmBuffer) return;
            startBGMFrom(state.bgmOffset || 0);
          };

          window.__revoiceStopBGM = function() {
            state.bgmOffset = 0;
            if (state.bgmSource) {
              try { state.bgmSource.onended = null; state.bgmSource.stop(); state.bgmSource.disconnect(); } catch (_) {}
              state.bgmSource = null;
            }
            state.bgmPlaying = false;
          };

          window.__revoicePlayBase64SFX = async function(b64) {
            const ctx = ensureContext();
            if (!ctx) return;
            try {
              const ab = b64ToArrayBuffer(b64);
              const buf = await ctx.decodeAudioData(ab);
              const src = ctx.createBufferSource();
              src.buffer = buf;
              src.connect(state.sfxSendGain);
              src.connect(state.sfxMonitorGain);
              src.start(0);
            } catch (_) {}
          };

          function routeSFX(node) {
            node.connect(state.sfxSendGain);
            node.connect(state.sfxMonitorGain);
          }

          window.__revoicePlaySynthSFX = function(id) {
            const ctx = ensureContext();
            if (!ctx) return;
            const now = ctx.currentTime;

            function tone(freq, start, dur, type, vol) {
              const osc = ctx.createOscillator();
              const g = ctx.createGain();
              osc.type = type || 'sine';
              osc.frequency.setValueAtTime(freq, start);
              g.gain.setValueAtTime(0.0001, start);
              g.gain.exponentialRampToValueAtTime(vol || 0.45, start + 0.015);
              g.gain.exponentialRampToValueAtTime(0.0001, start + dur);
              osc.connect(g);
              routeSFX(g);
              osc.start(start);
              osc.stop(start + dur + 0.02);
            }

            switch (id) {
              case 'chime':
                tone(880, now, 0.25, 'sine', 0.45);
                tone(1174.66, now + 0.16, 0.5, 'sine', 0.48);
                break;
              case 'buzzer':
                tone(145, now, 0.22, 'sawtooth', 0.35);
                tone(135, now + 0.24, 0.32, 'sawtooth', 0.35);
                break;
              case 'fanfare':
                tone(523.25, now, 0.14, 'triangle', 0.42);
                tone(659.25, now + 0.13, 0.14, 'triangle', 0.42);
                tone(783.99, now + 0.26, 0.14, 'triangle', 0.42);
                tone(1046.5, now + 0.40, 0.65, 'triangle', 0.5);
                break;
              case 'bell':
                tone(1567.98, now, 0.85, 'sine', 0.42);
                tone(3135.96, now, 0.45, 'sine', 0.18);
                break;
              case 'horn':
                [440, 554.37, 659.25].forEach(function(f) {
                  tone(f, now, 0.16, 'sawtooth', 0.22);
                  tone(f, now + 0.20, 0.16, 'sawtooth', 0.22);
                  tone(f, now + 0.40, 0.48, 'sawtooth', 0.26);
                });
                break;
              case 'pop': {
                const osc = ctx.createOscillator();
                const g = ctx.createGain();
                osc.type = 'sine';
                osc.frequency.setValueAtTime(320, now);
                osc.frequency.exponentialRampToValueAtTime(920, now + 0.09);
                g.gain.setValueAtTime(0.45, now);
                g.gain.exponentialRampToValueAtTime(0.0001, now + 0.12);
                osc.connect(g);
                routeSFX(g);
                osc.start(now);
                osc.stop(now + 0.14);
                break;
              }
              case 'clap':
              case 'drumroll': {
                const count = id === 'clap' ? 7 : 12;
                const step = id === 'clap' ? 0.11 : 0.075;
                const bufLen = Math.floor(ctx.sampleRate * 0.09);
                const noiseBuf = ctx.createBuffer(1, bufLen, ctx.sampleRate);
                const ch = noiseBuf.getChannelData(0);
                for (let i = 0; i < bufLen; i++) ch[i] = (Math.random() * 2 - 1) * Math.exp(-i / (bufLen * 0.35));
                for (let k = 0; k < count; k++) {
                  const src = ctx.createBufferSource();
                  src.buffer = noiseBuf;
                  const filter = ctx.createBiquadFilter();
                  filter.type = 'bandpass';
                  filter.frequency.value = id === 'clap' ? 1400 : 280;
                  const g = ctx.createGain();
                  g.gain.value = id === 'clap' ? 0.45 : (0.18 + k * 0.03);
                  src.connect(filter);
                  filter.connect(g);
                  routeSFX(g);
                  src.start(now + k * step);
                }
                if (id === 'drumroll') {
                  tone(523.25, now + count * step, 0.45, 'triangle', 0.45);
                }
                break;
              }
            }
          };
        })();
        """
    }
}
