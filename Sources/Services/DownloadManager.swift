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
    var speedText: String = ""
    var isCompleted: Bool = false
    var errorMessage: String?
}

@MainActor
final class DownloadManager: ObservableObject {
    private struct QueuedEntry {
        let jobID: String
        var id: String
        var title: String
        var artist: String
        var webpageURL: String
        var duration: Double
        var thumbnailURL: URL?
        var platform: MediaSourcePlatform
        var needsMetadataResolve: Bool
        var autoCreatePlaylistForList: Bool
        var preferredOfficialTitle: String? = nil
        var preferredOfficialArtist: String? = nil
    }

    @Published var jobs: [DownloadJob] = []
    @Published var isFetchingMetadata: Bool = false
    @Published var lastError: String?

    private var modelContext: ModelContext?
    private var pendingQueue: [QueuedEntry] = []
    private var jobPayloads: [String: QueuedEntry] = [:]
    private var activeTasks: [String: Task<Void, Never>] = [:]
    private let maxConcurrentJobs = 2

    var activeJobCount: Int {
        jobs.filter { !$0.isCompleted && $0.errorMessage == nil }.count
    }

    func attachModelContext(_ context: ModelContext) {
        self.modelContext = context
    }

    /// One-tap instant download from an active remote stream, Re:Tube, external music importer, or extension item.
    func enqueueOnlineItem(
        _ item: OnlineTrackItem,
        mode: DownloadMode,
        videoQuality: VideoQualityOption? = nil,
        audioFormat: AudioOutputFormat? = nil,
        folderUID: String? = nil,
        playlistUID: String? = nil,
        searchQueryHint: String = "",
        preferredOfficialTitle: String? = nil,
        preferredOfficialArtist: String? = nil
    ) {
        enqueueEntry(
            id: item.id,
            title: preferredOfficialTitle ?? item.title,
            artist: preferredOfficialArtist ?? item.artist,
            webpageURL: item.webpageURL,
            duration: item.duration,
            thumbnailURL: item.thumbnailURL,
            platform: item.platform,
            mode: mode,
            videoQuality: videoQuality ?? AppPreferences.shared.defaultVideoQuality,
            audioFormat: audioFormat ?? AppPreferences.shared.defaultAudioFormat,
            folderUID: folderUID,
            playlistUID: playlistUID,
            needsMetadataResolve: false,
            autoCreatePlaylistForList: false,
            preferredOfficialTitle: preferredOfficialTitle,
            preferredOfficialArtist: preferredOfficialArtist
        )
    }

    /// Instant non-blocking enqueue: immediately adds a live job to the queue and resolves metadata / playlists
    /// asynchronously in the background pipeline so users can queue multiple URLs back-to-back with zero wait.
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
        lastError = nil

        let rawName = url.deletingPathExtension().lastPathComponent
        let initialTitle = (rawName.isEmpty || rawName == "/" || rawName.lowercased() == "watch")
            ? (url.host ?? "メディアを読み込み中...")
            : (rawName.removingPercentEncoding ?? rawName)
        let isDirect = YTDLPBackend.isDirectMediaOrHLSURL(url)

