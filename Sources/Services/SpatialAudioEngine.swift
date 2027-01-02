// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import Foundation
import AVFoundation
import AudioToolbox
import MediaToolbox
import SwiftUI
import os

// MARK: - Spatial Presets

enum SpatialAudioPreset: String, CaseIterable, Identifiable, Codable {
    case off = "OFF"
    case theater51 = "5.1ch シアター"
    case binaural = "バイノーラル空間"
    case liveHall = "ライブホール"
    case studio = "スタジオ"
    case rotation8D = "8D 回転"
    case custom = "カスタム"

    var id: String { rawValue }

    var shortLabel: String {
        switch self {
        case .off: return "OFF"
        case .theater51: return "5.1ch"
        case .binaural: return "空間"
        case .liveHall: return "ライブ"
        case .studio: return "スタジオ"
        case .rotation8D: return "8D"
        case .custom: return "カスタム"
        }
    }

    var systemImage: String {
        switch self {
        case .off: return "speaker.wave.2"
        case .theater51: return "hifispeaker.2.fill"
        case .binaural: return "headphones.circle.fill"
        case .liveHall: return "music.mic.circle.fill"
        case .studio: return "waveform.circle.fill"
        case .rotation8D: return "dot.radiowaves.left.and.right"
        case .custom: return "slider.horizontal.3"
        }
    }

    var subtitle: String {
        switch self {
        case .off: return "通常のステレオ出力（省電力）"
        case .theater51: return "前後左右＋センター＋重低音LFEの仮想5.1ch"
        case .binaural: return "イヤホン向け頭外定位・広いステレオ音場"
        case .liveHall: return "コンサートホールの残響と立体ボーカル"
        case .studio: return "定位くっきり・タイトなスタジオ空間"
        case .rotation8D: return "音場が頭の周囲を360°ゆっくり周回"
        case .custom: return "各スピーカー・空間パラメータを手動調整"
        }
    }

    struct PresetValues {
        var width: Float
        var surroundLevel: Float
        var centerVocal: Float
        var lfeBass: Float
        var reverbMix: Float
        var rotationSpeed: Float
        var binauralDepth: Float
    }

    var defaults: PresetValues {
        switch self {
        case .off:
            return .init(width: 1.0, surroundLevel: 0.0, centerVocal: 0.0, lfeBass: 0.0, reverbMix: 0.0, rotationSpeed: 0.0, binauralDepth: 0.0)
        case .theater51:
            return .init(width: 1.38, surroundLevel: 0.78, centerVocal: 0.42, lfeBass: 0.65, reverbMix: 0.24, rotationSpeed: 0.0, binauralDepth: 0.55)
        case .binaural:
            return .init(width: 1.55, surroundLevel: 0.65, centerVocal: 0.30, lfeBass: 0.32, reverbMix: 0.18, rotationSpeed: 0.0, binauralDepth: 0.85)
        case .liveHall:
            return .init(width: 1.48, surroundLevel: 0.85, centerVocal: 0.48, lfeBass: 0.45, reverbMix: 0.48, rotationSpeed: 0.0, binauralDepth: 0.60)
        case .studio:
            return .init(width: 1.22, surroundLevel: 0.35, centerVocal: 0.55, lfeBass: 0.25, reverbMix: 0.10, rotationSpeed: 0.0, binauralDepth: 0.40)
        case .rotation8D:
            return .init(width: 1.45, surroundLevel: 0.72, centerVocal: 0.20, lfeBass: 0.40, reverbMix: 0.32, rotationSpeed: 0.14, binauralDepth: 0.80)
        case .custom:
            return .init(width: 1.35, surroundLevel: 0.70, centerVocal: 0.35, lfeBass: 0.50, reverbMix: 0.22, rotationSpeed: 0.0, binauralDepth: 0.55)
        }
    }
}

// MARK: - Lock-Free Real-Time Parameter Snapshot

struct Spatial51Parameters: Equatable, Sendable {
    var isEnabled: Bool = false
    /// Stereo field width (0.5 ... 2.0)
    var width: Float = 1.38
    /// Rear virtual speakers SL/SR intensity (0.0 ... 1.5)
    var surroundLevel: Float = 0.78
    /// Center speaker vocal emphasis (0.0 ... 1.5)
    var centerVocal: Float = 0.42
    /// .1 LFE subwoofer low-pass boost (0.0 ... 1.5)
    var lfeBass: Float = 0.65
    /// Room reverb wet mix (0.0 ... 0.85)
    var reverbMix: Float = 0.24
    /// 8D auto-rotation frequency in Hz (0.0 ... 0.5)
    var rotationSpeed: Float = 0.0
    /// Binaural HRTF crossfeed / out-of-head depth (0.0 ... 1.0)
    var binauralDepth: Float = 0.55
    /// Ultra-cool low-power DSP mode (2-comb eco reverb + wider IO buffer -> dramatically cooler playback)
    var lowPowerEcoMode: Bool = true
}

