// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import Foundation
import AVFoundation
import CoreMedia
import ffmpegkit

enum FFmpegServiceError: LocalizedError {
    case executionFailed(String)

    var errorDescription: String? {
        switch self {
        case .executionFailed(let msg): return "FFmpeg変換エラー: \(msg)"
        }
    }
}

/// Serializes FFmpegKit executions to avoid iOS memory spikes / OOM kills during multi-track downloads.
final class FFmpegSerialGate {
    static let shared = FFmpegSerialGate()
    private let queue = DispatchQueue(label: "org.reex.ios.ffmpeg.serial", qos: .userInitiated)
    private init() {}

    func run<T>(_ work: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do {
                    let result = try work()
                    continuation.resume(returning: result)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}

struct VideoPlayabilityProbe: Sendable {
    let hasVideoTrack: Bool
    let isPlayable: Bool
    let codecFourCC: String
}

final class FFmpegService {
    static let shared = FFmpegService()
    private init() {}

    /// Sanitizes metadata strings so special characters (`"`, `\`, newlines, backticks) never break FFmpeg argument parsing.
    private static func sanitizeMetadata(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "\\", with: "/")
            .replacingOccurrences(of: "\"", with: "'")
            .replacingOccurrences(of: "`", with: "'")
            .replacingOccurrences(of: "$", with: "")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Verifies that this iOS device's AVFoundation hardware/software decoder can actually render frames
    /// from the video track (catches VP9-in-MP4, unsupported AV1, `hev1`-tagged HEVC, and 10-bit H.264 black screens).
    static func inspectVideoPlayability(url: URL) async -> VideoPlayabilityProbe {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return VideoPlayabilityProbe(hasVideoTrack: false, isPlayable: false, codecFourCC: "")
        }
        let asset = AVURLAsset(url: url)
        guard let videoTracks = try? await asset.loadTracks(withMediaType: .video),
              let track = videoTracks.first else {
            return VideoPlayabilityProbe(hasVideoTrack: false, isPlayable: false, codecFourCC: "")
        }

        var fourCC = ""
        if let descs = try? await track.load(.formatDescriptions),
           let first = descs.first {
            let sub = CMFormatDescriptionGetMediaSubType(first)
            let chars: [UInt8] = [
                UInt8((sub >> 24) & 0xFF),
                UInt8((sub >> 16) & 0xFF),
                UInt8((sub >> 8) & 0xFF),
                UInt8(sub & 0xFF)
            ]
            fourCC = String(bytes: chars, encoding: .ascii)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased() ?? ""
        }

        // Apple AVPlayer rejects `hev1` FourCC in MP4 (renders black screen unless tagged `hvc1`) and VP8/VP9.
        if fourCC == "hev1" || fourCC.hasPrefix("vp09") || fourCC.hasPrefix("vp9") || fourCC.hasPrefix("vp08") {
            return VideoPlayabilityProbe(hasVideoTrack: true, isPlayable: false, codecFourCC: fourCC)
        }

        let isDecodable = (try? await track.load(.isDecodable)) ?? false
        guard isDecodable else {
            return VideoPlayabilityProbe(hasVideoTrack: true, isPlayable: false, codecFourCC: fourCC)
        }

        // Fast first-IDR-frame decode check (~5ms via VideoToolbox) to guarantee zero black-screen playback.
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 160, height: 160)
        generator.requestedTimeToleranceBefore = .positiveInfinity
        generator.requestedTimeToleranceAfter = .positiveInfinity

        if (try? await generator.image(at: .zero)) != nil {
            return VideoPlayabilityProbe(hasVideoTrack: true, isPlayable: true, codecFourCC: fourCC)
        }
        if (try? await generator.image(at: CMTime(seconds: 0.5, preferredTimescale: 600))) != nil {
            return VideoPlayabilityProbe(hasVideoTrack: true, isPlayable: true, codecFourCC: fourCC)
        }

        return VideoPlayabilityProbe(hasVideoTrack: true, isPlayable: false, codecFourCC: fourCC)
    }

    /// Returns the last meaningful lines of FFmpeg output so UI errors show the actual failure reason instead of the version banner.
    private static func conciseErrorMessage(from session: FFmpegSession?, fallback: String) -> String {
        guard let raw = session?.getOutput(), !raw.isEmpty else { return fallback }
        let lines = raw
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let tail = lines.suffix(4).joined(separator: " | ")
        return tail.isEmpty ? fallback : String(tail.prefix(260))
    }

