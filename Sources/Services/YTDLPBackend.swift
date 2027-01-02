// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import Foundation
import YTDLP

// MARK: - Generic yt-dlp Media Metadata Models

struct YTDLPMediaInfo: Sendable {
    let id: String
    let title: String
    let uploader: String
    let channelId: String?
    let channelURL: String?
    let webpageURL: String
    let duration: Double
    let thumbnailURL: URL?
    let platform: MediaSourcePlatform
}

struct YTDLPPlaylistResult: Sendable {
    let title: String
    let entries: [YTDLPMediaInfo]
}

enum YTDLPBackendError: LocalizedError {
    case invalidURL
    case commandFailed(String)
    case invalidJSON
    case streamUnavailable

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "有効な URL を入力してください"
        case .commandFailed(let msg):
            return "メディア抽出エラー: \(msg)"
        case .invalidJSON:
            return "メディアメタデータの読み込みに失敗しました"
        case .streamUnavailable:
            return "再生可能なストリーム URL を取得できませんでした"
        }
    }
}

// MARK: - Serial Gate for Embedded CPython (Prevents GIL / stdout Races)

final class YTDLPSerialGate {
    static let shared = YTDLPSerialGate()
    private let queue = DispatchQueue(label: "org.reex.ios.ytdlp.serial", qos: .userInitiated)
    private init() {}