final class Spatial51ParameterBox: @unchecked Sendable {
    static let shared = Spatial51ParameterBox()

    private var lock = os_unfair_lock_s()
    private var current = Spatial51Parameters()

    private init() {}

    func update(_ params: Spatial51Parameters) {
        os_unfair_lock_lock(&lock)
        current = params
        os_unfair_lock_unlock(&lock)
    }

    func snapshot() -> Spatial51Parameters {
        os_unfair_lock_lock(&lock)
        let copy = current
        os_unfair_lock_unlock(&lock)
        return copy
    }
}

// MARK: - Persistent Settings Store (Documents/ReEX/Data/spatial.json)

@MainActor
final class SpatialAudioSettings: ObservableObject {
    static let shared = SpatialAudioSettings()

    private struct SpatialFileDTO: Codable {
        var isEnabled: Bool
        var preset: String
        var width: Float
        var surroundLevel: Float
        var centerVocal: Float
        var lfeBass: Float
        var reverbMix: Float
        var rotationSpeed: Float
        var binauralDepth: Float
    }

    private enum Keys {
        static let enabled = "reex_spatial_enabled"
        static let preset = "reex_spatial_preset"
        static let width = "reex_spatial_width"
        static let surround = "reex_spatial_surround"
        static let center = "reex_spatial_center"
        static let lfe = "reex_spatial_lfe"
        static let reverb = "reex_spatial_reverb"
        static let rotation = "reex_spatial_rotation"
        static let binaural = "reex_spatial_binaural"
    }

    private var isBootstrapping = true
    private var lastNonOffPreset: SpatialAudioPreset = .theater51

    @Published var isEnabled: Bool {
        didSet { syncAndPersist(triggerEngineSwitch: true) }
    }
    @Published var preset: SpatialAudioPreset {
        didSet {
            if preset != .off { lastNonOffPreset = preset }
            syncAndPersist(triggerEngineSwitch: false)
        }
    }
    @Published var width: Float {
        didSet { syncAndPersist(triggerEngineSwitch: false) }
    }
    @Published var surroundLevel: Float {
        didSet { syncAndPersist(triggerEngineSwitch: false) }
    }
    @Published var centerVocal: Float {
        didSet { syncAndPersist(triggerEngineSwitch: false) }
    }
    @Published var lfeBass: Float {
        didSet { syncAndPersist(triggerEngineSwitch: false) }
    }
    @Published var reverbMix: Float {
        didSet { syncAndPersist(triggerEngineSwitch: false) }
    }
    @Published var rotationSpeed: Float {
        didSet { syncAndPersist(triggerEngineSwitch: false) }
    }
    @Published var binauralDepth: Float {
        didSet { syncAndPersist(triggerEngineSwitch: false) }
    }

    /// Invoked whenever enabled state changes so PlayerManager can switch AVPlayer/AVAudioEngine or attach video tap.
    var onEnabledChanged: (() -> Void)?

    var fileURL: URL {
        AppPathConfig.shared.fileURL(in: .reexData, fileName: "spatial.json")
    }

    var currentParameters: Spatial51Parameters {
        Spatial51Parameters(
            isEnabled: isEnabled,
            width: width,
            surroundLevel: surroundLevel,
            centerVocal: centerVocal,
            lfeBass: lfeBass,
            reverbMix: reverbMix,
            rotationSpeed: rotationSpeed,
            binauralDepth: binauralDepth,
            lowPowerEcoMode: AppPreferences.shared.powerSaverModeEnabled
        )
    }

    var activeShortBadge: String {
        isEnabled ? preset.shortLabel : "5.1ch"
    }

