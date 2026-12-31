// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import SwiftUI

struct EqualizerView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var eq = EqualizerSettings.shared
    @ObservedObject private var prefs = AppPreferences.shared
    @EnvironmentObject private var player: PlayerManager
    @State private var trackGainDraft: Double = 0

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    // Per-Track Volume Offset & Auto Loudness Card
                    VStack(alignment: .leading, spacing: 12) {
                        ReEXToggle(
                            title: "自動ラウドネス揃え (-14 LUFS)",
                            subtitle: "FFmpeg計測で曲ごとの元音量差を自動補正",
                            isOn: $prefs.autoLoudnessNormalizationEnabled
                        ) { _ in
                            player.applyCurrentTrackGain()
                        }

                        if let track = player.currentTrack, !player.isStreamingOnline {
                            Divider().overlay(Color.white.opacity(0.08))

                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("この曲の音量補正")
                                        .font(.subheadline.weight(.bold))
                                        .foregroundStyle(.white)
                                    Text(track.title)
                                        .font(.caption2)
                                        .foregroundStyle(ReEXTheme.textSecondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                                Text(String(format: "%+.1f dB", trackGainDraft))
                                    .font(.subheadline.monospacedDigit().weight(.bold))
                                    .foregroundStyle(ReEXTheme.accent)
                                Button("0に戻す") {
                                    trackGainDraft = 0
                                    player.updateCurrentTrackGain(0)
                                }
                                .font(.caption2.weight(.bold))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(ReEXTheme.surfaceElevated)
                                .foregroundStyle(.white)
                                .clipShape(Capsule())
                            }

                            Slider(
                                value: Binding(
                                    get: { trackGainDraft },
                                    set: { newVal in
                                        trackGainDraft = newVal
                                        player.updateCurrentTrackGain(newVal)
                                    }
                                ),
                                in: -12...12,
                                step: 0.5
                            )
                            .tint(ReEXTheme.accent)

                            if track.loudnessMeasured {
                                Text(String(format: "自動計測ラウドネス補正: %+.1f dB（合計反映: %+.1f dB）", track.loudnessGainDB, Double(player.effectiveGainDB(for: track))))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(ReEXTheme.textSecondary)
                            }
                        }
                    }
                    .padding(14)
                    .background(ReEXTheme.surface)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .padding(.horizontal, 10)
                    .onAppear {
                        trackGainDraft = player.currentTrack?.trackGainDB ?? 0
                    }

                    // Master Enable Custom Toggle
                    ReEXToggle(
                        title: "6バンド イコライザー",
                        subtitle: "ローカル音楽 (.flac / .mp3 / .m4a / .wav) にリアルタイム反映",
                        isOn: $eq.isEnabled
                    ) { _ in
                        player.handleEqualizerToggleChanged()
                    }
                    .padding(14)
                    .background(ReEXTheme.surface)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .padding(.horizontal, 10)

                    // Preset Picker Chips
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("プリセット")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(.white)
                            Spacer()
                            Button("リセット") {
                                eq.reset()
                            }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(ReEXTheme.accent)
                        }
                        .padding(.horizontal, 10)

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(EQPreset.allCases) { preset in
                                    Button {
                                        withAnimation(.easeInOut(duration: 0.15)) {
                                            eq.applyPreset(preset)
                                        }
                                    } label: {
                                        Text(preset.rawValue)
                                            .font(.caption.weight(.bold))
                                            .padding(.horizontal, 12)
                                            .padding(.vertical, 8)
                                            .background(eq.preset == preset ? ReEXTheme.accent : ReEXTheme.surfaceElevated)
                                            .foregroundStyle(eq.preset == preset ? .black : .white)
                                            .clipShape(Capsule())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal, 10)
                        }
                    }

                    // 6-Band Visual Sliders
                    VStack(spacing: 14) {
                        HStack(alignment: .bottom, spacing: 8) {
                            ForEach(0..<EqualizerSettings.frequencies.count, id: \.self) { idx in
                                VStack(spacing: 8) {
                                    Text(String(format: "%+.0f", eq.bandGains[idx]))
                                        .font(.caption2.monospacedDigit().weight(.bold))
                                        .foregroundStyle(eq.isEnabled ? ReEXTheme.accent : ReEXTheme.textSecondary)

                                    VerticalEQSlider(
                                        value: Binding(
                                            get: { Double(eq.bandGains[idx]) },
                                            set: { eq.setBand(index: idx, gain: Float($0)) }
                                        ),
                                        range: -12...12,
                                        isEnabled: eq.isEnabled
                                    )
                                    .frame(height: 170)

                                    Text(EqualizerSettings.frequencyLabels[idx])
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(ReEXTheme.textSecondary)
                                }
                                .frame(maxWidth: .infinity)
                            }
                        }

                        Divider().overlay(Color.white.opacity(0.08))

                        // Preamp Gain
                        VStack(spacing: 6) {
                            HStack {
                                Text("プリアンプ (全体ゲイン)")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.white)
                                Spacer()
                                Text(String(format: "%+.1f dB", eq.preampDB))
                                    .font(.caption.monospacedDigit().weight(.bold))
                                    .foregroundStyle(ReEXTheme.accent)
                            }
                            Slider(
                                value: Binding(
                                    get: { Double(eq.preampDB) },
                                    set: { eq.preampDB = Float($0) }
                                ),
                                in: -12...12,
                                step: 0.5
                            )
                            .tint(ReEXTheme.accent)
                            .disabled(!eq.isEnabled)
                        }
                    }
                    .padding()
                    .background(ReEXTheme.surface)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .padding(.horizontal, 10)
                    .opacity(eq.isEnabled ? 1.0 : 0.55)

                    if player.isStreamingOnline || (player.currentTrack?.isVideo == true) {
                        Text("※ 動画やオンライン再生中はAVPlayerで再生されます。ダウンロード済みの音楽トラック再生時にイコライザーが適用されます。")
                            .font(.caption)
                            .foregroundStyle(ReEXTheme.textSecondary)
                            .padding(.horizontal, 20)
                    }
                }
                .padding(.vertical, 12)
            }
            .background(ReEXTheme.background.ignoresSafeArea())
            .navigationTitle("イコライザー")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完了") { dismiss() }
                        .foregroundStyle(ReEXTheme.accent)
                }
            }
        }
    }
}