    func run<T>(_ work: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do {
                    let result = try work()
                    continuation.resume(returning: result)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}

// MARK: - Generic, Platform-Agnostic yt-dlp Engine

final class YTDLPBackend {
    static let shared = YTDLPBackend()

    private static let directMediaExtensions: Set<String> = [
        "mp4", "m4v", "mov", "mkv", "webm", "ts", "avi",
        "mp3", "m4a", "flac", "wav", "aac", "ogg", "opus",
        "m3u8"
    ]

    private var didPrepareEnvironment = false

    private init() {}

    /// Ensures sandbox-writable temp/cache dirs and CA certificate paths are configured
    /// before embedded CPython / yt-dlp initializes, preventing load and TLS errors in iOS sandboxes.
    func prepareEnvironmentIfNeeded() {
        guard !didPrepareEnvironment else { return }
        didPrepareEnvironment = true

        let fm = FileManager.default
        let cacheDir = StoragePaths.tempDirectory.appendingPathComponent("ytdlp_cache", isDirectory: true)
        try? fm.createDirectory(at: cacheDir, withIntermediateDirectories: true)

        setenv("XDG_CACHE_HOME", cacheDir.path, 1)
        setenv("TMPDIR", StoragePaths.tempDirectory.path, 0)

        if getenv("SSL_CERT_FILE") == nil, let certPath = Self.locateBundledCACertificate() {
            setenv("SSL_CERT_FILE", certPath, 1)
            setenv("REQUESTS_CA_BUNDLE", certPath, 1)
        }
    }

    private static func locateBundledCACertificate() -> String? {
        let fm = FileManager.default
        guard let resourceRoot = Bundle.main.resourceURL else { return nil }
        let directCandidates = [
            "cacert.pem",
            "cert.pem",
            "python/lib/python3.13/site-packages/certifi/cacert.pem",
            "python/lib/python3.12/site-packages/certifi/cacert.pem",
            "python/lib/python3.11/site-packages/certifi/cacert.pem"
        ]
        for rel in directCandidates {
            let url = resourceRoot.appendingPathComponent(rel)
            if fm.fileExists(atPath: url.path) {
                return url.path
            }
        }
        if let enumerator = fm.enumerator(
            at: resourceRoot,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) {
            for case let fileURL as URL in enumerator {
                let name = fileURL.lastPathComponent.lowercased()
                if name == "cacert.pem" || name == "cert.pem" {
                    return fileURL.path
                }
            }
        }
        return nil
    }

    /// Extracts the first HTTP(S) URL from pasted text (e.g. iOS Share Sheet captions + links).
    func extractHTTPURL(from raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let range = trimmed.range(of: #"https?://[^\s\u{3000}<>"'）)」』】]+"#, options: .regularExpression) {
            return String(trimmed[range])
        }
        return trimmed
    }

    /// Returns true if the URL already points directly to a media file or HLS manifest.
    static func isDirectMediaOrHLSURL(_ url: URL) -> Bool {
        if url.isFileURL { return true }
        let ext = url.pathExtension.lowercased()
        if directMediaExtensions.contains(ext) { return true }
        let lower = url.absoluteString.lowercased()
        return lower.contains(".m3u8")
    }

    // MARK: - Metadata Extraction (Single Item or Playlist)

    func fetchMetadata(for rawURL: String) async throws -> YTDLPPlaylistResult {
        let cleaned = extractHTTPURL(from: rawURL)
        guard let parsed = URL(string: cleaned),
              let scheme = parsed.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            throw YTDLPBackendError.invalidURL
        }

        return try await YTDLPSerialGate.shared.run {
            self.prepareEnvironmentIfNeeded()

            let baseArgs = [
                "--flat-playlist",
                "--dump-single-json",
                "--ignore-no-formats-error",
                "--no-warnings",
                "--no-cache-dir",
                "--socket-timeout", "15"
            ]
            let cookieArgs = CookieStore.cliArguments()

            func attempt(extra: [String], useCookies: Bool) throws -> (code: Int32, stdout: String, error: String) {
                let args = baseArgs + extra + (useCookies ? cookieArgs : []) + [cleaned]
                let out = try YTDLP.shared.run(args)
                return (Int32(out.code), out.stdout, out.errorMessage ?? "Exit code \(out.code)")
            }

            var res = try attempt(extra: [], useCookies: !cookieArgs.isEmpty)

            // Retry with --no-check-certificates if embedded Python hits a sandbox SSL verification failure
            if res.code != 0 && Self.isTLSCertError(res.error) {
                let tlsRetry = try attempt(extra: ["--no-check-certificates"], useCookies: !cookieArgs.isEmpty)
                if tlsRetry.code == 0 {
                    res = tlsRetry
                }
            }

            // Retry without cookies if saved cookies were stale/expired or caused a rejection
            if res.code != 0 && !cookieArgs.isEmpty {
                let extra = Self.isTLSCertError(res.error) ? ["--no-check-certificates"] : []
                let noCookieRetry = try attempt(extra: extra, useCookies: false)
                if noCookieRetry.code == 0 {
                    res = noCookieRetry
                }
            }

            guard res.code == 0 else {
                throw YTDLPBackendError.commandFailed(Self.conciseError(res.error))
            }
            guard let root = Self.parseJSONObject(from: res.stdout) else {
                throw YTDLPBackendError.invalidJSON
            }

            let platform = MediaSourcePlatform.detect(from: cleaned)

            if let entries = root["entries"] as? [[String: Any]], !entries.isEmpty {
                let plTitle = Self.nonEmptyString(root["title"]) ?? "プレイリスト"
                let items: [YTDLPMediaInfo] = entries.enumerated().compactMap { idx, entry in
                    guard let entryURL = Self.resolveEntryURL(entry: entry, fallbackURL: cleaned) else {
                        return nil
                    }
                    let vid = Self.nonEmptyString(entry["id"]) ?? "\(UUID().uuidString)_\(idx)"
                    let title = Self.nonEmptyString(entry["title"]) ?? Self.nonEmptyString(root["title"]) ?? vid
                    let uploader = Self.resolveCreatorName(from: entry, root: root)
                    let duration = (entry["duration"] as? Double) ?? Double(entry["duration"] as? Int ?? 0)
                    return YTDLPMediaInfo(
                        id: vid,
                        title: title,
                        uploader: uploader,
                        channelId: Self.nonEmptyString(entry["channel_id"]) ?? Self.nonEmptyString(root["channel_id"]),
                        channelURL: Self.nonEmptyString(entry["channel_url"]) ?? Self.nonEmptyString(entry["uploader_url"]),
                        webpageURL: entryURL,
                        duration: duration,
                        thumbnailURL: Self.extractBestThumbnailURL(from: entry),
                        platform: MediaSourcePlatform.detect(from: entryURL)
                    )
                }
                if !items.isEmpty {
                    return YTDLPPlaylistResult(title: plTitle, entries: items)
                }
            }

            let vid = Self.nonEmptyString(root["id"]) ?? UUID().uuidString
            let title = Self.nonEmptyString(root["title"]) ?? Self.nonEmptyString(root["fulltitle"]) ?? parsed.lastPathComponent
            let single = YTDLPMediaInfo(
                id: vid,
                title: title.isEmpty ? "Untitled" : title,
                uploader: Self.resolveCreatorName(from: root, root: nil),
                channelId: Self.nonEmptyString(root["channel_id"]),
                channelURL: Self.nonEmptyString(root["channel_url"]) ?? Self.nonEmptyString(root["uploader_url"]),
                webpageURL: Self.nonEmptyString(root["webpage_url"]) ?? cleaned,
                duration: (root["duration"] as? Double) ?? Double(root["duration"] as? Int ?? 0),
                thumbnailURL: Self.extractBestThumbnailURL(from: root),
                platform: platform
            )
            return YTDLPPlaylistResult(title: single.title, entries: [single])
        }
    }

    // MARK: - Single-Pass Download Plan (Metadata + Direct Stream URLs in 1 Python Call)

    struct StreamCandidate: Sendable {
        let url: URL
        let ext: String
        let headers: [String: String]
        let isHLS: Bool
        let hasVideo: Bool
        let hasAudio: Bool
        let height: Int
        let bitrate: Double
        let filesize: Int64
    }

    struct DownloadPlan: Sendable {
        let info: YTDLPMediaInfo
        let playlistTitle: String?
        let playlistEntries: [YTDLPMediaInfo]
        let muxedStream: StreamCandidate?
        let videoStream: StreamCandidate?
        let audioStream: StreamCandidate?
    }

    /// Resolves metadata AND optimal iOS-compatible direct stream URLs in a SINGLE yt-dlp pass,
    /// allowing native Swift URLSession to download media in parallel without holding Python's GIL.
    func resolveDownloadPlan(for rawURL: String, maxHeight: Int?) async throws -> DownloadPlan {
        let cleaned = extractHTTPURL(from: rawURL)
        guard let parsed = URL(string: cleaned),
              let scheme = parsed.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            throw YTDLPBackendError.invalidURL
        }

        return try await YTDLPSerialGate.shared.run {
            self.prepareEnvironmentIfNeeded()

            let baseArgs = [
                "--flat-playlist",
                "--dump-single-json",
                "--ignore-no-formats-error",
                "--no-warnings",
                "--no-cache-dir",
                "--socket-timeout", "15"
            ]
            let cookieArgs = CookieStore.cliArguments()

            func attempt(extra: [String], useCookies: Bool) throws -> (code: Int32, stdout: String, error: String) {
                let args = baseArgs + extra + (useCookies ? cookieArgs : []) + [cleaned]
                let out = try YTDLP.shared.run(args)
                return (Int32(out.code), out.stdout, out.errorMessage ?? "Exit code \(out.code)")
            }

            var res = try attempt(extra: [], useCookies: !cookieArgs.isEmpty)
            if res.code != 0 && Self.isTLSCertError(res.error) {
                let tlsRetry = try attempt(extra: ["--no-check-certificates"], useCookies: !cookieArgs.isEmpty)
                if tlsRetry.code == 0 { res = tlsRetry }
            }
            if res.code != 0 && !cookieArgs.isEmpty {
                let extra = Self.isTLSCertError(res.error) ? ["--no-check-certificates"] : []
                let noCookieRetry = try attempt(extra: extra, useCookies: false)
                if noCookieRetry.code == 0 { res = noCookieRetry }
            }

            guard res.code == 0 else {
                throw YTDLPBackendError.commandFailed(Self.conciseError(res.error))
            }
            guard let root = Self.parseJSONObject(from: res.stdout) else {
                throw YTDLPBackendError.invalidJSON
            }

            let platform = MediaSourcePlatform.detect(from: cleaned)

            // Playlist case
            if let entries = root["entries"] as? [[String: Any]], !entries.isEmpty {
                let plTitle = Self.nonEmptyString(root["title"]) ?? "プレイリスト"
                let items: [YTDLPMediaInfo] = entries.enumerated().compactMap { idx, entry in
                    guard let entryURL = Self.resolveEntryURL(entry: entry, fallbackURL: cleaned) else { return nil }
                    let vid = Self.nonEmptyString(entry["id"]) ?? "\(UUID().uuidString)_\(idx)"
                    let title = Self.nonEmptyString(entry["title"]) ?? Self.nonEmptyString(root["title"]) ?? vid
                    let uploader = Self.resolveCreatorName(from: entry, root: root)
                    let duration = (entry["duration"] as? Double) ?? Double(entry["duration"] as? Int ?? 0)
                    return YTDLPMediaInfo(
                        id: vid,
                        title: title,
                        uploader: uploader,
                        channelId: Self.nonEmptyString(entry["channel_id"]) ?? Self.nonEmptyString(root["channel_id"]),
                        channelURL: Self.nonEmptyString(entry["channel_url"]) ?? Self.nonEmptyString(entry["uploader_url"]),
                        webpageURL: entryURL,
                        duration: duration,
                        thumbnailURL: Self.extractBestThumbnailURL(from: entry),
                        platform: MediaSourcePlatform.detect(from: entryURL)
                    )
                }
                if let first = items.first {
                    return DownloadPlan(
                        info: first,
                        playlistTitle: plTitle,
                        playlistEntries: items,
                        muxedStream: nil,
                        videoStream: nil,
                        audioStream: nil
                    )
                }
            }

            // Single video case — extract metadata + optimal direct HTTP / HLS stream candidates
            let vid = Self.nonEmptyString(root["id"]) ?? UUID().uuidString
            let title = Self.nonEmptyString(root["title"]) ?? Self.nonEmptyString(root["fulltitle"]) ?? parsed.lastPathComponent
            let info = YTDLPMediaInfo(
                id: vid,
                title: title.isEmpty ? "Untitled" : title,
                uploader: Self.resolveCreatorName(from: root, root: nil),
                channelId: Self.nonEmptyString(root["channel_id"]),
                channelURL: Self.nonEmptyString(root["channel_url"]) ?? Self.nonEmptyString(root["uploader_url"]),
                webpageURL: Self.nonEmptyString(root["webpage_url"]) ?? cleaned,
                duration: (root["duration"] as? Double) ?? Double(root["duration"] as? Int ?? 0),
                thumbnailURL: Self.extractBestThumbnailURL(from: root),
                platform: platform
            )

            let rootHeaders = (root["http_headers"] as? [String: String]) ?? [:]
            let rawFormats = (root["formats"] as? [[String: Any]]) ?? []
            let candidates = Self.parseStreamCandidates(from: rawFormats, root: root, rootHeaders: rootHeaders)
            let picked = Self.selectBestDownloadStreams(from: candidates, maxHeight: maxHeight)

            return DownloadPlan(
                info: info,
                playlistTitle: nil,
                playlistEntries: [],
                muxedStream: picked.muxed,
                videoStream: picked.video,
                audioStream: picked.audio
            )
        }
    }

