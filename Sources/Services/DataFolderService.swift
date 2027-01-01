// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import Foundation
import AVFoundation
import UIKit
import SwiftData

/// Manages iOS Files app (`Documents/`) integration:
/// - Ensures `ReEXMedia`, `ReEXArtwork`, `ReEXImport`, `ReEXBackup` exist and are visible in Files.
/// - Scans `Documents/ReEXImport/` and `Documents/` root for user-dropped audio/video files,
///   extracts embedded ID3/MP4 metadata & artwork, moves them into `ReEXMedia/`, and registers them.
/// - Detects manually placed unregistered files in `ReEXMedia/`.
/// - Exports portable JSON backups to `ReEXBackup/`.
@MainActor
final class DataFolderService {
    static let shared = DataFolderService()
    private init() {}

    static let supportedAudioExtensions: Set<String> = ["mp3", "m4a", "flac", "wav", "aac", "ogg", "opus", "aiff"]
    static let supportedVideoExtensions: Set<String> = ["mp4", "mov", "m4v", "mkv", "webm"]

    static var allSupportedExtensions: Set<String> {
        supportedAudioExtensions.union(supportedVideoExtensions)
    }

    /// Generates a Files-app-friendly filename such as `アスノヨゾラ哨戒班 [trk-1a2b3c4d].flac`
    static func makeSafeMediaFileName(title: String, uid: String, ext: String) -> String {
        let invalid = CharacterSet(charactersIn: "/\\:*?\"<>|\r\n\t")
        let cleaned = title
            .components(separatedBy: invalid)
            .joined(separator: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = String(cleaned.prefix(48)).trimmingCharacters(in: .whitespacesAndNewlines)
        let shortUID = String(uid.prefix(12))
        if prefix.isEmpty {
            return "\(uid).\(ext)"
        }
        return "\(prefix) [\(shortUID)].\(ext)"
    }

    func ensureDirectoriesAndReadme() {
        StoragePaths.ensureAllDirectoriesExist()
        // iOS Files app ("このiPhone内 -> Re:EX") requires at least one visible file directly inside Documents/ to appear immediately.
        let topReadmeURL = StoragePaths.documentsDirectory.appendingPathComponent("ReEX_フォルダの使い方.txt")
        let topText = """
        Re:EX アプリ別データフォルダ構成（Paths.json でフォルダ名・パス変更可能）
        - Paths.json : 全システムフォルダ名・パスの設定ファイル（アプリ設定から変更可）
        - ReEX/      : 音楽・動画（Media/ 内のフォルダはアプリのフォルダと完全同化）、ジャケット(Artwork/)、歌詞(.lrc)、管理JSON(Data/library.json, playback.json, stats.json, cookies.txt)、自動取込(Import/)、バックアップ(Backup/)
        - Revolver/  : ユーザースクリプト(UserScripts/*.user.js)、ブックマーク・履歴・パッチ・設定(Data/)、GMストレージ、APIWatcher
        - ReZIP/     : 漫画・アーカイブライブラリ(Library/)、セーブ(Saves/)、解凍(Extract/)、設定・ロック(Data/)
        - ReTube/    : 設定・ジェスチャー・パッチ状態(Data/settings.json)
        - ReWatch/   : ダウンロード(Downloads/)、視聴リスト・再生位置(Data/library.json)
        - ReVoice/   : カスタム効果音(SFX/)、効果音メタ(Data/custom_sfx.json)
        """
        if (try? String(contentsOf: topReadmeURL, encoding: .utf8)) != topText {
            try? topText.write(to: topReadmeURL, atomically: true, encoding: .utf8)
        }
        let readmeURL = StoragePaths.importDirectory.appendingPathComponent("README_ここに曲や動画を入れると自動取り込み.txt")
        if !FileManager.default.fileExists(atPath: readmeURL.path) {
            let text = """
            【Re:EX 自動取り込みフォルダ】
            1. このフォルダに音楽 (.mp3 / .m4a / .flac / .wav) や動画 (.mp4 / .mov) を入れると、
               Re:EX を開いたときに自動で Media フォルダへ移動・登録されます。
            2. Media フォルダ内にサブフォルダを作って曲を入れると、Re:EX 内の「フォルダ」と自動同化します。
            """
            try? text.write(to: readmeURL, atomically: true, encoding: .utf8)
        }
    }

    static let autoBackupFileName = "library.json"
    private var lastAutoBackupAt: Date = .distantPast
    private var saveObserver: NSObjectProtocol?
    private var pendingSyncTask: Task<Void, Never>?

    /// Observes every SwiftData save (jacket changes, creator links, playlists, folders, lyrics, downloads, renames)
    /// and debounces a write to `ReEX/Data/library.json` + `stats.json` so all visible management files stay current.
    func startObservingPairingChanges(context: ModelContext) {
        guard saveObserver == nil else { return }
        saveObserver = NotificationCenter.default.addObserver(
            forName: Notification.Name("NSManagedObjectContextDidSave"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.schedulePairingSync(context: context)
            }
        }
    }

    func schedulePairingSync(context: ModelContext, delaySeconds: Double = 2.0) {
        pendingSyncTask?.cancel()
        pendingSyncTask = Task { @MainActor [weak self] in
            let ns = UInt64(max(0.2, delaySeconds) * 1_000_000_000)
            try? await Task.sleep(nanoseconds: ns)
            guard !Task.isCancelled else { return }
            self?.saveAutoBackupSnapshot(context: context, force: true)
        }
    }

    // MARK: - Folder <-> Real Filesystem Directory Assimilation

    static func sanitizeFolderSegment(_ raw: String) -> String {
        let invalid = CharacterSet(charactersIn: "/\\:*?\"<>|\0\r\n\t")
        let cleaned = raw
            .components(separatedBy: invalid)
            .joined(separator: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "フォルダ" : String(cleaned.prefix(60))
    }

    static func relativeFolderPath(for folder: FolderItem, folderByUID: [String: FolderItem]) -> String {
        var parts: [String] = []
        var visited = Set<String>()
        var current: FolderItem? = folder
        while let cur = current, !visited.contains(cur.uid) {
            visited.insert(cur.uid)
            parts.append(sanitizeFolderSegment(cur.name))
            if let parentUID = cur.parentFolderUID {
                current = folderByUID[parentUID]
            } else {
                current = nil
            }
        }
        return parts.reversed().joined(separator: "/")
    }

    static func directoryURL(for folder: FolderItem, folderByUID: [String: FolderItem]) -> URL {
        let rel = relativeFolderPath(for: folder, folderByUID: folderByUID)
        var url = StoragePaths.mediaDirectory
        for comp in rel.split(separator: "/") {
            url = url.appendingPathComponent(String(comp), isDirectory: true)
        }
        return url
    }

    /// Creates a `FolderItem` AND its matching real directory inside `ReEX/Media/`.
    @discardableResult
    func createFolder(name: String, parentFolderUID: String? = nil, context: ModelContext) -> FolderItem {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = trimmed.isEmpty ? "新規フォルダ" : trimmed
        let existingFolders = (try? context.fetch(FetchDescriptor<FolderItem>())) ?? []
        var byUID = Dictionary(existingFolders.map { ($0.uid, $0) }, uniquingKeysWith: { f, _ in f })

        let folder = FolderItem(name: finalName, parentFolderUID: parentFolderUID)
        context.insert(folder)
        byUID[folder.uid] = folder

        let dirURL = Self.directoryURL(for: folder, folderByUID: byUID)
        try? FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
        try? context.save()
        return folder
    }

    /// Moves a track's physical file into the folder's real directory (or `Media/` root if `folder == nil`)
    /// and keeps `track.localFileName` & `track.folderUID` assimilated with the filesystem path.
    func moveTrack(_ track: MediaItem, toFolder folder: FolderItem?, context: ModelContext) {
        let fm = FileManager.default
        let allFolders = (try? context.fetch(FetchDescriptor<FolderItem>())) ?? []
        let byUID = Dictionary(allFolders.map { ($0.uid, $0) }, uniquingKeysWith: { f, _ in f })

        let baseName = (track.localFileName as NSString).lastPathComponent
        guard !baseName.isEmpty else {
            track.folderUID = folder?.uid
            try? context.save()
            return
        }

        let targetRelFolder = folder.map { Self.relativeFolderPath(for: $0, folderByUID: byUID) } ?? ""
        let targetDir = targetRelFolder.isEmpty
            ? StoragePaths.mediaDirectory
            : StoragePaths.mediaDirectory.appendingPathComponent(targetRelFolder, isDirectory: true)
        try? fm.createDirectory(at: targetDir, withIntermediateDirectories: true)

        let srcURL = track.localFileURL
        var destName = baseName
        var destURL = targetDir.appendingPathComponent(destName)

        if srcURL.standardizedFileURL.path != destURL.standardizedFileURL.path {
            if fm.fileExists(atPath: srcURL.path) {
                if fm.fileExists(atPath: destURL.path) {
                    let stem = (baseName as NSString).deletingPathExtension
                    let ext = (baseName as NSString).pathExtension
                    destName = ext.isEmpty ? "\(stem)_\(Int(Date().timeIntervalSince1970))" : "\(stem)_\(Int(Date().timeIntervalSince1970)).\(ext)"
                    destURL = targetDir.appendingPathComponent(destName)
                }
                try? fm.moveItem(at: srcURL, to: destURL)
            }
            track.localFileName = targetRelFolder.isEmpty ? destName : "\(targetRelFolder)/\(destName)"
        }

        track.folderUID = folder?.uid
        try? context.save()
    }

    /// Renames a `FolderItem` AND renames its real directory under `ReEX/Media/`, updating all nested track relative paths.
    func renameFolder(_ folder: FolderItem, to rawNewName: String, context: ModelContext) {
        let trimmed = rawNewName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != folder.name else { return }

        let allFolders = (try? context.fetch(FetchDescriptor<FolderItem>())) ?? []
        let byUID = Dictionary(allFolders.map { ($0.uid, $0) }, uniquingKeysWith: { f, _ in f })
        let oldRel = Self.relativeFolderPath(for: folder, folderByUID: byUID)
        let oldURL = Self.directoryURL(for: folder, folderByUID: byUID)

        folder.name = trimmed
        let newRel = Self.relativeFolderPath(for: folder, folderByUID: byUID)
        let newURL = Self.directoryURL(for: folder, folderByUID: byUID)

        if oldRel != newRel {
            if FileManager.default.fileExists(atPath: oldURL.path) {
                try? AppPathConfig.moveOrMergeDirectory(from: oldURL, to: newURL)
            } else {
                try? FileManager.default.createDirectory(at: newURL, withIntermediateDirectories: true)
            }

            let allTracks = (try? context.fetch(FetchDescriptor<MediaItem>())) ?? []
            let oldPrefix = oldRel + "/"
            for t in allTracks {
                if t.localFileName.hasPrefix(oldPrefix) {
                    let suffix = String(t.localFileName.dropFirst(oldPrefix.count))
                    t.localFileName = "\(newRel)/\(suffix)"
                }
            }
        }
        try? context.save()
    }

    /// Deletes a `FolderItem`, moving all contained tracks physically out to its parent folder (or `Media/` root).
    func deleteFolder(_ folder: FolderItem, context: ModelContext) {
        let allFolders = (try? context.fetch(FetchDescriptor<FolderItem>())) ?? []
        let byUID = Dictionary(allFolders.map { ($0.uid, $0) }, uniquingKeysWith: { f, _ in f })
        let parentFolder = folder.parentFolderUID.flatMap { byUID[$0] }
        let oldDirURL = Self.directoryURL(for: folder, folderByUID: byUID)

        let allTracks = (try? context.fetch(FetchDescriptor<MediaItem>())) ?? []
        for t in allTracks where t.folderUID == folder.uid {
            moveTrack(t, toFolder: parentFolder, context: context)
        }
        // Re-parent any child folders
        for child in allFolders where child.parentFolderUID == folder.uid {
            child.parentFolderUID = folder.parentFolderUID
        }

        context.delete(folder)
        try? context.save()

        if let remaining = try? FileManager.default.contentsOfDirectory(atPath: oldDirURL.path), remaining.isEmpty {
            try? FileManager.default.removeItem(at: oldDirURL)
        }
    }

    /// Returns the relative directory path inside `ReEX/Media/` for a given `folderUID`, ensuring the directory exists on disk.
    func resolveAndEnsureFolderRelativePath(folderUID: String?, context: ModelContext?) -> String {
        guard let folderUID, let context else { return "" }
        let allFolders = (try? context.fetch(FetchDescriptor<FolderItem>())) ?? []
        let byUID = Dictionary(allFolders.map { ($0.uid, $0) }, uniquingKeysWith: { f, _ in f })
        guard let folder = byUID[folderUID] else { return "" }
        let rel = Self.relativeFolderPath(for: folder, folderByUID: byUID)
        let dirURL = StoragePaths.mediaDirectory.appendingPathComponent(rel, isDirectory: true)
        try? FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
        return rel
    }

    /// Bidirectional reconciliation between `FolderItem`s and real subdirectories under `ReEX/Media/`.
    private func reconcileFoldersAndMoveLegacyFlatFiles(context: ModelContext) -> Bool {
        let fm = FileManager.default
        let folders = (try? context.fetch(FetchDescriptor<FolderItem>())) ?? []
        let byUID = Dictionary(folders.map { ($0.uid, $0) }, uniquingKeysWith: { f, _ in f })
        let tracks = (try? context.fetch(FetchDescriptor<MediaItem>())) ?? []
        var changed = false

        // 1. Ensure every FolderItem has a real directory on disk
        for fl in folders {
            let dirURL = Self.directoryURL(for: fl, folderByUID: byUID)
            if !fm.fileExists(atPath: dirURL.path) {
                try? fm.createDirectory(at: dirURL, withIntermediateDirectories: true)
            }
        }

        // 2. If a track has `folderUID != nil` but its file still sits in Media/ root (legacy flat layout),
        //    physically move it into its folder's real subdirectory.
        for track in tracks where !track.isInTrash && !track.localFileName.isEmpty {
            guard let fid = track.folderUID, let folder = byUID[fid] else { continue }
            let expectedFolderRel = Self.relativeFolderPath(for: folder, folderByUID: byUID)
            let expectedPrefix = expectedFolderRel + "/"
            guard !track.localFileName.hasPrefix(expectedPrefix) else { continue }

            let srcURL = track.localFileURL
            if fm.fileExists(atPath: srcURL.path) {
                let baseName = (track.localFileName as NSString).lastPathComponent
                let destDir = StoragePaths.mediaDirectory.appendingPathComponent(expectedFolderRel, isDirectory: true)
                try? fm.createDirectory(at: destDir, withIntermediateDirectories: true)
                let destURL = destDir.appendingPathComponent(baseName)
                if srcURL.standardizedFileURL.path != destURL.standardizedFileURL.path {
                    if !fm.fileExists(atPath: destURL.path) {
                        if (try? fm.moveItem(at: srcURL, to: destURL)) != nil {
                            track.localFileName = "\(expectedFolderRel)/\(baseName)"
                            changed = true
                        }
                    } else {
                        track.localFileName = "\(expectedFolderRel)/\(baseName)"
                        changed = true
                    }
                }
            }
        }
        return changed
    }

    private func ensureFolderHierarchy(
        forRelativeDir relDir: String,
        folderByRelPath: inout [String: FolderItem],
        context: ModelContext
    ) -> FolderItem? {
        let trimmed = relDir.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !trimmed.isEmpty else { return nil }
        if let existing = folderByRelPath[trimmed] { return existing }

        let parts = trimmed.split(separator: "/").map(String.init)
        var builtPath = ""
        var parentUID: String? = nil
        var leaf: FolderItem? = nil

        for part in parts {
            builtPath = builtPath.isEmpty ? part : "\(builtPath)/\(part)"
            if let found = folderByRelPath[builtPath] {
                parentUID = found.uid
                leaf = found
            } else {
                let created = FolderItem(name: part, parentFolderUID: parentUID)
                context.insert(created)
                folderByRelPath[builtPath] = created
                parentUID = created.uid
                leaf = created
            }
        }
        return leaf
    }

    // MARK: - Individual `.lrc` Lyrics File Sync (`ReEX/Lyrics/`)

    static func lyricsFileName(for track: MediaItem) -> String {
        makeSafeMediaFileName(title: track.title, uid: track.uid, ext: "lrc")
    }

    func writeLyricsFile(for track: MediaItem) {
        guard let lrc = track.syncedLyricsLRC?.trimmingCharacters(in: .whitespacesAndNewlines),
              !lrc.isEmpty else { return }
        let fileName = Self.lyricsFileName(for: track)
        let url = StoragePaths.lyricsDirectory.appendingPathComponent(fileName)
        if (try? String(contentsOf: url, encoding: .utf8)) != lrc {
            try? lrc.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    /// Exports all track lyrics to `.lrc` files under `ReEX/Lyrics/` and imports any user-added/edited `.lrc` files back.
    @discardableResult
    func syncLyricsFiles(context: ModelContext) -> Int {
        let fm = FileManager.default
        let lyricsDir = StoragePaths.lyricsDirectory
        let tracks = (try? context.fetch(FetchDescriptor<MediaItem>())) ?? []
        var importedFromDisk = 0

        // 1. Index existing `.lrc` files on disk by short UID token and by stem
        let diskURLs = (try? fm.contentsOfDirectory(
            at: lyricsDir,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        var lrcByShortUID: [String: URL] = [:]
        var lrcByStem: [String: URL] = [:]
        for u in diskURLs where u.pathExtension.lowercased() == "lrc" {
            let name = u.lastPathComponent
            if let token = CreatorJSONService.extractShortUIDToken(from: name) {
                lrcByShortUID[token] = u
            }
            let stem = u.deletingPathExtension().lastPathComponent.lowercased()
            lrcByStem[stem] = u
        }

        for track in tracks where !track.isInTrash {
            let shortToken = String(track.uid.prefix(12))
            let matchedURL = lrcByShortUID[shortToken]
                ?? lrcByStem[track.title.lowercased()]
                ?? lrcByStem[((track.localFileName as NSString).lastPathComponent as NSString).deletingPathExtension.lowercased()]

            if let diskURL = matchedURL,
               let diskText = try? String(contentsOf: diskURL, encoding: .utf8),
               !diskText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let current = track.syncedLyricsLRC?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if current.isEmpty {
                    track.syncedLyricsLRC = diskText
                    importedFromDisk += 1
                }
            } else if let current = track.syncedLyricsLRC?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !current.isEmpty {
                writeLyricsFile(for: track)
            }
        }

        if importedFromDisk > 0 {
            try? context.save()
        }
        return importedFromDisk
    }

    // MARK: - Listening Statistics File Export (`ReEX/Data/stats.json`)

    private struct StatsExportDTO: Codable {
        struct TrackStat: Codable {
            var uid: String
            var title: String
            var artist: String
            var playCount: Int
            var totalListenedSeconds: Double
            var isFavorite: Bool
            var lastPlayedAt: Date?
        }
        struct CreatorStat: Codable {
            var uid: String?
            var name: String
            var totalListenedSeconds: Double
            var totalPlayCount: Int
        }
        var schemaVersion: Int = 1
        var updatedAt: Date = Date()
        var totalTracks: Int
        var totalPlayCount: Int
        var totalListenedSeconds: Double
        var recentSearchQueries: [String]
        var topTracks: [TrackStat]
        var topCreators: [CreatorStat]
        var playHistory: [PlayHistoryJSONDTO]
    }

    func exportStatsJSON(context: ModelContext) {
        let tracks = ((try? context.fetch(FetchDescriptor<MediaItem>())) ?? []).filter { !$0.isInTrash }
        let history = (try? context.fetch(FetchDescriptor<PlayHistoryEntry>(sortBy: [SortDescriptor(\.playedAt, order: .reverse)]))) ?? []

        let totalPlays = tracks.reduce(0) { $0 + $1.playCount }
        let totalSec = tracks.reduce(0.0) { $0 + $1.totalListenedSeconds }

        let topTracks = tracks
            .filter { $0.playCount > 0 || $0.totalListenedSeconds > 0 }
            .sorted { $0.totalListenedSeconds > $1.totalListenedSeconds }
            .map {
                StatsExportDTO.TrackStat(
                    uid: $0.uid,
                    title: $0.title,
                    artist: $0.artist,
                    playCount: $0.playCount,
                    totalListenedSeconds: $0.totalListenedSeconds,
                    isFavorite: $0.isFavorite,
                    lastPlayedAt: $0.lastPlayedAt
                )
            }

        var creatorAgg: [String: (uid: String?, sec: Double, plays: Int)] = [:]
        for t in tracks {
            let key = t.artist.isEmpty ? "Unknown" : t.artist
            var cur = creatorAgg[key] ?? (t.creatorUID, 0, 0)
            if cur.uid == nil { cur.uid = t.creatorUID }
            cur.sec += t.totalListenedSeconds
            cur.plays += t.playCount
            creatorAgg[key] = cur
        }
        let topCreators = creatorAgg
            .map { StatsExportDTO.CreatorStat(uid: $0.value.uid, name: $0.key, totalListenedSeconds: $0.value.sec, totalPlayCount: $0.value.plays) }
            .sorted { $0.totalListenedSeconds > $1.totalListenedSeconds }

        let recentQueries = UserDefaults.standard.stringArray(forKey: "reex_recent_online_queries") ?? []
        let dto = StatsExportDTO(
            updatedAt: Date(),
            totalTracks: tracks.count,
            totalPlayCount: totalPlays,
            totalListenedSeconds: totalSec,
            recentSearchQueries: recentQueries,
            topTracks: topTracks,
            topCreators: topCreators,
            playHistory: history.map {
                PlayHistoryJSONDTO(
                    uid: $0.uid,
                    trackUID: $0.trackUID,
                    trackTitle: $0.trackTitle,
                    artistName: $0.artistName,
                    creatorUID: $0.creatorUID,
                    playedAt: $0.playedAt,
                    listenedSeconds: $0.listenedSeconds
                )
            }
        )

        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        if let data = try? enc.encode(dto) {
            try? data.write(to: StoragePaths.statsFileURL, options: .atomic)
        }
    }

    // MARK: - Data Folder Sync (Recursive + Real Folder Assimilation)

    /// Scans `ReEX/Import/`, `Documents/` root, and recursively scans `ReEX/Media/` (syncing subdirectories as `FolderItem`s)
    /// plus `ReEX/Lyrics/` (`.lrc` files). Returns the number of newly registered or updated tracks.
    @discardableResult
    func syncDataFolders(context: ModelContext) async -> Int {
        ensureDirectoriesAndReadme()

        let fm = FileManager.default
        let didMigrateFlat = reconcileFoldersAndMoveLegacyFlatFiles(context: context)

        let existingFolders = (try? context.fetch(FetchDescriptor<FolderItem>())) ?? []
        let folderByUID = Dictionary(existingFolders.map { ($0.uid, $0) }, uniquingKeysWith: { f, _ in f })
        var folderByRelPath: [String: FolderItem] = [:]
        for fl in existingFolders {
            folderByRelPath[Self.relativeFolderPath(for: fl, folderByUID: folderByUID)] = fl
        }

        let existingTracks = (try? context.fetch(FetchDescriptor<MediaItem>())) ?? []
        var knownRelPaths = Set(existingTracks.map { $0.localFileName })
        var trackByRelPath = Dictionary(existingTracks.map { ($0.localFileName, $0) }, uniquingKeysWith: { first, _ in first })
        var trackByBaseName = Dictionary(existingTracks.map { (($0.localFileName as NSString).lastPathComponent, $0) }, uniquingKeysWith: { first, _ in first })

        var importedCount = 0

        // 1. Scan Import/ and Documents/ root -> move into Media/ and register
        let dropDirs = [StoragePaths.importDirectory, StoragePaths.documentsDirectory]
        for dir in dropDirs {
            guard let urls = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
            ) else { continue }

            for fileURL in urls {
                let isRegular = (try? fileURL.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) ?? false
                guard isRegular else { continue }

                let ext = fileURL.pathExtension.lowercased()
                guard Self.allSupportedExtensions.contains(ext) else { continue }

                let incomingName = fileURL.lastPathComponent
                if let matchedTrack = trackByRelPath[incomingName] ?? trackByBaseName[incomingName] {
                    let targetURL = matchedTrack.localFileURL
                    if !fm.fileExists(atPath: targetURL.path) {
                        do {
                            try fm.createDirectory(at: targetURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                            try fm.moveItem(at: fileURL, to: targetURL)
                            if let sz = (try? fm.attributesOfItem(atPath: targetURL.path)[.size] as? Int64), sz > 0 {
                                matchedTrack.fileSizeBytes = sz
                            }
                            importedCount += 1
                            continue
                        } catch {
                            continue
                        }
                    }
                }

                let uid = "trk-\(UUID().uuidString.lowercased())"
                let meta = await extractMetadata(from: fileURL)
                let destFileName = Self.makeSafeMediaFileName(title: meta.title, uid: uid, ext: ext)
                let destURL = StoragePaths.mediaDirectory.appendingPathComponent(destFileName)

                do {
                    if fm.fileExists(atPath: destURL.path) {
                        try fm.removeItem(at: destURL)
                    }
                    try fm.moveItem(at: fileURL, to: destURL)
                    knownRelPaths.insert(destFileName)
                    let item = buildMediaItem(uid: uid, fileName: destFileName, fileURL: destURL, ext: ext, meta: meta)
                    context.insert(item)
                    trackByRelPath[destFileName] = item
                    trackByBaseName[destFileName] = item
                    importedCount += 1
                } catch {
                    continue
                }
            }
        }

        // 2. Recursively scan Media/ to assimilate subdirectories as FolderItems and register/relink tracks
        let mediaRootPath = StoragePaths.mediaDirectory.standardizedFileURL.path
        if let enumerator = fm.enumerator(
            at: StoragePaths.mediaDirectory,
            includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) {
            var discoveredDirs: [String] = []
            var discoveredFiles: [(url: URL, relPath: String, relDir: String)] = []

            for case let url as URL in enumerator {
                let vals = try? url.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey])
                let stdPath = url.standardizedFileURL.path
                guard stdPath.hasPrefix(mediaRootPath + "/") else { continue }
                let rel = String(stdPath.dropFirst(mediaRootPath.count + 1))

                if vals?.isDirectory == true {
                    discoveredDirs.append(rel)
                } else if vals?.isRegularFile == true {
                    let ext = url.pathExtension.lowercased()
                    guard Self.allSupportedExtensions.contains(ext) else { continue }
                    let relDir = (rel as NSString).deletingLastPathComponent
                    discoveredFiles.append((url, rel, relDir))
                }
            }

            // Ensure every real subdirectory inside Media/ exists as a FolderItem
            for relDir in discoveredDirs.sorted() {
                _ = ensureFolderHierarchy(forRelativeDir: relDir, folderByRelPath: &folderByRelPath, context: context)
            }

            for entry in discoveredFiles {
                let owningFolder = entry.relDir.isEmpty
                    ? nil
                    : ensureFolderHierarchy(forRelativeDir: entry.relDir, folderByRelPath: &folderByRelPath, context: context)

                if let existing = trackByRelPath[entry.relPath] {
                    if existing.folderUID != owningFolder?.uid {
                        existing.folderUID = owningFolder?.uid
                        importedCount += 1
                    }
                    continue
                }

                // If the user moved an existing track to another folder via the iOS Files app,
                // relink it instead of creating a duplicate!
                let baseName = entry.url.lastPathComponent
                if let movedTrack = trackByBaseName[baseName], !fm.fileExists(atPath: movedTrack.localFileURL.path) {
                    movedTrack.localFileName = entry.relPath
                    movedTrack.folderUID = owningFolder?.uid
                    knownRelPaths.insert(entry.relPath)
                    trackByRelPath[entry.relPath] = movedTrack
                    importedCount += 1
                    continue
                }

                guard !knownRelPaths.contains(entry.relPath) else { continue }
                let ext = entry.url.pathExtension.lowercased()
                let uid = "trk-\(UUID().uuidString.lowercased())"
                let meta = await extractMetadata(from: entry.url)
                let item = buildMediaItem(uid: uid, fileName: entry.relPath, fileURL: entry.url, ext: ext, meta: meta)
                item.folderUID = owningFolder?.uid
                context.insert(item)
                knownRelPaths.insert(entry.relPath)
                trackByRelPath[entry.relPath] = item
                trackByBaseName[baseName] = item
                importedCount += 1
            }
        }

        // 3. Sync `.lrc` lyrics files bidirectionally
        let lyricsSynced = syncLyricsFiles(context: context)

        if importedCount > 0 || didMigrateFlat || lyricsSynced > 0 {
            try? context.save()
            saveAutoBackupSnapshot(context: context, force: true)
        }
        return importedCount
    }

    func exportBackupToFolder(context: ModelContext) throws -> URL {
        ensureDirectoriesAndReadme()
        let json = try CreatorJSONService.shared.exportLibraryJSON(context: context)
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyyMMdd_HHmmss"
        let fileName = "ReEX_Backup_\(fmt.string(from: Date())).json"
        let outURL = StoragePaths.backupDirectory.appendingPathComponent(fileName)
        try json.write(to: outURL, atomically: true, encoding: .utf8)
        // Also refresh the live pairing manifest at ReEX/Data/library.json + stats.json
        try? json.write(to: StoragePaths.pairingManifestURL, atomically: true, encoding: .utf8)
        exportStatsJSON(context: context)
        lastAutoBackupAt = Date()
        return outURL
    }

    /// Maintains the user-accessible management files (`ReEX/Data/library.json` and `ReEX/Data/stats.json`)
    /// containing all Track <-> Media <-> Jacket <-> Creator <-> Playlist <-> Folder links and listening stats.
    /// Never overwrites an existing pairing file when SwiftData is empty.
    func saveAutoBackupSnapshot(context: ModelContext, force: Bool = false) {
        let now = Date()
        if !force && now.timeIntervalSince(lastAutoBackupAt) < 10 { return }

        let trackCount = (try? context.fetchCount(FetchDescriptor<MediaItem>())) ?? 0
        let creatorCount = (try? context.fetchCount(FetchDescriptor<CreatorProfile>())) ?? 0
        let playlistCount = (try? context.fetchCount(FetchDescriptor<PlaylistItem>())) ?? 0
        guard trackCount > 0 || creatorCount > 0 || playlistCount > 0 else { return }

        ensureDirectoriesAndReadme()
        guard let json = try? CreatorJSONService.shared.exportLibraryJSON(context: context) else { return }
        if (try? json.write(to: StoragePaths.pairingManifestURL, atomically: true, encoding: .utf8)) != nil {
            lastAutoBackupAt = now
            exportStatsJSON(context: context)
            let legacyAuto = StoragePaths.backupDirectory.appendingPathComponent("ReEX_AutoBackup.json")
            if FileManager.default.fileExists(atPath: legacyAuto.path) {
                try? FileManager.default.removeItem(at: legacyAuto)
            }
        }
    }

    /// Lists `Documents/ReEX_Library.json` and all `.json` backup files inside `Documents/ReEXBackup/` sorted newest first.
    func listBackupJSONFiles() -> [URL] {
        ensureDirectoriesAndReadme()
        let fm = FileManager.default
        var results: [URL] = []

        if fm.fileExists(atPath: StoragePaths.pairingManifestURL.path) {
            results.append(StoragePaths.pairingManifestURL)
        }

        if let urls = try? fm.contentsOfDirectory(
            at: StoragePaths.backupDirectory,
            includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) {
            for u in urls {
                let isReg = (try? u.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) ?? false
                if isReg && u.pathExtension.lowercased() == "json" {
                    results.append(u)
                }
            }
        }

        return results.sorted { a, b in
            let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return da > db
        }
    }

    /// Finds the newest valid Re:EX pairing/backup JSON across `Documents/ReEX_Library.json` and `Documents/ReEXBackup/`.
    func findLatestValidBackupJSON() -> (url: URL, data: Data, dto: ReEXLibraryExportDTO)? {
        var best: (url: URL, data: Data, dto: ReEXLibraryExportDTO)? = nil
        for url in listBackupJSONFiles() {
            guard let data = try? Data(contentsOf: url),
                  !data.isEmpty,
                  let dto = try? CreatorJSONService.shared.decodeLibraryBackupDTO(from: data),
                  (!dto.tracks.isEmpty || !dto.creators.isEmpty) else {
                continue
            }
            if let current = best {
                if dto.exportedAt > current.dto.exportedAt {
                    best = (url, data, dto)
                }
            } else {
                best = (url, data, dto)
            }
        }
        return best
    }

    /// Automatically recovers jacket pairings, creator links, playlists, folders, and track metadata on launch when
    /// SwiftData was wiped (e.g. re-sideload after certificate revocation) while `Documents/` survived.
    @discardableResult
    func autoRestoreFromBackupFolderIfNeeded(context: ModelContext) -> LibraryImportReport? {
        ensureDirectoriesAndReadme()
        let existingTracks = (try? context.fetch(FetchDescriptor<MediaItem>())) ?? []
        let existingCreators = (try? context.fetch(FetchDescriptor<CreatorProfile>())) ?? []

        let isDatabaseFresh = existingTracks.isEmpty && existingCreators.isEmpty
        let hasOnlyUnlinkedTracks = existingCreators.isEmpty
            && !existingTracks.isEmpty
            && existingTracks.allSatisfy { $0.creatorUID == nil }

        guard isDatabaseFresh || hasOnlyUnlinkedTracks else { return nil }
        guard let latest = findLatestValidBackupJSON() else { return nil }

        return try? CreatorJSONService.shared.importLibraryJSON(
            from: latest.data,
            context: context,
            restorePreferences: isDatabaseFresh
        )
    }

    private func buildMediaItem(
        uid: String,
        fileName: String,
        fileURL: URL,
        ext: String,
        meta: (title: String, artist: String, duration: Double, artworkData: Data?)
    ) -> MediaItem {
        let size = (try? FileManager.default.attributesOfItem(atPath: fileURL.path)[.size] as? Int64) ?? 0
        let isVideo = Self.supportedVideoExtensions.contains(ext)

        var artworkFiles: [String] = []
        if let data = meta.artworkData, !data.isEmpty {
            let artName = "\(uid)_cover0.jpg"
            let artURL = StoragePaths.artworkDirectory.appendingPathComponent(artName)
            try? data.write(to: artURL)
            artworkFiles.append(artName)
        }

        return MediaItem(
            uid: uid,
            title: meta.title,
            artist: meta.artist,
            localFileName: fileName,
            isVideo: isVideo,
            formatLabel: ext.uppercased(),
            durationSeconds: meta.duration,
            fileSizeBytes: size,
            artworkFileNames: artworkFiles
        )
    }

    /// Extracts a cover frame from the opening (~2s / 10%) of a local video file so it has a jacket image automatically.
    static func extractVideoThumbnail(from url: URL, duration: Double) async -> Data? {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 720, height: 720)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 1.0, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 1.0, preferredTimescale: 600)

        let targetSec: Double = duration > 4 ? min(max(duration * 0.10, 1.5), 3.0) : max(duration * 0.25, 0.2)
        let candidates = [CMTime(seconds: targetSec, preferredTimescale: 600), CMTime(seconds: 0.5, preferredTimescale: 600), .zero]
        for time in candidates {
            if let cgImg = try? await generator.image(at: time).image {
                let uiImg = UIImage(cgImage: cgImg)
                if let jpg = uiImg.jpegData(compressionQuality: 0.85) {
                    return jpg
                }
            }
        }
        return nil
    }

    private func extractMetadata(from url: URL) async -> (title: String, artist: String, duration: Double, artworkData: Data?) {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        var title = url.deletingPathExtension().lastPathComponent
        var artist = "ローカルファイル"
        var artworkData: Data? = nil

        let durSec = (try? await asset.load(.duration).seconds) ?? 0
        let duration = durSec.isFinite && durSec > 0 ? durSec : 0

        if let metadata = try? await asset.load(.commonMetadata) {
            for item in metadata {
                guard let key = item.commonKey else { continue }
                switch key {
                case .commonKeyTitle:
                    if let val = try? await item.load(.stringValue), !val.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        title = val
                    }
                case .commonKeyArtist:
                    if let val = try? await item.load(.stringValue), !val.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        artist = val
                    }
                case .commonKeyArtwork:
                    if let data = try? await item.load(.dataValue), !data.isEmpty {
                        artworkData = data
                    }
                default:
                    break
                }
            }
        }

        if artworkData == nil {
            let ext = url.pathExtension.lowercased()
            if Self.supportedVideoExtensions.contains(ext) {
                artworkData = await Self.extractVideoThumbnail(from: url, duration: duration)
            }
        }

        return (title, artist, duration, artworkData)
    }
}