private struct VerticalEQSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let isEnabled: Bool

    var body: some View {
        GeometryReader { geo in
            let height = max(geo.size.height, 1)
            let normalized = (value - range.lowerBound) / (range.upperBound - range.lowerBound)
            let knobY = height * (1.0 - normalized)
            let midY = height * 0.5

            ZStack {
                Capsule()
                    .fill(Color.white.opacity(0.14))
                    .frame(width: 6)

                // Zero center tick
                Rectangle()
                    .fill(Color.white.opacity(0.35))
                    .frame(width: 14, height: 1)
                    .position(x: geo.size.width / 2, y: midY)

                // Active fill from center to knob
                Capsule()
                    .fill(isEnabled ? ReEXTheme.accent : Color.gray)
                    .frame(width: 6, height: abs(knobY - midY))
                    .position(x: geo.size.width / 2, y: (knobY + midY) / 2)

                // Thumb
                Circle()
                    .fill(isEnabled ? Color.white : Color.gray)
                    .frame(width: 20, height: 20)
                    .shadow(color: .black.opacity(0.45), radius: 4)
                    .position(x: geo.size.width / 2, y: min(max(knobY, 10), height - 10))
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        guard isEnabled else { return }
                        let clampedY = min(max(gesture.location.y, 0), height)
                        let ratio = 1.0 - (clampedY / height)
                        let rawVal = range.lowerBound + ratio * (range.upperBound - range.lowerBound)
                        value = (rawVal * 2).rounded() / 2 // 0.5 dB step
                    }
            )
        }
    }
}