    private static func parseStreamCandidates(
        from formats: [[String: Any]],
        root: [String: Any],
        rootHeaders: [String: String]
    ) -> [StreamCandidate] {
        var out: [StreamCandidate] = []
        let list: [[String: Any]] = formats.isEmpty ? [root] : formats
        for f in list {
            guard let urlStr = f["url"] as? String,
                  let u = URL(string: urlStr),
                  let scheme = u.scheme?.lowercased(),
                  scheme == "http" || scheme == "https" else { continue }
            let proto = ((f["protocol"] as? String) ?? "").lowercased()
            // Skip storyboard/segmented-dash/DRM manifests that URLSession cannot fetch as single files
            if proto.contains("mhtml") || proto.contains("dash") || proto.contains("ism") || proto.contains("f4m") {
                continue
            }
            if (f["has_drm"] as? Bool) == true { continue }

            let ext = ((f["ext"] as? String) ?? u.pathExtension).lowercased()
            if ext == "mhtml" || ext == "jpg" || ext == "webp" || ext == "png" { continue }

            let vcodec = ((f["vcodec"] as? String) ?? "none").lowercased()
            let acodec = ((f["acodec"] as? String) ?? "none").lowercased()
            let isHLS = proto.contains("m3u8") || ext == "m3u8" || urlStr.lowercased().contains(".m3u8")
            let hasVideo = !vcodec.isEmpty && vcodec != "none"
            let hasAudio = !acodec.isEmpty && acodec != "none"
            guard hasVideo || hasAudio || isHLS else { continue }

            let height = (f["height"] as? Int) ?? Int((f["height"] as? Double) ?? 0)
            let abr = (f["abr"] as? Double) ?? Double((f["abr"] as? Int) ?? 0)
            let tbr = (f["tbr"] as? Double) ?? Double((f["tbr"] as? Int) ?? 0)
            let vbr = (f["vbr"] as? Double) ?? Double((f["vbr"] as? Int) ?? 0)
            let bitrate = max(tbr, max(abr, vbr))
            let filesize = (f["filesize"] as? Int64)
                ?? Int64((f["filesize"] as? Int) ?? 0)
                + ((f["filesize"] == nil) ? Int64((f["filesize_approx"] as? Int) ?? 0) : 0)
            let headers = (f["http_headers"] as? [String: String]) ?? rootHeaders

            out.append(StreamCandidate(
                url: u,
                ext: ext.isEmpty ? (hasVideo ? "mp4" : "m4a") : ext,
                headers: headers,
                isHLS: isHLS,
                hasVideo: hasVideo,
                hasAudio: hasAudio,
                height: height,
                bitrate: bitrate,
                filesize: filesize
            ))
        }
        return out
    }

