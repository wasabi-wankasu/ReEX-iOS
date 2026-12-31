// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import Foundation

final class StorageManager {
    static let shared = StorageManager()

    private let fm = FileManager.default

    var documentsDir: URL {
        AppPathConfig.shared.documentsDirectory
    }

    /// ライブラリ（作品ごとのネストフォルダを保持）
    var libraryDir: URL { AppPathConfig.shared.directoryURL(for: .rezipLibrary) }
    /// セーブ JSON 専用フォルダ
    var savesDir: URL { AppPathConfig.shared.directoryURL(for: .rezipSaves) }
    /// 解凍（参照開き用の一時・未整理フォルダ）
    var extractDir: URL { AppPathConfig.shared.directoryURL(for: .rezipExtract) }
    /// リモート作品のブックマーク保存フォルダ（閲覧のみ）
    var remoteDir: URL { AppPathConfig.shared.directoryURL(for: .rezipRemote) }
    /// ゴミ箱フォルダ（目次内で削除したファイルを移動）
    var trashDir: URL { AppPathConfig.shared.directoryURL(for: .rezipTrash) }
    /// 共有用一時ディレクトリ
    var tempShareDir: URL { fm.temporaryDirectory.appendingPathComponent("ReZIPShareTmp", isDirectory: true) }

    private var settingsFileURL: URL {
        AppPathConfig.shared.fileURL(in: .rezipData, fileName: "settings.json")
    }

    private let settingsKey = "rezip_app_settings_v1"

    private init() {
        ensureDirectories()
        cleanupTempShareDir()
    }

    func ensureDirectories() {
        for dir in [libraryDir, savesDir, extractDir, remoteDir, trashDir, tempShareDir] {
            if !fm.fileExists(atPath: dir.path) {
                try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            }
        }
    }

    func cleanupTempShareDir() {
        guard let items = try? fm.contentsOfDirectory(at: tempShareDir, includingPropertiesForKeys: nil) else { return }
        for item in items {
            try? fm.removeItem(at: item)
        }
    }

    // MARK: - 設定保存 (`ReZIP/Data/settings.json`)

    func loadSettings() -> AppSettings {
        if let data = try? Data(contentsOf: settingsFileURL),
           let decoded = try? JSONDecoder().decode(AppSettings.self, from: data) {
            return decoded
        }
        if let data = UserDefaults.standard.data(forKey: settingsKey),
           let decoded = try? JSONDecoder().decode(AppSettings.self, from: data) {
            saveSettings(decoded)
            return decoded
        }
        let defaults = AppSettings()
        saveSettings(defaults)
        return defaults
    }

    func saveSettings(_ settings: AppSettings) {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(settings) {
            try? data.write(to: settingsFileURL, options: .atomic)
            UserDefaults.standard.set(data, forKey: settingsKey)
        }
    }

    // MARK: - ファイル名サニタイズ・階層分割（- と / をすべて区切る）

