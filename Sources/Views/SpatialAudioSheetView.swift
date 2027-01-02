// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import SwiftUI

struct SpatialAudioSheetView: View {
    @ObservedObject var spatial = SpatialAudioSettings.shared
    @Environment(\.dismiss) private var dismiss

    @State private var orbitAngle: Double = 0

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    masterToggleCard
                    virtual51StageDiagram
                    presetGridSection
                    customSlidersSection
                }
                .padding(16)
            }
            .background(ReEXTheme.background.ignoresSafeArea())
            .navigationTitle("立体音響 (5.1ch)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("リセット") {
                        spatial.resetToTheater51()
                    }
                    .foregroundStyle(ReEXTheme.textSecondary)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完了") { dismiss() }
                        .fontWeight(.semibold)
                        .foregroundStyle(ReEXTheme.accent)
                }
            }
        }
    }

    // MARK: - Master Toggle Card

    private var masterToggleCard: some View {
        HStack(spacing: 14) {
            ZStack {
                Circle()
                    .fill(spatial.isEnabled ? ReEXTheme.accent.opacity(0.22) : ReEXTheme.surfaceElevated)
                    .frame(width: 44, height: 44)
                Image(systemName: spatial.isEnabled ? spatial.preset.systemImage : "speaker.wave.2")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(spatial.isEnabled ? ReEXTheme.accent : ReEXTheme.textSecondary)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text("5.1ch 仮想サラウンド・空間音響")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.white)
                Text(spatial.isEnabled ? spatial.preset.subtitle : "OFF（EQもOFF時は省電力AVPlayerで再生）")
                    .font(.caption)
                    .foregroundStyle(ReEXTheme.textSecondary)
            }
            Spacer()
            Toggle("", isOn: $spatial.isEnabled)
                .labelsHidden()
                .tint(ReEXTheme.accent)
        }
        .padding(14)
        .background(ReEXTheme.surface)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    // MARK: - 5.1ch Virtual Speaker Stage Visual

    private var virtual51StageDiagram: some View {
        VStack(spacing: 8) {
            HStack {
                Label("仮想 5.1ch スピーカー配置", systemImage: "hifispeaker.2.fill")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(ReEXTheme.textSecondary)
                Spacer()
                Text("ローカル音楽・MP4動画に対応")
                    .font(.caption2)
                    .foregroundStyle(ReEXTheme.textSecondary)
            }

            ZStack {
                // Concentric soundstage rings
                Circle()
                    .stroke(Color.white.opacity(0.08), lineWidth: 1)
                    .frame(width: 170, height: 170)
                Circle()
                    .stroke(
                        spatial.isEnabled ? ReEXTheme.accent.opacity(0.25) : Color.white.opacity(0.05),
                        style: StrokeStyle(lineWidth: 1.2, dash: [4, 4])
                    )
                    .frame(width: 112, height: 112)

                // LFE Glow (skip GPU blur in Power Saver mode to keep device cool)
                if spatial.isEnabled && spatial.lfeBass > 0.05 {
                    Circle()
                        .fill(ReEXTheme.accent.opacity(Double(min(spatial.lfeBass, 1.5)) * 0.14))
                        .frame(width: 84 + CGFloat(spatial.lfeBass) * 32, height: 84 + CGFloat(spatial.lfeBass) * 32)
                        .blur(radius: AppPreferences.shared.powerSaverModeEnabled ? 0 : 10)
                }

                // Listener center head
                VStack(spacing: 2) {
                    Image(systemName: "headphones")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(spatial.isEnabled ? .white : ReEXTheme.textSecondary)
                    Text("リスナー")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(ReEXTheme.textSecondary)
                }

                // Virtual 5.1 Speakers
                speakerNode(label: "C", level: spatial.centerVocal, x: 0, y: -74)
                speakerNode(label: "FL", level: spatial.width * 0.7, x: -66, y: -44)
                speakerNode(label: "FR", level: spatial.width * 0.7, x: 66, y: -44)
                speakerNode(label: "LFE", level: spatial.lfeBass, x: 0, y: -42, isSub: true)
                speakerNode(label: "SL", level: spatial.surroundLevel, x: -72, y: 48)
                speakerNode(label: "SR", level: spatial.surroundLevel, x: 72, y: 48)

                // 8D Orbit indicator (paused in Power Saver mode to avoid continuous 60/120Hz GPU redraws)
                if spatial.isEnabled && spatial.rotationSpeed > 0.01 && !AppPreferences.shared.powerSaverModeEnabled {
                    Circle()
                        .fill(ReEXTheme.accent)
                        .frame(width: 10, height: 10)
                        .offset(
                            x: cos(orbitAngle) * 76,
                            y: sin(orbitAngle) * 76
                        )
                        .onAppear {
                            withAnimation(.linear(duration: max(2.0, 1.0 / Double(max(spatial.rotationSpeed, 0.05)))).repeatForever(autoreverses: false)) {
                                orbitAngle = .pi * 2
                            }
                        }
                        .onDisappear {
                            orbitAngle = 0
                        }
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 192)
        }
        .padding(14)
        .background(ReEXTheme.surface)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func speakerNode(label: String, level: Float, x: CGFloat, y: CGFloat, isSub: Bool = false) -> some View {
        let active = spatial.isEnabled && level > 0.05
        let clamped = min(max(Double(level), 0.15), 1.5)
        return Text(label)
            .font(.system(size: isSub ? 9 : 10, weight: .bold, design: .rounded))
            .foregroundStyle(active ? .black : ReEXTheme.textSecondary)
            .padding(.horizontal, isSub ? 7 : 8)
            .padding(.vertical, 4)
            .background(
                active
                    ? (isSub ? Color.orange.opacity(0.65 + clamped * 0.2) : ReEXTheme.accent.opacity(0.65 + clamped * 0.22))
                    : ReEXTheme.surfaceElevated
            )
            .clipShape(Capsule())
            .offset(x: x, y: y)
    }

    // MARK: - Presets

    private var presetGridSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("空間プリセット")
                .font(.caption.weight(.bold))
                .foregroundStyle(ReEXTheme.textSecondary)

            let displayPresets: [SpatialAudioPreset] = [.theater51, .binaural, .liveHall, .studio, .rotation8D, .custom]
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                ForEach(displayPresets) { p in
                    let isSelected = spatial.isEnabled && spatial.preset == p
                    Button {
                        spatial.applyPreset(p)
                    } label: {
                        VStack(spacing: 6) {
                            Image(systemName: p.systemImage)
                                .font(.title3)
                            Text(p.rawValue)
                                .font(.caption2.weight(.bold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(isSelected ? ReEXTheme.accent : ReEXTheme.surfaceElevated)
                        .foregroundStyle(isSelected ? .black : .white)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(14)
        .background(ReEXTheme.surface)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    // MARK: - Fine-Grained Sliders

    private var customSlidersSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("細部チューニング")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(ReEXTheme.textSecondary)
                Spacer()
                Text("自動ソフトリミッター ON")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(ReEXTheme.success)
            }

            spatialSlider(
                title: "空間の広さ (Width)",
                valueText: String(format: "%.0f%%", spatial.width * 100),
                value: $spatial.width,
                range: 0.6...2.0
            )
            spatialSlider(
                title: "リアサラウンド (SL / SR)",
                valueText: String(format: "%.0f%%", spatial.surroundLevel * 100),
                value: $spatial.surroundLevel,
                range: 0.0...1.5
            )
            spatialSlider(
                title: "センターボーカル強調 (C)",
                valueText: String(format: "%.0f%%", spatial.centerVocal * 100),
                value: $spatial.centerVocal,
                range: 0.0...1.5
            )
            spatialSlider(
                title: "重低音サブウーファー (LFE)",
                valueText: String(format: "%.0f%%", spatial.lfeBass * 100),
                value: $spatial.lfeBass,
                range: 0.0...1.5
            )
            spatialSlider(
                title: "部屋残響 (Reverb)",
                valueText: String(format: "%.0f%%", spatial.reverbMix * 100),
                value: $spatial.reverbMix,
                range: 0.0...0.85
            )
            spatialSlider(
                title: "バイノーラル頭外定位 (HRTF)",
                valueText: String(format: "%.0f%%", spatial.binauralDepth * 100),
                value: $spatial.binauralDepth,
                range: 0.0...1.0
            )
            spatialSlider(
                title: "8D 音場周回スピード",
                valueText: spatial.rotationSpeed < 0.01 ? "停止" : String(format: "%.2f Hz", spatial.rotationSpeed),
                value: $spatial.rotationSpeed,
                range: 0.0...0.45
            )
        }
        .padding(14)
        .background(ReEXTheme.surface)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .opacity(spatial.isEnabled ? 1.0 : 0.55)
    }

    private func spatialSlider(
        title: String,
        valueText: String,
        value: Binding<Float>,
        range: ClosedRange<Float>
    ) -> some View {
        VStack(spacing: 4) {
            HStack {
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                Spacer()
                Text(valueText)
                    .font(.caption.monospacedDigit().weight(.bold))
                    .foregroundStyle(ReEXTheme.accent)
            }
            Slider(
                value: Binding(
                    get: { Double(value.wrappedValue) },
                    set: { newVal in
                        value.wrappedValue = Float(newVal)
                        spatial.markCustomIfNeeded()
                        if !spatial.isEnabled {
                            spatial.isEnabled = true
                        }
                    }
                ),
                in: Double(range.lowerBound)...Double(range.upperBound)
            )
            .tint(ReEXTheme.accent)
        }
    }
}
