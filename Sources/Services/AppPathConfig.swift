// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import Foundation
import Combine

/// Groups system folders by sub-app inside `Documents/` so the Files app stays neatly organized.
enum AppFolderGroup: String, CaseIterable, Identifiable {
    case reex = "Re:EX (音楽・動画)"
    case revolver = "Re:volver (ブラウザ)"
    case rezip = "Re:ZIP (ZIPリーダー)"
    case retube = "Re:Tube"
    case rewatch = "Re:watch"
    case revoice = "Re:voice"

    var id: String { rawValue }

    var defaultRootName: String {
        switch self {
        case .reex: return "ReEX"
        case .revolver: return "Revolver"
        case .rezip: return "ReZIP"
        case .retube: return "ReTube"
        case .rewatch: return "ReWatch"
        case .revoice: return "ReVoice"
        }
    }
}

/// Every configurable system directory path across all Re:EX modules (relative to `Documents/`).
enum SystemPathKey: String, CaseIterable, Identifiable, Codable {
    // Re:EX
    case reexMedia
    case reexArtwork
    case reexLyrics
    case reexData
    case reexImport
    case reexBackup
    case reexAddons

    // Re:volver
    case revolverUserScripts
    case revolverData
    case revolverDownloads
    case revolverGMStorage
    case revolverAPIWatcher
    case revolverDownloadedJS

    // Re:ZIP
    case rezipLibrary
    case rezipSaves
    case rezipExtract
    case rezipRemote
    case rezipTrash
    case rezipData

    // Re:Tube
    case retubeData

    // Re:watch
    case rewatchDownloads
    case rewatchData

    // Re:voice
    case revoiceSFX
    case revoiceData

    var id: String { rawValue }

    var group: AppFolderGroup {
        switch self {
        case .reexMedia, .reexArtwork, .reexLyrics, .reexData, .reexImport, .reexBackup, .reexAddons:
            return .reex
        case .revolverUserScripts, .revolverData, .revolverDownloads, .revolverGMStorage, .revolverAPIWatcher, .revolverDownloadedJS:
            return .revolver
        case .rezipLibrary, .rezipSaves, .rezipExtract, .rezipRemote, .rezipTrash, .rezipData:
            return .rezip
        case .retubeData:
            return .retube
        case .rewatchDownloads, .rewatchData:
            return .rewatch
        case .revoiceSFX, .revoiceData:
            return .revoice
        }
    }

    var displayName: String {
        switch self {
        case .reexMedia: return "音楽・動画 (Media)"
        case .reexArtwork: return "ジャケット・アイコン (Artwork)"
        case .reexLyrics: return "歌詞ファイル (.lrc)"
        case .reexData: return "ライブラリ・再生・統計・Cookie"
        case .reexImport: return "自動取込フォルダ (Import)"
        case .reexBackup: return "バックアップ (Backup)"
        case .reexAddons: return "追加コンテンツ (Addons)"
        case .revolverUserScripts: return "ユーザースクリプト (.user.js)"
        case .revolverData: return "ブックマーク・履歴・パスキー・設定"
        case .revolverDownloads: return "ブラウザダウンロード (BG対応)"
        case .revolverGMStorage: return "GM ストレージ"
        case .revolverAPIWatcher: return "APIWatcher"
        case .revolverDownloadedJS: return "取得済み JS"
        case .rezipLibrary: return "アーカイブライブラリ (Library)"
        case .rezipSaves: return "セーブデータ (Saves)"
        case .rezipExtract: return "解凍フォルダ (Extract)"
        case .rezipRemote: return "リモート作品 (Remote)"
        case .rezipTrash: return "ゴミ箱 (Trash)"
        case .rezipData: return "設定・ロック"
        case .retubeData: return "設定・ジェスチャー・パッチ状態"
        case .rewatchDownloads: return "動画ダウンロード"
        case .rewatchData: return "視聴リスト・再生位置"
        case .revoiceSFX: return "カスタム効果音 (SFX)"
        case .revoiceData: return "効果音メタ・設定"
        }
    }

