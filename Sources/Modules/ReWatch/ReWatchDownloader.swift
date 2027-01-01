// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import ffmpegkit

// MARK: - Re:watch Resumable Background Download Models

enum ReWatchDownloadDestination: String, Codable, CaseIterable, Identifiable {
    case device = "本体 (Re:watch)"
    case sdCard = "SDカード / 外部フォルダ"
    var id: String { rawValue }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self)) ?? ""
        self = ReWatchDownloadDestination(rawValue: raw) ?? .device
    }
}

enum ReWatchDownloadState: String, Codable {
    case downloading
    case paused
    case completed
    case failed
    case cancelled

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self)) ?? ""
        self = ReWatchDownloadState(rawValue: raw) ?? .paused
    }
}

struct ReWatchDownloadJob: Identifiable, Codable, Equatable {
    var id: String = "rwdl-\(UUID().uuidString.lowercased())"
    var title: String
    var sourceURLString: String
    var resolvedStreamURL: String? = nil
    var resolvedHeaders: [String: String] = [:]
    var fileName: String
    var destination: ReWatchDownloadDestination
    var state: ReWatchDownloadState = .downloading
    var bytesDownloaded: Int64 = 0
    var totalBytes: Int64 = 0
    var progress: Double = 0
    var statusText: String = "準備中..."
    var errorMessage: String? = nil
    var savedFilePath: String? = nil
    var createdAt: Date = Date()

    enum CodingKeys: String, CodingKey {
        case id, title, sourceURLString, resolvedStreamURL, resolvedHeaders, fileName
        case destination, state, bytesDownloaded, totalBytes, progress, statusText
        case errorMessage, savedFilePath, createdAt
    }

    init(
        id: String = "rwdl-\(UUID().uuidString.lowercased())",
        title: String,
        sourceURLString: String,
        resolvedStreamURL: String? = nil,
        resolvedHeaders: [String: String] = [:],
        fileName: String,
        destination: ReWatchDownloadDestination,
        state: ReWatchDownloadState = .downloading,
        bytesDownloaded: Int64 = 0,
        totalBytes: Int64 = 0,
        progress: Double = 0,
        statusText: String = "準備中...",
        errorMessage: String? = nil,
        savedFilePath: String? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.sourceURLString = sourceURLString
        self.resolvedStreamURL = resolvedStreamURL
        self.resolvedHeaders = resolvedHeaders
        self.fileName = fileName
        self.destination = destination
        self.state = state
        self.bytesDownloaded = bytesDownloaded
        self.totalBytes = totalBytes
        self.progress = progress
        self.statusText = statusText
        self.errorMessage = errorMessage
        self.savedFilePath = savedFilePath
        self.createdAt = createdAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(String.self, forKey: .id)) ?? "rwdl-\(UUID().uuidString.lowercased())"
        title = (try? c.decodeIfPresent(String.self, forKey: .title)) ?? "Untitled"
        sourceURLString = (try? c.decodeIfPresent(String.self, forKey: .sourceURLString)) ?? ""
        resolvedStreamURL = try? c.decodeIfPresent(String.self, forKey: .resolvedStreamURL)
        resolvedHeaders = (try? c.decodeIfPresent([String: String].self, forKey: .resolvedHeaders)) ?? [:]
        fileName = (try? c.decodeIfPresent(String.self, forKey: .fileName)) ?? "video.mp4"
        destination = (try? c.decodeIfPresent(ReWatchDownloadDestination.self, forKey: .destination)) ?? .device
        state = (try? c.decodeIfPresent(ReWatchDownloadState.self, forKey: .state)) ?? .paused
        bytesDownloaded = (try? c.decodeIfPresent(Int64.self, forKey: .bytesDownloaded)) ?? 0
        totalBytes = (try? c.decodeIfPresent(Int64.self, forKey: .totalBytes)) ?? 0
        progress = (try? c.decodeIfPresent(Double.self, forKey: .progress)) ?? 0
        statusText = (try? c.decodeIfPresent(String.self, forKey: .statusText)) ?? "準備中..."
        errorMessage = try? c.decodeIfPresent(String.self, forKey: .errorMessage)
        savedFilePath = try? c.decodeIfPresent(String.self, forKey: .savedFilePath)
        createdAt = (try? c.decodeIfPresent(Date.self, forKey: .createdAt)) ?? Date()
    }
}

// MARK: - Resumable Background Download Manager (Direct HTTP Range + HLS .m3u8 + Resolver Plugins)

