// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import Foundation
import SwiftData
import Compression
import zlib

/// Progress update emitted during uncompressed ZIP backup export / import.
struct ArchiveTransferProgress: Sendable {
    var phase: String
    var completedFiles: Int
    var totalFiles: Int
    var processedBytes: Int64
    var totalBytes: Int64
    var currentFileName: String

    var fraction: Double {
        if totalBytes > 0 {
            return min(1.0, max(0.0, Double(processedBytes) / Double(totalBytes)))
        }
        guard totalFiles > 0 else { return 0 }
        return min(1.0, max(0.0, Double(completedFiles) / Double(totalFiles)))
    }
}

enum FullBackupArchiveError: LocalizedError {
    case cannotCreateArchive
    case invalidArchive
    case unsupportedCompression(UInt16)
    case decompressionFailed
    case emptyArchive

    var errorDescription: String? {
        switch self {
        case .cannotCreateArchive:
            return "バックアップZIPファイルの作成に失敗しました"
        case .invalidArchive:
            return "有効なZIPファイルではありません"
        case .unsupportedCompression(let method):
            return "未対応のZIP圧縮方式です (method \(method))"
        case .decompressionFailed:
            return "ZIPデータの展開に失敗しました"
        case .emptyArchive:
            return "バックアップ対象のデータが見つかりませんでした"
        }
    }
}

/// High-speed, zero-heat, streaming **uncompressed (STORE, method 0) ZIP / ZIP64** full backup & restore service.
///
/// - **Export**: Writes `ReEX_FullBackup_yyyyMMdd_HHmmss.zip` in `Documents/ReEXBackup/` using STORE (uncompressed)
///   with 1-pass hardware-accelerated `zlib.crc32` and automatic ZIP64 support (>4GB safe, constant ~2MB RAM).
/// - **Import**: Supports both uncompressed (STORE) and compressed (DEFLATE) ZIP / ZIP64 archives, including
///   Re:EX full backups and manually zipped `Re:EX` / `Documents` folders from the iOS Files app.
final class FullBackupArchiveService {
    static let shared = FullBackupArchiveService()
    private init() {}

    // MARK: - Quick Peek (for ReEXApp.onOpenURL routing)

    /// Fast Central Directory peek (<5ms) to distinguish a Re:EX backup ZIP from a Re:ZIP comic archive.
    static func isReEXBackupArchive(url: URL) -> Bool {
        let lowerName = url.lastPathComponent.lowercased()
        if lowerName.hasPrefix("reex_") || lowerName.contains("reex_fullbackup") || lowerName.contains("reexbackup") {
            return true
        }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let entries = try? StreamingZip64Reader.listEntries(at: url) else {
            return false
        }
        for entry in entries {
            let norm = normalizeEntryPath(entry.name)
            if norm.contains("ReEXMedia/")
                || norm.contains("ReEX/Media/")
                || norm.contains("ReEXBackup/")
                || norm.contains("ReEX/Data/")
                || norm.contains("ReEXArtwork/")
                || norm.contains("ReEX/Artwork/")
                || norm.hasSuffix("ReEX_Library.json")
                || norm.hasSuffix("ReEX_AutoBackup.json")
                || norm.hasSuffix("ReEX/Data/library.json") {
                return true
            }
        }
        return false
    }

    // MARK: - Full Export (Uncompressed STORE ZIP64)

