// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import SwiftUI
import AVKit
import AVFoundation
import UIKit

struct PiPVideoView: UIViewRepresentable {
    let player: AVPlayer
    let playerManager: PlayerManager
    var videoGravity: AVLayerVideoGravity = .resizeAspect

    func makeCoordinator() -> Coordinator {
        Coordinator(player: player, playerManager: playerManager)
    }

    func makeUIView(context: Context) -> PlayerLayerUIView {
        let view = PlayerLayerUIView()
        view.backgroundColor = .black
        view.playerLayer.videoGravity = videoGravity
        context.coordinator.attach(to: view, player: player)
        return view
    }

    func updateUIView(_ uiView: PlayerLayerUIView, context: Context) {
        if uiView.playerLayer.videoGravity != videoGravity {
            uiView.playerLayer.videoGravity = videoGravity
        }
        context.coordinator.ensureAttached(player: player)
    }

    static func dismantleUIView(_ uiView: PlayerLayerUIView, coordinator: Coordinator) {
        coordinator.teardown(view: uiView)
    }

    final class PlayerLayerUIView: UIView {
        override static var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }

    final class Coordinator: NSObject, AVPictureInPictureControllerDelegate {
        private weak var player: AVPlayer?
        let playerManager: PlayerManager
        private weak var hostView: PlayerLayerUIView?
        var pipController: AVPictureInPictureController?

        private var isDetachedForBackground = false
        private var isPiPStartingOrActive = false
        private var didIncrementSurfaceCount = false

        private var readyForDisplayObs: NSKeyValueObservation?
        private var currentItemObs: NSKeyValueObservation?
        private var timeControlObs: NSKeyValueObservation?
        private var bgObserver: NSObjectProtocol?
        private var fgObserver: NSObjectProtocol?
        private var activeObserver: NSObjectProtocol?
        private var watchdogTask: Task<Void, Never>?

        init(player: AVPlayer, playerManager: PlayerManager) {
            self.player = player
            self.playerManager = playerManager
        }

        @MainActor
        func attach(to view: PlayerLayerUIView, player: AVPlayer) {
            self.hostView = view
            self.player = player
            self.isDetachedForBackground = false

            enableVideoTracks(on: player.currentItem)
            view.playerLayer.player = player

            if AVPictureInPictureController.isPictureInPictureSupported() {
                let pip = AVPictureInPictureController(playerLayer: view.playerLayer)
                pip?.delegate = self
                pip?.canStartPictureInPictureAutomaticallyFromInline = true
                self.pipController = pip
                Task { @MainActor [weak playerManager] in
                    playerManager?.pipController = pip
                }
            }

            if !didIncrementSurfaceCount {
                didIncrementSurfaceCount = true
                Task { @MainActor [weak playerManager] in
                    playerManager?.mountedVideoSurfaceCount += 1
                }
            }

            installObservers(view: view, player: player)
            scheduleBlackFrameCheckIfNeeded()
        }

        @MainActor
        func ensureAttached(player: AVPlayer) {
            self.player = player
            guard let view = hostView else { return }
            if !isDetachedForBackground && view.playerLayer.player !== player {
                enableVideoTracks(on: player.currentItem)
                view.playerLayer.player = player
                scheduleBlackFrameCheckIfNeeded()
            }
        }

