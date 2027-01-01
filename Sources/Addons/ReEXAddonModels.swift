// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import Foundation
import Security

// MARK: - Generic Add-on Pack Schema (.reexpack)

enum ReEXAddonKind: String, Codable, CaseIterable, Sendable {
    case routeExtractor
    case galleryCollector
    case remoteMediaHub
    case remoteArchiveHub

    var displayLabel: String {
        switch self {
        case .routeExtractor: return "Re:volver ルート抽出ルーター"
        case .galleryCollector: return "Re:volver ギャラリーコレクター"
        case .remoteMediaHub: return "Re:watch リモート動画ハブ"
        case .remoteArchiveHub: return "Re:ZIP リモートアーカイブハブ"
        }
    }

    var targetModuleLabel: String {
        switch self {
        case .routeExtractor, .galleryCollector: return "Re:volver"
        case .remoteMediaHub: return "Re:watch"
        case .remoteArchiveHub: return "Re:ZIP"
        }
    }
}

struct ReEXAddonBundle: Codable, Sendable {
    var bundleVersion: Int = 1
    var bundleName: String?
    var addons: [ReEXAddonManifest]
}

struct ReEXAddonManifest: Identifiable, Codable, Equatable, Sendable {
    var id: String
    var name: String
    var subtitle: String
    var version: String
    var kind: ReEXAddonKind
    var iconName: String
    var accentHex: UInt32
    var enabledByDefault: Bool

    var routeExtractor: RouteExtractorAddonConfig?
    var galleryCollector: GalleryCollectorAddonConfig?
    var remoteMediaHub: RemoteMediaHubAddonConfig?
    var remoteArchiveHub: RemoteArchiveHubAddonConfig?

    init(
        id: String,
        name: String,
        subtitle: String = "",
        version: String = "1.0.0",
        kind: ReEXAddonKind,
        iconName: String = "puzzlepiece.extension.fill",
        accentHex: UInt32 = 0x38BDF8,
        enabledByDefault: Bool = true,
        routeExtractor: RouteExtractorAddonConfig? = nil,
        galleryCollector: GalleryCollectorAddonConfig? = nil,
        remoteMediaHub: RemoteMediaHubAddonConfig? = nil,
        remoteArchiveHub: RemoteArchiveHubAddonConfig? = nil
    ) {
        self.id = id
        self.name = name
        self.subtitle = subtitle
        self.version = version
        self.kind = kind
        self.iconName = iconName
        self.accentHex = accentHex
        self.enabledByDefault = enabledByDefault
        self.routeExtractor = routeExtractor
        self.galleryCollector = galleryCollector
        self.remoteMediaHub = remoteMediaHub
        self.remoteArchiveHub = remoteArchiveHub
    }
}

// MARK: - 1. Generic Route Extractor Config (Re:volver)

struct RouteExtractorRuleConfig: Identifiable, Codable, Equatable, Sendable {
    var id: String = UUID().uuidString
    var label: String
    var pattern: String
    var isEnabled: Bool = true
}

struct RouteExtractorPresetConfig: Identifiable, Codable, Equatable, Sendable {
    var id: String
    var name: String
    var mode: String
    var extraParams: [String: String]
}

struct RouteExtractorAddonConfig: Codable, Equatable, Sendable {
    var activationRules: [RouteExtractorRuleConfig]
    var bootstrapPath: String
    var sendJobsPath: String
    var jobsURLField: String
    var jobsModeField: String
    var authHeaderName: String
    var authHeaderPrefix: String
    var cardSelector: String
    var linkSelector: String
    var titleSelector: String
    var thumbSelector: String
    var likesSelector: String
    var nextPageSelector: String
    var defaultPresets: [RouteExtractorPresetConfig]
    var baseURLPlaceholder: String
}

// MARK: - 2. Generic Gallery Collector Config (Re:volver)

struct GalleryRankingModeConfig: Identifiable, Codable, Equatable, Sendable {
    var id: String
    var title: String
    var queryValue: String
}

struct GalleryCollectorAddonConfig: Codable, Equatable, Sendable {
    var hostPatterns: [String]
    var refererURL: String
    var itemIDRegex: String
    var creatorIDRegex: String
    var itemDetailURLTemplate: String
    var itemPagesURLTemplate: String
    var animationMetaURLTemplate: String
    var creatorProfileURLTemplate: String
    var rankingURLTemplate: String
    var rankingModes: [GalleryRankingModeConfig]
    var saveSubfolder: String
    var maxConcurrentPages: Int
    var maxConcurrentWorks: Int
    var maxThumbnailCacheCount: Int
    var customHeaders: [String: String]
}

// MARK: - 3. Generic Remote Media Hub Config (Re:watch)

struct RemoteMediaHubAddonConfig: Codable, Equatable, Sendable {
    var displayTitle: String
    var baseURLPlaceholder: String
    var healthPath: String
    var codeLinkPath: String
    var authMePath: String
    var adminLoginPath: String
    var adminRefreshPath: String
    var ssoTicketPath: String
    var jobsListPath: String
    var jobDetailPathTemplate: String
}

// MARK: - 4. Generic Remote Archive Hub Config (Re:ZIP)

struct RemoteArchiveHubAddonConfig: Codable, Equatable, Sendable {
    var displayTitle: String
    var baseURLPlaceholder: String
    var healthPath: String
    var codeLinkPath: String
    var authMePath: String
    var adminLoginPath: String
    var adminRefreshPath: String
    var filesListPath: String
    var watchUpdatesPath: String
    var overviewPath: String
    var jobsListPath: String
    var jobDetailPathTemplate: String
}

// MARK: - Installed Addon Record & Local Credentials (Never stored in .reexpack)

struct InstalledReEXAddon: Identifiable, Codable, Equatable, Sendable {
    var id: String { manifest.id }
    var manifest: ReEXAddonManifest
    var isEnabled: Bool
    var installedAt: Date
    var sourceFileName: String
}

struct ReEXAddonCredentials: Codable, Equatable, Sendable {
    var baseURL: String = ""
    var apiToken: String = ""
    var userToken: String = ""
    var adminToken: String = ""
    var adminUsername: String = ""
    var adminPassword: String = ""
    var defaultPassword: String = ""
}

/// Stores sensitive per-addon endpoint URLs and tokens strictly on-device (Keychain + local non-exported fallback)
/// so `.reexpack` manifests never need to embed secrets.
enum ReEXAddonCredentialsStore {
    private static let service = "org.reex.ios.addon.credentials"

    static func load(addonID: String) -> ReEXAddonCredentials {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: addonID,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecSuccess,
           let data = result as? Data,
           let decoded = try? JSONDecoder().decode(ReEXAddonCredentials.self, from: data) {
            return decoded
        }
        return ReEXAddonCredentials()
    }

    static func save(_ creds: ReEXAddonCredentials, addonID: String) {
        guard let data = try? JSONEncoder().encode(creds) else { return }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: addonID
        ]
        SecItemDelete(query as CFDictionary)
        var addQuery = query
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(addQuery as CFDictionary, nil)
    }

    static func delete(addonID: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: addonID
        ]
        SecItemDelete(query as CFDictionary)
    }
}