    /// Exports the entire Re:EX library (metadata JSON v2, all media files, all artwork/avatars/banners, and optional cookies)
    /// into an uncompressed (STORE) ZIP64 archive inside `Documents/ReEXBackup/`.
    @MainActor
    func exportFullUncompressedBackup(
        context: ModelContext,
        includeCookies: Bool = false,
        onProgress: @escaping @MainActor (ArchiveTransferProgress) -> Void
    ) async throws -> URL {
        DataFolderService.shared.ensureDirectoriesAndReadme()

        // 1. Snapshot SwiftData catalog to v2 JSON on MainActor
        let libraryJSON = try CreatorJSONService.shared.exportLibraryJSON(context: context)
        guard let libraryJSONData = libraryJSON.data(using: .utf8) else {
            throw FullBackupArchiveError.cannotCreateArchive
        }
        let cookiesText = includeCookies ? CookieStore.load() : ""
        let cookiesData = (!cookiesText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            ? cookiesText.data(using: .utf8)
            : nil

        let fmt = DateFormatter()
        fmt.dateFormat = "yyyyMMdd_HHmmss"
        let archiveName = "ReEX_FullBackup_\(fmt.string(from: Date())).zip"
        let outputURL = StoragePaths.backupDirectory.appendingPathComponent(archiveName)
        let mediaDir = StoragePaths.mediaDirectory
        let artworkDir = StoragePaths.artworkDirectory
        let lyricsDir = StoragePaths.lyricsDirectory
        let dataDir = StoragePaths.dataDirectory
        let pathsConfigURL = AppPathConfig.shared.configFileURL

        onProgress(ArchiveTransferProgress(
            phase: "ファイル一覧を収集中...",
            completedFiles: 0,
            totalFiles: 1,
            processedBytes: 0,
            totalBytes: Int64(libraryJSONData.count),
            currentFileName: "ReEX_Library.json"
        ))

        // 2. Stream files on a background utility task (zero MainActor blocking, constant ~2MB RAM)
        return try await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            var fileEntries: [(archivePath: String, fileURL: URL, size: Int64)] = []
            var totalBytes: Int64 = Int64(libraryJSONData.count) + Int64(cookiesData?.count ?? 0)

            let collectRecursive: (URL, String, Set<String>) -> Void = { dir, prefix, excludedNames in
                let rootPath = dir.standardizedFileURL.path
                guard let enumerator = fm.enumerator(
                    at: dir,
                    includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                    options: [.skipsHiddenFiles]
                ) else { return }

                var collected: [(String, URL, Int64)] = []
                for case let url as URL in enumerator {
                    let vals = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                    guard vals?.isRegularFile == true else { continue }
                    if excludedNames.contains(url.lastPathComponent) { continue }
                    let stdPath = url.standardizedFileURL.path
                    guard stdPath.hasPrefix(rootPath + "/") else { continue }
                    let rel = String(stdPath.dropFirst(rootPath.count + 1))
                    let size = Int64(vals?.fileSize ?? 0)
                    collected.append(("\(prefix)/\(rel)", url, size))
                    totalBytes += size
                }
                collected.sort { $0.0 < $1.0 }
                fileEntries.append(contentsOf: collected)
            }

            collectRecursive(mediaDir, "ReEX/Media", [])
            collectRecursive(artworkDir, "ReEX/Artwork", [])
            collectRecursive(lyricsDir, "ReEX/Lyrics", [])
            collectRecursive(dataDir, "ReEX/Data", ["library.json", "cookies.txt"])
            if fm.fileExists(atPath: pathsConfigURL.path),
               let sz = (try? fm.attributesOfItem(atPath: pathsConfigURL.path)[.size] as? Int64) {
                fileEntries.append(("Paths.json", pathsConfigURL, sz))
                totalBytes += sz
            }

            let totalFiles = fileEntries.count + 1 + (cookiesData != nil ? 1 : 0)
            let tmpURL = StoragePaths.tempDirectory.appendingPathComponent("export_\(UUID().uuidString).zip")
            defer { try? fm.removeItem(at: tmpURL) }

            let writer = try StreamingStoreZip64Writer(outputURL: tmpURL, modificationDate: Date())
            var completed = 0
            var processedBytes: Int64 = 0
            var lastUIReport = Date.distantPast

            let reportProgress: (String, Bool) -> Void = { fileName, force in
                let now = Date()
                if !force && now.timeIntervalSince(lastUIReport) < 0.12 { return }
                lastUIReport = now
                let snapshot = ArchiveTransferProgress(
                    phase: "無圧縮ZIPを作成中...",
                    completedFiles: completed,
                    totalFiles: totalFiles,
                    processedBytes: processedBytes,
                    totalBytes: totalBytes,
                    currentFileName: fileName
                )
                Task { @MainActor in onProgress(snapshot) }
            }

            // Write unified pairing manifest into ReEX/Data/library.json
            try writer.addData(path: "ReEX/Data/library.json", data: libraryJSONData)
            completed += 1
            processedBytes += Int64(libraryJSONData.count)
            reportProgress("library.json", true)

            if let cookiesData {
                try writer.addData(path: "ReEX/Data/cookies.txt", data: cookiesData)
                completed += 1
                processedBytes += Int64(cookiesData.count)
            }

            for item in fileEntries {
                try writer.addFile(path: item.archivePath, fileURL: item.fileURL) { chunkBytes in
                    processedBytes += chunkBytes
                    reportProgress(item.fileURL.lastPathComponent, false)
                }
                completed += 1
                reportProgress(item.fileURL.lastPathComponent, false)
            }

            try writer.finalize()

            if fm.fileExists(atPath: outputURL.path) {
                try fm.removeItem(at: outputURL)
            }
            try fm.moveItem(at: tmpURL, to: outputURL)

            let finalSnapshot = ArchiveTransferProgress(
                phase: "完了",
                completedFiles: totalFiles,
                totalFiles: totalFiles,
                processedBytes: totalBytes,
                totalBytes: totalBytes,
                currentFileName: archiveName
            )
            await MainActor.run { onProgress(finalSnapshot) }
            return outputURL
        }.value
    }

    // MARK: - Full Import (Uncompressed STORE or DEFLATE ZIP / ZIP64)

