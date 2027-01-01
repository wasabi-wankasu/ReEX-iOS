// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import Foundation

/// Clean open-source InnerTube (YT Music / YouTube) + Niconico public snapshot search client.
final class InnerTubeService: @unchecked Sendable {
    static let shared = InnerTubeService()

    struct TrackHit: Sendable {
        let videoId: String
        let title: String
        let artist: String
        let channelId: String?
        let durationSeconds: Double
        let thumbnailURL: URL?
        let isMusic: Bool
    }

    private let session: URLSession

    private init() {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 10
        cfg.timeoutIntervalForResource = 16
        self.session = URLSession(configuration: cfg)
    }

    // MARK: - YT Music Search (WEB_REMIX)

    func searchYTMusic(query: String, limit: Int = 20) async -> [TrackHit] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let url = URL(string: "https://music.youtube.com/youtubei/v1/search?prettyPrint=false") else {
            return []
        }

        let payload: [String: Any] = [
            "context": [
                "client": [
                    "clientName": "WEB_REMIX",
                    "clientVersion": "1.20241201.01.00",
                    "hl": "ja",
                    "gl": "JP"
                ]
            ],
            "query": trimmed,
            "params": "EgWKAQIIAWoMEAMQBBAJEAoQBRAV" // Songs filter
        ]

        guard let json = await postJSON(url: url, payload: payload, referer: "https://music.youtube.com/") else {
            return await searchYouTube(query: trimmed, limit: limit)
        }

        var results: [TrackHit] = []
        var seen = Set<String>()
        extractMusicItems(from: json, into: &results, seen: &seen, limit: limit)