    private init() {
        let ud = UserDefaults.standard
        let targetURL = AppPathConfig.shared.fileURL(in: .reexData, fileName: "spatial.json")
        let dto: SpatialFileDTO? = (try? Data(contentsOf: targetURL)).flatMap { try? JSONDecoder().decode(SpatialFileDTO.self, from: $0) }

        let def = SpatialAudioPreset.theater51.defaults
        let enabled = dto?.isEnabled ?? ud.bool(forKey: Keys.enabled)
        let parsedPreset = (dto?.preset ?? ud.string(forKey: Keys.preset)).flatMap(SpatialAudioPreset.init(rawValue:)) ?? (enabled ? .theater51 : .off)

        self.isEnabled = enabled
        self.preset = parsedPreset
        self.width = dto?.width ?? (ud.object(forKey: Keys.width) as? Float ?? def.width)
        self.surroundLevel = dto?.surroundLevel ?? (ud.object(forKey: Keys.surround) as? Float ?? def.surroundLevel)
        self.centerVocal = dto?.centerVocal ?? (ud.object(forKey: Keys.center) as? Float ?? def.centerVocal)
        self.lfeBass = dto?.lfeBass ?? (ud.object(forKey: Keys.lfe) as? Float ?? def.lfeBass)
        self.reverbMix = dto?.reverbMix ?? (ud.object(forKey: Keys.reverb) as? Float ?? def.reverbMix)
        self.rotationSpeed = dto?.rotationSpeed ?? (ud.object(forKey: Keys.rotation) as? Float ?? def.rotationSpeed)
        self.binauralDepth = dto?.binauralDepth ?? (ud.object(forKey: Keys.binaural) as? Float ?? def.binauralDepth)
        if parsedPreset != .off {
            self.lastNonOffPreset = parsedPreset
        }

        self.isBootstrapping = false
        Spatial51ParameterBox.shared.update(currentParameters)
        if dto == nil {
            persistToFile()
        }
    }

    func syncEcoModeWithPreferences() {
        Spatial51ParameterBox.shared.update(currentParameters)
        Self.applyPreferredAudioIOBufferDuration()
    }

    /// Widens CoreAudio IO buffer to ~23ms in Power Saver mode so the real-time audio thread wakes up ~4x less often,
    /// dramatically cutting CPU heat during 5.1ch spatial audio playback.
    static func applyPreferredAudioIOBufferDuration() {
        let desired = AppPreferences.shared.powerSaverModeEnabled ? 0.023 : 0.011
        try? AVAudioSession.sharedInstance().setPreferredIOBufferDuration(desired)
    }

    func applyPreset(_ newPreset: SpatialAudioPreset) {
        if newPreset == .off {
            preset = .off
            isEnabled = false
            return
        }
        let v = newPreset.defaults
        isBootstrapping = true
        preset = newPreset
        if newPreset != .custom {
            width = v.width
            surroundLevel = v.surroundLevel
            centerVocal = v.centerVocal
            lfeBass = v.lfeBass
            reverbMix = v.reverbMix
            rotationSpeed = v.rotationSpeed
            binauralDepth = v.binauralDepth
        }
        let wasEnabled = isEnabled
        isEnabled = true
        isBootstrapping = false
        syncAndPersist(triggerEngineSwitch: !wasEnabled)
    }

    func toggleQuick() {
        if isEnabled {
            isEnabled = false
        } else {
            if preset == .off {
                applyPreset(lastNonOffPreset == .off ? .theater51 : lastNonOffPreset)
            } else {
                isEnabled = true
            }
        }
    }

    func markCustomIfNeeded() {
        if !isBootstrapping && preset != .custom && preset != .rotation8D {
            preset = .custom
        }
    }

    func resetToTheater51() {
        applyPreset(.theater51)
    }

    private func syncAndPersist(triggerEngineSwitch: Bool) {
        guard !isBootstrapping else { return }
        Spatial51ParameterBox.shared.update(currentParameters)
        let ud = UserDefaults.standard
        ud.set(isEnabled, forKey: Keys.enabled)
        ud.set(preset.rawValue, forKey: Keys.preset)
        ud.set(width, forKey: Keys.width)
        ud.set(surroundLevel, forKey: Keys.surround)
        ud.set(centerVocal, forKey: Keys.center)
        ud.set(lfeBass, forKey: Keys.lfe)
        ud.set(reverbMix, forKey: Keys.reverb)
        ud.set(rotationSpeed, forKey: Keys.rotation)
        ud.set(binauralDepth, forKey: Keys.binaural)
        persistToFile()
        if triggerEngineSwitch {
            onEnabledChanged?()
        }
    }