@MainActor
final class ReWatchDownloadManager: ObservableObject {
    static let shared = ReWatchDownloadManager()

    @Published var jobs: [ReWatchDownloadJob] = []
    @Published var sdDestinationURL: URL? = nil

    private var activeTasks: [String: Task<Void, Never>] = [:]
    private var activeSDScopedURL: URL? = nil
    private var downloadsDir: URL {
        AppPathConfig.shared.directoryURL(for: .rewatchDownloads)
    }
    private var jobsFileURL: URL {
        AppPathConfig.shared.fileURL(in: .rewatchData, fileName: "jobs.json")
    }
    private let sdBookmarkKey = "rewatch_download_sd_folder_bookmark_v1"

    var hasActiveDownloads: Bool {
        jobs.contains { $0.state == .downloading }
    }

    private init() {
        _ = downloadsDir
        let legacyJobs = downloadsDir.appendingPathComponent("jobs.json")
        if FileManager.default.fileExists(atPath: legacyJobs.path),
           !FileManager.default.fileExists(atPath: jobsFileURL.path) {
            try? FileManager.default.moveItem(at: legacyJobs, to: jobsFileURL)
        }
        restoreSDDestinationIfSaved()
        loadJobs()
    }

    // MARK: - SD Card Destination Bookmark

