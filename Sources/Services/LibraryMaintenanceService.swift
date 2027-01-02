// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import Foundation
import AVFoundation
import SwiftData

struct StorageBreakdown {
    var audioBytes: Int64 = 0
    var videoBytes: Int64 = 0
    var artworkBytes: Int64 = 0
    var cacheBytes: Int64 = 0

    var totalBytes: Int64 {
        audioBytes + videoBytes + artworkBytes + cacheBytes
    }

    static func formatBytes(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: max(0, bytes))
    }
}

/// Handles:
/// 1. Precise media duration probing (fixes VBR/remuxed duration mismatch at track end)
/// 2. Automatic daily library repair (runs once every 24h in background)
/// 3. Storage breakdown calculation and safe cache cleanup
@MainActor
final class LibraryMaintenanceService {
    static let shared = LibraryMaintenanceService()
    private init() {}

    private static let lastRepairKey = "reex_last_auto_repair_timestamp"
    private var isRepairRunning = false

    /// Measures exact duration from the actual local audio/video file using precise timing.
    static func preciseDuration(of url: URL) async -> Double {
        guard FileManager.default.fileExists(atPath: url.path) else { return 0 }
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let cmDur = try? await asset.load(.duration) else { return 0 }
        let sec = CMTimeGetSeconds(cmDur)
        return (sec.isFinite && sec > 0) ? sec : 0
    }

    /// Moves a track to Trash (kept for 30 days before auto-purge).
    func moveToTrash(_ track: MediaItem, context: ModelContext) {
        track.deletedAt = Date()
        try? context.save()
    }

    /// Restores a track from Trash back to the library.
    func restoreFromTrash(_ track: MediaItem, context: ModelContext) {
        track.deletedAt = nil
        try? context.save()
    }

    /// Permanently deletes a track's local media file, artworks, and SwiftData record.
    func permanentlyDelete(_ track: MediaItem, context: ModelContext) {
        let fm = FileManager.default
        if !track.localFileName.isEmpty {
            try? fm.removeItem(at: track.localFileURL)
        }
        for art in track.artworkFileNames where !art.isEmpty {
            let artURL = StoragePaths.artworkDirectory.appendingPathComponent(art)
            try? fm.removeItem(at: artURL)
        }
        context.delete(track)
        try? context.save()
    }

    /// Permanently deletes all tracks currently in Trash.
    @discardableResult
    func emptyTrash(context: ModelContext) -> Int {
        let all = (try? context.fetch(FetchDescriptor<MediaItem>())) ?? []
        let trashed = all.filter { $0.isInTrash }
        let fm = FileManager.default
        for track in trashed {
            if !track.localFileName.isEmpty {
                try? fm.removeItem(at: track.localFileURL)
            }
            for art in track.artworkFileNames where !art.isEmpty {
                try? fm.removeItem(at: StoragePaths.artworkDirectory.appendingPathComponent(art))
            }
            context.delete(track)
        }
        if !trashed.isEmpty {
            try? context.save()
        }
        return trashed.count
    }

    /// Auto-purges tracks that have been in Trash for `retentionDays` (default 30 days).
    @discardableResult
    func purgeExpiredTrash(context: ModelContext, retentionDays: Int = 30) -> Int {
        let all = (try? context.fetch(FetchDescriptor<MediaItem>())) ?? []
        let cutoff = Date().addingTimeInterval(-Double(retentionDays) * 86_400.0)
        let expired = all.filter { ($0.deletedAt ?? .distantFuture) <= cutoff }
        let fm = FileManager.default
        for track in expired {
            if !track.localFileName.isEmpty {
                try? fm.removeItem(at: track.localFileURL)
            }
            for art in track.artworkFileNames where !art.isEmpty {
                try? fm.removeItem(at: StoragePaths.artworkDirectory.appendingPathComponent(art))
            }
            context.delete(track)
        }
        if !expired.isEmpty {
            try? context.save()
        }
        return expired.count
    }

    /// Runs automatic maintenance at most once every 24 hours unless `force` is true.
    @discardableResult
    func runDailyAutoRepairIfNeeded(context: ModelContext, force: Bool = false) async -> Int {
        _ = purgeExpiredTrash(context: context, retentionDays: 30)
        guard !isRepairRunning else { return 0 }
        let now = Date().timeIntervalSince1970
        let last = UserDefaults.standard.double(forKey: Self.lastRepairKey)
        if !force && (now - last) < 86_400 {
            return 0
        }

        isRepairRunning = true
        defer {
            isRepairRunning = false
            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Self.lastRepairKey)
        }