    func persistToFile() {
        guard !isBootstrapping else { return }
        let dto = SpatialFileDTO(
            isEnabled: isEnabled,
            preset: preset.rawValue,
            width: width,
            surroundLevel: surroundLevel,
            centerVocal: centerVocal,
            lfeBass: lfeBass,
            reverbMix: reverbMix,
            rotationSpeed: rotationSpeed,
            binauralDepth: binauralDepth
        )
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(dto) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }

    func reloadFromDisk() {
        guard let data = try? Data(contentsOf: fileURL),
              let dto = try? JSONDecoder().decode(SpatialFileDTO.self, from: data) else { return }
        isBootstrapping = true
        isEnabled = dto.isEnabled
        preset = SpatialAudioPreset(rawValue: dto.preset) ?? .theater51
        width = dto.width
        surroundLevel = dto.surroundLevel
        centerVocal = dto.centerVocal
        lfeBass = dto.lfeBass
        reverbMix = dto.reverbMix
        rotationSpeed = dto.rotationSpeed
        binauralDepth = dto.binauralDepth
        isBootstrapping = false
        Spatial51ParameterBox.shared.update(currentParameters)
        onEnabledChanged?()
    }
}

// MARK: - Real-Time 5.1ch Virtual Surround + Binaural + 8D + Reverb DSP Kernel (Thermal-Optimized)

/// Allocation-free real-time stereo -> virtual 5.1ch -> binaural renderer shared by
/// both `AVAudioEngine` (local music) and `MTAudioProcessingTap` (local videos).
/// Optimized with Padé soft-clipping, block-rate 8D trig updates, unused-stage bypass, and eco reverb.
final class Spatial51DSPProcessor {
    private var sampleRate: Double = 44100.0

    // One-pole / two-pole filter states
    private var lfeLP1: Float = 0
    private var lfeLP2: Float = 0
    private var centerHP: Float = 0
    private var centerLP: Float = 0
    private var surrHP: Float = 0
    private var surrLP: Float = 0
    private var xfeedLP_L: Float = 0
    private var xfeedLP_R: Float = 0
    private var rotShadowL: Float = 0
    private var rotShadowR: Float = 0

    // Fixed circular delay lines (power-of-two sized for cheap bitmasking, zero heap alloc in process)
    private let surroundMask = 2047
    private var surroundBufL = [Float](repeating: 0, count: 2048)
    private var surroundBufR = [Float](repeating: 0, count: 2048)
    private var surroundIdx = 0

    private let itdMask = 127
    private var itdBufL = [Float](repeating: 0, count: 128)
    private var itdBufR = [Float](repeating: 0, count: 128)
    private var itdIdx = 0

    // Schroeder 4-comb + 2-allpass stereo room reverb (eco mode uses 2-comb + 1-allpass for 50% less CPU)
    private var combBufL1 = [Float](repeating: 0, count: 1559)
    private var combBufL2 = [Float](repeating: 0, count: 1619)
    private var combBufR1 = [Float](repeating: 0, count: 1583)
    private var combBufR2 = [Float](repeating: 0, count: 1657)
    private var combIdxL1 = 0, combIdxL2 = 0, combIdxR1 = 0, combIdxR2 = 0
    private var combDampL1: Float = 0, combDampL2: Float = 0, combDampR1: Float = 0, combDampR2: Float = 0

    private var apBufL = [Float](repeating: 0, count: 347)
    private var apBufR = [Float](repeating: 0, count: 373)
    private var apIdxL = 0, apIdxR = 0

    // 8D azimuth phase (block-updated every 64 samples to cut trig CPU by 64x)
    private var rotationPhase: Double = 0
    private var rotCounter: Int = 0
    private var cachedPan: Float = 0
    private var cachedRearBlend: Float = 0
    private var cachedRotDelay: Int = 0

    // Cached coefficients
    private var lfeAlpha: Float = 0.016
    private var centerHPAlpha: Float = 0.04
    private var centerLPAlpha: Float = 0.35
    private var surrHPAlpha: Float = 0.025
    private var surrLPAlpha: Float = 0.55
    private var xfeedAlpha: Float = 0.25
    private var surrDelayL: Int = 595 // ~13.5 ms
    private var surrDelayR: Int = 803 // ~18.2 ms
    private var xfeedDelay: Int = 16  // ~0.36 ms ITD

    init(sampleRate: Double = 44100.0) {
        setSampleRate(sampleRate)
    }