    /// Ensures `url` is 100% playable by iOS `AVPlayer` without a black screen.
    /// 1) If already playable (H.264 `avc1` / HEVC `hvc1`, or AV1 on A17 Pro+), returns `false` immediately.
    /// 2) If `hev1`-tagged HEVC, tries a 0.2s lossless `-tag:v hvc1` remux first.
    /// 3) Otherwise transcodes via Apple hardware `h264_videotoolbox` (with `libx264` low-RAM software fallback).
    @discardableResult
    func ensureAVPlayerCompatibleMP4(
        url: URL,
        onStatus: (@Sendable (String) -> Void)? = nil
    ) async throws -> Bool {
        let initial = await Self.inspectVideoPlayability(url: url)
        if !initial.hasVideoTrack || initial.isPlayable {
            return false
        }

        let fm = FileManager.default
        let tempOut = url.deletingLastPathComponent()
            .appendingPathComponent("reex_vfix_\(UUID().uuidString.lowercased()).mp4")
        defer { try? fm.removeItem(at: tempOut) }

        func replaceOriginal() throws {
            if fm.fileExists(atPath: url.path) {
                _ = try fm.replaceItemAt(url, withItemAt: tempOut)
            } else {
                try fm.moveItem(at: tempOut, to: url)
            }
        }

        // Step 1: Lossless `hvc1` FourCC re-tag for `hev1` HEVC streams
        if initial.codecFourCC == "hev1" || initial.codecFourCC == "hvc1" {
            onStatus?("HEVC映像タグをiOS互換 (hvc1) に最適化中...")
            let retagOK: Bool = try await FFmpegSerialGate.shared.run {
                try? fm.removeItem(at: tempOut)
                let cmd = "-y -fflags +genpts+discardcorrupt -i \"\(url.path)\" -map 0:v:0 -map 0:a? -c:v copy -tag:v hvc1 -c:a aac -b:a 256k -max_muxing_queue_size 4096 -avoid_negative_ts make_zero -movflags +faststart \"\(tempOut.path)\""
                let session: FFmpegSession? = FFmpegKit.execute(cmd)
                if ReturnCode.isSuccess(session?.getReturnCode()) {
                    return true
                }
                // Retry without +faststart for very large/long videos
                try? fm.removeItem(at: tempOut)
                let noFastCmd = "-y -fflags +genpts+discardcorrupt -i \"\(url.path)\" -map 0:v:0 -map 0:a? -c:v copy -tag:v hvc1 -c:a aac -b:a 256k -max_muxing_queue_size 4096 -avoid_negative_ts make_zero \"\(tempOut.path)\""
                let fbSession: FFmpegSession? = FFmpegKit.execute(noFastCmd)
                return ReturnCode.isSuccess(fbSession?.getReturnCode())
            }
            if retagOK, await Self.inspectVideoPlayability(url: tempOut).isPlayable {
                try replaceOriginal()
                return true
            }
        }

        // Step 2: Hardware-accelerated H.264 transcode via Apple VideoToolbox
        onStatus?("黒画面防止のため映像をH.264に高速変換中...")
        let hwOK: Bool = try await FFmpegSerialGate.shared.run {
            try? fm.removeItem(at: tempOut)
            let hwCmd = "-y -fflags +genpts+discardcorrupt -i \"\(url.path)\" -map 0:v:0 -map 0:a? -vf \"scale='min(1920,iw)':-2,format=yuv420p\" -c:v h264_videotoolbox -b:v 5500k -maxrate 8500k -profile:v high -c:a aac -b:a 256k -max_muxing_queue_size 4096 -avoid_negative_ts make_zero -movflags +faststart \"\(tempOut.path)\""
            let session: FFmpegSession? = FFmpegKit.execute(hwCmd)
            if ReturnCode.isSuccess(session?.getReturnCode()) {
                return true
            }
            try? fm.removeItem(at: tempOut)
            let hwNoFastCmd = "-y -fflags +genpts+discardcorrupt -i \"\(url.path)\" -map 0:v:0 -map 0:a? -vf \"scale='min(1920,iw)':-2,format=yuv420p\" -c:v h264_videotoolbox -b:v 4500k -maxrate 7500k -profile:v high -c:a aac -b:a 192k -max_muxing_queue_size 4096 -avoid_negative_ts make_zero \"\(tempOut.path)\""
            let fbSession: FFmpegSession? = FFmpegKit.execute(hwNoFastCmd)
            return ReturnCode.isSuccess(fbSession?.getReturnCode())
        }
        if hwOK, await Self.inspectVideoPlayability(url: tempOut).isPlayable {
            try replaceOriginal()
            return true
        }

        // Step 3: Universal software libx264 fallback (thread-capped to avoid iOS Jetsam OOM on long videos)
        onStatus?("映像を互換H.264に変換中 (ソフトウェア)...")
        let swResult: (ok: Bool, errorDetail: String) = try await FFmpegSerialGate.shared.run {
            try? fm.removeItem(at: tempOut)
            let swCmd = "-y -fflags +genpts+discardcorrupt -i \"\(url.path)\" -map 0:v:0 -map 0:a? -vf \"scale='min(1920,iw)':-2,format=yuv420p\" -c:v libx264 -preset veryfast -crf 22 -threads 2 -profile:v high -c:a aac -b:a 192k -max_muxing_queue_size 4096 -avoid_negative_ts make_zero \"\(tempOut.path)\""
            let session: FFmpegSession? = FFmpegKit.execute(swCmd)
            return (
                ReturnCode.isSuccess(session?.getReturnCode()),
                Self.conciseErrorMessage(from: session, fallback: "iOS互換H.264への映像変換に失敗しました")
            )
        }
        guard swResult.ok, await Self.inspectVideoPlayability(url: tempOut).isPlayable else {
            throw FFmpegServiceError.executionFailed(swResult.errorDetail)
        }
        try replaceOriginal()
        return true
    }

