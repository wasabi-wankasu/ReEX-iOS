// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import Foundation
import AVFoundation
import SwiftUI

enum EQPreset: String, CaseIterable, Identifiable {
    case flat = "フラット"
    case bassBoost = "ベース強化"
    case vocal = "ボーカル"
    case rock = "ロック"
    case pop = "ポップ"
    case anisong = "アニソン/ボカロ"
    case trebleBoost = "高音クリア"
    case custom = "カスタム"

    var id: String { rawValue }

    /// 6 bands: 60Hz, 230Hz, 910Hz, 3.6kHz, 8kHz, 14kHz (in dB)
    var defaultGains: [Float] {
        switch self {
        case .flat:        return [0, 0, 0, 0, 0, 0]
        case .bassBoost:   return [6.5, 4.5, 0.5, 0, 1.0, 1.5]
        case .vocal:       return [-1.5, 0.5, 4.0, 5.0, 2.5, 0.5]
        case .rock:        return [4.5, 2.5, -1.0, 2.5, 4.5, 4.0]
        case .pop:         return [1.5, 3.0, 1.5, 2.0, 3.5, 2.0]
        case .anisong:     return [3.5, 1.5, 2.5, 4.5, 5.0, 3.5]
        case .trebleBoost: return [-1.0, 0, 1.0, 3.5, 5.5, 6.5]
        case .custom:      return [0, 0, 0, 0, 0, 0]
        }
    }
}

@MainActor
final class EqualizerSettings: ObservableObject {
    static let shared = EqualizerSettings()
    static let frequencies: [Float] = [60, 230, 910, 3600, 8000, 14000]
    static let frequencyLabels: [String] = ["60Hz", "230Hz", "910Hz", "3.6k", "8k", "14k"]

    private struct EQFileDTO: Codable {
        var isEnabled: Bool
        var preset: String
        var preampDB: Float
        var bandGains: [Float]
    }

    private var isBootstrapping = true

    @Published var isEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: Keys.enabled)
            persistToFile()
            onSettingsChanged?()
        }
    }

    @Published var preset: EQPreset {
        didSet {
            UserDefaults.standard.set(preset.rawValue, forKey: Keys.preset)
            persistToFile()
        }
    }

    @Published var preampDB: Float {
        didSet {
            UserDefaults.standard.set(preampDB, forKey: Keys.preamp)
            persistToFile()
            onSettingsChanged?()
        }
    }

    @Published var bandGains: [Float] {
        didSet {
            UserDefaults.standard.set(bandGains, forKey: Keys.bands)
            persistToFile()
            onSettingsChanged?()
        }
    }

    var onSettingsChanged: (() -> Void)?

    private enum Keys {
        static let enabled = "reex_eq_enabled"
        static let preset = "reex_eq_preset"
        static let preamp = "reex_eq_preamp"
        static let bands = "reex_eq_bands"
    }

    private var fileURL: URL {
        AppPathConfig.shared.fileURL(in: .reexData, fileName: "eq.json")
    }

    private init() {
        let ud = UserDefaults.standard
        let targetURL = AppPathConfig.shared.fileURL(in: .reexData, fileName: "eq.json")
        let fileDTO: EQFileDTO? = (try? Data(contentsOf: targetURL)).flatMap { try? JSONDecoder().decode(EQFileDTO.self, from: $0) }

        self.isEnabled = fileDTO?.isEnabled ?? ud.bool(forKey: Keys.enabled)
        if let raw = fileDTO?.preset ?? ud.string(forKey: Keys.preset), let parsed = EQPreset(rawValue: raw) {
            self.preset = parsed
        } else {
            self.preset = .flat
        }
        self.preampDB = fileDTO?.preampDB ?? (ud.object(forKey: Keys.preamp) as? Float ?? 0.0)
        if let fileBands = fileDTO?.bandGains, fileBands.count == 6 {
            self.bandGains = fileBands
        } else if let saved = ud.array(forKey: Keys.bands) as? [Float], saved.count == 6 {
            self.bandGains = saved
        } else if let savedD = ud.array(forKey: Keys.bands) as? [Double], savedD.count == 6 {
            self.bandGains = savedD.map { Float($0) }
        } else {
            self.bandGains = EQPreset.flat.defaultGains
        }
        self.isBootstrapping = false
        if fileDTO == nil {
            persistToFile()
        }
    }

    func persistToFile() {
        guard !isBootstrapping else { return }
        let dto = EQFileDTO(isEnabled: isEnabled, preset: preset.rawValue, preampDB: preampDB, bandGains: bandGains)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(dto) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }

    func applyPreset(_ newPreset: EQPreset) {
        preset = newPreset
        if newPreset != .custom {
            bandGains = newPreset.defaultGains
        }
    }

    func setBand(index: Int, gain: Float) {
        guard bandGains.indices.contains(index) else { return }
        bandGains[index] = min(max(gain, -12), 12)
        if preset != .custom {
            preset = .custom
        }
    }

    func reset() {
        preampDB = 0
        applyPreset(.flat)
    }
}