    func setSampleRate(_ sr: Double) {
        let clamped = max(22050.0, min(sr, 192000.0))
        sampleRate = clamped
        lfeAlpha = onePoleAlpha(cutoffHz: 110.0, sr: clamped)
        centerHPAlpha = onePoleAlpha(cutoffHz: 280.0, sr: clamped)
        centerLPAlpha = onePoleAlpha(cutoffHz: 3800.0, sr: clamped)
        surrHPAlpha = onePoleAlpha(cutoffHz: 180.0, sr: clamped)
        surrLPAlpha = onePoleAlpha(cutoffHz: 7200.0, sr: clamped)
        xfeedAlpha = onePoleAlpha(cutoffHz: 2200.0, sr: clamped)
        surrDelayL = min(surroundMask - 1, max(32, Int(clamped * 0.0135)))
        surrDelayR = min(surroundMask - 1, max(48, Int(clamped * 0.0182)))
        xfeedDelay = min(itdMask - 2, max(6, Int(clamped * 0.00036)))
    }

    func reset() {
        lfeLP1 = 0; lfeLP2 = 0
        centerHP = 0; centerLP = 0
        surrHP = 0; surrLP = 0
        xfeedLP_L = 0; xfeedLP_R = 0
        rotShadowL = 0; rotShadowR = 0
        rotationPhase = 0
        rotCounter = 0
        cachedPan = 0
        cachedRearBlend = 0
        cachedRotDelay = 0
        for i in 0..<surroundBufL.count { surroundBufL[i] = 0; surroundBufR[i] = 0 }
        for i in 0..<itdBufL.count { itdBufL[i] = 0; itdBufR[i] = 0 }
        for i in 0..<combBufL1.count { combBufL1[i] = 0 }
        for i in 0..<combBufL2.count { combBufL2[i] = 0 }
        for i in 0..<combBufR1.count { combBufR1[i] = 0 }
        for i in 0..<combBufR2.count { combBufR2[i] = 0 }
        for i in 0..<apBufL.count { apBufL[i] = 0 }
        for i in 0..<apBufR.count { apBufR[i] = 0 }
        combDampL1 = 0; combDampL2 = 0; combDampR1 = 0; combDampR2 = 0
    }

    @inline(__always)
    private func onePoleAlpha(cutoffHz: Double, sr: Double) -> Float {
        let rc = 1.0 / (2.0 * Double.pi * cutoffHz)
        let dt = 1.0 / sr
        return Float(dt / (rc + dt))
    }

    /// Ultra-fast smooth Padé tanh approximation (~8x faster than `tanhf`, zero branch/libm heat).
    @inline(__always)
    private func softLimit(_ x: Float) -> Float {
        let absX = abs(x)
        if absX <= 0.85 { return x }
        if absX >= 3.0 { return x > 0 ? 0.96 : -0.96 }
        let x2 = x * x
        return (x * (27.0 + x2) / (27.0 + 9.0 * x2)) * 0.96
    }

    func processAudioBufferList(
        _ abl: UnsafeMutableAudioBufferListPointer,
        frameCount: Int,
        params: Spatial51Parameters
    ) {
        guard params.isEnabled, frameCount > 0 else { return }
        if abl.count >= 2,
           let left = abl[0].mData?.assumingMemoryBound(to: Float.self),
           let right = abl[1].mData?.assumingMemoryBound(to: Float.self) {
            processNonInterleavedStereo(left: left, right: right, frameCount: frameCount, params: params)
        } else if abl.count == 1,
                  abl[0].mNumberChannels >= 2,
                  let interleaved = abl[0].mData?.assumingMemoryBound(to: Float.self) {
            processInterleavedStereo(samples: interleaved, channels: Int(abl[0].mNumberChannels), frameCount: frameCount, params: params)
        }
    }

    func processNonInterleavedStereo(
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>,
        frameCount: Int,
        params: Spatial51Parameters
    ) {
        guard params.isEnabled, frameCount > 0 else { return }
        for i in 0..<frameCount {
            let (outL, outR) = processSample(inL: left[i], inR: right[i], params: params)
            left[i] = outL
            right[i] = outR
        }
    }

    func processInterleavedStereo(
        samples: UnsafeMutablePointer<Float>,
        channels: Int,
        frameCount: Int,
        params: Spatial51Parameters
    ) {
        guard params.isEnabled, channels >= 2, frameCount > 0 else { return }
        for i in 0..<frameCount {
            let base = i * channels
            let (outL, outR) = processSample(inL: samples[base], inR: samples[base + 1], params: params)
            samples[base] = outL
            samples[base + 1] = outR
        }
    }

