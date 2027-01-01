// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import Foundation
import AVFoundation
import AVKit
import Network
import SwiftUI
import ffmpegkit

// MARK: - Re:watch Models

enum ReWatchSourceKind: String, Codable, Equatable {
    case localFile = "ファイル"
    case reexMedia = "Re:EX動画"
    case remoteURL = "URL / HLS"
    case remoteStream = "ストリーム"

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self)) ?? ""
        self = ReWatchSourceKind(rawValue: raw) ?? .remoteStream
    }
}

enum ReWatchStatus: String, Codable, CaseIterable, Identifiable {
    case unwatched = "未視聴"
    case watching = "視聴中"
    case completed = "視聴済み"

    var id: String { rawValue }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self)) ?? ""
        self = ReWatchStatus(rawValue: raw) ?? .unwatched
    }
}

struct ReWatchItem: Identifiable, Codable, Equatable {
    var id: String = UUID().uuidString
    var title: String
    var seriesName: String = ""
    var sourceKind: ReWatchSourceKind
    var urlString: String
    var bookmarkData: Data? = nil
    var fileExtension: String = ""
    var status: ReWatchStatus = .unwatched
    var lastPositionSeconds: Double = 0
    var durationSeconds: Double = 0
    var addedAt: Date = Date()
    var lastWatchedAt: Date? = nil
    // Optional authenticated/extended HTTP Range streaming metadata
    var externalKey: String? = nil
    var customHeaders: [String: String]? = nil
    var downloadURLString: String? = nil
    var subtitleURLString: String? = nil
    var isExpired: Bool? = nil

    enum CodingKeys: String, CodingKey {
        case id, title, seriesName, sourceKind, urlString, bookmarkData, fileExtension
        case status, lastPositionSeconds, durationSeconds, addedAt, lastWatchedAt
        case externalKey, customHeaders, downloadURLString, subtitleURLString, isExpired
    }

    init(
        id: String = UUID().uuidString,
        title: String,
        seriesName: String = "",
        sourceKind: ReWatchSourceKind,
        urlString: String,
        bookmarkData: Data? = nil,
        fileExtension: String = "",
        status: ReWatchStatus = .unwatched,
        lastPositionSeconds: Double = 0,
        durationSeconds: Double = 0,
        addedAt: Date = Date(),
        lastWatchedAt: Date? = nil,
        externalKey: String? = nil,
        customHeaders: [String: String]? = nil,
        downloadURLString: String? = nil,
        subtitleURLString: String? = nil,
        isExpired: Bool? = nil
    ) {
        self.id = id
        self.title = title
        self.seriesName = seriesName
        self.sourceKind = sourceKind
        self.urlString = urlString
        self.bookmarkData = bookmarkData
        self.fileExtension = fileExtension
        self.status = status
        self.lastPositionSeconds = lastPositionSeconds
        self.durationSeconds = durationSeconds
        self.addedAt = addedAt
        self.lastWatchedAt = lastWatchedAt
        self.externalKey = externalKey
        self.customHeaders = customHeaders
        self.downloadURLString = downloadURLString
        self.subtitleURLString = subtitleURLString
        self.isExpired = isExpired
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(String.self, forKey: .id)) ?? UUID().uuidString
        title = (try? c.decodeIfPresent(String.self, forKey: .title)) ?? "Untitled"
        seriesName = (try? c.decodeIfPresent(String.self, forKey: .seriesName)) ?? ""
        sourceKind = (try? c.decodeIfPresent(ReWatchSourceKind.self, forKey: .sourceKind)) ?? .remoteStream
        urlString = (try? c.decodeIfPresent(String.self, forKey: .urlString)) ?? ""
        bookmarkData = try? c.decodeIfPresent(Data.self, forKey: .bookmarkData)
        fileExtension = (try? c.decodeIfPresent(String.self, forKey: .fileExtension)) ?? ""
        status = (try? c.decodeIfPresent(ReWatchStatus.self, forKey: .status)) ?? .unwatched
        lastPositionSeconds = (try? c.decodeIfPresent(Double.self, forKey: .lastPositionSeconds)) ?? 0
        durationSeconds = (try? c.decodeIfPresent(Double.self, forKey: .durationSeconds)) ?? 0
        addedAt = (try? c.decodeIfPresent(Date.self, forKey: .addedAt)) ?? Date()
        lastWatchedAt = try? c.decodeIfPresent(Date.self, forKey: .lastWatchedAt)
        externalKey = try? c.decodeIfPresent(String.self, forKey: .externalKey)
        customHeaders = try? c.decodeIfPresent([String: String].self, forKey: .customHeaders)
        downloadURLString = try? c.decodeIfPresent(String.self, forKey: .downloadURLString)
        subtitleURLString = try? c.decodeIfPresent(String.self, forKey: .subtitleURLString)
        isExpired = try? c.decodeIfPresent(Bool.self, forKey: .isExpired)
    }

    var progressRatio: Double {
        guard durationSeconds > 1 else { return status == .completed ? 1.0 : 0.0 }
        return min(max(lastPositionSeconds / durationSeconds, 0), 1)
    }

    var badgeLabel: String {
        if isExpired == true {
            return "期限切れ"
        }
        let ext = fileExtension.lowercased()
        if sourceKind == .remoteStream {
            return ext.isEmpty ? "HTTP Range" : "Stream \(ext.uppercased())"
        }
        if ext == "mkv" || ext == "webm" || ext == "avi" || ext == "flv" {
            return "\(ext.uppercased()) 分割再生"
        }
        if ext == "m3u8" || urlString.lowercased().contains(".m3u8") {
            return "HLS m3u8"
        }
        if !ext.isEmpty {
            return ext.uppercased()
        }
        return sourceKind.rawValue
    }
}

// MARK: - WebVTT Subtitle Model & Parser

