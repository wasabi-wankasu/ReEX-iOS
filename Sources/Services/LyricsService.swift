// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import Foundation

struct LyricLine: Identifiable, Hashable {
    let id = UUID()
    let time: Double?
    let text: String
}

struct LRCLIBCandidate: Identifiable, Hashable {
    let id: Int
    let trackName: String
    let artistName: String
    let albumName: String
    let duration: Double
    let syncedLyrics: String?
    let plainLyrics: String?

    var hasSynced: Bool {
        guard let s = syncedLyrics else { return false }
        return !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var bestLyricsText: String {
        if let s = syncedLyrics, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return s
        }
        return plainLyrics ?? ""
    }

    func durationDiff(from target: Double) -> Double? {
        guard target > 5, duration > 5 else { return nil }
        return abs(duration - target)
    }
}

final class LyricsService {
    static let shared = LyricsService()
    private init() {}

    /// Strips artist/channel prefixes, MV/Official/feat tags, hashtags, and bracket noise
    /// so LRCLIB queries target the pure track title. Falls back to `searchHint` if needed.
    func cleanTrackTitle(rawTitle: String, artist: String, searchHint: String = "") -> String {
        var s = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)

        // Strip common video hashtags (#歌ってみた etc.)
        s = s.replacingOccurrences(of: #"#\S+"#, with: " ", options: .regularExpression)

        // Strip bracketed metadata tags: 【...】, [...], 『...』 when containing noise, (...) with MV/Official/feat/cover
        let bracketPatterns = [
            #"【[^】]*】"#,
            #"\[[^\]]*\]"#,
            #"\((?i:official|mv|music video|lyric|audio|live|hd|4k|pv|full|ver\.?|version|feat\.?|ft\.?|cover|covered|short|tv size|size|prod\.?|remix|inst|off vocal|歌ってみた|弾いてみた)[^)]*\)"#,
            #"（[^）]*(?:公式|MV|PV|歌詞|フル|歌ってみた|カバー|feat|ver|ライブ|音源)[^）]*）"#,
            #"(?i)\b(official music video|official video|official audio|lyric video|music video|full ver\.?|mv|pv)\b"#,
            #"(?i)\b(feat\.?|ft\.?)\s+[^-/|]+"#,
            #"(歌ってみた|弾いてみた|踊ってみた|公式MV|オリジナル曲|ボカロオリジナル)"#
        ]
        for p in bracketPatterns {
            s = s.replacingOccurrences(of: p, with: " ", options: .regularExpression)
        }

        // Remove known artist/channel name prefix or suffix separated by " - ", " / ", " | ", "：", "「...」"
        let cleanArtist = cleanArtistName(artist)
        if !cleanArtist.isEmpty && cleanArtist.count >= 2 {
            let escaped = NSRegularExpression.escapedPattern(for: cleanArtist)
            let artistPatterns = [
                "(?i)^\\s*\(escaped)\\s*[-–—/|：:]+\\s*",
                "(?i)\\s*[-–—/|：:]+\\s*\(escaped)\\s*$",
                "(?i)^\\s*\(escaped)\\s*「([^」]+)」"
            ]
            for (idx, p) in artistPatterns.enumerated() {
                if idx == 2 {
                    if let regex = try? NSRegularExpression(pattern: p),
                       let m = regex.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
                       m.numberOfRanges >= 2,
                       let r = Range(m.range(at: 1), in: s) {
                        s = String(s[r])
                    }
                } else {
                    s = s.replacingOccurrences(of: p, with: "", options: .regularExpression)
                }
            }
        }

        // If still has "Artist - Track" format, take the right side if it looks like a real title
        let separators = [" - ", " – ", " — ", " / ", " | "]
        for sep in separators {
            if let range = s.range(of: sep) {
                let left = String(s[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                let right = String(s[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !right.isEmpty && right.count >= 2 && !left.isEmpty {
                    // Prefer the side that isn't equal to the artist
                    if !cleanArtist.isEmpty && right.localizedCaseInsensitiveContains(cleanArtist) {
                        s = left
                    } else {
                        s = right
                    }
                    break
                }
            }
        }

        // Unwrap Japanese quotes if the entire remaining title is inside 「...」 or 『...』
        let trimmedQuotes = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if (trimmedQuotes.hasPrefix("「") && trimmedQuotes.hasSuffix("」")) ||
           (trimmedQuotes.hasPrefix("『") && trimmedQuotes.hasSuffix("』")) {
            s = String(trimmedQuotes.dropFirst().dropLast())
        }

        s = s.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "-–—/|:")))

        if s.isEmpty || s.count < 2 {
            let hint = searchHint.trimmingCharacters(in: .whitespacesAndNewlines)
            if !hint.isEmpty { return hint }
            return rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return s
    }

    func cleanArtistName(_ artist: String) -> String {
        var a = artist
            .replacingOccurrences(of: " - Topic", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: " - トピック", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: "Official", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: "VEVO", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: "Channel", with: "", options: .caseInsensitive)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let generic = ["unknown", "release", "ローカルファイル"]
        if generic.contains(a.lowercased()) {
            a = ""
        }
        return a
    }

    /// Searches LRCLIB and returns multiple candidates ranked by duration closeness and synced lyrics availability.
    func searchCandidates(query: String, artist: String = "", duration: Double = 0) async -> [LRCLIBCandidate] {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedArtist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedQuery.isEmpty else { return [] }

        var urls: [URL] = []
        // 1. Structured track_name + artist_name query (highest precision on LRCLIB)
        if !trimmedArtist.isEmpty {
            var comps = URLComponents(string: "https://lrclib.net/api/search")
            comps?.queryItems = [
                URLQueryItem(name: "track_name", value: trimmedQuery),
                URLQueryItem(name: "artist_name", value: trimmedArtist)
            ]
            if let u = comps?.url { urls.append(u) }
        }
        // 2. General q= query with track + artist
        if !trimmedArtist.isEmpty {
            var comps = URLComponents(string: "https://lrclib.net/api/search")
            comps?.queryItems = [URLQueryItem(name: "q", value: "\(trimmedQuery) \(trimmedArtist)")]
            if let u = comps?.url { urls.append(u) }
        }
        // 3. Pure track title q= query
        do {
            var comps = URLComponents(string: "https://lrclib.net/api/search")
            comps?.queryItems = [URLQueryItem(name: "q", value: trimmedQuery)]
            if let u = comps?.url { urls.append(u) }
        }

        var seenIDs = Set<Int>()
        var collected: [LRCLIBCandidate] = []

        for url in urls {
            var req = URLRequest(url: url)
            req.timeoutInterval = 8
            req.setValue("ReEX-iOS/1.0 (https://github.com/wasabi-wankasu/ReEX-iOS)", forHTTPHeaderField: "User-Agent")

            do {
                let (data, resp) = try await URLSession.shared.data(for: req)
                guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else { continue }
                guard let list = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { continue }

                for item in list {
                    let id = item["id"] as? Int ?? Int.random(in: 100_000...9_999_999)
                    guard !seenIDs.contains(id) else { continue }
                    let synced = item["syncedLyrics"] as? String
                    let plain = item["plainLyrics"] as? String
                    let hasAny = !(synced?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
                        || !(plain?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
                    guard hasAny else { continue }
                    seenIDs.insert(id)

                    let cand = LRCLIBCandidate(
                        id: id,
                        trackName: (item["trackName"] as? String) ?? (item["name"] as? String) ?? trimmedQuery,
                        artistName: (item["artistName"] as? String) ?? "",
                        albumName: (item["albumName"] as? String) ?? "",
                        duration: (item["duration"] as? Double) ?? 0,
                        syncedLyrics: synced,
                        plainLyrics: plain
                    )
                    collected.append(cand)
                }

                // If we already found a strong duration-matched synced result, stop extra network calls
                if collected.contains(where: { $0.hasSynced && ($0.durationDiff(from: duration) ?? 99) <= 3.0 }) {
                    break
                }
            } catch {
                continue
            }
        }

        return collected.sorted { a, b in
            let diffA = a.durationDiff(from: duration) ?? 999
            let diffB = b.durationDiff(from: duration) ?? 999
            let closeA = diffA <= 4.0
            let closeB = diffB <= 4.0
            if closeA != closeB { return closeA }
            if a.hasSynced != b.hasSynced { return a.hasSynced }
            return diffA < diffB
        }
    }

    /// Automatic best-match lyrics fetch using cleaned title, artist, and optional search hint.
    func fetchLyrics(title: String, artist: String, duration: Double, searchHint: String = "") async -> String? {
        let cleanTitle = cleanTrackTitle(rawTitle: title, artist: artist, searchHint: searchHint)
        let cleanArtist = cleanArtistName(artist)

        var candidates = await searchCandidates(query: cleanTitle, artist: cleanArtist, duration: duration)
        if candidates.isEmpty, !searchHint.isEmpty, searchHint != cleanTitle {
            candidates = await searchCandidates(query: searchHint, artist: cleanArtist, duration: duration)
        }
        return candidates.first?.bestLyricsText
    }

    /// Parses LRC `[mm:ss.xx] line` or plain multi-line text into displayable LyricLines.
    func parse(_ raw: String) -> [LyricLine] {
        let pattern = #"^\[(\d{1,2}):(\d{2})(?:\.(\d{1,3}))?\]\s*(.*)$"#
        let regex = try? NSRegularExpression(pattern: pattern)

        var lines: [LyricLine] = []
        for row in raw.components(separatedBy: .newlines) {
            let trimmed = row.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }

            if let regex,
               let match = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
               match.numberOfRanges >= 5,
               let minRange = Range(match.range(at: 1), in: trimmed),
               let secRange = Range(match.range(at: 2), in: trimmed),
               let textRange = Range(match.range(at: 4), in: trimmed) {
                let mins = Double(trimmed[minRange]) ?? 0
                let secs = Double(trimmed[secRange]) ?? 0
                var frac: Double = 0
                if let fracRange = Range(match.range(at: 3), in: trimmed) {
                    let fracStr = String(trimmed[fracRange])
                    if fracStr.count == 2 {
                        frac = (Double(fracStr) ?? 0) / 100.0
                    } else if fracStr.count == 3 {
                        frac = (Double(fracStr) ?? 0) / 1000.0
                    } else {
                        frac = (Double(fracStr) ?? 0) / 10.0
                    }
                }
                let text = String(trimmed[textRange]).trimmingCharacters(in: .whitespaces)
                if !text.isEmpty {
                    lines.append(LyricLine(time: mins * 60 + secs + frac, text: text))
                }
            } else if !trimmed.hasPrefix("[") {
                lines.append(LyricLine(time: nil, text: trimmed))
            }
        }
        return lines
    }
}
