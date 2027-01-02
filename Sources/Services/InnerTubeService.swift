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

    // MARK: - Pure-Swift Fast Parallel Stream Resolution (~0.25-0.5s, 0ms Cached)

    struct FastResolvedStream: Sendable {
        let videoId: String
        let title: String
        let artist: String
        let channelId: String?
        let channelURL: String?
        let durationSeconds: Double
        let thumbnailURL: URL?
        let audioURL: URL?
        let audioIsAACM4A: Bool
        let videoURL: URL?
        let videoHeight: Int
        let muxedURL: URL?
        let hlsURL: URL?
        let headers: [String: String]
        let fetchedAt: Date

        var isExpired: Bool {
            Date().timeIntervalSince(fetchedAt) > 10_800 // 3 hours
        }

        func playableURL(preferVideo: Bool) -> (url: URL, isHLS: Bool)? {
            if preferVideo {
                if let hls = hlsURL { return (hls, true) }
                if let mux = muxedURL { return (mux, false) }
                if let aud = audioURL { return (aud, false) }
            } else {
                if let aud = audioURL { return (aud, false) }
                if let mux = muxedURL { return (mux, false) }
                if let hls = hlsURL { return (hls, true) }
            }
            return nil
        }
    }

    private actor StreamCacheStore {
        private var cache: [String: FastResolvedStream] = [:]
        private var inFlight: [String: Task<FastResolvedStream?, Never>] = [:]

        func get(_ key: String) -> FastResolvedStream? {
            guard let item = cache[key], !item.isExpired else {
                cache.removeValue(forKey: key)
                return nil
            }
            return item
        }

        func put(_ key: String, stream: FastResolvedStream) {
            if cache.count > 80 {
                let oldest = cache.sorted { $0.value.fetchedAt < $1.value.fetchedAt }.prefix(20).map(\.key)
                for k in oldest { cache.removeValue(forKey: k) }
            }
            cache[key] = stream
        }

        func invalidate(_ videoId: String) {
            for k in cache.keys where k.hasPrefix(videoId) {
                cache.removeValue(forKey: k)
            }
        }

        func singleFlight(_ key: String, factory: @escaping @Sendable () async -> FastResolvedStream?) async -> FastResolvedStream? {
            if let hit = get(key) { return hit }
            if let existing = inFlight[key] {
                return await existing.value
            }
            let task = Task<FastResolvedStream?, Never> {
                await factory()
            }
            inFlight[key] = task
            let res = await task.value
            inFlight.removeValue(forKey: key)
            if let res { put(key, stream: res) }
            return res
        }
    }

    private let streamCache = StreamCacheStore()

    static func extractYouTubeVideoID(from urlString: String) -> String? {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count == 11, trimmed.range(of: "^[A-Za-z0-9_-]{11}$", options: .regularExpression) != nil {
            return trimmed
        }
        guard let url = URL(string: trimmed), let host = url.host?.lowercased() else { return nil }
        if host == "youtu.be" || host.hasSuffix(".youtu.be") {
            let vid = url.pathComponents.dropFirst().first ?? ""
            return vid.count == 11 ? vid : nil
        }
        guard host.contains("youtube.com") || host.contains("youtube-nocookie.com") else { return nil }
        if let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
           let v = comps.queryItems?.first(where: { $0.name == "v" })?.value,
           v.count == 11 {
            return v
        }
        let parts = url.pathComponents.filter { $0 != "/" }
        if parts.count >= 2, ["shorts", "embed", "live", "v"].contains(parts[0]), parts[1].count == 11 {
            return parts[1]
        }
        return nil
    }

    func cachedFastStream(for urlOrID: String, maxHeight: Int = 1080) async -> FastResolvedStream? {
        guard let vid = Self.extractYouTubeVideoID(from: urlOrID) else { return nil }
        if let exact = await streamCache.get("\(vid)_\(maxHeight)") { return exact }
        if maxHeight != 1080, let hd = await streamCache.get("\(vid)_1080") { return hd }
        if maxHeight != 720, let eco = await streamCache.get("\(vid)_720") { return eco }
        return nil
    }

    func invalidateStreamCache(for urlOrID: String) async {
        guard let vid = Self.extractYouTubeVideoID(from: urlOrID) else { return }
        await streamCache.invalidate(vid)
    }

    /// Races multiple InnerTube player clients concurrently in pure Swift (~0.25-0.5s, 0ms when cached).
    func resolveFastStream(for urlOrID: String, maxHeight: Int = 1080) async -> FastResolvedStream? {
        guard let vid = Self.extractYouTubeVideoID(from: urlOrID) else { return nil }
        let cacheKey = "\(vid)_\(maxHeight)"
        return await streamCache.singleFlight(cacheKey) { [weak self] in
            guard let self else { return nil }
            return await self.raceInnerTubePlayerClients(videoId: vid, maxHeight: maxHeight)
        }
    }

    func prefetchStreams(for items: [OnlineTrackItem], maxHeight: Int = 720) async {
        let targets = Array(items.prefix(3))
        await withTaskGroup(of: Void.self) { group in
            for item in targets {
                group.addTask { [weak self] in
                    _ = await self?.resolveFastStream(for: item.webpageURL, maxHeight: maxHeight)
                }
            }
        }
    }

    private struct PlayerClientProfile: Sendable {
        let name: String
        let version: String
        let userAgent: String
        let extraClientFields: [String: String]
    }

    private static let fastPlayerProfiles: [PlayerClientProfile] = [
        PlayerClientProfile(
            name: "ANDROID_VR",
            version: "1.60.19",
            userAgent: "com.google.android.apps.youtube.vr.oculus/1.60.19 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip",
            extraClientFields: ["deviceMake": "Oculus", "deviceModel": "Quest 3", "osName": "Android", "osVersion": "12L"]
        ),
        PlayerClientProfile(
            name: "IOS",
            version: "20.10.4",
            userAgent: "com.google.ios.youtube/20.10.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)",
            extraClientFields: ["deviceMake": "Apple", "deviceModel": "iPhone16,2", "osName": "iPhone", "osVersion": "18.3.2"]
        ),
        PlayerClientProfile(
            name: "TVHTML5_SIMPLY_EMBEDDED_PLAYER",
            version: "2.0",
            userAgent: "Mozilla/5.0 (SMART-TV; Linux; Tizen 6.5) AppleWebKit/537.36 (KHTML, like Gecko) Version/6.5 TV Safari/537.36",
            extraClientFields: [:]
        )
    ]

    private func raceInnerTubePlayerClients(videoId: String, maxHeight: Int) async -> FastResolvedStream? {
        await withTaskGroup(of: FastResolvedStream?.self) { group in
            for profile in Self.fastPlayerProfiles {
                group.addTask { [weak self] in
                    await self?.fetchSinglePlayerClient(videoId: videoId, profile: profile, maxHeight: maxHeight)
                }
            }
            for await result in group {
                if let valid = result, (valid.audioURL != nil || valid.muxedURL != nil || valid.hlsURL != nil) {
                    group.cancelAll()
                    return valid
                }
            }
            return nil
        }
    }

    private func fetchSinglePlayerClient(videoId: String, profile: PlayerClientProfile, maxHeight: Int) async -> FastResolvedStream? {
        guard let url = URL(string: "https://www.youtube.com/youtubei/v1/player?prettyPrint=false") else { return nil }
        var clientDict: [String: Any] = [
            "clientName": profile.name,
            "clientVersion": profile.version,
            "hl": "ja",
            "gl": "JP"
        ]
        for (k, v) in profile.extraClientFields { clientDict[k] = v }

        let payload: [String: Any] = [
            "videoId": videoId,
            "contentCheckOk": true,
            "racyCheckOk": true,
            "context": [
                "client": clientDict,
                "thirdParty": ["embedUrl": "https://www.youtube.com/"]
            ]
        ]
        guard let body = try? JSONSerialization.data(withJSONObject: payload) else { return nil }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.httpBody = body
        req.timeoutInterval = 7
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(profile.userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("https://www.youtube.com", forHTTPHeaderField: "Origin")
        req.setValue("https://www.youtube.com/", forHTTPHeaderField: "Referer")

        do {
            let (data, resp) = try await session.data(for: req)
            guard (resp as? HTTPURLResponse)?.statusCode == 200,
                  let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }

            let playability = (root["playabilityStatus"] as? [String: Any])?["status"] as? String ?? ""
            guard playability == "OK" else { return nil }

            let details = root["videoDetails"] as? [String: Any] ?? [:]
            let title = (details["title"] as? String) ?? videoId
            let artist = (details["author"] as? String) ?? "YouTube"
            let channelId = details["channelId"] as? String
            let duration = Double((details["lengthSeconds"] as? String) ?? "0") ?? 0
            let thumbURL = extractBestThumbnail(from: details["thumbnail"])
                ?? URL(string: "https://i.ytimg.com/vi/\(videoId)/hqdefault.jpg")

            guard let streamingData = root["streamingData"] as? [String: Any] else { return nil }
            let hlsURL = (streamingData["hlsManifestUrl"] as? String).flatMap(URL.init(string:))

            let formats = (streamingData["formats"] as? [[String: Any]]) ?? []
            let adaptive = (streamingData["adaptiveFormats"] as? [[String: Any]]) ?? []

            // Best muxed MP4 <= maxHeight
            var bestMuxed: (url: URL, height: Int, score: Int)?
            for f in formats {
                guard let urlStr = f["url"] as? String, let u = URL(string: urlStr) else { continue }
                let mime = (f["mimeType"] as? String ?? "").lowercased()
                guard mime.contains("mp4") else { continue }
                let h = f["height"] as? Int ?? 360
                if h > maxHeight { continue }
                let br = f["bitrate"] as? Int ?? 0
                let score = h * 1000 + br / 1000
                if bestMuxed == nil || score > bestMuxed!.score {
                    bestMuxed = (u, h, score)
                }
            }

            // Best audio (prefer M4A/AAC for iOS hardware playback & 0.1s copy save)
            var bestAudio: (url: URL, isAAC: Bool, score: Int)?
            for f in adaptive {
                guard let urlStr = f["url"] as? String, let u = URL(string: urlStr) else { continue }
                let mime = (f["mimeType"] as? String ?? "").lowercased()
                guard mime.hasPrefix("audio/") else { continue }
                let isAAC = mime.contains("mp4") || mime.contains("mp4a")
                let br = f["bitrate"] as? Int ?? 0
                let score = (isAAC ? 1_000_000 : 0) + br
                if bestAudio == nil || score > bestAudio!.score {
                    bestAudio = (u, isAAC, score)
                }
            }

            // Best H.264/MP4 video-only <= maxHeight
            var bestVideo: (url: URL, height: Int, score: Int)?
            for f in adaptive {
                guard let urlStr = f["url"] as? String, let u = URL(string: urlStr) else { continue }
                let mime = (f["mimeType"] as? String ?? "").lowercased()
                guard mime.hasPrefix("video/mp4") && (mime.contains("avc1") || !mime.contains("av01")) else { continue }
                let h = f["height"] as? Int ?? 0
                if h <= 0 || h > maxHeight { continue }
                let br = f["bitrate"] as? Int ?? 0
                let score = h * 10000 + br / 1000
                if bestVideo == nil || score > bestVideo!.score {
                    bestVideo = (u, h, score)
                }
            }

            guard bestAudio != nil || bestMuxed != nil || hlsURL != nil else { return nil }

            let headers = [
                "User-Agent": profile.userAgent,
                "Referer": "https://www.youtube.com/"
            ]
            return FastResolvedStream(
                videoId: videoId,
                title: title,
                artist: artist,
                channelId: channelId,
                channelURL: channelId.map { "https://www.youtube.com/channel/\($0)" },
                durationSeconds: duration,
                thumbnailURL: thumbURL,
                audioURL: bestAudio?.url,
                audioIsAACM4A: bestAudio?.isAAC ?? false,
                videoURL: bestVideo?.url,
                videoHeight: bestVideo?.height ?? bestMuxed?.height ?? 0,
                muxedURL: bestMuxed?.url,
                hlsURL: hlsURL,
                headers: headers,
                fetchedAt: Date()
            )
        } catch {
            return nil
        }
    }

    // MARK: - Channel / Creator Avatar Fetcher (YouTube & Niconico)

    func fetchChannelAvatarURL(channelId: String?, channelURL: String?, artistName: String?) async -> String? {
        // 1. Niconico user avatar via user page og:image / secure-dcdn
        if let ch = channelURL?.lowercased(), ch.contains("nicovideo.jp") {
            if let url = URL(string: channelURL!), let avatar = await fetchOGImage(from: url) {
                return avatar
            }
        }
        if let cid = channelId, cid.allSatisfy(\.isNumber), !cid.isEmpty,
           (channelURL?.lowercased().contains("nicovideo") == true) {
            if let url = URL(string: "https://www.nicovideo.jp/user/\(cid)"),
               let avatar = await fetchOGImage(from: url) {
                return avatar
            }
        }

        // 2. YouTube channel avatar via InnerTube browse (fastest & highest resolution)
        if let cid = channelId, cid.hasPrefix("UC"),
           let browseURL = URL(string: "https://www.youtube.com/youtubei/v1/browse?prettyPrint=false") {
            let payload: [String: Any] = [
                "context": [
                    "client": [
                        "clientName": "WEB",
                        "clientVersion": "2.20241201.01.00",
                        "hl": "ja",
                        "gl": "JP"
                    ]
                ],
                "browseId": cid
            ]
            if let json = await postJSON(url: browseURL, payload: payload, referer: "https://www.youtube.com/"),
               let found = extractChannelAvatarURL(from: json) {
                return found
            }
        }

        // 3. Direct channel URL HTML og:image (handles @handles, /channel/UC..., Niconico, etc.)
        if let raw = channelURL, let url = URL(string: raw) {
            if let og = await fetchOGImage(from: url), !og.isEmpty {
                return og
            }
        }

        // 4. Fallback: search channel by artist name on YouTube to find channelId -> browse avatar
        if let name = artistName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !name.isEmpty, name != "Unknown Artist", name != "YouTube", name != "ニコニコ動画" {
            let hits = await searchYouTube(query: name, limit: 3)
            if let matchedCID = hits.first(where: { $0.channelId?.hasPrefix("UC") == true })?.channelId {
                return await fetchChannelAvatarURL(channelId: matchedCID, channelURL: "https://www.youtube.com/channel/\(matchedCID)", artistName: nil)
            }
        }

        return nil
    }

    private func fetchOGImage(from url: URL) async -> String? {
        var req = URLRequest(url: url)
        req.timeoutInterval = 8
        req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 18_1 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.1 Mobile/15E148 Safari/604.1", forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await session.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let html = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            return nil
        }
        let patterns = [
            "<meta[^>]+property=[\"']og:image[\"'][^>]+content=[\"']([^\"']+)[\"']",
            "<meta[^>]+content=[\"']([^\"']+)[\"'][^>]+property=[\"']og:image[\"']",
            "\"avatar\":\\{\"thumbnails\":\\[\\{\"url\":\"([^\"]+)\""
        ]
        for pat in patterns {
            if let regex = try? NSRegularExpression(pattern: pat, options: .caseInsensitive) {
                let ns = html as NSString
                if let m = regex.firstMatch(in: html, range: NSRange(location: 0, length: ns.length)),
                   m.numberOfRanges >= 2 {
                    let raw = ns.substring(with: m.range(at: 1))
                        .replacingOccurrences(of: "&amp;", with: "&")
                        .replacingOccurrences(of: "\\u0026", with: "&")
                    if raw.hasPrefix("http://") || raw.hasPrefix("https://") {
                        return raw
                    } else if raw.hasPrefix("//") {
                        return "https:\(raw)"
                    }
                }
            }
        }
        return nil
    }

    private func extractChannelAvatarURL(from node: Any) -> String? {
        if let dict = node as? [String: Any] {
            if let header = dict["c4TabbedHeaderRenderer"] as? [String: Any],
               let url = extractBestThumbnail(from: header["avatar"])?.absoluteString {
                return url
            }
            if let meta = dict["channelMetadataRenderer"] as? [String: Any],
               let url = extractBestThumbnail(from: meta["avatar"])?.absoluteString {
                return url
            }
            if let avatarVM = dict["decoratedAvatarViewModel"] as? [String: Any],
               let inner = avatarVM["avatar"] as? [String: Any],
               let avVM = inner["avatarViewModel"] as? [String: Any],
               let img = avVM["image"] as? [String: Any],
               let sources = img["sources"] as? [[String: Any]],
               let last = sources.last?["url"] as? String {
                return last.hasPrefix("//") ? "https:\(last)" : last
            }
            for val in dict.values {
                if let hit = extractChannelAvatarURL(from: val) { return hit }
            }
        } else if let arr = node as? [Any] {
            for val in arr {
                if let hit = extractChannelAvatarURL(from: val) { return hit }
            }
        }
        return nil
    }
}
