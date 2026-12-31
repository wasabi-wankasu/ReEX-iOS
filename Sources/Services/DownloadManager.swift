// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import Combine
import Foundation
import SwiftData
import UIKit

enum DownloadMode: String, CaseIterable, Identifiable {
    case audio = "音声のみ"
    case video = "動画"
    var id: String { rawValue }
}

enum VideoQualityOption: String, CaseIterable, Identifiable {
    case best = "最高画質 (自動)"
    case p2160 = "2160p (4K)"
    case p1440 = "1440p (2K)"
    case p1080 = "1080p (Full HD)"
    case p720 = "720p (HD)"
    case p480 = "480p (SD)"

    var id: String { rawValue }

    var maxHeight: Int? {
        switch self {
        case .best: return nil
        case .p2160: return 2160
        case .p1440: return 1440
        case .p1080: return 1080
        case .p720: return 720
        case .p480: return 480
        }
    }
}

enum AudioOutputFormat: String, CaseIterable, Identifiable {
    case flacLossless = "FLAC (最高音質・ロスレス)"
    case mp3High = "MP3 (320kbps)"
    case m4aBest = "M4A (オリジナル最高音質)"
    case wavLossless = "WAV (非圧縮)"

    var id: String { rawValue }
}

struct DownloadJob: Identifiable {
    let id: String
    var title: String
    var url: String
    var platform: MediaSourcePlatform
    var mode: DownloadMode
    var videoQuality: VideoQualityOption
    var audioFormat: AudioOutputFormat
    var targetFolderUID: String?
    var targetPlaylistUID: String?
    var progress: Double = 0
    var statusText: String = "待機中"
    var isCompleted: Bool = false
    var errorMessage: String?
}

@MainActor
final class DownloadManager: ObservableObject {
    private struct QueuedEntry {
        let jobID: String
        let id: String
        let title: String
        let artist: String
        let webpageURL: String
        let duration: Double
        let thumbnailURL: URL?
        let platform: MediaSourcePlatform
    }

    @Published var jobs: [DownloadJob] = []
    @Published var isFetchingMetadata: Bool = false
    @Published var lastError: String?

    private var modelContext: ModelContext?
    private var pendingQueue: [QueuedEntry] = []
    private var jobPayloads: [String: QueuedEntry] = [:]
    private var isWorkerRunning: Bool = false
    private var currentJobID: String?
    private var currentTask: Task<Void, Never>?

    var activeJobCount: Int {
        jobs.filter { !$0.isCompleted && $0.errorMessage == nil }.count
    }

    func attachModelContext(_ context: ModelContext) {
        self.modelContext = context
    }

    /// One-tap download from an active remote stream or extension item.
    func enqueueOnlineItem(
        _ item: OnlineTrackItem,
        mode: DownloadMode,
        videoQuality: VideoQualityOption? = nil,
        audioFormat: AudioOutputFormat? = nil,
        folderUID: String? = nil,
        playlistUID: String? = nil,
        searchQueryHint: String = ""
    ) {
        enqueueEntry(
            id: item.id,
            title: item.title,
            artist: item.artist,
            webpageURL: item.webpageURL,
            duration: item.duration,
            thumbnailURL: item.thumbnailURL,
            platform: item.platform,
            mode: mode,
            videoQuality: videoQuality ?? AppPreferences.shared.defaultVideoQuality,
            audioFormat: audioFormat ?? AppPreferences.shared.defaultAudioFormat,
            folderUID: folderUID,
            playlistUID: playlistUID
        )
    }