        enqueueEntry(
            id: UUID().uuidString,
            title: initialTitle,
            artist: url.host ?? "Web",
            webpageURL: extracted,
            duration: 0,
            thumbnailURL: nil,
            platform: MediaSourcePlatform.detect(from: extracted),
            mode: mode,
            videoQuality: videoQuality,
            audioFormat: audioFormat,
            folderUID: folderUID,
            playlistUID: playlistUID,
            needsMetadataResolve: !isDirect,
            autoCreatePlaylistForList: autoCreatePlaylistForList
        )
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
        playlistUID: String?,
        needsMetadataResolve: Bool,
        autoCreatePlaylistForList: Bool,
        preferredOfficialTitle: String? = nil,
        preferredOfficialArtist: String? = nil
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
            progress: 0.02,
            statusText: needsMetadataResolve ? "解析待ち..." : "ダウンロード準備中..."
        )
        let entry = QueuedEntry(
            jobID: jobID,
            id: id,
            title: title,
            artist: artist,
            webpageURL: webpageURL,
            duration: duration,
            thumbnailURL: thumbnailURL,
            platform: platform,
            needsMetadataResolve: needsMetadataResolve,
            autoCreatePlaylistForList: autoCreatePlaylistForList,
            preferredOfficialTitle: preferredOfficialTitle,
            preferredOfficialArtist: preferredOfficialArtist
        )
        jobs.insert(job, at: 0)
        jobPayloads[jobID] = entry
        pendingQueue.append(entry)
        pumpQueue()
    }

    func retryJob(_ jobID: String) {
        guard let idx = jobs.firstIndex(where: { $0.id == jobID }),
              let payload = jobPayloads[jobID] else { return }
        guard !jobs[idx].isCompleted else { return }
        guard activeTasks[jobID] == nil else { return }
        guard !pendingQueue.contains(where: { $0.jobID == jobID }) else { return }

        jobs[idx].progress = 0.02
        jobs[idx].errorMessage = nil
        jobs[idx].speedText = ""
        jobs[idx].statusText = "再試行待ち..."
        pendingQueue.append(payload)
        pumpQueue()
    }

    func cancelJob(_ jobID: String) {
        pendingQueue.removeAll { $0.jobID == jobID }
        if let task = activeTasks.removeValue(forKey: jobID) {
            YTDLPBackend.shared.cancel(jobID: jobID)
            YTDLPBackend.shared.cancel(jobID: "\(jobID)_v")
            YTDLPBackend.shared.cancel(jobID: "\(jobID)_a")
            task.cancel()
        }
        jobPayloads.removeValue(forKey: jobID)
        jobs.removeAll { $0.id == jobID }
        pumpQueue()
    }

    func clearCompleted() {
        let removable = Set(jobs.filter { $0.isCompleted || $0.errorMessage != nil }.map { $0.id })
        for id in removable { jobPayloads.removeValue(forKey: id) }
        jobs.removeAll { removable.contains($0.id) }
    }

    func clearFinishedJobs() {
        clearCompleted()
    }

    // MARK: - Concurrent 2-Worker Pipeline

    private func pumpQueue() {
        while activeTasks.count < maxConcurrentJobs && !pendingQueue.isEmpty {
            let next = pendingQueue.removeFirst()
            let jobID = next.jobID
            let task = Task { [weak self] in
                guard let self else { return }
                await self.executeDownload(initialEntry: next)
                self.activeTasks.removeValue(forKey: jobID)
                self.pumpQueue()
            }
            activeTasks[jobID] = task
        }
    }

    private func executeDownload(initialEntry: QueuedEntry) async {
        var entry = initialEntry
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
            var resolvedChannelId: String? = nil
            var resolvedChannelURL: String? = nil

            if YTDLPBackend.isDirectMediaOrHLSURL(sourceURL) || customResolver != nil {
                // Fast direct HTTP / HLS or custom out-of-tree plugin path
                let resolved: ReEXResolvedMediaStream?
                if let customResolver {
                    updateJob(jobID, progress: 0.06, status: "ストリームを解析中...")
                    if let meta = await customResolver.fetchMetadata(for: sourceURL) {
                        entry.title = meta.title
                        entry.artist = meta.artist
                        entry.duration = meta.durationSeconds
                        entry.thumbnailURL = meta.thumbnailURL
                        resolvedTitle = meta.title
                        updateJobTitle(jobID, title: meta.title)
                    }
                    resolved = try? await customResolver.resolveStream(for: sourceURL, preferVideo: job.mode == .video)
                } else {
                    resolved = nil
                }
                if let suggested = resolved?.suggestedTitle, !suggested.isEmpty {
                    resolvedTitle = suggested
                    updateJobTitle(jobID, title: suggested)
                }

                let downloadURL = resolved?.url ?? sourceURL
                var headers = resolved?.headers ?? [:]
                let isHLS = resolved?.isHLS == true
                    || downloadURL.pathExtension.lowercased() == "m3u8"
                    || downloadURL.absoluteString.lowercased().contains(".m3u8")

                let rawInputURL: URL
                if isHLS {
                    updateJob(jobID, progress: 0.22, status: "HLS ストリームを取得中...")
                    let hlsDest = tempWorkDir.appendingPathComponent(job.mode == .video ? "raw.mp4" : "raw.m4a")
                    try await FFmpegService.shared.downloadHLSStream(
                        url: downloadURL,
                        headers: headers,
                        outputURL: hlsDest,
                        audioOnly: job.mode == .audio
                    )
                    rawInputURL = hlsDest
                } else {
                    updateJob(jobID, progress: 0.10, status: "ダウンロード中...")
                    let ext = downloadURL.pathExtension.isEmpty ? (job.mode == .video ? "mp4" : "m4a") : downloadURL.pathExtension.lowercased()
                    let staged = tempWorkDir.appendingPathComponent("raw.\(ext)")
                    rawInputURL = try await NativeStreamingDownloader.download(
                        url: downloadURL,
                        headers: headers,
                        to: staged
                    ) { frac, written, total, bps in
                        Task { @MainActor in
                            let p = frac >= 0 ? (0.10 + frac * 0.68) : nil
                            let speedStr = Self.formatTransferStats(written: written, total: total, bps: bps)
                            let status = frac >= 0 ? "ダウンロード中 \(Int(frac * 100))%" : "ダウンロード中..."
                            self.updateJob(jobID, progress: p, status: status, speed: speedStr)
                        }
                    }
                }

                if Task.isCancelled { return }
                let finalized = try await finalizeRawMedia(
                    jobID: jobID,
                    job: job,
                    itemUID: itemUID,
                    title: resolvedTitle,
                    artist: entry.artist,
                    rawInputURL: rawInputURL,
                    mediaDir: mediaDir
                )
                finalURL = finalized.url
                formatLabel = finalized.formatLabel
            } else {
                // Stage 0: Pure-Swift ultra-fast InnerTube race (0ms if cached from active stream, ~0.3s fresh — bypasses Python!)
                let requestedHeight = job.mode == .video ? (job.videoQuality.maxHeight ?? 1080) : 1080
                let isPlaylistURL = entry.webpageURL.lowercased().contains("list=")
                var resolvedPlan: YTDLPBackend.DownloadPlan? = nil

                if !isPlaylistURL, InnerTubeService.extractYouTubeVideoID(from: entry.webpageURL) != nil {
                    updateJob(jobID, progress: 0.05, status: "最速ストリーム解決中...")
                    if let fast = await InnerTubeService.shared.resolveFastStream(for: entry.webpageURL, maxHeight: requestedHeight) {
                        let audioCand: YTDLPBackend.StreamCandidate? = fast.audioURL.map {
                            YTDLPBackend.StreamCandidate(
                                url: $0,
                                ext: fast.audioIsAACM4A ? "m4a" : "webm",
                                headers: fast.headers,
                                isHLS: false,
                                hasVideo: false,
                                hasAudio: true,
                                height: 0,
                                bitrate: fast.audioIsAACM4A ? 128_000 : 160_000,
                                filesize: 0
                            )
                        }
                        let videoCand: YTDLPBackend.StreamCandidate? = fast.videoURL.map {
                            YTDLPBackend.StreamCandidate(
                                url: $0,
                                ext: "mp4",
                                headers: fast.headers,
                                isHLS: false,
                                hasVideo: true,
                                hasAudio: false,
                                height: fast.videoHeight,
                                bitrate: 0,
                                filesize: 0
                            )
                        }
                        let muxedCand: YTDLPBackend.StreamCandidate? = fast.muxedURL.map {
                            YTDLPBackend.StreamCandidate(
                                url: $0,
                                ext: "mp4",
                                headers: fast.headers,
                                isHLS: false,
                                hasVideo: true,
                                hasAudio: true,
                                height: fast.videoHeight > 0 ? fast.videoHeight : 360,
                                bitrate: 0,
                                filesize: 0
                            )
                        }
                        let hasUsableStream = (job.mode == .audio && (audioCand != nil || muxedCand != nil))
                            || (job.mode == .video && ((videoCand != nil && audioCand != nil) || muxedCand != nil))

                        if hasUsableStream {
                            let info = YTDLPMediaInfo(
                                id: fast.videoId,
                                title: fast.title,
                                uploader: fast.artist,
                                channelId: fast.channelId,
                                channelURL: fast.channelURL,
                                webpageURL: entry.webpageURL,
                                duration: fast.durationSeconds,
                                thumbnailURL: fast.thumbnailURL ?? entry.thumbnailURL,
                                platform: .other
                            )
                            resolvedPlan = YTDLPBackend.DownloadPlan(
                                info: info,
                                playlistTitle: nil,
                                playlistEntries: [info],
                                muxedStream: muxedCand,
                                videoStream: videoCand,
                                audioStream: audioCand
                            )
                        }
                    }
                }

                // Fallback: Single-pass yt-dlp plan -> 4-way parallel native Range download
                let plan: YTDLPBackend.DownloadPlan
                if let fastPlan = resolvedPlan {
                    plan = fastPlan
                } else {
                    updateJob(jobID, progress: 0.06, status: "リンクを高速解析中...")
                    plan = try await YTDLPBackend.shared.resolveDownloadPlan(
                        for: entry.webpageURL,
                        maxHeight: job.mode == .video ? job.videoQuality.maxHeight : nil
                    )
                }
                if Task.isCancelled { return }

                // Expand multi-entry playlist into individual concurrent jobs cleanly!
                if plan.playlistEntries.count > 1 {
                    var targetPlUID = job.targetPlaylistUID
                    if targetPlUID == nil && entry.autoCreatePlaylistForList, let ctx = modelContext {
                        let pl = PlaylistItem(name: plan.playlistTitle ?? "プレイリスト")
                        ctx.insert(pl)
                        try? ctx.save()
                        targetPlUID = pl.uid
                    }
                    // Replace this placeholder playlist job with individual entry jobs
                    jobPayloads.removeValue(forKey: jobID)
                    jobs.removeAll { $0.id == jobID }
                    for item in plan.playlistEntries {
                        enqueueEntry(
                            id: item.id,
                            title: item.title,
                            artist: item.uploader,
                            webpageURL: item.webpageURL,
                            duration: item.duration,
                            thumbnailURL: item.thumbnailURL,
                            platform: item.platform,
                            mode: job.mode,
                            videoQuality: job.videoQuality,
                            audioFormat: job.audioFormat,
                            folderUID: job.targetFolderUID,
                            playlistUID: targetPlUID,
                            needsMetadataResolve: false,
                            autoCreatePlaylistForList: false
                        )
                    }
                    ReEXToastManager.shared.show(
                        "プレイリスト \(plan.playlistEntries.count) 件をキューに追加しました",
                        icon: "music.note.list"
                    )
                    return
                }

                // Update job metadata immediately from single-pass plan
                entry.id = plan.info.id
                entry.title = plan.info.title
                entry.artist = plan.info.uploader
                entry.webpageURL = plan.info.webpageURL
                entry.duration = plan.info.duration
                entry.thumbnailURL = plan.info.thumbnailURL ?? entry.thumbnailURL
                entry.platform = plan.info.platform
                resolvedTitle = plan.info.title
                resolvedChannelId = plan.info.channelId
                resolvedChannelURL = plan.info.channelURL
                jobPayloads[jobID] = entry
                updateJobTitle(jobID, title: resolvedTitle)

                // Start artwork fetch in parallel with media transfer so completion is instantaneous!
                let thumbURLToFetch = entry.thumbnailURL
                async let prefetchedArtwork: Data? = Self.fetchThumbnailData(from: thumbURLToFetch)

                if job.mode == .audio {
                    // Fast path: direct native URLSession download of best audio stream
                    var downloadedAudio: URL? = nil
                    if let audioCand = plan.audioStream ?? plan.muxedStream, !audioCand.isHLS {
                        let dest = tempWorkDir.appendingPathComponent("audio.\(audioCand.ext)")
                        if let okURL = try? await NativeStreamingDownloader.download(
                            url: audioCand.url,
                            headers: audioCand.headers,
                            to: dest,
                            onProgress: { frac, written, total, bps in
                                Task { @MainActor in
                                    let p = frac >= 0 ? (0.12 + frac * 0.68) : nil
                                    let speedStr = Self.formatTransferStats(written: written, total: total, bps: bps)
                                    let status = frac >= 0 ? "高速ダウンロード中 \(Int(frac * 100))%" : "高速ダウンロード中..."
                                    self.updateJob(jobID, progress: p, status: status, speed: speedStr)
                                }
                            }
                        ) {
                            downloadedAudio = okURL
                        }
                    }

                    // Resilient fallback: yt-dlp downloader
                    if downloadedAudio == nil {
                        if Task.isCancelled { return }
                        updateJob(jobID, progress: 0.14, status: "音声ストリームを取得中...", speed: "")
                        let rawTemplate = tempWorkDir.appendingPathComponent("audio.%(ext)s").path
                        let args = [
                            "--newline", "--no-playlist",
                            "-f", "bestaudio[ext=m4a]/bestaudio/best",
                            "-o", rawTemplate,
                            entry.webpageURL
                        ]
                        try await YTDLPBackend.shared.download(arguments: args, jobID: jobID) { prog, line in
                            Task { @MainActor in
                                if prog >= 0 {
                                    self.updateJob(jobID, progress: 0.14 + prog * 0.66, status: "ダウンロード中 \(Int(prog * 100))%")
                                } else if line.contains("[") {
                                    self.updateJob(jobID, progress: nil, status: line)
                                }
                            }
                        }
                        downloadedAudio = Self.firstFile(in: tempWorkDir, prefix: "audio.")
                    }

                    if Task.isCancelled { return }
                    guard let audioFile = downloadedAudio else {
                        throw YTDLPBackendError.commandFailed("ダウンロードファイルが見つかりません")
                    }

                    let finalized = try await finalizeRawMedia(
                        jobID: jobID,
                        job: job,
                        itemUID: itemUID,
                        title: resolvedTitle,
                        artist: entry.artist,
                        rawInputURL: audioFile,
                        mediaDir: mediaDir
                    )
                    finalURL = finalized.url
                    formatLabel = finalized.formatLabel
                } else {
                    let videoFileName = DataFolderService.makeSafeMediaFileName(title: resolvedTitle, uid: itemUID, ext: "mp4")
                    let outputURL = mediaDir.appendingPathComponent(videoFileName)

                    // Decide fastest high-quality native path:
                    // Prefer split parallel video+audio if split gives noticeably higher resolution than muxed!
                    let splitHeight = plan.videoStream?.height ?? 0
                    let muxedHeight = plan.muxedStream?.height ?? 0
                    let preferParallelSplit = (plan.videoStream != nil && plan.audioStream != nil)
                        && (plan.muxedStream == nil || splitHeight > muxedHeight)

                    var producedVideo = false

                    if preferParallelSplit, let vCand = plan.videoStream, let aCand = plan.audioStream {
                        let vDest = tempWorkDir.appendingPathComponent("video.\(vCand.ext)")
                        let aDest = tempWorkDir.appendingPathComponent("audio.\(aCand.ext)")
                        let tracker = DualProgressTracker()

                        updateJob(jobID, progress: 0.12, status: "映像＋音声を並列ダウンロード中...")
                        do {
                            async let vTask = NativeStreamingDownloader.download(url: vCand.url, headers: vCand.headers, to: vDest) { frac, written, total, bps in
                                let snap = tracker.update(isVideo: true, frac: frac, written: written, total: total, bps: bps)
                                Task { @MainActor in
                                    let p = snap.fraction >= 0 ? (0.12 + snap.fraction * 0.68) : nil
                                    self.updateJob(
                                        jobID,
                                        progress: p,
                                        status: snap.fraction >= 0 ? "並列ダウンロード中 \(Int(snap.fraction * 100))%" : "並列ダウンロード中...",
                                        speed: Self.formatTransferStats(written: snap.written, total: snap.total, bps: snap.bps)
                                    )
                                }
                            }
                            async let aTask = NativeStreamingDownloader.download(url: aCand.url, headers: aCand.headers, to: aDest) { frac, written, total, bps in
                                let snap = tracker.update(isVideo: false, frac: frac, written: written, total: total, bps: bps)
                                Task { @MainActor in
                                    let p = snap.fraction >= 0 ? (0.12 + snap.fraction * 0.68) : nil
                                    self.updateJob(
                                        jobID,
                                        progress: p,
                                        status: snap.fraction >= 0 ? "並列ダウンロード中 \(Int(snap.fraction * 100))%" : "並列ダウンロード中...",
                                        speed: Self.formatTransferStats(written: snap.written, total: snap.total, bps: snap.bps)
                                    )
                                }
                            }
                            let (vFile, aFile) = try await (vTask, aTask)
                            if Task.isCancelled { return }
                            updateJob(jobID, progress: 0.84, status: "FFmpeg で映像と音声を結合中...", speed: "")
                            try await FFmpegService.shared.mergeVideoAndAudio(videoURL: vFile, audioURL: aFile, outputURL: outputURL)
                            producedVideo = true
                        } catch {
                            if Task.isCancelled { return }
                            try? FileManager.default.removeItem(at: vDest)
                            try? FileManager.default.removeItem(at: aDest)
                        }
                    }

                    if !producedVideo, let mCand = plan.muxedStream {
                        if mCand.isHLS {
                            updateJob(jobID, progress: 0.20, status: "HLS 動画ストリームを取得中...", speed: "")
                            if (try? await FFmpegService.shared.downloadHLSStream(
                                url: mCand.url,
                                headers: mCand.headers,
                                outputURL: outputURL,
                                audioOnly: false
                            )) != nil {
                                producedVideo = true
                            }
                        } else {
                            let mDest = tempWorkDir.appendingPathComponent("muxed.\(mCand.ext)")
                            if let mFile = try? await NativeStreamingDownloader.download(
                                url: mCand.url,
                                headers: mCand.headers,
                                to: mDest,
                                onProgress: { frac, written, total, bps in
                                    Task { @MainActor in
                                        let p = frac >= 0 ? (0.12 + frac * 0.68) : nil
                                        self.updateJob(
                                            jobID,
                                            progress: p,
                                            status: frac >= 0 ? "高速ダウンロード中 \(Int(frac * 100))%" : "高速ダウンロード中...",
                                            speed: Self.formatTransferStats(written: written, total: total, bps: bps)
                                        )
                                    }
                                }
                            ) {
                                if Task.isCancelled { return }
                                if mFile.pathExtension.lowercased() == "mp4" {
                                    try? FileManager.default.removeItem(at: outputURL)
                                    try FileManager.default.moveItem(at: mFile, to: outputURL)
                                } else {
                                    updateJob(jobID, progress: 0.84, status: "FFmpeg で MP4 に最適化中...", speed: "")
                                    try await FFmpegService.shared.remuxToMP4(inputURL: mFile, outputURL: outputURL)
                                }
                                producedVideo = true
                            }
                        }
                    }

                    // Resilient fallback: yt-dlp downloader (muxed -> split)
                    if !producedVideo {
                        if Task.isCancelled { return }
                        try await downloadVideoViaYTDLPFallback(
                            jobID: jobID,
                            urlString: entry.webpageURL,
                            quality: job.videoQuality,
                            tempWorkDir: tempWorkDir,
                            outputURL: outputURL
                        )
                    }

                    if Task.isCancelled { return }
                    let wasTranscoded = try await FFmpegService.shared.ensureAVPlayerCompatibleMP4(url: outputURL) { msg in
                        Task { @MainActor in self.updateJob(jobID, progress: 0.90, status: msg, speed: "") }
                    }
                    finalURL = outputURL
                    formatLabel = wasTranscoded
                        ? "\(job.videoQuality.rawValue) (H.264)"
                        : job.videoQuality.rawValue
                }

                // Consume prefetched artwork (already downloaded while media was transferring!)
                var artworkFiles: [String] = []
                if let artData = await prefetchedArtwork, !artData.isEmpty {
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

                let normalized = await TrackMetadataNormalizer.shared.normalize(
                    rawTitle: resolvedTitle,
                    rawArtist: entry.artist,
                    durationSeconds: exactDuration,
                    preferredOfficialTitle: entry.preferredOfficialTitle,
                    preferredOfficialArtist: entry.preferredOfficialArtist,
                    useOnlineAPIs: true
                )
                var normalizedEntry = entry
                normalizedEntry.artist = normalized.artist
                if artworkFiles.isEmpty, let artURL = normalized.matchedArtworkURL {
                    if let artData = try? await URLSession.shared.data(from: artURL).0, !artData.isEmpty {
                        let artName = "\(itemUID)_official.jpg"
                        let artDest = StoragePaths.artworkDirectory.appendingPathComponent(artName)
                        if (try? artData.write(to: artDest)) != nil {
                            artworkFiles.append(artName)
                        }
                    }
                }

                try persistCompletedMedia(
                    jobID: jobID,
                    job: job,
                    entry: normalizedEntry,
                    itemUID: itemUID,
                    resolvedTitle: normalized.title,
                    originalTitle: normalized.didChange ? normalized.originalTitle : nil,
                    channelId: resolvedChannelId,
                    channelURL: resolvedChannelURL,
                    finalURL: finalURL,
                    relFolderPrefix: relFolderPrefix,
                    formatLabel: formatLabel,
                    exactDuration: exactDuration,
                    artworkFiles: artworkFiles
                )
                return
            }

            if Task.isCancelled { return }

            // Direct / plugin path artwork & persistence
            var artworkFiles: [String] = []
            if let artData = await Self.fetchThumbnailData(from: entry.thumbnailURL), !artData.isEmpty {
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

            // Normalize title & artist using offline rules + official music APIs (or imported official metadata)
            let normalized = await TrackMetadataNormalizer.shared.normalize(
                rawTitle: resolvedTitle,
                rawArtist: entry.artist,
                durationSeconds: exactDuration,
                preferredOfficialTitle: entry.preferredOfficialTitle,
                preferredOfficialArtist: entry.preferredOfficialArtist,
                useOnlineAPIs: true
            )
            var normalizedEntry = entry
            normalizedEntry.artist = normalized.artist
            if artworkFiles.isEmpty, let artURL = normalized.matchedArtworkURL {
                if let artData = try? await URLSession.shared.data(from: artURL).0, !artData.isEmpty {
                    let artName = "\(itemUID)_official.jpg"
                    let artFile = StoragePaths.artworkDirectory.appendingPathComponent(artName)
                    try? artData.write(to: artFile)
                    artworkFiles.append(artName)
                }
            }

            try persistCompletedMedia(
                jobID: jobID,
                job: job,
                entry: normalizedEntry,
                itemUID: itemUID,
                resolvedTitle: normalized.title,
                originalTitle: normalized.didChange ? normalized.originalTitle : nil,
                channelId: resolvedChannelId,
                channelURL: resolvedChannelURL,
                finalURL: finalURL,
                relFolderPrefix: relFolderPrefix,
                formatLabel: formatLabel,
                exactDuration: exactDuration,
                artworkFiles: artworkFiles
            )
        } catch {
            if Task.isCancelled { return }
            markJobFailed(jobID: jobID, error: error.localizedDescription)
        }
    }

    private func finalizeRawMedia(
        jobID: String,
        job: DownloadJob,
        itemUID: String,
        title: String,
        artist: String,
        rawInputURL: URL,
        mediaDir: URL
    ) async throws -> (url: URL, formatLabel: String) {
        if job.mode == .video {
            let videoFileName = DataFolderService.makeSafeMediaFileName(title: title, uid: itemUID, ext: "mp4")
            let outputURL = mediaDir.appendingPathComponent(videoFileName)
            if rawInputURL.pathExtension.lowercased() == "mp4" {
                try? FileManager.default.removeItem(at: outputURL)
                try FileManager.default.moveItem(at: rawInputURL, to: outputURL)
            } else {
                updateJob(jobID, progress: 0.82, status: "FFmpeg で MP4 に最適化中...", speed: "")
                try await FFmpegService.shared.remuxToMP4(inputURL: rawInputURL, outputURL: outputURL)
            }
            let wasTranscoded = try await FFmpegService.shared.ensureAVPlayerCompatibleMP4(url: outputURL) { msg in
                Task { @MainActor in self.updateJob(jobID, progress: 0.90, status: msg, speed: "") }
            }
            return (outputURL, wasTranscoded ? "MP4 (H.264)" : "MP4")
        } else {
            if job.audioFormat == .m4aBest, rawInputURL.pathExtension.lowercased() == "m4a" {
                updateJob(jobID, progress: 0.90, status: "M4A を高速保存中...", speed: "")
                let fastName = DataFolderService.makeSafeMediaFileName(title: title, uid: itemUID, ext: "m4a")
                let outputURL = mediaDir.appendingPathComponent(fastName)
                try? FileManager.default.removeItem(at: outputURL)
                try FileManager.default.moveItem(at: rawInputURL, to: outputURL)
                return (outputURL, "M4A")
            }
            updateJob(jobID, progress: 0.82, status: "FFmpeg で \(job.audioFormat.rawValue) に変換中...", speed: "")
            let safeStem = String(DataFolderService.makeSafeMediaFileName(title: title, uid: itemUID, ext: "").dropLast())
            let converted = try await FFmpegService.shared.convertAudio(
                inputURL: rawInputURL,
                outputBaseURL: mediaDir.appendingPathComponent(safeStem),
                format: job.audioFormat,
                title: title,
                artist: artist
            )
            return converted
        }
    }

    private func persistCompletedMedia(
        jobID: String,
        job: DownloadJob,
        entry: QueuedEntry,
        itemUID: String,
        resolvedTitle: String,
        originalTitle: String?,
        channelId: String?,
        channelURL: String?,
        finalURL: URL,
        relFolderPrefix: String,
        formatLabel: String,
        exactDuration: Double,
        artworkFiles: [String]
    ) throws {
        let storedLocalFileName = relFolderPrefix.isEmpty
            ? finalURL.lastPathComponent
            : "\(relFolderPrefix)/\(finalURL.lastPathComponent)"

        var finalMeasureURL = finalURL
        if let ctx = modelContext {
            let creatorUID = CreatorJSONService.shared.upsertCreator(
                name: entry.artist,
                channelId: channelId,
                channelURL: channelURL,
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
                loudnessGainDB: 0.0,
                loudnessMeasured: false,
                originalTitle: originalTitle
            )
            // Rename physical media file cleanly to match the normalized song title
            TrackMetadataNormalizer.renamePhysicalFileIfNeeded(for: media)
            finalMeasureURL = media.localFileURL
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

            // Defer slow EBU R128 loudness scan to low-priority background after completion so user gets instant finish!
            let shouldMeasureLoudness = AppPreferences.shared.autoLoudnessNormalizationEnabled
                && (!AppPreferences.shared.powerSaverModeEnabled || exactDuration <= 900)
            if shouldMeasureLoudness {
                let targetUID = itemUID
                let measureURL = finalMeasureURL
                Task.detached(priority: .utility) {
                    guard let measured = await FFmpegService.shared.measureLoudnessGainDB(fileURL: measureURL) else { return }
                    await MainActor.run { [weak self] in
                        guard let ctx = self?.modelContext else { return }
                        let desc = FetchDescriptor<MediaItem>(predicate: #Predicate { $0.uid == targetUID })
                        if let track = try? ctx.fetch(desc).first {
                            track.loudnessGainDB = measured
                            track.loudnessMeasured = true
                            try? ctx.save()
                        }
                    }
                }
            }
        }

        updateJob(jobID, progress: 1.0, status: "完了", speed: "", completed: true)
        jobPayloads.removeValue(forKey: jobID)
    }

    private func downloadVideoViaYTDLPFallback(
        jobID: String,
        urlString: String,
        quality: VideoQualityOption,
        tempWorkDir: URL,
        outputURL: URL
    ) async throws {
        updateJob(jobID, progress: 0.14, status: "動画ストリームを取得中...", speed: "")
        let muxedFilter: String
        if let h = quality.maxHeight {
            muxedFilter = "best[height<=\(h)][vcodec^=avc1][acodec!=none][ext=mp4]/best[height<=\(h)][acodec!=none][ext=mp4]/best[height<=\(h)][acodec!=none]"
        } else {
            muxedFilter = "best[vcodec^=avc1][acodec!=none][ext=mp4]/best[acodec!=none][ext=mp4]/best[acodec!=none]"
        }
        let muxedTemplate = tempWorkDir.appendingPathComponent("muxed.%(ext)s").path

        do {
            try await YTDLPBackend.shared.download(
                arguments: ["--newline", "--no-playlist", "-f", muxedFilter, "-o", muxedTemplate, urlString],
                jobID: jobID,
                allowFormatStripFallback: false
            ) { prog, _ in
                Task { @MainActor in
                    if prog >= 0 {
                        self.updateJob(jobID, progress: 0.14 + prog * 0.68, status: "動画DL中 \(Int(prog * 100))%")
                    }
                }
            }
            if let muxedFile = Self.firstFile(in: tempWorkDir, prefix: "muxed.") {
                if muxedFile.pathExtension.lowercased() == "mp4" {
                    try? FileManager.default.removeItem(at: outputURL)
                    try FileManager.default.moveItem(at: muxedFile, to: outputURL)
                } else {
                    updateJob(jobID, progress: 0.84, status: "FFmpeg で MP4 に最適化中...", speed: "")
                    try await FFmpegService.shared.remuxToMP4(inputURL: muxedFile, outputURL: outputURL)
                }
                return
            }
        } catch {
            if Task.isCancelled { return }
        }

        // Split video + audio fallback merged in-process via FFmpegKit
        let videoFilter: String
        if let h = quality.maxHeight {
            videoFilter = "bestvideo[height<=\(h)][vcodec^=avc1][ext=mp4]/bestvideo[height<=\(h)][ext=mp4]/bestvideo[height<=\(h)]/bestvideo"
        } else {
            videoFilter = "bestvideo[vcodec^=avc1][ext=mp4]/bestvideo[ext=mp4]/bestvideo"
        }
        let videoTemplate = tempWorkDir.appendingPathComponent("video.%(ext)s").path
        let audioTemplate = tempWorkDir.appendingPathComponent("audio.%(ext)s").path

        updateJob(jobID, progress: 0.14, status: "映像トラックを取得中...", speed: "")
        try await YTDLPBackend.shared.download(
            arguments: ["--newline", "--no-playlist", "-f", videoFilter, "-o", videoTemplate, urlString],
            jobID: "\(jobID)_v"
        ) { prog, _ in
            Task { @MainActor in
                if prog >= 0 {
                    self.updateJob(jobID, progress: 0.14 + prog * 0.42, status: "映像DL中 \(Int(prog * 100))%")
                }
            }
        }
        if Task.isCancelled { return }

        updateJob(jobID, progress: 0.56, status: "音声トラックを取得中...", speed: "")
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
            updateJob(jobID, progress: 0.84, status: "FFmpeg で映像と音声を結合中...", speed: "")
            try await FFmpegService.shared.mergeVideoAndAudio(videoURL: videoFile, audioURL: audioFile, outputURL: outputURL)
        } else {
            updateJob(jobID, progress: 0.84, status: "FFmpeg で MP4 に最適化中...", speed: "")
            try await FFmpegService.shared.remuxToMP4(inputURL: videoFile, outputURL: outputURL)
        }
    }

    // MARK: - Helpers

    private final class DualProgressTracker: @unchecked Sendable {
        private let lock = NSLock()
        private var vWritten: Int64 = 0, vTotal: Int64 = 0, vBPS: Double = 0, vFrac: Double = 0
        private var aWritten: Int64 = 0, aTotal: Int64 = 0, aBPS: Double = 0, aFrac: Double = 0

        func update(isVideo: Bool, frac: Double, written: Int64, total: Int64, bps: Double) -> (fraction: Double, written: Int64, total: Int64, bps: Double) {
            lock.lock()
            defer { lock.unlock() }
            if isVideo {
                vWritten = written; vTotal = max(total, 0); vBPS = bps; if frac >= 0 { vFrac = frac }
            } else {
                aWritten = written; aTotal = max(total, 0); aBPS = bps; if frac >= 0 { aFrac = frac }
            }
            let sumW = vWritten + aWritten
            let sumT = vTotal + aTotal
            let combinedFrac: Double
            if vTotal > 0 && aTotal > 0 {
                combinedFrac = min(1.0, Double(sumW) / Double(sumT))
            } else {
                combinedFrac = min(1.0, vFrac * 0.78 + aFrac * 0.22)
            }
            return (combinedFrac, sumW, sumT, vBPS + aBPS)
        }
    }

    private nonisolated static func fetchThumbnailData(from url: URL?) async -> Data? {
        guard let url else { return nil }
        var req = URLRequest(url: url, timeoutInterval: 10)
        req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 18_1 like Mac OS X) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
        guard let (data, _) = try? await URLSession.shared.data(for: req), !data.isEmpty else { return nil }
        return data
    }

    private nonisolated static func formatTransferStats(written: Int64, total: Int64, bps: Double) -> String {
        let wMB = String(format: "%.1f", Double(written) / 1_048_576.0)
        let sizePart = total > 0
            ? "\(wMB) / \(String(format: "%.1f MB", Double(total) / 1_048_576.0))"
            : "\(wMB) MB"
        if bps >= 1_048_576 {
            return String(format: "%.1f MB/s · %@", bps / 1_048_576.0, sizePart)
        } else if bps >= 1024 {
            return String(format: "%.0f KB/s · %@", bps / 1024.0, sizePart)
        }
        return sizePart
    }

    private static func firstFile(in directory: URL, prefix: String) -> URL? {
        let items = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return items.first { $0.lastPathComponent.hasPrefix(prefix) }
    }

    private func updateJobTitle(_ jobID: String, title: String) {
        guard let idx = jobs.firstIndex(where: { $0.id == jobID }) else { return }
        jobs[idx].title = title
    }

    private func updateJob(
        _ jobID: String,
        progress: Double?,
        status: String,
        speed: String? = nil,
        completed: Bool = false
    ) {
        guard let idx = jobs.firstIndex(where: { $0.id == jobID }) else { return }
        if let p = progress { jobs[idx].progress = min(max(p, 0), 1) }
        jobs[idx].statusText = status
        if let speed { jobs[idx].speedText = speed }
        jobs[idx].isCompleted = completed
    }

    private func markJobFailed(jobID: String, error: String) {
        if let idx = jobs.firstIndex(where: { $0.id == jobID }) {
            jobs[idx].errorMessage = error
            jobs[idx].speedText = ""
            jobs[idx].statusText = "失敗"
        }
    }
}