    /// Restores media files, artworks, creators, work↔creator links, folders, playlists, play history,
    /// preferences, and optional cookies from a Re:EX backup ZIP or a manually zipped `Re:EX` folder.
    @MainActor
    func importFullBackupArchive(
        from zipURL: URL,
        context: ModelContext,
        onProgress: @escaping @MainActor (ArchiveTransferProgress) -> Void
    ) async throws -> LibraryImportReport {
        DataFolderService.shared.ensureDirectoriesAndReadme()

        let scoped = zipURL.startAccessingSecurityScopedResource()
        defer { if scoped { zipURL.stopAccessingSecurityScopedResource() } }

        let mediaDir = StoragePaths.mediaDirectory
        let artworkDir = StoragePaths.artworkDirectory
        let lyricsDir = StoragePaths.lyricsDirectory
        let dataDir = StoragePaths.dataDirectory
        let supportedMediaExts = DataFolderService.allSupportedExtensions

        onProgress(ArchiveTransferProgress(
            phase: "ZIPの目次を解析中...",
            completedFiles: 0,
            totalFiles: 1,
            processedBytes: 0,
            totalBytes: 0,
            currentFileName: zipURL.lastPathComponent
        ))

        struct ExtractedPayload: Sendable {
            var mediaCopied: Int = 0
            var artworkCopied: Int = 0
            var candidateJSONs: [(name: String, data: Data)] = []
            var cookiesText: String? = nil
        }

        // 1. Stream-extract files to disk in background (constant ~2MB RAM)
        let extracted: ExtractedPayload = try await Task.detached(priority: .userInitiated) {
            let entries = try StreamingZip64Reader.listEntries(at: zipURL)
            guard !entries.isEmpty else { throw FullBackupArchiveError.emptyArchive }

            let fm = FileManager.default
            var payload = ExtractedPayload()
            var hasExplicitMediaDir = false
            for e in entries {
                let norm = Self.normalizeEntryPath(e.name)
                if Self.extractSubpath(norm, afterDirectory: "ReEXMedia") != nil
                    || Self.extractSubpath(norm, afterDirectory: "Media") != nil {
                    hasExplicitMediaDir = true
                    break
                }
            }

            let totalBytes = entries.reduce(Int64(0)) { $0 + Int64($1.uncompSize) }
            let totalFiles = entries.count
            var completed = 0
            var processedBytes: Int64 = 0
            var lastUIReport = Date.distantPast

            let reportProgress: (String, Bool) -> Void = { fileName, force in
                let now = Date()
                if !force && now.timeIntervalSince(lastUIReport) < 0.12 { return }
                lastUIReport = now
                let snapshot = ArchiveTransferProgress(
                    phase: "ZIPからデータを展開中...",
                    completedFiles: completed,
                    totalFiles: totalFiles,
                    processedBytes: processedBytes,
                    totalBytes: totalBytes,
                    currentFileName: fileName
                )
                Task { @MainActor in onProgress(snapshot) }
            }

            for entry in entries {
                let norm = Self.normalizeEntryPath(entry.name)
                guard !Self.isIgnoredZipPath(norm) else {
                    completed += 1
                    processedBytes += Int64(entry.uncompSize)
                    continue
                }

                let fileName = (norm as NSString).lastPathComponent
                let ext = (fileName as NSString).pathExtension.lowercased()
                let docsRoot = StoragePaths.documentsDirectory

                if fileName == "Paths.json" && !norm.contains("/Backup/") {
                    let dest = docsRoot.appendingPathComponent("Paths.json")
                    if !fm.fileExists(atPath: dest.path) {
                        try? StreamingZip64Reader.extractEntryToDisk(zipURL: zipURL, entry: entry, destinationURL: dest) { _ in }
                    }
                    processedBytes += Int64(entry.uncompSize)
                } else if let moduleSub = Self.extractSubpath(norm, afterDirectory: "Revolver") {
                    let dest = docsRoot.appendingPathComponent("Revolver").appendingPathComponent(moduleSub)
                    if !Self.shouldSkipExistingFile(at: dest, expectedSize: entry.uncompSize, fm: fm) {
                        try? StreamingZip64Reader.extractEntryToDisk(zipURL: zipURL, entry: entry, destinationURL: dest) { _ in }
                    }
                    processedBytes += Int64(entry.uncompSize)
                } else if let moduleSub = Self.extractSubpath(norm, afterDirectory: "ReZIP") {
                    let dest = docsRoot.appendingPathComponent("ReZIP").appendingPathComponent(moduleSub)
                    if !Self.shouldSkipExistingFile(at: dest, expectedSize: entry.uncompSize, fm: fm) {
                        try? StreamingZip64Reader.extractEntryToDisk(zipURL: zipURL, entry: entry, destinationURL: dest) { _ in }
                    }
                    processedBytes += Int64(entry.uncompSize)
                } else if let moduleSub = Self.extractSubpath(norm, afterDirectory: "ReTube") {
                    let dest = docsRoot.appendingPathComponent("ReTube").appendingPathComponent(moduleSub)
                    if !Self.shouldSkipExistingFile(at: dest, expectedSize: entry.uncompSize, fm: fm) {
                        try? StreamingZip64Reader.extractEntryToDisk(zipURL: zipURL, entry: entry, destinationURL: dest) { _ in }
                    }
                    processedBytes += Int64(entry.uncompSize)
                } else if let moduleSub = Self.extractSubpath(norm, afterDirectory: "ReWatch") {
                    let dest = docsRoot.appendingPathComponent("ReWatch").appendingPathComponent(moduleSub)
                    if !Self.shouldSkipExistingFile(at: dest, expectedSize: entry.uncompSize, fm: fm) {
                        try? StreamingZip64Reader.extractEntryToDisk(zipURL: zipURL, entry: entry, destinationURL: dest) { _ in }
                    }
                    processedBytes += Int64(entry.uncompSize)
                } else if let moduleSub = Self.extractSubpath(norm, afterDirectory: "ReVoice") {
                    let dest = docsRoot.appendingPathComponent("ReVoice").appendingPathComponent(moduleSub)
                    if !Self.shouldSkipExistingFile(at: dest, expectedSize: entry.uncompSize, fm: fm) {
                        try? StreamingZip64Reader.extractEntryToDisk(zipURL: zipURL, entry: entry, destinationURL: dest) { _ in }
                    }
                    processedBytes += Int64(entry.uncompSize)
                } else if let mediaSub = Self.extractSubpath(norm, afterDirectory: "ReEXMedia")
                    ?? Self.extractSubpath(norm, afterDirectory: "Media") {
                    guard !fileName.isEmpty, supportedMediaExts.contains(ext) else {
                        completed += 1
                        processedBytes += Int64(entry.uncompSize)
                        continue
                    }
                    // Preserve subdirectories inside Media/ (assimilated FolderItem paths!)
                    let dest = mediaDir.appendingPathComponent(mediaSub)
                    if Self.shouldSkipExistingFile(at: dest, expectedSize: entry.uncompSize, fm: fm) {
                        processedBytes += Int64(entry.uncompSize)
                    } else {
                        try StreamingZip64Reader.extractEntryToDisk(zipURL: zipURL, entry: entry, destinationURL: dest) { delta in
                            processedBytes += delta
                            reportProgress(fileName, false)
                        }
                        payload.mediaCopied += 1
                    }
                } else if Self.extractSubpath(norm, afterDirectory: "ReEXArtwork") != nil
                    || Self.extractSubpath(norm, afterDirectory: "Artwork") != nil {
                    guard !fileName.isEmpty else {
                        completed += 1
                        processedBytes += Int64(entry.uncompSize)
                        continue
                    }
                    let dest = artworkDir.appendingPathComponent(fileName)
                    if Self.shouldSkipExistingFile(at: dest, expectedSize: entry.uncompSize, fm: fm) {
                        processedBytes += Int64(entry.uncompSize)
                    } else {
                        try StreamingZip64Reader.extractEntryToDisk(zipURL: zipURL, entry: entry, destinationURL: dest) { delta in
                            processedBytes += delta
                            reportProgress(fileName, false)
                        }
                        payload.artworkCopied += 1
                    }
                } else if Self.extractSubpath(norm, afterDirectory: "Lyrics") != nil && ext == "lrc" {
                    let dest = lyricsDir.appendingPathComponent(fileName)
                    if !Self.shouldSkipExistingFile(at: dest, expectedSize: entry.uncompSize, fm: fm) {
                        try? StreamingZip64Reader.extractEntryToDisk(zipURL: zipURL, entry: entry, destinationURL: dest) { _ in }
                    }
                    processedBytes += Int64(entry.uncompSize)
                } else if let dataSub = Self.extractSubpath(norm, afterDirectory: "Data"),
                          ["playback.json", "eq.json", "preferences.json", "stats.json"].contains(dataSub.lowercased()) {
                    let dest = dataDir.appendingPathComponent(fileName)
                    try? StreamingZip64Reader.extractEntryToDisk(zipURL: zipURL, entry: entry, destinationURL: dest) { _ in }
                    processedBytes += Int64(entry.uncompSize)
                } else if ext == "json",
                          entry.uncompSize > 0,
                          entry.uncompSize <= 64 * 1024 * 1024,
                          (Self.extractSubpath(norm, afterDirectory: "ReEXBackup") != nil
                           || Self.extractSubpath(norm, afterDirectory: "Data") == "library.json"
                           || fileName.lowercased().contains("reex")
                           || fileName.lowercased().contains("backup")
                           || fileName.lowercased() == "library.json"
                           || !norm.contains("/")) {
                    if let data = try? StreamingZip64Reader.extractEntryData(zipURL: zipURL, entry: entry), !data.isEmpty {
                        payload.candidateJSONs.append((fileName, data))
                    }
                    processedBytes += Int64(entry.uncompSize)
                } else if Self.extractSubpath(norm, afterDirectory: "ReEXMeta") == "cookies.txt"
                    || Self.extractSubpath(norm, afterDirectory: "Data") == "cookies.txt"
                    || fileName.lowercased() == "cookies.txt" {
                    if entry.uncompSize > 0, entry.uncompSize <= 4 * 1024 * 1024,
                       let data = try? StreamingZip64Reader.extractEntryData(zipURL: zipURL, entry: entry),
                       let text = String(data: data, encoding: .utf8),
                       !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        payload.cookiesText = text
                    }
                    processedBytes += Int64(entry.uncompSize)
                } else if !hasExplicitMediaDir && supportedMediaExts.contains(ext) && !fileName.isEmpty {
                    let dest = mediaDir.appendingPathComponent(fileName)
                    if Self.shouldSkipExistingFile(at: dest, expectedSize: entry.uncompSize, fm: fm) {
                        processedBytes += Int64(entry.uncompSize)
                    } else {
                        try StreamingZip64Reader.extractEntryToDisk(zipURL: zipURL, entry: entry, destinationURL: dest) { delta in
                            processedBytes += delta
                            reportProgress(fileName, false)
                        }
                        payload.mediaCopied += 1
                    }
                } else {
                    processedBytes += Int64(entry.uncompSize)
                }

                completed += 1
                reportProgress(fileName, false)
            }

            let doneSnap = ArchiveTransferProgress(
                phase: "ライブラリと作者紐付けを復元中...",
                completedFiles: totalFiles,
                totalFiles: totalFiles,
                processedBytes: totalBytes,
                totalBytes: totalBytes,
                currentFileName: "データベース復元"
            )
            await MainActor.run { onProgress(doneSnap) }
            return payload
        }.value