    /// Enqueues a direct HTTP/HTTPS media file, HLS (`.m3u8`) URL, a URL handled by a custom `ReEXMediaResolverPlugin`,
    /// or any generic web media / playlist URL supported by the built-in `yt-dlp` backend.
    func enqueueFromURL(
        urlString: String,
        mode: DownloadMode,
        videoQuality: VideoQualityOption,
        audioFormat: AudioOutputFormat,
        folderUID: String?,
        playlistUID: String?,
        autoCreatePlaylistForList: Bool = true
    ) async {
        let extracted = YTDLPBackend.shared.extractHTTPURL(from: urlString)
        guard !extracted.isEmpty, let url = URL(string: extracted) else {
            lastError = "有効な URL を入力してください"
            return
        }

        isFetchingMetadata = true
        lastError = nil
        defer { isFetchingMetadata = false }

        // 1. Direct media files & HLS manifests skip yt-dlp metadata extraction
        if YTDLPBackend.isDirectMediaOrHLSURL(url) {
            let rawName = url.deletingPathExtension().lastPathComponent
            let fallbackTitle = rawName.isEmpty || rawName == "/" ? (url.host ?? "Media") : (rawName.removingPercentEncoding ?? rawName)
            enqueueEntry(
                id: UUID().uuidString,
                title: fallbackTitle,
                artist: url.host ?? "Web",
                webpageURL: extracted,
                duration: 0,
                thumbnailURL: nil,
                platform: MediaSourcePlatform.detect(from: extracted),
                mode: mode,
                videoQuality: videoQuality,
                audioFormat: audioFormat,
                folderUID: folderUID,
                playlistUID: playlistUID
            )
            return
        }

        // 2. Consult custom extension metadata providers first
        if let meta = await ReEXExtensionRegistry.shared.fetchMetadata(for: url) {
            enqueueEntry(
                id: UUID().uuidString,
                title: meta.title,
                artist: meta.artist,
                webpageURL: extracted,
                duration: meta.durationSeconds,
                thumbnailURL: meta.thumbnailURL,
                platform: MediaSourcePlatform.detect(from: extracted),
                mode: mode,
                videoQuality: videoQuality,
                audioFormat: audioFormat,
                folderUID: folderUID,
                playlistUID: playlistUID
            )
            return
        }

        // 3. Built-in generic yt-dlp metadata / playlist extraction
        do {
            let result = try await YTDLPBackend.shared.fetchMetadata(for: extracted)
            guard !result.entries.isEmpty else {
                lastError = "この URL からメディアを見つけられませんでした"
                return
            }

            var targetPlaylistUID = playlistUID
            if targetPlaylistUID == nil && autoCreatePlaylistForList && result.entries.count > 1, let ctx = modelContext {
                let pl = PlaylistItem(name: result.title)
                ctx.insert(pl)
                try? ctx.save()
                targetPlaylistUID = pl.uid
            }

            for info in result.entries {
                enqueueEntry(
                    id: info.id,
                    title: info.title,
                    artist: info.uploader,
                    webpageURL: info.webpageURL,
                    duration: info.duration,
                    thumbnailURL: info.thumbnailURL,
                    platform: info.platform,
                    mode: mode,
                    videoQuality: videoQuality,
                    audioFormat: audioFormat,
                    folderUID: folderUID,
                    playlistUID: targetPlaylistUID
                )
            }
        } catch {
            lastError = error.localizedDescription
        }
    }

    private func hasActiveDuplicate(url: String, mode: DownloadMode) -> Bool {
        jobs.contains { job in
            !job.isCompleted && job.errorMessage == nil && job.url == url && job.mode == mode
        }
    }

    private func enqueueEntry(
        id: String,
        title: String,
        artist: String,
        webpageURL: String,
        duration: Double,
        thumbnailURL: URL?,
        platform: MediaSourcePlatform,
        mode: DownloadMode,
        videoQuality: VideoQualityOption,
        audioFormat: AudioOutputFormat,
        folderUID: String?,
        playlistUID: String?
    ) {
        guard !hasActiveDuplicate(url: webpageURL, mode: mode) else { return }

        let jobID = UUID().uuidString
        let job = DownloadJob(
            id: jobID,
            title: title,
            url: webpageURL,
            platform: platform,
            mode: mode,
            videoQuality: videoQuality,
            audioFormat: audioFormat,
            targetFolderUID: folderUID,
            targetPlaylistUID: playlistUID,
            statusText: "順番待ち..."
        )
        let entry = QueuedEntry(
            jobID: jobID,
            id: id,
            title: title,
            artist: artist,
            webpageURL: webpageURL,
            duration: duration,
            thumbnailURL: thumbnailURL,
            platform: platform
        )
        jobs.insert(job, at: 0)
        jobPayloads[jobID] = entry
        pendingQueue.append(entry)
        processQueueIfNeeded()
    }

