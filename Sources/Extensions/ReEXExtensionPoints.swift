// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import Foundation
import Combine
import SwiftUI
import WebKit

// MARK: - Media Stream Resolver Extension Point

/// Represents a resolved direct media stream returned by a custom resolver plugin.
struct ReEXResolvedMediaStream: Sendable {
    let url: URL
    let headers: [String: String]
    let cookies: [HTTPCookie]
    let suggestedTitle: String?
    let suggestedFileName: String?
    let isHLS: Bool

    init(
        url: URL,
        headers: [String: String] = [:],
        cookies: [HTTPCookie] = [],
        suggestedTitle: String? = nil,
        suggestedFileName: String? = nil,
        isHLS: Bool = false
    ) {
        self.url = url
        self.headers = headers
        self.cookies = cookies
        self.suggestedTitle = suggestedTitle
        self.suggestedFileName = suggestedFileName
        self.isHLS = isHLS
    }
}

/// Optional metadata returned by a media resolver plugin.
struct ReEXResolvedMediaMetadata: Sendable {
    let title: String
    let artist: String
    let durationSeconds: Double
    let thumbnailURL: URL?
}

/// Protocol for pluggable URL stream resolvers (used by Re:EX downloads and Re:watch streaming).
protocol ReEXMediaResolverPlugin: AnyObject, Sendable {
    var id: String { get }
    var displayName: String { get }
    func canHandle(url: URL) -> Bool
    func resolveStream(for url: URL, preferVideo: Bool) async throws -> ReEXResolvedMediaStream?
    func fetchMetadata(for url: URL) async -> ReEXResolvedMediaMetadata?
}

extension ReEXMediaResolverPlugin {
    func fetchMetadata(for url: URL) async -> ReEXResolvedMediaMetadata? { nil }
}

// MARK: - Remote Catalog Provider Extension Point

/// Target module where an external catalog/provider button should appear.
enum ReEXCatalogTarget: String, Hashable, Sendable {
    case rewatch
    case rezip
    case reexLibrary
}

/// Protocol for plugging external media or archive catalog views into Re:watch, Re:ZIP, or Re:EX.
@MainActor
protocol ReEXCatalogProviderPlugin: AnyObject {
    var id: String { get }
    var title: String { get }
    var iconName: String { get }
    var accentHex: UInt32 { get }
    var target: ReEXCatalogTarget { get }
    func makeView(onWillStartPlayback: (() -> Void)?) -> AnyView
}

// MARK: - Browser Extension Point (Re:volver)

/// Protocol for plugging additional user scripts, message handlers, and overlays into Re:volver.
@MainActor
protocol ReEXBrowserExtensionPlugin: AnyObject {
    var id: String { get }
    var displayName: String { get }
    var userScripts: [WKUserScript] { get }
    var scriptMessageHandlerNames: [String] { get }
    func handleScriptMessage(name: String, body: Any, webView: WKWebView)
    func shouldBlockNavigation(url: URL) -> Bool
    func webViewDidFinishNavigation(_ webView: WKWebView, url: URL)
    func makeFloatingOverlay(webView: WKWebView) -> AnyView?
    func makeSettingsSheet() -> AnyView?
}

extension ReEXBrowserExtensionPlugin {
    var userScripts: [WKUserScript] { [] }
    var scriptMessageHandlerNames: [String] { [] }
    func handleScriptMessage(name: String, body: Any, webView: WKWebView) {}
    func shouldBlockNavigation(url: URL) -> Bool { false }
    func webViewDidFinishNavigation(_ webView: WKWebView, url: URL) {}
    func makeFloatingOverlay(webView: WKWebView) -> AnyView? { nil }
    func makeSettingsSheet() -> AnyView? { nil }
}

// MARK: - Optional Out-of-Tree Bootstrap Hook

/// Drop-in extensions placed outside the core tree (e.g. `Sources/Extensions/Custom/`) can declare:
/// `@objc(ReEXCustomExtensionBootstrap) final class CustomExtensionBootstrap: NSObject, ReEXExtensionBootstrapper`
/// and register any plugins in `registerAll()` without modifying core source files.
@MainActor
protocol ReEXExtensionBootstrapper: AnyObject {
    static func registerAll()
}

// MARK: - Central Extension Registry

@MainActor
final class ReEXExtensionRegistry: ObservableObject {
    static let shared = ReEXExtensionRegistry()

    @Published private(set) var mediaResolvers: [any ReEXMediaResolverPlugin] = []
    @Published private(set) var catalogProviders: [any ReEXCatalogProviderPlugin] = []
    @Published private(set) var browserExtensions: [any ReEXBrowserExtensionPlugin] = []

    private var didBootstrap = false

    private init() {}

    /// Invoked once at app launch to load any optional out-of-tree extension bootstrapper compiled into the binary.
    func loadOptionalExtensionsIfPresent() {
        guard !didBootstrap else { return }
        didBootstrap = true
        if let cls = NSClassFromString("ReEXCustomExtensionBootstrap") as? ReEXExtensionBootstrapper.Type {
            cls.registerAll()
        }
    }

    func register(mediaResolver: any ReEXMediaResolverPlugin) {
        mediaResolvers.removeAll { $0.id == mediaResolver.id }
        mediaResolvers.append(mediaResolver)
    }

    func unregister(mediaResolverID: String) {
        mediaResolvers.removeAll { $0.id == mediaResolverID }
    }

    func register(catalogProvider: any ReEXCatalogProviderPlugin) {
        catalogProviders.removeAll { $0.id == catalogProvider.id }
        catalogProviders.append(catalogProvider)
    }

    func unregister(catalogProviderID: String) {
        catalogProviders.removeAll { $0.id == catalogProviderID }
    }

    func register(browserExtension: any ReEXBrowserExtensionPlugin) {
        browserExtensions.removeAll { $0.id == browserExtension.id }
        browserExtensions.append(browserExtension)
    }

    func unregister(browserExtensionID: String) {
        browserExtensions.removeAll { $0.id == browserExtensionID }
    }

    func register(appModule: any ReEXIntegratedAppModule) {
        AppHubManager.shared.register(appModule)
    }

    func catalogProviders(for target: ReEXCatalogTarget) -> [any ReEXCatalogProviderPlugin] {
        catalogProviders.filter { $0.target == target }
    }

    func resolveStream(for url: URL, preferVideo: Bool) async -> ReEXResolvedMediaStream? {
        for resolver in mediaResolvers where resolver.canHandle(url: url) {
            if let stream = try? await resolver.resolveStream(for: url, preferVideo: preferVideo) {
                return stream
            }
        }
        return nil
    }

    func fetchMetadata(for url: URL) async -> ReEXResolvedMediaMetadata? {
        for resolver in mediaResolvers where resolver.canHandle(url: url) {
            if let meta = await resolver.fetchMetadata(for: url) {
                return meta
            }
        }
        return nil
    }
}
