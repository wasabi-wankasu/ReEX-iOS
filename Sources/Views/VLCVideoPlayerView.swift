// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import SwiftUI
import AVKit
import UIKit

enum VLCVideoAspectMode: CaseIterable {
    case fit
    case fill
    case stretch

    var next: VLCVideoAspectMode {
        switch self {
        case .fit: return .fill
        case .fill: return .stretch
        case .stretch: return .fit
        }
    }

    var gravity: AVLayerVideoGravity {
        switch self {
        case .fit: return .resizeAspect
        case .fill: return .resizeAspectFill
        case .stretch: return .resize
        }
    }

    var label: String {
        switch self {
        case .fit: return "フィット"
        case .fill: return "全画面"
        case .stretch: return "拡大"
        }
    }

    var icon: String {
        switch self {
        case .fit: return "arrow.down.right.and.arrow.up.left"
        case .fill: return "arrow.up.left.and.arrow.down.right"
        case .stretch: return "rectangle.expand.vertical"
        }
    }
}

private enum VLCDragMode {
    case none
    case seek
    case brightness
    case volume
}

/// Full-bleed VLC video canvas & gesture recognizer layer (brightness, volume, seek scrub, double-tap ±10s).
/// Sits underneath FullPlayerView's unified HUD so button positions never shift between Jacket and Video modes.
struct VLCVideoStageView: View {
    @EnvironmentObject private var player: PlayerManager

    let aspectMode: VLCVideoAspectMode
    let isScreenLocked: Bool
    @Binding var isScrubbing: Bool
    @Binding var scrubValue: Double
    let onSingleTap: () -> Void
    let onHUDUpdate: (String?, String?, String?, Bool) -> Void

    @State private var dragMode: VLCDragMode = .none
    @State private var dragStartValue: Double = 0

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black.ignoresSafeArea()

                PiPVideoView(
                    player: player.player,
                    playerManager: player,
                    videoGravity: aspectMode.gravity
                )
                .ignoresSafeArea()

                if !isScreenLocked {
                    HStack(spacing: 0) {
                        Color.clear
                            .contentShape(Rectangle())
                            .onTapGesture(count: 2) {
                                player.skip(by: -10)
                                onHUDUpdate("gobackward.10", "-10秒", TimeFormatterUtil.mmss(player.currentTime), true)
                            }
                            .onTapGesture(count: 1) {
                                onSingleTap()
                            }

                        Color.clear
                            .contentShape(Rectangle())
                            .onTapGesture(count: 2) {
                                player.skip(by: 10)
                                onHUDUpdate("goforward.10", "+10秒", TimeFormatterUtil.mmss(player.currentTime), true)
                            }
                            .onTapGesture(count: 1) {
                                onSingleTap()
                            }
                    }
                    .gesture(
                        DragGesture(minimumDistance: 16)
                            .onChanged { value in
                                if dragMode == .none {
                                    let dx = abs(value.translation.width)
                                    let dy = abs(value.translation.height)
                                    if dx > dy {
                                        dragMode = .seek
                                        dragStartValue = player.currentTime
                                        isScrubbing = true
                                    } else if value.startLocation.x < geo.size.width * 0.5 {
                                        dragMode = .brightness
                                        dragStartValue = Double(activeScreen()?.brightness ?? 0.5)
                                    } else {
                                        dragMode = .volume
                                        dragStartValue = Double(player.player.volume)
                                    }
                                }

                                switch dragMode {
                                case .seek:
                                    let deltaSeconds = Double(value.translation.width / max(geo.size.width, 1)) * 120.0
                                    let target = max(0, min(dragStartValue + deltaSeconds, max(player.duration, 1)))
                                    scrubValue = target
                                    let sign = deltaSeconds >= 0 ? "+" : "-"
                                    onHUDUpdate(
                                        deltaSeconds >= 0 ? "forward.fill" : "backward.fill",
                                        TimeFormatterUtil.mmss(target),
                                        "\(sign)\(Int(abs(deltaSeconds)))秒",
                                        false
                                    )
                                case .brightness:
                                    let delta = Double(-value.translation.height / max(geo.size.height * 0.6, 1))
                                    let next = max(0.05, min(1.0, dragStartValue + delta))
                                    activeScreen()?.brightness = CGFloat(next)
                                    onHUDUpdate(
                                        next > 0.5 ? "sun.max.fill" : "sun.min.fill",
                                        "明るさ \(Int(next * 100))%",
                                        nil,
                                        false
                                    )
                                case .volume:
                                    let delta = Double(-value.translation.height / max(geo.size.height * 0.6, 1))
                                    let next = max(0.0, min(1.0, dragStartValue + delta))
                                    player.player.volume = Float(next)
                                    let icon = next <= 0.01 ? "speaker.slash.fill" : (next < 0.5 ? "speaker.wave.1.fill" : "speaker.wave.3.fill")
                                    onHUDUpdate(icon, "音量 \(Int(next * 100))%", nil, false)
                                case .none:
                                    break
                                }
                            }
                            .onEnded { _ in
                                if dragMode == .seek {
                                    player.seek(to: scrubValue)
                                    isScrubbing = false
                                }
                                dragMode = .none
                                onHUDUpdate(nil, nil, nil, true)
                            }
                    )
                } else {
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture { onSingleTap() }
                }
            }
        }
    }

    private func activeScreen() -> UIScreen? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first?.screen
    }
}