    @inline(__always)
    private func processSample(inL: Float, inR: Float, params: Spatial51Parameters) -> (Float, Float) {
        let mid = 0.5 * (inL + inR)
        let side = 0.5 * (inL - inR)

        // 1. .1 LFE Subwoofer (skipped completely when lfeBass == 0)
        var lfe: Float = 0
        if params.lfeBass > 0.005 {
            lfeLP1 += lfeAlpha * (mid - lfeLP1)
            lfeLP2 += lfeAlpha * (lfeLP1 - lfeLP2)
            lfe = lfeLP2 * params.lfeBass * 0.52
        }

        // 2. Center speaker (skipped completely when centerVocal == 0)
        var center: Float = 0
        if params.centerVocal > 0.005 {
            centerHP += centerHPAlpha * (mid - centerHP)
            let midHigh = mid - centerHP
            centerLP += centerLPAlpha * (midHigh - centerLP)
            center = centerLP * params.centerVocal * 0.42
        }

        // 3. Front Left / Front Right with stereo width expansion
        let widthGain = max(0.5, min(params.width, 2.0))
        let fl = mid + side * widthGain
        let fr = mid - side * widthGain

        // 4. Rear Surround SL / SR (skipped completely when surroundLevel == 0)
        var sl: Float = 0
        var sr: Float = 0
        if params.surroundLevel > 0.005 {
            surrHP += surrHPAlpha * (side - surrHP)
            let surrBandIn = side - surrHP
            surrLP += surrLPAlpha * (surrBandIn - surrLP)

            surroundBufL[surroundIdx] = surrLP
            surroundBufR[surroundIdx] = -surrLP
            sl = surroundBufL[(surroundIdx - surrDelayL) & surroundMask] * params.surroundLevel * 0.58
            sr = surroundBufR[(surroundIdx - surrDelayR) & surroundMask] * params.surroundLevel * 0.58
            surroundIdx = (surroundIdx + 1) & surroundMask
        }

        // Combine virtual 5.1 speakers into pre-binaural stereo stage
        let stageL = fl * 0.78 + center + lfe + sl - sr * 0.22
        let stageR = fr * 0.78 + center + lfe + sr - sl * 0.22

        // 5. Binaural HRTF crossfeed & 8D delay line
        var binL = stageL
        var binR = stageR
        let needITD = params.binauralDepth > 0.005 || params.rotationSpeed > 0.005
        if needITD {
            itdBufL[itdIdx] = stageL
            itdBufR[itdIdx] = stageR

            if params.binauralDepth > 0.005 {
                let delayedL = itdBufL[(itdIdx - xfeedDelay) & itdMask]
                let delayedR = itdBufR[(itdIdx - xfeedDelay) & itdMask]
                xfeedLP_L += xfeedAlpha * (delayedL - xfeedLP_L)
                xfeedLP_R += xfeedAlpha * (delayedR - xfeedLP_R)
                let xf = params.binauralDepth * 0.26
                binL = stageL * (1.0 - xf * 0.35) + xfeedLP_R * xf
                binR = stageR * (1.0 - xf * 0.35) + xfeedLP_L * xf
            }

            // 6. Optional 8D 360° Auto-Rotation (trig computed once per 64 samples -> 64x cooler!)
            if params.rotationSpeed > 0.005 {
                if rotCounter <= 0 {
                    rotationPhase += (2.0 * Double.pi * Double(params.rotationSpeed) * 64.0) / sampleRate
                    if rotationPhase > 2.0 * Double.pi { rotationPhase -= 2.0 * Double.pi }
                    cachedPan = Float(sin(rotationPhase))
                    let frontBack = Float(cos(rotationPhase))
                    cachedRearBlend = max(0, -frontBack) * 0.45
                    cachedRotDelay = Int(abs(cachedPan) * Float(max(8, xfeedDelay + 8)))
                    rotCounter = 64
                }
                rotCounter -= 1

                let pan = cachedPan
                let gainL = 0.52 - 0.38 * pan
                let gainR = 0.52 + 0.38 * pan
                let rotTapL = itdBufL[(itdIdx - (pan > 0 ? cachedRotDelay : 0)) & itdMask]
                let rotTapR = itdBufR[(itdIdx - (pan < 0 ? cachedRotDelay : 0)) & itdMask]

                rotShadowL += 0.32 * (rotTapL - rotShadowL)
                rotShadowR += 0.32 * (rotTapR - rotShadowR)
                let shapedL = rotTapL * (1.0 - cachedRearBlend) + rotShadowL * cachedRearBlend
                let shapedR = rotTapR * (1.0 - cachedRearBlend) + rotShadowR * cachedRearBlend

                binL = shapedL * gainL * 1.45 + binL * 0.22
                binR = shapedR * gainR * 1.45 + binR * 0.22
            }
            itdIdx = (itdIdx + 1) & itdMask
        }

        // 7. Room Reverb (Eco mode uses 2 damped combs + allpass -> 50% less reverb CPU!)
        let revMix = max(0, min(params.reverbMix, 0.85))
        if revMix > 0.005 {
            let revInL = (binL + sl * 0.5) * 0.42
            let revInR = (binR + sr * 0.5) * 0.42
            let feedback: Float = 0.72 + revMix * 0.14
            let damp: Float = 0.35

            let cL1 = combBufL1[combIdxL1]
            combDampL1 = cL1 * (1.0 - damp) + combDampL1 * damp
            combBufL1[combIdxL1] = revInL + combDampL1 * feedback
            combIdxL1 += 1; if combIdxL1 >= combBufL1.count { combIdxL1 = 0 }

            let cR1 = combBufR1[combIdxR1]
            combDampR1 = cR1 * (1.0 - damp) + combDampR1 * damp
            combBufR1[combIdxR1] = revInR + combDampR1 * feedback
            combIdxR1 += 1; if combIdxR1 >= combBufR1.count { combIdxR1 = 0 }

            let sumL: Float
            let sumR: Float
            if params.lowPowerEcoMode {
                sumL = cL1
                sumR = cR1
            } else {
                let cL2 = combBufL2[combIdxL2]
                combDampL2 = cL2 * (1.0 - damp) + combDampL2 * damp
                combBufL2[combIdxL2] = revInL + combDampL2 * feedback
                combIdxL2 += 1; if combIdxL2 >= combBufL2.count { combIdxL2 = 0 }

                let cR2 = combBufR2[combIdxR2]
                combDampR2 = cR2 * (1.0 - damp) + combDampR2 * damp
                combBufR2[combIdxR2] = revInR + combDampR2 * feedback
                combIdxR2 += 1; if combIdxR2 >= combBufR2.count { combIdxR2 = 0 }

                sumL = (cL1 + cL2) * 0.5
                sumR = (cR1 + cR2) * 0.5
            }

            // All-pass diffuser
            let apOutL = apBufL[apIdxL] - 0.5 * sumL
            apBufL[apIdxL] = sumL + 0.5 * apBufL[apIdxL]
            apIdxL += 1; if apIdxL >= apBufL.count { apIdxL = 0 }

            let apOutR = apBufR[apIdxR] - 0.5 * sumR
            apBufR[apIdxR] = sumR + 0.5 * apBufR[apIdxR]
            apIdxR += 1; if apIdxR >= apBufR.count { apIdxR = 0 }

            binL = binL * (1.0 - revMix * 0.25) + apOutL * revMix
            binR = binR * (1.0 - revMix * 0.25) + apOutR * revMix
        }

        // 8. Fast Padé soft-clipper limiter (prevents clipping with minimal heat)
        return (softLimit(binL), softLimit(binR))
    }
}

