// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import Foundation
import SwiftData

@Model
final class MediaItem {
    @Attribute(.unique) var uid: String
    var title: String
    var artist: String
    var creatorUID: String?
    var sourceURL: String
    var sourceVideoID: String?
    /// Relative path under Documents/ReEXMedia/
    var localFileName: String
    var isVideo: Bool
    var formatLabel: String          // e.g. "1080p MP4", "FLAC", "MP3 320k", "M4A"
    var durationSeconds: Double
    var fileSizeBytes: Int64
    /// Multiple artwork file names (relative to Documents/ReEXArtwork/) for jacket switching
    var artworkFileNames: [String]
    var activeArtworkIndex: Int
    var folderUID: String?
    var isFavorite: Bool
    var playCount: Int
    var totalListenedSeconds: Double
    var addedAt: Date
    var lastPlayedAt: Date?
    var customMetadataJSON: String?
    /// Cached synced (LRC) or plain lyrics text for offline display
    var syncedLyricsLRC: String? = nil
    /// Per-track manual volume offset in dB (-12.0 ... +12.0)
    var trackGainDB: Double = 0.0
    /// Auto-measured EBU R128 loudness correction in dB (target -14 LUFS)
    var loudnessGainDB: Double = 0.0
    var loudnessMeasured: Bool = false
    /// Optional search query hint used when downloading/adding to aid LRCLIB title matching
    var searchQueryHint: String = ""
    /// Non-nil when moved to Trash; auto-purged after 30 days
    var deletedAt: Date? = nil
    /// Original pre-normalized video/source title so users can restore it at any time
    var originalTitle: String? = nil

    init(
        uid: String = "trk-\(UUID().uuidString.lowercased())",
        title: String,
        artist: String,
        creatorUID: String? = nil,
        sourceURL: String = "",
        sourceVideoID: String? = nil,
        localFileName: String,
        isVideo: Bool,
        formatLabel: String,
        durationSeconds: Double = 0,
        fileSizeBytes: Int64 = 0,
        artworkFileNames: [String] = [],
        activeArtworkIndex: Int = 0,
        folderUID: String? = nil,
        isFavorite: Bool = false,
        playCount: Int = 0,
        totalListenedSeconds: Double = 0,
        addedAt: Date = Date(),
        lastPlayedAt: Date? = nil,
        customMetadataJSON: String? = nil,
        syncedLyricsLRC: String? = nil,
        trackGainDB: Double = 0.0,
        loudnessGainDB: Double = 0.0,
        loudnessMeasured: Bool = false,
        searchQueryHint: String = "",
        deletedAt: Date? = nil,
        originalTitle: String? = nil
    ) {
        self.uid = uid
        self.title = title
        self.artist = artist
        self.creatorUID = creatorUID
        self.sourceURL = sourceURL
        self.sourceVideoID = sourceVideoID
        self.localFileName = localFileName
        self.isVideo = isVideo
        self.formatLabel = formatLabel
        self.durationSeconds = durationSeconds
        self.fileSizeBytes = fileSizeBytes
        self.artworkFileNames = artworkFileNames
        self.activeArtworkIndex = activeArtworkIndex
        self.folderUID = folderUID
        self.isFavorite = isFavorite
        self.playCount = playCount
        self.totalListenedSeconds = totalListenedSeconds
        self.addedAt = addedAt
        self.lastPlayedAt = lastPlayedAt
        self.customMetadataJSON = customMetadataJSON
        self.syncedLyricsLRC = syncedLyricsLRC
        self.trackGainDB = trackGainDB
        self.loudnessGainDB = loudnessGainDB
        self.loudnessMeasured = loudnessMeasured
        self.searchQueryHint = searchQueryHint
        self.deletedAt = deletedAt
        self.originalTitle = originalTitle
    }

    var isInTrash: Bool {
        deletedAt != nil
    }

    var remainingTrashDays: Int {
        guard let deletedAt else { return 30 }
        let elapsed = Date().timeIntervalSince(deletedAt)
        let left = Int(ceil((30.0 * 86_400.0 - elapsed) / 86_400.0))
        return max(0, min(30, left))
    }

    var localFileURL: URL {
        StoragePaths.mediaDirectory.appendingPathComponent(localFileName)
    }

    var activeArtworkURL: URL? {
        guard !artworkFileNames.isEmpty else { return nil }
        let idx = max(0, min(activeArtworkIndex, artworkFileNames.count - 1))
        return StoragePaths.artworkDirectory.appendingPathComponent(artworkFileNames[idx])
    }

    func cycleArtwork() {
        guard artworkFileNames.count > 1 else { return }
        activeArtworkIndex = (activeArtworkIndex + 1) % artworkFileNames.count
    }
}

@Model
final class PlaylistItem {
    @Attribute(.unique) var uid: String
    var name: String
    var descriptionText: String
    var trackUIDs: [String]
    var coverArtworkFileName: String?
    var createdAt: Date
    var updatedAt: Date