        // 2. Pick the newest valid ReEXLibraryExportDTO JSON and restore DB + creator links
        var report = LibraryImportReport()
        report.mediaFilesCopied = extracted.mediaCopied
        report.artworkFilesCopied = extracted.artworkCopied

        var bestCandidate: (name: String, data: Data, dto: ReEXLibraryExportDTO)? = nil
        for cand in extracted.candidateJSONs {
            guard let dto = try? CreatorJSONService.shared.decodeLibraryBackupDTO(from: cand.data) else { continue }
            if let current = bestCandidate {
                let isPrimary = cand.name == "library.json" || cand.name == "ReEX_Library.json"
                let currentPrimary = current.name == "library.json" || current.name == "ReEX_Library.json"
                if (isPrimary && !currentPrimary) || (isPrimary == currentPrimary && dto.exportedAt > current.dto.exportedAt) {
                    bestCandidate = (cand.name, cand.data, dto)
                }
            } else {
                bestCandidate = (cand.name, cand.data, dto)
            }
        }

        if let best = bestCandidate {
            let jsonReport = try CreatorJSONService.shared.importLibraryJSON(from: best.data, context: context)
            report.creatorsRestored = jsonReport.creatorsRestored
            report.foldersRestored = jsonReport.foldersRestored
            report.playlistsRestored = jsonReport.playlistsRestored
            report.tracksRestored = jsonReport.tracksRestored
            report.tracksRelinked = jsonReport.tracksRelinked
            report.playHistoryRestored = jsonReport.playHistoryRestored
            report.preferencesRestored = jsonReport.preferencesRestored

            // Persist a copy of the restored pairing manifest directly in Documents/ReEX_Library.json
            try? best.data.write(to: StoragePaths.pairingManifestURL, options: .atomic)
        }

        // 3. Restore cookies only if present and current cookie store is empty
        if let cookiesText = extracted.cookiesText,
           CookieStore.load().trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if (try? CookieStore.save(cookiesText)) != nil {
                report.cookiesRestored = true
            }
        }

        // 4. Register any additional media files from the ZIP that weren't in the JSON
        let scanned = await DataFolderService.shared.syncDataFolders(context: context)
        report.newlyScannedFiles = scanned
        DataFolderService.shared.saveAutoBackupSnapshot(context: context, force: true)

        return report
    }

    // MARK: - Path Helpers

    private static func normalizeEntryPath(_ raw: String) -> String {
        var s = raw.replacingOccurrences(of: "\\", with: "/")
        while s.hasPrefix("/") { s.removeFirst() }
        while s.hasPrefix("./") { s.removeFirst(2) }
        return s
    }

    private static func isIgnoredZipPath(_ normPath: String) -> Bool {
        if normPath.isEmpty || normPath.hasSuffix("/") { return true }
        let parts = normPath.split(separator: "/")
        for part in parts {
            if part == ".." || part == "__MACOSX" || part == ".DS_Store" || part.hasPrefix("._") {
                return true
            }
        }
        return false
    }

    private static func extractSubpath(_ normPath: String, afterDirectory dirName: String) -> String? {
        let components = normPath.split(separator: "/").map(String.init)
        guard let idx = components.firstIndex(of: dirName), idx + 1 < components.count else {
            return nil
        }
        return components[(idx + 1)...].joined(separator: "/")
    }

    private static func shouldSkipExistingFile(at url: URL, expectedSize: UInt64, fm: FileManager) -> Bool {
        guard fm.fileExists(atPath: url.path), expectedSize > 0 else { return false }
        let existingSize = (try? fm.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.uint64Value ?? 0
        return existingSize == expectedSize
    }
}

