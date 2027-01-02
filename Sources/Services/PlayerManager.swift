// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import Foundation
import AVFoundation
import AVKit
import MediaPlayer
import SwiftData
import UIKit
import SwiftUI

enum RepeatMode: String, CaseIterable {
    case off
    case all
    case one

    var next: RepeatMode {
        switch self {
        case .off: return .all
        case .all: return .one
        case .one: return .off
        }
    }

    var systemImage: String {
        switch self {
        case .off: return "repeat"
        case .all: return "repeat"
        case .one: return "repeat.1"
        }
    }
}

enum SleepTimerOption: Identifiable, Hashable {
    case off
    case minutes(Int)
    case endOfTrack

    var id: String {
        switch self {
        case .off: return "off"
        case .minutes(let m): return "min_\(m)"
        case .endOfTrack: return "end"
        }
    }

    var label: String {
        switch self {
        case .off: return "オフ"
        case .minutes(let m): return "\(m)分後"
        case .endOfTrack: return "この曲の終了時"
        }
    }
}

/// Isolated playback time publisher so 4Hz progress ticks ONLY redraw seek bars / lyrics,
/// never triggering Home / Library / TabView redraws while scrolling.
enum QueueSourceContext: Equatable {
    case allLibrary
    case playlist(uid: String)
    case folder(uid: String)
    case creator(uid: String)
    case online
}

@MainActor
final class PlaybackProgressStore: ObservableObject {
    @Published var currentTime: Double = 0
    @Published var duration: Double = 0
}

@MainActor
final class PlayerManager: NSObject, ObservableObject {
    @Published var currentTrack: MediaItem?
    @Published var queue: [MediaItem] = []
    @Published var currentIndex: Int = 0
    @Published var isPlaying: Bool = false {
        didSet {
            if oldValue != isPlaying {
                handlePlaybackOrVisibilityPowerChange()
            }
        }
    }
    let progress = PlaybackProgressStore()

    var currentTime: Double {
        get { progress.currentTime }
        set { progress.currentTime = newValue }
    }

    var duration: Double {
        get { progress.duration }
        set { progress.duration = newValue }
    }
    @Published var isShuffleEnabled: Bool = false
    @Published var repeatMode: RepeatMode = .off
    @Published var showVideoSurface: Bool = false {
        didSet {
            if oldValue != showVideoSurface {
                syncVideoTrackDecodeState()
            }
        }
    }
    @Published var playbackRate: Float = 1.0
    @Published var dynamicAccentBackground: Color = Color(hex: 0x102A3A)
    var queueSourceContext: QueueSourceContext = .allLibrary
    private var recentAutoQueuedUIDs: [String] = []

    // Power & Thermal visibility flags (suppress background timers & hidden video decoding)
    var isAppInForeground: Bool = true {
        didSet {
            if oldValue != isAppInForeground {
                handlePlaybackOrVisibilityPowerChange()
            }
        }
    }
    var isFullPlayerPresented: Bool = false {
        didSet {
            if oldValue != isFullPlayerPresented {
                handlePlaybackOrVisibilityPowerChange()
            }
        }
    }
    var isReEXVisibleOnScreen: Bool = true {
        didSet {
            if oldValue != isReEXVisibleOnScreen {
                handlePlaybackOrVisibilityPowerChange()
            }
        }
    }
    var isAppHubDrawerVisible: Bool = false {
        didSet {
            if oldValue != isAppHubDrawerVisible {
                handlePlaybackOrVisibilityPowerChange()
            }
        }
    }
    var mountedVideoSurfaceCount: Int = 0 {
        didSet {
            if oldValue != mountedVideoSurfaceCount {
                syncVideoTrackDecodeState()
            }
        }
    }

    // Remote streaming state (Direct AVPlayer + optional ReEXMediaResolverPlugin)
    @Published var isStreamingOnline: Bool = false
    @Published var isLoadingStream: Bool = false
    @Published var currentOnlineStreamHasVideo: Bool = false
    @Published var isUpgradingToVideoStream: Bool = false
    @Published var activeOnlineItem: OnlineTrackItem?
    @Published var streamingArtworkURL: URL?
    @Published var streamingError: String?

    // Real-time 6-band Equalizer playback state (for local audio tracks when EQ is enabled)
    @Published var isUsingEQEngine: Bool = false

    // Synced lyrics state
    @Published var lyricLines: [LyricLine] = []
    @Published var rawLyricsText: String = ""
    @Published var isLoadingLyrics: Bool = false

    // Sleep timer state
    @Published var sleepTimerOption: SleepTimerOption = .off
    @Published var sleepRemainingSeconds: Int? = nil

    var isFullPlayerControlsVisible: Bool = true {
        didSet {
            if oldValue != isFullPlayerControlsVisible {
                reconfigureProgressObservers()
            }
        }
    }

    // PiP controller reference managed by PiPVideoView
    weak var pipController: AVPictureInPictureController?
    @Published var isPiPActive: Bool = false {
        didSet {
            if oldValue != isPiPActive {
                syncVideoTrackDecodeState()
            }
        }
    }

    let player = AVPlayer()
    let eqPlayer = AudioEQPlayer()

    private struct MountedOnlineStreamSpec {
        let item: OnlineTrackItem
        let url: URL
        let headers: [String: String]
        let cookies: [HTTPCookie]
        let hasVideo: Bool
        let stage: Int
        let wantVideo: Bool
    }

    private var timeObserver: Any?
    private var activeTimeObserverInterval: Double = 0
    private var eqProgressTimer: Timer?
    private var activeEQTimerInterval: Double = 0
    private var endObserver: NSObjectProtocol?
    private var itemStatusObserver: NSKeyValueObservation?
    private var itemTracksObserver: NSKeyValueObservation?
    private var interruptionObserver: NSObjectProtocol?
    private var routeChangeObserver: NSObjectProtocol?
    private var mediaServicesResetObserver: NSObjectProtocol?
    private var wasPlayingBeforeInterruption: Bool = false
    private var lastMountedOnlineStream: MountedOnlineStreamSpec?
    private var pendingStreamSeekTime: Double?
    private var lastVideoDecoderRecoveryAt: Date = .distantPast
    private var videoDecoderRecoveryAttempts: Int = 0
    private var sleepTimer: Timer?
    private var modelContext: ModelContext?
    private var originalQueue: [MediaItem] = []
    private var onlineQueue: [OnlineTrackItem] = []
    private var onlineIndex: Int = 0
    private var accumulatedListenSeconds: Double = 0
    private var sessionListenSeconds: Double = 0
    private var hasCountedCurrentSession: Bool = false
    private var currentSessionHistoryUID: String?
    private var activeListenSegmentStart: Date?
    private var fiveSecondPlayCountTask: Task<Void, Never>?
    private var lyricsTask: Task<Void, Never>?
    private var streamResolveTask: Task<Void, Never>?
    private var streamStartupWatchdogTask: Task<Void, Never>?
    private var videoUpgradeTask: Task<Void, Never>?
    private var prefetchTask: Task<Void, Never>?
    private var currentStreamStage: Int = 0
    private var currentStreamWantVideo: Bool = true
    private var hasBoostedForwardBuffer: Bool = false
    private var prewarmedAssets: [String: AVURLAsset] = [:]
    private var lastFinishHandledAt: Date = .distantPast

    var hasActivePlayback: Bool {
        currentTrack != nil || activeOnlineItem != nil
    }

    var displayTitle: String {
        currentTrack?.title ?? activeOnlineItem?.title ?? ""
    }

    var displayArtist: String {
        currentTrack?.artist ?? activeOnlineItem?.artist ?? ""
    }

    var displayFormatLabel: String {
        if let track = currentTrack { return track.formatLabel }
        if let online = activeOnlineItem {
            let modeLabel = currentOnlineStreamHasVideo ? "動画" : "音声"
            return "\(online.platform.rawValue) \(modeLabel)"
        }
        return ""
    }

    var isCurrentItemVideo: Bool {
        if let track = currentTrack { return track.isVideo }
        return activeOnlineItem != nil
    }

    var displayArtworkURL: URL? {
        currentTrack?.activeArtworkURL ?? streamingArtworkURL
    }

    override init() {
        super.init()
        // Do NOT activate AVAudioSession at launch so opening Re:EX never interrupts music from other apps.
        // `.playback` is activated on demand only when playback actually starts or resumes.
        observeAudioSessionNotifications()
        configureRemoteCommands()
        observeTime()
        configureEQCallbacks()
    }

    private struct PlaybackStateFileDTO: Codable {
        var schemaVersion: Int = 1
        var updatedAt: Date = Date()
        var currentTrackUID: String?
        var currentTime: Double
        var repeatMode: String
        var isShuffleEnabled: Bool
        var playbackRate: Float
        var showVideoSurface: Bool
        var queueTrackUIDs: [String]
        var currentIndex: Int
    }

    func attachModelContext(_ context: ModelContext) {
        self.modelContext = context
        restorePlaybackState(context: context)
    }

