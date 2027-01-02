// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import Foundation
import SwiftUI

@MainActor
final class AppPreferences: ObservableObject {
    static let shared = AppPreferences()

    private var isBootstrapping = true

    @Published var defaultAudioFormat: AudioOutputFormat {
        didSet {
            UserDefaults.standard.set(defaultAudioFormat.rawValue, forKey: Keys.defaultAudioFormat)
            persistToFile()
        }
    }

    @Published var defaultVideoQuality: VideoQualityOption {
        didSet {
            UserDefaults.standard.set(defaultVideoQuality.rawValue, forKey: Keys.defaultVideoQuality)
            persistToFile()
        }
    }

    /// When enabled, video tracks open in square artwork mode first (one tap switches to full video view).
    @Published var openVideosAsJacketByDefault: Bool {
        didSet {
            UserDefaults.standard.set(openVideosAsJacketByDefault, forKey: Keys.openVideosAsJacketByDefault)
            persistToFile()
        }
    }

    @Published var includeVideosInMusicShuffle: Bool {
        didSet {
            UserDefaults.standard.set(includeVideosInMusicShuffle, forKey: Keys.includeVideosInMusicShuffle)
            persistToFile()
        }
    }

    @Published var lyricsEnabled: Bool {
        didSet {
            UserDefaults.standard.set(lyricsEnabled, forKey: Keys.lyricsEnabled)
            persistToFile()
        }
    }

    @Published var offlineModeEnabled: Bool {
        didSet {
            UserDefaults.standard.set(offlineModeEnabled, forKey: Keys.offlineModeEnabled)
            persistToFile()
        }
    }

    /// Auto-normalizes track loudness toward -14 LUFS using FFmpeg EBU R128 measurements.
    @Published var autoLoudnessNormalizationEnabled: Bool {
        didSet {
            UserDefaults.standard.set(autoLoudnessNormalizationEnabled, forKey: Keys.autoLoudnessNormalizationEnabled)
            persistToFile()
        }
    }

    /// Automatically appends context-matched tracks when reaching the end of the queue.
    @Published var endlessQueueEnabled: Bool {
        didSet {
            UserDefaults.standard.set(endlessQueueEnabled, forKey: Keys.endlessQueueEnabled)
            persistToFile()
        }
    }

    /// Plan A (true, default): Always start online streaming with Video+Audio (HLS/H.264) for instant 0s Video switching.
    /// Plan B (false): Start audio-only when in Jacket/Lyrics mode to save data, upgrading seamlessly when Video tab opens.
    @Published var streamWithVideoByDefault: Bool {
        didSet {
            UserDefaults.standard.set(streamWithVideoByDefault, forKey: Keys.streamWithVideoByDefault)
            persistToFile()
        }
    }

    /// Suspends background WebViews, halts hidden video decoding, and auto-releases idle background modules.
    @Published var powerSaverModeEnabled: Bool {
        didSet {
            UserDefaults.standard.set(powerSaverModeEnabled, forKey: Keys.powerSaverModeEnabled)
            persistToFile()
            SpatialAudioSettings.shared.syncEcoModeWithPreferences()
            NotificationCenter.default.post(name: Self.powerSaverDidChangeNotification, object: nil)
        }
    }

    /// Prevents iOS lock screen from expanding track artwork to full-screen while keeping compact playback controls.
    @Published var hideLockScreenArtwork: Bool {
        didSet {
            UserDefaults.standard.set(hideLockScreenArtwork, forKey: Keys.hideLockScreenArtwork)
            persistToFile()
            NotificationCenter.default.post(name: Self.lockScreenArtworkDidChangeNotification, object: nil)
        }
    }

    /// Caps online video streaming resolution to 720p when Power Saver mode is enabled to reduce decode heat & battery drain.
    @Published var limitOnlineVideoTo720pInPowerSaver: Bool {
        didSet {
            UserDefaults.standard.set(limitOnlineVideoTo720pInPowerSaver, forKey: Keys.limitOnlineVideoTo720pInPowerSaver)
            persistToFile()
        }
    }

    static let powerSaverDidChangeNotification = Notification.Name("ReEXPowerSaverDidChange")
    static let lockScreenArtworkDidChangeNotification = Notification.Name("ReEXLockScreenArtworkDidChange")