// MARK: - Streaming Uncompressed STORE ZIP64 Writer (1-pass CRC32, >4GB safe, ~2MB RAM)

private final class StreamingStoreZip64Writer {
    private struct EntryMeta {
        let nameData: Data
        let crc32: UInt32
        let size: UInt64
        let localHeaderOffset: UInt64
    }

    private static let zip64Limit: UInt64 = 0xFFFF_FFFF
    private static let chunkSize = 1024 * 1024 // 1MB streaming chunks

    private let fileHandle: FileHandle
    private let dosTime: UInt16
    private let dosDate: UInt16
    private var entries: [EntryMeta] = []
    private var currentOffset: UInt64 = 0
    private var isClosed = false

    init(outputURL: URL, modificationDate: Date) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: outputURL.path) {
            try fm.removeItem(at: outputURL)
        }
        guard fm.createFile(atPath: outputURL.path, contents: nil) else {
            throw FullBackupArchiveError.cannotCreateArchive
        }
        self.fileHandle = try FileHandle(forWritingTo: outputURL)
        let dt = Self.dosDateTime(from: modificationDate)
        self.dosTime = dt.time
        self.dosDate = dt.date
    }

    deinit {
        if !isClosed {
            try? fileHandle.close()
        }
    }

    func addData(path: String, data: Data) throws {
        let nameData = Data(path.utf8)
        let size = UInt64(data.count)
        let crc = Self.updateCRC32(zlib.crc32(0, nil, 0), with: data)
        let localOffset = currentOffset
        let header = buildLocalHeader(nameData: nameData, crc32: UInt32(truncatingIfNeeded: crc), size: size)
        try fileHandle.write(contentsOf: header)
        currentOffset += UInt64(header.count)
        if !data.isEmpty {
            try fileHandle.write(contentsOf: data)
            currentOffset += size
        }
        entries.append(EntryMeta(
            nameData: nameData,
            crc32: UInt32(truncatingIfNeeded: crc),
            size: size,
            localHeaderOffset: localOffset
        ))
    }

    /// Streams a file from disk in 1MB chunks while computing zlib CRC32 in a single pass,
    /// then patches the CRC32 directly into the local header.
    func addFile(path: String, fileURL: URL, onChunk: (Int64) -> Void) throws {
        let nameData = Data(path.utf8)
        let attrs = try FileManager.default.attributesOfItem(atPath: fileURL.path)
        let size = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
        let localOffset = currentOffset

        // Write local header with placeholder CRC32 = 0
        let header = buildLocalHeader(nameData: nameData, crc32: 0, size: size)
        try fileHandle.write(contentsOf: header)
        currentOffset += UInt64(header.count)

        let inHandle = try FileHandle(forReadingFrom: fileURL)
        defer { try? inHandle.close() }

        var crc: uLong = zlib.crc32(0, nil, 0)
        var actualWritten: UInt64 = 0

        while true {
            var shouldBreak = false
            try autoreleasepool {
                guard let chunk = try inHandle.read(upToCount: Self.chunkSize), !chunk.isEmpty else {
                    shouldBreak = true
                    return
                }
                crc = Self.updateCRC32(crc, with: chunk)
                try fileHandle.write(contentsOf: chunk)
                actualWritten += UInt64(chunk.count)
                onChunk(Int64(chunk.count))
            }
            if shouldBreak { break }
        }
        currentOffset += actualWritten

        let finalCRC = UInt32(truncatingIfNeeded: crc)
        // Patch CRC32 at offset + 14 in the local file header, then seek back to end
        var crcPatch = Data(capacity: 4)
        crcPatch.appendZipLE(finalCRC)
        try fileHandle.seek(toOffset: localOffset + 14)
        try fileHandle.write(contentsOf: crcPatch)
        // If actual size differed slightly from stat size (rare), patch 32-bit sizes when not ZIP64
        if actualWritten != size && size < Self.zip64Limit && actualWritten < Self.zip64Limit {
            var sizePatch = Data(capacity: 8)
            sizePatch.appendZipLE(UInt32(actualWritten))
            sizePatch.appendZipLE(UInt32(actualWritten))
            try fileHandle.write(contentsOf: sizePatch)
        }
        try fileHandle.seek(toOffset: currentOffset)

        entries.append(EntryMeta(
            nameData: nameData,
            crc32: finalCRC,
            size: actualWritten,
            localHeaderOffset: localOffset
        ))
    }

    func finalize() throws {
        guard !isClosed else { return }

        let cdStart = currentOffset
        var cdSize: UInt64 = 0

        for entry in entries {
            let need64Size = entry.size >= Self.zip64Limit
            let need64Offset = entry.localHeaderOffset >= Self.zip64Limit
            let need64 = need64Size || need64Offset

            var extra = Data()
            if need64 {
                let extraPayloadSize: UInt16 = (need64Size ? 16 : 0) + (need64Offset ? 8 : 0)
                extra.appendZipLE(UInt16(0x0001))
                extra.appendZipLE(extraPayloadSize)
                if need64Size {
                    extra.appendZipLE(entry.size)
                    extra.appendZipLE(entry.size)
                }
                if need64Offset {
                    extra.appendZipLE(entry.localHeaderOffset)
                }
            }

            var cd = Data(capacity: 46 + entry.nameData.count + extra.count)
            cd.appendZipLE(UInt32(0x0201_4B50))
            cd.appendZipLE(UInt16(need64 ? 0x032D : 0x0314))
            cd.appendZipLE(UInt16(need64 ? 45 : 20))
            cd.appendZipLE(UInt16(0x0800)) // UTF-8
            cd.appendZipLE(UInt16(0))      // STORE
            cd.appendZipLE(dosTime)
            cd.appendZipLE(dosDate)
            cd.appendZipLE(entry.crc32)
            cd.appendZipLE(need64Size ? UInt32(0xFFFF_FFFF) : UInt32(entry.size))
            cd.appendZipLE(need64Size ? UInt32(0xFFFF_FFFF) : UInt32(entry.size))
            cd.appendZipLE(UInt16(entry.nameData.count))
            cd.appendZipLE(UInt16(extra.count))
            cd.appendZipLE(UInt16(0))
            cd.appendZipLE(UInt16(0))
            cd.appendZipLE(UInt16(0))
            cd.appendZipLE(UInt32(0o100644 << 16))
            cd.appendZipLE(need64Offset ? UInt32(0xFFFF_FFFF) : UInt32(entry.localHeaderOffset))
            cd.append(entry.nameData)
            cd.append(extra)

            try fileHandle.write(contentsOf: cd)
            cdSize += UInt64(cd.count)
            currentOffset += UInt64(cd.count)
        }

        let needZip64EOCD = entries.count >= 0xFFFF || cdSize >= Self.zip64Limit || cdStart >= Self.zip64Limit
        if needZip64EOCD {
            let zip64EOCDOffset = currentOffset

            var z64 = Data(capacity: 56)
            z64.appendZipLE(UInt32(0x0606_4B50))
            z64.appendZipLE(UInt64(44))
            z64.appendZipLE(UInt16(45))
            z64.appendZipLE(UInt16(45))
            z64.appendZipLE(UInt32(0))
            z64.appendZipLE(UInt32(0))
            z64.appendZipLE(UInt64(entries.count))
            z64.appendZipLE(UInt64(entries.count))
            z64.appendZipLE(cdSize)
            z64.appendZipLE(cdStart)
            try fileHandle.write(contentsOf: z64)
            currentOffset += UInt64(z64.count)

            var loc = Data(capacity: 20)
            loc.appendZipLE(UInt32(0x0706_4B50))
            loc.appendZipLE(UInt32(0))
            loc.appendZipLE(zip64EOCDOffset)
            loc.appendZipLE(UInt32(1))
            try fileHandle.write(contentsOf: loc)
            currentOffset += UInt64(loc.count)
        }

        var eocd = Data(capacity: 22)
        eocd.appendZipLE(UInt32(0x0605_4B50))
        eocd.appendZipLE(UInt16(0))
        eocd.appendZipLE(UInt16(0))
        eocd.appendZipLE(UInt16(min(entries.count, 0xFFFF)))
        eocd.appendZipLE(UInt16(min(entries.count, 0xFFFF)))
        eocd.appendZipLE(cdSize >= Self.zip64Limit ? UInt32(0xFFFF_FFFF) : UInt32(cdSize))
        eocd.appendZipLE(cdStart >= Self.zip64Limit ? UInt32(0xFFFF_FFFF) : UInt32(cdStart))
        eocd.appendZipLE(UInt16(0))

        try fileHandle.write(contentsOf: eocd)
        try fileHandle.close()
        isClosed = true
    }

    private func buildLocalHeader(nameData: Data, crc32: UInt32, size: UInt64) -> Data {
        let need64 = size >= Self.zip64Limit
        var extra = Data()
        if need64 {
            extra.appendZipLE(UInt16(0x0001))
            extra.appendZipLE(UInt16(16))
            extra.appendZipLE(size)
            extra.appendZipLE(size)
        }
        var header = Data(capacity: 30 + nameData.count + extra.count)
        header.appendZipLE(UInt32(0x0403_4B50))
        header.appendZipLE(UInt16(need64 ? 45 : 20))
        header.appendZipLE(UInt16(0x0800))
        header.appendZipLE(UInt16(0)) // STORE
        header.appendZipLE(dosTime)
        header.appendZipLE(dosDate)
        header.appendZipLE(crc32)
        header.appendZipLE(need64 ? UInt32(0xFFFF_FFFF) : UInt32(size))
        header.appendZipLE(need64 ? UInt32(0xFFFF_FFFF) : UInt32(size))
        header.appendZipLE(UInt16(nameData.count))
        header.appendZipLE(UInt16(extra.count))
        header.append(nameData)
        header.append(extra)
        return header
    }

    private static func updateCRC32(_ crc: uLong, with data: Data) -> uLong {
        guard !data.isEmpty else { return crc }
        return data.withUnsafeBytes { raw in
            guard let ptr = raw.bindMemory(to: UInt8.self).baseAddress else { return crc }
            var acc = crc
            var remaining = data.count
            var offset = 0
            let maxChunk = Int(UInt32.max)
            while remaining > 0 {
                let chunk = min(remaining, maxChunk)
                acc = zlib.crc32(acc, ptr.advanced(by: offset), uInt(chunk))
                offset += chunk
                remaining -= chunk
            }
            return acc
        }
    }

    private static func dosDateTime(from date: Date) -> (time: UInt16, date: UInt16) {
        let cal = Calendar(identifier: .gregorian)
        let c = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let year = max(1980, c.year ?? 1980)
        let month = c.month ?? 1
        let day = c.day ?? 1
        let hour = c.hour ?? 0
        let minute = c.minute ?? 0
        let second = (c.second ?? 0) / 2
        let dosTime = UInt16(((hour & 0x1F) << 11) | ((minute & 0x3F) << 5) | (second & 0x1F))
        let dosDate = UInt16((((year - 1980) & 0x7F) << 9) | ((month & 0x0F) << 5) | (day & 0x1F))
        return (dosTime, dosDate)
    }
}