        @MainActor
        func teardown(view: PlayerLayerUIView) {
            watchdogTask?.cancel()
            watchdogTask = nil
            readyForDisplayObs?.invalidate()
            readyForDisplayObs = nil
            currentItemObs?.invalidate()
            currentItemObs = nil
            timeControlObs?.invalidate()
            timeControlObs = nil

            if let bgObserver { NotificationCenter.default.removeObserver(bgObserver) }
            if let fgObserver { NotificationCenter.default.removeObserver(fgObserver) }
            if let activeObserver { NotificationCenter.default.removeObserver(activeObserver) }
            bgObserver = nil
            fgObserver = nil
            activeObserver = nil

            let keepLayerForPiP = isPiPStartingOrActive || (pipController?.isPictureInPictureActive ?? false)
            if !keepLayerForPiP {
                view.playerLayer.player = nil
                let releasedPip = pipController
                pipController?.delegate = nil
                pipController = nil
                Task { @MainActor [weak playerManager] in
                    if let pm = playerManager, pm.pipController === releasedPip {
                        pm.pipController = nil
                    }
                }
            }

            if didIncrementSurfaceCount {
                didIncrementSurfaceCount = false
                Task { @MainActor [weak playerManager] in
                    guard let pm = playerManager else { return }
                    pm.mountedVideoSurfaceCount = max(0, pm.mountedVideoSurfaceCount - 1)
                }
            }
            hostView = nil
        }

        deinit {
            watchdogTask?.cancel()
            readyForDisplayObs?.invalidate()
            currentItemObs?.invalidate()
            timeControlObs?.invalidate()
            if let bgObserver { NotificationCenter.default.removeObserver(bgObserver) }
            if let fgObserver { NotificationCenter.default.removeObserver(fgObserver) }
            if let activeObserver { NotificationCenter.default.removeObserver(activeObserver) }
        }