    func setSDDestination(_ folderURL: URL) {
        if let prev = activeSDScopedURL, prev != folderURL {
            prev.stopAccessingSecurityScopedResource()
            activeSDScopedURL = nil
        }
        if folderURL.startAccessingSecurityScopedResource() {
            activeSDScopedURL = folderURL
        }
        if let bookmark = try? folderURL.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
            UserDefaults.standard.set(bookmark, forKey: sdBookmarkKey)
        }
        sdDestinationURL = folderURL
        ReEXToastManager.shared.show("Re:watch 保存先SD「\(folderURL.lastPathComponent)」を設定しました", icon: "externaldrive.fill")
    }

    func restoreSDDestinationIfSaved() {
        guard let data = UserDefaults.standard.data(forKey: sdBookmarkKey) else { return }
        var isStale = false
        guard let resolved = try? URL(
            resolvingBookmarkData: data,
            options: [],
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        ) else { return }
        if resolved.startAccessingSecurityScopedResource() {
            activeSDScopedURL = resolved
        }
        if isStale, let fresh = try? resolved.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
            UserDefaults.standard.set(fresh, forKey: sdBookmarkKey)
        }
        if FileManager.default.fileExists(atPath: resolved.path) {
            sdDestinationURL = resolved
        }
    }

    func clearSDDestination() {
        if let prev = activeSDScopedURL {
            prev.stopAccessingSecurityScopedResource()
            activeSDScopedURL = nil
        }
        UserDefaults.standard.removeObject(forKey: sdBookmarkKey)
        sdDestinationURL = nil
    }

    // MARK: - Job Controls (Start / Pause / Resume / Cancel / Delete)

    func enqueueDownload(
        urlString: String,
        title: String,
        destination: ReWatchDownloadDestination,
        headers: [String: String] = [:],
        fileNameOverride: String? = nil,
        knownTotalBytes: Int64 = 0,
        isDirectAuthenticatedStream: Bool = false
    ) {
        let trimmedURL = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedURL.isEmpty else { return }

        if destination == .sdCard && sdDestinationURL == nil {
            ReEXToastManager.shared.show("先に保存先のSDカードフォルダを選択してください", icon: "externaldrive.badge.exclamationmark")
            return
        }

        let parsed = URL(string: trimmedURL)
        let guessedName = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? (parsed?.deletingPathExtension().lastPathComponent.isEmpty == false
                ? parsed!.deletingPathExtension().lastPathComponent
                : "ReWatch_\(Int(Date().timeIntervalSince1970))")
            : title.trimmingCharacters(in: .whitespacesAndNewlines)

        let fileName: String
        if let overrideName = fileNameOverride?.trimmingCharacters(in: .whitespacesAndNewlines), !overrideName.isEmpty {
            let ext = (overrideName as NSString).pathExtension
            let stem = (overrideName as NSString).deletingPathExtension
            let safeStem = Self.sanitizeFileName(stem)
            fileName = ext.isEmpty ? safeStem : "\(safeStem).\(ext)"
        } else {
            let rawExt = (parsed?.pathExtension ?? "").lowercased()
            let allowedDirectExts: Set<String> = ["mp4", "mkv", "mov", "m4v", "webm", "ts", "avi"]
            let ext = allowedDirectExts.contains(rawExt) ? rawExt : "mp4"
            let safeBase = Self.sanitizeFileName(guessedName)
            fileName = "\(safeBase).\(ext)"
        }

        let useDirect = isDirectAuthenticatedStream || !headers.isEmpty
        let job = ReWatchDownloadJob(
            title: guessedName,
            sourceURLString: trimmedURL,
            resolvedStreamURL: useDirect ? trimmedURL : nil,
            resolvedHeaders: headers,
            fileName: fileName,
            destination: destination,
            state: .downloading,
            totalBytes: knownTotalBytes,
            statusText: useDirect ? "接続中 (Rangeレジューム対応)..." : "リンクを解析中..."
        )
        jobs.insert(job, at: 0)
        saveJobs()
        ReEXToastManager.shared.show("「\(guessedName)」の保存を開始しました（他アプリ切替でも継続）", icon: "arrow.down.circle.fill")
        startWorker(for: job.id)
    }

    func pause(jobID: String) {
        activeTasks[jobID]?.cancel()
        activeTasks[jobID] = nil
        if let idx = jobs.firstIndex(where: { $0.id == jobID }) {
            jobs[idx].state = .paused
            jobs[idx].statusText = "一時停止中（続きから再開可能）"
            saveJobs()
        }
    }

    func resume(jobID: String) {
        guard let idx = jobs.firstIndex(where: { $0.id == jobID }) else { return }
        guard jobs[idx].state != .downloading && jobs[idx].state != .completed else { return }
        jobs[idx].state = .downloading
        jobs[idx].errorMessage = nil
        jobs[idx].statusText = "続きから再開中..."
        saveJobs()
        startWorker(for: jobID)
    }

    func cancelAndRemove(jobID: String) {
        activeTasks[jobID]?.cancel()
        activeTasks[jobID] = nil
        cleanupTempArtifacts(for: jobID)
        jobs.removeAll { $0.id == jobID }
        saveJobs()
    }

    func clearFinishedJobs() {
        jobs.removeAll { $0.state == .completed || $0.state == .cancelled }
        saveJobs()
    }

    // MARK: - Core Streaming & Resumable Worker

    private func partFileURL(for jobID: String) -> URL {
        downloadsDir.appendingPathComponent("\(jobID).part")
    }

    private func hlsWorkDir(for jobID: String) -> URL {
        downloadsDir.appendingPathComponent("hls_\(jobID)", isDirectory: true)
    }

    private func cleanupTempArtifacts(for jobID: String) {
        let fm = FileManager.default
        try? fm.removeItem(at: partFileURL(for: jobID))
        try? fm.removeItem(at: hlsWorkDir(for: jobID))
    }

    private func startWorker(for jobID: String) {
        activeTasks[jobID]?.cancel()
        activeTasks[jobID] = Task { [weak self] in
            guard let self else { return }
            await self.executeJob(jobID: jobID)
            self.activeTasks[jobID] = nil
        }
    }

    private func executeJob(jobID: String) async {
        guard let startJob = jobs.first(where: { $0.id == jobID }) else { return }
        let bgID = UIApplication.shared.beginBackgroundTask(withName: "ReWatchDL-\(jobID)") {}
        defer {
            if bgID != .invalid {
                UIApplication.shared.endBackgroundTask(bgID)
            }
        }

        do {
            var targetURLString = startJob.resolvedStreamURL ?? startJob.sourceURLString
            var headers = startJob.resolvedHeaders

            guard let initialURL = URL(string: targetURLString) else {
                throw NSError(domain: "ReWatchDL", code: -1, userInfo: [NSLocalizedDescriptionKey: "URLの形式が正しくありません"])
            }

            // Step 1: Consult any registered media resolver extension when URL is not a direct file/m3u8
            let ext = initialURL.pathExtension.lowercased()
            let isLikelyDirect = ["mp4", "mkv", "mov", "m4v", "webm", "ts", "avi", "m3u8"].contains(ext)
            if !isLikelyDirect && startJob.resolvedStreamURL == nil {
                if let resolved = await ReEXExtensionRegistry.shared.resolveStream(for: initialURL, preferVideo: true) {
                    targetURLString = resolved.url.absoluteString
                    headers = resolved.headers
                    updateJob(jobID) {
                        $0.resolvedStreamURL = targetURLString
                        $0.resolvedHeaders = headers
                    }
                }
            }

            if Task.isCancelled { return }
            guard let finalURL = URL(string: targetURLString) else {
                throw NSError(domain: "ReWatchDL", code: -2, userInfo: [NSLocalizedDescriptionKey: "ストリームURLの取得に失敗しました"])
            }

            let tempCompletedFile: URL
            let isHLS = finalURL.pathExtension.lowercased() == "m3u8" || finalURL.absoluteString.lowercased().contains(".m3u8")

            if isHLS {
                tempCompletedFile = try await downloadHLSResumable(jobID: jobID, playlistURL: finalURL, headers: headers)
            } else {
                tempCompletedFile = try await downloadDirectHTTPResumable(jobID: jobID, url: finalURL, headers: headers)
            }

            if Task.isCancelled { return }

            // Step 2: Move completed file into final destination (Device or SD Card)
            guard let currentJob = jobs.first(where: { $0.id == jobID }) else { return }
            updateJob(jobID) {
                $0.statusText = currentJob.destination == .sdCard ? "SDカードへ書き出し中..." : "保存を完了中..."
            }

            let finalSavedURL = try moveToFinalDestination(
                tempFile: tempCompletedFile,
                fileName: currentJob.fileName,
                destination: currentJob.destination
            )

            cleanupTempArtifacts(for: jobID)

            let finalSize = (try? FileManager.default.attributesOfItem(atPath: finalSavedURL.path)[.size] as? Int64) ?? currentJob.bytesDownloaded
            updateJob(jobID) {
                $0.state = .completed
                $0.progress = 1.0
                $0.bytesDownloaded = max($0.bytesDownloaded, finalSize)
                $0.totalBytes = max($0.totalBytes, finalSize)
                $0.savedFilePath = finalSavedURL.path
                $0.statusText = currentJob.destination == .sdCard ? "SDカードへ保存完了" : "本体へ保存完了"
            }

            // Auto-register into Re:watch theater library so user can watch immediately!
            ReWatchStore.shared.addLocalFiles([finalSavedURL], autoPlayFirst: false)
            ReEXToastManager.shared.show("Re:watch 保存完了「\(currentJob.title)」", icon: "checkmark.circle.fill")
        } catch is CancellationError {
            if let idx = jobs.firstIndex(where: { $0.id == jobID }), jobs[idx].state == .downloading {
                jobs[idx].state = .paused
                jobs[idx].statusText = "一時停止中（続きから再開可能）"
                saveJobs()
            }
        } catch {
            if (error as? URLError)?.code == .cancelled {
                if let idx = jobs.firstIndex(where: { $0.id == jobID }), jobs[idx].state == .downloading {
                    jobs[idx].state = .paused
                    jobs[idx].statusText = "一時停止中（続きから再開可能）"
                    saveJobs()
                }
                return
            }
            updateJob(jobID) {
                $0.state = .failed
                $0.errorMessage = error.localizedDescription
                $0.statusText = "中断: \(error.localizedDescription)（再開できます）"
            }
        }
    }

    // MARK: - Resumable Direct HTTP Range Streaming Downloader

    private func downloadDirectHTTPResumable(jobID: String, url: URL, headers: [String: String]) async throws -> URL {
        let partURL = partFileURL(for: jobID)
        let fm = FileManager.default
        var existingBytes: Int64 = 0
        if fm.fileExists(atPath: partURL.path),
           let attrs = try? fm.attributesOfItem(atPath: partURL.path),
           let sz = attrs[.size] as? Int64, sz > 0 {
            existingBytes = sz
        }

        var req = URLRequest(url: url, timeoutInterval: 60)
        req.httpMethod = "GET"
        if headers["User-Agent"] == nil {
            req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
        }
        for (k, v) in headers {
            req.setValue(v, forHTTPHeaderField: k)
        }
        if existingBytes > 0 {
            req.setValue("bytes=\(existingBytes)-", forHTTPHeaderField: "Range")
        }

        updateJob(jobID) {
            $0.bytesDownloaded = existingBytes
            $0.statusText = existingBytes > 0
                ? "続きからダウンロード中 (\(Self.formatBytes(existingBytes))〜)..."
                : "ダウンロード中..."
        }

        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 3600 * 6
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }

        let (asyncBytes, response) = try await session.bytes(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw NSError(domain: "ReWatchDL", code: -3, userInfo: [NSLocalizedDescriptionKey: "無効なサーバー応答"])
        }

        // If server ignored Range (200 instead of 206), restart from 0 cleanly
        if http.statusCode == 410 {
            throw NSError(domain: "ReWatchDL", code: 410, userInfo: [NSLocalizedDescriptionKey: "保存期限切れ・削除済みです (410 Gone)"])
        } else if http.statusCode == 200 {
            existingBytes = 0
            try? fm.removeItem(at: partURL)
        } else if http.statusCode == 416 && existingBytes > 0 {
            // Range already satisfied -> file is already complete!
            return partURL
        } else if !(200...299).contains(http.statusCode) {
            throw NSError(domain: "ReWatchDL", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: "HTTP \(http.statusCode)"])
        }

        // Compute total file size
        var totalSize: Int64 = 0
        if http.statusCode == 206,
           let cr = http.value(forHTTPHeaderField: "Content-Range"),
           let slashIdx = cr.lastIndex(of: "/"),
           let parsedTotal = Int64(cr[cr.index(after: slashIdx)...]) {
            totalSize = parsedTotal
        } else if http.expectedContentLength > 0 {
            totalSize = existingBytes + http.expectedContentLength
        }

        // Infer filename extension from Content-Type if needed
        if let ct = http.value(forHTTPHeaderField: "Content-Type")?.lowercased() {
            if ct.contains("matroska") {
                updateJob(jobID) {
                    if !$0.fileName.lowercased().hasSuffix(".mkv") {
                        $0.fileName = ($0.fileName as NSString).deletingPathExtension + ".mkv"
                    }
                }
            } else if ct.contains("mpegurl") {
                // Redirected to an HLS playlist!
                return try await downloadHLSResumable(jobID: jobID, playlistURL: http.url ?? url, headers: headers)
            }
        }

        if !fm.fileExists(atPath: partURL.path) {
            fm.createFile(atPath: partURL.path, contents: nil)
        }
        let handle = try FileHandle(forWritingTo: partURL)
        defer { try? handle.close() }
        try handle.seekToEnd()

        var downloaded = existingBytes
        var buffer = Data()
        buffer.reserveCapacity(65_536)
        var lastUIUpdate = CFAbsoluteTimeGetCurrent()

        for try await byte in asyncBytes {
            if Task.isCancelled {
                if !buffer.isEmpty {
                    try handle.write(contentsOf: buffer)
                    downloaded += Int64(buffer.count)
                    buffer.removeAll(keepingCapacity: false)
                }
                updateJob(jobID) {
                    $0.bytesDownloaded = downloaded
                    $0.totalBytes = totalSize
                    $0.progress = totalSize > 0 ? min(0.99, Double(downloaded) / Double(totalSize)) : 0
                }
                throw CancellationError()
            }

            buffer.append(byte)
            if buffer.count >= 65_536 {
                try handle.write(contentsOf: buffer)
                downloaded += Int64(buffer.count)
                buffer.removeAll(keepingCapacity: true)

                let now = CFAbsoluteTimeGetCurrent()
                if now - lastUIUpdate >= 0.35 {
                    lastUIUpdate = now
                    let dlSnap = downloaded
                    let totSnap = totalSize
                    updateJob(jobID) {
                        $0.bytesDownloaded = dlSnap
                        $0.totalBytes = totSnap
                        $0.progress = totSnap > 0 ? min(0.99, Double(dlSnap) / Double(totSnap)) : 0
                        if totSnap > 0 {
                            $0.statusText = "\(Self.formatBytes(dlSnap)) / \(Self.formatBytes(totSnap)) (\(Int($0.progress * 100))%)"
                        } else {
                            $0.statusText = "\(Self.formatBytes(dlSnap)) 受信済み..."
                        }
                    }
                }
            }
        }

        if !buffer.isEmpty {
            try handle.write(contentsOf: buffer)
            downloaded += Int64(buffer.count)
        }

        updateJob(jobID) {
            $0.bytesDownloaded = downloaded
            $0.totalBytes = max(totalSize, downloaded)
            $0.progress = 0.99
        }
        return partURL
    }

    // MARK: - Resumable HLS (.m3u8) Segment Downloader + Lossless FFmpeg Remux

    private func downloadHLSResumable(jobID: String, playlistURL: URL, headers: [String: String]) async throws -> URL {
        let workDir = hlsWorkDir(for: jobID)
        let fm = FileManager.default
        try fm.createDirectory(at: workDir, withIntermediateDirectories: true)

        updateJob(jobID) { $0.statusText = "HLS (m3u8) プレイリストを取得中..." }

        let (mediaPlaylistURL, playlistText) = try await fetchResolvedHLSPlaylist(url: playlistURL, headers: headers)
        let lines = playlistText.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }

        var segmentURLs: [URL] = []
        for line in lines where !line.isEmpty && !line.hasPrefix("#") {
            if let segURL = URL(string: line, relativeTo: mediaPlaylistURL)?.absoluteURL {
                segmentURLs.append(segURL)
            }
        }

        guard !segmentURLs.isEmpty else {
            throw NSError(domain: "ReWatchDL", code: -4, userInfo: [NSLocalizedDescriptionKey: "m3u8 内のセグメントが見つかりません"])
        }

        let total = segmentURLs.count
        var totalWrittenBytes: Int64 = 0
        var concatListLines: [String] = []

        for (idx, segURL) in segmentURLs.enumerated() {
            if Task.isCancelled { throw CancellationError() }

            let segFile = workDir.appendingPathComponent(String(format: "seg_%05d.ts", idx))
            concatListLines.append("file '\(segFile.path.replacingOccurrences(of: "'", with: "'\\''"))'")

            if fm.fileExists(atPath: segFile.path),
               let sz = (try? fm.attributesOfItem(atPath: segFile.path)[.size] as? Int64), sz > 0 {
                // Already downloaded in a previous run -> instant resume skip!
                totalWrittenBytes += sz
            } else {
                var req = URLRequest(url: segURL, timeoutInterval: 45)
                for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
                let (data, resp) = try await URLSession.shared.data(for: req)
                if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                    throw NSError(domain: "ReWatchDL", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: "セグメント取得失敗 (HTTP \(http.statusCode))"])
                }
                try data.write(to: segFile, options: .atomic)
                totalWrittenBytes += Int64(data.count)
            }

            if idx == 0 || idx % 2 == 0 || idx == total - 1 {
                let ratio = Double(idx + 1) / Double(total)
                let bytesSnap = totalWrittenBytes
                updateJob(jobID) {
                    $0.bytesDownloaded = bytesSnap
                    $0.progress = ratio * 0.92
                    $0.statusText = "HLS 分割保存中 (\(idx + 1)/\(total) ・ \(Self.formatBytes(bytesSnap)))"
                }
            }
        }

        if Task.isCancelled { throw CancellationError() }

        // Lossless concat remux into clean MP4
        let listFile = workDir.appendingPathComponent("concat.txt")
        try concatListLines.joined(separator: "\n").write(to: listFile, atomically: true, encoding: .utf8)
        let outMP4 = workDir.appendingPathComponent("output.mp4")

        updateJob(jobID) {
            $0.progress = 0.95
            $0.statusText = "MP4 へ高速結合中..."
        }

        try await FFmpegSerialGate.shared.run {
            let cmd = "-y -f concat -safe 0 -i \"\(listFile.path)\" -c copy -bsf:a aac_adtstoasc -movflags +faststart \"\(outMP4.path)\""
            let session: FFmpegSession? = FFmpegKit.execute(cmd)
            if !ReturnCode.isSuccess(session?.getReturnCode()) {
                let fallback = "-y -f concat -safe 0 -i \"\(listFile.path)\" -c copy -movflags +faststart \"\(outMP4.path)\""
                let fbSess: FFmpegSession? = FFmpegKit.execute(fallback)
                guard ReturnCode.isSuccess(fbSess?.getReturnCode()) else {
                    throw FFmpegServiceError.executionFailed("HLSセグメントのMP4結合に失敗しました")
                }
            }
        }
        return outMP4
    }

    private func fetchResolvedHLSPlaylist(url: URL, headers: [String: String]) async throws -> (URL, String) {
        var req = URLRequest(url: url, timeoutInterval: 30)
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        let (data, _) = try await URLSession.shared.data(for: req)
        guard let text = String(data: data, encoding: .utf8) else {
            throw NSError(domain: "ReWatchDL", code: -5, userInfo: [NSLocalizedDescriptionKey: "m3u8 の読み込みに失敗しました"])
        }
        // If master playlist, pick highest-bandwidth variant
        if text.contains("#EXT-X-STREAM-INF") {
            let lines = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            var bestBW = -1
            var bestURL: URL? = nil
            var pendingBW = 0
            for line in lines {
                if line.hasPrefix("#EXT-X-STREAM-INF") {
                    if let range = line.range(of: "BANDWIDTH=") {
                        let tail = line[range.upperBound...]
                        let digits = tail.prefix { $0.isNumber }
                        pendingBW = Int(digits) ?? 0
                    }
                } else if !line.isEmpty && !line.hasPrefix("#") {
                    if pendingBW >= bestBW, let variant = URL(string: line, relativeTo: url)?.absoluteURL {
                        bestBW = pendingBW
                        bestURL = variant
                    }
                }
            }
            if let bestURL {
                var vReq = URLRequest(url: bestURL, timeoutInterval: 30)
                for (k, v) in headers { vReq.setValue(v, forHTTPHeaderField: k) }
                let (vData, _) = try await URLSession.shared.data(for: vReq)
                if let vText = String(data: vData, encoding: .utf8) {
                    return (bestURL, vText)
                }
            }
        }
        return (url, text)
    }

    // MARK: - Destination Write (Device or SD Card)

    private func moveToFinalDestination(tempFile: URL, fileName: String, destination: ReWatchDownloadDestination) throws -> URL {
        let fm = FileManager.default
        let targetDir: URL
        var scopedDest: URL? = nil

        switch destination {
        case .device:
            targetDir = downloadsDir
        case .sdCard:
            guard let sdDir = sdDestinationURL else {
                throw NSError(domain: "ReWatchDL", code: -6, userInfo: [NSLocalizedDescriptionKey: "SDカード保存先が未設定です"])
            }
            if sdDir.startAccessingSecurityScopedResource() {
                scopedDest = sdDir
            }
            targetDir = sdDir
        }
        defer {
            if let scopedDest {
                scopedDest.stopAccessingSecurityScopedResource()
            }
        }

        let uniqueDest = uniqueDestinationURL(in: targetDir, preferredName: fileName)
        if destination == .device {
            try fm.moveItem(at: tempFile, to: uniqueDest)
        } else {
            // Cross-volume SD card writes must copy rather than move
            try fm.copyItem(at: tempFile, to: uniqueDest)
            try? fm.removeItem(at: tempFile)
        }
        return uniqueDest
    }

    private func uniqueDestinationURL(in dir: URL, preferredName: String) -> URL {
        let fm = FileManager.default
        let candidate = dir.appendingPathComponent(preferredName)
        if !fm.fileExists(atPath: candidate.path) { return candidate }
        let stem = candidate.deletingPathExtension().lastPathComponent
        let ext = candidate.pathExtension
        for i in 2...999 {
            let next = dir.appendingPathComponent(ext.isEmpty ? "\(stem)_\(i)" : "\(stem)_\(i).\(ext)")
            if !fm.fileExists(atPath: next.path) { return next }
        }
        return dir.appendingPathComponent("\(UUID().uuidString).\(ext.isEmpty ? "mp4" : ext)")
    }

    private func updateJob(_ id: String, mutate: (inout ReWatchDownloadJob) -> Void) {
        guard let idx = jobs.firstIndex(where: { $0.id == id }) else { return }
        mutate(&jobs[idx])
        saveJobs()
    }

    private func loadJobs() {
        guard let data = try? Data(contentsOf: jobsFileURL),
              var decoded = try? JSONDecoder().decode([ReWatchDownloadJob].self, from: data) else {
            return
        }
        // Any job interrupted by app termination becomes `.paused` so the user can resume it with one tap!
        for i in decoded.indices where decoded[i].state == .downloading {
            decoded[i].state = .paused
            decoded[i].statusText = "中断済み（続きから再開できます）"
        }
        jobs = decoded
    }

    private func saveJobs() {
        if let data = try? JSONEncoder().encode(jobs) {
            try? data.write(to: jobsFileURL, options: .atomic)
        }
    }

    private static func sanitizeFileName(_ raw: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:*?\"<>|\n\r\t")
        let clean = raw.components(separatedBy: bad).joined(separator: "_").trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        return clean.isEmpty ? "ReWatchVideo" : String(clean.prefix(80))
    }

    static func formatBytes(_ bytes: Int64) -> String {
        let f = ByteCountFormatter()
        f.allowedUnits = [.useKB, .useMB, .useGB]
        f.countStyle = .file
        return f.string(fromByteCount: max(0, bytes))
    }
}