struct WebVTTCue: Identifiable, Equatable {
    let id: Int
    let start: Double
    let end: Double
    let text: String
}

enum WebVTTParser {
    static func parse(_ raw: String) -> [WebVTTCue] {
        let normalized = raw
            .replacingOccurrences(of: "\u{FEFF}", with: "")
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let blocks = normalized.components(separatedBy: "\n\n")
        var cues: [WebVTTCue] = []
        var nextID = 0

        for block in blocks {
            let lines = block
                .split(separator: "\n", omittingEmptySubsequences: false)
                .map { String($0).trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            guard !lines.isEmpty else { continue }
            if lines[0].uppercased().hasPrefix("WEBVTT") || lines[0].uppercased().hasPrefix("NOTE") || lines[0].uppercased().hasPrefix("STYLE") {
                continue
            }
            guard let timingIdx = lines.firstIndex(where: { $0.contains("-->") }) else { continue }
            let timingLine = lines[timingIdx]
            let parts = timingLine.components(separatedBy: "-->")
            guard parts.count >= 2 else { continue }

            let startStr = parts[0].trimmingCharacters(in: .whitespaces)
            let endPart = parts[1].trimmingCharacters(in: .whitespaces)
            let endStr = endPart.split(separator: " ").first.map(String.init) ?? endPart

            guard let startSec = parseTimestamp(startStr),
                  let endSec = parseTimestamp(endStr),
                  endSec > startSec else { continue }

            let textLines = lines[(timingIdx + 1)...]
            guard !textLines.isEmpty else { continue }
            let rawText = textLines.joined(separator: "\n")
            let cleaned = stripTags(rawText).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty else { continue }

            cues.append(WebVTTCue(id: nextID, start: startSec, end: endSec, text: cleaned))
            nextID += 1
        }
        return cues.sorted { $0.start < $1.start }
    }

    private static func parseTimestamp(_ ts: String) -> Double? {
        let fixed = ts.replacingOccurrences(of: ",", with: ".")
        let comps = fixed.split(separator: ":")
        if comps.count == 3,
           let h = Double(comps[0]),
           let m = Double(comps[1]),
           let s = Double(comps[2]) {
            return h * 3600 + m * 60 + s
        } else if comps.count == 2,
                  let m = Double(comps[0]),
                  let s = Double(comps[1]) {
            return m * 60 + s
        }
        return nil
    }

    private static func stripTags(_ s: String) -> String {
        var out = s
        if let regex = try? NSRegularExpression(pattern: "<[^>]+>", options: []) {
            out = regex.stringByReplacingMatches(in: out, range: NSRange(out.startIndex..., in: out), withTemplate: "")
        }
        return out
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&nbsp;", with: " ")
    }
}

// MARK: - Lightweight Localhost HTTP Range/HLS Server (Chunked FileHandle Streaming, Zero Full-File RAM Copy)

final class ReWatchLocalHTTPServer {
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "org.reex.ios.rewatch.http", qos: .userInitiated)
    private var rootDirectory: URL?
    private(set) var port: UInt16 = 0

