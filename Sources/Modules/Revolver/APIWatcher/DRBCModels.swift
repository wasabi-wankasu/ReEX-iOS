// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import Foundation

// MARK: - Mode & Rule Enums

enum DRBCMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case rules = "rules"
    case redirect = "redirect"

    var id: String { rawValue }
    var label: String {
        switch self {
        case .rules: return "ルール"
        case .redirect: return "リダイレクト"
        }
    }
}

enum DRBCRuleType: String, CaseIterable, Identifiable, Codable, Sendable {
    case endsWith = "endsWith"
    case includes = "includes"
    case startsWith = "startsWith"
    case domain = "domain"
    case regex = "regex"

    var id: String { rawValue }
    var label: String {
        switch self {
        case .endsWith: return "末尾"
        case .includes: return "部分"
        case .startsWith: return "前方"
        case .domain: return "ドメイン"
        case .regex: return "正規表現"
        }
    }
}

enum DRBCRuleSource: String, CaseIterable, Identifiable, Codable, Sendable {
    case all = "all"
    case response = "response"
    case request = "request"

    var id: String { rawValue }
    var label: String {
        switch self {
        case .all: return "全URL"
        case .response: return "レスポンス"
        case .request: return "通信URL"
        }
    }
}

enum DRBCExportFormat: String, CaseIterable, Identifiable, Sendable {
    case plain = "URLのみ"
    case numbered = "番号付き"
    case withTime = "日時＋URL"
    case json = "JSON"

    var id: String { rawValue }
}

// MARK: - Core Data Models

struct DRBCRule: Identifiable, Codable, Equatable, Sendable {
    var id: String
    var type: DRBCRuleType
    var value: String
    var source: DRBCRuleSource
    var enabled: Bool

    init(
        id: String = "r_\(UUID().uuidString.prefix(8))",
        type: DRBCRuleType = .endsWith,
        value: String,
        source: DRBCRuleSource = .all,
        enabled: Bool = true
    ) {
        self.id = id
        self.type = type
        self.value = value
        self.source = source
        self.enabled = enabled
    }

    var label: String { "\(type.label):\(value)" }

    static let defaults: [DRBCRule] = []
}

struct DRBCLinkEntry: Identifiable, Codable, Equatable, Sendable {
    var id: String { url }
    let url: String
    let blockedAt: Double // ms timestamp for compatibility with original JS JSON
    let kind: String
    let matchedRule: String
}

struct DRBCNetLog: Identifiable, Equatable, Sendable {
    let id = UUID()
    let kind: String
    let url: String
    let method: String
    let status: String
    let blocked: Bool
    let extractedUrls: [String]
    let timestamp: Date
}

struct DRBCConfig: Codable, Equatable, Sendable {
    var mode: DRBCMode = .rules
    var domains: [String] = []
    var rules: [DRBCRule] = DRBCRule.defaults
    var excludes: [String] = []
    var blockEnabled: Bool = true
    var autoCaptureEnabled: Bool = true
    var filterOnlyMatched: Bool = true
}

struct DRBCLinksStore: Codable, Equatable, Sendable {
    var redirect: [DRBCLinkEntry] = []
    var rules: [DRBCLinkEntry] = []
}

struct DRBCPortableConfig: Codable, Sendable {
    var domains: [String]?
    var rules: [DRBCRule]?
    var excludes: [String]?
}
