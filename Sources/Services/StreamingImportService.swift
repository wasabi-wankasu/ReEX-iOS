// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import Foundation
import WebKit

/// Single track entry parsed from an external music link (Spotify / Apple Music / Amazon Music / text list)
/// and optionally matched to a playable/downloadable YT Music or YouTube source.
struct ImportedExternalTrack: Identifiable, Hashable {
    let id: String = UUID().uuidString
    let officialTitle: String
    let officialArtist: String
    let albumName: String?
    let artworkURL: URL?
    var matchedSource: OnlineTrackItem?
    var isSelected: Bool = true
    var matchStatus: String = "未照合"
}

struct ExternalPlaylistImportResult {
    let serviceName: String
    let playlistTitle: String
    let tracks: [ImportedExternalTrack]
}

/// 2-stage external music metadata importer:
/// 1. Fast HTTP oEmbed / OpenGraph / JSON-LD extraction for public Spotify / Apple Music / Amazon Music URLs.
/// 2. Lightweight headless `WKWebView` DOM fallback when dynamic JS pages hide track lists from raw HTML.
/// Matches tracks to YT Music first (falling back to YouTube) while preserving official titles & artists.
@MainActor
final class StreamingImportService: NSObject, ObservableObject {
    static let shared = StreamingImportService()

    @Published var isExtracting = false
    @Published var isMatching = false
    @Published var statusText = ""
    @Published var progress: Double = 0

    private var activeWebView: WKWebView?
    private var webContinuation: CheckedContinuation<[[String: String]], Never>?
    private var webTimeoutTask: Task<Void, Never>?

    static func isExternalMusicServiceURL(_ text: String) -> Bool {
        let lower = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard lower.hasPrefix("http://") || lower.hasPrefix("https://") else { return false }
        return lower.contains("open.spotify.com")
            || lower.contains("spotify.link")
            || lower.contains("music.apple.com")
            || lower.contains("music.amazon.")
            || lower.contains("music.line.me")
    }

    static func detectServiceName(for urlString: String) -> String {
        let lower = urlString.lowercased()
        if lower.contains("spotify") { return "Spotify" }
        if lower.contains("music.apple.com") { return "Apple Music" }
        if lower.contains("music.amazon") { return "Amazon Music" }
        if lower.contains("music.line.me") { return "LINE MUSIC" }
        return "外部音楽サービス"
    }

    // MARK: - Stage 1 & 2: Extract Track List from URL