    /// Muxes separate video and audio streams into an MP4 container without re-encoding.
    /// Hardened for long videos: uses large muxing queue, timestamp repair, and falls back to skipping `+faststart`
    /// if rewriting a huge MP4 file's `moov` atom fails.
    func mergeVideoAndAudio(videoURL: URL, audioURL: URL, outputURL: URL) async throws {
        try await FFmpegSerialGate.shared.run {
            let fm = FileManager.default
            let candidates = [
                "-y -fflags +genpts+discardcorrupt -i \"\(videoURL.path)\" -i \"\(audioURL.path)\" -map 0:v:0 -map 1:a:0 -c copy -max_muxing_queue_size 4096 -avoid_negative_ts make_zero -movflags +faststart \"\(outputURL.path)\"",
                "-y -fflags +genpts+discardcorrupt -i \"\(videoURL.path)\" -i \"\(audioURL.path)\" -map 0:v:0 -map 1:a:0 -c:v copy -c:a aac -b:a 256k -max_muxing_queue_size 4096 -avoid_negative_ts make_zero -movflags +faststart \"\(outputURL.path)\"",
                // Long-video fallback: skip second-pass +faststart atom rewrite (halves peak disk usage & I/O)
                "-y -fflags +genpts+discardcorrupt -i \"\(videoURL.path)\" -i \"\(audioURL.path)\" -map 0:v:0 -map 1:a:0 -c:v copy -c:a aac -b:a 192k -max_muxing_queue_size 4096 -avoid_negative_ts make_zero \"\(outputURL.path)\""
            ]

            var lastSession: FFmpegSession? = nil
            for cmd in candidates {
                try? fm.removeItem(at: outputURL)
                let session: FFmpegSession? = FFmpegKit.execute(cmd)
                if ReturnCode.isSuccess(session?.getReturnCode()) {
                    return
                }
                lastSession = session
            }
            throw FFmpegServiceError.executionFailed(
                Self.conciseErrorMessage(from: lastSession, fallback: "動画と音声の結合に失敗しました")
            )
        }
    }