    var defaultRelativePath: String {
        switch self {
        case .reexMedia: return "ReEX/Media"
        case .reexArtwork: return "ReEX/Artwork"
        case .reexLyrics: return "ReEX/Lyrics"
        case .reexData: return "ReEX/Data"
        case .reexImport: return "ReEX/Import"
        case .reexBackup: return "ReEX/Backup"
        case .reexAddons: return "Addons"
        case .revolverUserScripts: return "Revolver/UserScripts"
        case .revolverData: return "Revolver/Data"
        case .revolverDownloads: return "Revolver/Downloads"
        case .revolverGMStorage: return "Revolver/UserscriptStorage"
        case .revolverAPIWatcher: return "Revolver/APIWatcher"
        case .revolverDownloadedJS: return "Revolver/DownloadedJS"
        case .rezipLibrary: return "ReZIP/Library"
        case .rezipSaves: return "ReZIP/Saves"
        case .rezipExtract: return "ReZIP/Extract"
        case .rezipRemote: return "ReZIP/Remote"
        case .rezipTrash: return "ReZIP/Trash"
        case .rezipData: return "ReZIP/Data"
        case .retubeData: return "ReTube/Data"
        case .rewatchDownloads: return "ReWatch/Downloads"
        case .rewatchData: return "ReWatch/Data"
        case .revoiceSFX: return "ReVoice/SFX"
        case .revoiceData: return "ReVoice/Data"
        }
    }
}

/// Persisted at `Documents/Paths.json` so custom folder names and paths are visible, editable, and survive re-sideloads.
struct AppPathsConfigDTO: Codable {
    var schemaVersion: Int = 1
    var updatedAt: Date = Date()
    var paths: [String: String]
}

/// Thread-safe, user-customizable filesystem path registry for all Re:EX modules.
final class AppPathConfig: ObservableObject {
    static let shared = AppPathConfig()

    static let didChangeNotification = Notification.Name("ReEXAppPathConfigDidChange")

    private let lock = NSLock()
    private var pathMap: [SystemPathKey: String] = [:]
    private var didRunMigration = false

    @Published private(set) var revision: Int = 0

    var documentsDirectory: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    var configFileURL: URL {
        documentsDirectory.appendingPathComponent("Paths.json")
    }

    private init() {
        loadFromDisk()
        migrateLegacyFoldersIfNeeded()
        ensureAllAppDirectoriesExist()
        saveToDisk()
    }

    // MARK: - Path Lookup (Thread-Safe)

    func relativePath(for key: SystemPathKey) -> String {
        lock.lock()
        defer { lock.unlock() }
        return pathMap[key] ?? key.defaultRelativePath
    }