    func retryJob(_ jobID: String) {
        guard let idx = jobs.firstIndex(where: { $0.id == jobID }),
              let payload = jobPayloads[jobID] else { return }
        guard !jobs[idx].isCompleted else { return }
        guard currentJobID != jobID else { return }
        guard !pendingQueue.contains(where: { $0.jobID == jobID }) else { return }

        jobs[idx].progress = 0
        jobs[idx].errorMessage = nil
        jobs[idx].statusText = "再試行待ち..."
        pendingQueue.append(payload)
        processQueueIfNeeded()
    }

    func cancelJob(_ jobID: String) {
        pendingQueue.removeAll { $0.jobID == jobID }
        if currentJobID == jobID {
            YTDLPBackend.shared.cancel(jobID: jobID)
            YTDLPBackend.shared.cancel(jobID: "\(jobID)_v")
            YTDLPBackend.shared.cancel(jobID: "\(jobID)_a")
            currentTask?.cancel()
            currentTask = nil
            currentJobID = nil
        }
        jobPayloads.removeValue(forKey: jobID)
        jobs.removeAll { $0.id == jobID }
    }

    func clearCompleted() {
        let removable = Set(jobs.filter { $0.isCompleted || $0.errorMessage != nil }.map { $0.id })
        for id in removable { jobPayloads.removeValue(forKey: id) }
        jobs.removeAll { removable.contains($0.id) }
    }

    func clearFinishedJobs() {
        clearCompleted()
    }

    // MARK: - Queue Worker

    private func processQueueIfNeeded() {
        guard !isWorkerRunning else { return }
        guard !pendingQueue.isEmpty else { return }
        isWorkerRunning = true

        currentTask = Task { [weak self] in
            guard let self else { return }
            while !self.pendingQueue.isEmpty {
                let next = self.pendingQueue.removeFirst()
                self.currentJobID = next.jobID
                await self.executeDownload(entry: next)
                self.currentJobID = nil
            }
            self.isWorkerRunning = false
            self.currentTask = nil
        }
    }

