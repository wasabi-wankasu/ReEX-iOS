// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import SwiftUI
import WebKit

private final class WeakCookieScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var delegate: WKScriptMessageHandler?
    init(delegate: WKScriptMessageHandler) { self.delegate = delegate }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        delegate?.userContentController(userContentController, didReceive: message)
    }
}

@MainActor
final class BrowserController: NSObject, ObservableObject, WKNavigationDelegate, WKScriptMessageHandler {
    @Published var currentURLString: String = "https://example.com"
    @Published var pageTitle: String = "Web ログイン"
    @Published var isLoading: Bool = false
    @Published var canGoBack: Bool = false
    @Published var canGoForward: Bool = false
    @Published var statusToast: String?

    let webView: WKWebView

    override init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.allowsInlineMediaPlayback = true
        let contentController = WKUserContentController()
        let passkeyScript = WKUserScript(
            source: RevolverPasskeyManager.injectedScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false
        )
        contentController.addUserScript(passkeyScript)
        config.userContentController = contentController
        self.webView = WKWebView(frame: .zero, configuration: config)
        super.init()
        contentController.add(WeakCookieScriptMessageHandler(delegate: self), name: RevolverPasskeyManager.handlerName)
        self.webView.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"
        self.webView.navigationDelegate = self
        self.webView.allowsBackForwardNavigationGestures = true
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        if message.name == RevolverPasskeyManager.handlerName {
            RevolverPasskeyManager.shared.handleBridgeMessage(message.body, webView: message.webView ?? webView)
        }
    }

    func load(urlString: String) {
        var trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if !trimmed.contains("://") {
            trimmed = "https://" + trimmed
        }
        guard let url = URL(string: trimmed) else { return }
        currentURLString = url.absoluteString
        webView.load(URLRequest(url: url))
    }

    func goBack() { webView.goBack() }
    func goForward() { webView.goForward() }
    func reload() { webView.reload() }

    /// Extracts all cookies from WKWebView's cookie store and saves them to `ReEX/Data/cookies.txt`.
    func extractAndSaveCookies() async -> Int {
        let cookies = await withCheckedContinuation { continuation in
            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { list in
                continuation.resume(returning: list)
            }
        }
        do {
            let total = try CookieStore.mergeHTTPCookies(cookies)
            statusToast = "Cookie を保存しました（合計 \(total) 件）"
            return total
        } catch {
            statusToast = "Cookie 保存エラー: \(error.localizedDescription)"
            return 0
        }
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        isLoading = true
        updateNavState()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isLoading = false
        updateNavState()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        isLoading = false
        updateNavState()
    }

    private func updateNavState() {
        currentURLString = webView.url?.absoluteString ?? currentURLString
        pageTitle = webView.title ?? "Web ログイン"
        canGoBack = webView.canGoBack
        canGoForward = webView.canGoForward
    }
}

private struct CookieBrowserWebViewContainer: UIViewRepresentable {
    let webView: WKWebView
    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

struct CookieBrowserView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var controller = BrowserController()
    @State private var addressBarText: String = ""

    var initialURL: String = ""
    var onSendURLToDownload: ((String) -> Void)? = nil

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // Address bar
                HStack(spacing: 8) {
                    TextField("任意の URL を入力 (https://...)", text: $addressBarText)
                        .font(.caption)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.go)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(ReEXTheme.background)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .onSubmit {
                            controller.load(urlString: addressBarText)
                        }

                    if controller.isLoading {
                        ProgressView().scaleEffect(0.8)
                    } else {
                        Button {
                            controller.reload()
                        } label: {
                            Image(systemName: "arrow.clockwise")
                                .foregroundStyle(ReEXTheme.accent)
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(ReEXTheme.surface)

                if let toast = controller.statusToast {
                    Text(toast)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(ReEXTheme.accent)
                }

                CookieBrowserWebViewContainer(webView: controller.webView)
                    .ignoresSafeArea(edges: .bottom)

                // Bottom action toolbar
                HStack(spacing: 14) {
                    Button { controller.goBack() } label: {
                        Image(systemName: "chevron.left")
                    }
                    .disabled(!controller.canGoBack)

                    Button { controller.goForward() } label: {
                        Image(systemName: "chevron.right")
                    }
                    .disabled(!controller.canGoForward)

                    Button {
                        if let url = URL(string: controller.currentURLString) {
                            RevolverPasskeyManager.shared.openInSafariPasskeySheet(url: url)
                        }
                    } label: {
                        Image(systemName: "person.badge.key.fill")
                            .font(.subheadline)
                            .foregroundStyle(ReEXTheme.accent)
                    }

                    Spacer()

                    Button {
                        Task {
                            _ = await controller.extractAndSaveCookies()
                        }
                    } label: {
                        Label("Cookie 保存", systemImage: "key.fill")
                            .font(.caption.weight(.bold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(ReEXTheme.surfaceElevated)
                            .foregroundStyle(ReEXTheme.accent)
                            .clipShape(Capsule())
                    }

                    if let onSend = onSendURLToDownload {
                        Button {
                            Task {
                                _ = await controller.extractAndSaveCookies()
                                onSend(controller.currentURLString)
                                dismiss()
                            }
                        } label: {
                            Label("このURLを送信", systemImage: "arrow.down.circle.fill")
                                .font(.caption.weight(.bold))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(ReEXTheme.accentGradient)
                                .foregroundStyle(.white)
                                .clipShape(Capsule())
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(ReEXTheme.surface)
            }
            .navigationTitle("Web ログイン & Cookie")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("閉じる") { dismiss() }
                }
            }
            .onAppear {
                if !initialURL.isEmpty {
                    addressBarText = initialURL
                    controller.load(urlString: initialURL)
                }
            }
            .onChange(of: controller.currentURLString) { _, newURL in
                addressBarText = newURL
            }
        }
    }
}