    private static func selectBestDownloadStreams(
        from candidates: [StreamCandidate],
        maxHeight: Int?
    ) -> (muxed: StreamCandidate?, video: StreamCandidate?, audio: StreamCandidate?) {
        let cap = maxHeight ?? 10000
        let directHTTP = candidates.filter { !$0.isHLS }

        // 1. Best audio-only direct HTTP stream (prefer m4a/mp4 so FFmpegKit can copy instantly)
        let audioPool = directHTTP.filter { $0.hasAudio && !$0.hasVideo }
        let bestAudio = audioPool.max { a, b in
            let aPref = (a.ext == "m4a" || a.ext == "mp4") ? 1 : 0
            let bPref = (b.ext == "m4a" || b.ext == "mp4") ? 1 : 0
            if aPref != bPref { return aPref < bPref }
            return a.bitrate < b.bitrate
        }

        // 2. Best video-only direct HTTP stream within height cap (prefer mp4/H.264 for zero-transcode remux)
        let videoPoolAll = directHTTP.filter { $0.hasVideo && !$0.hasAudio }
        let videoPoolCapped = videoPoolAll.filter { $0.height == 0 || $0.height <= cap }
        let videoPool = videoPoolCapped.isEmpty ? videoPoolAll : videoPoolCapped
        let bestVideo = videoPool.max { a, b in
            let aMP4 = (a.ext == "mp4") ? 1 : 0
            let bMP4 = (b.ext == "mp4") ? 1 : 0
            if a.height != b.height { return a.height < b.height }
            if aMP4 != bMP4 { return aMP4 < bMP4 }
            return a.bitrate < b.bitrate
        }

        // 3. Best muxed (video + audio) direct HTTP or HLS stream within height cap
        let muxedAll = candidates.filter { $0.hasVideo && $0.hasAudio }
        let muxedCapped = muxedAll.filter { $0.height == 0 || $0.height <= cap }
        let muxedPool = muxedCapped.isEmpty ? muxedAll : muxedCapped
        let bestMuxed = muxedPool.max { a, b in
            let aDirect = a.isHLS ? 0 : 1
            let bDirect = b.isHLS ? 0 : 1
            if a.height != b.height { return a.height < b.height }
            if aDirect != bDirect { return aDirect < bDirect }
            let aMP4 = (a.ext == "mp4") ? 1 : 0
            let bMP4 = (b.ext == "mp4") ? 1 : 0
            if aMP4 != bMP4 { return aMP4 < bMP4 }
            return a.bitrate < b.bitrate
        }

        return (bestMuxed, bestVideo, bestAudio)
    }

    // MARK: - Generic Media Download

    func download(
        arguments: [String],
        jobID: String,
        allowFormatStripFallback: Bool = true,
        onProgress: @escaping @Sendable (Double, String) -> Void
    ) async throws {
        try await YTDLPSerialGate.shared.run {
            self.prepareEnvironmentIfNeeded()

            let cookieArgs = CookieStore.cliArguments()
            let commonArgs = [
                "--no-cache-dir",
                "--no-part",
                "-N", "4",
                "--http-chunk-size", "10M",
                "--buffer-size", "16K",
                "--retries", "5",
                "--fragment-retries", "5",
                "--socket-timeout", "15"
            ]

            func runOnce(_ args: [String]) throws -> (code: Int32, error: String, warnings: [String]) {
                var capturedWarnings: [String] = []
                let out = try YTDLP.shared.run(args, id: jobID) { line, isErr in
                    let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                    if isErr && (trimmed.contains("WARNING:") || trimmed.contains("ERROR:")) {
                        capturedWarnings.append(trimmed)
                    }
                    if let percent = Self.parseProgressPercent(from: line) {
                        onProgress(percent / 100.0, line)
                    } else if !trimmed.isEmpty {
                        onProgress(-1, trimmed)
                    }
                }
                return (Int32(out.code), out.errorMessage ?? "Exit code \(out.code)", capturedWarnings)
            }

            var result = try runOnce(cookieArgs + commonArgs + arguments)
            if result.code == 0 { return }
            if result.code == 130 { throw YTDLPBackendError.commandFailed("キャンセルされました") }

            // Fallback 1: TLS certificate verification retry inside iOS sandbox
            var tlsArgs: [String] = []
            if Self.isTLSCertError(result.error) || result.warnings.contains(where: { Self.isTLSCertError($0) }) {
                tlsArgs = ["--no-check-certificates"]
                onProgress(-1, "TLS設定を調整して再試行中...")
                result = try runOnce(cookieArgs + commonArgs + tlsArgs + arguments)
                if result.code == 0 { return }
                if result.code == 130 { throw YTDLPBackendError.commandFailed("キャンセルされました") }
            }

            // Fallback 2: Retry without cookies in case saved cookies are expired or mismatched
            if !cookieArgs.isEmpty {
                onProgress(-1, "Cookieなしで再試行中...")
                result = try runOnce(commonArgs + tlsArgs + arguments)
                if result.code == 0 { return }
                if result.code == 130 { throw YTDLPBackendError.commandFailed("キャンセルされました") }
            }

            // Fallback 3: Safe single-stream fallback ("best/bestaudio") that never requires an external ffmpeg binary on iOS
            if allowFormatStripFallback {
                let strippedArgs = Self.strippingFormatArgs(arguments)
                if strippedArgs.count != arguments.count {
                    let safeFallbackArgs = ["-f", "best/bestaudio"] + strippedArgs
                    onProgress(-1, "互換フォーマットで再試行中...")
                    result = try runOnce(cookieArgs + commonArgs + tlsArgs + safeFallbackArgs)
                    if result.code == 0 { return }
                    if result.code != 130 && !cookieArgs.isEmpty {
                        result = try runOnce(commonArgs + tlsArgs + safeFallbackArgs)
                        if result.code == 0 { return }
                    }
                }
            }

            let detail = result.warnings.suffix(2).joined(separator: "\n")
            let rawError = detail.isEmpty ? result.error : "\(result.error)\n\(detail)"
            throw YTDLPBackendError.commandFailed(Self.conciseError(rawError))
        }
    }

