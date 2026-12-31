// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import Foundation

// MARK: - Storage & Snapshots

enum StorageArea: String, CaseIterable, Identifiable, Codable {
    case local = "localStorage"
    case session = "sessionStorage"
    var id: String { rawValue }
    var shortLabel: String { self == .local ? "Local" : "Session" }
}

struct StorageEntry: Identifiable, Equatable {
    var id: String { key }
    let key: String
    var value: String
}

struct StorageSnapshot: Identifiable, Codable, Equatable {
    let id: UUID
    var name: String
    var url: String
    var createdAt: Date
    var localStorage: [String: String]
    var sessionStorage: [String: String]

    init(
        id: UUID = UUID(),
        name: String,
        url: String,
        createdAt: Date = Date(),
        localStorage: [String: String],
        sessionStorage: [String: String]
    ) {
        self.id = id
        self.name = name
        self.url = url
        self.createdAt = createdAt
        self.localStorage = localStorage
        self.sessionStorage = sessionStorage
    }
}

struct StorageDiffEvent: Identifiable, Equatable {
    let id = UUID()
    let timestamp: Date
    let area: String
    let action: String
    let key: String
    let oldValue: String?
    let newValue: String?
}

// MARK: - Network Monitor

struct NetworkLogEvent: Identifiable, Equatable {
    let id = UUID()
    let timestamp: Date
    let kind: String
    let method: String
    let url: String
    let status: Int
    let durationMs: Int
    let preview: String
}

// MARK: - Console

struct ConsoleLogEvent: Identifiable, Equatable {
    let id = UUID()
    let timestamp: Date
    let level: String
    let message: String
}

// MARK: - Variable Scanner

struct ScanResultItem: Identifiable, Equatable {
    let id: String
    let source: String
    let path: String
    let valueType: String
    let valuePreview: String
}

// MARK: - Downloaded JS Inspector & Patcher

struct LoadedScriptInfo: Identifiable, Equatable {
    var id: String { url }
    let url: String
    let filename: String
    let isModule: Bool
}

struct ExtractedJSConstant: Identifiable, Equatable {
    let id: String
    let scriptURL: String
    let name: String
    let value: String
    let fullMatch: String
    let contextSnippet: String
    let kind: String // "prop", "var", "assign"
}

struct JSPatchRule: Identifiable, Codable, Equatable {
    let id: UUID
    var host: String
    var scriptFilter: String // filename or "*" for all scripts
    var label: String
    var findText: String
    var replaceText: String
    var isEnabled: Bool

    init(
        id: UUID = UUID(),
        host: String,
        scriptFilter: String,
        label: String,
        findText: String,
        replaceText: String,
        isEnabled: Bool = true
    ) {
        self.id = id
        self.host = host
        self.scriptFilter = scriptFilter
        self.label = label
        self.findText = findText
        self.replaceText = replaceText
        self.isEnabled = isEnabled
    }
}

// MARK: - IndexedDB

struct IDBDatabaseInfo: Identifiable, Equatable {
    var id: String { name }
    let name: String
    let version: Int
    let stores: [String]
}

struct IDBRecordItem: Identifiable, Equatable {
    let id: String
    let keyJSON: String
    let valueJSON: String
}

// MARK: - Cookies

struct CookieItem: Identifiable, Equatable {
    var id: String { "\(domain)|\(path)|\(name)" }
    var name: String
    var value: String
    var domain: String
    var path: String
    var isSecure: Bool
    var isHTTPOnly: Bool
    var expiresDate: Date?
}

// MARK: - Userscripts (.user.js)

struct UserScriptItem: Identifiable, Codable, Equatable {
    let id: UUID
    var name: String
    var descriptionText: String
    var matches: [String]
    var runAt: String // "document-start" or "document-end"
    var code: String
    var isEnabled: Bool

    init(
        id: UUID = UUID(),
        name: String,
        descriptionText: String = "",
        matches: [String] = ["*://*/*"],
        runAt: String = "document-end",
        code: String,
        isEnabled: Bool = true
    ) {
        self.id = id
        self.name = name
        self.descriptionText = descriptionText
        self.matches = matches
        self.runAt = runAt
        self.code = code
        self.isEnabled = isEnabled
    }
}

// MARK: - Random & Modes & Profiles

enum RandomMode: String, CaseIterable, Identifiable {
    case normal = "通常"
    case fixed = "固定値"
    case range = "範囲指定"
    case bias = "運気カーブ"
    case sequence = "シーケンス"

    var id: String { rawValue }

    var jsKey: String {
        switch self {
        case .normal: return "normal"
        case .fixed: return "fixed"
        case .range: return "range"
        case .bias: return "bias"
        case .sequence: return "sequence"
        }
    }
}

struct RandomLogEntry: Identifiable, Equatable {
    let id = UUID()
    let index: Int
    let api: String
    let value: String
}

enum UserAgentMode: String, CaseIterable, Identifiable {
    case mobile = "モバイル (Safari)"
    case desktop = "PC (macOS Safari)"
    var id: String { rawValue }

    var customUserAgent: String? {
        switch self {
        case .mobile:
            return nil
        case .desktop:
            return "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.6 Safari/605.1.15"
        }
    }
}

enum BrowserProfile: String, CaseIterable, Identifiable {
    case defaultProfile = "メイン"
    case slot2 = "サブ 1"
    case slot3 = "サブ 2"
    case ephemeral = "シークレット"

    var id: String { rawValue }

    var storeIdentifier: UUID? {
        switch self {
        case .defaultProfile, .ephemeral:
            return nil
        case .slot2:
            return UUID(uuidString: "11111111-2222-3333-4444-555555555502")
        case .slot3:
            return UUID(uuidString: "11111111-2222-3333-4444-555555555503")
        }
    }
}

enum RevolverToolKind {
    case apiWatcher
    case debugTools
    case userscripts
}

enum ToolboxTab: String, CaseIterable, Identifiable {
    case storage = "Storage"
    case cookieIDB = "Cookie/IDB"
    case scanner = "変数/JS"
    case jsPatch = "JSパッチ"
    case modes = "乱数/モード"
    case scriptsNet = "Script/通信"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .storage: return "internaldrive"
        case .cookieIDB: return "tray.full"
        case .scanner: return "magnifyingglass.circle"
        case .jsPatch: return "doc.text.magnifyingglass"
        case .modes: return "dice"
        case .scriptsNet: return "terminal"
        }
    }
}