        let tracks = (try? context.fetch(FetchDescriptor<MediaItem>())) ?? []
        var fixedCount = 0

        // 1. Deduplicate MediaItems pointing to the exact same localFileName
        var groupedByFile: [String: [MediaItem]] = [:]
        for t in tracks where !t.localFileName.isEmpty {
            groupedByFile[t.localFileName, default: []].append(t)
        }
        var deletedUIDs = Set<String>()
        for (_, group) in groupedByFile where group.count > 1 {
            // Keep the richest entry (prefer creatorUID, artwork, lyrics, earliest addedAt)
            let sorted = group.sorted { a, b in
                let scoreA = (a.creatorUID != nil ? 4 : 0) + (!a.artworkFileNames.isEmpty ? 2 : 0) + (a.syncedLyricsLRC != nil ? 1 : 0)
                let scoreB = (b.creatorUID != nil ? 4 : 0) + (!b.artworkFileNames.isEmpty ? 2 : 0) + (b.syncedLyricsLRC != nil ? 1 : 0)
                if scoreA != scoreB { return scoreA > scoreB }
                return a.addedAt < b.addedAt
            }
            guard let keeper = sorted.first else { continue }
            for dup in sorted.dropFirst() {
                keeper.playCount += dup.playCount
                keeper.totalListenedSeconds += dup.totalListenedSeconds
                if dup.isFavorite { keeper.isFavorite = true }
                if keeper.creatorUID == nil, let cid = dup.creatorUID { keeper.creatorUID = cid }
                if keeper.syncedLyricsLRC == nil, let lrc = dup.syncedLyricsLRC { keeper.syncedLyricsLRC = lrc }
                if keeper.artworkFileNames.isEmpty, !dup.artworkFileNames.isEmpty { keeper.artworkFileNames = dup.artworkFileNames }
                deletedUIDs.insert(dup.uid)
                context.delete(dup)
                fixedCount += 1
            }
        }

        // 2. Repair track durations, missing video thumbnails & auto loudness
        var loudnessMeasuredThisRun = 0
        let maxLoudnessPerAutoRun = force ? 60 : 3
        let isThermalNominal = ProcessInfo.processInfo.thermalState == .nominal
        for track in tracks where !deletedUIDs.contains(track.uid) {
            var changed = false

            // Measure exact file duration if missing or potentially off by > 1.5s
            let fileURL = track.localFileURL
            if FileManager.default.fileExists(atPath: fileURL.path) {
                let exactDur = await Self.preciseDuration(of: fileURL)
                if exactDur > 0 && abs(exactDur - track.durationSeconds) > 1.2 {
                    track.durationSeconds = exactDur
                    changed = true
                }
                if track.fileSizeBytes <= 0,
                   let size = (try? FileManager.default.attributesOfItem(atPath: fileURL.path)[.size] as? Int64) {
                    track.fileSizeBytes = size
                    changed = true
                }
                // Generate cover thumbnail from opening frames if local video has no artwork
                if track.isVideo && track.artworkFileNames.isEmpty {
                    if let thumbData = await DataFolderService.extractVideoThumbnail(from: fileURL, duration: track.durationSeconds) {
                        let artName = "\(track.uid)_cover0.jpg"
                        let artURL = StoragePaths.artworkDirectory.appendingPathComponent(artName)
                        if (try? thumbData.write(to: artURL)) != nil {
                            track.artworkFileNames = [artName]
                            changed = true
                        }
                    }
                }
                // Auto-measure EBU R128 loudness ONLY when device is cool (or user explicitly tapped repair)
                if !track.loudnessMeasured && loudnessMeasuredThisRun < maxLoudnessPerAutoRun && (force || isThermalNominal) {
                    if let gain = await FFmpegService.shared.measureLoudnessGainDB(fileURL: fileURL) {
                        track.loudnessGainDB = gain
                        track.loudnessMeasured = true
                        loudnessMeasuredThisRun += 1
                        changed = true
                    }
                }
            }

            if changed {
                fixedCount += 1
            }
        }