    /// Converts an audio file to the requested target format (MP3 320k, FLAC, WAV, or M4A).
    func convertAudio(
        inputURL: URL,
        outputBaseURL: URL,
        format: AudioOutputFormat,
        title: String,
        artist: String
    ) async throws -> (url: URL, formatLabel: String) {
        try await FFmpegSerialGate.shared.run {
            let safeTitle = Self.sanitizeMetadata(title)
            let safeArtist = Self.sanitizeMetadata(artist)

            switch format {
            case .m4aBest:
                let out = outputBaseURL.appendingPathExtension("m4a")
                if inputURL.pathExtension.lowercased() == "m4a" {
                    let cmd = "-y -i \"\(inputURL.path)\" -c copy -max_muxing_queue_size 4096 -metadata title=\"\(safeTitle)\" -metadata artist=\"\(safeArtist)\" \"\(out.path)\""
                    let session: FFmpegSession? = FFmpegKit.execute(cmd)
                    if ReturnCode.isSuccess(session?.getReturnCode()) {
                        return (out, "M4A (最高音質)")
                    }
                    try FileManager.default.copyItem(at: inputURL, to: out)
                    return (out, "M4A (オリジナル)")
                } else {
                    let cmd = "-y -i \"\(inputURL.path)\" -vn -c:a aac -b:a 320k -max_muxing_queue_size 4096 -metadata title=\"\(safeTitle)\" -metadata artist=\"\(safeArtist)\" \"\(out.path)\""
                    let session: FFmpegSession? = FFmpegKit.execute(cmd)
                    guard ReturnCode.isSuccess(session?.getReturnCode()) else {
                        throw FFmpegServiceError.executionFailed(Self.conciseErrorMessage(from: session, fallback: "M4A変換に失敗しました"))
                    }
                    return (out, "M4A 320k")
                }

            case .mp3High:
                let out = outputBaseURL.appendingPathExtension("mp3")
                let cmd = "-y -i \"\(inputURL.path)\" -vn -c:a libmp3lame -b:a 320k -max_muxing_queue_size 4096 -metadata title=\"\(safeTitle)\" -metadata artist=\"\(safeArtist)\" \"\(out.path)\""
                let session: FFmpegSession? = FFmpegKit.execute(cmd)
                if ReturnCode.isSuccess(session?.getReturnCode()) {
                    return (out, "MP3 320kbps")
                }
                let fallbackOut = outputBaseURL.appendingPathExtension("m4a")
                let fallbackCmd = "-y -i \"\(inputURL.path)\" -vn -c:a aac -b:a 320k -max_muxing_queue_size 4096 -metadata title=\"\(safeTitle)\" -metadata artist=\"\(safeArtist)\" \"\(fallbackOut.path)\""
                let fbSession: FFmpegSession? = FFmpegKit.execute(fallbackCmd)
                guard ReturnCode.isSuccess(fbSession?.getReturnCode()) else {
                    throw FFmpegServiceError.executionFailed(Self.conciseErrorMessage(from: fbSession, fallback: "MP3/M4A変換に失敗しました"))
                }
                return (fallbackOut, "M4A 320k (MP3代替)")

            case .flacLossless:
                let out = outputBaseURL.appendingPathExtension("flac")
                let cmd = "-y -i \"\(inputURL.path)\" -vn -c:a flac -compression_level 5 -max_muxing_queue_size 4096 -metadata title=\"\(safeTitle)\" -metadata artist=\"\(safeArtist)\" \"\(out.path)\""
                let session: FFmpegSession? = FFmpegKit.execute(cmd)
                guard ReturnCode.isSuccess(session?.getReturnCode()) else {
                    throw FFmpegServiceError.executionFailed(Self.conciseErrorMessage(from: session, fallback: "FLAC変換に失敗しました"))
                }
                return (out, "FLAC (最高音質)")

            case .wavLossless:
                let out = outputBaseURL.appendingPathExtension("wav")
                let cmd = "-y -i \"\(inputURL.path)\" -vn -c:a pcm_s16le -max_muxing_queue_size 4096 -metadata title=\"\(safeTitle)\" -metadata artist=\"\(safeArtist)\" \"\(out.path)\""
                let session: FFmpegSession? = FFmpegKit.execute(cmd)
                guard ReturnCode.isSuccess(session?.getReturnCode()) else {
                    throw FFmpegServiceError.executionFailed(Self.conciseErrorMessage(from: session, fallback: "WAV変換に失敗しました"))
                }
                return (out, "WAV (非圧縮)")
            }
        }
    }

    /// Remuxes a single stream (e.g. HLS .ts / .webm / .mkv from Niconico or X) into an iOS-friendly MP4.
    func remuxToMP4(inputURL: URL, outputURL: URL) async throws {
        try await FFmpegSerialGate.shared.run {
            let fm = FileManager.default
            let candidates = [
                "-y -fflags +genpts+discardcorrupt -i \"\(inputURL.path)\" -map 0:v:0? -map 0:a:0? -c copy -max_muxing_queue_size 4096 -avoid_negative_ts make_zero -movflags +faststart \"\(outputURL.path)\"",
                "-y -fflags +genpts+discardcorrupt -i \"\(inputURL.path)\" -map 0:v:0? -map 0:a:0? -c:v copy -c:a aac -b:a 256k -max_muxing_queue_size 4096 -avoid_negative_ts make_zero -movflags +faststart \"\(outputURL.path)\"",
                // Long-video fallback without second-pass +faststart rewrite
                "-y -fflags +genpts+discardcorrupt -i \"\(inputURL.path)\" -map 0:v:0? -map 0:a:0? -c:v copy -c:a aac -b:a 192k -max_muxing_queue_size 4096 -avoid_negative_ts make_zero \"\(outputURL.path)\""
            ]

            var lastSession: FFmpegSession? = nil
            for cmd in candidates {
                try? fm.removeItem(at: outputURL)
                let session: FFmpegSession? = FFmpegKit.execute(cmd)
                if ReturnCode.isSuccess(session?.getReturnCode()) {
                    return
                }
                lastSession = session
            }
            throw FFmpegServiceError.executionFailed(
                Self.conciseErrorMessage(from: lastSession, fallback: "MP4リマックスに失敗しました")
            )
        }
    }