    func extractTracks(from urlString: String) async -> ExternalPlaylistImportResult {
        isExtracting = true
        statusText = "公開メタデータを取得中..."
        defer { isExtracting = false }

        let cleaned = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        let serviceName = Self.detectServiceName(for: cleaned)
        guard let url = URL(string: cleaned) else {
            return ExternalPlaylistImportResult(serviceName: serviceName, playlistTitle: serviceName, tracks: [])
        }

        // Stage 1A: Fast HTTP HTML + JSON-LD + OpenGraph parsing
        var playlistTitle = serviceName
        var tracks: [ImportedExternalTrack] = []

        if let (html, finalURL) = await fetchHTML(url: url) {
            let parsed = parseHTMLMetadata(html: html, url: finalURL, serviceName: serviceName)
            if !parsed.playlistTitle.isEmpty { playlistTitle = parsed.playlistTitle }
            tracks = parsed.tracks
        }

        // Stage 1B: Spotify oEmbed fallback for single track/album titles
        if tracks.isEmpty && cleaned.lowercased().contains("spotify") {
            if let oembed = await fetchSpotifyOEmbed(urlString: cleaned) {
                playlistTitle = oembed.title
                let split = TrackMetadataNormalizer.shared.ruleBasedClean(rawTitle: oembed.title, rawArtist: oembed.artist)
                tracks = [
                    ImportedExternalTrack(
                        officialTitle: split.title,
                        officialArtist: split.artist,
                        albumName: nil,
                        artworkURL: oembed.artworkURL
                    )
                ]
            }
        }

        // Stage 2: Headless WKWebView DOM fallback for JS-rendered playlists (especially Amazon Music / Spotify web)
        let looksLikeList = cleaned.lowercased().contains("playlist")
            || cleaned.lowercased().contains("album")
            || cleaned.lowercased().contains("user-playlists")
            || tracks.isEmpty
        if looksLikeList && tracks.count <= 1 {
            statusText = "動的ページから曲リストを解析中 (WebView)..."
            let domItems = await extractViaHeadlessWebView(url: url)
            if !domItems.isEmpty {
                var domTracks: [ImportedExternalTrack] = []
                var seen = Set<String>()
                for item in domItems {
                    let t = (item["title"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    let a = (item["artist"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    let pl = (item["playlistTitle"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    if !pl.isEmpty && playlistTitle == serviceName {
                        playlistTitle = pl
                    }
                    guard !t.isEmpty else { continue }
                    let key = "\(t.lowercased())|\(a.lowercased())"
                    if seen.insert(key).inserted {
                        domTracks.append(ImportedExternalTrack(
                            officialTitle: t,
                            officialArtist: a.isEmpty ? "Unknown Artist" : a,
                            albumName: nil,
                            artworkURL: (item["art"] ?? "").isEmpty ? nil : URL(string: item["art"]!)
                        ))
                    }
                }
                if domTracks.count > tracks.count {
                    tracks = domTracks
                }
            }
        }

        statusText = tracks.isEmpty
            ? "曲リストを自動抽出できませんでした（テキスト貼付も利用できます）"
            : "\(tracks.count) 曲を抽出しました"
        return ExternalPlaylistImportResult(serviceName: serviceName, playlistTitle: playlistTitle, tracks: tracks)
    }

    // MARK: - Parse Plain Text List (`Song - Artist` per line)

    func parseTextTrackList(_ text: String, playlistTitle: String = "インポートプレイリスト") -> ExternalPlaylistImportResult {
        let lines = text
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        var tracks: [ImportedExternalTrack] = []
        for raw in lines {
            // Strip leading numbering like "1. " or "01) "
            let line = raw.replacingOccurrences(of: "^\\d+[\\.\\)\\s]+", with: "", options: .regularExpression)
            if let range = line.range(of: "\\s+[-–—/／]\\s+", options: .regularExpression) {
                let left = String(line[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                let right = String(line[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !left.isEmpty && !right.isEmpty {
                    tracks.append(ImportedExternalTrack(
                        officialTitle: left,
                        officialArtist: right,
                        albumName: nil,
                        artworkURL: nil
                    ))
                    continue
                }
            }
            tracks.append(ImportedExternalTrack(
                officialTitle: line,
                officialArtist: "",
                albumName: nil,
                artworkURL: nil
            ))
        }
        return ExternalPlaylistImportResult(
            serviceName: "テキストインポート",
            playlistTitle: playlistTitle.isEmpty ? "インポートプレイリスト" : playlistTitle,
            tracks: tracks
        )
    }

    // MARK: - Auto-Match Tracks on YT Music (fallback YouTube)

    func matchTracksToPlayableSources(_ tracks: [ImportedExternalTrack]) async -> [ImportedExternalTrack] {
        isMatching = true
        progress = 0
        defer { isMatching = false }

        var updated = tracks
        let total = max(updated.count, 1)
        for idx in updated.indices {
            let item = updated[idx]
            statusText = "音源を自動照合中 (\(idx + 1)/\(updated.count)): \(item.officialTitle)"
            progress = Double(idx + 1) / Double(total)

            let query = item.officialArtist.isEmpty || item.officialArtist == "Unknown Artist"
                ? item.officialTitle
                : "\(item.officialTitle) \(item.officialArtist)"

            // Prefer YT Music first
            let ytmHits = await InnerTubeService.shared.searchYTMusic(query: query, limit: 3)
            if let hit = ytmHits.first {
                updated[idx].matchedSource = OnlineTrackItem(
                    id: hit.videoId,
                    title: hit.title,
                    artist: hit.artist,
                    channelId: hit.channelId,
                    channelURL: hit.channelId.map { "https://www.youtube.com/channel/\($0)" },
                    webpageURL: "https://music.youtube.com/watch?v=\(hit.videoId)",
                    thumbnailURL: item.artworkURL ?? hit.thumbnailURL,
                    duration: hit.durationSeconds,
                    platform: .other,
                    viewCount: nil
                )
                updated[idx].matchStatus = "YT Music 一致"
                continue
            }

            // Fallback to YouTube
            let ytHits = await InnerTubeService.shared.searchYouTube(query: query, limit: 3)
            if let hit = ytHits.first {
                updated[idx].matchedSource = OnlineTrackItem(
                    id: hit.videoId,
                    title: hit.title,
                    artist: hit.artist,
                    channelId: hit.channelId,
                    channelURL: hit.channelId.map { "https://www.youtube.com/channel/\($0)" },
                    webpageURL: "https://www.youtube.com/watch?v=\(hit.videoId)",
                    thumbnailURL: item.artworkURL ?? hit.thumbnailURL,
                    duration: hit.durationSeconds,
                    platform: .other,
                    viewCount: nil
                )
                updated[idx].matchStatus = "YouTube 一致"
            } else {
                updated[idx].matchStatus = "候補なし"
                updated[idx].isSelected = false
            }
        }
        statusText = "照合完了 (\(updated.filter { $0.matchedSource != nil }.count)/\(updated.count) 曲一致)"
        return updated
    }

    // MARK: - Stage 1 HTML / JSON-LD / OG Helpers

    private func fetchHTML(url: URL) async -> (String, URL)? {
        var req = URLRequest(url: url)
        req.timeoutInterval = 10
        req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 18_1 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.1 Mobile/15E148 Safari/604.1", forHTTPHeaderField: "User-Agent")
        req.setValue("ja-JP,ja;q=0.9,en;q=0.8", forHTTPHeaderField: "Accept-Language")
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            let finalURL = resp.url ?? url
            guard let html = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
                return nil
            }
            return (html, finalURL)
        } catch {
            return nil
        }
    }

    private func fetchSpotifyOEmbed(urlString: String) async -> (title: String, artist: String, artworkURL: URL?)? {
        guard let enc = urlString.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://open.spotify.com/oembed?url=\(enc)") else { return nil }
        do {
            let (data, resp) = try await URLSession.shared.data(from: url)
            guard (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            struct OEmbed: Decodable {
                let title: String?
                let author_name: String?
                let thumbnail_url: String?
            }
            let obj = try JSONDecoder().decode(OEmbed.self, from: data)
            guard let title = obj.title, !title.isEmpty else { return nil }
            return (title, obj.author_name ?? "", obj.thumbnail_url.flatMap(URL.init(string:)))
        } catch {
            return nil
        }
    }

    private func parseHTMLMetadata(html: String, url: URL, serviceName: String) -> (playlistTitle: String, tracks: [ImportedExternalTrack]) {
        var playlistTitle = extractMetaContent(html: html, property: "og:title")
            ?? extractTitleTag(html: html)
            ?? serviceName
        playlistTitle = decodeHTMLEntities(playlistTitle)
            .replacingOccurrences(of: " - song and lyrics by ", with: " - ")
            .replacingOccurrences(of: " | Spotify", with: "")
            .replacingOccurrences(of: " - Apple Music", with: "")
            .replacingOccurrences(of: " on Apple Music", with: "")
            .replacingOccurrences(of: " on Amazon Music", with: "")
            .replacingOccurrences(of: " - Amazon Music", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let ogImage = extractMetaContent(html: html, property: "og:image").flatMap(URL.init(string:))
        var tracks: [ImportedExternalTrack] = []
        var seen = Set<String>()

        // 1. Parse <script type="application/ld+json"> blocks (Apple Music albums/playlists, MusicRecording, MusicPlaylist)
        let ldRegex = try? NSRegularExpression(pattern: "<script[^>]*type=[\"']application/ld\\+json[\"'][^>]*>([\\s\\S]*?)</script>", options: .caseInsensitive)
        if let ldRegex {
            let ns = html as NSString
            for m in ldRegex.matches(in: html, range: NSRange(location: 0, length: ns.length)) where m.numberOfRanges >= 2 {
                let jsonStr = ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
                if let data = jsonStr.data(using: .utf8),
                   let obj = try? JSONSerialization.jsonObject(with: data) {
                    collectJSONLDTracks(from: obj, fallbackArt: ogImage, playlistTitle: &playlistTitle, out: &tracks, seen: &seen)
                }
            }
        }

        // 2. Fallback to OpenGraph single-track metadata (works for Spotify/Apple/Amazon single track URLs)
        if tracks.isEmpty {
            let ogDesc = decodeHTMLEntities(extractMetaContent(html: html, property: "og:description") ?? "")
            if !playlistTitle.isEmpty && playlistTitle != serviceName {
                var artist = ""
                // Spotify og:description: "Song · Artist · Year" or "Listen to X on Spotify. Artist · Song · 2024"
                let parts = ogDesc.components(separatedBy: "·").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                if parts.count >= 2 {
                    let cand = parts[0].lowercased().contains("listen") || parts[0].lowercased().contains("song") || parts[0].contains("曲")
                        ? parts[1]
                        : parts[0]
                    artist = cand
                }
                if artist.isEmpty, let byRange = playlistTitle.range(of: " by ", options: .caseInsensitive) {
                    artist = String(playlistTitle[byRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                    playlistTitle = String(playlistTitle[..<byRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                }
                tracks.append(ImportedExternalTrack(
                    officialTitle: playlistTitle,
                    officialArtist: artist.isEmpty ? "Unknown Artist" : artist,
                    albumName: nil,
                    artworkURL: ogImage
                ))
            }
        }

        return (playlistTitle, tracks)
    }

    private func collectJSONLDTracks(
        from node: Any,
        fallbackArt: URL?,
        playlistTitle: inout String,
        out: inout [ImportedExternalTrack],
        seen: inout Set<String>
    ) {
        if let dict = node as? [String: Any] {
            let typeStr = (dict["@type"] as? String ?? "").lowercased()
            if (typeStr.contains("playlist") || typeStr.contains("album")),
               let name = dict["name"] as? String, !name.isEmpty {
                playlistTitle = decodeHTMLEntities(name)
            }
            if typeStr.contains("musicrecording"), let name = dict["name"] as? String, !name.isEmpty {
                let title = decodeHTMLEntities(name)
                var artist = ""
                if let byArtist = dict["byArtist"] as? [String: Any], let aName = byArtist["name"] as? String {
                    artist = decodeHTMLEntities(aName)
                } else if let arr = dict["byArtist"] as? [[String: Any]] {
                    artist = arr.compactMap { $0["name"] as? String }.map(decodeHTMLEntities).joined(separator: ", ")
                } else if let aStr = dict["byArtist"] as? String {
                    artist = decodeHTMLEntities(aStr)
                }
                let album = (dict["inAlbum"] as? [String: Any])?["name"] as? String
                let key = "\(title.lowercased())|\(artist.lowercased())"
                if seen.insert(key).inserted {
                    out.append(ImportedExternalTrack(
                        officialTitle: title,
                        officialArtist: artist.isEmpty ? "Unknown Artist" : artist,
                        albumName: album.map(decodeHTMLEntities),
                        artworkURL: fallbackArt
                    ))
                }
            }
            for val in dict.values {
                collectJSONLDTracks(from: val, fallbackArt: fallbackArt, playlistTitle: &playlistTitle, out: &out, seen: &seen)
            }
        } else if let arr = node as? [Any] {
            for val in arr {
                collectJSONLDTracks(from: val, fallbackArt: fallbackArt, playlistTitle: &playlistTitle, out: &out, seen: &seen)
            }
        }
    }

    private func extractMetaContent(html: String, property: String) -> String? {
        let escaped = NSRegularExpression.escapedPattern(for: property)
        let patterns = [
            "<meta[^>]+(?:property|name)=[\"']\(escaped)[\"'][^>]+content=[\"']([^\"']+)[\"']",
            "<meta[^>]+content=[\"']([^\"']+)[\"'][^>]+(?:property|name)=[\"']\(escaped)[\"']"
        ]
        for pat in patterns {
            if let regex = try? NSRegularExpression(pattern: pat, options: .caseInsensitive) {
                let ns = html as NSString
                if let m = regex.firstMatch(in: html, range: NSRange(location: 0, length: ns.length)), m.numberOfRanges >= 2 {
                    return ns.substring(with: m.range(at: 1))
                }
            }
        }
        return nil
    }

    private func extractTitleTag(html: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: "<title[^>]*>([\\s\\S]*?)</title>", options: .caseInsensitive) else { return nil }
        let ns = html as NSString
        guard let m = regex.firstMatch(in: html, range: NSRange(location: 0, length: ns.length)), m.numberOfRanges >= 2 else { return nil }
        return ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func decodeHTMLEntities(_ s: String) -> String {
        s.replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
    }

    // MARK: - Stage 2: Headless WKWebView Fallback for Dynamic JS Pages

    private func extractViaHeadlessWebView(url: URL) async -> [[String: String]] {
        cleanupWebView()
        return await withCheckedContinuation { cont in
            self.webContinuation = cont
            let config = WKWebViewConfiguration()
            config.websiteDataStore = .default()
            let wv = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: config)
            wv.navigationDelegate = self
            wv.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_1 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.1 Mobile/15E148 Safari/604.1"
            self.activeWebView = wv
            wv.load(URLRequest(url: url))

            self.webTimeoutTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 12_000_000_000)
                await self?.finishWebViewWithCurrentDOM()
            }
        }
    }

    private func finishWebViewWithCurrentDOM() async {
        guard let cont = webContinuation else { return }
        guard let wv = activeWebView else {
            webContinuation = nil
            cont.resume(returning: [])
            return
        }

        let js = """
        (function(){
          var out = [];
          var seen = {};
          var plTitle = (document.querySelector('h1') && document.querySelector('h1').textContent) || document.title || '';
          plTitle = plTitle.trim();

          function push(t, a, art) {
            t = (t || '').trim();
            a = (a || '').trim();
            if (!t || t.length > 140) return;
            var key = t.toLowerCase() + '|' + a.toLowerCase();
            if (seen[key]) return;
            seen[key] = 1;
            out.push({ title: t, artist: a, art: art || '', playlistTitle: plTitle });
          }

          // 1. Spotify web track rows
          document.querySelectorAll('[data-testid="tracklist-row"], [data-testid="track-row"]').forEach(function(row){
            var tEl = row.querySelector('a[href*="/track/"], [dir="auto"]');
            var aEls = row.querySelectorAll('a[href*="/artist/"]');
            var artists = Array.from(aEls).map(function(e){ return (e.textContent||'').trim(); }).filter(Boolean).join(', ');
            var img = row.querySelector('img');
            push(tEl ? tEl.textContent : '', artists, img ? img.src : '');
          });

          // 2. Amazon Music web custom elements & rows
          document.querySelectorAll('music-image-row, music-text-row, [class*="trackRow"], [class*="TrackRow"]').forEach(function(row){
            var t = row.getAttribute('primary-text') || (row.querySelector('.col1, [class*="title"], a[href*="/tracks/"]') && row.querySelector('.col1, [class*="title"], a[href*="/tracks/"]').textContent) || '';
            var a = row.getAttribute('secondary-text-1') || (row.querySelector('.col2, [class*="artist"], a[href*="/artists/"]') && row.querySelector('.col2, [class*="artist"], a[href*="/artists/"]').textContent) || '';
            var art = row.getAttribute('image-src') || '';
            push(t, a, art);
          });

          // 3. Apple Music web song rows
          document.querySelectorAll('.songs-list-row, [data-testid="track-list-item"]').forEach(function(row){
            var tEl = row.querySelector('.songs-list-row__song-name, [data-testid="track-title"]');
            var aEl = row.querySelector('.songs-list-row__by-line, [data-testid="track-column-secondary"]');
            push(tEl ? tEl.textContent : '', aEl ? aEl.textContent : '', '');
          });

          return out.slice(0, 120);
        })();
        """

        let items: [[String: String]] = await withCheckedContinuation { evalCont in
            wv.evaluateJavaScript(js) { res, _ in
                evalCont.resume(returning: (res as? [[String: String]]) ?? [])
            }
        }
        webContinuation = nil
        cleanupWebView()
        cont.resume(returning: items)
    }

    private func cleanupWebView() {
        webTimeoutTask?.cancel()
        webTimeoutTask = nil
        activeWebView?.stopLoading()
        activeWebView?.navigationDelegate = nil
        activeWebView = nil
    }
}

extension StreamingImportService: WKNavigationDelegate {
    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor [weak self] in
            // Allow JS SPA frameworks (Spotify / Amazon Music) ~2.8s to render track rows
            try? await Task.sleep(nanoseconds: 2_800_000_000)
            await self?.finishWebViewWithCurrentDOM()
        }
    }

    nonisolated func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        Task { @MainActor [weak self] in
            await self?.finishWebViewWithCurrentDOM()
        }
    }
}