    // MARK: - Direct Stream Resolution (AVPlayer-Compatible Codecs Only)

    func resolveDirectStream(for rawURL: String, preferVideo: Bool) async throws -> ReEXResolvedMediaStream {
        let cleaned = extractHTTPURL(from: rawURL)
        guard let parsed = URL(string: cleaned),
              let scheme = parsed.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            throw YTDLPBackendError.invalidURL
        }

        return try await YTDLPSerialGate.shared.run {
            self.prepareEnvironmentIfNeeded()

            let cookieArgs = CookieStore.cliArguments()
            let fmt = preferVideo
                ? "best[ext=mp4][vcodec^=avc1][acodec!=none]/best[protocol*=m3u8][vcodec^=avc1][acodec!=none]/best[ext=mp4][vcodec!=none][vcodec!*=vp9][vcodec!*=av01][acodec!=none]/best[protocol*=m3u8][vcodec!=none][vcodec!*=vp9][vcodec!*=av01][acodec!=none]/bestaudio[ext=m4a]/bestaudio[acodec^=mp4a]/best"
                : "bestaudio[ext=m4a]/bestaudio[acodec^=mp4a]/bestaudio/best"
            let baseArgs = [
                "--dump-single-json",
                "--no-playlist",
                "--no-warnings",
                "--no-cache-dir",
                "--socket-timeout", "12",
                "-f", fmt
            ]

            func tryExtract(useCookies: Bool, extra: [String]) -> (stream: ReEXResolvedMediaStream?, error: String) {
                let args = (useCookies ? cookieArgs : []) + baseArgs + extra + [cleaned]
                guard let out = try? YTDLP.shared.run(args) else {
                    return (nil, "ランタイムの起動に失敗しました")
                }
                guard out.code == 0, let root = Self.parseJSONObject(from: out.stdout) else {
                    return (nil, out.errorMessage ?? "Exit code \(out.code)")
                }
                let title = Self.nonEmptyString(root["title"])
                let selected = Self.selectPlayableStream(from: root, preferVideo: preferVideo)
                guard let sel = selected else { return (nil, "再生可能な形式が見つかりませんでした") }

                let host = sel.url.host ?? ""
                let cookies = host.isEmpty ? [] : CookieStore.httpCookies(forHost: host)
                let isHLS = sel.url.pathExtension.lowercased() == "m3u8" || sel.url.absoluteString.lowercased().contains(".m3u8")
                return (
                    ReEXResolvedMediaStream(
                        url: sel.url,
                        headers: sel.headers,
                        cookies: cookies,
                        suggestedTitle: title,
                        isHLS: isHLS
                    ),
                    ""
                )
            }

            let first = tryExtract(useCookies: !cookieArgs.isEmpty, extra: [])
            if let stream = first.stream { return stream }

            var tlsExtra: [String] = []
            if Self.isTLSCertError(first.error) {
                tlsExtra = ["--no-check-certificates"]
                let tlsTry = tryExtract(useCookies: !cookieArgs.isEmpty, extra: tlsExtra)
                if let stream = tlsTry.stream { return stream }
            }

            if !cookieArgs.isEmpty {
                let noCookie = tryExtract(useCookies: false, extra: tlsExtra)
                if let stream = noCookie.stream { return stream }
            }

            throw YTDLPBackendError.streamUnavailable
        }
    }

    func cancel(jobID: String) {
        YTDLP.shared.cancel(id: jobID)
    }

    // MARK: - Helpers

    private static func isAVPlayerPlayableVideo(vcodec: String, ext: String, proto: String) -> Bool {
        let vc = vcodec.lowercased()
        let e = ext.lowercased()
        let p = proto.lowercased()
        if vc.isEmpty || vc == "none" { return false }
        if vc.contains("vp9") || vc.contains("vp09") || vc.contains("vp8") || vc.contains("av01") { return false }
        if e == "webm" && !p.contains("m3u8") { return false }
        return true
    }

    private static func selectPlayableStream(
        from root: [String: Any],
        preferVideo: Bool
    ) -> (url: URL, headers: [String: String], hasVideo: Bool)? {
        if let urlStr = root["url"] as? String, let direct = URL(string: urlStr) {
            let headers = (root["http_headers"] as? [String: String]) ?? [:]
            let vcodec = (root["vcodec"] as? String) ?? "none"
            let acodec = (root["acodec"] as? String) ?? "none"
            let ext = (root["ext"] as? String) ?? ""
            let proto = (root["protocol"] as? String) ?? ""
            let hasVid = isAVPlayerPlayableVideo(vcodec: vcodec, ext: ext, proto: proto)
            if preferVideo {
                if hasVid && acodec != "none" { return (direct, headers, true) }
            } else if acodec != "none" {
                return (direct, headers, hasVid)
            }
        }

        let candidates = (root["requested_formats"] as? [[String: Any]])
            ?? (root["formats"] as? [[String: Any]])
            ?? []

        if preferVideo {
            for f in candidates.reversed() {
                if let urlStr = f["url"] as? String, let u = URL(string: urlStr) {
                    let acodec = (f["acodec"] as? String) ?? "none"
                    let vcodec = (f["vcodec"] as? String) ?? "none"
                    let ext = (f["ext"] as? String) ?? ""
                    let proto = (f["protocol"] as? String) ?? ""
                    if acodec != "none" && isAVPlayerPlayableVideo(vcodec: vcodec, ext: ext, proto: proto) {
                        let headers = (f["http_headers"] as? [String: String]) ?? (root["http_headers"] as? [String: String]) ?? [:]
                        return (u, headers, true)
                    }
                }
            }
        }

        for f in candidates.reversed() {
            if let urlStr = f["url"] as? String, let u = URL(string: urlStr) {
                let acodec = (f["acodec"] as? String) ?? "none"
                let vcodec = (f["vcodec"] as? String) ?? "none"
                let ext = (f["ext"] as? String) ?? ""
                let proto = (f["protocol"] as? String) ?? ""
                if acodec != "none" && (ext == "m4a" || ext == "mp4" || proto.contains("m3u8") || !preferVideo) {
                    let headers = (f["http_headers"] as? [String: String]) ?? (root["http_headers"] as? [String: String]) ?? [:]
                    let hasVid = isAVPlayerPlayableVideo(vcodec: vcodec, ext: ext, proto: proto)
                    return (u, headers, hasVid)
                }
            }
        }

        if let urlStr = root["url"] as? String, let direct = URL(string: urlStr) {
            let headers = (root["http_headers"] as? [String: String]) ?? [:]
            let vcodec = (root["vcodec"] as? String) ?? "none"
            let ext = (root["ext"] as? String) ?? ""
            let proto = (root["protocol"] as? String) ?? ""
            return (direct, headers, isAVPlayerPlayableVideo(vcodec: vcodec, ext: ext, proto: proto))
        }
        return nil
    }

    private static func parseJSONObject(from stdout: String) -> [String: Any]? {
        let trimmed = stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        if let data = trimmed.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            return obj
        }
        // Fallback: scan lines from the end in case stray non-JSON warnings were printed to stdout
        for line in trimmed.components(separatedBy: .newlines).reversed() {
            let candidate = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard candidate.hasPrefix("{") && candidate.hasSuffix("}") else { continue }
            if let data = candidate.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                return obj
            }
        }
        return nil
    }

    private static func isTLSCertError(_ msg: String) -> Bool {
        let lower = msg.lowercased()
        return lower.contains("certificate_verify_failed")
            || lower.contains("ssl: cert")
            || lower.contains("unable to get local issuer certificate")
    }

    private static func conciseError(_ raw: String) -> String {
        let lines = raw
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return lines.suffix(2).joined(separator: " / ")
    }

    private static func strippingFormatArgs(_ args: [String]) -> [String] {
        var cleaned: [String] = []
        var skipNext = false
        for arg in args {
            if skipNext {
                skipNext = false
                continue
            }
            if arg == "-f" || arg == "--format" {
                skipNext = true
                continue
            }
            cleaned.append(arg)
        }
        return cleaned
    }

    private static func resolveEntryURL(entry: [String: Any], fallbackURL: String) -> String? {
        if let web = nonEmptyString(entry["webpage_url"]), web.hasPrefix("http") {
            return web
        }
        if let u = nonEmptyString(entry["url"]), u.hasPrefix("http") {
            return u
        }
        return fallbackURL.hasPrefix("http") ? fallbackURL : nil
    }

    private static func resolveCreatorName(from dict: [String: Any], root: [String: Any]?) -> String {
        let candidates: [Any?] = [
            dict["channel"],
            dict["uploader"],
            dict["artist"],
            dict["creator"],
            root?["channel"],
            root?["uploader"],
            root?["artist"]
        ]
        for raw in candidates {
            if let str = nonEmptyString(raw), str.lowercased() != "unknown" {
                return str
            }
        }
        return "Unknown Artist"
    }

    private static func extractBestThumbnailURL(from dict: [String: Any]) -> URL? {
        if let thumb = nonEmptyString(dict["thumbnail"]), let u = URL(string: thumb) {
            return u
        }
        if let thumbs = dict["thumbnails"] as? [[String: Any]] {
            for item in thumbs.reversed() {
                if let s = nonEmptyString(item["url"]), let u = URL(string: s) {
                    return u
                }
            }
        }
        return nil
    }

    private static func nonEmptyString(_ raw: Any?) -> String? {
        guard let s = raw as? String else { return nil }
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func parseProgressPercent(from line: String) -> Double? {
        guard line.contains("[download]"),
              let range = line.range(of: #"[0-9]+(\.[0-9]+)?%"#, options: .regularExpression) else {
            return nil
        }
        return Double(line[range].replacingOccurrences(of: "%", with: ""))
    }
}