/// Real-time 6-band parametric Equalizer + TimePitch audio playback engine for local audio files
/// (.flac, .mp3, .m4a, .wav, .aac) using native AVAudioEngine + AVAudioUnitEQ.
@MainActor
final class AudioEQPlayer {
    private let engine = AVAudioEngine()
    private let playerNode = AVAudioPlayerNode()
    private let timePitch = AVAudioUnitTimePitch()
    private let eqNode = AVAudioUnitEQ(numberOfBands: 6)
    private var spatialUnit: AVAudioUnit?
    private var isSpatialAttached = false

    private var audioFile: AVAudioFile?
    private var sampleRate: Double = 44100
    private var totalFrames: AVAudioFramePosition = 0
    private var startFrameOffset: AVAudioFramePosition = 0
    private var scheduleToken: UUID = UUID()
    private var isEngineConfigured = false
    private var extraTrackGainDB: Float = 0
    private var configChangeObserver: NSObjectProtocol?

    var isPlaying: Bool { playerNode.isPlaying }
    var duration: Double {
        guard sampleRate > 0 else { return 0 }
        return Double(totalFrames) / sampleRate
    }

    var currentTime: Double {
        guard sampleRate > 0 else { return 0 }
        if playerNode.isPlaying,
           let nodeTime = playerNode.lastRenderTime,
           let playerTime = playerNode.playerTime(forNodeTime: nodeTime) {
            let curFrame = startFrameOffset + playerTime.sampleTime
            return max(0, min(Double(curFrame) / sampleRate, duration))
        }
        return max(0, min(Double(startFrameOffset) / sampleRate, duration))
    }

    var onEnded: (() -> Void)?