        // 3. Backfill missing YouTube / Niconico channel avatars for existing creators
        let avatarFixed = await CreatorJSONService.shared.backfillMissingCreatorAvatars(
            context: context,
            maxCount: force ? 50 : 10
        )
        fixedCount += avatarFixed

        if fixedCount > 0 {
            try? context.save()
        }
        return fixedCount
    }

    /// Computes live storage breakdown across Audio, Video, Artwork, and Temporary Cache.
    func computeStorageBreakdown() async -> StorageBreakdown {
        let videoExts = DataFolderService.supportedVideoExtensions
        return await Task.detached(priority: .utility) {
            let fm = FileManager.default
            var result = StorageBreakdown()

            let mediaDir = StoragePaths.mediaDirectory
            if let enumerator = fm.enumerator(
                at: mediaDir,
                includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                options: [.skipsHiddenFiles]
            ) {
                for case let u as URL in enumerator {
                    let vals = try? u.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                    guard vals?.isRegularFile == true else { continue }
                    let size = Int64(vals?.fileSize ?? 0)
                    let ext = u.pathExtension.lowercased()
                    if videoExts.contains(ext) {
                        result.videoBytes += size
                    } else {
                        result.audioBytes += size
                    }
                }
            }

            result.artworkBytes = Self.directorySize(StoragePaths.artworkDirectory)
            result.cacheBytes = Self.directorySize(StoragePaths.tempDirectory)
                + Int64(URLCache.shared.currentDiskUsage)
            return result
        }.value
    }

    /// Clears temporary files and URLCache safely without touching saved library media.
    func clearTemporaryCaches() {
        let fm = FileManager.default
        if let items = try? fm.contentsOfDirectory(at: StoragePaths.tempDirectory, includingPropertiesForKeys: nil) {
            for item in items {
                try? fm.removeItem(at: item)
            }
        }
        URLCache.shared.removeAllCachedResponses()
    }

    /// Scans all downloaded videos in the library and converts any black-screen / undecodable codecs
    /// (VP9, unsupported AV1, `hev1`-tagged HEVC) into iOS-native H.264/hvc1 MP4 in place.
    func repairIncompatibleVideos(
        context: ModelContext,
        onProgress: @escaping @MainActor (String) -> Void
    ) async -> (checked: Int, repaired: Int) {
        let allTracks = (try? context.fetch(FetchDescriptor<MediaItem>())) ?? []
        let videos = allTracks.filter { $0.isVideo && !$0.localFileName.isEmpty }
        guard !videos.isEmpty else { return (0, 0) }

        var checked = 0
        var repaired = 0

        for (index, video) in videos.enumerated() {
            let fileURL = video.localFileURL
            guard FileManager.default.fileExists(atPath: fileURL.path) else { continue }
            checked += 1
            onProgress("動画を検査中 (\(index + 1)/\(videos.count)): \(video.title)")

            let probe = await FFmpegService.inspectVideoPlayability(url: fileURL)
            guard probe.hasVideoTrack && !probe.isPlayable else { continue }

            onProgress("黒画面動画をH.264へ修復中 (\(index + 1)/\(videos.count)): \(video.title)")
            if let didFix = try? await FFmpegService.shared.ensureAVPlayerCompatibleMP4(url: fileURL),
               didFix {
                repaired += 1
                if let size = (try? FileManager.default.attributesOfItem(atPath: fileURL.path)[.size] as? Int64) {
                    video.fileSizeBytes = size
                }
                if !video.formatLabel.contains("H.264") {
                    video.formatLabel += " (H.264)"
                }
                if video.artworkFileNames.isEmpty,
                   let thumbData = await DataFolderService.extractVideoThumbnail(from: fileURL, duration: video.durationSeconds) {
                    let artName = "\(video.uid)_cover0.jpg"
                    let artURL = StoragePaths.artworkDirectory.appendingPathComponent(artName)
                    if (try? thumbData.write(to: artURL)) != nil {
                        video.artworkFileNames = [artName]
                    }
                }
                try? context.save()
            }
        }

        return (checked, repaired)
    }

    nonisolated private static func directorySize(_ dir: URL) -> Int64 {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(at: dir, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles]) else {
            return 0
        }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            total += Int64((try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return total
    }
}