    init(
        uid: String = "pl-\(UUID().uuidString.lowercased())",
        name: String,
        descriptionText: String = "",
        trackUIDs: [String] = [],
        coverArtworkFileName: String? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.uid = uid
        self.name = name
        self.descriptionText = descriptionText
        self.trackUIDs = trackUIDs
        self.coverArtworkFileName = coverArtworkFileName
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

@Model
final class FolderItem {
    @Attribute(.unique) var uid: String
    var name: String
    var iconName: String
    var colorHex: UInt32
    var parentFolderUID: String?
    var createdAt: Date
    /// Locked folders hide their tracks from Home & Search and require Face ID / passcode to open
    var isLocked: Bool = false

    init(
        uid: String = "fld-\(UUID().uuidString.lowercased())",
        name: String,
        iconName: String = "folder.fill",
        colorHex: UInt32 = 0x25D1DA,
        parentFolderUID: String? = nil,
        createdAt: Date = Date(),
        isLocked: Bool = false
    ) {
        self.uid = uid
        self.name = name
        self.iconName = iconName
        self.colorHex = colorHex
        self.parentFolderUID = parentFolderUID
        self.createdAt = createdAt
        self.isLocked = isLocked
    }
}

@Model
final class CreatorProfile {
    @Attribute(.unique) var uid: String
    var name: String
    var channelId: String?
    var channelURL: String?
    var avatarURL: String?
    var localAvatarFileName: String?
    var localBannerFileName: String? = nil
    var isFollowed: Bool = false
    var bio: String
    var tags: [String]
    var sourceJSONURL: String?
    var rawJSON: String?
    var updatedAt: Date

    init(
        uid: String = "crt-\(UUID().uuidString.lowercased())",
        name: String,
        channelId: String? = nil,
        channelURL: String? = nil,
        avatarURL: String? = nil,
        localAvatarFileName: String? = nil,
        localBannerFileName: String? = nil,
        isFollowed: Bool = false,
        bio: String = "",
        tags: [String] = [],
        sourceJSONURL: String? = nil,
        rawJSON: String? = nil,
        updatedAt: Date = Date()
    ) {
        self.uid = uid
        self.name = name
        self.channelId = channelId
        self.channelURL = channelURL
        self.avatarURL = avatarURL
        self.localAvatarFileName = localAvatarFileName
        self.localBannerFileName = localBannerFileName
        self.isFollowed = isFollowed
        self.bio = bio
        self.tags = tags
        self.sourceJSONURL = sourceJSONURL
        self.rawJSON = rawJSON
        self.updatedAt = updatedAt
    }

    var localAvatarURL: URL? {
        guard let name = localAvatarFileName, !name.isEmpty else { return nil }
        let url = StoragePaths.artworkDirectory.appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    var localBannerURL: URL? {
        guard let name = localBannerFileName, !name.isEmpty else { return nil }
        let url = StoragePaths.artworkDirectory.appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }
}

@Model
final class PlayHistoryEntry {
    @Attribute(.unique) var uid: String
    var trackUID: String
    var trackTitle: String
    var artistName: String
    var creatorUID: String?
    var playedAt: Date
    var listenedSeconds: Double

    init(
        uid: String = "hist-\(UUID().uuidString.lowercased())",
        trackUID: String,
        trackTitle: String,
        artistName: String,
        creatorUID: String? = nil,
        playedAt: Date = Date(),
        listenedSeconds: Double
    ) {
        self.uid = uid
        self.trackUID = trackUID
        self.trackTitle = trackTitle
        self.artistName = artistName
        self.creatorUID = creatorUID
        self.playedAt = playedAt
        self.listenedSeconds = listenedSeconds
    }
}

enum StoragePaths {
    static var documentsDirectory: URL {
        AppPathConfig.shared.documentsDirectory
    }

    static var mediaDirectory: URL {
        AppPathConfig.shared.directoryURL(for: .reexMedia)
    }

    static var artworkDirectory: URL {
        AppPathConfig.shared.directoryURL(for: .reexArtwork)
    }

    static var lyricsDirectory: URL {
        AppPathConfig.shared.directoryURL(for: .reexLyrics)
    }

    static var dataDirectory: URL {
        AppPathConfig.shared.directoryURL(for: .reexData)
    }

    static var importDirectory: URL {
        AppPathConfig.shared.directoryURL(for: .reexImport)
    }

    static var backupDirectory: URL {
        AppPathConfig.shared.directoryURL(for: .reexBackup)
    }

    /// Unified pairing & library management manifest (`ReEX/Data/library.json` by default)
    /// storing all Track <-> MediaFile <-> Jacket(Artwork) <-> Creator <-> Playlist <-> Folder links.
    static var pairingManifestURL: URL {
        AppPathConfig.shared.fileURL(in: .reexData, fileName: "library.json")
    }

    /// Playback state, queue, EQ, and app preferences (`ReEX/Data/playback.json` by default).
    static var playbackStateFileURL: URL {
        AppPathConfig.shared.fileURL(in: .reexData, fileName: "playback.json")
    }

    /// Listening statistics, play history, and recent search queries (`ReEX/Data/stats.json` by default).
    static var statsFileURL: URL {
        AppPathConfig.shared.fileURL(in: .reexData, fileName: "stats.json")
    }

    /// Auth cookies (`ReEX/Data/cookies.txt` by default).
    static var cookiesFileURL: URL {
        AppPathConfig.shared.fileURL(in: .reexData, fileName: "cookies.txt")
    }

    static var tempDirectory: URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ReEXTemp", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func ensureAllDirectoriesExist() {
        AppPathConfig.shared.ensureAllAppDirectoriesExist()
        _ = tempDirectory
    }
}