    func directoryURL(for key: SystemPathKey, createIfNeeded: Bool = true) -> URL {
        let rel = relativePath(for: key)
        var url = documentsDirectory
        for comp in rel.split(separator: "/") {
            url = url.appendingPathComponent(String(comp), isDirectory: true)
        }
        if createIfNeeded {
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
        return url
    }

    func fileURL(in key: SystemPathKey, fileName: String) -> URL {
        directoryURL(for: key, createIfNeeded: true).appendingPathComponent(fileName)
    }

    func ensureAllAppDirectoriesExist() {
        for key in SystemPathKey.allCases {
            _ = directoryURL(for: key, createIfNeeded: true)
        }
    }

    // MARK: - Customization & Safe Folder Relocation

    static func sanitizeRelativePath(_ raw: String, fallback: String) -> String {
        let normalized = raw.replacingOccurrences(of: "\\", with: "/")
        let invalid = CharacterSet(charactersIn: ":*?\"<>|\0\r\n\t")
        let parts = normalized
            .split(separator: "/")
            .map { seg -> String in
                let cleaned = String(seg)
                    .components(separatedBy: invalid)
                    .joined(separator: "_")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                return cleaned
            }
            .filter { !$0.isEmpty && $0 != "." && $0 != ".." }
        return parts.isEmpty ? fallback : parts.joined(separator: "/")
    }

    /// Updates a system folder's relative path (and optionally moves existing files from the old directory to the new one).
    @discardableResult
    func updatePath(
        for key: SystemPathKey,
        to rawNewRelativePath: String,
        moveExistingFiles: Bool = true
    ) throws -> String {
        let sanitized = Self.sanitizeRelativePath(rawNewRelativePath, fallback: key.defaultRelativePath)
        let oldRel = relativePath(for: key)
        let oldURL = directoryURL(for: key, createIfNeeded: false)

        if sanitized == oldRel {
            return sanitized
        }

        var newURL = documentsDirectory
        for comp in sanitized.split(separator: "/") {
            newURL = newURL.appendingPathComponent(String(comp), isDirectory: true)
        }

        if moveExistingFiles && FileManager.default.fileExists(atPath: oldURL.path) {
            try Self.moveOrMergeDirectory(from: oldURL, to: newURL)
        } else {
            try FileManager.default.createDirectory(at: newURL, withIntermediateDirectories: true)
        }

        lock.lock()
        pathMap[key] = sanitized
        lock.unlock()

        saveToDisk()
        notifyChange()
        return sanitized
    }

    /// Renames an entire app group's root folder segment (e.g. `ReEX/...` -> `Music/...`) and relocates files safely.
    func renameAppGroupRoot(
        _ group: AppFolderGroup,
        to rawNewRoot: String,
        moveExistingFiles: Bool = true
    ) throws {
        let cleanRoot = Self.sanitizeRelativePath(rawNewRoot, fallback: group.defaultRootName)
            .split(separator: "/")
            .first
            .map(String.init) ?? group.defaultRootName

        let groupKeys = SystemPathKey.allCases.filter { $0.group == group }
        for key in groupKeys {
            let current = relativePath(for: key)
            let parts = current.split(separator: "/").map(String.init)
            let tail = parts.count > 1 ? parts.dropFirst().joined(separator: "/") : parts.first ?? key.defaultRelativePath
            let target = "\(cleanRoot)/\(tail)"
            try updatePath(for: key, to: target, moveExistingFiles: moveExistingFiles)
        }
    }

    func resetAllToDefaults(moveExistingFiles: Bool = true) throws {
        for key in SystemPathKey.allCases {
            try updatePath(for: key, to: key.defaultRelativePath, moveExistingFiles: moveExistingFiles)
        }
    }

    func reloadFromDisk() {
        loadFromDisk()
        ensureAllAppDirectoriesExist()
        notifyChange()
    }

    // MARK: - Persistence (`Documents/Paths.json`)

    private func loadFromDisk() {
        lock.lock()
        defer { lock.unlock() }

        var loaded: [SystemPathKey: String] = [:]
        for key in SystemPathKey.allCases {
            loaded[key] = key.defaultRelativePath
        }

        if let data = try? Data(contentsOf: configFileURL),
           !data.isEmpty {
            let dec = JSONDecoder()
            dec.dateDecodingStrategy = .iso8601
            if let dto = (try? dec.decode(AppPathsConfigDTO.self, from: data))
                ?? (try? JSONDecoder().decode(AppPathsConfigDTO.self, from: data)) {
                for (rawKey, rawVal) in dto.paths {
                    if let key = SystemPathKey(rawValue: rawKey) {
                        loaded[key] = Self.sanitizeRelativePath(rawVal, fallback: key.defaultRelativePath)
                    }
                }
            }
        }
        pathMap = loaded
    }

    func saveToDisk() {
        lock.lock()
        var rawDict: [String: String] = [:]
        for key in SystemPathKey.allCases {
            rawDict[key.rawValue] = pathMap[key] ?? key.defaultRelativePath
        }
        lock.unlock()

        let dto = AppPathsConfigDTO(schemaVersion: 1, updatedAt: Date(), paths: rawDict)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        if let data = try? enc.encode(dto) {
            try? data.write(to: configFileURL, options: .atomic)
        }
    }

    private func notifyChange() {
        DispatchQueue.main.async {
            self.revision += 1
            NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
        }
    }

    // MARK: - Automatic Safe Legacy Migration

    /// Migrates pre-v2 flat `Documents/` folders & files into the new app-separated directories
    /// without losing or overwriting existing user data.
    func migrateLegacyFoldersIfNeeded() {
        lock.lock()
        if didRunMigration {
            lock.unlock()
            return
        }
        didRunMigration = true
        lock.unlock()

        let fm = FileManager.default
        let docs = documentsDirectory

        // 1. Directory migrations: (old relative path -> new destination URL)
        let dirMigrations: [(oldRel: String, dest: URL)] = [
            // Re:EX
            ("ReEXMedia", directoryURL(for: .reexMedia, createIfNeeded: false)),
            ("ReEXArtwork", directoryURL(for: .reexArtwork, createIfNeeded: false)),
            ("ReEXImport", directoryURL(for: .reexImport, createIfNeeded: false)),
            ("ReEXBackup", directoryURL(for: .reexBackup, createIfNeeded: false)),
            // Re:ZIP
            ("Library", directoryURL(for: .rezipLibrary, createIfNeeded: false)),
            ("Saves", directoryURL(for: .rezipSaves, createIfNeeded: false)),
            ("Extract", directoryURL(for: .rezipExtract, createIfNeeded: false)),
            ("Remote", directoryURL(for: .rezipRemote, createIfNeeded: false)),
            ("Trash", directoryURL(for: .rezipTrash, createIfNeeded: false)),
            // Re:volver
            ("UserscriptStorage", directoryURL(for: .revolverGMStorage, createIfNeeded: false)),
            ("APIWatcher", directoryURL(for: .revolverAPIWatcher, createIfNeeded: false)),
            ("DownloadedJS", directoryURL(for: .revolverDownloadedJS, createIfNeeded: false)),
            // Re:watch
            ("ReWatchDownloads", directoryURL(for: .rewatchDownloads, createIfNeeded: false)),
            // Re:voice
            ("ReVoiceSFX", directoryURL(for: .revoiceSFX, createIfNeeded: false))
        ]

        for (oldRel, destURL) in dirMigrations {
            let oldURL = docs.appendingPathComponent(oldRel, isDirectory: true)
            guard oldURL.standardizedFileURL.path != destURL.standardizedFileURL.path else { continue }
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: oldURL.path, isDirectory: &isDir), isDir.boolValue else { continue }
            try? Self.moveOrMergeDirectory(from: oldURL, to: destURL)
        }

        // 2. Single-file migrations
        let fileMigrations: [(oldURL: URL, newURL: URL)] = [
            (docs.appendingPathComponent("ReEX_Library.json"), fileURL(in: .reexData, fileName: "library.json")),
            (docs.appendingPathComponent("reex_cookies.txt"), fileURL(in: .reexData, fileName: "cookies.txt"))
        ]
        for (oldURL, newURL) in fileMigrations {
            guard fm.fileExists(atPath: oldURL.path), oldURL.standardizedFileURL.path != newURL.standardizedFileURL.path else { continue }
            try? fm.createDirectory(at: newURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            if !fm.fileExists(atPath: newURL.path) {
                try? fm.moveItem(at: oldURL, to: newURL)
            }
        }
    }

    /// Moves `source` directory to `destination` atomically if destination doesn't exist,
    /// or recursively merges contents if destination already exists (never clobbering newer files).
    static func moveOrMergeDirectory(from source: URL, to destination: URL) throws {
        let fm = FileManager.default
        let srcPath = source.standardizedFileURL.path
        let dstPath = destination.standardizedFileURL.path
        guard srcPath != dstPath else { return }
        // Prevent moving a folder inside itself
        guard !dstPath.hasPrefix(srcPath + "/") else { return }

        try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)

        if !fm.fileExists(atPath: dstPath) {
            try fm.moveItem(at: source, to: destination)
            return
        }

        try fm.createDirectory(at: destination, withIntermediateDirectories: true)
        let children = (try? fm.contentsOfDirectory(at: source, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        for child in children {
            let childIsDir = (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            let target = destination.appendingPathComponent(child.lastPathComponent, isDirectory: childIsDir)
            if childIsDir {
                try moveOrMergeDirectory(from: child, to: target)
            } else {
                if !fm.fileExists(atPath: target.path) {
                    try fm.moveItem(at: child, to: target)
                } else {
                    // Destination already has this file; keep destination and remove duplicate source
                    try? fm.removeItem(at: child)
                }
            }
        }
        // Remove source directory if now empty
        if let remaining = try? fm.contentsOfDirectory(atPath: source.path), remaining.isEmpty {
            try? fm.removeItem(at: source)
        }
    }
}