    func start(serving directory: URL) async throws -> UInt16 {
        stop()
        rootDirectory = directory

        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        let newListener = try NWListener(using: params, on: .any)
        listener = newListener

        return try await withCheckedThrowingContinuation { continuation in
            var resumed = false
            newListener.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    if !resumed, let p = newListener.port?.rawValue, p > 0 {
                        resumed = true
                        self?.port = p
                        continuation.resume(returning: p)
                    }
                case .failed(let err):
                    if !resumed {
                        resumed = true
                        continuation.resume(throwing: err)
                    }
                default:
                    break
                }
            }
            newListener.newConnectionHandler = { [weak self] conn in
                self?.handleConnection(conn)
            }
            newListener.start(queue: queue)
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
        port = 0
    }

    private func handleConnection(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, _, error in
            guard let self, error == nil, let data, !data.isEmpty,
                  let requestText = String(data: data, encoding: .utf8) else {
                connection.cancel()
                return
            }
            self.serveRequest(requestText, over: connection)
        }
    }

    private func serveRequest(_ requestText: String, over connection: NWConnection) {
        let lines = requestText.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else {
            sendSimple(status: "400 Bad Request", body: Data(), over: connection)
            return
        }
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else {
            sendSimple(status: "400 Bad Request", body: Data(), over: connection)
            return
        }
        let method = String(parts[0]).uppercased()
        let rawPath = String(parts[1]).split(separator: "?").first.map(String.init) ?? "/"
        let decodedPath = rawPath.removingPercentEncoding ?? rawPath
        let relPath = decodedPath.hasPrefix("/") ? String(decodedPath.dropFirst()) : decodedPath

        guard let root = rootDirectory, !relPath.contains("..") else {
            sendSimple(status: "403 Forbidden", body: Data(), over: connection)
            return
        }

        let fileURL = root.appendingPathComponent(relPath)
        let fm = FileManager.default
        guard fm.fileExists(atPath: fileURL.path),
              let attrs = try? fm.attributesOfItem(atPath: fileURL.path),
              let fileSize = attrs[.size] as? UInt64 else {
            sendSimple(status: "404 Not Found", body: Data(), over: connection)
            return
        }

        let contentType = Self.mimeType(for: fileURL.pathExtension.lowercased())

        // Parse optional Range header: "Range: bytes=START-END"
        var rangeStart: UInt64 = 0
        var rangeEnd: UInt64 = fileSize > 0 ? fileSize - 1 : 0
        var isPartial = false

        for line in lines.dropFirst() {
            if line.lowercased().hasPrefix("range:") {
                let val = line.dropFirst(6).trimmingCharacters(in: .whitespaces)
                if val.lowercased().hasPrefix("bytes=") {
                    let spec = String(val.dropFirst(6))
                    let bounds = spec.split(separator: "-", omittingEmptySubsequences: false)
                    if bounds.count == 2 {
                        let sStr = String(bounds[0]).trimmingCharacters(in: .whitespaces)
                        let eStr = String(bounds[1]).trimmingCharacters(in: .whitespaces)
                        if let s = UInt64(sStr) {
                            rangeStart = min(s, fileSize > 0 ? fileSize - 1 : 0)
                            if let e = UInt64(eStr) {
                                rangeEnd = min(e, fileSize > 0 ? fileSize - 1 : 0)
                            } else {
                                rangeEnd = fileSize > 0 ? fileSize - 1 : 0
                            }
                            isPartial = true
                        }
                    }
                }
            }
        }

        if rangeStart > rangeEnd || (fileSize == 0 && isPartial) {
            sendSimple(status: "416 Range Not Satisfiable", body: Data(), over: connection)
            return
        }

        let contentLength: UInt64 = fileSize == 0 ? 0 : (rangeEnd - rangeStart + 1)
        var header = isPartial
            ? "HTTP/1.1 206 Partial Content\r\n"
            : "HTTP/1.1 200 OK\r\n"
        header += "Content-Type: \(contentType)\r\n"
        header += "Accept-Ranges: bytes\r\n"
        header += "Content-Length: \(contentLength)\r\n"
        if isPartial {
            header += "Content-Range: bytes \(rangeStart)-\(rangeEnd)/\(fileSize)\r\n"
        }
        header += "Cache-Control: no-cache\r\n"
        header += "Connection: close\r\n\r\n"

        guard let headerData = header.data(using: .utf8) else {
            connection.cancel()
            return
        }

        if method == "HEAD" || contentLength == 0 {
            connection.send(content: headerData, completion: .contentProcessed { _ in
                connection.cancel()
            })
            return
        }

        guard let fh = try? FileHandle(forReadingFrom: fileURL) else {
            sendSimple(status: "500 Internal Server Error", body: Data(), over: connection)
            return
        }
        do {
            try fh.seek(toOffset: rangeStart)
        } catch {
            try? fh.close()
            sendSimple(status: "500 Internal Server Error", body: Data(), over: connection)
            return
        }

        connection.send(content: headerData, completion: .contentProcessed { [weak self] err in
            if err != nil {
                try? fh.close()
                connection.cancel()
                return
            }
            self?.streamChunks(from: fh, remaining: contentLength, over: connection)
        })
    }

    private func streamChunks(from fh: FileHandle, remaining: UInt64, over connection: NWConnection) {
        if remaining == 0 {
            try? fh.close()
            connection.cancel()
            return
        }
        let chunkSize = Int(min(remaining, 262_144)) // 256KB chunked reads -> tiny constant RAM even for 20GB MKV
        let chunk = (try? fh.read(upToCount: chunkSize)) ?? Data()
        if chunk.isEmpty {
            try? fh.close()
            connection.cancel()
            return
        }
        let nextRemaining = remaining - UInt64(chunk.count)
        connection.send(content: chunk, completion: .contentProcessed { [weak self] err in
            if err != nil || nextRemaining == 0 {
                try? fh.close()
                connection.cancel()
                return
            }
            self?.streamChunks(from: fh, remaining: nextRemaining, over: connection)
        })
    }

    private func sendSimple(status: String, body: Data, over connection: NWConnection) {
        let header = "HTTP/1.1 \(status)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        var payload = Data(header.utf8)
        payload.append(body)
        connection.send(content: payload, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    private static func mimeType(for ext: String) -> String {
        switch ext {
        case "m3u8": return "application/vnd.apple.mpegurl"
        case "ts": return "video/mp2t"
        case "m4s", "mp4", "m4v": return "video/mp4"
        case "mov": return "video/quicktime"
        case "vtt": return "text/vtt"
        default: return "application/octet-stream"
        }
    }
}

// MARK: - Isolated 4Hz Theater Progress Store

@MainActor
final class ReWatchProgressStore: ObservableObject {
    @Published var currentTime: Double = 0
    @Published var duration: Double = 0
}

// MARK: - Re:watch Store & Chunked MKV/HLS Theater Engine

@MainActor
final class ReWatchStore: ObservableObject {
    static let shared = ReWatchStore()

    @Published var items: [ReWatchItem] = []
    @Published var activeItem: ReWatchItem? = nil
    @Published var isTheaterPresented: Bool = false
    @Published var isPlaying: Bool = false
    @Published var isPreparingStream: Bool = false
    @Published var preparingMessage: String = ""
    @Published var playbackError: String? = nil
    @Published var playbackRate: Float = 1.0
    @Published var isUsingChunkedMKVMode: Bool = false

    // WebVTT Subtitles & Multi-Episode Continuous Playback
    @Published var activeSubtitles: [WebVTTCue] = []
    @Published var subtitlesEnabled: Bool = true
    @Published var episodeQueue: [ReWatchItem] = []
    @Published var currentEpisodeIndex: Int = 0
    @Published var autoPlayNextEpisode: Bool = true

    let progress = ReWatchProgressStore()
    let player = AVPlayer()

    private let httpServer = ReWatchLocalHTTPServer()
    private var activeFFmpegSession: FFmpegSession?
    private var activeTempHLSDir: URL?
    private var activeScopedURL: URL?
    private var activeMKVSourceURL: URL?
    private var mkvSegmentOffsetSeconds: Double = 0
    private var timeObserver: Any?
    private var prepareTask: Task<Void, Never>?
    private var endObserver: NSObjectProtocol?
    private var statusObserver: NSKeyValueObservation?
    private var lastAutoPersistTime: Date = .distantPast

    private let storageKey = "rewatch_library_items_v1"

    var hasNextEpisode: Bool {
        currentEpisodeIndex + 1 < episodeQueue.count
    }

    var hasPreviousEpisode: Bool {
        currentEpisodeIndex > 0 && currentEpisodeIndex < episodeQueue.count
    }

    func currentSubtitleText(at seconds: Double) -> String? {
        guard subtitlesEnabled, !activeSubtitles.isEmpty else { return nil }
        for cue in activeSubtitles {
            if seconds >= cue.start && seconds <= cue.end {
                return cue.text
            }
            if cue.start > seconds { break }
        }
        return nil
    }

    private init() {
        loadItems()
    }

    // MARK: - CRUD & Watchlist Management

    func addLocalFiles(_ urls: [URL], autoPlayFirst: Bool = true) {
        var firstAdded: ReWatchItem?
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }

            let bookmark = try? url.bookmarkData(
                options: [],
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
            let ext = url.pathExtension.lowercased()
            let title = url.deletingPathExtension().lastPathComponent
            let series = url.deletingLastPathComponent().lastPathComponent

            if let idx = items.firstIndex(where: { $0.urlString == url.absoluteString }) {
                items[idx].bookmarkData = bookmark ?? items[idx].bookmarkData
                if firstAdded == nil { firstAdded = items[idx] }
                continue
            }

            let newItem = ReWatchItem(
                title: title.isEmpty ? url.lastPathComponent : title,
                seriesName: (series == "Documents" || series == "Downloads") ? "" : series,
                sourceKind: .localFile,
                urlString: url.absoluteString,
                bookmarkData: bookmark,
                fileExtension: ext
            )
            items.insert(newItem, at: 0)
            if firstAdded == nil { firstAdded = newItem }
        }
        saveItems()
        if autoPlayFirst, let first = firstAdded {
            openTheater(for: first)
        }
    }

    func addRemoteURL(urlString: String, title: String, seriesName: String, autoPlay: Bool = false) {
        let trimmedURL = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedURL.isEmpty else { return }
        let ext = URL(string: trimmedURL)?.pathExtension.lowercased() ?? ""
        let resolvedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallbackTitle = URL(string: trimmedURL)?.deletingPathExtension().lastPathComponent ?? trimmedURL
        let item = ReWatchItem(
            title: resolvedTitle.isEmpty ? (fallbackTitle.isEmpty ? trimmedURL : fallbackTitle) : resolvedTitle,
            seriesName: seriesName.trimmingCharacters(in: .whitespacesAndNewlines),
            sourceKind: .remoteURL,
            urlString: trimmedURL,
            fileExtension: ext
        )
        items.insert(item, at: 0)
        saveItems()
        if autoPlay {
            openTheater(for: item)
        }
    }

    func addFromReEXMedia(title: String, fileURL: URL, duration: Double) {
        if let existing = items.first(where: { $0.urlString == fileURL.absoluteString }) {
            openTheater(for: existing)
            return
        }
        let item = ReWatchItem(
            title: title,
            seriesName: "Re:EX 保存済み動画",
            sourceKind: .reexMedia,
            urlString: fileURL.absoluteString,
            fileExtension: fileURL.pathExtension.lowercased(),
            durationSeconds: duration
        )
        items.insert(item, at: 0)
        saveItems()
        openTheater(for: item)
    }

    /// Upserts a remote HTTP Range stream item into Re:watch while preserving saved resume position & watch status.
    @discardableResult
    func upsertRemoteStreamItem(
        externalKey: String?,
        title: String,
        seriesTitle: String,
        streamURL: String,
        downloadURL: String? = nil,
        subtitleURL: String? = nil,
        fileExtension: String = "mp4",
        durationSeconds: Double = 0,
        headers: [String: String]? = nil
    ) -> ReWatchItem {
        let cleanExt = fileExtension.lowercased()
        let displayTitle = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? streamURL : title

        if let idx = items.firstIndex(where: {
            (externalKey != nil && $0.externalKey == externalKey) || $0.urlString == streamURL
        }) {
            items[idx].title = displayTitle
            items[idx].seriesName = seriesTitle
            items[idx].urlString = streamURL
            items[idx].fileExtension = cleanExt
            items[idx].externalKey = externalKey
            items[idx].customHeaders = headers
            items[idx].downloadURLString = downloadURL
            items[idx].subtitleURLString = subtitleURL
            items[idx].isExpired = false
            if durationSeconds > 0 && items[idx].durationSeconds <= 1 {
                items[idx].durationSeconds = durationSeconds
            }
            saveItems()
            return items[idx]
        }

        let item = ReWatchItem(
            title: displayTitle,
            seriesName: seriesTitle,
            sourceKind: .remoteStream,
            urlString: streamURL,
            fileExtension: cleanExt,
            durationSeconds: durationSeconds,
            externalKey: externalKey,
            customHeaders: headers,
            downloadURLString: downloadURL,
            subtitleURLString: subtitleURL,
            isExpired: false
        )
        items.insert(item, at: 0)
        saveItems()
        return item
    }

    func playEpisodeQueue(_ queue: [ReWatchItem], startIndex: Int) {
        guard !queue.isEmpty else { return }
        let safeIdx = max(0, min(startIndex, queue.count - 1))
        episodeQueue = queue
        currentEpisodeIndex = safeIdx
        openTheater(for: queue[safeIdx], preserveQueue: true)
    }

    func playNextEpisode() {
        guard hasNextEpisode else { return }
        persistCurrentPosition()
        currentEpisodeIndex += 1
        let next = latestCopy(of: episodeQueue[currentEpisodeIndex])
        episodeQueue[currentEpisodeIndex] = next
        activeItem = next
        playbackError = nil
        startPlayback(for: next, resumeAt: next.status == .completed ? 0 : next.lastPositionSeconds)
    }

    func playPreviousEpisode() {
        guard hasPreviousEpisode else { return }
        persistCurrentPosition()
        currentEpisodeIndex -= 1
        let prev = latestCopy(of: episodeQueue[currentEpisodeIndex])
        episodeQueue[currentEpisodeIndex] = prev
        activeItem = prev
        playbackError = nil
        startPlayback(for: prev, resumeAt: prev.status == .completed ? 0 : prev.lastPositionSeconds)
    }

    func jumpToEpisode(index: Int) {
        guard index >= 0 && index < episodeQueue.count else { return }
        persistCurrentPosition()
        currentEpisodeIndex = index
        let target = latestCopy(of: episodeQueue[index])
        episodeQueue[index] = target
        activeItem = target
        playbackError = nil
        startPlayback(for: target, resumeAt: target.status == .completed ? 0 : target.lastPositionSeconds)
    }

    private func latestCopy(of item: ReWatchItem) -> ReWatchItem {
        items.first(where: { $0.id == item.id }) ?? item
    }

    func setStatus(_ status: ReWatchStatus, for id: String) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        items[idx].status = status
        if status == .unwatched {
            items[idx].lastPositionSeconds = 0
        }
        saveItems()
    }

    func deleteItem(id: String) {
        items.removeAll { $0.id == id }
        saveItems()
    }

    func removeCompletedItems() {
        let before = items.count
        items.removeAll { $0.status == .completed }
        saveItems()
        let removed = before - items.count
        if removed > 0 {
            ReEXToastManager.shared.show("視聴済み \(removed)件を履歴から削除しました", icon: "trash")
        }
    }

    func resetAllWatchHistory() {
        for idx in items.indices {
            items[idx].status = .unwatched
            items[idx].lastPositionSeconds = 0
            items[idx].lastWatchedAt = nil
        }
        saveItems()
        ReEXToastManager.shared.show("すべての視聴履歴・再生位置をリセットしました", icon: "arrow.counterclockwise")
    }

    func clearAllItems() {
        items.removeAll()
        saveItems()
        ReEXToastManager.shared.show("Re:watch の履歴・一覧をすべて削除しました", icon: "trash.fill")
    }

    // MARK: - Theater Playback Lifecycle

    func openTheater(for item: ReWatchItem, preserveQueue: Bool = false) {
        let fresh = latestCopy(of: item)
        if !preserveQueue {
            episodeQueue = [fresh]
            currentEpisodeIndex = 0
        }
        activeItem = fresh
        isTheaterPresented = true
        playbackError = nil
        startPlayback(for: fresh, resumeAt: fresh.status == .completed ? 0 : fresh.lastPositionSeconds)
    }

    func closeTheater() {
        persistCurrentPosition()
        cleanupPlaybackResources()
        isTheaterPresented = false
        activeItem = nil
        activeSubtitles = []
    }

    func togglePlayPause() {
        if isPlaying {
            player.pause()
            isPlaying = false
            persistCurrentPosition()
        } else {
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback, options: [])
            try? AVAudioSession.sharedInstance().setActive(true)
            player.playImmediately(atRate: playbackRate)
            isPlaying = true
        }
    }

    func setRate(_ rate: Float) {
        playbackRate = rate
        if isPlaying {
            player.rate = rate
        }
    }

    func seek(to targetSeconds: Double) {
        let clamped = max(0, min(targetSeconds, max(progress.duration, targetSeconds)))
        if isUsingChunkedMKVMode, let mkvURL = activeMKVSourceURL {
            let relative = clamped - mkvSegmentOffsetSeconds
            let loadedRangeEnd = currentLoadedBufferEnd()
            if relative >= 0 && relative <= loadedRangeEnd {
                player.seek(to: CMTime(seconds: relative, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
                progress.currentTime = clamped
            } else {
                // Jump anywhere in a multi-GB MKV by restarting chunked HLS remux cleanly from targetSeconds
                launchChunkedMKVStream(sourceURL: mkvURL, startAt: clamped)
            }
        } else {
            player.seek(to: CMTime(seconds: clamped, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
            progress.currentTime = clamped
        }
        persistCurrentPosition()
    }

    func skip(by delta: Double) {
        seek(to: progress.currentTime + delta)
    }

    private func startPlayback(for item: ReWatchItem, resumeAt: Double) {
        cleanupPlaybackResources()
        activeSubtitles = []
        isPreparingStream = true
        preparingMessage = "動画を準備中..."
        playbackError = nil
        progress.currentTime = resumeAt
        progress.duration = item.durationSeconds

        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback, options: [])
        try? AVAudioSession.sharedInstance().setActive(true)

        prepareTask = Task { [weak self] in
            guard let self else { return }

            switch item.sourceKind {
            case .remoteStream:
                await self.prepareAuthenticatedStreamPlayback(for: item, resumeAt: resumeAt)

            case .remoteURL:
                await self.prepareRemotePlayback(urlString: item.urlString, resumeAt: resumeAt)

            case .reexMedia, .localFile:
                guard let resolvedURL = self.resolveLocalFileURL(for: item) else {
                    self.isPreparingStream = false
                    self.playbackError = "ファイルにアクセスできません（SDカードが接続されているか確認し、再度ファイルを選択してください）"
                    return
                }
                await self.prepareLocalFilePlayback(url: resolvedURL, resumeAt: resumeAt)
            }
        }
    }

    private func prepareAuthenticatedStreamPlayback(for item: ReWatchItem, resumeAt: Double) async {
        preparingMessage = "HTTP Range ストリームに接続中..."
        guard let streamURL = URL(string: item.urlString) else {
            isPreparingStream = false
            playbackError = "ストリーム URL の形式が不正です"
            return
        }
        let headers = item.customHeaders ?? [:]

        // Probe HEAD to catch 410 Gone (expired) / 401 / 404 before launching AVPlayer
        var headReq = URLRequest(url: streamURL, timeoutInterval: 15)
        headReq.httpMethod = "HEAD"
        for (k, v) in headers { headReq.setValue(v, forHTTPHeaderField: k) }
        if let (_, resp) = try? await URLSession.shared.data(for: headReq),
           let http = resp as? HTTPURLResponse {
            if http.statusCode == 410 {
                if let idx = items.firstIndex(where: { $0.id == item.id }) {
                    items[idx].isExpired = true
                    saveItems()
                }
                isPreparingStream = false
                playbackError = "保存期限切れ・削除済みのため再生できません (410 Gone)"
                return
            } else if http.statusCode == 401 || http.statusCode == 403 || http.statusCode == 404 {
                isPreparingStream = false
                playbackError = "ストリームへアクセスできません (HTTP \(http.statusCode))"
                return
            }
        }

        guard !Task.isCancelled else { return }

        // Fetch WebVTT subtitles asynchronously if present
        if let subURLStr = item.subtitleURLString, let subURL = URL(string: subURLStr) {
            Task { [weak self] in
                guard let self else { return }
                var subReq = URLRequest(url: subURL, timeoutInterval: 20)
                for (k, v) in headers { subReq.setValue(v, forHTTPHeaderField: k) }
                if let (data, resp) = try? await URLSession.shared.data(for: subReq),
                   let http = resp as? HTTPURLResponse,
                   (200...299).contains(http.statusCode) {
                    let rawVTT = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
                    let parsed = WebVTTParser.parse(rawVTT)
                    await MainActor.run {
                        if self.activeItem?.id == item.id {
                            self.activeSubtitles = parsed
                        }
                    }
                }
            }
        }

        var opts: [String: Any] = [:]
        if !headers.isEmpty {
            opts["AVURLAssetHTTPHeaderFieldsKey"] = headers
        }
        let asset = AVURLAsset(url: streamURL, options: opts)
        mountDirectAVPlayer(asset: asset, resumeAt: resumeAt)
    }

    private func resolveLocalFileURL(for item: ReWatchItem) -> URL? {
        if let data = item.bookmarkData {
            var isStale = false
            if let resolved = try? URL(
                resolvingBookmarkData: data,
                options: [],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            ) {
                if resolved.startAccessingSecurityScopedResource() {
                    activeScopedURL = resolved
                }
                if isStale, let fresh = try? resolved.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
                    if let idx = items.firstIndex(where: { $0.id == item.id }) {
                        items[idx].bookmarkData = fresh
                        saveItems()
                    }
                }
                if FileManager.default.fileExists(atPath: resolved.path) {
                    return resolved
                }
            }
        }
        if let url = URL(string: item.urlString) {
            if url.startAccessingSecurityScopedResource() {
                activeScopedURL = url
            }
            if FileManager.default.fileExists(atPath: url.path) {
                return url
            }
        }
        return nil
    }

    private func prepareRemotePlayback(urlString: String, resumeAt: Double) async {
        guard let url = URL(string: urlString) else {
            isPreparingStream = false
            playbackError = "URLの形式が正しくありません"
            return
        }

        if let resolved = await ReEXExtensionRegistry.shared.resolveStream(for: url, preferVideo: true) {
            var opts: [String: Any] = [:]
            if !resolved.headers.isEmpty { opts["AVURLAssetHTTPHeaderFieldsKey"] = resolved.headers }
            if !resolved.cookies.isEmpty { opts[AVURLAssetHTTPCookiesKey] = resolved.cookies }
            mountDirectAVPlayer(asset: AVURLAsset(url: resolved.url, options: opts), resumeAt: resumeAt)
            return
        }

        mountDirectAVPlayer(asset: AVURLAsset(url: url), resumeAt: resumeAt)
    }

    private func prepareLocalFilePlayback(url: URL, resumeAt: Double) async {
        let ext = url.pathExtension.lowercased()

        // 1. Local .m3u8 playlist -> serve parent directory via chunked localhost HTTP server
        if ext == "m3u8" {
            preparingMessage = "ローカル HLS (m3u8) を分割読み込み中..."
            do {
                let port = try await httpServer.start(serving: url.deletingLastPathComponent())
                let encoded = url.lastPathComponent.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? url.lastPathComponent
                guard let localHTTP = URL(string: "http://127.0.0.1:\(port)/\(encoded)") else {
                    throw NSError(domain: "ReWatch", code: -1)
                }
                mountDirectAVPlayer(asset: AVURLAsset(url: localHTTP), resumeAt: resumeAt)
            } catch {
                isPreparingStream = false
                playbackError = "m3u8 ローカルサーバー起動エラー: \(error.localizedDescription)"
            }
            return
        }

        // 2. Native iOS containers (.mp4 / .mov / .m4v) -> verify decodability first (zero full-file copy!)
        if ["mp4", "mov", "m4v"].contains(ext) {
            preparingMessage = "動画コーデックを確認中..."
            let probe = await FFmpegService.inspectVideoPlayability(url: url)
            if probe.isPlayable {
                mountDirectAVPlayer(asset: AVURLAsset(url: url), resumeAt: resumeAt)
                return
            }
        }

        // 3. MKV / WebM / AVI / TS / undecodable MP4 -> Live on-demand chunked FFmpeg -> HLS streaming!
        let probedDur = await probeTotalDurationViaFFmpeg(url: url)
        if probedDur > 0 {
            progress.duration = probedDur
            updateStoredDuration(probedDur)
        }
        launchChunkedMKVStream(sourceURL: url, startAt: resumeAt)
    }

    private func launchChunkedMKVStream(sourceURL: URL, startAt: Double) {
        cancelActiveFFmpegAndTempHLS()
        isUsingChunkedMKVMode = true
        activeMKVSourceURL = sourceURL
        mkvSegmentOffsetSeconds = max(0, startAt)
        isPreparingStream = true
        preparingMessage = "大容量ファイル (\(sourceURL.pathExtension.uppercased())) を分割HLS読み込み中..."
        playbackError = nil

        prepareTask?.cancel()
        prepareTask = Task { [weak self] in
            guard let self else { return }
            let tempDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("ReWatchHLS_\(UUID().uuidString.lowercased())", isDirectory: true)
            do {
                try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
                self.activeTempHLSDir = tempDir
                let port = try await self.httpServer.start(serving: tempDir)

                let playlistPath = tempDir.appendingPathComponent("index.m3u8").path
                let segPattern = tempDir.appendingPathComponent("seg_%05d.ts").path
                let seekPrefix = startAt > 1.0 ? "-ss \(String(format: "%.2f", startAt)) " : ""

                // Stage 1: Ultra-fast remux stream copy (handles 10GB+ MKV in ~0.8s startup!)
                let remuxCmd = "-y \(seekPrefix)-i \"\(sourceURL.path)\" -map 0:v:0 -map 0:a:0? -c:v copy -c:a aac -b:a 192k -ac 2 -f hls -hls_time 4 -hls_list_size 0 -hls_flags independent_segments -hls_segment_filename \"\(segPattern)\" \"\(playlistPath)\""

                self.activeFFmpegSession = FFmpegKit.executeAsync(remuxCmd, withCompleteCallback: { _ in })

                let ready = await self.waitForFirstHLSSegment(in: tempDir, timeoutSeconds: 8.0)
                guard !Task.isCancelled else { return }

                if !ready {
                    // Stage 2: Hardware-accelerated VideoToolbox H.264 live HLS segmentation (for VP9/AV1/MPEG4 MKVs)
                    if self.activeFFmpegSession != nil {
                        FFmpegKit.cancel()
                    }
                    try? FileManager.default.removeItem(atPath: playlistPath)
                    self.preparingMessage = "互換H.264へリアルタイム分割変換中..."

                    let hwCmd = "-y \(seekPrefix)-i \"\(sourceURL.path)\" -map 0:v:0 -map 0:a:0? -vf \"scale='min(1920,iw)':-2,format=yuv420p\" -c:v h264_videotoolbox -b:v 5000k -c:a aac -b:a 192k -ac 2 -f hls -hls_time 4 -hls_list_size 0 -hls_flags independent_segments -hls_segment_filename \"\(segPattern)\" \"\(playlistPath)\""
                    self.activeFFmpegSession = FFmpegKit.executeAsync(hwCmd, withCompleteCallback: { _ in })

                    let hwReady = await self.waitForFirstHLSSegment(in: tempDir, timeoutSeconds: 15.0)
                    guard !Task.isCancelled else { return }
                    guard hwReady else {
                        self.isPreparingStream = false
                        self.playbackError = "この動画ファイルの分割ストリーム生成に失敗しました"
                        return
                    }
                }

                guard let streamURL = URL(string: "http://127.0.0.1:\(port)/index.m3u8") else {
                    self.isPreparingStream = false
                    self.playbackError = "ローカルHLS URLの作成に失敗しました"
                    return
                }
                self.mountDirectAVPlayer(asset: AVURLAsset(url: streamURL), resumeAt: 0, preserveChunkedMKV: true)
            } catch {
                guard !Task.isCancelled else { return }
                self.isPreparingStream = false
                self.playbackError = "分割再生の初期化に失敗: \(error.localizedDescription)"
            }
        }
    }

    private func waitForFirstHLSSegment(in dir: URL, timeoutSeconds: Double) async -> Bool {
        let playlist = dir.appendingPathComponent("index.m3u8")
        let firstSeg = dir.appendingPathComponent("seg_00000.ts")
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            if Task.isCancelled { return false }
            let fm = FileManager.default
            if fm.fileExists(atPath: playlist.path),
               fm.fileExists(atPath: firstSeg.path),
               let content = try? String(contentsOf: playlist, encoding: .utf8),
               content.contains("seg_00000.ts") {
                return true
            }
            if let sess = activeFFmpegSession,
               let rc = sess.getReturnCode(),
               !ReturnCode.isSuccess(rc) {
                return false
            }
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
        return false
    }

    private func probeTotalDurationViaFFmpeg(url: URL) async -> Double {
        let assetDur = await LibraryMaintenanceService.preciseDuration(of: url)
        if assetDur > 1 { return assetDur }
        return await Task.detached(priority: .utility) {
            let info = FFprobeKit.getMediaInformation(url.path)
            if let durStr = info?.getMediaInformation()?.getDuration(),
               let val = Double(durStr), val.isFinite, val > 0 {
                return val
            }
            return 0
        }.value
    }

    private func mountDirectAVPlayer(asset: AVURLAsset, resumeAt: Double, preserveChunkedMKV: Bool = false) {
        if !preserveChunkedMKV {
            isUsingChunkedMKVMode = false
            mkvSegmentOffsetSeconds = 0
        }
        let item = AVPlayerItem(asset: asset)
        item.preferredForwardBufferDuration = 8.0
        player.automaticallyWaitsToMinimizeStalling = true
        player.replaceCurrentItem(with: item)
        attachStatusObserver(to: item)
        attachEndObserver(to: item)
        attachTimeObserver()

        if resumeAt > 1.0 && !preserveChunkedMKV {
            player.seek(to: CMTime(seconds: resumeAt, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        }
        player.playImmediately(atRate: playbackRate)
        isPlaying = true
        isPreparingStream = false

        if let activeID = activeItem?.id, let idx = items.firstIndex(where: { $0.id == activeID }) {
            items[idx].status = .watching
            items[idx].lastWatchedAt = Date()
            saveItems()
        }
    }

    private func attachStatusObserver(to item: AVPlayerItem) {
        statusObserver?.invalidate()
        statusObserver = item.observe(\.status, options: [.new]) { [weak self] playerItem, _ in
            guard playerItem.status == .failed else { return }
            let errMsg = playerItem.error?.localizedDescription ?? "ストリーム再生に失敗しました"
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isPlaying = false
                self.isPreparingStream = false
                if self.activeItem?.sourceKind == .remoteStream {
                    self.playbackError = "AVPlayerで再生できませんでした（MKV / VP9 / AV1 / 非faststart 等）。\n下の「オフライン保存」で端末に保存すると分割HLSエンジンで再生できます。\n詳細: \(errMsg)"
                } else {
                    self.playbackError = "再生エラー: \(errMsg)"
                }
            }
        }
    }

    /// Downloads the currently active remote stream item for offline playback (also acts as fallback for MKV/VP9/AV1).
    func downloadActiveRemoteItem(destination: ReWatchDownloadDestination = .device) {
        guard let item = activeItem,
              item.sourceKind == .remoteStream else { return }
        let dlURL = item.downloadURLString ?? item.urlString
        let headers = item.customHeaders ?? [:]
        let fileName = item.fileExtension.isEmpty ? "\(item.title).mp4" : "\(item.title).\(item.fileExtension)"
        ReWatchDownloadManager.shared.enqueueDownload(
            urlString: dlURL,
            title: item.title,
            destination: destination,
            headers: headers,
            fileNameOverride: fileName,
            isDirectAuthenticatedStream: true
        )
    }

    private func attachTimeObserver() {
        if let obs = timeObserver {
            player.removeTimeObserver(obs)
            timeObserver = nil
        }
        let interval = CMTime(seconds: 0.5, preferredTimescale: 600)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let rawSec = CMTimeGetSeconds(time)
                if rawSec.isFinite && rawSec >= 0 {
                    let effective = self.isUsingChunkedMKVMode ? (self.mkvSegmentOffsetSeconds + rawSec) : rawSec
                    self.progress.currentTime = effective
                }
                if !self.isUsingChunkedMKVMode, let itemDur = self.player.currentItem?.duration {
                    let d = CMTimeGetSeconds(itemDur)
                    if d.isFinite && d > 0 && abs(self.progress.duration - d) > 0.5 {
                        self.progress.duration = d
                        self.updateStoredDuration(d)
                    }
                }
                // Auto-persist resume position every 5s so force-quit never loses progress
                let now = Date()
                if self.isPlaying && now.timeIntervalSince(self.lastAutoPersistTime) >= 5.0 {
                    self.lastAutoPersistTime = now
                    self.persistCurrentPosition()
                }
            }
        }
    }

    private func attachEndObserver(to item: AVPlayerItem) {
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isPlaying = false
                if let activeID = self.activeItem?.id, let idx = self.items.firstIndex(where: { $0.id == activeID }) {
                    self.items[idx].status = .completed
                    self.items[idx].lastPositionSeconds = self.progress.duration
                    self.saveItems()
                }
                if self.autoPlayNextEpisode && self.hasNextEpisode {
                    ReEXToastManager.shared.show("次のエピソードを再生します...", icon: "forward.end.fill")
                    self.playNextEpisode()
                }
            }
        }
    }

    private func currentLoadedBufferEnd() -> Double {
        guard let ranges = player.currentItem?.loadedTimeRanges, !ranges.isEmpty else { return 0 }
        var maxEnd: Double = 0
        for val in ranges {
            let r = val.timeRangeValue
            let end = CMTimeGetSeconds(CMTimeAdd(r.start, r.duration))
            if end.isFinite { maxEnd = max(maxEnd, end) }
        }
        return maxEnd
    }

    private func updateStoredDuration(_ dur: Double) {
        guard let activeID = activeItem?.id, let idx = items.firstIndex(where: { $0.id == activeID }) else { return }
        if abs(items[idx].durationSeconds - dur) > 1.0 {
            items[idx].durationSeconds = dur
            saveItems()
        }
    }

    private func persistCurrentPosition() {
        guard let activeID = activeItem?.id, let idx = items.firstIndex(where: { $0.id == activeID }) else { return }
        items[idx].lastPositionSeconds = progress.currentTime
        if progress.duration > 0 {
            items[idx].durationSeconds = progress.duration
            if progress.currentTime >= progress.duration - 15 {
                items[idx].status = .completed
            } else if progress.currentTime > 3 {
                items[idx].status = .watching
            }
        }
        items[idx].lastWatchedAt = Date()
        saveItems()
    }

    private func cancelActiveFFmpegAndTempHLS() {
        if activeFFmpegSession != nil {
            FFmpegKit.cancel()
            activeFFmpegSession = nil
        }
        httpServer.stop()
        if let dir = activeTempHLSDir {
            try? FileManager.default.removeItem(at: dir)
            activeTempHLSDir = nil
        }
    }

    private func cleanupPlaybackResources() {
        prepareTask?.cancel()
        prepareTask = nil
        statusObserver?.invalidate()
        statusObserver = nil
        if let obs = timeObserver {
            player.removeTimeObserver(obs)
            timeObserver = nil
        }
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        player.pause()
        player.replaceCurrentItem(with: nil)
        isPlaying = false
        isPreparingStream = false
        isUsingChunkedMKVMode = false
        activeMKVSourceURL = nil
        mkvSegmentOffsetSeconds = 0
        cancelActiveFFmpegAndTempHLS()
        if let scoped = activeScopedURL {
            scoped.stopAccessingSecurityScopedResource()
            activeScopedURL = nil
        }
    }

    private var itemsFileURL: URL {
        AppPathConfig.shared.fileURL(in: .rewatchData, fileName: "library.json")
    }

    private func loadItems() {
        if let data = try? Data(contentsOf: itemsFileURL),
           let decoded = try? JSONDecoder().decode([ReWatchItem].self, from: data) {
            items = decoded
            return
        }
        if let data = UserDefaults.standard.data(forKey: storageKey),
           let decoded = try? JSONDecoder().decode([ReWatchItem].self, from: data) {
            items = decoded
            saveItems()
        }
    }

    private func saveItems() {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(items) {
            try? data.write(to: itemsFileURL, options: .atomic)
            UserDefaults.standard.set(data, forKey: storageKey)
        }
    }
}
