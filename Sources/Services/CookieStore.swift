// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import Foundation
import WebKit

// MARK: - Generic Media Source Classification

enum MediaSourcePlatform: String, Codable, CaseIterable, Identifiable, Sendable {
    case directURL = "HTTP / 直リンク"
    case hls = "HLS (m3u8)"
    case local = "ローカル"
    case other = "Web"

    var id: String { rawValue }

    var iconName: String {
        switch self {
        case .directURL: return "link"
        case .hls: return "dot.radiowaves.left.and.right"
        case .local: return "folder.fill"
        case .other: return "globe"
        }
    }

    var systemImage: String { iconName }

    static func detect(from urlString: String) -> MediaSourcePlatform {
        let lower = urlString.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower.contains(".m3u8") {
            return .hls
        }
        if lower.hasPrefix("file://") || lower.hasPrefix("/") {
            return .local
        }
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            return .directURL
        }
        return .other
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self)) ?? ""
        self = MediaSourcePlatform(rawValue: raw) ?? .other
    }
}

// MARK: - Generic Remote Stream Track Item

struct OnlineTrackItem: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let artist: String
    let channelId: String?
    let channelURL: String?
    let webpageURL: String
    let thumbnailURL: URL?
    let duration: Double
    let platform: MediaSourcePlatform
    let viewCount: Int?
}

// MARK: - Generic Netscape cookies.txt Store (`ReEX/Data/cookies.txt`)

enum CookieStore {
    private static let enabledKey = "reex_cookies_enabled"
    private static let legacyEnabledKey = "reex_cookies_enabled_v1"

    static var fileURL: URL {
        AppPathConfig.shared.fileURL(in: .reexData, fileName: "cookies.txt")
    }

    static var isEnabled: Bool {
        get {
            if UserDefaults.standard.object(forKey: enabledKey) != nil {
                return UserDefaults.standard.bool(forKey: enabledKey)
            }
            if UserDefaults.standard.object(forKey: legacyEnabledKey) != nil {
                let val = UserDefaults.standard.bool(forKey: legacyEnabledKey)
                UserDefaults.standard.set(val, forKey: enabledKey)
                return val
            }
            return hasCookieFile
        }
        set {
            UserDefaults.standard.set(newValue, forKey: enabledKey)
            UserDefaults.standard.removeObject(forKey: legacyEnabledKey)
        }
    }

    static var hasCookieFile: Bool {
        guard FileManager.default.fileExists(atPath: fileURL.path),
              let content = try? String(contentsOf: fileURL, encoding: .utf8) else {
            return false
        }
        return content
            .components(separatedBy: .newlines)
            .contains { line in
                let t = line.trimmingCharacters(in: .whitespaces)
                return !t.isEmpty && !t.hasPrefix("#") && t.contains("\t")
            }
    }

    static func load() -> String {
        (try? String(contentsOf: fileURL, encoding: .utf8)) ?? ""
    }

    static func save(_ content: String) throws {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            delete()
            return
        }
        let normalized: String
        if trimmed.hasPrefix("# Netscape HTTP Cookie File") {
            normalized = trimmed + "\n"
        } else {
            normalized = "# Netscape HTTP Cookie File\n" + trimmed + "\n"
        }
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try normalized.write(to: fileURL, atomically: true, encoding: .utf8)
        isEnabled = true
    }

    static func delete() {
        try? FileManager.default.removeItem(at: fileURL)
    }

    static func cliArguments() -> [String] {
        guard isEnabled && hasCookieFile else { return [] }
        return ["--cookies", fileURL.path]
    }

    /// Merges WKHTTPCookieStore cookies into Netscape `cookies.txt` and returns total saved count.
    @discardableResult
    static func mergeHTTPCookies(_ cookies: [HTTPCookie]) throws -> Int {
        var existingByKey: [String: String] = [:]
        for line in load().components(separatedBy: .newlines) {
            let t = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty, !t.hasPrefix("#") else { continue }
            let cols = t.components(separatedBy: "\t")
            guard cols.count >= 7 else { continue }
            let key = "\(cols[0].lowercased())|\(cols[2])|\(cols[5])"
            existingByKey[key] = t
        }

        for c in cookies {
            let domain = c.domain
            let includeSub = domain.hasPrefix(".") ? "TRUE" : "FALSE"
            let path = c.path.isEmpty ? "/" : c.path
            let secure = c.isSecure ? "TRUE" : "FALSE"
            let expires = Int(c.expiresDate?.timeIntervalSince1970 ?? (Date().timeIntervalSince1970 + 86400 * 180))
            let line = "\(domain)\t\(includeSub)\t\(path)\t\(secure)\t\(expires)\t\(c.name)\t\(c.value)"
            let key = "\(domain.lowercased())|\(path)|\(c.name)"
            existingByKey[key] = line
        }

        let sortedLines = existingByKey.values.sorted()
        let out = "# Netscape HTTP Cookie File\n" + sortedLines.joined(separator: "\n") + "\n"
        try save(out)
        return sortedLines.count
    }

    /// Returns parsed HTTPCookies matching a given host.
    static func httpCookies(forHost host: String) -> [HTTPCookie] {
        guard isEnabled, !host.isEmpty else { return [] }
        let lowerHost = host.lowercased()
        var result: [HTTPCookie] = []
        for line in load().components(separatedBy: .newlines) {
            let t = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty, !t.hasPrefix("#") else { continue }
            let cols = t.components(separatedBy: "\t")
            guard cols.count >= 7 else { continue }
            let domain = cols[0].lowercased()
            let cleanDom = domain.hasPrefix(".") ? String(domain.dropFirst()) : domain
            guard lowerHost == cleanDom || lowerHost.hasSuffix("." + cleanDom) else { continue }

            var props: [HTTPCookiePropertyKey: Any] = [
                .domain: cols[0],
                .path: cols[2],
                .name: cols[5],
                .value: cols[6]
            ]
            if cols[3].uppercased() == "TRUE" {
                props[.secure] = "TRUE"
            }
            if let exp = TimeInterval(cols[4]), exp > 0 {
                props[.expires] = Date(timeIntervalSince1970: exp)
            }
            if let cookie = HTTPCookie(properties: props) {
                result.append(cookie)
            }
        }
        return result
    }

    /// Summarizes saved cookie counts grouped by top domains.
    static func savedDomainCounts(limit: Int = 8) -> [(domain: String, count: Int)] {
        var counts: [String: Int] = [:]
        for line in load().components(separatedBy: .newlines) {
            let t = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty, !t.hasPrefix("#") else { continue }
            let cols = t.components(separatedBy: "\t")
            guard cols.count >= 7 else { continue }
            let dom = cols[0].trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
            if !dom.isEmpty {
                counts[dom, default: 0] += 1
            }
        }
        return counts
            .sorted { $0.value > $1.value }
            .prefix(limit)
            .map { (domain: $0.key, count: $0.value) }
    }
}