    private enum Keys {
        static let defaultAudioFormat = "reex_pref_default_audio_format"
        static let defaultVideoQuality = "reex_pref_default_video_quality"
        static let openVideosAsJacketByDefault = "reex_pref_open_videos_as_jacket"
        static let includeVideosInMusicShuffle = "reex_pref_include_videos_shuffle"
        static let lyricsEnabled = "reex_pref_lyrics_enabled"
        static let offlineModeEnabled = "reex_pref_offline_mode"
        static let autoLoudnessNormalizationEnabled = "reex_pref_auto_loudness_norm"
        static let endlessQueueEnabled = "reex_pref_endless_queue"
        static let streamWithVideoByDefault = "reex_pref_stream_with_video_by_default"
        static let powerSaverModeEnabled = "reex_pref_power_saver_mode"
        static let hideLockScreenArtwork = "reex_pref_hide_lockscreen_artwork"
        static let limitOnlineVideoTo720pInPowerSaver = "reex_pref_limit_720p_power_saver"
    }

    private var fileURL: URL {
        AppPathConfig.shared.fileURL(in: .reexData, fileName: "preferences.json")
    }

    private init() {
        let ud = UserDefaults.standard
        var fileDTO: PreferencesJSONDTO? = nil
        let targetURL = AppPathConfig.shared.fileURL(in: .reexData, fileName: "preferences.json")
        if let data = try? Data(contentsOf: targetURL),
           let decoded = try? JSONDecoder().decode(PreferencesJSONDTO.self, from: data) {
            fileDTO = decoded
        }

        if let raw = fileDTO?.defaultAudioFormat ?? ud.string(forKey: Keys.defaultAudioFormat),
           let parsed = AudioOutputFormat(rawValue: raw) {
            self.defaultAudioFormat = parsed
        } else {
            self.defaultAudioFormat = .flacLossless
        }

        if let raw = fileDTO?.defaultVideoQuality ?? ud.string(forKey: Keys.defaultVideoQuality),
           let parsed = VideoQualityOption(rawValue: raw) {
            self.defaultVideoQuality = parsed
        } else {
            self.defaultVideoQuality = .p1080
        }

        self.openVideosAsJacketByDefault = fileDTO?.openVideosAsJacketByDefault ?? (ud.object(forKey: Keys.openVideosAsJacketByDefault) as? Bool ?? true)
        self.includeVideosInMusicShuffle = fileDTO?.includeVideosInMusicShuffle ?? (ud.object(forKey: Keys.includeVideosInMusicShuffle) as? Bool ?? true)
        self.lyricsEnabled = fileDTO?.lyricsEnabled ?? (ud.object(forKey: Keys.lyricsEnabled) as? Bool ?? true)
        self.offlineModeEnabled = fileDTO?.offlineModeEnabled ?? (ud.object(forKey: Keys.offlineModeEnabled) as? Bool ?? false)
        self.autoLoudnessNormalizationEnabled = fileDTO?.autoLoudnessNormalizationEnabled ?? (ud.object(forKey: Keys.autoLoudnessNormalizationEnabled) as? Bool ?? true)
        self.endlessQueueEnabled = fileDTO?.endlessQueueEnabled ?? (ud.object(forKey: Keys.endlessQueueEnabled) as? Bool ?? true)
        self.streamWithVideoByDefault = fileDTO?.streamWithVideoByDefault ?? (ud.object(forKey: Keys.streamWithVideoByDefault) as? Bool ?? true)
        self.powerSaverModeEnabled = fileDTO?.powerSaverModeEnabled ?? (ud.object(forKey: Keys.powerSaverModeEnabled) as? Bool ?? true)
        self.hideLockScreenArtwork = fileDTO?.hideLockScreenArtwork ?? (ud.object(forKey: Keys.hideLockScreenArtwork) as? Bool ?? true)
        self.limitOnlineVideoTo720pInPowerSaver = fileDTO?.limitOnlineVideoTo720pInPowerSaver ?? (ud.object(forKey: Keys.limitOnlineVideoTo720pInPowerSaver) as? Bool ?? true)

        self.isBootstrapping = false
        if fileDTO == nil {
            persistToFile()
        }
    }

    func persistToFile() {
        guard !isBootstrapping else { return }
        let dto = PreferencesJSONDTO(
            defaultAudioFormat: defaultAudioFormat.rawValue,
            defaultVideoQuality: defaultVideoQuality.rawValue,
            openVideosAsJacketByDefault: openVideosAsJacketByDefault,
            includeVideosInMusicShuffle: includeVideosInMusicShuffle,
            lyricsEnabled: lyricsEnabled,
            offlineModeEnabled: offlineModeEnabled,
            autoLoudnessNormalizationEnabled: autoLoudnessNormalizationEnabled,
            endlessQueueEnabled: endlessQueueEnabled,
            streamWithVideoByDefault: streamWithVideoByDefault,
            powerSaverModeEnabled: powerSaverModeEnabled,
            hideLockScreenArtwork: hideLockScreenArtwork,
            limitOnlineVideoTo720pInPowerSaver: limitOnlineVideoTo720pInPowerSaver
        )
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(dto) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }
}