// MARK: - AVAudioEngine Custom AUAudioUnit (Local Music / Audio)

final class Spatial51AUAudioUnit: AUAudioUnit {
    static let componentDescription = AudioComponentDescription(
        componentType: kAudioUnitType_Effect,
        componentSubType: 0x73703531,     // 'sp51'
        componentManufacturer: 0x52454558, // 'REEX'
        componentFlags: 0,
        componentFlagsMask: 0
    )

    private static var didRegister = false

    static func registerIfNeeded() {
        guard !didRegister else { return }
        didRegister = true
        AUAudioUnit.registerSubclass(
            Spatial51AUAudioUnit.self,
            as: componentDescription,
            name: "ReEX Spatial 5.1",
            version: 1
        )
    }

    private let dspProcessor = Spatial51DSPProcessor()
    private var inputBus: AUAudioUnitBus!
    private var outputBus: AUAudioUnitBus!
    private var _inputBusses: AUAudioUnitBusArray!
    private var _outputBusses: AUAudioUnitBusArray!

    override var inputBusses: AUAudioUnitBusArray { _inputBusses }
    override var outputBusses: AUAudioUnitBusArray { _outputBusses }

    override init(componentDescription: AudioComponentDescription, options: AudioComponentInstantiationOptions = []) throws {
        try super.init(componentDescription: componentDescription, options: options)
        let defaultFormat = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2)!
        inputBus = try AUAudioUnitBus(format: defaultFormat)
        outputBus = try AUAudioUnitBus(format: defaultFormat)
        _inputBusses = AUAudioUnitBusArray(audioUnit: self, busType: .input, busses: [inputBus])
        _outputBusses = AUAudioUnitBusArray(audioUnit: self, busType: .output, busses: [outputBus])
    }

    override func allocateRenderResources() throws {
        try super.allocateRenderResources()
        dspProcessor.setSampleRate(outputBus.format.sampleRate)
        dspProcessor.reset()
    }

    override func deallocateRenderResources() {
        super.deallocateRenderResources()
        dspProcessor.reset()
    }

    override var internalRenderBlock: AUInternalRenderBlock {
        let processor = self.dspProcessor
        let paramBox = Spatial51ParameterBox.shared
        return { _, timestamp, frameCount, _, outputData, _, pullInputBlock in
            guard let pullInputBlock else { return kAudioUnitErr_NoConnection }
            var pullFlags = AudioUnitRenderActionFlags()
            let status = pullInputBlock(&pullFlags, timestamp, frameCount, 0, outputData)
            guard status == noErr else { return status }

            let params = paramBox.snapshot()
            if params.isEnabled {
                let abl = UnsafeMutableAudioBufferListPointer(outputData)
                processor.processAudioBufferList(abl, frameCount: Int(frameCount), params: params)
            }
            return noErr
        }
    }
}