        @MainActor
        private func installObservers(view: PlayerLayerUIView, player: AVPlayer) {
            readyForDisplayObs?.invalidate()
            readyForDisplayObs = view.playerLayer.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self] layer, _ in
                let ready = layer.isReadyForDisplay
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if ready {
                        self.watchdogTask?.cancel()
                        self.watchdogTask = nil
                    } else {
                        self.scheduleBlackFrameCheckIfNeeded()
                    }
                }
            }

            currentItemObs?.invalidate()
            currentItemObs = player.observe(\.currentItem, options: [.new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in
                    self?.scheduleBlackFrameCheckIfNeeded()
                }
            }

            timeControlObs?.invalidate()
            timeControlObs = player.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in
                    self?.scheduleBlackFrameCheckIfNeeded()
                }
            }

            // Apple QA1668: detach AVPlayerLayer on background (when not in PiP) and re-attach on foreground
            bgObserver = NotificationCenter.default.addObserver(
                forName: UIApplication.didEnterBackgroundNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, let view = self.hostView else { return }
                    let inPiP = self.isPiPStartingOrActive || (self.pipController?.isPictureInPictureActive ?? false)
                    guard !inPiP else { return }
                    self.watchdogTask?.cancel()
                    self.watchdogTask = nil
                    self.isDetachedForBackground = true
                    view.playerLayer.player = nil
                }
            }

            fgObserver = NotificationCenter.default.addObserver(
                forName: UIApplication.willEnterForegroundNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.reattachAfterForeground()
                }
            }

            activeObserver = NotificationCenter.default.addObserver(
                forName: UIApplication.didBecomeActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.reattachAfterForeground()
                }
            }
        }

        @MainActor
        private func reattachAfterForeground() {
            guard let view = hostView, let player else { return }
            let wasDetached = isDetachedForBackground
            isDetachedForBackground = false
            enableVideoTracks(on: player.currentItem)
            if wasDetached || view.playerLayer.player !== player {
                view.playerLayer.player = player
                view.setNeedsLayout()
                view.layoutIfNeeded()
                if playerManager.isPlaying && player.timeControlStatus == .paused {
                    player.playImmediately(atRate: playerManager.playbackRate)
                }
            }
            scheduleBlackFrameCheckIfNeeded()
        }

        @MainActor
        private func enableVideoTracks(on item: AVPlayerItem?) {
            guard let item else { return }
            for track in item.tracks where track.assetTrack?.mediaType == .video {
                if !track.isEnabled {
                    track.isEnabled = true
                }
            }
        }

        @MainActor
        private func itemLikelyHasVideo(_ item: AVPlayerItem) -> Bool {
            if item.presentationSize.width > 1 && item.presentationSize.height > 1 {
                return true
            }
            if item.tracks.contains(where: { $0.assetTrack?.mediaType == .video }) {
                return true
            }
            if let local = playerManager.currentTrack, local.isVideo {
                return true
            }
            if playerManager.isStreamingOnline && playerManager.currentOnlineStreamHasVideo {
                return true
            }
            return false
        }

        @MainActor
        private func scheduleBlackFrameCheckIfNeeded() {
            watchdogTask?.cancel()
            watchdogTask = nil

            guard !isDetachedForBackground,
                  let view = hostView,
                  let player else { return }
            guard !view.playerLayer.isReadyForDisplay else { return }
            guard !playerManager.isUsingEQEngine else { return }
            guard let initialItem = player.currentItem, itemLikelyHasVideo(initialItem) else { return }

            let startSec = CMTimeGetSeconds(player.currentTime())
            let baselineSec = startSec.isFinite ? startSec : 0

            watchdogTask = Task { @MainActor [weak self] in
                // Generous grace period so buffering/initial keyframe decode is never interrupted
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                guard !Task.isCancelled, let self,
                      !self.isDetachedForBackground,
                      let view = self.hostView,
                      let player = self.player,
                      view.window != nil,
                      let item = player.currentItem,
                      item === initialItem else { return }

                guard !view.playerLayer.isReadyForDisplay else { return }
                let afterSec = CMTimeGetSeconds(player.currentTime())
                // Only recover when playback clock is genuinely advancing while the video layer stays black
                guard item.status == .readyToPlay,
                      player.timeControlStatus == .playing,
                      afterSec.isFinite,
                      afterSec > baselineSec + 0.35,
                      self.itemLikelyHasVideo(item) else { return }

                // Stage 1 (Soft Recovery): re-enable video tracks, re-bind AVPlayerLayer, and gently nudge keyframe
                self.enableVideoTracks(on: item)
                view.playerLayer.player = nil
                view.playerLayer.player = player
                view.setNeedsLayout()
                let nowTime = player.currentTime()
                if nowTime.isValid && !nowTime.isIndefinite {
                    let tol = CMTime(seconds: 0.25, preferredTimescale: 600)
                    _ = await player.seek(to: nowTime, toleranceBefore: tol, toleranceAfter: tol)
                }
                if self.playerManager.isPlaying && player.timeControlStatus == .paused {
                    player.playImmediately(atRate: self.playerManager.playbackRate)
                }

                // Stage 2 (Hard Recovery): if AVPlayerLayer is STILL black after 2.5s while advancing, rebuild AVPlayerItem seamlessly
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                guard !Task.isCancelled,
                      !self.isDetachedForBackground,
                      let view2 = self.hostView,
                      let player2 = self.player,
                      view2.window != nil,
                      let item2 = player2.currentItem,
                      item2 === item,
                      !view2.playerLayer.isReadyForDisplay,
                      item2.status == .readyToPlay,
                      player2.timeControlStatus == .playing,
                      self.itemLikelyHasVideo(item2) else { return }

                let afterSec2 = CMTimeGetSeconds(player2.currentTime())
                guard afterSec2.isFinite && afterSec2 > afterSec + 0.35 else { return }

                self.playerManager.recoverStuckVideoDecoder(reason: "layerNotReadyForDisplay")
            }
        }

        func pictureInPictureControllerWillStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
            isPiPStartingOrActive = true
        }

        func pictureInPictureControllerDidStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
            isPiPStartingOrActive = true
            Task { @MainActor in playerManager.isPiPActive = true }
        }

        func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, failedToStartPictureInPictureWithError error: Error) {
            isPiPStartingOrActive = false
            Task { @MainActor in playerManager.isPiPActive = false }
        }

        func pictureInPictureControllerDidStopPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
            isPiPStartingOrActive = false
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.playerManager.isPiPActive = false
                self.reattachAfterForeground()
            }
        }
    }
}