// MARK: - Default ReEXMediaResolverPlugin Registration

/// Generic built-in media resolver powered by yt-dlp (`ytdlp-apple`), registered automatically
/// into `ReEXExtensionRegistry.shared` for Re:EX, Re:watch, and Re:watch Downloader.
final class YTDLPMediaResolverPlugin: ReEXMediaResolverPlugin {
    let id = "org.reex.builtin.ytdlp"
    let displayName = "yt-dlp (Generic Extractor)"

    func canHandle(url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return false
        }
        return !YTDLPBackend.isDirectMediaOrHLSURL(url)
    }

    func resolveStream(for url: URL, preferVideo: Bool) async throws -> ReEXResolvedMediaStream? {
        try await YTDLPBackend.shared.resolveDirectStream(for: url.absoluteString, preferVideo: preferVideo)
    }
}

// MARK: - Native URLSession Streaming File Downloader (Real-Time Progress & Speed)

final class NativeStreamingDownloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let destinationURL: URL
    private let onProgress: @Sendable (Double, Int64, Int64, Double) -> Void
    private let lock = NSLock()
    private var continuation: CheckedContinuation<URL, Error>?
    private var session: URLSession?
    private var task: URLSessionDownloadTask?
    private var lastSampleTime: TimeInterval = Date().timeIntervalSinceReferenceDate
    private var lastSampleBytes: Int64 = 0
    private var smoothedSpeedBPS: Double = 0
    private var lastReportTime: TimeInterval = 0

    private init(
        destinationURL: URL,
        onProgress: @escaping @Sendable (Double, Int64, Int64, Double) -> Void
    ) {
        self.destinationURL = destinationURL
        self.onProgress = onProgress
        super.init()
    }

    static func download(
        url: URL,
        headers: [String: String],
        to destinationURL: URL,
        onProgress: @escaping @Sendable (Double, Int64, Int64, Double) -> Void
    ) async throws -> URL {
        // 1. Fast 4-way parallel HTTP Range chunk downloader (bypasses single-connection CDN throttling!)
        if let parallelURL = try await attemptParallelRangeDownload(
            url: url,
            headers: headers,
            to: destinationURL,
            onProgress: onProgress
        ) {
            return parallelURL
        }

        // 2. Fallback: resilient single-stream URLSessionDownloadTask
        let loader = NativeStreamingDownloader(destinationURL: destinationURL, onProgress: onProgress)
        return try await withTaskCancellationHandler {
            try await loader.start(url: url, headers: headers)
        } onCancel: {
            loader.cancel()
        }
    }

    /// Probes `Range: bytes=0-0` to verify `206 Partial Content` + total length, then transfers
    /// in 4 parallel 2.5 MB Range chunks directly to disk with real-time aggregated MB/s telemetry.
    private static func attemptParallelRangeDownload(
        url: URL,
        headers: [String: String],
        to destinationURL: URL,
        onProgress: @escaping @Sendable (Double, Int64, Int64, Double) -> Void
    ) async throws -> URL? {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 25
        cfg.timeoutIntervalForResource = 1800
        cfg.httpMaximumConnectionsPerHost = 6
        let session = URLSession(configuration: cfg)
        defer { session.finishTasksAndInvalidate() }

        func buildRequest(range: String) -> URLRequest {
            var req = URLRequest(url: url)
            if headers["User-Agent"] == nil {
                req.setValue(
                    "Mozilla/5.0 (iPhone; CPU iPhone OS 18_1 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.1 Mobile/15E148 Safari/604.1",
                    forHTTPHeaderField: "User-Agent"
                )
            }
            for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
            if CookieStore.isEnabled, let host = url.host, headers["Cookie"] == nil {
                let cookies = CookieStore.httpCookies(forHost: host)
                if !cookies.isEmpty {
                    req.setValue(cookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; "), forHTTPHeaderField: "Cookie")
                }
            }
            req.setValue(range, forHTTPHeaderField: "Range")
            return req
        }

        // Quick 1-byte Range probe
        let probeReq = buildRequest(range: "bytes=0-0")
        guard let (_, probeResp) = try? await session.data(for: probeReq),
              let http = probeResp as? HTTPURLResponse,
              http.statusCode == 206,
              let contentRange = http.value(forHTTPHeaderField: "Content-Range"),
              let slashIdx = contentRange.lastIndex(of: "/"),
              let totalBytes = Int64(contentRange[contentRange.index(after: slashIdx)...].trimmingCharacters(in: .whitespaces)),
              totalBytes >= 1_500_000 else {
            return nil
        }

        if let ct = http.value(forHTTPHeaderField: "Content-Type")?.lowercased(), ct.contains("text/html") {
            return nil
        }

        let fm = FileManager.default
        try fm.createDirectory(at: destinationURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: destinationURL.path) { try? fm.removeItem(at: destinationURL) }
        fm.createFile(atPath: destinationURL.path, contents: nil)

        guard let handle = try? FileHandle(forWritingTo: destinationURL) else { return nil }
        do {
            try handle.truncate(atOffset: UInt64(totalBytes))
        } catch {
            try? handle.close()
            try? fm.removeItem(at: destinationURL)
            return nil
        }

        let chunkSize: Int64 = 2_621_440 // 2.5 MB per Range chunk (optimal against CDN throttling)
        var ranges: [(start: Int64, end: Int64)] = []
        var offset: Int64 = 0
        while offset < totalBytes {
            let end = min(totalBytes - 1, offset + chunkSize - 1)
            ranges.append((offset, end))
            offset = end + 1
        }

        final class ParallelChunkState: @unchecked Sendable {
            let lock = NSLock()
            let handle: FileHandle
            var writtenBytes: Int64 = 0
            var lastSampleTime: TimeInterval = Date().timeIntervalSinceReferenceDate
            var lastSampleBytes: Int64 = 0
            var smoothedBPS: Double = 0
            var lastReportTime: TimeInterval = 0
            var nextIndex = 0
            let ranges: [(start: Int64, end: Int64)]
            let totalBytes: Int64
            let onProgress: @Sendable (Double, Int64, Int64, Double) -> Void

            init(handle: FileHandle, ranges: [(start: Int64, end: Int64)], totalBytes: Int64, onProgress: @escaping @Sendable (Double, Int64, Int64, Double) -> Void) {
                self.handle = handle
                self.ranges = ranges
                self.totalBytes = totalBytes
                self.onProgress = onProgress
            }

            func popRange() -> (start: Int64, end: Int64)? {
                lock.lock()
                defer { lock.unlock() }
                guard nextIndex < ranges.count else { return nil }
                let r = ranges[nextIndex]
                nextIndex += 1
                return r
            }

            func writeChunk(at start: Int64, data: Data) throws {
                let emitPayload: (Double, Int64, Double)? = try {
                    lock.lock()
                    defer { lock.unlock() }
                    try handle.seek(toOffset: UInt64(start))
                    try handle.write(contentsOf: data)
                    writtenBytes += Int64(data.count)
                    let now = Date().timeIntervalSinceReferenceDate
                    let dt = now - lastSampleTime
                    if dt >= 0.25 {
                        let instant = Double(max(0, writtenBytes - lastSampleBytes)) / dt
                        smoothedBPS = smoothedBPS > 0 ? (smoothedBPS * 0.6 + instant * 0.4) : instant
                        lastSampleTime = now
                        lastSampleBytes = writtenBytes
                    }
                    let shouldEmit = (now - lastReportTime >= 0.12) || (writtenBytes >= totalBytes)
                    guard shouldEmit else { return nil }
                    lastReportTime = now
                    let frac = min(1.0, max(0.0, Double(writtenBytes) / Double(totalBytes)))
                    return (frac, writtenBytes, smoothedBPS)
                }()

                if let (frac, w, bps) = emitPayload {
                    onProgress(frac, w, totalBytes, bps)
                }
            }
        }

        let state = ParallelChunkState(handle: handle, ranges: ranges, totalBytes: totalBytes, onProgress: onProgress)
        let workerCount = min(4, ranges.count)

        do {
            try await withThrowingTaskGroup(of: Void.self) { group in
                for _ in 0..<workerCount {
                    group.addTask {
                        while let chunk = state.popRange() {
                            try Task.checkCancellation()
                            var chunkData: Data?
                            for attempt in 0..<3 {
                                try Task.checkCancellation()
                                let req = buildRequest(range: "bytes=\(chunk.start)-\(chunk.end)")
                                if let (d, resp) = try? await session.data(for: req),
                                   let h = resp as? HTTPURLResponse,
                                   (h.statusCode == 206 || h.statusCode == 200),
                                   Int64(d.count) == (chunk.end - chunk.start + 1) {
                                    chunkData = d
                                    break
                                }
                                if attempt < 2 {
                                    try? await Task.sleep(nanoseconds: 250_000_000)
                                }
                            }
                            guard let validData = chunkData else {
                                throw NSError(domain: "ReEXParallelDL", code: -10, userInfo: [NSLocalizedDescriptionKey: "並列チャンク取得失敗"])
                            }
                            try state.writeChunk(at: chunk.start, data: validData)
                        }
                    }
                }
                try await group.waitForAll()
            }
            try handle.close()
            return destinationURL
        } catch is CancellationError {
            try? handle.close()
            try? fm.removeItem(at: destinationURL)
            throw CancellationError()
        } catch {
            // Clean up partial file and let caller fall back cleanly to single-stream download
            try? handle.close()
            try? fm.removeItem(at: destinationURL)
            return nil
        }
    }

    private func start(url: URL, headers: [String: String]) async throws -> URL {
        try await withCheckedThrowingContinuation { cont in
            lock.lock()
            self.continuation = cont
            let config = URLSessionConfiguration.default
            config.timeoutIntervalForRequest = 30
            config.timeoutIntervalForResource = 1800
            config.httpMaximumConnectionsPerHost = 6
            let s = URLSession(configuration: config, delegate: self, delegateQueue: nil)
            self.session = s

            var req = URLRequest(url: url)
            if headers["User-Agent"] == nil {
                req.setValue(
                    "Mozilla/5.0 (iPhone; CPU iPhone OS 18_1 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.1 Mobile/15E148 Safari/604.1",
                    forHTTPHeaderField: "User-Agent"
                )
            }
            for (k, v) in headers {
                req.setValue(v, forHTTPHeaderField: k)
            }
            if CookieStore.isEnabled, let host = url.host, headers["Cookie"] == nil {
                let cookies = CookieStore.httpCookies(forHost: host)
                if !cookies.isEmpty {
                    req.setValue(cookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; "), forHTTPHeaderField: "Cookie")
                }
            }
            let t = s.downloadTask(with: req)
            self.task = t
            lock.unlock()
            t.resume()
        }
    }

    private func cancel() {
        lock.lock()
        let t = task
        let s = session
        lock.unlock()
        t?.cancel()
        s?.invalidateAndCancel()
    }

    private func finish(with result: Result<URL, Error>) {
        lock.lock()
        let cont = continuation
        continuation = nil
        let s = session
        session = nil
        task = nil
        lock.unlock()

        s?.finishTasksAndInvalidate()
        switch result {
        case .success(let u): cont?.resume(returning: u)
        case .failure(let e): cont?.resume(throwing: e)
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let now = Date().timeIntervalSinceReferenceDate
        let dt = now - lastSampleTime
        if dt >= 0.25 {
            let instant = Double(max(0, totalBytesWritten - lastSampleBytes)) / dt
            smoothedSpeedBPS = smoothedSpeedBPS > 0 ? (smoothedSpeedBPS * 0.65 + instant * 0.35) : instant
            lastSampleTime = now
            lastSampleBytes = totalBytesWritten
        }
        guard now - lastReportTime >= 0.12 || totalBytesWritten == totalBytesExpectedToWrite else { return }
        lastReportTime = now

        let frac = totalBytesExpectedToWrite > 0
            ? min(1.0, max(0.0, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)))
            : -1.0
        onProgress(frac, totalBytesWritten, totalBytesExpectedToWrite, smoothedSpeedBPS)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        if let http = downloadTask.response as? HTTPURLResponse {
            if !(200...299).contains(http.statusCode) {
                finish(with: .failure(NSError(
                    domain: "ReEXNativeDL",
                    code: http.statusCode,
                    userInfo: [NSLocalizedDescriptionKey: "HTTP \(http.statusCode)"]
                )))
                return
            }
            if let ct = http.value(forHTTPHeaderField: "Content-Type")?.lowercased(),
               ct.contains("text/html") {
                finish(with: .failure(NSError(
                    domain: "ReEXNativeDL",
                    code: -2,
                    userInfo: [NSLocalizedDescriptionKey: "HTML応答を受信"]
                )))
                return
            }
        }
        do {
            let fm = FileManager.default
            try fm.createDirectory(at: destinationURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fm.fileExists(atPath: destinationURL.path) {
                try fm.removeItem(at: destinationURL)
            }
            try fm.moveItem(at: location, to: destinationURL)
            let attrs = try fm.attributesOfItem(atPath: destinationURL.path)
            let size = (attrs[.size] as? Int64) ?? 0
            guard size > 512 else {
                try? fm.removeItem(at: destinationURL)
                throw NSError(domain: "ReEXNativeDL", code: -3, userInfo: [NSLocalizedDescriptionKey: "空のメディアファイル"])
            }
            finish(with: .success(destinationURL))
        } catch {
            finish(with: .failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            finish(with: .failure(error))
        }
    }
}

