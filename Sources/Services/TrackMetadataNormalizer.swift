// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import Foundation
import SwiftData

/// Result of cleaning & resolving a raw media title/artist into a clean song title & artist name.
struct NormalizedTrackMetadata: Sendable, Equatable {
    enum Source: String, Sendable {
        case importedService = "インポート公式"
        case itunesAPI = "iTunes API"
        case ytMusicAPI = "YT Music"
        case musicBrainzAPI = "MusicBrainz"
        case ruleBased = "自動整形"
        case unchanged = "変更なし"
    }

    let title: String
    let artist: String
    let originalTitle: String
    let source: Source
    let matchedAlbum: String?
    let matchedArtworkURL: URL?

    var didChange: Bool {
        title != originalTitle
    }
}

/// Hybrid track title & artist normalizer combining:
/// 1. Fast offline noise stripping & `Artist - Title` / `Artist「Title」` splitting while preserving meaningful tags
///    (`feat.`, `Remix`, `Live`, `Acoustic`, `cover`, `歌ってみた`, `Instrumental`, `Ver.`).
/// 2. Keyless online official metadata verification via iTunes Search API, YT Music (InnerTube), and MusicBrainz API.
/// 3. Safe physical file renaming under `Documents/ReEX/Media/` so filesystem filenames match song titles.
final class TrackMetadataNormalizer: @unchecked Sendable {
    static let shared = TrackMetadataNormalizer()

    private let session: URLSession

    private init() {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 8
        cfg.timeoutIntervalForResource = 12
        self.session = URLSession(configuration: cfg)
    }

    // Meaningful tags that MUST be preserved (never stripped as noise)
    private static let preservedKeywords = [
        "feat", "ft.", "remix", "live", "acoustic", "cover", "歌ってみた", "弾いてみた",
        "instrumental", "off vocal", "karaoke", "piano", "orchestra", "ver.", "version",
        "edit", "mix", "unplugged", "ballad", "tv size", "short ver", "english ver",
        "japanese ver", "sped up", "slowed", "nightcore", "arrangement", "arrange"
    ]

    // Pure promotional / upload noise inside brackets
    private static let noiseKeywords = [
        "official music video", "official video", "official mv", "official audio",
        "official lyric video", "lyric video", "music video", "full mv", "full ver",
        "公式mv", "公式", "ミュージックビデオ", "プロモーションビデオ", "公式動画",
        "高音質", "高画質", "歌詞付き", "歌詞付", "字幕付き", "字幕", "フル",
        "4k", "8k", "hd", "fhd", "uhd", "1080p", "60fps", "hq", "audio only",
        "visualizer", "visualiser", "pv", "mv", "topic", "provided to youtube",
        "new single", "out now", "premiere", "teaser", "trailer", "shorts"
    ]

    // MARK: - Main Entry Point

