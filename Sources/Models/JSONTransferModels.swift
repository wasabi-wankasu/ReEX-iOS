// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import Foundation

/// Transfer schema for Creator / Artist metadata JSON linked by UID.
struct CreatorJSONDTO: Codable, Identifiable {
    var id: String { uid }
    var uid: String
    var name: String
    var channelId: String?
    var channelURL: String?
    var avatarURL: String?
    var localAvatarFileName: String?
    var localBannerFileName: String?
    var isFollowed: Bool?
    var bio: String?
    var tags: [String]?
    var sourceJSONURL: String?
    var updatedAt: Date?
}

/// Transfer schema for full library backup / sync using UIDs (v2, backwards-compatible with v1).
struct ReEXLibraryExportDTO: Codable {
    var schemaVersion: Int = 2
    var exportedAt: Date = Date()
    var creators: [CreatorJSONDTO] = []
    var folders: [FolderJSONDTO] = []
    var playlists: [PlaylistJSONDTO] = []
    var tracks: [TrackJSONDTO] = []
    var playHistory: [PlayHistoryJSONDTO]? = nil
    var preferences: PreferencesJSONDTO? = nil

    enum CodingKeys: String, CodingKey {
        case schemaVersion, exportedAt, creators, folders, playlists, tracks, playHistory, preferences
    }

    init(
        schemaVersion: Int = 2,
        exportedAt: Date = Date(),
        creators: [CreatorJSONDTO] = [],
        folders: [FolderJSONDTO] = [],
        playlists: [PlaylistJSONDTO] = [],
        tracks: [TrackJSONDTO] = [],
        playHistory: [PlayHistoryJSONDTO]? = nil,
        preferences: PreferencesJSONDTO? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.exportedAt = exportedAt
        self.creators = creators
        self.folders = folders
        self.playlists = playlists
        self.tracks = tracks
        self.playHistory = playHistory
        self.preferences = preferences
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        self.exportedAt = try c.decodeIfPresent(Date.self, forKey: .exportedAt) ?? Date()
        self.creators = try c.decodeIfPresent([CreatorJSONDTO].self, forKey: .creators) ?? []
        self.folders = try c.decodeIfPresent([FolderJSONDTO].self, forKey: .folders) ?? []
        self.playlists = try c.decodeIfPresent([PlaylistJSONDTO].self, forKey: .playlists) ?? []
        self.tracks = try c.decodeIfPresent([TrackJSONDTO].self, forKey: .tracks) ?? []
        self.playHistory = try c.decodeIfPresent([PlayHistoryJSONDTO].self, forKey: .playHistory)
        self.preferences = try c.decodeIfPresent(PreferencesJSONDTO.self, forKey: .preferences)
    }
}

struct FolderJSONDTO: Codable {
    var uid: String
    var name: String
    var iconName: String
    var colorHex: UInt32
    var parentFolderUID: String?
    var isLocked: Bool?
    var createdAt: Date?
}

struct PlaylistJSONDTO: Codable {
    var uid: String
    var name: String
    var descriptionText: String
    var trackUIDs: [String]
    var coverArtworkFileName: String?
    var createdAt: Date?
    var updatedAt: Date?
}

struct TrackJSONDTO: Codable {
    var uid: String
    var title: String
    var artist: String
    var creatorUID: String?
    var sourceURL: String
    var sourceVideoID: String?
    var localFileName: String
    var isVideo: Bool
    var formatLabel: String
    var durationSeconds: Double
    var fileSizeBytes: Int64?
    var artworkFileNames: [String]?
    var activeArtworkIndex: Int?
    var folderUID: String?
    var isFavorite: Bool
    var playCount: Int
    var totalListenedSeconds: Double
    var addedAt: Date?
    var lastPlayedAt: Date?
    var customMetadataJSON: String?
    var syncedLyricsLRC: String?
    var trackGainDB: Double?
    var loudnessGainDB: Double?
    var loudnessMeasured: Bool?
    var searchQueryHint: String?
    var deletedAt: Date?
}

struct PlayHistoryJSONDTO: Codable {
    var uid: String
    var trackUID: String
    var trackTitle: String
    var artistName: String
    var creatorUID: String?
    var playedAt: Date
    var listenedSeconds: Double
}

struct PreferencesJSONDTO: Codable {
    var defaultAudioFormat: String?
    var defaultVideoQuality: String?
    var openVideosAsJacketByDefault: Bool?
    var includeVideosInMusicShuffle: Bool?
    var lyricsEnabled: Bool?
    var offlineModeEnabled: Bool?
    var autoLoudnessNormalizationEnabled: Bool?
    var endlessQueueEnabled: Bool?
    var streamWithVideoByDefault: Bool?
    var powerSaverModeEnabled: Bool?
    var hideLockScreenArtwork: Bool? = nil
    var limitOnlineVideoTo720pInPowerSaver: Bool? = nil
}

/// Summary returned after restoring a backup JSON or full uncompressed ZIP archive.
struct LibraryImportReport {
    var creatorsRestored: Int = 0
    var foldersRestored: Int = 0
    var playlistsRestored: Int = 0
    var tracksRestored: Int = 0
    var tracksRelinked: Int = 0
    var playHistoryRestored: Int = 0
    var mediaFilesCopied: Int = 0
    var artworkFilesCopied: Int = 0
    var newlyScannedFiles: Int = 0
    var preferencesRestored: Bool = false
    var cookiesRestored: Bool = false

    var summaryText: String {
        var parts: [String] = []
        if tracksRestored > 0 { parts.append("作品 \(tracksRestored)件") }
        if creatorsRestored > 0 { parts.append("作者 \(creatorsRestored)件") }
        if playlistsRestored > 0 { parts.append("PL \(playlistsRestored)件") }
        if foldersRestored > 0 { parts.append("フォルダ \(foldersRestored)件") }
        if mediaFilesCopied > 0 { parts.append("メディア \(mediaFilesCopied)件") }
        if artworkFilesCopied > 0 { parts.append("画像 \(artworkFilesCopied)件") }
        if newlyScannedFiles > 0 { parts.append("追加スキャン \(newlyScannedFiles)件") }
        if parts.isEmpty {
            return "復元対象のデータはありませんでした"
        }
        return "復元完了: " + parts.joined(separator: " / ")
    }
}

/// Candidate track extracted from CSV / JSON import files.
struct ImportedTrackCandidate: Identifiable, Hashable {
    let id = UUID()
    var title: String
    var artist: String
    var sourceService: String
    var directURL: String?
    var isSelected: Bool = true

    var searchQuery: String {
        if artist.isEmpty { return title }
        return "\(artist) - \(title)"
    }
}
