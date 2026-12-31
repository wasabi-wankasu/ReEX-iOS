// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import SwiftUI
import UIKit

// MARK: - テーマ & 設定モデル

enum AppTheme: String, CaseIterable, Codable, Identifiable {
    case black, dark, slate, light
    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .black: return "Black"
        case .dark: return "Dark"
        case .slate: return "Slate"
        case .light: return "Light"
        }
    }

    var colorScheme: ColorScheme {
        self == .light ? .light : .dark
    }

    var bg: Color {
        switch self {
        case .black: return .black
        case .dark: return Color(hex: "#0F1117")
        case .slate: return Color(hex: "#16181D")
        case .light: return Color(hex: "#F3F5F8")
        }
    }

    var surface: Color {
        switch self {
        case .black: return Color(hex: "#121216")
        case .dark: return Color(hex: "#181B24")
        case .slate: return Color(hex: "#20242C")
        case .light: return .white
        }
    }

    var surface2: Color {
        switch self {
        case .black: return Color(hex: "#1C1C22")
        case .dark: return Color(hex: "#222633")
        case .slate: return Color(hex: "#2A2F3A")
        case .light: return Color(hex: "#EEF1F6")
        }
    }

    var text: Color {
        self == .light ? Color(hex: "#111827") : Color(hex: "#F5F5F7")
    }

    var muted: Color {
        self == .light ? Color(hex: "#64748B") : Color(hex: "#8E8E98")
    }
}

enum MenuAnimStyle: String, CaseIterable, Codable, Identifiable {
    case slide
    case scroll
    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .slide: return "上下スライド"
        case .scroll: return "左右から巻物"
        }
    }
}

enum PageTurnStyle: String, CaseIterable, Codable, Identifiable {
    case slide
    case curl
    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .slide: return "滑らかスライド"
        case .curl: return "ページカール（紙めくり）"
        }
    }
}

enum ReadingDirection: String, CaseIterable, Codable, Identifiable {
    case rtl
    case ltr
    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .rtl: return "右綴じ（日本漫画）"
        case .ltr: return "左綴じ"
        }
    }
}

enum FetchMode: String, CaseIterable, Codable, Identifiable {
    case direct
    case proxy
    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .direct: return "直接取得（プロキシ不要）"
        case .proxy: return "カスタムプロキシ経由"
        }
    }
}

enum RangePolicy: String, CaseIterable, Codable, Identifiable {
    case always
    case threshold
    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .always: return "常に Range 優先"
        case .threshold: return "しきい値 (MB) で切替"
        }
    }
}

struct AppSettings: Codable, Equatable {
    var theme: AppTheme = .black
    var accentHex: String = "#0A84FF"
    var menuAnim: MenuAnimStyle = .slide
    var pageTurnStyle: PageTurnStyle = .slide
    var pinchZoomEnabled: Bool = true
    var readingDirection: ReadingDirection = .rtl
    var iPadSpreadEnabled: Bool = true
    var spreadFirstPageSingle: Bool = true
    var fetchMode: FetchMode = .direct
    var rangePolicy: RangePolicy = .always
    var thresholdMB: Int = 350
    var apiBaseURL: String = ""

    var accentColor: Color { Color(hex: accentHex) }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        theme = try c.decodeIfPresent(AppTheme.self, forKey: .theme) ?? .black
        accentHex = try c.decodeIfPresent(String.self, forKey: .accentHex) ?? "#0A84FF"
        menuAnim = try c.decodeIfPresent(MenuAnimStyle.self, forKey: .menuAnim) ?? .slide
        pageTurnStyle = try c.decodeIfPresent(PageTurnStyle.self, forKey: .pageTurnStyle) ?? .slide
        pinchZoomEnabled = try c.decodeIfPresent(Bool.self, forKey: .pinchZoomEnabled) ?? true
        readingDirection = try c.decodeIfPresent(ReadingDirection.self, forKey: .readingDirection) ?? .rtl
        iPadSpreadEnabled = try c.decodeIfPresent(Bool.self, forKey: .iPadSpreadEnabled) ?? true
        spreadFirstPageSingle = try c.decodeIfPresent(Bool.self, forKey: .spreadFirstPageSingle) ?? true
        fetchMode = try c.decodeIfPresent(FetchMode.self, forKey: .fetchMode) ?? .direct
        rangePolicy = try c.decodeIfPresent(RangePolicy.self, forKey: .rangePolicy) ?? .always
        thresholdMB = try c.decodeIfPresent(Int.self, forKey: .thresholdMB) ?? 350
        apiBaseURL = try c.decodeIfPresent(String.self, forKey: .apiBaseURL) ?? ""
    }
}

// MARK: - セーブ・本棚・リモートブックマーク

struct SaveRecord: Codable, Identifiable, Equatable {
    var id: String { fileName }
    var fileName: String
    var workKey: String
    var title: String
    var chapterIndex: Int
    var chapterName: String
    var pageIndex: Int
    var updatedAt: Date
}

struct RemoteBookmark: Codable, Identifiable, Equatable {
    var id: String
    var title: String
    var sourceInput: String
    var isJobId: Bool
    var updatedAt: Date
}

struct LibraryWork: Identifiable, Equatable {
    var id: String { url.path }
    var name: String
    var url: URL
    var isDirectory: Bool
    var itemCount: Int
    var totalBytes: Int64
    var modifiedAt: Date
}

// MARK: - チャプター抽象モデル

enum ChapterSource {
    case localZipFile(url: URL)
    case localNestedEntry(containerURL: URL, entry: ZipDirectoryEntry)
    case localImageDirectory(url: URL)
    case remoteNestedEntry(fetchURL: URL, totalSize: Int64, entry: ZipDirectoryEntry)
    case remoteFlatChunk(fetchURL: URL, totalSize: Int64, entries: [ZipDirectoryEntry])
}

struct ChapterItem: Identifiable {
    let id: UUID
    var name: String
    var source: ChapterSource

    init(id: UUID = UUID(), name: String, source: ChapterSource) {
        self.id = id
        self.name = name
        self.source = source
    }
}

struct FileMoveRecord {
    let fromURL: URL
    let toURL: URL
}

struct ChapterSnapshot {
    let chapters: [ChapterItem]
    let currentIndex: Int
    let activeChapterID: UUID?
    let fileMoves: [FileMoveRecord]
}

// MARK: - Color Hex ユーティリティ

extension Color {
    init(hex: String) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&int)
        let r, g, b: UInt64
        switch cleaned.count {
        case 6:
            (r, g, b) = ((int >> 16) & 0xFF, (int >> 8) & 0xFF, int & 0xFF)
        default:
            (r, g, b) = (10, 132, 255)
        }
        self.init(
            .sRGB,
            red: Double(r) / 255.0,
            green: Double(g) / 255.0,
            blue: Double(b) / 255.0,
            opacity: 1.0
        )
    }

    func toHex() -> String {
        let ui = UIColor(self)
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        ui.getRed(&r, green: &g, blue: &b, alpha: &a)
        return String(
            format: "#%02X%02X%02X",
            Int(round(r * 255)),
            Int(round(g * 255)),
            Int(round(b * 255))
        )
    }
}
