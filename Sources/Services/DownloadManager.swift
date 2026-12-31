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

    /// Enqueues a direct HTTP/HTTPS media file, HLS (`.m3u8`) URL, or any URL supported by a registered `ReEXMediaResolverPlugin`.
    func enqueueFromURL(
        urlString: String,
        mode: DownloadMode,
        videoQuality: VideoQualityOption,
        audioFormat: AudioOutputFormat,
        folderUID: String?,
        playlistUID: String?,
        autoCreatePlaylistForList: Bool = true
    ) async {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let url = URL(string: trimmed) else {
            lastError = "有効な URL を入力してください"
            return
        }

        isFetchingMetadata = true
        lastError = nil
        defer { isFetchingMetadata = false }

        let meta = await ReEXExtensionRegistry.shared.fetchMetadata(for: url)
        let rawName = url.deletingPathExtension().lastPathComponent
        let fallbackTitle = rawName.isEmpty || rawName == "/" ? (url.host ?? "Media") : (rawName.removingPercentEncoding ?? rawName)

        enqueueEntry(
            id: UUID().uuidString,
            title: meta?.title ?? fallbackTitle,
            artist: meta?.artist ?? (url.host ?? "Web"),
            webpageURL: trimmed,
            duration: meta?.durationSeconds ?? 0,
            thumbnailURL: meta?.thumbnailURL,
            platform: MediaSourcePlatform.detect(from: trimmed),
            mode: mode,
            videoQuality: videoQuality,
            audioFormat: audioFormat,
            folderUID: folderUID,
            playlistUID: playlistUID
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

        let bgID = UIApplication.shared.beginBackgroundTask(withName: "ReEXDownload-\(jobID)") {}
        defer {
            if bgID != .invalid {
                UIApplication.shared.endBackgroundTask(bgID)
            }
        }

        let tempWorkDir = StoragePaths.tempDirectory.appendingPathComponent("dl_\(jobID)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempWorkDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempWorkDir) }

        do {
            updateJob(jobID, progress: 0.08, status: "ストリームを確認中...")
            let resolved = await ReEXExtensionRegistry.shared.resolveStream(
                for: sourceURL,
                preferVideo: job.mode == .video
            )
            let downloadURL = resolved?.url ?? sourceURL
            var headers = resolved?.headers ?? [:]
            let isHLS = resolved?.isHLS == true || downloadURL.pathExtension.lowercased() == "m3u8" || downloadURL.absoluteString.lowercased().contains(".m3u8")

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
                if FileManager.default.fileExists(atPath: staged.path) {
                    try? FileManager.default.removeItem(at: staged)
                }
                try FileManager.default.moveItem(at: tempLocalURL, to: staged)
                rawInputURL = staged
            }

            if Task.isCancelled { return }

            let itemUID = UUID().uuidString
            let finalExt: String
            let formatLabel: String
            if job.mode == .video {
                finalExt = "mp4"
                formatLabel = "MP4"
            } else {
                switch job.audioFormat {
                case .flacLossless: finalExt = "flac"; formatLabel = "FLAC"
                case .mp3High: finalExt = "mp3"; formatLabel = "MP3"
                case .m4aBest: finalExt = "m4a"; formatLabel = "M4A"
                case .wavLossless: finalExt = "wav"; formatLabel = "WAV"
                }
            }

            let relFolderPrefix = DataFolderService.shared.resolveAndEnsureFolderRelativePath(
                folderUID: job.targetFolderUID,
                context: modelContext
            )
            let mediaDir = relFolderPrefix.isEmpty
                ? StoragePaths.mediaDirectory
                : StoragePaths.mediaDirectory.appendingPathComponent(relFolderPrefix, isDirectory: true)
            try? FileManager.default.createDirectory(at: mediaDir, withIntermediateDirectories: true)

            let baseFileName = "\(itemUID).\(finalExt)"
            let finalURL = mediaDir.appendingPathComponent(baseFileName)
            let storedLocalFileName = relFolderPrefix.isEmpty ? baseFileName : "\(relFolderPrefix)/\(baseFileName)"

            if job.mode == .video {
                if rawInputURL.pathExtension.lowercased() == "mp4" {
                    try? FileManager.default.removeItem(at: finalURL)
                    try FileManager.default.moveItem(at: rawInputURL, to: finalURL)
                } else {
                    updateJob(jobID, progress: 0.72, status: "FFmpeg で MP4 へ変換中...")
                    try await FFmpegService.shared.remuxToMP4(inputURL: rawInputURL, outputURL: finalURL)
                }
            } else {
                if rawInputURL.pathExtension.lowercased() == finalExt {
                    try? FileManager.default.removeItem(at: finalURL)
                    try FileManager.default.moveItem(at: rawInputURL, to: finalURL)
                } else {
                    updateJob(jobID, progress: 0.72, status: "FFmpeg で \(formatLabel) へ変換中...")
                    _ = try await FFmpegService.shared.convertAudio(
                        inputURL: rawInputURL,
                        outputBaseURL: finalURL.deletingPathExtension(),
                        format: job.audioFormat,
                        title: resolved?.suggestedTitle ?? entry.title,
                        artist: entry.artist
                    )
                }
            }

            if Task.isCancelled { return }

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
                    title: resolved?.suggestedTitle ?? entry.title,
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