    init() {
        Spatial51AUAudioUnit.registerIfNeeded()
        configureEQBands()
        AVAudioUnit.instantiate(with: Spatial51AUAudioUnit.componentDescription, options: []) { [weak self] unit, _ in
            Task { @MainActor in
                guard let self, let unit else { return }
                self.spatialUnit = unit
            }
        }
        configChangeObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.recoverFromConfigurationChange()
            }
        }
    }

    private func recoverFromConfigurationChange() {
        guard audioFile != nil else { return }
        let wasPlaying = playerNode.isPlaying
        let savedTime = currentTime
        if !engine.isRunning {
            engine.prepare()
            do {
                try engine.start()
            } catch {
                return
            }
        }
        if wasPlaying && engine.isRunning {
            scheduleFrom(seconds: savedTime, autoPlay: true)
        }
    }

    private func configureEQBands() {
        let freqs = EqualizerSettings.frequencies
        for (i, freq) in freqs.enumerated() {
            let band = eqNode.bands[i]
            band.filterType = (i == 0) ? .lowShelf : ((i == freqs.count - 1) ? .highShelf : .parametric)
            band.frequency = freq
            band.bandwidth = 1.0
            band.gain = 0
            band.bypass = false
        }
    }

    func setTrackGainDB(_ db: Float, settings: EqualizerSettings) {
        extraTrackGainDB = min(max(db, -18), 18)
        applySettings(settings)
    }

    func applySettings(_ settings: EqualizerSettings) {
        let hasEQ = settings.isEnabled
        let hasTrackGain = abs(extraTrackGainDB) > 0.05
        eqNode.bypass = !(hasEQ || hasTrackGain)
        eqNode.globalGain = min(max((hasEQ ? settings.preampDB : 0) + extraTrackGainDB, -24), 24)
        for i in 0..<min(eqNode.bands.count, settings.bandGains.count) {
            eqNode.bands[i].gain = hasEQ ? settings.bandGains[i] : 0
        }
    }

    func setRate(_ rate: Float) {
        let clamped = max(0.5, min(rate, 2.0))
        timePitch.rate = clamped
        timePitch.bypass = abs(clamped - 1.0) < 0.01
    }

    func loadAndPlay(url: URL, startAt: Double = 0, rate: Float = 1.0, settings: EqualizerSettings) throws {
        // Validate file before mutating AVAudioEngine graph so unsupported files fall back cleanly to AVPlayer
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        guard file.length > 0,
              format.sampleRate > 0,
              format.channelCount >= 1 && format.channelCount <= 2 else {
            throw NSError(
                domain: "AudioEQPlayer",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "Unsupported audio format for AVAudioEngine"]
            )
        }

        // Fully stop & reset engine before disconnecting/reconnecting nodes (prevents ObjC NSException crashes!)
        stop()

        self.audioFile = file
        self.sampleRate = format.sampleRate
        self.totalFrames = file.length

        if !isEngineConfigured {
            engine.attach(playerNode)
            engine.attach(timePitch)
            engine.attach(eqNode)
            isEngineConfigured = true
        } else {
            engine.disconnectNodeOutput(playerNode)
            engine.disconnectNodeOutput(timePitch)
            engine.disconnectNodeOutput(eqNode)
            if let sp = spatialUnit, isSpatialAttached {
                engine.disconnectNodeOutput(sp)
            }
        }

        // Connect playerNode -> timePitch -> eqNode -> (optional spatialUnit) -> mainMixerNode
        engine.connect(playerNode, to: timePitch, format: format)
        engine.connect(timePitch, to: eqNode, format: format)
        if let sp = spatialUnit {
            if !isSpatialAttached {
                engine.attach(sp)
                isSpatialAttached = true
            }
            let stereoFormat = AVAudioFormat(standardFormatWithSampleRate: format.sampleRate, channels: 2)
            engine.connect(eqNode, to: sp, format: stereoFormat)
            engine.connect(sp, to: engine.mainMixerNode, format: nil)
        } else {
            engine.connect(eqNode, to: engine.mainMixerNode, format: nil)
        }

        setRate(rate)
        applySettings(settings)

        engine.prepare()
        try engine.start()

        guard engine.isRunning else {
            stop()
            throw NSError(
                domain: "AudioEQPlayer",
                code: -2,
                userInfo: [NSLocalizedDescriptionKey: "AVAudioEngine failed to enter running state"]
            )
        }

        scheduleFrom(seconds: startAt, autoPlay: true)
    }

    private var isIdleSuspended = false

    func pause() {
        if playerNode.isPlaying {
            let cur = currentTime
            startFrameOffset = AVAudioFramePosition(cur * sampleRate)
            playerNode.pause()
        }
        if engine.isRunning {
            engine.pause()
        }
    }

    /// Fully stops CoreAudio rendering after a pause timeout (e.g. 10s) to eliminate standby battery/heat
    /// while preserving `audioFile` and `startFrameOffset` for instant resume (including from lock screen).
    func suspendEngineForIdle() {
        guard audioFile != nil, !playerNode.isPlaying else { return }
        scheduleToken = UUID()
        if isEngineConfigured {
            playerNode.stop()
        }
        if engine.isRunning {
            engine.stop()
        }
        isIdleSuspended = true
    }

    func resume() {
        guard audioFile != nil else { return }
        SpatialAudioSettings.applyPreferredAudioIOBufferDuration()
        if isIdleSuspended {
            isIdleSuspended = false
            let resumeSec = sampleRate > 0 ? Double(startFrameOffset) / sampleRate : 0
            scheduleFrom(seconds: resumeSec, autoPlay: true)
            return
        }
        if !engine.isRunning {
            engine.prepare()
            do {
                try engine.start()
            } catch {
                return
            }
        }
        guard engine.isRunning else { return }
        if !playerNode.isPlaying {
            playerNode.play()
        }
    }

    func seek(to seconds: Double) {
        guard audioFile != nil else { return }
        let wasPlaying = playerNode.isPlaying
        isIdleSuspended = false
        scheduleFrom(seconds: seconds, autoPlay: wasPlaying)
    }

    func stop() {
        scheduleToken = UUID()
        if isEngineConfigured {
            playerNode.stop()
        }
        if engine.isRunning {
            engine.stop()
        }
        engine.reset()
        audioFile = nil
        totalFrames = 0
        startFrameOffset = 0
    }

    private func scheduleFrom(seconds: Double, autoPlay: Bool) {
        guard let file = audioFile, sampleRate > 0, totalFrames > 0 else { return }
        let token = UUID()
        scheduleToken = token

        playerNode.stop()
        let clampedSec = max(0, min(seconds, max(duration - 0.05, 0)))
        let startFrame = min(max(0, AVAudioFramePosition(clampedSec * sampleRate)), max(0, totalFrames - 1))
        let remainingInt64 = max(0, totalFrames - startFrame)
        guard remainingInt64 > 0 else {
            scheduleToken = UUID()
            onEnded?()
            return
        }
        let remaining = AVAudioFrameCount(min(remainingInt64, Int64(UInt32.max)))

        startFrameOffset = startFrame
        playerNode.scheduleSegment(
            file,
            startingFrame: startFrame,
            frameCount: remaining,
            at: nil,
            completionCallbackType: .dataPlayedBack
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.scheduleToken == token else { return }
                self.scheduleToken = UUID()
                self.onEnded?()
            }
        }

        if autoPlay {
            if !engine.isRunning {
                engine.prepare()
                do {
                    try engine.start()
                } catch {
                    return
                }
            }
            guard engine.isRunning else { return }
            playerNode.play()
        }
    }
}