    private func executeDownload(entry: QueuedEntry) async {
        let jobID = entry.jobID
        guard let job = jobs.first(where: { $0.id == jobID }),
              let sourceURL = URL(string: entry.webpageURL) else {
            return
        }

        let bgID = UIApplication.shared.beginBackgroundTask(withName: "ReEXDownload-\(jobID)") {
            YTDLPBackend.shared.cancel(jobID: jobID)
            YTDLPBackend.shared.cancel(jobID: "\(jobID)_v")
            YTDLPBackend.shared.cancel(jobID: "\(jobID)_a")
        }
        defer {
            if bgID != .invalid {
                UIApplication.shared.endBackgroundTask(bgID)
            }
        }

        let tempWorkDir = StoragePaths.tempDirectory.appendingPathComponent("dl_\(jobID)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempWorkDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempWorkDir) }

        do {
            let itemUID = "trk-\(UUID().uuidString.lowercased())"
            let relFolderPrefix = DataFolderService.shared.resolveAndEnsureFolderRelativePath(
                folderUID: job.targetFolderUID,
                context: modelContext
            )
            let mediaDir = relFolderPrefix.isEmpty
                ? StoragePaths.mediaDirectory
                : StoragePaths.mediaDirectory.appendingPathComponent(relFolderPrefix, isDirectory: true)
            try? FileManager.default.createDirectory(at: mediaDir, withIntermediateDirectories: true)

            let customResolver = ReEXExtensionRegistry.shared.mediaResolvers.first {
                $0.id != "org.reex.builtin.ytdlp" && $0.canHandle(url: sourceURL)
            }

            let finalURL: URL
            var formatLabel: String
            var resolvedTitle = entry.title

            if YTDLPBackend.isDirectMediaOrHLSURL(sourceURL) || customResolver != nil {
                // Direct HTTP / HLS or custom out-of-tree plugin download
                let resolved: ReEXResolvedMediaStream?
                if let customResolver {
                    updateJob(jobID, progress: 0.08, status: "ストリームを確認中...")
                    resolved = try? await customResolver.resolveStream(for: sourceURL, preferVideo: job.mode == .video)
                } else {
                    resolved = nil
                }
                if let suggested = resolved?.suggestedTitle, !suggested.isEmpty {
                    resolvedTitle = suggested
                }

                let downloadURL = resolved?.url ?? sourceURL
                var headers = resolved?.headers ?? [:]
                let isHLS = resolved?.isHLS == true
                    || downloadURL.pathExtension.lowercased() == "m3u8"
                    || downloadURL.absoluteString.lowercased().contains(".m3u8")

                if CookieStore.isEnabled, let host = downloadURL.host {
                    let matchedCookies = CookieStore.httpCookies(forHost: host)
                    if !matchedCookies.isEmpty && headers["Cookie"] == nil {
                        headers["Cookie"] = matchedCookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
                    }
                }

                let rawInputURL: URL
                if isHLS {
                    updateJob(jobID, progress: 0.25, status: "HLS ストリームを取得中...")
                    let hlsDest = tempWorkDir.appendingPathComponent(job.mode == .video ? "raw.mp4" : "raw.m4a")
                    try await FFmpegService.shared.downloadHLSStream(
                        url: downloadURL,
                        headers: headers,
                        outputURL: hlsDest,
                        audioOnly: job.mode == .audio
                    )
                    rawInputURL = hlsDest
                } else {
                    updateJob(jobID, progress: 0.22, status: "ファイルをダウンロード中...")
                    var req = URLRequest(url: downloadURL, timeoutInterval: 120)
                    if headers["User-Agent"] == nil {
                        req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
                    }
                    for (k, v) in headers {
                        req.setValue(v, forHTTPHeaderField: k)
                    }
                    let (tempLocalURL, resp) = try await URLSession.shared.download(for: req)
                    guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                        try? FileManager.default.removeItem(at: tempLocalURL)
                        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                        throw NSError(domain: "ReEXDownload", code: code, userInfo: [NSLocalizedDescriptionKey: "ダウンロード失敗 (HTTP \(code))"])
                    }
                    let ext = downloadURL.pathExtension.isEmpty ? (job.mode == .video ? "mp4" : "m4a") : downloadURL.pathExtension.lowercased()
                    let staged = tempWorkDir.appendingPathComponent("raw.\(ext)")
                    try? FileManager.default.removeItem(at: staged)
                    try FileManager.default.moveItem(at: tempLocalURL, to: staged)
                    rawInputURL = staged
                }

                if Task.isCancelled { return }

                if job.mode == .video {
                    let videoFileName = DataFolderService.makeSafeMediaFileName(title: resolvedTitle, uid: itemUID, ext: "mp4")
                    let outputURL = mediaDir.appendingPathComponent(videoFileName)
                    if rawInputURL.pathExtension.lowercased() == "mp4" {
                        try? FileManager.default.removeItem(at: outputURL)
                        try FileManager.default.moveItem(at: rawInputURL, to: outputURL)
                    } else {
                        updateJob(jobID, progress: 0.78, status: "FFmpeg で MP4 へ変換中...")
                        try await FFmpegService.shared.remuxToMP4(inputURL: rawInputURL, outputURL: outputURL)
                    }
                    let wasTranscoded = try await FFmpegService.shared.ensureAVPlayerCompatibleMP4(url: outputURL) { msg in
                        Task { @MainActor in self.updateJob(jobID, progress: 0.90, status: msg) }
                    }
                    finalURL = outputURL
                    formatLabel = wasTranscoded ? "MP4 (H.264)" : "MP4"
                } else {
                    updateJob(jobID, progress: 0.78, status: "FFmpeg で \(job.audioFormat.rawValue) に変換中...")
                    let safeStem = String(DataFolderService.makeSafeMediaFileName(title: resolvedTitle, uid: itemUID, ext: "").dropLast())
                    let converted = try await FFmpegService.shared.convertAudio(
                        inputURL: rawInputURL,
                        outputBaseURL: mediaDir.appendingPathComponent(safeStem),
                        format: job.audioFormat,
                        title: resolvedTitle,
                        artist: entry.artist
                    )
                    finalURL = converted.url
                    formatLabel = converted.formatLabel
                }
            } else {
                // Built-in generic yt-dlp extraction + in-process FFmpegKit processing
                if job.mode == .audio {
                    updateJob(jobID, progress: 0.06, status: "オーディオストリームを取得中...")
                    let rawTemplate = tempWorkDir.appendingPathComponent("audio.%(ext)s").path
                    let args = [
                        "--newline",
                        "--no-playlist",
                        "-f", "bestaudio[ext=m4a]/bestaudio/best",
                        "-o", rawTemplate,
                        entry.webpageURL
                    ]
                    try await YTDLPBackend.shared.download(arguments: args, jobID: jobID) { prog, line in
                        Task { @MainActor in
                            if prog >= 0 {
                                self.updateJob(jobID, progress: 0.06 + prog * 0.70, status: "ダウンロード中 \(Int(prog * 100))%")
                            } else if line.contains("[") {
                                self.updateJob(jobID, progress: nil, status: line)
                            }
                        }
                    }

                    if Task.isCancelled { return }
                    guard let downloaded = Self.firstFile(in: tempWorkDir, prefix: "audio.") else {
                        throw YTDLPBackendError.commandFailed("ダウンロードファイルが見つかりません")
                    }

                    updateJob(jobID, progress: 0.80, status: "FFmpeg で \(job.audioFormat.rawValue) に変換中...")
                    let safeStem = String(DataFolderService.makeSafeMediaFileName(title: resolvedTitle, uid: itemUID, ext: "").dropLast())
                    let converted = try await FFmpegService.shared.convertAudio(
                        inputURL: downloaded,
                        outputBaseURL: mediaDir.appendingPathComponent(safeStem),
                        format: job.audioFormat,
                        title: resolvedTitle,
                        artist: entry.artist
                    )
                    finalURL = converted.url
                    formatLabel = converted.formatLabel
                } else {
                    let videoFileName = DataFolderService.makeSafeMediaFileName(title: resolvedTitle, uid: itemUID, ext: "mp4")
                    let outputURL = mediaDir.appendingPathComponent(videoFileName)

                    // Prefer single muxed stream when available; fall back automatically to split video+audio merged via FFmpegKit
                    updateJob(jobID, progress: 0.08, status: "動画ストリームを取得中...")
                    let muxedFilter: String
                    if let h = job.videoQuality.maxHeight {
                        muxedFilter = "best[height<=\(h)][vcodec^=avc1][acodec!=none][ext=mp4]/best[height<=\(h)][acodec!=none][ext=mp4]/best[height<=\(h)][acodec!=none]"
                    } else {
                        muxedFilter = "best[vcodec^=avc1][acodec!=none][ext=mp4]/best[acodec!=none][ext=mp4]/best[acodec!=none]"
                    }
                    let muxedTemplate = tempWorkDir.appendingPathComponent("muxed.%(ext)s").path

                    var didFinishMuxed = false
                    do {
                        try await YTDLPBackend.shared.download(
                            arguments: ["--newline", "--no-playlist", "-f", muxedFilter, "-o", muxedTemplate, entry.webpageURL],
                            jobID: jobID,
                            allowFormatStripFallback: false
                        ) { prog, _ in
                            Task { @MainActor in
                                if prog >= 0 {
                                    self.updateJob(jobID, progress: 0.08 + prog * 0.72, status: "動画DL中 \(Int(prog * 100))%")
                                }
                            }
                        }
                        if let muxedFile = Self.firstFile(in: tempWorkDir, prefix: "muxed.") {
                            if muxedFile.pathExtension.lowercased() == "mp4" {
                                try? FileManager.default.removeItem(at: outputURL)
                                try FileManager.default.moveItem(at: muxedFile, to: outputURL)
                            } else {
                                updateJob(jobID, progress: 0.84, status: "FFmpeg で MP4 に最適化中...")
                                try await FFmpegService.shared.remuxToMP4(inputURL: muxedFile, outputURL: outputURL)
                            }
                            didFinishMuxed = true
                        }
                    } catch {
                        if Task.isCancelled { return }
                    }

                    if !didFinishMuxed {
                        try await downloadSplitVideoAndAudio(
                            jobID: jobID,
                            urlString: entry.webpageURL,
                            quality: job.videoQuality,
                            tempWorkDir: tempWorkDir,
                            outputURL: outputURL
                        )
                    }

                    if Task.isCancelled { return }
                    let wasTranscoded = try await FFmpegService.shared.ensureAVPlayerCompatibleMP4(url: outputURL) { msg in
                        Task { @MainActor in self.updateJob(jobID, progress: 0.90, status: msg) }
                    }
                    finalURL = outputURL
                    formatLabel = wasTranscoded
                        ? "\(job.videoQuality.rawValue) (H.264)"
                        : job.videoQuality.rawValue
                }
            }

            if Task.isCancelled { return }
            let storedLocalFileName = relFolderPrefix.isEmpty
                ? finalURL.lastPathComponent
                : "\(relFolderPrefix)/\(finalURL.lastPathComponent)"

            // Optional artwork from thumbnailURL or video frame
            var artworkFiles: [String] = []
            if let thumbURL = entry.thumbnailURL,
               let (artData, _) = try? await URLSession.shared.data(from: thumbURL),
               !artData.isEmpty {
                let artName = "\(itemUID)_cover0.jpg"
                let artDest = StoragePaths.artworkDirectory.appendingPathComponent(artName)
                if (try? artData.write(to: artDest)) != nil {
                    artworkFiles.append(artName)
                }
            }

            let probedDur = await LibraryMaintenanceService.preciseDuration(of: finalURL)
            let exactDuration = probedDur > 0 ? probedDur : entry.duration
            if artworkFiles.isEmpty && job.mode == .video {
                if let thumbData = await DataFolderService.extractVideoThumbnail(from: finalURL, duration: exactDuration) {
                    let artName = "\(itemUID)_cover0.jpg"
                    let artDest = StoragePaths.artworkDirectory.appendingPathComponent(artName)
                    if (try? thumbData.write(to: artDest)) != nil {
                        artworkFiles.append(artName)
                    }
                }
            }

            let shouldMeasureLoudness = AppPreferences.shared.autoLoudnessNormalizationEnabled
                && (!AppPreferences.shared.powerSaverModeEnabled || exactDuration <= 900)
            let measuredLoudness: Double? = shouldMeasureLoudness
                ? await FFmpegService.shared.measureLoudnessGainDB(fileURL: finalURL)
                : nil

            if let ctx = modelContext {
                let creatorUID = CreatorJSONService.shared.upsertCreator(
                    name: entry.artist,
                    channelId: nil,
                    channelURL: nil,
                    platform: entry.platform,
                    context: ctx
                )
                let sizeBytes = (try? FileManager.default.attributesOfItem(atPath: finalURL.path)[.size] as? Int64) ?? 0
                let media = MediaItem(
                    uid: itemUID,
                    title: resolvedTitle,
                    artist: entry.artist,
                    creatorUID: creatorUID,
                    sourceURL: entry.webpageURL,
                    sourceVideoID: entry.id,
                    localFileName: storedLocalFileName,
                    isVideo: job.mode == .video,
                    formatLabel: formatLabel,
                    durationSeconds: exactDuration,
                    fileSizeBytes: sizeBytes,
                    artworkFileNames: artworkFiles,
                    folderUID: job.targetFolderUID,
                    loudnessGainDB: measuredLoudness ?? 0.0,
                    loudnessMeasured: measuredLoudness != nil
                )
                ctx.insert(media)

                if let plUID = job.targetPlaylistUID {
                    let descriptor = FetchDescriptor<PlaylistItem>(predicate: #Predicate { $0.uid == plUID })
                    if let pl = try? ctx.fetch(descriptor).first {
                        if !pl.trackUIDs.contains(itemUID) {
                            pl.trackUIDs.append(itemUID)
                            pl.updatedAt = Date()
                        }
                    }
                }
                try? ctx.save()
                DataFolderService.shared.saveAutoBackupSnapshot(context: ctx)
            }

            updateJob(jobID, progress: 1.0, status: "完了", completed: true)
            jobPayloads.removeValue(forKey: jobID)
        } catch {
            if Task.isCancelled { return }
            markJobFailed(jobID: jobID, error: error.localizedDescription)
        }
    }

    /// Downloads separate high-resolution video and audio tracks via yt-dlp and merges them in-process using FFmpegKit
    /// (avoids external ffmpeg binary dependency unavailable on iOS).
    private func downloadSplitVideoAndAudio(
        jobID: String,
        urlString: String,
        quality: VideoQualityOption,
        tempWorkDir: URL,
        outputURL: URL
    ) async throws {
        let videoFilter: String
        if let h = quality.maxHeight {
            videoFilter = "bestvideo[height<=\(h)][vcodec^=avc1][ext=mp4]/bestvideo[height<=\(h)][ext=mp4]/bestvideo[height<=\(h)]/bestvideo"
        } else {
            videoFilter = "bestvideo[vcodec^=avc1][ext=mp4]/bestvideo[ext=mp4]/bestvideo"
        }
        let videoTemplate = tempWorkDir.appendingPathComponent("video.%(ext)s").path
        let audioTemplate = tempWorkDir.appendingPathComponent("audio.%(ext)s").path

        updateJob(jobID, progress: 0.10, status: "映像トラックを取得中...")
        try await YTDLPBackend.shared.download(
            arguments: ["--newline", "--no-playlist", "-f", videoFilter, "-o", videoTemplate, urlString],
            jobID: "\(jobID)_v"
        ) { prog, _ in
            Task { @MainActor in
                if prog >= 0 {
                    self.updateJob(jobID, progress: 0.10 + prog * 0.45, status: "映像DL中 \(Int(prog * 100))%")
                }
            }
        }
        if Task.isCancelled { return }

        updateJob(jobID, progress: 0.56, status: "音声トラックを取得中...")
        try await YTDLPBackend.shared.download(
            arguments: ["--newline", "--no-playlist", "-f", "bestaudio[ext=m4a]/bestaudio", "-o", audioTemplate, urlString],
            jobID: "\(jobID)_a"
        ) { prog, _ in
            Task { @MainActor in
                if prog >= 0 {
                    self.updateJob(jobID, progress: 0.56 + prog * 0.24, status: "音声DL中 \(Int(prog * 100))%")
                }
            }
        }
        if Task.isCancelled { return }

        guard let videoFile = Self.firstFile(in: tempWorkDir, prefix: "video.") else {
            throw YTDLPBackendError.commandFailed("映像ファイルの取得に失敗しました")
        }
        if let audioFile = Self.firstFile(in: tempWorkDir, prefix: "audio.") {
            updateJob(jobID, progress: 0.84, status: "FFmpeg で映像と音声を結合中...")
            try await FFmpegService.shared.mergeVideoAndAudio(
                videoURL: videoFile,
                audioURL: audioFile,
                outputURL: outputURL
            )
        } else {
            updateJob(jobID, progress: 0.84, status: "FFmpeg で MP4 に最適化中...")
            try await FFmpegService.shared.remuxToMP4(inputURL: videoFile, outputURL: outputURL)
        }
    }

    private static func firstFile(in directory: URL, prefix: String) -> URL? {
        let items = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return items.first { $0.lastPathComponent.hasPrefix(prefix) }
    }

    private func updateJob(_ jobID: String, progress: Double?, status: String, completed: Bool = false) {
        guard let idx = jobs.firstIndex(where: { $0.id == jobID }) else { return }
        if let p = progress { jobs[idx].progress = min(max(p, 0), 1) }
        jobs[idx].statusText = status
        jobs[idx].isCompleted = completed
    }

    private func markJobFailed(jobID: String, error: String) {
        if let idx = jobs.firstIndex(where: { $0.id == jobID }) {
            jobs[idx].errorMessage = error
            jobs[idx].statusText = "失敗"
        }
    }
}