        if results.isEmpty {
            // Retry without song-only filter (handles albums/videos/vocaloid titles)
            var broadPayload = payload
            broadPayload.removeValue(forKey: "params")
            if let broadJSON = await postJSON(url: url, payload: broadPayload, referer: "https://music.youtube.com/") {
                extractMusicItems(from: broadJSON, into: &results, seen: &seen, limit: limit)
            }
        }
        return results
    }

    // MARK: - YouTube Search (WEB)

    func searchYouTube(query: String, limit: Int = 20) async -> [TrackHit] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let url = URL(string: "https://www.youtube.com/youtubei/v1/search?prettyPrint=false") else {
            return []
        }

        let payload: [String: Any] = [
            "context": [
                "client": [
                    "clientName": "WEB",
                    "clientVersion": "2.20241201.01.00",
                    "hl": "ja",
                    "gl": "JP"
                ]
            ],
            "query": trimmed
        ]

        guard let json = await postJSON(url: url, payload: payload, referer: "https://www.youtube.com/") else {
            return []
        }

        var results: [TrackHit] = []
        var seen = Set<String>()
        extractVideoRenderers(from: json, into: &results, seen: &seen, limit: limit)
        return results
    }

    // MARK: - Artist / Channel Tracks

    func fetchChannelTracks(channelId: String?, artistName: String, limit: Int = 25) async -> [OnlineTrackItem] {
        // Prefer YT Music browse if channelId looks like UC..., fallback to YT Music artist query
        if let cid = channelId, cid.hasPrefix("UC"),
           let url = URL(string: "https://www.youtube.com/youtubei/v1/browse?prettyPrint=false") {
            let payload: [String: Any] = [
                "context": [
                    "client": [
                        "clientName": "WEB",
                        "clientVersion": "2.20241201.01.00",
                        "hl": "ja",
                        "gl": "JP"
                    ]
                ],
                "browseId": cid,
                "params": "EgZ2aWRlb3PyBgQKAjoA" // Videos tab
            ]
            if let json = await postJSON(url: url, payload: payload, referer: "https://www.youtube.com/") {
                var hits: [TrackHit] = []
                var seen = Set<String>()
                extractVideoRenderers(from: json, into: &hits, seen: &seen, limit: limit)
                if !hits.isEmpty {
                    return hits.map { hit in
                        OnlineTrackItem(
                            id: hit.videoId,
                            title: hit.title,
                            artist: hit.artist.isEmpty ? artistName : hit.artist,
                            channelId: hit.channelId ?? cid,
                            channelURL: "https://www.youtube.com/channel/\(cid)",
                            webpageURL: "https://www.youtube.com/watch?v=\(hit.videoId)",
                            thumbnailURL: hit.thumbnailURL,
                            duration: hit.durationSeconds,
                            platform: .other,
                            viewCount: nil
                        )
                    }
                }
            }
        }

        let musicHits = await searchYTMusic(query: artistName, limit: limit)
        return musicHits.map { hit in
            OnlineTrackItem(
                id: hit.videoId,
                title: hit.title,
                artist: hit.artist.isEmpty ? artistName : hit.artist,
                channelId: hit.channelId ?? channelId,
                channelURL: (hit.channelId ?? channelId).map { "https://www.youtube.com/channel/\($0)" },
                webpageURL: "https://music.youtube.com/watch?v=\(hit.videoId)",
                thumbnailURL: hit.thumbnailURL,
                duration: hit.durationSeconds,
                platform: .other,
                viewCount: nil
            )
        }
    }

    // MARK: - Niconico Public Snapshot Search API v2

    func searchNiconico(query: String, limit: Int = 20) async -> [OnlineTrackItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://snapshot.search.nicovideo.jp/api/v2/snapshot/video/contents/search?q=\(encoded)&targets=title,tags&_sort=-viewCounter&fields=contentId,title,userId,lengthSeconds,thumbnailUrl,viewCounter&_limit=\(limit)") else {
            return []
        }

        var req = URLRequest(url: url)
        req.setValue("ReEX-iOS/1.0.3", forHTTPHeaderField: "User-Agent")

        do {
            let (data, resp) = try await session.data(for: req)
            guard (resp as? HTTPURLResponse)?.statusCode == 200 else { return [] }
            struct NicoResp: Decodable {
                struct Item: Decodable {
                    let contentId: String
                    let title: String
                    let userId: Int?
                    let lengthSeconds: Double?
                    let thumbnailUrl: String?
                    let viewCounter: Int?
                }
                let data: [Item]?
            }
            let decoded = try JSONDecoder().decode(NicoResp.self, from: data)
            return (decoded.data ?? []).map { item in
                let artistText = item.userId.map { "ニコニコ投稿者 (\($0))" } ?? "ニコニコ動画"
                return OnlineTrackItem(
                    id: item.contentId,
                    title: item.title,
                    artist: artistText,
                    channelId: item.userId.map(String.init),
                    channelURL: item.userId.map { "https://www.nicovideo.jp/user/\($0)" },
                    webpageURL: "https://www.nicovideo.jp/watch/\(item.contentId)",
                    thumbnailURL: item.thumbnailUrl.flatMap(URL.init(string:)),
                    duration: item.lengthSeconds ?? 0,
                    platform: .other,
                    viewCount: item.viewCounter
                )
            }
        } catch {
            return []
        }
    }

    // MARK: - Recursive JSON Parsers

    private func postJSON(url: URL, payload: [String: Any], referer: String) async -> Any? {
        guard let body = try? JSONSerialization.data(withJSONObject: payload) else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.httpBody = body
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(referer, forHTTPHeaderField: "Referer")
        req.setValue(referer.trimmingCharacters(in: CharacterSet(charactersIn: "/")), forHTTPHeaderField: "Origin")
        req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 18_1 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.1 Mobile/15E148 Safari/604.1", forHTTPHeaderField: "User-Agent")

        do {
            let (data, resp) = try await session.data(for: req)
            guard (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            return try JSONSerialization.jsonObject(with: data)
        } catch {
            return nil
        }
    }

    private func extractMusicItems(from node: Any, into out: inout [TrackHit], seen: inout Set<String>, limit: Int) {
        if out.count >= limit { return }
        if let dict = node as? [String: Any] {
            if let item = dict["musicResponsiveListItemRenderer"] as? [String: Any] {
                if let hit = parseMusicListItem(item), !seen.contains(hit.videoId) {
                    seen.insert(hit.videoId)
                    out.append(hit)
                    if out.count >= limit { return }
                }
            }
            for val in dict.values {
                extractMusicItems(from: val, into: &out, seen: &seen, limit: limit)
                if out.count >= limit { return }
            }
        } else if let arr = node as? [Any] {
            for val in arr {
                extractMusicItems(from: val, into: &out, seen: &seen, limit: limit)
                if out.count >= limit { return }
            }
        }
    }

    private func parseMusicListItem(_ dict: [String: Any]) -> TrackHit? {
        var videoId: String?
        if let playlistData = dict["playlistItemData"] as? [String: Any],
           let vid = playlistData["videoId"] as? String {
            videoId = vid
        }
        if videoId == nil,
           let overlay = dict["overlay"] as? [String: Any],
           let thumbBtn = overlay["musicItemThumbnailOverlayRenderer"] as? [String: Any],
           let content = thumbBtn["content"] as? [String: Any],
           let playBtn = content["musicPlayButtonRenderer"] as? [String: Any],
           let nav = playBtn["playNavigationEndpoint"] as? [String: Any],
           let watch = nav["watchEndpoint"] as? [String: Any],
           let vid = watch["videoId"] as? String {
            videoId = vid
        }
        guard let vid = videoId, !vid.isEmpty else { return nil }

        var title = ""
        var artist = ""
        var channelId: String?
        var durationSec: Double = 0

        if let flexCols = dict["flexColumns"] as? [[String: Any]] {
            if let col0 = flexCols.first?["musicResponsiveListItemFlexColumnRenderer"] as? [String: Any],
               let textDict = col0["text"] as? [String: Any] {
                title = extractRunsText(textDict)
            }
            if flexCols.count > 1,
               let col1 = flexCols[1]["musicResponsiveListItemFlexColumnRenderer"] as? [String: Any],
               let textDict = col1["text"] as? [String: Any],
               let runs = textDict["runs"] as? [[String: Any]] {
                for run in runs {
                    let t = (run["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    if t.isEmpty || t == "•" || t == "·" || t == "曲" || t == "動画" || t == "Song" || t == "Video" {
                        continue
                    }
                    if let parsedDur = parseDurationText(t) {
                        durationSec = parsedDur
                        continue
                    }
                    if artist.isEmpty {
                        artist = t
                        if let nav = run["navigationEndpoint"] as? [String: Any],
                           let browse = nav["browseEndpoint"] as? [String: Any],
                           let bid = browse["browseId"] as? String {
                            channelId = bid
                        }
                    }
                }
            }
        }

        let thumbURL = extractBestThumbnail(from: dict["thumbnail"])
            ?? URL(string: "https://i.ytimg.com/vi/\(vid)/hqdefault.jpg")

        guard !title.isEmpty else { return nil }
        return TrackHit(
            videoId: vid,
            title: title,
            artist: artist.isEmpty ? "YouTube Music" : artist,
            channelId: channelId,
            durationSeconds: durationSec,
            thumbnailURL: thumbURL,
            isMusic: true
        )
    }

    private func extractVideoRenderers(from node: Any, into out: inout [TrackHit], seen: inout Set<String>, limit: Int) {
        if out.count >= limit { return }
        if let dict = node as? [String: Any] {
            if let vr = (dict["videoRenderer"] ?? dict["gridVideoRenderer"]) as? [String: Any] {
                if let vid = vr["videoId"] as? String, !vid.isEmpty, !seen.contains(vid) {
                    let title = extractRunsText(vr["title"])
                    let owner = extractRunsText(vr["ownerText"] ?? vr["longBylineText"] ?? vr["shortBylineText"])
                    let lengthText = extractRunsText(vr["lengthText"])
                    let duration = parseDurationText(lengthText) ?? 0
                    var cid: String?
                    if let ownerDict = (vr["ownerText"] ?? vr["longBylineText"]) as? [String: Any],
                       let runs = ownerDict["runs"] as? [[String: Any]],
                       let nav = runs.first?["navigationEndpoint"] as? [String: Any],
                       let browse = nav["browseEndpoint"] as? [String: Any] {
                        cid = browse["browseId"] as? String
                    }
                    let thumb = extractBestThumbnail(from: vr["thumbnail"])
                        ?? URL(string: "https://i.ytimg.com/vi/\(vid)/hqdefault.jpg")
                    if !title.isEmpty {
                        seen.insert(vid)
                        out.append(TrackHit(
                            videoId: vid,
                            title: title,
                            artist: owner.isEmpty ? "YouTube" : owner,
                            channelId: cid,
                            durationSeconds: duration,
                            thumbnailURL: thumb,
                            isMusic: false
                        ))
                        if out.count >= limit { return }
                    }
                }
            }
            for val in dict.values {
                extractVideoRenderers(from: val, into: &out, seen: &seen, limit: limit)
                if out.count >= limit { return }
            }
        } else if let arr = node as? [Any] {
            for val in arr {
                extractVideoRenderers(from: val, into: &out, seen: &seen, limit: limit)
                if out.count >= limit { return }
            }
        }
    }

    private func extractRunsText(_ obj: Any?) -> String {
        guard let dict = obj as? [String: Any] else { return "" }
        if let simple = dict["simpleText"] as? String { return simple }
        if let runs = dict["runs"] as? [[String: Any]] {
            return runs.compactMap { $0["text"] as? String }.joined()
        }
        return ""
    }

    private func extractBestThumbnail(from obj: Any?) -> URL? {
        guard let dict = obj as? [String: Any] else { return nil }
        if let list = dict["thumbnails"] as? [[String: Any]], let last = list.last?["url"] as? String {
            return URL(string: last.hasPrefix("//") ? "https:\(last)" : last)
        }
        if let musicThumb = dict["musicThumbnailRenderer"] as? [String: Any],
           let inner = musicThumb["thumbnail"] as? [String: Any],
           let list = inner["thumbnails"] as? [[String: Any]],
           let last = list.last?["url"] as? String {
            return URL(string: last.hasPrefix("//") ? "https:\(last)" : last)
        }
        return nil
    }

    private func parseDurationText(_ text: String) -> Double? {
        let parts = text.split(separator: ":").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        guard parts.count == 2 || parts.count == 3 else { return nil }
        if parts.count == 2 {
            return Double(parts[0] * 60 + parts[1])
        } else {
            return Double(parts[0] * 3600 + parts[1] * 60 + parts[2])
        }
    }
}
