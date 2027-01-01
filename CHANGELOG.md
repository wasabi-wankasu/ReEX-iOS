# Changelog

All notable changes to **Re:EX (`ReEX-iOS`)** will be documented in this file.

## [1.0.2] - 2027-01-01

### Added & Improved
- **Smoother High-Speed Download Pipeline** (`YTDLPBackend.swift`, `DownloadManager.swift`, `DownloadView.swift`):
  - Instant non-blocking optimistic queue insertion (`0ms` UI wait, auto-clearing input bar, one-tap clipboard quick-start).
  - Single-pass `resolveDownloadPlan` + 2-worker concurrent pipeline releasing Python's GIL immediately so native Swift `URLSession` (`NativeStreamingDownloader`) transfers video & audio in parallel with real-time `MB/s` speed and byte progress.
  - Parallel thumbnail prefetching and deferred background EBU R128 loudness analysis after job completion (eliminating end-of-download stalls).
- **Re:Tube Revived with Native-App Feel** (`ReTubeEngine.swift`, `ReTubeModule.swift`):
  - Native 5-tab bottom bar (Home / Shorts / Subscriptions / Library / 1-tap Re:EX Save) with active-tab tap-to-scroll-top and web pivot bar hidden.
  - Auto-hiding native top header with inline search bar, playback speed cycle pill, PiP button, and native `UIRefreshControl` pull-to-refresh (auto-disabled on Shorts).
  - Native video gestures: double-tap left/right accumulating ±10s seek with HUD & haptics, long-press 2.0x speed boost pill, and 2-finger pinch-to-zoom fill/fit toggle.
  - Zero-white-flash dark theme pre-seeding, Passkey WebAuthn login support, smooth pause-loop-free Shorts playback, SponsorBlock, RYD stats, and instant Re:EX download handoff.

## [1.0.1] - 2027-01-01

### Added & Improved
- **In-Place Update & Backward-Compatible Data Migration**:
  - Added automatic `CFBundleVersion` (`CURRENT_PROJECT_VERSION`) incrementing via `github.run_number` and optional `marketing_version` / `build_number` inputs in `.github/workflows/build-ipa.yml` (keeping `org.reex.ios`).
  - Restored legacy `CookieStore` `UserDefaults` key compatibility (`reex_cookies_enabled`) and added resilient `Decodable` fallbacks for `MediaSourcePlatform`, `ReWatchSourceKind`, `ReWatchStatus`, `ReWatchItem`, `ReWatchDownloadDestination`, `ReWatchDownloadState`, and `ReWatchDownloadJob`.
  - Extended `FullBackupArchiveService.importFullBackupArchive` to cleanly restore multi-module directories (`Revolver/`, `ReZIP/`, `ReWatch/`, `ReVoice/`, `Paths.json`) alongside Re:EX media, artwork, lyrics, and library JSON.

## [1.0.0] - 2026-12-31

### Added
- **Initial Open-Source Release (MIT License)** under `org.reex.ios`.
- **Re:EX Media Player & Library**:
  - Offline-first audio/video playback (`AVPlayer` + 6-band `AVAudioEngine` Equalizer, ReplayGain, PiP, Sleep Timer, synced `.lrc` lyrics).
  - Transparent filesystem synchronization (`Documents/Paths.json`, `ReEX/Media/`, `Artwork/`, `Lyrics/`, `Data/`, `Backup/`).
  - Uncompressed full ZIP & JSON backup/restore preserving track-creator links, playlists, folders, artwork, lyrics, and stats.
  - Direct HTTP, HLS (`.m3u8`), and built-in generic `yt-dlp` (`ytdlp-apple`) media/playlist downloader with in-process FFmpegKit remuxing, split video+audio merging, AVPlayer H.264 compatibility checks, and optional Netscape `cookies.txt` authentication.
- **Re:watch**:
  - Local and remote HTTP/HLS video player with WebVTT (`.vtt`) subtitles, episode queue, playback progress persistence, and FFmpegKit `.mkv`/`.webm` remuxing.
  - Resumable background HTTP Range & HLS downloads.
- **Re:ZIP**:
  - Local and remote HTTP Range ZIP/CBZ reader with library organization, reading saves, and optional biometric/passcode lock.
- **Re:volver**:
  - Multi-tab WKWebView browser with UserScripts (`*.user.js`), PocketDev inspector, JS patches, APIWatcher, WebAuthn Passkey support, and background `URLSession` downloads.
- **Re:voice**:
  - Dual-slot WebRTC audio mixer with BGM/SFX injection and cross-slot PCM bridging.
- **Extensible Plugin Architecture**:
  - Added `Sources/Extensions/ReEXExtensionPoints.swift` (`ReEXMediaResolverPlugin`, `ReEXCatalogProviderPlugin`, `ReEXBrowserExtensionPlugin`) and automatic `ReEXCustomExtensionBootstrap` discovery for out-of-tree local extensions.
