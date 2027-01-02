// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import Foundation
import WebKit

// MARK: - Multi-Tab Model

@MainActor
final class BrowserTab: Identifiable, ObservableObject {
    let id: UUID
    var webView: WKWebView
    @Published var title: String
    @Published var url: URL?
    @Published var canGoBack: Bool = false
    @Published var canGoForward: Bool = false
    @Published var isLoading: Bool = false
    @Published var estimatedProgress: Double = 0.0
    @Published var isPatchedPageActive: Bool = false
    @Published var isSleeping: Bool = false
    var lastActiveAt: Date = Date()

    init(id: UUID = UUID(), webView: WKWebView, title: String = "新しいタブ", url: URL? = nil) {
        self.id = id
        self.webView = webView
        self.title = title
        self.url = url
        self.lastActiveAt = Date()
    }

    var displayTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        if let host = url?.host, !host.isEmpty { return host }
        return "新しいタブ"
    }
}

// MARK: - Bookmarks & History

struct BookmarkItem: Identifiable, Codable, Equatable {
    let id: UUID
    var title: String
    var url: String
    var createdAt: Date

    init(id: UUID = UUID(), title: String, url: String, createdAt: Date = Date()) {
        self.id = id
        self.title = title
        self.url = url
        self.createdAt = createdAt
    }
}

struct HistoryEntry: Identifiable, Codable, Equatable {
    let id: UUID
    var title: String
    var url: String
    var visitedAt: Date

    init(id: UUID = UUID(), title: String, url: String, visitedAt: Date = Date()) {
        self.id = id
        self.title = title
        self.url = url
        self.visitedAt = visitedAt
    }
}

// MARK: - Weak WKScriptMessageHandler Wrappers

final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var delegate: WKScriptMessageHandler?

    init(delegate: WKScriptMessageHandler) {
        self.delegate = delegate
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        delegate?.userContentController(userContentController, didReceive: message)
    }
}

final class WeakScriptMessageHandlerWithReply: NSObject, WKScriptMessageHandlerWithReply {
    weak var delegate: WKScriptMessageHandlerWithReply?

    init(delegate: WKScriptMessageHandlerWithReply) {
        self.delegate = delegate
    }

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage,
        replyHandler: @escaping (Any?, String?) -> Void
    ) {
        if let delegate = delegate {
            delegate.userContentController(userContentController, didReceive: message, replyHandler: replyHandler)
        } else {
            replyHandler(nil, "Handler deallocated")
        }
    }
}