// MARK: - Streaming ZIP / ZIP64 Reader (STORE + DEFLATE, >4GB safe, ~2MB RAM)

private enum StreamingZip64Reader {
    struct Entry: Sendable {
        let name: String
        let method: UInt16
        let compSize: UInt64
        let uncompSize: UInt64
        let localHeaderOffset: UInt64
    }

    static func listEntries(at url: URL) throws -> [Entry] {
        let fh = try FileHandle(forReadingFrom: url)
        defer { try? fh.close() }

        let totalSize = try fh.seekToEnd()
        guard totalSize >= 22 else { throw FullBackupArchiveError.invalidArchive }

        let tailLen = min(totalSize, UInt64(65_557 + 20))
        let tailStart = totalSize - tailLen
        try fh.seek(toOffset: tailStart)
        guard let tailData = try fh.read(upToCount: Int(tailLen)) else {
            throw FullBackupArchiveError.invalidArchive
        }

        // Locate standard EOCD from end
        var eocdRel = -1
        for i in stride(from: tailData.count - 22, through: 0, by: -1) {
            if tailData.readZipU32(at: i) == 0x0605_4B50 {
                eocdRel = i
                break
            }
        }
        guard eocdRel >= 0 else { throw FullBackupArchiveError.invalidArchive }

        var entryCount = UInt64(tailData.readZipU16(at: eocdRel + 10))
        var cdSize = UInt64(tailData.readZipU32(at: eocdRel + 12))
        var cdOffset = UInt64(tailData.readZipU32(at: eocdRel + 16))

        // Check for ZIP64 EOCD Locator immediately preceding standard EOCD
        let eocdAbs = tailStart + UInt64(eocdRel)
        if eocdAbs >= 20 {
            let locAbs = eocdAbs - 20
            let locData: Data
            if locAbs >= tailStart {
                let rel = Int(locAbs - tailStart)
                locData = tailData.subdata(in: rel..<(rel + 20))
            } else {
                try fh.seek(toOffset: locAbs)
                locData = (try fh.read(upToCount: 20)) ?? Data()
            }
            if locData.count == 20 && locData.readZipU32(at: 0) == 0x0706_4B50 {
                let zip64EOCDOffset = locData.readZipU64(at: 8)
                try fh.seek(toOffset: zip64EOCDOffset)
                if let z64 = try fh.read(upToCount: 56), z64.count == 56, z64.readZipU32(at: 0) == 0x0606_4B50 {
                    entryCount = z64.readZipU64(at: 32)
                    cdSize = z64.readZipU64(at: 40)
                    cdOffset = z64.readZipU64(at: 48)
                }
            }
        }

        guard cdOffset + cdSize <= totalSize, cdSize <= 256 * 1024 * 1024 else {
            throw FullBackupArchiveError.invalidArchive
        }

        try fh.seek(toOffset: cdOffset)
        guard let cdData = try fh.read(upToCount: Int(cdSize)), cdData.count == Int(cdSize) else {
            throw FullBackupArchiveError.invalidArchive
        }

        var entries: [Entry] = []
        entries.reserveCapacity(Int(min(entryCount, 100_000)))
        var pos = 0

        for _ in 0..<entryCount {
            guard pos + 46 <= cdData.count, cdData.readZipU32(at: pos) == 0x0201_4B50 else { break }

            let flags = cdData.readZipU16(at: pos + 8)
            let method = cdData.readZipU16(at: pos + 10)
            var compSize = UInt64(cdData.readZipU32(at: pos + 20))
            var uncompSize = UInt64(cdData.readZipU32(at: pos + 24))
            let nameLen = Int(cdData.readZipU16(at: pos + 28))
            let extraLen = Int(cdData.readZipU16(at: pos + 30))
            let commentLen = Int(cdData.readZipU16(at: pos + 32))
            var localOffset = UInt64(cdData.readZipU32(at: pos + 42))

            let nameStart = pos + 46
            let extraStart = nameStart + nameLen
            let nextPos = extraStart + extraLen + commentLen
            guard nextPos <= cdData.count else { break }

            let nameData = cdData.subdata(in: nameStart..<extraStart)
            let name = decodeFileName(nameData, flags: flags)

            // Parse ZIP64 extra field (0x0001) if any 32-bit field is 0xFFFFFFFF
            if extraLen >= 4 && (uncompSize == 0xFFFF_FFFF || compSize == 0xFFFF_FFFF || localOffset == 0xFFFF_FFFF) {
                var ep = extraStart
                let extraEnd = extraStart + extraLen
                while ep + 4 <= extraEnd {
                    let headerID = cdData.readZipU16(at: ep)
                    let dataSize = Int(cdData.readZipU16(at: ep + 2))
                    let fieldStart = ep + 4
                    let fieldEnd = fieldStart + dataSize
                    if headerID == 0x0001 && fieldEnd <= extraEnd {
                        var cursor = fieldStart
                        if uncompSize == 0xFFFF_FFFF && cursor + 8 <= fieldEnd {
                            uncompSize = cdData.readZipU64(at: cursor)
                            cursor += 8
                        }
                        if compSize == 0xFFFF_FFFF && cursor + 8 <= fieldEnd {
                            compSize = cdData.readZipU64(at: cursor)
                            cursor += 8
                        }
                        if localOffset == 0xFFFF_FFFF && cursor + 8 <= fieldEnd {
                            localOffset = cdData.readZipU64(at: cursor)
                        }
                        break
                    }
                    ep = fieldEnd
                }
            }

            pos = nextPos
            if !name.hasSuffix("/") {
                entries.append(Entry(
                    name: name,
                    method: method,
                    compSize: compSize,
                    uncompSize: uncompSize,
                    localHeaderOffset: localOffset
                ))
            }
        }

        return entries
    }