    /// Downloads an authenticated HLS (.m3u8) stream (such as Niconico app-only Domand HLS) directly via FFmpegKit
    /// without re-encoding, passing custom HTTP headers (Cookie, Referer, Origin, User-Agent) and HTTP reconnect resilience.
    func downloadHLSStream(
        url: URL,
        headers: [String: String],
        outputURL: URL,
        audioOnly: Bool
    ) async throws {
        try await FFmpegSerialGate.shared.run {
            let fm = FileManager.default
            var headerLines = ""
            for (k, v) in headers {
                let cleanK = k.replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: "")
                let cleanV = v.replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: "").replacingOccurrences(of: "\"", with: "")
                headerLines += "\(cleanK): \(cleanV)\r\n"
            }
            let headerArg = headerLines.isEmpty ? "" : "-headers \"\(headerLines)\" "
            let escapedURL = url.absoluteString.replacingOccurrences(of: "\"", with: "%22")
            let netFlags = "-reconnect 1 -reconnect_streamed 1 -reconnect_delay_max 5 -rw_timeout 30000000 -fflags +genpts+discardcorrupt"

            let candidates: [String]
            if audioOnly {
                candidates = [
                    "-y \(netFlags) -protocol_whitelist file,http,https,tcp,tls,crypto \(headerArg)-i \"\(escapedURL)\" -vn -c:a copy -bsf:a aac_adtstoasc -max_muxing_queue_size 4096 \"\(outputURL.path)\"",
                    "-y \(netFlags) -protocol_whitelist file,http,https,tcp,tls,crypto \(headerArg)-i \"\(escapedURL)\" -vn -c:a aac -b:a 256k -max_muxing_queue_size 4096 \"\(outputURL.path)\""
                ]
            } else {
                candidates = [
                    "-y \(netFlags) -protocol_whitelist file,http,https,tcp,tls,crypto \(headerArg)-i \"\(escapedURL)\" -c copy -bsf:a aac_adtstoasc -max_muxing_queue_size 4096 -avoid_negative_ts make_zero -movflags +faststart \"\(outputURL.path)\"",
                    "-y \(netFlags) -protocol_whitelist file,http,https,tcp,tls,crypto \(headerArg)-i \"\(escapedURL)\" -c:v copy -c:a aac -b:a 256k -max_muxing_queue_size 4096 -avoid_negative_ts make_zero \"\(outputURL.path)\""
                ]
            }

            var lastSession: FFmpegSession? = nil
            for cmd in candidates {
                try? fm.removeItem(at: outputURL)
                let session: FFmpegSession? = FFmpegKit.execute(cmd)
                if ReturnCode.isSuccess(session?.getReturnCode()) {
                    return
                }
                lastSession = session
            }
            throw FFmpegServiceError.executionFailed(
                Self.conciseErrorMessage(from: lastSession, fallback: audioOnly ? "HLS音声の取得に失敗しました" : "HLS動画の取得に失敗しました")
            )
        }
    }

    /// Measures integrated loudness (LUFS) via FFmpeg's EBU R128 filter and returns the dB gain offset
    /// needed to normalize the track toward `targetLUFS` (default -14.0 LUFS), clamped to [-12, +12] dB.
    func measureLoudnessGainDB(fileURL: URL, targetLUFS: Double = -14.0) async -> Double? {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return nil }
        return try? await FFmpegSerialGate.shared.run {
            let cmd = "-nostats -i \"\(fileURL.path)\" -vn -af ebur128=framelog=quiet -f null -"
            let session: FFmpegSession? = FFmpegKit.execute(cmd)
            let output = session?.getOutput() ?? ""
            // Parse the summary line: "I:         -11.4 LUFS"
            let pattern = #"I:\s*(-?\d+(?:\.\d+)?)\s*LUFS"#
            guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
            let ns = output as NSString
            let matches = regex.matches(in: output, range: NSRange(location: 0, length: ns.length))
            guard let last = matches.last, last.numberOfRanges >= 2 else { return nil }
            let valStr = ns.substring(with: last.range(at: 1))
            guard let integratedLUFS = Double(valStr), integratedLUFS.isFinite, integratedLUFS > -70, integratedLUFS < 5 else {
                return nil
            }
            let gain = targetLUFS - integratedLUFS
            return min(max(gain, -12.0), 12.0)
        }
    }
}