    func normalize(
        rawTitle: String,
        rawArtist: String,
        durationSeconds: Double = 0,
        preferredOfficialTitle: String? = nil,
        preferredOfficialArtist: String? = nil,
        useOnlineAPIs: Bool = true
    ) async -> NormalizedTrackMetadata {
        let trimmedRaw = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedRawArtist = cleanArtistName(rawArtist)

        // 0. If caller already has official metadata (e.g. Spotify / Apple Music / Amazon Music import), use it directly!
        if let officialTitle = preferredOfficialTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
           !officialTitle.isEmpty {
            let officialArtist = preferredOfficialArtist?.trimmingCharacters(in: .whitespacesAndNewlines)
            let finalArtist = (officialArtist?.isEmpty == false) ? officialArtist! : trimmedRawArtist
            return NormalizedTrackMetadata(
                title: officialTitle,
                artist: finalArtist.isEmpty ? "Unknown Artist" : finalArtist,
                originalTitle: trimmedRaw.isEmpty ? officialTitle : trimmedRaw,
                source: .importedService,
                matchedAlbum: nil,
                matchedArtworkURL: nil
            )
        }

        // 1. Stage 1: Fast offline rule-based cleanup & Artist/Title splitting
        let ruleResult = ruleBasedClean(rawTitle: trimmedRaw, rawArtist: trimmedRawArtist)
        let isCoverOrVariant = containsVariantMarker(trimmedRaw)

        guard useOnlineAPIs, !ruleResult.title.isEmpty else {
            return NormalizedTrackMetadata(
                title: ruleResult.title.isEmpty ? trimmedRaw : ruleResult.title,
                artist: ruleResult.artist.isEmpty ? "Unknown Artist" : ruleResult.artist,
                originalTitle: trimmedRaw,
                source: (ruleResult.title != trimmedRaw || ruleResult.artist != rawArtist) ? .ruleBased : .unchanged,
                matchedAlbum: nil,
                matchedArtworkURL: nil
            )
        }

        // 2. Stage 2: Online Official API Lookup (iTunes Search API -> YT Music -> MusicBrainz)
        // For cover / utattemita tracks, keep singer name & cover tag intact instead of overwriting with original artist
        if !isCoverOrVariant {
            if let itunes = await queryITunesAPI(title: ruleResult.title, artist: ruleResult.artist, duration: durationSeconds) {
                let preservedTitle = appendMissingImportantTags(from: ruleResult.title, to: itunes.title)
                return NormalizedTrackMetadata(
                    title: preservedTitle,
                    artist: itunes.artist,
                    originalTitle: trimmedRaw,
                    source: .itunesAPI,
                    matchedAlbum: itunes.album,
                    matchedArtworkURL: itunes.artworkURL
                )
            }

            if let ytm = await queryYTMusicAPI(title: ruleResult.title, artist: ruleResult.artist) {
                let preservedTitle = appendMissingImportantTags(from: ruleResult.title, to: ytm.title)
                return NormalizedTrackMetadata(
                    title: preservedTitle,
                    artist: ytm.artist,
                    originalTitle: trimmedRaw,
                    source: .ytMusicAPI,
                    matchedAlbum: nil,
                    matchedArtworkURL: ytm.artworkURL
                )
            }

            if let mb = await queryMusicBrainzAPI(title: ruleResult.title, artist: ruleResult.artist) {
                let preservedTitle = appendMissingImportantTags(from: ruleResult.title, to: mb.title)
                return NormalizedTrackMetadata(
                    title: preservedTitle,
                    artist: mb.artist,
                    originalTitle: trimmedRaw,
                    source: .musicBrainzAPI,
                    matchedAlbum: nil,
                    matchedArtworkURL: nil
                )
            }
        }

        let finalTitle = ruleResult.title.isEmpty ? trimmedRaw : ruleResult.title
        let finalArtist = ruleResult.artist.isEmpty ? (trimmedRawArtist.isEmpty ? "Unknown Artist" : trimmedRawArtist) : ruleResult.artist
        let changed = (finalTitle != trimmedRaw) || (finalArtist != rawArtist)
        return NormalizedTrackMetadata(
            title: finalTitle,
            artist: finalArtist,
            originalTitle: trimmedRaw,
            source: changed ? .ruleBased : .unchanged,
            matchedAlbum: nil,
            matchedArtworkURL: nil
        )
    }

    // MARK: - Stage 1: Offline Rule-Based Cleaner