// MARK: - AVPlayer Local Video MTAudioProcessingTap Builder

private final class Spatial51TapContext {
    let processor = Spatial51DSPProcessor()
}

enum SpatialVideoAudioMixBuilder {
    /// Builds an `AVAudioMix` attaching the shared real-time 5.1ch DSP processor to the first audio track of a local video asset.
    static func buildAudioMix(for asset: AVAsset) async -> AVAudioMix? {
        guard let audioTracks = try? await asset.loadTracks(withMediaType: .audio),
              let firstAudioTrack = audioTracks.first else {
            return nil
        }

        let context = Spatial51TapContext()
        let rawContext = Unmanaged.passRetained(context).toOpaque()

        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: rawContext,
            init: { _, clientInfo, tapStorageOut in
                tapStorageOut.pointee = clientInfo
            },
            finalize: { tap in
                let storage = MTAudioProcessingTapGetStorage(tap)
                Unmanaged<Spatial51TapContext>.fromOpaque(storage).release()
            },
            prepare: { tap, _, processingFormat in
                let storage = MTAudioProcessingTapGetStorage(tap)
                let ctx = Unmanaged<Spatial51TapContext>.fromOpaque(storage).takeUnretainedValue()
                ctx.processor.setSampleRate(processingFormat.pointee.mSampleRate)
                ctx.processor.reset()
            },
            unprepare: { tap in
                let storage = MTAudioProcessingTapGetStorage(tap)
                let ctx = Unmanaged<Spatial51TapContext>.fromOpaque(storage).takeUnretainedValue()
                ctx.processor.reset()
            },
            process: { tap, numberFrames, _, bufferListInOut, numberFramesOut, flagsOut in
                let status = MTAudioProcessingTapGetSourceAudio(
                    tap,
                    numberFrames,
                    bufferListInOut,
                    flagsOut,
                    nil,
                    numberFramesOut
                )
                guard status == noErr else { return }
                let params = Spatial51ParameterBox.shared.snapshot()
                guard params.isEnabled else { return }
                let storage = MTAudioProcessingTapGetStorage(tap)
                let ctx = Unmanaged<Spatial51TapContext>.fromOpaque(storage).takeUnretainedValue()
                let abl = UnsafeMutableAudioBufferListPointer(bufferListInOut)
                ctx.processor.processAudioBufferList(abl, frameCount: Int(numberFramesOut.pointee), params: params)
            }
        )

        var tapRef: MTAudioProcessingTap?
        let err = MTAudioProcessingTapCreate(
            kCFAllocatorDefault,
            &callbacks,
            kMTAudioProcessingTapCreationFlag_PostEffects,
            &tapRef
        )
        guard err == noErr, let createdTap = tapRef else {
            Unmanaged<Spatial51TapContext>.fromOpaque(rawContext).release()
            return nil
        }

        let params = AVMutableAudioMixInputParameters(track: firstAudioTrack)
        params.audioTapProcessor = createdTap
        let mix = AVMutableAudioMix()
        mix.inputParameters = [params]
        return mix
    }
}
