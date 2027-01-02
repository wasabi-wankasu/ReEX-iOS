// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import Foundation
import SwiftData

@MainActor
final class CreatorJSONService {
    static let shared = CreatorJSONService()
    private init() {}

    /// Creates or updates a CreatorProfile from generic media metadata and fetches channel avatar automatically.
    func upsertCreator(
        name: String,
        channelId: String?,
        channelURL: String?,
        platform: MediaSourcePlatform,
        context: ModelContext
    ) -> String {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let safeName = trimmedName.isEmpty ? "Unknown" : trimmedName
        let stableUID = makeStableUID(platform: platform, channelId: channelId, uploaderId: channelId, name: safeName)

        let descriptor = FetchDescriptor<CreatorProfile>(predicate: #Predicate { $0.uid == stableUID })
        let target: CreatorProfile
        if let existing = try? context.fetch(descriptor).first {
            existing.name = safeName
            if let cid = channelId, !cid.isEmpty, (existing.channelId?.isEmpty ?? true) {
                existing.channelId = cid
            }
            if let chUrl = channelURL, !chUrl.isEmpty { existing.channelURL = chUrl }
            existing.updatedAt = Date()
            target = existing
        } else {
            let creator = CreatorProfile(
                uid: stableUID,
                name: safeName,
                channelId: channelId,
                channelURL: channelURL,
                bio: "",
                tags: [platform.rawValue]
            )
            context.insert(creator)
            target = creator
        }

        if target.localAvatarURL == nil {
            let cid = target.channelId ?? channelId
            let curl = target.channelURL ?? channelURL
            let cname = target.name
            Task { @MainActor in
                await self.fetchAndSaveChannelAvatar(for: target, channelId: cid, channelURL: curl, artistName: cname, context: context)
            }
        }
        return target.uid
    }

    /// Creates or updates a CreatorProfile with explicit avatar and bio metadata.
    func upsertCreatorFromOnline(
        name: String,
        channelId: String?,
        channelURL: String?,
        avatarURL: String?,
        bio: String?,
        platform: MediaSourcePlatform,
        context: ModelContext
    ) -> CreatorProfile {
        let stableUID = makeStableUID(platform: platform, channelId: channelId, uploaderId: channelId, name: name)
        let descriptor = FetchDescriptor<CreatorProfile>(predicate: #Predicate { $0.uid == stableUID })
        let profile: CreatorProfile
        if let existing = try? context.fetch(descriptor).first {
            existing.name = name
            if let cid = channelId, !cid.isEmpty, (existing.channelId?.isEmpty ?? true) { existing.channelId = cid }
            if let chURL = channelURL { existing.channelURL = chURL }
            if let av = avatarURL, existing.avatarURL == nil { existing.avatarURL = av }
            if let bio, !bio.isEmpty, existing.bio.isEmpty {
                existing.bio = bio
            }
            existing.updatedAt = Date()
            profile = existing
        } else {
            let created = CreatorProfile(
                uid: stableUID,
                name: name,
                channelId: channelId,
                channelURL: channelURL,
                avatarURL: avatarURL,
                bio: bio ?? "",
                tags: [platform.rawValue]
            )
            context.insert(created)
            profile = created
        }
        try? context.save()

        if profile.localAvatarURL == nil {
            if let av = avatarURL ?? profile.avatarURL, !av.isEmpty {
                Task { await self.downloadAvatarImage(urlString: av, for: profile, context: context) }
            } else {
                Task {
                    await self.fetchAndSaveChannelAvatar(
                        for: profile,
                        channelId: profile.channelId ?? channelId,
                        channelURL: profile.channelURL ?? channelURL,
                        artistName: profile.name,
                        context: context
                    )
                }
            }
        }
        return profile
    }

    func fetchAndSaveChannelAvatar(
        for creator: CreatorProfile,
        channelId: String?,
        channelURL: String?,
        artistName: String?,
        context: ModelContext
    ) async {
        guard creator.localAvatarURL == nil else { return }
        if let existingRemote = creator.avatarURL, !existingRemote.isEmpty {
            await downloadAvatarImage(urlString: existingRemote, for: creator, context: context)
            if creator.localAvatarURL != nil { return }
        }
        if let resolved = await InnerTubeService.shared.fetchChannelAvatarURL(
            channelId: channelId ?? creator.channelId,
            channelURL: channelURL ?? creator.channelURL,
            artistName: artistName ?? creator.name
        ) {
            creator.avatarURL = resolved
            await downloadAvatarImage(urlString: resolved, for: creator, context: context)
        }
    }

    /// Backfills missing channel avatars for existing creators in the library (used by "今すぐ修復" and startup maintenance).
    @discardableResult
    func backfillMissingCreatorAvatars(context: ModelContext, maxCount: Int = 25) async -> Int {
        guard !AppPreferences.shared.offlineModeEnabled else { return 0 }
        let creators = (try? context.fetch(FetchDescriptor<CreatorProfile>())) ?? []
        let missing = creators.filter { $0.localAvatarURL == nil && !$0.name.isEmpty && $0.name != "Unknown" && $0.name != "Unknown Artist" }
        var filled = 0
        for creator in missing.prefix(maxCount) {
            await fetchAndSaveChannelAvatar(
                for: creator,
                channelId: creator.channelId,
                channelURL: creator.channelURL,
                artistName: creator.name,
                context: context
            )
            if creator.localAvatarURL != nil {
                filled += 1
            }
        }
        if filled > 0 {
            try? context.save()
        }
        return filled
    }

    func downloadAvatarImage(urlString: String, for creator: CreatorProfile, context: ModelContext) async {
        guard let url = URL(string: urlString),
              let (data, resp) = try? await URLSession.shared.data(from: url),
              let http = resp as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              !data.isEmpty else { return }
        let fileName = "\(creator.uid)_avatar.jpg"
        let dest = StoragePaths.artworkDirectory.appendingPathComponent(fileName)
        try? data.write(to: dest)
        creator.localAvatarFileName = fileName
        creator.updatedAt = Date()
        try? context.save()
    }

    private func makeStableUID(platform: MediaSourcePlatform, channelId: String?, uploaderId: String?, name: String) -> String {
        let part = uploaderId ?? channelId ?? slugify(name)
        switch platform {
        case .local:
            return "crt-local-\(part)"
        case .hls:
            return "crt-hls-\(part)"
        case .directURL, .other:
            return "crt-web-\(part)"
        }
    }

    private func slugify(_ raw: String) -> String {
        raw.lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: " ", with: "_")
    }

    /// Fetches creator profile JSON (single object or array) from a remote URL and upserts into SwiftData.
    func fetchCreatorsFromRemoteJSON(urlString: String, context: ModelContext) async throws -> Int {
        guard let url = URL(string: urlString.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw URLError(.badURL)
        }
        let (data, _) = try await URLSession.shared.data(from: url)
        return try importCreatorsFromJSONData(data, sourceURL: urlString, context: context)
    }

    /// Parses raw JSON data (single CreatorJSONDTO or [CreatorJSONDTO]) and upserts creators by UID.
    func importCreatorsFromJSONData(_ data: Data, sourceURL: String? = nil, context: ModelContext) throws -> Int {
        let decoder = JSONDecoder()
        let dtos: [CreatorJSONDTO]
        if let list = try? decoder.decode([CreatorJSONDTO].self, from: data) {
            dtos = list
        } else {
            dtos = [try decoder.decode(CreatorJSONDTO.self, from: data)]
        }

        let rawString = String(data: data, encoding: .utf8)
        for dto in dtos {
            let uid = dto.uid
            let descriptor = FetchDescriptor<CreatorProfile>(predicate: #Predicate { $0.uid == uid })
            let target: CreatorProfile
            if let existing = try? context.fetch(descriptor).first {
                existing.name = dto.name
                existing.channelId = dto.channelId ?? existing.channelId
                existing.channelURL = dto.channelURL ?? existing.channelURL
                existing.avatarURL = dto.avatarURL ?? existing.avatarURL
                if let bio = dto.bio { existing.bio = bio }
                if let tags = dto.tags { existing.tags = tags }
                existing.sourceJSONURL = sourceURL ?? existing.sourceJSONURL
                existing.rawJSON = rawString
                existing.updatedAt = Date()
                target = existing
            } else {
                let created = CreatorProfile(
                    uid: dto.uid,
                    name: dto.name,
                    channelId: dto.channelId,
                    channelURL: dto.channelURL,
                    avatarURL: dto.avatarURL,
                    bio: dto.bio ?? "",
                    tags: dto.tags ?? [],
                    sourceJSONURL: sourceURL,
                    rawJSON: rawString
                )
                context.insert(created)
                target = created
            }
            if let av = dto.avatarURL, !av.isEmpty {
                Task { await self.downloadAvatarImage(urlString: av, for: target, context: context) }
            }
        }
        try context.save()
        return dtos.count
    }

    /// Exports the entire Re:EX library (with UIDs, creator links, artworks, lyrics, play history, and preferences) to a formatted JSON string.
    func exportLibraryJSON(context: ModelContext) throws -> String {
        let creators = (try? context.fetch(FetchDescriptor<CreatorProfile>())) ?? []
        let folders = (try? context.fetch(FetchDescriptor<FolderItem>())) ?? []
        let playlists = (try? context.fetch(FetchDescriptor<PlaylistItem>())) ?? []
        let tracks = (try? context.fetch(FetchDescriptor<MediaItem>())) ?? []
        let history = (try? context.fetch(FetchDescriptor<PlayHistoryEntry>())) ?? []
        let prefs = AppPreferences.shared

        let dto = ReEXLibraryExportDTO(
            schemaVersion: 2,
            exportedAt: Date(),
            creators: creators.map {
                CreatorJSONDTO(
                    uid: $0.uid,
                    name: $0.name,
                    channelId: $0.channelId,
                    channelURL: $0.channelURL,
                    avatarURL: $0.avatarURL,
                    localAvatarFileName: $0.localAvatarFileName,
                    localBannerFileName: $0.localBannerFileName,
                    isFollowed: $0.isFollowed,
                    bio: $0.bio,
                    tags: $0.tags,
                    sourceJSONURL: $0.sourceJSONURL,
                    updatedAt: $0.updatedAt
                )
            },
            folders: folders.map {
                FolderJSONDTO(
                    uid: $0.uid,
                    name: $0.name,
                    iconName: $0.iconName,
                    colorHex: $0.colorHex,
                    parentFolderUID: $0.parentFolderUID,
                    isLocked: $0.isLocked,
                    createdAt: $0.createdAt
                )
            },
            playlists: playlists.map {
                PlaylistJSONDTO(
                    uid: $0.uid,
                    name: $0.name,
                    descriptionText: $0.descriptionText,
                    trackUIDs: $0.trackUIDs,
                    coverArtworkFileName: $0.coverArtworkFileName,
                    createdAt: $0.createdAt,
                    updatedAt: $0.updatedAt
                )
            },
            tracks: tracks.map {
                TrackJSONDTO(
                    uid: $0.uid,
                    title: $0.title,
                    artist: $0.artist,
                    creatorUID: $0.creatorUID,
                    sourceURL: $0.sourceURL,
                    sourceVideoID: $0.sourceVideoID,
                    localFileName: $0.localFileName,
                    isVideo: $0.isVideo,
                    formatLabel: $0.formatLabel,
                    durationSeconds: $0.durationSeconds,
                    fileSizeBytes: $0.fileSizeBytes,
                    artworkFileNames: $0.artworkFileNames,
                    activeArtworkIndex: $0.activeArtworkIndex,
                    folderUID: $0.folderUID,
                    isFavorite: $0.isFavorite,
                    playCount: $0.playCount,
                    totalListenedSeconds: $0.totalListenedSeconds,
                    addedAt: $0.addedAt,
                    lastPlayedAt: $0.lastPlayedAt,
                    customMetadataJSON: $0.customMetadataJSON,
                    syncedLyricsLRC: $0.syncedLyricsLRC,
                    trackGainDB: $0.trackGainDB,
                    loudnessGainDB: $0.loudnessGainDB,
                    loudnessMeasured: $0.loudnessMeasured,
                    searchQueryHint: $0.searchQueryHint,
                    deletedAt: $0.deletedAt
                )
            },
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
            },
            preferences: PreferencesJSONDTO(
                defaultAudioFormat: prefs.defaultAudioFormat.rawValue,
                defaultVideoQuality: prefs.defaultVideoQuality.rawValue,
                openVideosAsJacketByDefault: prefs.openVideosAsJacketByDefault,
                includeVideosInMusicShuffle: prefs.includeVideosInMusicShuffle,
                lyricsEnabled: prefs.lyricsEnabled,
                offlineModeEnabled: prefs.offlineModeEnabled,
                autoLoudnessNormalizationEnabled: prefs.autoLoudnessNormalizationEnabled,
                endlessQueueEnabled: prefs.endlessQueueEnabled,
                streamWithVideoByDefault: prefs.streamWithVideoByDefault,
                powerSaverModeEnabled: prefs.powerSaverModeEnabled,
                hideLockScreenArtwork: prefs.hideLockScreenArtwork,
                limitOnlineVideoTo720pInPowerSaver: prefs.limitOnlineVideoTo720pInPowerSaver
            )
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(dto)
        return String(data: data, encoding: .utf8) ?? "{}"
    }

    enum BackupImportError: LocalizedError {
        case invalidBackupFormat
        case unreadableFile

        var errorDescription: String? {
            switch self {
            case .invalidBackupFormat:
                return "Re:EX のバックアップJSON形式として読み込めませんでした"
            case .unreadableFile:
                return "選択されたJSONファイルを読み込めませんでした"
            }
        }
    }

    /// Decodes a v1 or v2 `ReEXLibraryExportDTO` (or creator-only JSON) with resilient date strategies.
    func decodeLibraryBackupDTO(from data: Data) throws -> ReEXLibraryExportDTO {
        let isoDecoder = JSONDecoder()
        isoDecoder.dateDecodingStrategy = .iso8601

        let fallbackDecoder = JSONDecoder()
        fallbackDecoder.dateDecodingStrategy = .deferredToDate

        // Quick structural check so arbitrary unrelated JSON objects are rejected cleanly.
        if let rawObj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let knownKeys: Set<String> = ["creators", "folders", "playlists", "tracks", "playHistory", "preferences", "schemaVersion"]
            if !knownKeys.isDisjoint(with: rawObj.keys) {
                if let dto = try? isoDecoder.decode(ReEXLibraryExportDTO.self, from: data) {
                    return dto
                }
                if let dto = try? fallbackDecoder.decode(ReEXLibraryExportDTO.self, from: data) {
                    return dto
                }
            }
            // Single CreatorJSONDTO fallback
            if let singleCreator = (try? isoDecoder.decode(CreatorJSONDTO.self, from: data))
                ?? (try? fallbackDecoder.decode(CreatorJSONDTO.self, from: data)) {
                return ReEXLibraryExportDTO(creators: [singleCreator])
            }
            throw BackupImportError.invalidBackupFormat
        }

        // Array of CreatorJSONDTO fallback
        if let creatorList = (try? isoDecoder.decode([CreatorJSONDTO].self, from: data))
            ?? (try? fallbackDecoder.decode([CreatorJSONDTO].self, from: data)) {
            return ReEXLibraryExportDTO(creators: creatorList)
        }

        throw BackupImportError.invalidBackupFormat
    }

    /// Restores a full Re:EX library backup JSON from a file URL (supports security-scoped URLs from DocumentPicker).
    @discardableResult
    func importLibraryJSON(
        from fileURL: URL,
        context: ModelContext,
        restorePreferences: Bool = true
    ) throws -> LibraryImportReport {
        let scoped = fileURL.startAccessingSecurityScopedResource()
        defer { if scoped { fileURL.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: fileURL), !data.isEmpty else {
            throw BackupImportError.unreadableFile
        }
        return try importLibraryJSON(from: data, context: context, restorePreferences: restorePreferences)
    }

    /// Restores creators, folders, playlists, tracks (relinking existing media files & artworks by UID/localFileName),
    /// play history, and preferences from a v1 or v2 Re:EX backup JSON.
    @discardableResult
    func importLibraryJSON(
        from data: Data,
        context: ModelContext,
        restorePreferences: Bool = true
    ) throws -> LibraryImportReport {
        let backup = try decodeLibraryBackupDTO(from: data)
        var report = LibraryImportReport()

        StoragePaths.ensureAllDirectoriesExist()
        let fm = FileManager.default
        let artworkFiles = (try? fm.contentsOfDirectory(atPath: StoragePaths.artworkDirectory.path)) ?? []
        let artworkSet = Set(artworkFiles)

        // 1. Restore Creators
        let existingCreators = (try? context.fetch(FetchDescriptor<CreatorProfile>())) ?? []
        var creatorMap = Dictionary(existingCreators.map { ($0.uid, $0) }, uniquingKeysWith: { first, _ in first })

        for dto in backup.creators {
            let resolvedAvatar = resolveCreatorArtwork(
                explicit: dto.localAvatarFileName,
                prefix: "\(dto.uid)_avatar",
                artworkFiles: artworkFiles,
                artworkSet: artworkSet
            )
            let resolvedBanner = resolveCreatorArtwork(
                explicit: dto.localBannerFileName,
                prefix: "\(dto.uid)_banner",
                artworkFiles: artworkFiles,
                artworkSet: artworkSet
            )

            if let existing = creatorMap[dto.uid] {
                existing.name = dto.name
                existing.channelId = dto.channelId ?? existing.channelId
                existing.channelURL = dto.channelURL ?? existing.channelURL
                existing.avatarURL = dto.avatarURL ?? existing.avatarURL
                if let av = resolvedAvatar { existing.localAvatarFileName = av }
                if let bn = resolvedBanner { existing.localBannerFileName = bn }
                if let followed = dto.isFollowed { existing.isFollowed = existing.isFollowed || followed }
                if let bio = dto.bio, !bio.isEmpty { existing.bio = bio }
                if let tags = dto.tags, !tags.isEmpty { existing.tags = tags }
                if let src = dto.sourceJSONURL { existing.sourceJSONURL = src }
                existing.updatedAt = dto.updatedAt ?? Date()
            } else {
                let created = CreatorProfile(
                    uid: dto.uid,
                    name: dto.name,
                    channelId: dto.channelId,
                    channelURL: dto.channelURL,
                    avatarURL: dto.avatarURL,
                    localAvatarFileName: resolvedAvatar,
                    localBannerFileName: resolvedBanner,
                    isFollowed: dto.isFollowed ?? false,
                    bio: dto.bio ?? "",
                    tags: dto.tags ?? [],
                    sourceJSONURL: dto.sourceJSONURL,
                    updatedAt: dto.updatedAt ?? Date()
                )
                context.insert(created)
                creatorMap[dto.uid] = created
            }
            report.creatorsRestored += 1
        }

        // 2. Restore Folders
        let existingFolders = (try? context.fetch(FetchDescriptor<FolderItem>())) ?? []
        var folderMap = Dictionary(existingFolders.map { ($0.uid, $0) }, uniquingKeysWith: { first, _ in first })

        for dto in backup.folders {
            if let existing = folderMap[dto.uid] {
                existing.name = dto.name
                existing.iconName = dto.iconName
                existing.colorHex = dto.colorHex
                existing.parentFolderUID = dto.parentFolderUID
                if let locked = dto.isLocked { existing.isLocked = locked }
            } else {
                let created = FolderItem(
                    uid: dto.uid,
                    name: dto.name,
                    iconName: dto.iconName,
                    colorHex: dto.colorHex,
                    parentFolderUID: dto.parentFolderUID,
                    createdAt: dto.createdAt ?? Date(),
                    isLocked: dto.isLocked ?? false
                )
                context.insert(created)
                folderMap[dto.uid] = created
            }
            report.foldersRestored += 1
        }

        // 3. Restore Tracks & Smart-Relink existing local files (e.g. after sideload container wipe)
        let existingTracks = (try? context.fetch(FetchDescriptor<MediaItem>())) ?? []
        var trackByUID = Dictionary(existingTracks.map { ($0.uid, $0) }, uniquingKeysWith: { first, _ in first })
        var tracksByFileName: [String: [MediaItem]] = [:]
        var trackByShortUID: [String: MediaItem] = [:]
        for item in existingTracks {
            if !item.localFileName.isEmpty {
                tracksByFileName[item.localFileName, default: []].append(item)
                let base = (item.localFileName as NSString).lastPathComponent
                if base != item.localFileName {
                    tracksByFileName[base, default: []].append(item)
                }
                if let shortToken = Self.extractShortUIDToken(from: item.localFileName) {
                    trackByShortUID[shortToken] = item
                }
            }
        }

        for dto in backup.tracks {
            // Find any duplicate placeholder MediaItems pointing to the same file under a different UID
            var placeholders: [MediaItem] = []
            let dtoBase = (dto.localFileName as NSString).lastPathComponent
            if !dto.localFileName.isEmpty {
                for key in [dto.localFileName, dtoBase] {
                    if let sameFileItems = tracksByFileName[key] {
                        for cand in sameFileItems where cand.uid != dto.uid && !placeholders.contains(where: { $0.uid == cand.uid }) {
                            placeholders.append(cand)
                        }
                    }
                }
            }
            let shortPrefix = String(dto.uid.prefix(12))
            if let byToken = trackByShortUID[shortPrefix],
               byToken.uid != dto.uid,
               !placeholders.contains(where: { $0.uid == byToken.uid }) {
                placeholders.append(byToken)
            }

            // Collect merged stats & artworks from placeholders before removing them
            var mergedFavorite = dto.isFavorite
            var mergedPlayCount = dto.playCount
            var mergedListened = dto.totalListenedSeconds
            var placeholderArtworks: [String] = []
            var placeholderLyrics: String? = nil
            var placeholderFileName = dto.localFileName

            for ph in placeholders {
                if ph.isFavorite { mergedFavorite = true }
                mergedPlayCount = max(mergedPlayCount, ph.playCount)
                mergedListened = max(mergedListened, ph.totalListenedSeconds)
                placeholderArtworks.append(contentsOf: ph.artworkFileNames)
                if placeholderLyrics == nil, let lrc = ph.syncedLyricsLRC, !lrc.isEmpty {
                    placeholderLyrics = lrc
                }
                if placeholderFileName.isEmpty && !ph.localFileName.isEmpty {
                    placeholderFileName = ph.localFileName
                }
                trackByUID.removeValue(forKey: ph.uid)
                context.delete(ph)
            }
            if !placeholders.isEmpty {
                tracksByFileName.removeValue(forKey: dto.localFileName)
                report.tracksRelinked += 1
            }

            let resolvedArtworks = resolveTrackArtworks(
                explicit: dto.artworkFileNames,
                fallbackExisting: placeholderArtworks,
                uid: dto.uid,
                artworkFiles: artworkFiles,
                artworkSet: artworkSet
            )

            let mediaPath = StoragePaths.mediaDirectory.appendingPathComponent(placeholderFileName).path
            let diskSize = (try? fm.attributesOfItem(atPath: mediaPath)[.size] as? Int64) ?? 0
            let resolvedSize = diskSize > 0 ? diskSize : (dto.fileSizeBytes ?? 0)

            if let existing = trackByUID[dto.uid] {
                existing.title = dto.title
                existing.artist = dto.artist
                existing.creatorUID = dto.creatorUID
                if !dto.sourceURL.isEmpty { existing.sourceURL = dto.sourceURL }
                if let vid = dto.sourceVideoID, !vid.isEmpty { existing.sourceVideoID = vid }
                if !placeholderFileName.isEmpty { existing.localFileName = placeholderFileName }
                existing.isVideo = dto.isVideo
                if !dto.formatLabel.isEmpty { existing.formatLabel = dto.formatLabel }
                if dto.durationSeconds > 0 { existing.durationSeconds = dto.durationSeconds }
                if resolvedSize > 0 { existing.fileSizeBytes = resolvedSize }
                if !resolvedArtworks.isEmpty {
                    existing.artworkFileNames = resolvedArtworks
                    let idx = dto.activeArtworkIndex ?? existing.activeArtworkIndex
                    existing.activeArtworkIndex = max(0, min(idx, resolvedArtworks.count - 1))
                }
                existing.folderUID = dto.folderUID
                existing.isFavorite = existing.isFavorite || mergedFavorite
                existing.playCount = max(existing.playCount, mergedPlayCount)
                existing.totalListenedSeconds = max(existing.totalListenedSeconds, mergedListened)
                if let addedAt = dto.addedAt { existing.addedAt = addedAt }
                if let lastPlayed = dto.lastPlayedAt { existing.lastPlayedAt = lastPlayed }
                if let custom = dto.customMetadataJSON { existing.customMetadataJSON = custom }
                if let lrc = dto.syncedLyricsLRC ?? placeholderLyrics { existing.syncedLyricsLRC = lrc }
                if let gain = dto.trackGainDB { existing.trackGainDB = gain }
                if let lGain = dto.loudnessGainDB { existing.loudnessGainDB = lGain }
                if let lMeas = dto.loudnessMeasured { existing.loudnessMeasured = lMeas }
                if let hint = dto.searchQueryHint, !hint.isEmpty { existing.searchQueryHint = hint }
                existing.deletedAt = dto.deletedAt
            } else {
                let item = MediaItem(
                    uid: dto.uid,
                    title: dto.title,
                    artist: dto.artist,
                    creatorUID: dto.creatorUID,
                    sourceURL: dto.sourceURL,
                    sourceVideoID: dto.sourceVideoID,
                    localFileName: placeholderFileName,
                    isVideo: dto.isVideo,
                    formatLabel: dto.formatLabel,
                    durationSeconds: dto.durationSeconds,
                    fileSizeBytes: resolvedSize,
                    artworkFileNames: resolvedArtworks,
                    activeArtworkIndex: max(0, min(dto.activeArtworkIndex ?? 0, max(0, resolvedArtworks.count - 1))),
                    folderUID: dto.folderUID,
                    isFavorite: mergedFavorite,
                    playCount: mergedPlayCount,
                    totalListenedSeconds: mergedListened,
                    addedAt: dto.addedAt ?? Date(),
                    lastPlayedAt: dto.lastPlayedAt,
                    customMetadataJSON: dto.customMetadataJSON,
                    syncedLyricsLRC: dto.syncedLyricsLRC ?? placeholderLyrics,
                    trackGainDB: dto.trackGainDB ?? 0.0,
                    loudnessGainDB: dto.loudnessGainDB ?? 0.0,
                    loudnessMeasured: dto.loudnessMeasured ?? false,
                    searchQueryHint: dto.searchQueryHint ?? "",
                    deletedAt: dto.deletedAt
                )
                context.insert(item)
                trackByUID[dto.uid] = item
            }
            report.tracksRestored += 1
        }

        // 4. Restore Playlists
        let existingPlaylists = (try? context.fetch(FetchDescriptor<PlaylistItem>())) ?? []
        var playlistMap = Dictionary(existingPlaylists.map { ($0.uid, $0) }, uniquingKeysWith: { first, _ in first })

        for dto in backup.playlists {
            if let existing = playlistMap[dto.uid] {
                existing.name = dto.name
                existing.descriptionText = dto.descriptionText
                existing.trackUIDs = dto.trackUIDs
                if let cov = dto.coverArtworkFileName { existing.coverArtworkFileName = cov }
                existing.updatedAt = dto.updatedAt ?? Date()
            } else {
                let created = PlaylistItem(
                    uid: dto.uid,
                    name: dto.name,
                    descriptionText: dto.descriptionText,
                    trackUIDs: dto.trackUIDs,
                    coverArtworkFileName: dto.coverArtworkFileName,
                    createdAt: dto.createdAt ?? Date(),
                    updatedAt: dto.updatedAt ?? Date()
                )
                context.insert(created)
                playlistMap[dto.uid] = created
            }
            report.playlistsRestored += 1
        }

        // 5. Restore Play History
        if let historyDTOs = backup.playHistory, !historyDTOs.isEmpty {
            let existingHistory = (try? context.fetch(FetchDescriptor<PlayHistoryEntry>())) ?? []
            let existingHistoryUIDs = Set(existingHistory.map { $0.uid })
            for dto in historyDTOs where !existingHistoryUIDs.contains(dto.uid) {
                let entry = PlayHistoryEntry(
                    uid: dto.uid,
                    trackUID: dto.trackUID,
                    trackTitle: dto.trackTitle,
                    artistName: dto.artistName,
                    creatorUID: dto.creatorUID,
                    playedAt: dto.playedAt,
                    listenedSeconds: dto.listenedSeconds
                )
                context.insert(entry)
                report.playHistoryRestored += 1
            }
        }

        // 6. Restore App Preferences
        if restorePreferences, let p = backup.preferences {
            let prefs = AppPreferences.shared
            if let raw = p.defaultAudioFormat, let val = AudioOutputFormat(rawValue: raw) { prefs.defaultAudioFormat = val }
            if let raw = p.defaultVideoQuality, let val = VideoQualityOption(rawValue: raw) { prefs.defaultVideoQuality = val }
            if let v = p.openVideosAsJacketByDefault { prefs.openVideosAsJacketByDefault = v }
            if let v = p.includeVideosInMusicShuffle { prefs.includeVideosInMusicShuffle = v }
            if let v = p.lyricsEnabled { prefs.lyricsEnabled = v }
            if let v = p.offlineModeEnabled { prefs.offlineModeEnabled = v }
            if let v = p.autoLoudnessNormalizationEnabled { prefs.autoLoudnessNormalizationEnabled = v }
            if let v = p.endlessQueueEnabled { prefs.endlessQueueEnabled = v }
            if let v = p.streamWithVideoByDefault { prefs.streamWithVideoByDefault = v }
            if let v = p.powerSaverModeEnabled { prefs.powerSaverModeEnabled = v }
            if let v = p.hideLockScreenArtwork { prefs.hideLockScreenArtwork = v }
            if let v = p.limitOnlineVideoTo720pInPowerSaver { prefs.limitOnlineVideoTo720pInPowerSaver = v }
            report.preferencesRestored = true
        }

        try context.save()
        return report
    }

    private func resolveCreatorArtwork(
        explicit: String?,
        prefix: String,
        artworkFiles: [String],
        artworkSet: Set<String>
    ) -> String? {
        if let explicit, !explicit.isEmpty, artworkSet.contains(explicit) {
            return explicit
        }
        if let matched = artworkFiles.first(where: { $0.hasPrefix(prefix) }) {
            return matched
        }
        return explicit
    }

    private func resolveTrackArtworks(
        explicit: [String]?,
        fallbackExisting: [String],
        uid: String,
        artworkFiles: [String],
        artworkSet: Set<String>
    ) -> [String] {
        var result: [String] = []
        if let explicit {
            for name in explicit where !name.isEmpty {
                if artworkSet.contains(name) && !result.contains(name) {
                    result.append(name)
                }
            }
        }
        // Auto-discover `<uid>_cover*` artworks in ReEXArtwork/ (essential for v1 backups!)
        let prefix = "\(uid)_"
        let discovered = artworkFiles
            .filter { $0.hasPrefix(prefix) }
            .sorted()
        for name in discovered where !result.contains(name) {
            result.append(name)
        }
        if result.isEmpty {
            for name in fallbackExisting where !name.isEmpty && artworkSet.contains(name) && !result.contains(name) {
                result.append(name)
            }
        }
        if result.isEmpty, let explicit {
            result = explicit.filter { !$0.isEmpty }
        }
        return result
    }

    /// Extracts the `[trk-xxxxxxxx]` short UID token embedded by `DataFolderService.makeSafeMediaFileName`.
    static func extractShortUIDToken(from fileName: String) -> String? {
        guard let open = fileName.lastIndex(of: "["),
              let close = fileName.lastIndex(of: "]"),
              open < close else { return nil }
        let token = String(fileName[fileName.index(after: open)..<close])
        return token.hasPrefix("trk-") ? token : nil
    }
}