    static func extractEntryData(zipURL: URL, entry: Entry) throws -> Data {
        let tmp = StoragePaths.tempDirectory.appendingPathComponent("entry_\(UUID().uuidString).tmp")
        defer { try? FileManager.default.removeItem(at: tmp) }
        try extractEntryToDisk(zipURL: zipURL, entry: entry, destinationURL: tmp) { _ in }
        return try Data(contentsOf: tmp)
    }

    static func extractEntryToDisk(
        zipURL: URL,
        entry: Entry,
        destinationURL: URL,
        onProgress: (Int64) -> Void
    ) throws {
        let inHandle = try FileHandle(forReadingFrom: zipURL)
        defer { try? inHandle.close() }

        try inHandle.seek(toOffset: entry.localHeaderOffset)
        guard let lfh = try inHandle.read(upToCount: 30), lfh.count == 30, lfh.readZipU32(at: 0) == 0x0403_4B50 else {
            throw FullBackupArchiveError.invalidArchive
        }
        let lNameLen = UInt64(lfh.readZipU16(at: 26))
        let lExtraLen = UInt64(lfh.readZipU16(at: 28))
        let dataStart = entry.localHeaderOffset + 30 + lNameLen + lExtraLen
        try inHandle.seek(toOffset: dataStart)

        let fm = FileManager.default
        let parentDir = destinationURL.deletingLastPathComponent()
        if !fm.fileExists(atPath: parentDir.path) {
            try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)
        }
        let stagedURL = parentDir.appendingPathComponent(".tmp_\(UUID().uuidString)_\(destinationURL.lastPathComponent)")
        defer { try? fm.removeItem(at: stagedURL) }