    func ruleBasedClean(rawTitle: String, rawArtist: String) -> (title: String, artist: String) {
        var working = rawTitle
            .replacingOccurrences(of: "\u{3000}", with: " ")
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        var artist = cleanArtistName(rawArtist)

        // Strip purely noisy bracket groups while preserving meaningful tags (feat., Remix, Live, cover, etc.)
        let bracketPatterns = [
            "【([^】]+)】",
            "\\[([^\\]]+)\\]",
            "\\(([^\\)]+)\\)",
            "（([^）]+)）"
        ]
        for pattern in bracketPatterns {
            working = stripNoiseBrackets(in: working, pattern: pattern)
        }

        // Remove trailing standalone noise tags like "| Official MV", "/ Official Music Video", "- MV"
        let trailingNoiseRegex = "(?i)\\s*(?:[\\|／/\\-–—])\\s*(?:official\\s*(?:music\\s*)?(?:video|mv|audio|lyric\\s*video)|music\\s*video|lyric\\s*video|mv|pv|full\\s*ver\\.?|4k|hd|公式\\s*mv|公式動画|高音質|歌詞付き)\\s*$"
        for _ in 0..<2 {
            working = working.replacingOccurrences(of: trailingNoiseRegex, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }

        // Pattern A: Japanese quotation style: `YOASOBI「アイドル」` or `「アイドル」YOASOBI`
        if let quoteMatch = firstRegexMatch(in: working, pattern: "^([^「『]{1,40})\\s*[「『]([^」』]{1,80})[」』](.*)$") {
            let prefix = quoteMatch[1].trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
            let quoted = quoteMatch[2].trimmingCharacters(in: .whitespacesAndNewlines)
            let suffix = quoteMatch[3].trimmingCharacters(in: .whitespacesAndNewlines)
            if !quoted.isEmpty {
                if !prefix.isEmpty && !isPureNoisePhrase(prefix) && (artist.isEmpty || artist == "Unknown Artist" || isGenericUploader(artist) || artist.lowercased().contains(prefix.lowercased()) || prefix.lowercased().contains(artist.lowercased())) {
                    artist = cleanArtistName(prefix)
                }
                let extraTag = containsPreservedKeyword(suffix) ? " \(suffix)" : ""
                working = (quoted + extraTag).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        } else if let leadingQuote = firstRegexMatch(in: working, pattern: "^[「『]([^」』]{1,80})[」』]\\s*(?:[/／\\-–—]|by)?\\s*(.{1,40})$") {
            let quoted = leadingQuote[1].trimmingCharacters(in: .whitespacesAndNewlines)
            let trailing = leadingQuote[2].trimmingCharacters(in: .whitespacesAndNewlines)
            if !quoted.isEmpty {
                if !trailing.isEmpty && !isPureNoisePhrase(trailing) && !containsPreservedKeyword(trailing) && (artist.isEmpty || artist == "Unknown Artist" || isGenericUploader(artist)) {
                    artist = cleanArtistName(trailing)
                }
                working = quoted
            }
        }

        // Pattern B: `Artist - Song Title` (split on " - ", " – ", " — ")
        if let dashRange = working.range(of: "\\s+[-–—]\\s+", options: .regularExpression) {
            let left = String(working[..<dashRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            let right = String(working[dashRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !left.isEmpty && !right.isEmpty {
                let leftLower = left.lowercased()
                let rightLower = right.lowercased()
                let artistLower = artist.lowercased()

                if !artistLower.isEmpty && artistLower != "unknown artist" && (leftLower.contains(artistLower) || artistLower.contains(leftLower)) {
                    working = right
                } else if !artistLower.isEmpty && artistLower != "unknown artist" && (rightLower.contains(artistLower) || artistLower.contains(rightLower)) {
                    working = left
                } else if left.count <= 36 && !isPureNoisePhrase(left) {
                    if artist.isEmpty || artist == "Unknown Artist" || isGenericUploader(artist) {
                        artist = cleanArtistName(left)
                    }
                    working = right
                }
            }
        }

        // Pattern C: `Song Title / Artist` (common on Japanese YouTube & Niconico)
        if let slashRange = working.range(of: "\\s+[/／]\\s+", options: .regularExpression) {
            let left = String(working[..<slashRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            let right = String(working[slashRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !left.isEmpty && !right.isEmpty {
                let leftLower = left.lowercased()
                let rightLower = right.lowercased()
                let artistLower = artist.lowercased()
                if !artistLower.isEmpty && (rightLower.contains(artistLower) || artistLower.contains(rightLower)) {
                    working = left
                } else if !artistLower.isEmpty && (leftLower.contains(artistLower) || artistLower.contains(leftLower)) {
                    working = right
                } else if right.count <= 30 && !containsPreservedKeyword(right) && !isPureNoisePhrase(right) {
                    // Often English translation or artist name after slash
                    if artist.isEmpty || artist == "Unknown Artist" || isGenericUploader(artist) {
                        artist = cleanArtistName(right)
                        working = left
                    }
                }
            }
        }

        // Strip stray surrounding quotes or trailing punctuation
        working = working
            .trimmingCharacters(in: CharacterSet(charactersIn: " \"'「」『』|-–—/／"))
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if working.isEmpty {
            working = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return (working, artist)
    }

    private func cleanArtistName(_ raw: String) -> String {
        var name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let suffixes = [" - Topic", " - トピック", " Official Channel", " Official", "公式チャンネル", "公式", " VEVO", "VEVO"]
        for s in suffixes {
            if name.lowercased().hasSuffix(s.lowercased()) {
                name = String(name.dropLast(s.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return name
    }

    private func isGenericUploader(_ artist: String) -> Bool {
        let lower = artist.lowercased()
        return lower.isEmpty || lower == "unknown artist" || lower == "unknown" || lower.contains("channel") || lower.contains("official") || lower.contains("music") || lower.contains("tv") || lower.contains("records")
    }

    private func containsPreservedKeyword(_ text: String) -> Bool {
        let lower = text.lowercased()
        return Self.preservedKeywords.contains { lower.contains($0) }
    }

    private func containsVariantMarker(_ text: String) -> Bool {
        let lower = text.lowercased()
        let variants = ["cover", "歌ってみた", "弾いてみた", "remix", "nightcore", "sped up", "slowed", "instrumental", "off vocal", "karaoke", "arrange"]
        return variants.contains { lower.contains($0) }
    }

    private func isPureNoisePhrase(_ text: String) -> Bool {
        let lower = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if lower.isEmpty { return true }
        if containsPreservedKeyword(lower) { return false }
        return Self.noiseKeywords.contains { lower.contains($0) }
    }

    private func stripNoiseBrackets(in text: String, pattern: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return text }
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return text }

        var result = text
        for match in matches.reversed() {
            guard match.numberOfRanges >= 2 else { continue }
            let inner = ns.substring(with: match.range(at: 1))
            if isPureNoisePhrase(inner) {
                if let swiftRange = Range(match.range, in: result) {
                    result.removeSubrange(swiftRange)
                }
            }
        }
        return result.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func appendMissingImportantTags(from source: String, to target: String) -> String {
        let targetLower = target.lowercased()
        let patterns = ["\\(([^\\)]+)\\)", "\\[([^\\]]+)\\]"]
        var out = target
        for pat in patterns {
            guard let regex = try? NSRegularExpression(pattern: pat) else { continue }
            let ns = source as NSString
            for m in regex.matches(in: source, range: NSRange(location: 0, length: ns.length)) where m.numberOfRanges >= 2 {
                let inner = ns.substring(with: m.range(at: 1))
                if containsPreservedKeyword(inner), !targetLower.contains(inner.lowercased()) {
                    out += " (\(inner))"
                }
            }
        }
        return out
    }

    private func firstRegexMatch(in text: String, pattern: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = text as NSString
        guard let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return (0..<match.numberOfRanges).map { idx in
            let r = match.range(at: idx)
            return r.location == NSNotFound ? "" : ns.substring(with: r)
        }
    }

    // MARK: - Stage 2: Free Official Music Metadata APIs

    private struct OfficialTrackHit {
        let title: String
        let artist: String
        let album: String?
        let artworkURL: URL?
        let score: Double
    }

    private func queryITunesAPI(title: String, artist: String, duration: Double) async -> OfficialTrackHit? {
        let query = artist.isEmpty || artist == "Unknown Artist" ? title : "\(title) \(artist)"
        guard let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://itunes.apple.com/search?term=\(encoded)&country=jp&media=music&entity=song&limit=6") else {
            return nil
        }

        do {
            let (data, resp) = try await session.data(from: url)
            guard (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            struct ITunesResponse: Decodable {
                struct Item: Decodable {
                    let trackName: String?
                    let artistName: String?
                    let collectionName: String?
                    let artworkUrl100: String?
                    let trackTimeMillis: Double?
                }
                let results: [Item]
            }
            let decoded = try JSONDecoder().decode(ITunesResponse.self, from: data)
            var best: OfficialTrackHit?
            for item in decoded.results {
                guard let tName = item.trackName?.trimmingCharacters(in: .whitespacesAndNewlines),
                      let aName = item.artistName?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !tName.isEmpty, !aName.isEmpty else { continue }
                let score = matchConfidence(
                    queryTitle: title,
                    queryArtist: artist,
                    queryDuration: duration,
                    candTitle: tName,
                    candArtist: aName,
                    candDuration: (item.trackTimeMillis ?? 0) / 1000.0
                )
                if score >= 0.62, score > (best?.score ?? 0) {
                    let hiResArt = item.artworkUrl100?
                        .replacingOccurrences(of: "100x100bb", with: "600x600bb")
                    best = OfficialTrackHit(
                        title: tName,
                        artist: aName,
                        album: item.collectionName,
                        artworkURL: hiResArt.flatMap(URL.init(string:)),
                        score: score
                    )
                }
            }
            return best
        } catch {
            return nil
        }
    }

    private func queryYTMusicAPI(title: String, artist: String) async -> OfficialTrackHit? {
        let query = artist.isEmpty || artist == "Unknown Artist" ? title : "\(title) \(artist)"
        let hits = await InnerTubeService.shared.searchYTMusic(query: query, limit: 4)
        var best: OfficialTrackHit?
        for item in hits {
            let score = matchConfidence(
                queryTitle: title,
                queryArtist: artist,
                queryDuration: 0,
                candTitle: item.title,
                candArtist: item.artist,
                candDuration: item.durationSeconds
            )
            if score >= 0.68, score > (best?.score ?? 0) {
                best = OfficialTrackHit(
                    title: item.title,
                    artist: item.artist,
                    album: nil,
                    artworkURL: item.thumbnailURL,
                    score: score
                )
            }
        }
        return best
    }

    private func queryMusicBrainzAPI(title: String, artist: String) async -> OfficialTrackHit? {
        let escapedTitle = title.replacingOccurrences(of: "\"", with: "")
        var lucene = "recording:\"\(escapedTitle)\""
        if !artist.isEmpty && artist != "Unknown Artist" {
            let escapedArtist = artist.replacingOccurrences(of: "\"", with: "")
            lucene += " AND artist:\"\(escapedArtist)\""
        }
        guard let encoded = lucene.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://musicbrainz.org/ws/2/recording/?query=\(encoded)&fmt=json&limit=4") else {
            return nil
        }
        var req = URLRequest(url: url)
        req.setValue("ReEX-iOS/1.0.3 (https://github.com/wasabi-wankasu/ReEX-iOS)", forHTTPHeaderField: "User-Agent")

        do {
            let (data, resp) = try await session.data(for: req)
            guard (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            struct MBResponse: Decodable {
                struct ArtistCredit: Decodable { let name: String? }
                struct Recording: Decodable {
                    let title: String?
                    let score: Int?
                    let length: Double?
                    let artistCredit: [ArtistCredit]?
                    enum CodingKeys: String, CodingKey {
                        case title, score, length
                        case artistCredit = "artist-credit"
                    }
                }
                let recordings: [Recording]?
            }
            let decoded = try JSONDecoder().decode(MBResponse.self, from: data)
            var best: OfficialTrackHit?
            for rec in decoded.recordings ?? [] {
                guard let tName = rec.title, (rec.score ?? 0) >= 82 else { continue }
                let aName = rec.artistCredit?.compactMap(\.name).joined(separator: ", ") ?? ""
                guard !aName.isEmpty else { continue }
                let score = matchConfidence(
                    queryTitle: title,
                    queryArtist: artist,
                    queryDuration: 0,
                    candTitle: tName,
                    candArtist: aName,
                    candDuration: (rec.length ?? 0) / 1000.0
                )
                if score >= 0.68, score > (best?.score ?? 0) {
                    best = OfficialTrackHit(title: tName, artist: aName, album: nil, artworkURL: nil, score: score)
                }
            }
            return best
        } catch {
            return nil
        }
    }

    private func matchConfidence(
        queryTitle: String,
        queryArtist: String,
        queryDuration: Double,
        candTitle: String,
        candArtist: String,
        candDuration: Double
    ) -> Double {
        let qt = foldForComparison(queryTitle)
        let ct = foldForComparison(candTitle)
        guard !qt.isEmpty, !ct.isEmpty else { return 0 }

        var titleSim = tokenDiceSimilarity(qt, ct)
        if qt == ct {
            titleSim = 1.0
        } else if qt.contains(ct) || ct.contains(qt) {
            let ratio = Double(min(qt.count, ct.count)) / Double(max(qt.count, ct.count))
            titleSim = max(titleSim, 0.55 + ratio * 0.40)
        }

        var artistSim = 0.55
        let qa = foldForComparison(queryArtist)
        let ca = foldForComparison(candArtist)
        if !qa.isEmpty && qa != "unknownartist" && !ca.isEmpty {
            if qa == ca || qa.contains(ca) || ca.contains(qa) {
                artistSim = 1.0
            } else {
                artistSim = tokenDiceSimilarity(qa, ca)
            }
        }

        var durationBonus = 0.0
        if queryDuration > 20 && candDuration > 20 {
            let diff = abs(queryDuration - candDuration)
            if diff <= 6 { durationBonus = 0.12 }
            else if diff <= 18 { durationBonus = 0.05 }
            else if diff > 60 { durationBonus = -0.18 }
        }

        return max(0, min(1.0, titleSim * 0.68 + artistSim * 0.32 + durationBonus))
    }

    private func foldForComparison(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "ja_JP"))
            .replacingOccurrences(of: "[^\\p{L}\\p{N}]", with: "", options: .regularExpression)
    }

    private func tokenDiceSimilarity(_ a: String, _ b: String) -> Double {
        let aChars = Array(a)
        let bChars = Array(b)
        guard aChars.count >= 2, bChars.count >= 2 else { return a == b ? 1.0 : 0.0 }
        var aBigrams: [String: Int] = [:]
        for i in 0..<(aChars.count - 1) {
            let g = String(aChars[i...i+1])
            aBigrams[g, default: 0] += 1
        }
        var overlap = 0
        for i in 0..<(bChars.count - 1) {
            let g = String(bChars[i...i+1])
            if let cnt = aBigrams[g], cnt > 0 {
                overlap += 1
                aBigrams[g] = cnt - 1
            }
        }
        return (2.0 * Double(overlap)) / Double((aChars.count - 1) + (bChars.count - 1))
    }

    // MARK: - Stage 3: Safe Physical File Rename to Match Song Title

    /// Renames a MediaItem's physical file under `Documents/ReEX/Media/` (preserving its folder prefix & extension)
    /// so the filename matches the track's song title without colliding with existing files.
    @MainActor
    @discardableResult
    static func renamePhysicalFileIfNeeded(for track: MediaItem) -> Bool {
        let fm = FileManager.default
        let currentURL = track.localFileURL
        guard fm.fileExists(atPath: currentURL.path) else { return false }

        let ext = currentURL.pathExtension
        let parentDir = currentURL.deletingLastPathComponent()
        let folderPrefix: String = {
            if let slashIdx = track.localFileName.lastIndex(of: "/") {
                return String(track.localFileName[..<slashIdx])
            }
            return ""
        }()

        let cleanStem = sanitizeSongFileName(track.title, fallback: track.uid)
        var candidateName = ext.isEmpty ? cleanStem : "\(cleanStem).\(ext)"
        if candidateName == currentURL.lastPathComponent {
            return false
        }

        var targetURL = parentDir.appendingPathComponent(candidateName)
        var suffix = 2
        while fm.fileExists(atPath: targetURL.path) && targetURL.standardizedFileURL != currentURL.standardizedFileURL {
            candidateName = ext.isEmpty ? "\(cleanStem) (\(suffix))" : "\(cleanStem) (\(suffix)).\(ext)"
            targetURL = parentDir.appendingPathComponent(candidateName)
            suffix += 1
        }

        do {
            try fm.moveItem(at: currentURL, to: targetURL)
            track.localFileName = folderPrefix.isEmpty ? candidateName : "\(folderPrefix)/\(candidateName)"
            return true
        } catch {
            return false
        }
    }

    static func sanitizeSongFileName(_ title: String, fallback: String) -> String {
        let illegal = CharacterSet(charactersIn: "/:\\?%*|\"<>")
        let cleaned = title
            .components(separatedBy: illegal)
            .joined(separator: " ")
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        let trimmed = String(cleaned.prefix(80)).trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? fallback : trimmed
    }
}