    func savePlaybackState() {
        let dto = PlaybackStateFileDTO(
            updatedAt: Date(),
            currentTrackUID: currentTrack?.uid,
            currentTime: currentTime,
            repeatMode: repeatMode.rawValue,
            isShuffleEnabled: isShuffleEnabled,
            playbackRate: playbackRate,
            showVideoSurface: showVideoSurface,
            queueTrackUIDs: queue.map { $0.uid },
            currentIndex: currentIndex
        )
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        if let data = try? enc.encode(dto) {
            try? data.write(to: StoragePaths.playbackStateFileURL, options: .atomic)
        }
    }

    func restorePlaybackState(context: ModelContext) {
        guard let data = try? Data(contentsOf: StoragePaths.playbackStateFileURL) else {
            savePlaybackState()
            return
        }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        guard let dto = (try? dec.decode(PlaybackStateFileDTO.self, from: data))
            ?? (try? JSONDecoder().decode(PlaybackStateFileDTO.self, from: data)) else { return }

        if let rm = RepeatMode(rawValue: dto.repeatMode) {
            repeatMode = rm
        }
        isShuffleEnabled = dto.isShuffleEnabled
        if dto.playbackRate >= 0.5 && dto.playbackRate <= 2.5 {
            playbackRate = dto.playbackRate
        }
        showVideoSurface = dto.showVideoSurface

        // Restore queue metadata passively (never auto-play or activate AVAudioSession)
        if !dto.queueTrackUIDs.isEmpty {
            let allTracks = (try? context.fetch(FetchDescriptor<MediaItem>())) ?? []
            let byUID = Dictionary(allTracks.filter { !$0.isInTrash }.map { ($0.uid, $0) }, uniquingKeysWith: { f, _ in f })
            let restoredQueue = dto.queueTrackUIDs.compactMap { byUID[$0] }
            if !restoredQueue.isEmpty {
                queue = restoredQueue
                originalQueue = restoredQueue
                currentIndex = max(0, min(dto.currentIndex, restoredQueue.count - 1))
            }
        }
    }

    func activatePlaybackAudioSession() {
        let session = AVAudioSession.sharedInstance()
        do {
            if session.category != .playback || session.mode != .default {
                try session.setCategory(.playback, mode: .default, options: [])
            }
            try session.setActive(true)
        } catch {
            print("AudioSession setup error: \(error)")
        }
    }

    private func observeAudioSessionNotifications() {
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] notification in
            guard let userInfo = notification.userInfo,
                  let typeVal = userInfo[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: typeVal) else { return }
            let optionsVal = userInfo[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let options = AVAudioSession.InterruptionOptions(rawValue: optionsVal)

            Task { @MainActor in
                guard let self else { return }
                switch type {
                case .began:
                    self.wasPlayingBeforeInterruption = self.isPlaying
                    if self.isPlaying {
                        self.pause()
                    }
                case .ended:
                    if options.contains(.shouldResume), self.wasPlayingBeforeInterruption {
                        self.wasPlayingBeforeInterruption = false
                        self.resume()
                    }
                @unknown default:
                    break
                }
            }
        }

        routeChangeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] notification in
            guard let userInfo = notification.userInfo,
                  let reasonVal = userInfo[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  let reason = AVAudioSession.RouteChangeReason(rawValue: reasonVal) else { return }
            if reason == .oldDeviceUnavailable {
                Task { @MainActor in
                    self?.pause()
                }
            }
        }

        mediaServicesResetObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if self.isPlaying {
                    self.activatePlaybackAudioSession()
                }
                if self.hasActivePlayback && !self.isUsingEQEngine {
                    self.recoverStuckVideoDecoder(reason: "mediaServicesReset", force: true)
                }
            }
        }
    }

    private func configureEQCallbacks() {
        eqPlayer.onEnded = { [weak self] in
            guard let self, self.isUsingEQEngine else { return }
            self.handleTrackDidFinish()
        }
        EqualizerSettings.shared.onSettingsChanged = { [weak self] in
            guard let self else { return }
            self.eqPlayer.applySettings(EqualizerSettings.shared)
        }
        SpatialAudioSettings.shared.onEnabledChanged = { [weak self] in
            guard let self else { return }
            self.handleSpatialAudioToggleChanged()
        }
    }

    private func startEQProgressTimer(interval: Double = 0.25) {
        guard interval > 0 else {
            stopEQProgressTimer()
            return
        }
        if eqProgressTimer != nil && abs(activeEQTimerInterval - interval) < 0.01 {
            return
        }
        eqProgressTimer?.invalidate()
        activeEQTimerInterval = interval
        eqProgressTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isUsingEQEngine else { return }
                self.currentTime = self.eqPlayer.currentTime
                if self.eqPlayer.duration > 0 {
                    self.duration = self.eqPlayer.duration
                }
            }
        }
    }

    private func stopEQProgressTimer() {
        eqProgressTimer?.invalidate()
        eqProgressTimer = nil
        activeEQTimerInterval = 0
    }

    /// Seamlessly toggles 5.1ch spatial audio for both local audio (AVAudioEngine) and local videos (AVPlayer audioMix tap).
    func handleSpatialAudioToggleChanged() {
        guard let track = currentTrack, !isStreamingOnline else { return }
        if track.isVideo {
            if let item = player.currentItem {
                if SpatialAudioSettings.shared.isEnabled {
                    Task { [weak self] in
                        let mix = await SpatialVideoAudioMixBuilder.buildAudioMix(for: item.asset)
                        guard let self, self.player.currentItem === item, SpatialAudioSettings.shared.isEnabled else { return }
                        item.audioMix = mix
                    }
                } else {
                    item.audioMix = nil
                }
            }
        } else {
            handleEqualizerToggleChanged()
        }
    }

    /// Seamlessly switches a currently playing local audio track between AVPlayer and AudioEQPlayer when EQ or Spatial Audio is toggled.
    func handleEqualizerToggleChanged() {
        eqPlayer.applySettings(EqualizerSettings.shared)
        guard let track = currentTrack, !track.isVideo, !isStreamingOnline else { return }

        let savedTime = currentTime
        let wasPlaying = isPlaying
        let effectiveGain = effectiveGainDB(for: track)
        eqPlayer.setTrackGainDB(effectiveGain, settings: EqualizerSettings.shared)
        // Use ultra-low-power hardware-offloaded AVPlayer whenever EQ & Spatial are OFF in Power Saver mode (or gain <= +0.5 dB)
        let allowGainEngine = !AppPreferences.shared.powerSaverModeEnabled && effectiveGain > 0.5
        let wantEQ = EqualizerSettings.shared.isEnabled || SpatialAudioSettings.shared.isEnabled || allowGainEngine

        if wantEQ && !isUsingEQEngine {
            player.pause()
            player.replaceCurrentItem(with: nil)
            do {
                try eqPlayer.loadAndPlay(
                    url: track.localFileURL,
                    startAt: savedTime,
                    rate: playbackRate,
                    settings: EqualizerSettings.shared
                )
                isUsingEQEngine = true
                if !wasPlaying {
                    eqPlayer.pause()
                    isPlaying = false
                } else {
                    isPlaying = true
                }
                reconfigureProgressObservers()
            } catch {
                // Fallback back to AVPlayer if AVAudioFile cannot decode format
                isUsingEQEngine = false
                stopEQProgressTimer()
                let item = AVPlayerItem(url: track.localFileURL)
                player.replaceCurrentItem(with: item)
                player.volume = min(max(pow(10.0, effectiveGain / 20.0), 0.05), 1.0)
                attachEndObserver(to: item)
                observeItemVideoTracks(item)
                player.seek(to: CMTime(seconds: savedTime, preferredTimescale: 600))
                if wasPlaying { player.playImmediately(atRate: playbackRate) }
                reconfigureProgressObservers()
            }
        } else if !wantEQ && isUsingEQEngine {
            eqPlayer.stop()
            isUsingEQEngine = false
            stopEQProgressTimer()

            let item = AVPlayerItem(url: track.localFileURL)
            player.replaceCurrentItem(with: item)
            player.volume = min(max(pow(10.0, effectiveGain / 20.0), 0.05), 1.0)
            attachEndObserver(to: item)
            observeItemVideoTracks(item)
            player.seek(to: CMTime(seconds: savedTime, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
            if wasPlaying {
                player.playImmediately(atRate: playbackRate)
                isPlaying = true
            } else {
                isPlaying = false
            }
            reconfigureProgressObservers()
        } else if !wantEQ && !isUsingEQEngine {
            player.volume = min(max(pow(10.0, effectiveGain / 20.0), 0.05), 1.0)
        }
    }

    private var pauseIdleSleepTask: Task<Void, Never>?

    private func configureRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.isEnabled = true
        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.resume() }
            return .success
        }
        center.pauseCommand.isEnabled = true
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.pause() }
            return .success
        }
        center.togglePlayPauseCommand.isEnabled = true
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.togglePlayPause() }
            return .success
        }
        center.nextTrackCommand.isEnabled = true
        center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.nextTrack() }
            return .success
        }
        center.previousTrackCommand.isEnabled = true
        center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.previousTrack() }
            return .success
        }
        center.changePlaybackPositionCommand.isEnabled = true
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let ev = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            Task { @MainActor in self?.seek(to: ev.positionTime) }
            return .success
        }

        NotificationCenter.default.addObserver(
            forName: AppPreferences.lockScreenArtworkDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.updateNowPlayingInfo()
            }
        }
    }

    /// Computes the minimum progress update interval actually visible to the user (`0` = completely suspended).
    private var desiredProgressInterval: Double {
        guard isPlaying else { return 0 }
        // Keep fast observer briefly during online stream startup until forward buffer ramps up
        if isStreamingOnline && (!hasBoostedForwardBuffer || isLoadingStream) {
            return 0.4
        }
        guard isAppInForeground else { return 0 }
        let eco = AppPreferences.shared.powerSaverModeEnabled
        if isFullPlayerPresented {
            // While watching full-screen video with HUD controls hidden, no progress bar/time is visible -> 0Hz!
            if showVideoSurface && !isFullPlayerControlsVisible {
                return 0
            }
            return eco ? 1.0 : 0.25
        }
        if isAppHubDrawerVisible {
            return eco ? 1.0 : 0.5
        }
        if isReEXVisibleOnScreen {
            // Only MiniPlayerBar's thin progress line is on screen: 2s in Power Saver saves main-thread wakeups
            return eco ? 2.0 : 1.0
        }
        // User is inside Re:watch / Re:ZIP / Re:volver / Re:voice with AppHub drawer closed: zero progress UI visible -> 0Hz!
        return 0
    }

    private func shouldDecodeVideoFramesNow() -> Bool {
        isAppInForeground && (mountedVideoSurfaceCount > 0 || (isFullPlayerPresented && showVideoSurface) || isPiPActive)
    }

    /// Keeps video tracks enabled to avoid iOS VideoToolbox/AVPlayerLayer black-frame wedges when toggling `itemTrack.isEnabled`,
    /// while throttling online stream resolution when hidden or in Power Saver 720p cap mode.
    func syncVideoTrackDecodeState() {
        guard let item = player.currentItem else { return }
        let wantVideoDecode = shouldDecodeVideoFramesNow()
        for itemTrack in item.tracks {
            if let mediaType = itemTrack.assetTrack?.mediaType, mediaType == .video {
                if !itemTrack.isEnabled {
                    itemTrack.isEnabled = true
                }
            }
        }
        if isStreamingOnline {
            if !wantVideoDecode {
                item.preferredMaximumResolution = CGSize(width: 160, height: 90)
            } else if AppPreferences.shared.powerSaverModeEnabled && AppPreferences.shared.limitOnlineVideoTo720pInPowerSaver {
                item.preferredMaximumResolution = CGSize(width: 1280, height: 720)
            } else {
                item.preferredMaximumResolution = .zero
            }
        }
    }

    private func observeItemVideoTracks(_ item: AVPlayerItem) {
        itemTracksObserver?.invalidate()
        itemTracksObserver = item.observe(\.tracks, options: [.initial, .new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.syncVideoTrackDecodeState()
            }
        }
    }

    /// Rebuilds the active AVPlayerItem at the exact current timestamp when iOS VideoToolbox / mediaserverd wedges into a black frame.
    func recoverStuckVideoDecoder(reason: String, force: Bool = false) {
        guard hasActivePlayback, !isUsingEQEngine else { return }
        let now = Date()
        if !force {
            guard now.timeIntervalSince(lastVideoDecoderRecoveryAt) >= 3.5 else { return }
            guard videoDecoderRecoveryAttempts < 2 else { return }
        }
        lastVideoDecoderRecoveryAt = now
        videoDecoderRecoveryAttempts += 1

        let rawSec = CMTimeGetSeconds(player.currentTime())
        let resumeAt = (rawSec.isFinite && rawSec > 0) ? rawSec : currentTime
        let shouldResume = isPlaying

        if isStreamingOnline, let online = activeOnlineItem {
            if let spec = lastMountedOnlineStream,
               spec.item.id == online.id,
               videoDecoderRecoveryAttempts == 1 {
                // First hard recovery: tear down the wedged AVPlayerItem and mount a brand-new AVURLAsset/AVPlayerItem at the same timestamp
                player.pause()
                player.replaceCurrentItem(with: nil)
                mountDirectAVPlayerStream(
                    item: spec.item,
                    url: spec.url,
                    headers: spec.headers,
                    cookies: spec.cookies,
                    hasVideo: spec.hasVideo,
                    stage: spec.stage,
                    wantVideo: true,
                    resumeAt: resumeAt,
                    isRecoveryRebuild: true
                )
                if !shouldResume {
                    player.pause()
                    isPlaying = false
                }
            } else {
                let failedStage = currentStreamStage
                Task { @MainActor [weak self] in
                    self?.escalateStreamFallback(for: online, failedStage: failedStage, wantVideo: true, resumeAt: resumeAt)
                }
            }
            return
        }

        if let track = currentTrack, track.isVideo {
            let url = track.localFileURL
            guard FileManager.default.fileExists(atPath: url.path) else { return }
            player.pause()
            player.replaceCurrentItem(with: nil)
            startAVPlayerLocal(url: url, resumeAt: resumeAt, autoPlay: shouldResume, isRecoveryRebuild: true)
        }
    }

    private func syncCurrentTimeSnapshot() {
        guard hasActivePlayback else { return }
        if isUsingEQEngine {
            currentTime = eqPlayer.currentTime
            if eqPlayer.duration > 0 { duration = eqPlayer.duration }
        } else {
            let sec = CMTimeGetSeconds(player.currentTime())
            if sec.isFinite {
                currentTime = duration > 0 ? min(max(0, sec), duration) : max(0, sec)
            }
            if let itemDur = player.currentItem?.duration {
                let durSec = CMTimeGetSeconds(itemDur)
                if durSec.isFinite && durSec > 0 {
                    duration = durSec
                }
            }
        }
    }

    private func handlePlaybackOrVisibilityPowerChange() {
        if isPlaying {
            startListeningAccountingSegment()
        } else {
            harvestElapsedListeningTime(stopping: true)
        }
        syncVideoTrackDecodeState()
        if isAppInForeground && (isReEXVisibleOnScreen || isFullPlayerPresented || isAppHubDrawerVisible) {
            syncCurrentTimeSnapshot()
        }
        reconfigureProgressObservers()
    }

    private func observeTime() {
        reconfigureProgressObservers()
    }

    private func removeAVPlayerTimeObserver() {
        if let obs = timeObserver {
            player.removeTimeObserver(obs)
            timeObserver = nil
        }
        activeTimeObserverInterval = 0
    }

    private func reconfigureProgressObservers() {
        let intervalSec = desiredProgressInterval

        if isUsingEQEngine {
            removeAVPlayerTimeObserver()
            startEQProgressTimer(interval: intervalSec)
            return
        }

        stopEQProgressTimer()

        if intervalSec <= 0 {
            removeAVPlayerTimeObserver()
            return
        }

        if timeObserver != nil && abs(activeTimeObserverInterval - intervalSec) < 0.01 {
            return
        }

        removeAVPlayerTimeObserver()
        activeTimeObserverInterval = intervalSec
        let interval = CMTime(seconds: intervalSec, preferredTimescale: 600)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            guard let self else { return }
            Task { @MainActor in
                guard !self.isUsingEQEngine else { return }
                let sec = CMTimeGetSeconds(time)
                if sec.isFinite {
                    self.currentTime = self.duration > 0 ? min(max(0, sec), self.duration) : max(0, sec)
                    if self.isStreamingOnline && sec > 0.05 {
                        let wasLoading = self.isLoadingStream
                        self.isLoadingStream = false
                        self.isUpgradingToVideoStream = false
                        self.streamingError = nil
                        self.streamStartupWatchdogTask?.cancel()
                        if wasLoading {
                            self.updateNowPlayingElapsedTime()
                        }
                        // Ramp forward buffer up once initial playback is rolling to prevent mid-track stutter
                        if !self.hasBoostedForwardBuffer && sec > 1.5 {
                            self.hasBoostedForwardBuffer = true
                            self.player.currentItem?.preferredForwardBufferDuration = 12.0
                            self.player.automaticallyWaitsToMinimizeStalling = true
                            self.reconfigureProgressObservers()
                        }
                    }
                }
                if let itemDur = self.player.currentItem?.duration {
                    let durSec = CMTimeGetSeconds(itemDur)
                    if durSec.isFinite && durSec > 0 && abs(self.duration - durSec) > 0.5 {
                        self.duration = durSec
                    }
                }
            }
        }
    }

    private func cancelOnlineStreamTasks() {
        streamResolveTask?.cancel()
        streamResolveTask = nil
        streamStartupWatchdogTask?.cancel()
        streamStartupWatchdogTask = nil
        videoUpgradeTask?.cancel()
        videoUpgradeTask = nil
        itemStatusObserver?.invalidate()
        itemStatusObserver = nil
        itemTracksObserver?.invalidate()
        itemTracksObserver = nil
    }

    // MARK: - Local Library Playback
    func play(track: MediaItem, in list: [MediaItem]? = nil, context: QueueSourceContext = .allLibrary) {
        queueSourceContext = context
        cancelOnlineStreamTasks()
        flushCurrentPlayHistory()
        isStreamingOnline = false
        isLoadingStream = false
        currentOnlineStreamHasVideo = false
        isUpgradingToVideoStream = false
        activeOnlineItem = nil
        streamingError = nil
        player.automaticallyWaitsToMinimizeStalling = true

        let baseList = (list?.isEmpty == false) ? list! : [track]
        originalQueue = baseList
        if isShuffleEnabled {
            var rest = baseList.filter { $0.uid != track.uid }.shuffled()
            rest.insert(track, at: 0)
            queue = rest
            currentIndex = 0
        } else {
            queue = baseList
            currentIndex = baseList.firstIndex(where: { $0.uid == track.uid }) ?? 0
        }
        loadAndStartCurrentTrack()
    }

    func playShuffled(list: [MediaItem], context: QueueSourceContext = .allLibrary) {
        queueSourceContext = context
        let filtered = AppPreferences.shared.includeVideosInMusicShuffle
            ? list
            : list.filter { !$0.isVideo }
        let target = filtered.isEmpty ? list : filtered
        guard !target.isEmpty else { return }
        cancelOnlineStreamTasks()
        isStreamingOnline = false
        isLoadingStream = false
        currentOnlineStreamHasVideo = false
        isUpgradingToVideoStream = false
        activeOnlineItem = nil
        player.automaticallyWaitsToMinimizeStalling = true
        isShuffleEnabled = true
        let shuffled = target.shuffled()
        originalQueue = target
        queue = shuffled
        currentIndex = 0
        loadAndStartCurrentTrack()
    }

    // MARK: - Remote Streaming Playback (Direct AVPlayer + ReEXMediaResolverPlugin)
    func playOnlineItem(_ item: OnlineTrackItem, in list: [OnlineTrackItem]? = nil) {
        cancelOnlineStreamTasks()
        flushCurrentPlayHistory()
        eqPlayer.stop()
        isUsingEQEngine = false
        stopEQProgressTimer()
        player.pause()
        player.replaceCurrentItem(with: nil)

        currentTrack = nil
        queueSourceContext = .online
        isStreamingOnline = true
        isLoadingStream = true
        isUpgradingToVideoStream = false
        currentOnlineStreamHasVideo = false
        streamingError = nil
        activeOnlineItem = item
        onlineQueue = (list?.isEmpty == false) ? list! : [item]
        onlineIndex = onlineQueue.firstIndex(of: item) ?? 0
        duration = item.duration
        currentTime = 0
        resetPlaySession()
        showVideoSurface = !AppPreferences.shared.openVideosAsJacketByDefault
        streamingArtworkURL = nil

        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, options: [])
        try? AVAudioSession.sharedInstance().setActive(true)

        // Load thumbnail locally for ArtworkThumbnailView + dynamic gradient
        if let remoteURL = item.thumbnailURL {
            Task {
                if let (data, _) = try? await URLSession.shared.data(from: remoteURL), !data.isEmpty {
                    let tempArt = StoragePaths.tempDirectory.appendingPathComponent("stream_art_\(item.id).jpg")
                    try? data.write(to: tempArt)
                    if self.activeOnlineItem?.id == item.id {
                        self.streamingArtworkURL = tempArt
                        self.refreshDynamicArtworkColor()
                    }
                }
            }
        } else {
            dynamicAccentBackground = Color(hex: 0x102A3A)
        }

        // Load synced lyrics in parallel
        loadLyrics(forTitle: item.title, artist: item.artist, duration: item.duration, cachedLRC: nil, targetTrack: nil)
        updateNowPlayingInfo()

        // Plan A (streamWithVideoByDefault == true): Always start with Video+Audio for instant 0s Video switching
        // Plan B (streamWithVideoByDefault == false): Audio-only in Jacket/Lyrics mode; Video only when Video surface is open
        let wantVideo = AppPreferences.shared.streamWithVideoByDefault || showVideoSurface
        startOnlineStream(
            item: item,
            wantVideo: wantVideo,
            startingStage: 1,
            resumeAt: 0,
            bypassCache: false
        )

        // Immediately prefetch next tracks in queue so track skipping feels instantaneous
        prefetchUpcomingOnlineTracks()
    }

    private func onlineMaxVideoHeight() -> Int {
        (AppPreferences.shared.powerSaverModeEnabled && AppPreferences.shared.limitOnlineVideoTo720pInPowerSaver) ? 720 : 1080
    }

    private func beginOnlineResolveBackgroundTask(name: String) -> UIBackgroundTaskIdentifier {
        var bgID: UIBackgroundTaskIdentifier = .invalid
        bgID = UIApplication.shared.beginBackgroundTask(withName: name) {
            if bgID != .invalid {
                UIApplication.shared.endBackgroundTask(bgID)
                bgID = .invalid
            }
        }
        return bgID
    }

    private func endOnlineResolveBackgroundTask(_ bgID: inout UIBackgroundTaskIdentifier) {
        if bgID != .invalid {
            UIApplication.shared.endBackgroundTask(bgID)
            bgID = .invalid
        }
    }

    private func startOnlineStream(
        item: OnlineTrackItem,
        wantVideo: Bool,
        startingStage: Int,
        resumeAt: Double,
        bypassCache: Bool
    ) {
        cancelOnlineStreamTasks()
        currentStreamWantVideo = wantVideo
        currentStreamStage = startingStage

        streamResolveTask = Task { [weak self] in
            guard let self else { return }
            var bgTaskID = self.beginOnlineResolveBackgroundTask(name: "ReEXOnlineStreamResolve")
            defer { self.endOnlineResolveBackgroundTask(&bgTaskID) }

            guard let sourceURL = URL(string: item.webpageURL) else {
                self.isLoadingStream = false
                self.streamingError = "URL の形式が正しくありません"
                return
            }

            // Ensure audio session stays active during lock-screen / background track transitions
            try? AVAudioSession.sharedInstance().setActive(true)

            if bypassCache {
                await InnerTubeService.shared.invalidateStreamCache(for: item.webpageURL)
            }

            // Stage 0: Pure-Swift parallel InnerTube stream race (0ms if cached/prefetched, ~0.25-0.5s fresh)
            if startingStage <= 0 || (!bypassCache && startingStage <= 1) {
                if InnerTubeService.extractYouTubeVideoID(from: item.webpageURL) != nil {
                    let maxH = self.onlineMaxVideoHeight()
                    if let fast = await InnerTubeService.shared.resolveFastStream(for: item.webpageURL, maxHeight: maxH),
                       let picked = fast.playableURL(preferVideo: wantVideo) {
                        guard !Task.isCancelled, self.activeOnlineItem?.id == item.id, self.isStreamingOnline else { return }
                        let host = picked.url.host ?? ""
                        let cookies = host.isEmpty ? [] : CookieStore.httpCookies(forHost: host)
                        let hasVideo = wantVideo && (fast.hlsURL != nil || fast.muxedURL != nil)
                        self.mountDirectAVPlayerStream(
                            item: item,
                            url: picked.url,
                            headers: fast.headers,
                            cookies: cookies,
                            hasVideo: hasVideo,
                            stage: 0,
                            wantVideo: wantVideo,
                            resumeAt: resumeAt
                        )
                        return
                    }
                }
            }

            // Stage 1: Extension / yt-dlp resolver fallback (supports Niconico, TikTok, SoundCloud, etc.)
            if startingStage <= 1 {
                if let resolved = await ReEXExtensionRegistry.shared.resolveStream(for: sourceURL, preferVideo: wantVideo) {
                    guard !Task.isCancelled, self.activeOnlineItem?.id == item.id, self.isStreamingOnline else { return }
                    let host = resolved.url.host ?? ""
                    let cookies = !resolved.cookies.isEmpty ? resolved.cookies : (host.isEmpty ? [] : CookieStore.httpCookies(forHost: host))
                    self.mountDirectAVPlayerStream(
                        item: item,
                        url: resolved.url,
                        headers: resolved.headers,
                        cookies: cookies,
                        hasVideo: wantVideo,
                        stage: 1,
                        wantVideo: wantVideo,
                        resumeAt: resumeAt
                    )
                    return
                }
            }

            // Stage 2: Direct media URL playback fallback
            guard !Task.isCancelled, self.activeOnlineItem?.id == item.id, self.isStreamingOnline else { return }
            let host = sourceURL.host ?? ""
            let cookies = host.isEmpty ? [] : CookieStore.httpCookies(forHost: host)
            self.mountDirectAVPlayerStream(
                item: item,
                url: sourceURL,
                headers: [:],
                cookies: cookies,
                hasVideo: wantVideo,
                stage: 2,
                wantVideo: wantVideo,
                resumeAt: resumeAt
            )
        }
    }

    private func mountDirectAVPlayerStream(
        item: OnlineTrackItem,
        url: URL,
        headers: [String: String],
        cookies: [HTTPCookie],
        hasVideo: Bool,
        stage: Int,
        wantVideo: Bool,
        resumeAt: Double,
        isRecoveryRebuild: Bool = false
    ) {
        if !isRecoveryRebuild {
            videoDecoderRecoveryAttempts = 0
        }
        lastMountedOnlineStream = MountedOnlineStreamSpec(
            item: item,
            url: url,
            headers: headers,
            cookies: cookies,
            hasVideo: hasVideo,
            stage: stage,
            wantVideo: wantVideo
        )
        let assetKey = "\(item.id)|\(wantVideo ? "v" : "a")"
        let asset: AVURLAsset
        if !isRecoveryRebuild, let warm = prewarmedAssets.removeValue(forKey: assetKey), warm.url == url {
            asset = warm
        } else {
            asset = Self.makeStreamAsset(url: url, headers: headers, cookies: cookies)
        }

        let playerItem = AVPlayerItem(asset: asset)
        playerItem.preferredForwardBufferDuration = 2.0
        hasBoostedForwardBuffer = false

        currentOnlineStreamHasVideo = hasVideo
        currentStreamStage = stage
        player.automaticallyWaitsToMinimizeStalling = true
        player.replaceCurrentItem(with: playerItem)
        player.allowsExternalPlayback = true
        attachEndObserver(to: playerItem)
        observeItemVideoTracks(playerItem)
        let isHLSStream = url.pathExtension.lowercased() == "m3u8" || url.absoluteString.lowercased().contains(".m3u8")
        pendingStreamSeekTime = resumeAt > 0.5 ? resumeAt : nil
        observeOnlinePlayerItem(
            playerItem,
            item: item,
            stage: stage,
            wantVideo: wantVideo,
            expectedHasVideo: hasVideo,
            isHLS: isHLSStream,
            resumeAt: resumeAt
        )

        player.play()
        if abs(playbackRate - 1.0) > 0.01 {
            player.rate = playbackRate
        }

        isPlaying = true
        streamingError = nil
        reconfigureProgressObservers()
        updateNowPlayingInfo()

        let expectedID = item.id
        streamStartupWatchdogTask?.cancel()
        streamStartupWatchdogTask = Task { [weak self] in
            let timeoutNs: UInt64 = stage == 0 ? 5_500_000_000 : 8_500_000_000
            try? await Task.sleep(nanoseconds: timeoutNs)
            guard !Task.isCancelled, let self else { return }
            guard self.isStreamingOnline,
                  self.isPlaying,
                  self.activeOnlineItem?.id == expectedID,
                  self.player.currentItem === playerItem else { return }

            let curSec = CMTimeGetSeconds(self.player.currentTime())
            let progressed = curSec.isFinite && curSec > max(resumeAt, 0) + 0.1
            if !progressed {
                self.escalateStreamFallback(for: item, failedStage: stage, wantVideo: wantVideo, resumeAt: max(self.currentTime, resumeAt))
            }
        }
    }

    private func observeOnlinePlayerItem(
        _ playerItem: AVPlayerItem,
        item: OnlineTrackItem,
        stage: Int,
        wantVideo: Bool,
        expectedHasVideo: Bool,
        isHLS: Bool,
        resumeAt: Double
    ) {
        itemStatusObserver?.invalidate()
        let expectedID = item.id
        itemStatusObserver = playerItem.observe(\.status, options: [.new]) { [weak self] observedItem, _ in
            Task { @MainActor in
                guard let self,
                      self.isStreamingOnline,
                      self.activeOnlineItem?.id == expectedID,
                      self.player.currentItem === observedItem else { return }

                switch observedItem.status {
                case .failed:
                    self.streamStartupWatchdogTask?.cancel()
                    if stage == 0 {
                        // Stage 0 fast URL expired or rejected -> transparently escalate to Stage 1 (yt-dlp)
                        self.escalateStreamFallback(
                            for: item,
                            failedStage: 0,
                            wantVideo: wantVideo,
                            resumeAt: max(self.currentTime, resumeAt)
                        )
                        return
                    }
                    self.isLoadingStream = false
                    self.streamingError = observedItem.error?.localizedDescription ?? "ストリームの再生に失敗しました"

                case .readyToPlay:
                    self.streamingError = nil
                    if let seekSec = self.pendingStreamSeekTime, seekSec > 0.5 {
                        self.pendingStreamSeekTime = nil
                        let target = CMTime(seconds: seekSec, preferredTimescale: 600)
                        let tol = isHLS ? CMTime(seconds: 0.3, preferredTimescale: 600) : .zero
                        self.player.seek(to: target, toleranceBefore: tol, toleranceAfter: tol) { [weak self] _ in
                            Task { @MainActor in
                                guard let self, self.isPlaying, self.player.currentItem === observedItem else { return }
                                self.player.play()
                                if abs(self.playbackRate - 1.0) > 0.01 {
                                    self.player.rate = self.playbackRate
                                }
                            }
                        }
                    } else if self.isPlaying && (self.player.rate == 0 || self.player.timeControlStatus == .paused) {
                        self.player.play()
                        if abs(self.playbackRate - 1.0) > 0.01 {
                            self.player.rate = self.playbackRate
                        }
                    }
                    let sizeHasVideo = observedItem.presentationSize.width > 1 && observedItem.presentationSize.height > 1
                    let itemTracksHaveVideo = observedItem.tracks.contains { $0.assetTrack?.mediaType == .video }
                    let assetTracks = (try? await observedItem.asset.loadTracks(withMediaType: .video)) ?? []
                    guard self.activeOnlineItem?.id == expectedID,
                          self.isStreamingOnline,
                          self.player.currentItem === observedItem else { return }

                    let actuallyHasVideo = sizeHasVideo || itemTracksHaveVideo || !assetTracks.isEmpty || (isHLS && expectedHasVideo)
                    self.currentOnlineStreamHasVideo = actuallyHasVideo
                    if !actuallyHasVideo && self.showVideoSurface {
                        self.showVideoSurface = false
                    }

                case .unknown:
                    break
                @unknown default:
                    break
                }
            }
        }
    }

    private func escalateStreamFallback(
        for item: OnlineTrackItem,
        failedStage: Int,
        wantVideo: Bool,
        resumeAt: Double
    ) {
        guard isStreamingOnline, activeOnlineItem?.id == item.id else { return }
        if failedStage == 0 {
            startOnlineStream(
                item: item,
                wantVideo: wantVideo,
                startingStage: 1,
                resumeAt: resumeAt,
                bypassCache: true
            )
            return
        }
        isLoadingStream = false
        streamingError = "ストリームの読み込みがタイムアウトしました"
    }

    func handleVideoSurfaceVisibilityChanged(_ isVisible: Bool) {
        guard isVisible,
              isStreamingOnline,
              !currentOnlineStreamHasVideo,
              !isUpgradingToVideoStream,
              let item = activeOnlineItem,
              let sourceURL = URL(string: item.webpageURL) else { return }

        let resumeAt = currentTime
        isUpgradingToVideoStream = true
        videoUpgradeTask?.cancel()
        videoUpgradeTask = Task { [weak self] in
            guard let self else { return }
            var bgTaskID = self.beginOnlineResolveBackgroundTask(name: "ReEXOnlineVideoUpgrade")
            defer {
                self.isUpgradingToVideoStream = false
                self.endOnlineResolveBackgroundTask(&bgTaskID)
            }

            // Fast path (0ms if cached from audio playback): reuse InnerTube fast video/HLS stream
            if InnerTubeService.extractYouTubeVideoID(from: item.webpageURL) != nil,
               let fast = await InnerTubeService.shared.resolveFastStream(for: item.webpageURL, maxHeight: self.onlineMaxVideoHeight()),
               let videoURL = fast.hlsURL ?? fast.muxedURL {
                guard !Task.isCancelled, self.activeOnlineItem?.id == item.id, self.isStreamingOnline else { return }
                let host = videoURL.host ?? ""
                let cookies = host.isEmpty ? [] : CookieStore.httpCookies(forHost: host)
                self.mountDirectAVPlayerStream(
                    item: item,
                    url: videoURL,
                    headers: fast.headers,
                    cookies: cookies,
                    hasVideo: true,
                    stage: 0,
                    wantVideo: true,
                    resumeAt: max(self.currentTime, resumeAt)
                )
                return
            }

            if let resolved = await ReEXExtensionRegistry.shared.resolveStream(for: sourceURL, preferVideo: true) {
                guard !Task.isCancelled, self.activeOnlineItem?.id == item.id, self.isStreamingOnline else { return }
                let host = resolved.url.host ?? ""
                let cookies = !resolved.cookies.isEmpty ? resolved.cookies : (host.isEmpty ? [] : CookieStore.httpCookies(forHost: host))
                self.mountDirectAVPlayerStream(
                    item: item,
                    url: resolved.url,
                    headers: resolved.headers,
                    cookies: cookies,
                    hasVideo: true,
                    stage: 1,
                    wantVideo: true,
                    resumeAt: max(self.currentTime, resumeAt)
                )
            }
        }
    }

    /// Speculatively warms top search results for 0-second tap-to-play.
    /// Respects Power Saver mode (skipped when Power Saver is ON to save battery/network).
    func prefetchOnlineTracks(_ items: [OnlineTrackItem]) {
        guard !AppPreferences.shared.powerSaverModeEnabled else { return }
        let candidates = items.filter { InnerTubeService.extractYouTubeVideoID(from: $0.webpageURL) != nil }
        guard !candidates.isEmpty else { return }
        let topSlice = Array(candidates.prefix(3))
        let maxH = onlineMaxVideoHeight()
        Task.detached(priority: .utility) {
            await InnerTubeService.shared.prefetchStreams(for: topSlice, maxHeight: maxH)
        }
    }

    /// Always warms the next track in the active online queue so background/lock-screen
    /// auto-advance and Next Track transitions happen in ~0 seconds.
    private func prefetchUpcomingOnlineTracks() {
        prefetchTask?.cancel()
        guard !onlineQueue.isEmpty else { return }
        let countToWarm = AppPreferences.shared.powerSaverModeEnabled ? 1 : 2
        var upcoming: [OnlineTrackItem] = []
        for offset in 1...countToWarm {
            let idx = onlineIndex + offset
            if idx < onlineQueue.count {
                upcoming.append(onlineQueue[idx])
            }
        }
        guard !upcoming.isEmpty else { return }
        let wantVideo = AppPreferences.shared.streamWithVideoByDefault || showVideoSurface
        let maxH = onlineMaxVideoHeight()

        prefetchTask = Task { [weak self] in
            // Short settle delay so active track gets 100% bandwidth first
            try? await Task.sleep(nanoseconds: 800_000_000)
            guard !Task.isCancelled else { return }
            await InnerTubeService.shared.prefetchStreams(for: upcoming, maxHeight: maxH)
            guard !Task.isCancelled, let self, let nextItem = upcoming.first else { return }

            // Pre-build AVURLAsset for the immediate next track so AVPlayer mounts it instantaneously
            if let fast = await InnerTubeService.shared.cachedFastStream(for: nextItem.webpageURL, maxHeight: maxH),
               let picked = fast.playableURL(preferVideo: wantVideo) {
                guard !Task.isCancelled else { return }
                let host = picked.url.host ?? ""
                let cookies = host.isEmpty ? [] : CookieStore.httpCookies(forHost: host)
                let asset = Self.makeStreamAsset(url: picked.url, headers: fast.headers, cookies: cookies)
                let key = "\(nextItem.id)|\(wantVideo ? "v" : "a")"
                if self.prewarmedAssets.count >= 4 {
                    self.prewarmedAssets.removeAll()
                }
                self.prewarmedAssets[key] = asset
            }
        }
    }

    private static func makeStreamAsset(url: URL, headers: [String: String], cookies: [HTTPCookie]) -> AVURLAsset {
        var options: [String: Any] = [:]
        if !headers.isEmpty {
            options["AVURLAssetHTTPHeaderFieldsKey"] = headers
        }
        if !cookies.isEmpty {
            options[AVURLAssetHTTPCookiesKey] = cookies
        }
        return AVURLAsset(url: url, options: options)
    }

    func reloadCurrentStream() {
        guard isStreamingOnline, let item = activeOnlineItem else { return }
        let savedTime = currentTime
        streamingError = nil
        isLoadingStream = true
        let wantVideo = AppPreferences.shared.streamWithVideoByDefault || showVideoSurface
        startOnlineStream(
            item: item,
            wantVideo: wantVideo,
            startingStage: 1,
            resumeAt: savedTime,
            bypassCache: true
        )
    }

    func enqueueNext(_ track: MediaItem) {
        guard !queue.isEmpty else {
            play(track: track)
            return
        }
        let insertIndex = min(currentIndex + 1, queue.count)
        queue.insert(track, at: insertIndex)
    }

    func moveQueueItem(from source: IndexSet, to destination: Int) {
        let activeUID = currentTrack?.uid
        queue.move(fromOffsets: source, toOffset: destination)
        if let activeUID, let newIdx = queue.firstIndex(where: { $0.uid == activeUID }) {
            currentIndex = newIdx
        }
    }

    func removeQueueItem(at offsets: IndexSet) {
        queue.remove(atOffsets: offsets)
        if currentIndex >= queue.count {
            currentIndex = max(0, queue.count - 1)
        }
    }

    private func loadAndStartCurrentTrack() {
        guard queue.indices.contains(currentIndex) else { return }
        let track = queue[currentIndex]
        currentTrack = track
        isStreamingOnline = false
        activeOnlineItem = nil
        streamingError = nil
        showVideoSurface = track.isVideo && !AppPreferences.shared.openVideosAsJacketByDefault
        resetPlaySession()

        eqPlayer.stop()
        isUsingEQEngine = false
        stopEQProgressTimer()

        let url = track.localFileURL
        guard FileManager.default.fileExists(atPath: url.path) else {
            player.pause()
            player.replaceCurrentItem(with: nil)
            isPlaying = false
            streamingError = "ローカルファイルが見つかりません"
            refreshDynamicArtworkColor()
            return
        }

        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, options: [])
        try? AVAudioSession.sharedInstance().setActive(true)

        let effectiveGain = effectiveGainDB(for: track)
        eqPlayer.setTrackGainDB(effectiveGain, settings: EqualizerSettings.shared)

        // Route local audio through AudioEQPlayer ONLY when EQ or Spatial 5.1ch is enabled (or positive dB boost when Power Saver is OFF).
        // Hardware-offloaded native AVPlayer consumes dramatically less CPU & heat during FLAC/MP3/M4A playback.
        let allowGainEngine = !AppPreferences.shared.powerSaverModeEnabled && effectiveGain > 0.5
        if !track.isVideo && (EqualizerSettings.shared.isEnabled || SpatialAudioSettings.shared.isEnabled || allowGainEngine) {
            player.pause()
            player.replaceCurrentItem(with: nil)
            do {
                try eqPlayer.loadAndPlay(
                    url: url,
                    startAt: 0,
                    rate: playbackRate,
                    settings: EqualizerSettings.shared
                )
                isUsingEQEngine = true
                duration = eqPlayer.duration > 0 ? eqPlayer.duration : track.durationSeconds
                currentTime = 0
                isPlaying = true
                reconfigureProgressObservers()
            } catch {
                // Fallback to AVPlayer if format isn't supported by AVAudioFile
                isUsingEQEngine = false
                startAVPlayerLocal(url: url)
            }
        } else {
            startAVPlayerLocal(url: url)
        }

        if track.durationSeconds > 0 {
            duration = track.durationSeconds
        } else {
            let targetUID = track.uid
            Task { [weak self] in
                let exactDur = await LibraryMaintenanceService.preciseDuration(of: url)
                guard let self, exactDur > 0 else { return }
                if self.currentTrack?.uid == targetUID {
                    self.duration = exactDur
                    self.updateNowPlayingElapsedTime()
                }
                if abs(track.durationSeconds - exactDur) > 1.0 {
                    track.durationSeconds = exactDur
                    try? self.modelContext?.save()
                }
            }
        }

        refreshDynamicArtworkColor()
        updateNowPlayingInfo()

        loadLyrics(
            forTitle: track.title,
            artist: track.artist,
            duration: track.durationSeconds,
            cachedLRC: track.syncedLyricsLRC,
            targetTrack: track,
            searchHint: track.searchQueryHint
        )
    }

    private func startAVPlayerLocal(
        url: URL,
        resumeAt: Double = 0,
        autoPlay: Bool = true,
        isRecoveryRebuild: Bool = false
    ) {
        if !isRecoveryRebuild {
            videoDecoderRecoveryAttempts = 0
        }
        lastMountedOnlineStream = nil
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let item = AVPlayerItem(asset: asset)
        player.automaticallyWaitsToMinimizeStalling = true
        player.replaceCurrentItem(with: item)
        player.allowsExternalPlayback = true
        if let track = currentTrack {
            let db = effectiveGainDB(for: track)
            player.volume = min(max(pow(10.0, db / 20.0), 0.05), 1.0)
            if track.isVideo && SpatialAudioSettings.shared.isEnabled {
                Task { [weak self] in
                    let mix = await SpatialVideoAudioMixBuilder.buildAudioMix(for: asset)
                    guard let self, self.player.currentItem === item, SpatialAudioSettings.shared.isEnabled else { return }
                    item.audioMix = mix
                }
            }
        } else {
            player.volume = 1.0
        }
        attachEndObserver(to: item)
        observeItemVideoTracks(item)
        if resumeAt > 0.2 {
            let target = CMTime(seconds: resumeAt, preferredTimescale: 600)
            player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.player.currentItem === item else { return }
                    if autoPlay {
                        self.player.playImmediately(atRate: self.playbackRate)
                    } else {
                        self.player.pause()
                    }
                }
            }
        } else if autoPlay {
            player.playImmediately(atRate: playbackRate)
        } else {
            player.pause()
        }
        isPlaying = autoPlay
        reconfigureProgressObservers()
    }

    func effectiveGainDB(for track: MediaItem) -> Float {
        let autoGain = AppPreferences.shared.autoLoudnessNormalizationEnabled ? track.loudnessGainDB : 0.0
        return Float(min(max(track.trackGainDB + autoGain, -18.0), 18.0))
    }

    func updateCurrentTrackGain(_ db: Double) {
        guard let track = currentTrack else { return }
        track.trackGainDB = min(max(db, -12.0), 12.0)
        try? modelContext?.save()
        applyCurrentTrackGain()
    }

    func applyCurrentTrackGain() {
        guard let track = currentTrack, !isStreamingOnline else { return }
        let effectiveGain = effectiveGainDB(for: track)
        eqPlayer.setTrackGainDB(effectiveGain, settings: EqualizerSettings.shared)
        if track.isVideo {
            player.volume = min(max(pow(10.0, effectiveGain / 20.0), 0.05), 1.0)
        } else {
            let allowGainEngine = !AppPreferences.shared.powerSaverModeEnabled && effectiveGain > 0.5
            let needEQEngine = EqualizerSettings.shared.isEnabled || allowGainEngine
            if needEQEngine != isUsingEQEngine {
                handleEqualizerToggleChanged()
            } else if !isUsingEQEngine {
                player.volume = min(max(pow(10.0, effectiveGain / 20.0), 0.05), 1.0)
            }
        }
    }

    private func attachEndObserver(to item: AVPlayerItem) {
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.handleTrackDidFinish() }
        }
    }

    // MARK: - Synced Lyrics
    func loadLyrics(
        forTitle title: String,
        artist: String,
        duration: Double,
        cachedLRC: String?,
        targetTrack: MediaItem?,
        searchHint: String = ""
    ) {
        lyricsTask?.cancel()
        lyricLines = []
        rawLyricsText = ""

        guard AppPreferences.shared.lyricsEnabled else {
            isLoadingLyrics = false
            return
        }

        if let cached = cachedLRC, !cached.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            rawLyricsText = cached
            lyricLines = LyricsService.shared.parse(cached)
            isLoadingLyrics = false
            return
        }

        guard !AppPreferences.shared.offlineModeEnabled else {
            isLoadingLyrics = false
            return
        }

        isLoadingLyrics = true
        lyricsTask = Task {
            let fetched = await LyricsService.shared.fetchLyrics(title: title, artist: artist, duration: duration, searchHint: searchHint)
            guard !Task.isCancelled else { return }
            self.isLoadingLyrics = false
            if let fetched, !fetched.isEmpty {
                self.rawLyricsText = fetched
                self.lyricLines = LyricsService.shared.parse(fetched)
                if let track = targetTrack {
                    track.syncedLyricsLRC = fetched
                    try? self.modelContext?.save()
                    DataFolderService.shared.writeLyricsFile(for: track)
                }
            }
        }
    }

    func saveManualLyrics(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        rawLyricsText = trimmed
        lyricLines = trimmed.isEmpty ? [] : LyricsService.shared.parse(trimmed)
        if let track = currentTrack {
            track.syncedLyricsLRC = trimmed.isEmpty ? nil : trimmed
            try? modelContext?.save()
            if !trimmed.isEmpty {
                DataFolderService.shared.writeLyricsFile(for: track)
            }
        }
    }

    func activeLyricLineIndex() -> Int? {
        guard !lyricLines.isEmpty else { return nil }
        var activeIdx: Int? = nil
        for (idx, line) in lyricLines.enumerated() {
            guard let t = line.time else { continue }
            if t <= currentTime + 0.3 {
                activeIdx = idx
            } else {
                break
            }
        }
        return activeIdx
    }

    func refreshDynamicArtworkColor() {
        updateNowPlayingInfo()
        guard let artURL = displayArtworkURL else {
            dynamicAccentBackground = Color(hex: 0x102A3A)
            return
        }
        let targetPath = artURL.path
        Task { [weak self] in
            guard let img = await ImageThumbnailCache.shared.loadThumbnail(url: artURL, maxPixelSize: 160) else {
                await MainActor.run {
                    guard let self, self.displayArtworkURL?.path == targetPath else { return }
                    self.dynamicAccentBackground = Color(hex: 0x102A3A)
                }
                return
            }
            let color = await Task.detached(priority: .utility) {
                ArtworkColorExtractor.dominantColor(from: img)
            }.value
            await MainActor.run {
                guard let self, self.displayArtworkURL?.path == targetPath else { return }
                self.dynamicAccentBackground = color
            }
        }
    }

    func togglePlayPause() {
        if isPlaying { pause() } else { resume() }
    }

    func pause() {
        syncCurrentTimeSnapshot()
        if isUsingEQEngine {
            eqPlayer.pause()
        } else {
            player.pause()
        }
        isPlaying = false
        flushCurrentPlayHistory()
        updateNowPlayingElapsedTime()
        savePlaybackState()

        pauseIdleSleepTask?.cancel()
        pauseIdleSleepTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            guard !Task.isCancelled, let self, !self.isPlaying else { return }
            if self.isUsingEQEngine {
                self.eqPlayer.suspendEngineForIdle()
            }
        }
    }

    func resume() {
        guard hasActivePlayback else { return }
        pauseIdleSleepTask?.cancel()
        pauseIdleSleepTask = nil
        activatePlaybackAudioSession()
        SpatialAudioSettings.applyPreferredAudioIOBufferDuration()
        if isUsingEQEngine {
            eqPlayer.resume()
        } else {
            player.playImmediately(atRate: playbackRate)
        }
        isPlaying = true
        syncCurrentTimeSnapshot()
        updateNowPlayingElapsedTime()
    }

    func setPlaybackRate(_ rate: Float) {
        playbackRate = rate
        if isUsingEQEngine {
            eqPlayer.setRate(rate)
        } else if isPlaying {
            player.rate = rate
        }
        updateNowPlayingElapsedTime()
        savePlaybackState()
    }

    func skip(by seconds: Double) {
        seek(to: currentTime + seconds)
    }

    func seek(to seconds: Double) {
        let clamped = max(0, min(seconds, max(duration, 0)))
        if isUsingEQEngine {
            eqPlayer.seek(to: clamped)
        } else {
            player.seek(to: CMTime(seconds: clamped, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        }
        currentTime = clamped
        updateNowPlayingElapsedTime()
    }

    func nextTrack() {
        if isStreamingOnline {
            guard !onlineQueue.isEmpty else { return }
            if onlineIndex + 1 < onlineQueue.count {
                playOnlineItem(onlineQueue[onlineIndex + 1], in: onlineQueue)
            } else if repeatMode == .all {
                playOnlineItem(onlineQueue[0], in: onlineQueue)
            } else if AppPreferences.shared.endlessQueueEnabled && !AppPreferences.shared.offlineModeEnabled {
                autoAppendAndPlayNextOnlineTrack()
            } else {
                pause()
                seek(to: 0)
            }
            return
        }

        flushCurrentPlayHistory()
        guard !queue.isEmpty else { return }
        if currentIndex + 1 < queue.count {
            currentIndex += 1
            loadAndStartCurrentTrack()
        } else if repeatMode == .all {
            currentIndex = 0
            loadAndStartCurrentTrack()
        } else if AppPreferences.shared.endlessQueueEnabled, autoAppendNextLocalTrack() {
            currentIndex = queue.count - 1
            loadAndStartCurrentTrack()
        } else {
            pause()
            seek(to: 0)
        }
    }

    /// Auto-generates the next track based on where playback started (playlist -> same playlist, all -> whole library).
    private func autoAppendNextLocalTrack() -> Bool {
        guard let ctx = modelContext else { return false }
        let allTracks = (try? ctx.fetch(FetchDescriptor<MediaItem>())) ?? []
        guard !allTracks.isEmpty else { return false }

        var pool: [MediaItem] = []
        switch queueSourceContext {
        case .playlist(let plUID):
            let playlists = (try? ctx.fetch(FetchDescriptor<PlaylistItem>())) ?? []
            if let pl = playlists.first(where: { $0.uid == plUID }) {
                let map = Dictionary(allTracks.map { ($0.uid, $0) }, uniquingKeysWith: { first, _ in first })
                pool = pl.trackUIDs.compactMap { map[$0] }
            }
        case .folder(let fUID):
            pool = allTracks.filter { $0.folderUID == fUID }
        case .creator(let cUID):
            pool = allTracks.filter { $0.creatorUID == cUID }
        case .allLibrary, .online:
            pool = AppPreferences.shared.includeVideosInMusicShuffle
                ? allTracks
                : allTracks.filter { !$0.isVideo }
        }
        if pool.isEmpty { pool = allTracks }
        guard !pool.isEmpty else { return false }

        let currentUID = currentTrack?.uid
        let recentSet = Set(recentAutoQueuedUIDs.suffix(min(10, max(1, pool.count - 1))))
        var candidates = pool.filter { $0.uid != currentUID && !recentSet.contains($0.uid) }
        if candidates.isEmpty {
            candidates = pool.filter { $0.uid != currentUID }
        }
        if candidates.isEmpty {
            candidates = pool
        }

        let picked: MediaItem
        if isShuffleEnabled || queueSourceContext == .allLibrary {
            picked = candidates.randomElement() ?? pool[0]
        } else {
            // Sequential wrap-around inside playlist/folder/creator
            if let cur = currentUID, let idx = pool.firstIndex(where: { $0.uid == cur }) {
                picked = pool[(idx + 1) % pool.count]
            } else {
                picked = candidates.first ?? pool[0]
            }
        }

        recentAutoQueuedUIDs.append(picked.uid)
        if recentAutoQueuedUIDs.count > 25 {
            recentAutoQueuedUIDs.removeFirst(recentAutoQueuedUIDs.count - 25)
        }
        queue.append(picked)
        return true
    }

    private func autoAppendAndPlayNextOnlineTrack() {
        guard !onlineQueue.isEmpty else { return }
        if let first = onlineQueue.first {
            playOnlineItem(first, in: onlineQueue)
        }
    }

    func previousTrack() {
        if currentTime > 3.0 {
            seek(to: 0)
            return
        }
        if isStreamingOnline {
            guard !onlineQueue.isEmpty else { return }
            if onlineIndex > 0 {
                playOnlineItem(onlineQueue[onlineIndex - 1], in: onlineQueue)
            } else if repeatMode == .all {
                playOnlineItem(onlineQueue[onlineQueue.count - 1], in: onlineQueue)
            } else {
                seek(to: 0)
            }
            return
        }

        flushCurrentPlayHistory()
        guard !queue.isEmpty else { return }
        if currentIndex > 0 {
            currentIndex -= 1
            loadAndStartCurrentTrack()
        } else if repeatMode == .all {
            currentIndex = queue.count - 1
            loadAndStartCurrentTrack()
        } else {
            seek(to: 0)
        }
    }

    func toggleShuffle() {
        isShuffleEnabled.toggle()
        guard let current = currentTrack else { return }
        if isShuffleEnabled {
            var rest = queue.filter { $0.uid != current.uid }.shuffled()
            rest.insert(current, at: 0)
            queue = rest
            currentIndex = 0
        } else {
            queue = originalQueue.isEmpty ? queue : originalQueue
            currentIndex = queue.firstIndex(where: { $0.uid == current.uid }) ?? 0
        }
    }

    func cycleRepeatMode() {
        repeatMode = repeatMode.next
    }

    func toggleVideoArtworkMode() {
        guard isCurrentItemVideo else { return }
        showVideoSurface.toggle()
        handleVideoSurfaceVisibilityChanged(showVideoSurface)
    }

    func cycleCurrentTrackArtwork() {
        guard let track = currentTrack else { return }
        track.cycleArtwork()
        try? modelContext?.save()
        refreshDynamicArtworkColor()
    }

    func togglePiP() {
        guard let pip = pipController else { return }
        if pip.isPictureInPictureActive {
            pip.stopPictureInPicture()
        } else if pip.isPictureInPicturePossible {
            pip.startPictureInPicture()
        }
    }

    // MARK: - Sleep Timer
    func setSleepTimer(_ option: SleepTimerOption) {
        sleepTimer?.invalidate()
        sleepTimer = nil
        sleepTimerOption = option

        switch option {
        case .off, .endOfTrack:
            sleepRemainingSeconds = nil
        case .minutes(let mins):
            sleepRemainingSeconds = mins * 60
            sleepTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    guard let self, let rem = self.sleepRemainingSeconds else { return }
                    if rem <= 1 {
                        self.sleepTimer?.invalidate()
                        self.sleepTimer = nil
                        self.sleepTimerOption = .off
                        self.sleepRemainingSeconds = nil
                        self.pause()
                    } else {
                        self.sleepRemainingSeconds = rem - 1
                    }
                }
            }
        }
    }

    private func handleTrackDidFinish() {
        let now = Date()
        guard now.timeIntervalSince(lastFinishHandledAt) > 0.8 else { return }
        lastFinishHandledAt = now

        flushCurrentPlayHistory()
        if sleepTimerOption == .endOfTrack {
            sleepTimerOption = .off
            pause()
            return
        }
        if repeatMode == .one {
            resetPlaySession()
            seek(to: 0)
            resume()
            return
        }
        nextTrack()
    }

    private func resetPlaySession() {
        fiveSecondPlayCountTask?.cancel()
        fiveSecondPlayCountTask = nil
        activeListenSegmentStart = isPlaying ? Date() : nil
        accumulatedListenSeconds = 0
        sessionListenSeconds = 0
        hasCountedCurrentSession = false
        currentSessionHistoryUID = nil
        if isPlaying {
            scheduleFiveSecondPlayCountIfNeeded()
        }
    }

    private func startListeningAccountingSegment() {
        if activeListenSegmentStart == nil {
            activeListenSegmentStart = Date()
        }
        scheduleFiveSecondPlayCountIfNeeded()
    }

    private func scheduleFiveSecondPlayCountIfNeeded() {
        fiveSecondPlayCountTask?.cancel()
        guard isPlaying, !hasCountedCurrentSession else {
            fiveSecondPlayCountTask = nil
            return
        }
        let remaining = max(0.15, 5.05 - sessionListenSeconds)
        fiveSecondPlayCountTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000))
            guard !Task.isCancelled, let self, self.isPlaying else { return }
            self.harvestElapsedListeningTime(stopping: false)
        }
    }

    private func harvestElapsedListeningTime(stopping: Bool) {
        let now = Date()
        if let start = activeListenSegmentStart {
            let delta = now.timeIntervalSince(start)
            if delta > 0 && delta < 86_400 {
                accumulatedListenSeconds += delta
                sessionListenSeconds += delta
            }
            activeListenSegmentStart = stopping ? nil : now
        }
        if stopping {
            fiveSecondPlayCountTask?.cancel()
            fiveSecondPlayCountTask = nil
        }
        if !hasCountedCurrentSession && sessionListenSeconds >= 5.0 {
            hasCountedCurrentSession = true
            fiveSecondPlayCountTask?.cancel()
            fiveSecondPlayCountTask = nil
            commitFiveSecondPlayCount()
        }
    }

    private func commitFiveSecondPlayCount() {
        guard let ctx = modelContext else { return }

        if let track = currentTrack {
            track.playCount += 1
            track.lastPlayedAt = Date()
            track.totalListenedSeconds += accumulatedListenSeconds
            accumulatedListenSeconds = 0

            let entry = PlayHistoryEntry(
                trackUID: track.uid,
                trackTitle: track.title,
                artistName: track.artist,
                creatorUID: track.creatorUID,
                playedAt: Date(),
                listenedSeconds: sessionListenSeconds
            )
            currentSessionHistoryUID = entry.uid
            ctx.insert(entry)
            try? ctx.save()
        } else if let online = activeOnlineItem {
            let entry = PlayHistoryEntry(
                trackUID: "online-\(online.id)",
                trackTitle: online.title,
                artistName: online.artist,
                creatorUID: nil,
                playedAt: Date(),
                listenedSeconds: sessionListenSeconds
            )
            currentSessionHistoryUID = entry.uid
            accumulatedListenSeconds = 0
            ctx.insert(entry)
            try? ctx.save()
        }
    }

    private func flushCurrentPlayHistory() {
        harvestElapsedListeningTime(stopping: !isPlaying)
        guard let ctx = modelContext else {
            accumulatedListenSeconds = 0
            return
        }
        let delta = accumulatedListenSeconds
        accumulatedListenSeconds = 0
        guard delta > 0 else { return }

        if let track = currentTrack {
            track.totalListenedSeconds += delta
        }

        if let histUID = currentSessionHistoryUID {
            let descriptor = FetchDescriptor<PlayHistoryEntry>(predicate: #Predicate { $0.uid == histUID })
            if let existing = try? ctx.fetch(descriptor).first {
                existing.listenedSeconds = sessionListenSeconds
            }
        }
        try? ctx.save()
    }

    // MARK: - Lock Screen Now Playing
    private func updateNowPlayingInfo() {
        guard hasActivePlayback else { return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: displayTitle,
            MPMediaItemPropertyArtist: displayArtist,
            MPMediaItemPropertyPlaybackDuration: duration > 0 ? duration : (currentTrack?.durationSeconds ?? activeOnlineItem?.duration ?? 0),
            MPNowPlayingInfoPropertyElapsedPlaybackTime: currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? Double(playbackRate) : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: Double(playbackRate)
        ]
        if !AppPreferences.shared.hideLockScreenArtwork, let artURL = displayArtworkURL {
            if let cached = ImageThumbnailCache.shared.cachedImage(for: artURL, maxPixelSize: 512) {
                info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: cached.size) { _ in cached }
            } else {
                let targetPath = artURL.path
                Task { [weak self] in
                    guard let image = await ImageThumbnailCache.shared.loadThumbnail(url: artURL, maxPixelSize: 512) else { return }
                    guard let self,
                          !AppPreferences.shared.hideLockScreenArtwork,
                          self.displayArtworkURL?.path == targetPath else { return }
                    var updated = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
                    updated[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
                    MPNowPlayingInfoCenter.default().nowPlayingInfo = updated
                }
            }
        }
        let center = MPNowPlayingInfoCenter.default()
        center.nowPlayingInfo = info
        center.playbackState = isPlaying ? .playing : .paused
    }

    private func updateNowPlayingElapsedTime() {
        let center = MPNowPlayingInfoCenter.default()
        var info = center.nowPlayingInfo ?? [:]
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = currentTime
        info[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? Double(playbackRate) : 0.0
        if duration > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = duration
        }
        if AppPreferences.shared.hideLockScreenArtwork {
            info.removeValue(forKey: MPMediaItemPropertyArtwork)
        }
        center.nowPlayingInfo = info
        center.playbackState = isPlaying ? .playing : .paused
    }
}