        guard fm.createFile(atPath: stagedURL.path, contents: nil) else {
            throw FullBackupArchiveError.cannotCreateArchive
        }
        let outHandle = try FileHandle(forWritingTo: stagedURL)
        defer { try? outHandle.close() }

        switch entry.method {
        case 0: // STORE (Uncompressed direct streaming)
            var remaining = entry.compSize
            let chunkSize = 1024 * 1024
            while remaining > 0 {
                let toRead = Int(min(remaining, UInt64(chunkSize)))
                var gotBytes = 0
                try autoreleasepool {
                    guard let chunk = try inHandle.read(upToCount: toRead), !chunk.isEmpty else {
                        return
                    }
                    try outHandle.write(contentsOf: chunk)
                    gotBytes = chunk.count
                }
                guard gotBytes > 0 else { break }
                remaining -= UInt64(gotBytes)
                onProgress(Int64(gotBytes))
            }

        case 8: // DEFLATE (Streaming raw inflate via Apple Compression framework)
            try streamInflate(inHandle: inHandle, compressedSize: entry.compSize, outHandle: outHandle, onProgress: onProgress)

        default:
            throw FullBackupArchiveError.unsupportedCompression(entry.method)
        }

        try outHandle.close()
        if fm.fileExists(atPath: destinationURL.path) {
            try fm.removeItem(at: destinationURL)
        }
        try fm.moveItem(at: stagedURL, to: destinationURL)
    }

    private static func streamInflate(
        inHandle: FileHandle,
        compressedSize: UInt64,
        outHandle: FileHandle,
        onProgress: (Int64) -> Void
    ) throws {
        var stream = compression_stream(
            dst_ptr: UnsafeMutablePointer<UInt8>.allocate(capacity: 1),
            dst_size: 0,
            src_ptr: UnsafePointer<UInt8>(UnsafeMutablePointer<UInt8>.allocate(capacity: 1)),
            src_size: 0,
            state: nil
        )
        let dummyDst = stream.dst_ptr
        let dummySrc = UnsafeMutablePointer(mutating: stream.src_ptr)
        defer {
            dummyDst.deallocate()
            dummySrc.deallocate()
        }

        let initStatus = compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB)
        guard initStatus != COMPRESSION_STATUS_ERROR else {
            throw FullBackupArchiveError.decompressionFailed
        }
        defer { compression_stream_destroy(&stream) }

        let inChunkSize = 256 * 1024
        let outBufSize = 512 * 1024
        let outBuf = UnsafeMutablePointer<UInt8>.allocate(capacity: outBufSize)
        defer { outBuf.deallocate() }

        var remaining = compressedSize
        while true {
            let chunk: Data
            if remaining > 0 {
                let toRead = Int(min(remaining, UInt64(inChunkSize)))
                if let readData = try inHandle.read(upToCount: toRead), !readData.isEmpty {
                    chunk = readData
                    remaining -= UInt64(chunk.count)
                } else {
                    remaining = 0
                    chunk = Data()
                }
            } else {
                chunk = Data()
            }

            let flags: Int32 = (remaining == 0) ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue) : 0
            var finished = false

            try chunk.withUnsafeBytes { rawSrc in
                stream.src_ptr = rawSrc.bindMemory(to: UInt8.self).baseAddress ?? UnsafePointer(dummySrc)
                stream.src_size = chunk.count

                while true {
                    stream.dst_ptr = outBuf
                    stream.dst_size = outBufSize
                    let status = compression_stream_process(&stream, flags)
                    let produced = outBufSize - stream.dst_size
                    if produced > 0 {
                        let outData = Data(bytesNoCopy: UnsafeMutableRawPointer(outBuf), count: produced, deallocator: .none)
                        try outHandle.write(contentsOf: outData)
                        onProgress(Int64(produced))
                    }

                    if status == COMPRESSION_STATUS_END {
                        finished = true
                        break
                    }
                    if status == COMPRESSION_STATUS_ERROR {
                        throw FullBackupArchiveError.decompressionFailed
                    }
                    if stream.src_size == 0 && produced == 0 {
                        break
                    }
                }
            }

            if finished || (remaining == 0 && chunk.isEmpty) {
                break
            }
        }
    }

    private static func decodeFileName(_ data: Data, flags: UInt16) -> String {
        if (flags & 0x0800) != 0, let s = String(data: data, encoding: .utf8) {
            return s
        }
        if let s = String(data: data, encoding: .utf8) {
            return s
        }
        if let sjis = String(data: data, encoding: .shiftJIS) {
            return sjis
        }
        return String(decoding: data, as: UTF8.self)
    }
}

// MARK: - Little-Endian Binary Helpers

private extension Data {
    mutating func appendZipLE(_ v: UInt16) {
        var le = v.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }

    mutating func appendZipLE(_ v: UInt32) {
        var le = v.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }

    mutating func appendZipLE(_ v: UInt64) {
        var le = v.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }

    func readZipU16(at offset: Int) -> UInt16 {
        let i = startIndex + offset
        return UInt16(self[i]) | (UInt16(self[i + 1]) << 8)
    }

    func readZipU32(at offset: Int) -> UInt32 {
        let i = startIndex + offset
        return UInt32(self[i])
            | (UInt32(self[i + 1]) << 8)
            | (UInt32(self[i + 2]) << 16)
            | (UInt32(self[i + 3]) << 24)
    }

    func readZipU64(at offset: Int) -> UInt64 {
        let lo = UInt64(readZipU32(at: offset))
        let hi = UInt64(readZipU32(at: offset + 4))
        return lo | (hi << 32)
    }
}