    func sanitizeFileName(_ raw: String, fallback: String = "untitled") -> String {
        let invalid = CharacterSet(charactersIn: "\\/:*?\"<>|\0")
        let cleaned = raw
            .components(separatedBy: invalid)
            .joined(separator: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? fallback : String(cleaned.prefix(80))
    }

    /// `-` および `/` をすべて区切りとしてフォルダ階層セグメント配列を返す
    func folderSegments(fromZipNameOrPath raw: String) -> [String] {
        let noExt = raw.lowercased().hasSuffix(".zip")
            ? String(raw.dropLast(4))
            : raw
        let parts = noExt
            .components(separatedBy: CharacterSet(charactersIn: "-/"))
            .map { sanitizeFileName($0, fallback: "") }
            .filter { !$0.isEmpty }
        return parts.isEmpty ? [sanitizeFileName(noExt, fallback: "Work")] : parts
    }

    func ensureNestedDirectory(base: URL, segments: [String]) throws -> URL {
        var dir = base
        for seg in segments {
            dir = dir.appendingPathComponent(sanitizeFileName(seg, fallback: "Folder"), isDirectory: true)
        }
        if !fm.fileExists(atPath: dir.path) {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    func normalizeSingleZipKey(_ fileName: String) -> String {
        let base = (fileName as NSString).deletingPathExtension
        let pattern = #"[\s_\-\.]*(?:part|pt|vol|v)?\s*\d+\s*$"#
        let trimmed = base.replacingOccurrences(of: pattern, with: "", options: [.regularExpression, .caseInsensitive])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? base : trimmed
    }

    func deriveWorkKey(from fileNames: [String]) -> String {
        guard let first = fileNames.first else { return "untitled" }
        if fileNames.count == 1 { return normalizeSingleZipKey(first) }
        let stems = fileNames.map { ($0 as NSString).deletingPathExtension }
        var prefix = stems[0]
        for s in stems.dropFirst() {
            prefix = prefix.commonPrefix(with: s)
        }
        let cleaned = prefix.replacingOccurrences(of: #"[\s_\-\.#第]+$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.count >= 2 ? cleaned : normalizeSingleZipKey(first)
    }

    // MARK: - ライブラリ / 解凍フォルダ スキャン & 横断検索

    func listWorks(in directory: URL) -> [LibraryWork] {
        ensureDirectories()
        guard let urls = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        var works: [LibraryWork] = []
        for url in urls {
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey, .fileSizeKey])
            let isDir = values?.isDirectory ?? false
            let mod = values?.contentModificationDate ?? Date.distantPast

            if isDir {
                let children = (try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles])) ?? []
                let total = children.reduce(Int64(0)) { acc, u in
                    let sz = (try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                    return acc + Int64(sz)
                }
                works.append(LibraryWork(
                    name: url.lastPathComponent,
                    url: url,
                    isDirectory: true,
                    itemCount: children.count,
                    totalBytes: total,
                    modifiedAt: mod
                ))
            } else if url.pathExtension.lowercased() == "zip" {
                let sz = Int64(values?.fileSize ?? 0)
                works.append(LibraryWork(
                    name: url.deletingPathExtension().lastPathComponent,
                    url: url,
                    isDirectory: false,
                    itemCount: 1,
                    totalBytes: sz,
                    modifiedAt: mod
                ))
            }
        }
        return works.sorted {
            if $0.isDirectory != $1.isDirectory { return $0.isDirectory && !$1.isDirectory }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    /// Library 以下の全フォルダ・ZIP を再帰的にリアルタイム検索
    func searchLibrary(query: String) -> [LibraryWork] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return [] }
        ensureDirectories()

        var results: [LibraryWork] = []
        guard let enumerator = fm.enumerator(
            at: libraryDir,
            includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        for case let url as URL in enumerator {
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey, .fileSizeKey])
            let isDir = values?.isDirectory ?? false
            let name = isDir ? url.lastPathComponent : url.deletingPathExtension().lastPathComponent
            guard isDir || url.pathExtension.lowercased() == "zip" else { continue }
            if name.lowercased().contains(q) {
                results.append(LibraryWork(
                    name: name,
                    url: url,
                    isDirectory: isDir,
                    itemCount: 1,
                    totalBytes: Int64(values?.fileSize ?? 0),
                    modifiedAt: values?.contentModificationDate ?? Date.distantPast
                ))
            }
        }
        return results.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// フォルダ直下に画像ファイルが含まれるか（＝話フォルダ判定）
    func containsDirectImages(in dirURL: URL) -> Bool {
        guard let items = try? fm.contentsOfDirectory(at: dirURL, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else {
            return false
        }
        return items.contains { ZipEngine.isImagePath($0.lastPathComponent) }
    }

    /// ライブラリ内の移動先候補フォルダ一覧（ルート＋全サブフォルダ）
    func allLibraryFolders(excluding excludedURL: URL? = nil) -> [URL] {
        ensureDirectories()
        var folders: [URL] = [libraryDir]
        let excludedPath = excludedURL?.standardizedFileURL.path
        if let enumerator = fm.enumerator(at: libraryDir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) {
            for case let url as URL in enumerator {
                let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                if isDir {
                    if let ex = excludedPath, url.standardizedFileURL.path == ex || url.standardizedFileURL.path.hasPrefix(ex + "/") {
                        continue
                    }
                    folders.append(url)
                }
            }
        }
        return folders
    }

    // MARK: - 外部ZIPのステージング & 「解体（一括展開）」

    func stageToExtract(sourceURLs: [URL], workTitle: String) throws -> URL {
        ensureDirectories()
        if sourceURLs.count == 1 {
            let src = sourceURLs[0]
            let scoped = src.startAccessingSecurityScopedResource()
            defer { if scoped { src.stopAccessingSecurityScopedResource() } }
            let dst = extractDir.appendingPathComponent(src.lastPathComponent)
            if fm.fileExists(atPath: dst.path) {
                let srcSize = (try? fm.attributesOfItem(atPath: src.path)[.size] as? NSNumber)?.int64Value ?? -1
                let dstSize = (try? fm.attributesOfItem(atPath: dst.path)[.size] as? NSNumber)?.int64Value ?? -2
                if srcSize == dstSize && srcSize > 0 { return dst }
                try? fm.removeItem(at: dst)
            }
            try fm.copyItem(at: src, to: dst)
            return dst
        }

        let folderName = sanitizeFileName(workTitle, fallback: "ExtractWork")
        let destFolder = extractDir.appendingPathComponent(folderName, isDirectory: true)
        if !fm.fileExists(atPath: destFolder.path) {
            try fm.createDirectory(at: destFolder, withIntermediateDirectories: true)
        }
        for src in sourceURLs {
            let scoped = src.startAccessingSecurityScopedResource()
            defer { if scoped { src.stopAccessingSecurityScopedResource() } }
            let dst = destFolder.appendingPathComponent(src.lastPathComponent)
            if !fm.fileExists(atPath: dst.path) {
                try fm.copyItem(at: src, to: dst)
            }
        }
        return destFolder
    }

    /// 解体：Extract フォルダ内の全 ZIP を話 ZIP 単位で展開し、- や / 全部区切りで Library へ整理（元 ZIP は自動削除）
    func disassembleAllInExtract() throws -> Int {
        ensureDirectories()
        var zipTargets: [URL] = []
        if let enumerator = fm.enumerator(at: extractDir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) {
            for case let url as URL in enumerator where url.pathExtension.lowercased() == "zip" {
                zipTargets.append(url)
            }
        }

        var processedCount = 0
        for zipURL in zipTargets {
            try disassembleSingleZip(zipURL, deleteOriginal: true)
            processedCount += 1
        }

        // 空になったサブフォルダを掃除
        if let topItems = try? fm.contentsOfDirectory(at: extractDir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) {
            for item in topItems {
                let isDir = (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                if isDir, ((try? fm.contentsOfDirectory(atPath: item.path).isEmpty) ?? false) {
                    try? fm.removeItem(at: item)
                }
            }
        }
        return processedCount
    }

    /// 単一の Extract 作品（ZIP またはフォルダ）を解体して Library へ配置（元は自動削除）
    func disassembleSingleTarget(_ targetURL: URL) throws -> URL {
        ensureDirectories()
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: targetURL.path, isDirectory: &isDir) else {
            return libraryDir
        }

        if isDir.boolValue {
            let children = try fm.contentsOfDirectory(at: targetURL, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
            let zips = children.filter { $0.pathExtension.lowercased() == "zip" }
            var lastDest = libraryDir
            for z in zips {
                lastDest = try disassembleSingleZip(z, deleteOriginal: true)
            }
            try? fm.removeItem(at: targetURL)
            return lastDest
        } else {
            return try disassembleSingleZip(targetURL, deleteOriginal: true)
        }
    }

    @discardableResult
    private func disassembleSingleZip(_ zipURL: URL, deleteOriginal: Bool) throws -> URL {
        let baseSegments = folderSegments(fromZipNameOrPath: zipURL.lastPathComponent)
        let entries = (try? ZipEngine.parseLocalDirectory(url: zipURL).filter { !ZipEngine.isIgnoredPath($0.name) }) ?? []
        let nestedZips = entries.filter { $0.name.lowercased().hasSuffix(".zip") }

        let targetDir: URL
        if !nestedZips.isEmpty {
            // ネスト ZIP：話ごとの .zip として展開（内部パスに / や - があればそれも階層化）
            targetDir = try ensureNestedDirectory(base: libraryDir, segments: baseSegments)
            for entry in nestedZips {
                let innerDirPath = (entry.name as NSString).deletingLastPathComponent
                let innerFileName = (entry.name as NSString).lastPathComponent
                let subSegments = innerDirPath.isEmpty ? [] : folderSegments(fromZipNameOrPath: innerDirPath)
                let finalDir = try ensureNestedDirectory(base: targetDir, segments: subSegments)
                let dstFile = finalDir.appendingPathComponent(sanitizeFileName(innerFileName, fallback: "chapter.zip"))
                let data = try ZipEngine.extractLocalEntry(url: zipURL, entry: entry)
                try data.write(to: dstFile, options: .atomic)
            }
            if deleteOriginal {
                try? fm.removeItem(at: zipURL)
            }
        } else {
            // 単体話 ZIP：- / で区切りがある場合のみ親フォルダを作成し、区切りがなければ Library 直下へそのまま配置（話が不要なフォルダにならない）
            let parentSegments = baseSegments.count > 1 ? Array(baseSegments.dropLast()) : []
            targetDir = parentSegments.isEmpty
                ? libraryDir
                : try ensureNestedDirectory(base: libraryDir, segments: parentSegments)
            let dstFile = targetDir.appendingPathComponent(zipURL.lastPathComponent)
            if fm.fileExists(atPath: dstFile.path) {
                try fm.removeItem(at: dstFile)
            }
            if deleteOriginal {
                try fm.moveItem(at: zipURL, to: dstFile)
            } else {
                try fm.copyItem(at: zipURL, to: dstFile)
            }
        }
        return targetDir
    }

    // MARK: - アプリ内ファイル管理（作成・移動・リネーム・削除）

    func createFolder(in parentDir: URL, name: String) throws -> URL {
        let safe = sanitizeFileName(name, fallback: "新規フォルダ")
        let dest = parentDir.appendingPathComponent(safe, isDirectory: true)
        if !fm.fileExists(atPath: dest.path) {
            try fm.createDirectory(at: dest, withIntermediateDirectories: true)
        }
        return dest
    }

    func createLibraryWorkFolder(name: String) throws -> URL {
        let segs = folderSegments(fromZipNameOrPath: name)
        return try ensureNestedDirectory(base: libraryDir, segments: segs)
    }

    func moveItem(at src: URL, to destFolder: URL) throws -> URL {
        let dst = destFolder.appendingPathComponent(src.lastPathComponent)
        guard src.standardizedFileURL.path != dst.standardizedFileURL.path else { return dst }
        if fm.fileExists(atPath: dst.path) {
            try fm.removeItem(at: dst)
        }
        try fm.moveItem(at: src, to: dst)
        return dst
    }

    func renameItem(at src: URL, newName: String) throws -> URL {
        let ext = src.pathExtension
        var safe = sanitizeFileName(newName, fallback: src.lastPathComponent)
        if !ext.isEmpty && !safe.lowercased().hasSuffix(".\(ext.lowercased())") {
            safe += ".\(ext)"
        }
        let dst = src.deletingLastPathComponent().appendingPathComponent(safe)
        guard src.standardizedFileURL.path != dst.standardizedFileURL.path else { return dst }
        try fm.moveItem(at: src, to: dst)
        return dst
    }

    func deleteWork(at url: URL) throws {
        if fm.fileExists(atPath: url.path) {
            try fm.removeItem(at: url)
        }
    }

    func moveToTrash(_ url: URL) throws -> URL {
        ensureDirectories()
        var dst = trashDir.appendingPathComponent(url.lastPathComponent)
        if fm.fileExists(atPath: dst.path) {
            let stem = url.deletingPathExtension().lastPathComponent
            let ext = url.pathExtension
            let stamp = Int(Date().timeIntervalSince1970)
            let name = ext.isEmpty ? "\(stem)_\(stamp)" : "\(stem)_\(stamp).\(ext)"
            dst = trashDir.appendingPathComponent(name)
        }
        try fm.moveItem(at: url, to: dst)
        return dst
    }

    func listTrash() -> [LibraryWork] {
        listWorks(in: trashDir)
    }

    func emptyTrash() {
        ensureDirectories()
        guard let items = try? fm.contentsOfDirectory(at: trashDir, includingPropertiesForKeys: nil) else { return }
        for item in items {
            try? fm.removeItem(at: item)
        }
    }

    // MARK: - セーブ JSON 管理

    func listSaves() -> [SaveRecord] {
        ensureDirectories()
        guard let urls = try? fm.contentsOfDirectory(at: savesDir, includingPropertiesForKeys: nil) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        var records: [SaveRecord] = []
        for url in urls where url.pathExtension.lowercased() == "json" {
            if let data = try? Data(contentsOf: url),
               let rec = try? decoder.decode(SaveRecord.self, from: data) {
                records.append(rec)
            }
        }
        return records.sorted { $0.updatedAt > $1.updatedAt }
    }

    @discardableResult
    func writeSave(
        workKey: String,
        title: String,
        chapterIndex: Int,
        chapterName: String,
        pageIndex: Int,
        oldFileName: String? = nil
    ) throws -> SaveRecord {
        ensureDirectories()
        let fileName = sanitizeFileName(workKey, fallback: "save") + ".json"
        if let old = oldFileName, old != fileName {
            try? fm.removeItem(at: savesDir.appendingPathComponent(old))
        }
        let rec = SaveRecord(
            fileName: fileName,
            workKey: workKey,
            title: title,
            chapterIndex: max(0, chapterIndex),
            chapterName: chapterName,
            pageIndex: max(0, pageIndex),
            updatedAt: Date()
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(rec)
        try data.write(to: savesDir.appendingPathComponent(fileName), options: .atomic)
        return rec
    }

    func deleteSave(fileName: String) {
        try? fm.removeItem(at: savesDir.appendingPathComponent(fileName))
    }

    func resolveBestSave(workKey: String, externalRecords: [SaveRecord] = []) -> SaveRecord? {
        let lower = workKey.lowercased()
        var candidates = externalRecords
        for rec in listSaves() {
            if rec.workKey.lowercased() == lower || rec.title.lowercased() == lower {
                candidates.append(rec)
            }
        }
        return candidates.max { a, b in
            if a.chapterIndex != b.chapterIndex { return a.chapterIndex < b.chapterIndex }
            return a.pageIndex < b.pageIndex
        }
    }

    // MARK: - リモートブックマーク

    func listRemoteBookmarks() -> [RemoteBookmark] {
        ensureDirectories()
        let file = remoteDir.appendingPathComponent("bookmarks.json")
        guard let data = try? Data(contentsOf: file),
              let list = try? JSONDecoder().decode([RemoteBookmark].self, from: data) else {
            return []
        }
        return list.sorted { $0.updatedAt > $1.updatedAt }
    }

    func upsertRemoteBookmark(title: String, sourceInput: String, isJobId: Bool) {
        var list = listRemoteBookmarks().filter { $0.sourceInput != sourceInput }
        list.insert(RemoteBookmark(
            id: UUID().uuidString,
            title: title,
            sourceInput: sourceInput,
            isJobId: isJobId,
            updatedAt: Date()
        ), at: 0)
        if let data = try? JSONEncoder().encode(list) {
            try? data.write(to: remoteDir.appendingPathComponent("bookmarks.json"), options: .atomic)
        }
    }

    func deleteRemoteBookmark(id: String) {
        let list = listRemoteBookmarks().filter { $0.id != id }
        if let data = try? JSONEncoder().encode(list) {
            try? data.write(to: remoteDir.appendingPathComponent("bookmarks.json"), options: .atomic)
        }
    }
}
