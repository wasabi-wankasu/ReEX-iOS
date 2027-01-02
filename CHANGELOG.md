# Changelog

All notable changes to **Re:EX (`ReEX-iOS`)** will be documented in this file.

## [1.0.5] - 2027-01-02

### Added & Improved
- **Channel / Creator Avatar Auto-Fetch & Backfill** (`InnerTubeService.swift`, `CreatorJSONService.swift`, `LibraryMaintenanceService.swift`, `ReEXApp.swift`):
  - Automatically resolves and caches YouTube (InnerTube `browse` / channel `og:image` / artist fallback) and Niconico user avatars whenever creators are registered.
  - Auto-backfills missing avatars for existing creators passively on app launch and in full during Library "今すぐ修復" maintenance.
- **High-Speed Parallel Downloads & Zero-Reencode M4A Fast Copy** (`InnerTubeService.swift`, `YTDLPBackend.swift`, `DownloadManager.swift`):
  - Adds a pure-Swift parallel InnerTube stream race (`ANDROID_VR` / `IOS` / `TVHTML5_SIMPLY_EMBEDDED_PLAYER`) with 3-hour TTL cache & single-flight deduplication (`~0.25–0.5s` fresh, `0ms` when already streaming the track), bypassing Python `yt-dlp` startup latency.
  - Upgrades `NativeStreamingDownloader` to a 4-way parallel HTTP Range chunk downloader (`2.5 MB` chunks with per-chunk retry and live `MB/s` telemetry) to bypass single-connection CDN throttling.
  - Adds a `0.1s` zero-reencode direct M4A move path when downloading `.m4aBest` audio that is already AAC/M4A.
- **Instant Background Online Streaming & Prefetching** (`PlayerManager.swift`, `SearchHubView.swift`, `ArtistChannelView.swift`):
  - Uses the pure-Swift parallel stream resolver first (with automatic cache-busted fallback to `yt-dlp`) and wraps background / lock-screen stream resolution & video upgrades with `UIApplication.shared.beginBackgroundTask` so playback transitions never stall when locked or backgrounded.
  - Always prefetches & pre-warms `AVURLAsset` for the next track in the online queue for near-`0s` skipping and auto-advance; speculatively warms top search/channel results when Power Saver mode is OFF.
- **Smart Auto-Playlists in Library** (`LibraryView.swift`):
  - Adds dynamic auto-updating Smart Playlists (**よく聴く Top 25**, **最近追加した曲**, **お気に入り**) to both the Tracks strip and Playlists tab with instant Play / Shuffle and locked-folder isolation.

## [1.0.4] - 2027-01-02

### Added & Improved
- **Always-On-Top App Library Overlay Window** (`ReEXAppHub.swift`):
  - Moved the App Library right-edge handle and swipe-out drawer into a dedicated passthrough `UIWindow` (`windowLevel = .statusBar + 10`) so it stays above every sheet, `fullScreenCover`, full-screen video player, reader, and alert.
  - Swipe-only activation with 100% touch passthrough when closed (zero accidental taps) and preserves open sheets/full-player modals when switching modules.
- **Deep Battery & Thermal Optimization**:
  - **Cool 5.1ch Spatial Audio** (`SpatialAudioEngine.swift`, `SpatialAudioSheetView.swift`): Fast Padé soft-clipper, 64-sample block 8D trig caching, unused-stage bypass, 2-comb eco reverb, and widened 23ms CoreAudio IO buffer (`~4x` fewer real-time audio thread wakeups).
  - **10-Second Audio Idle Auto-Sleep** (`AudioEQEngine.swift`, `PlayerManager.swift`): Fully stops `AVAudioEngine` 10 seconds after pause for near-zero standby power draw while instantly resuming from the exact sample.
  - **WebView & Tab Power Saving** (`BrowserViewModel.swift`, `RevolverRootView.swift`, `ReTubeEngine.swift`, `ReTubeModule.swift`): Immediate `setAllMediaPlaybackSuspended(true)` on hidden WebViews/tabs, automatic sleep of inactive Re:volver tabs beyond the 2 most recent, and disabled silent feed auto-play thumbnail videos in Re:Tube.
  - **OLED Pure Black & Throttled Wakeups** (`Theme.swift`, `ReEXApp.swift`, `PlayerManager.swift`, `SettingsView.swift`): Switches to OLED `#000000` background in Power Saver mode, throttles progress observers (`1s`/`2s`) & foreground auto-sync (`5 min`), and adds an optional 720p cap for online video playback.
- **Compact Lock Screen Controls & Reliable Play/Pause** (`PlayerManager.swift`, `AppPreferences.swift`):
  - Explicitly enables all `MPRemoteCommandCenter` commands and syncs `MPNowPlayingInfoCenter.playbackState` on play/pause/resume so lock screen Play/Pause works reliably even after audio idle sleep.
  - Omits lock screen artwork by default (`hideLockScreenArtwork`, configurable in Settings) to prevent iOS from expanding artwork to full-screen on the lock screen.

## [1.0.3] - 2027-01-01

### Added & Improved
- **5.1ch Virtual Surround & Binaural Spatial Audio** (`SpatialAudioEngine.swift`, `SpatialAudioSheetView.swift`):
  - Allocation-free real-time 5.1ch virtual surround DSP (`FL / FR / C / LFE / SL / SR`), binaural HRTF crossfeed (ITD/ILD), Schroeder room reverb, 8D 360° auto-rotation, and soft-clipper limiter.
  - Works on BOTH local audio (`AVAudioEngine` custom `AUAudioUnit`) and local videos (`AVPlayer` + `MTAudioProcessingTap`), falling back to ultra-low-power `AVPlayer` whenever Spatial & EQ are OFF.
  - One-tap `5.1ch` button in `FullPlayerView` opens the visual virtual speaker sheet; long-press toggles ON/OFF immediately with HUD & haptics; persisted in `Documents/ReEX/Data/spatial.json`.
- **Hybrid Track Title Normalization & Batch Library Cleaner** (`TrackMetadataNormalizer.swift`, `TitleCleanupSheetView.swift`):
  - Strips promotional bracket noise (`【公式MV】`, `(Official Video)`, `4K`, etc.) while preserving meaningful tags (`feat.`, `Remix`, `Live`, `Acoustic`, `cover`, `歌ってみた`), separates Artist/Title, and cross-checks keyless official APIs (iTunes Search API, YT Music, MusicBrainz).
  - Keeps `MediaItem.originalTitle` for one-tap revert, auto-renames physical files under `Documents/ReEX/Media/` to match song titles, and adds a previewable batch cleaner in Settings.
- **Online Search Hub, Link Direct DL & External Music Importer** (`SearchHubView.swift`, `OnlineSearchService.swift`, `InnerTubeService.swift`, `StreamingImportService.swift`, `ExternalImportSheetView.swift`):
  - Restores clean OSS online search fixed to **YT Music / YouTube / ニコニコ動画** alongside Local search, artist channel browsing, and instant URL-detection direct download/playback in the search bar.
  - Adds 2-stage external playlist/track importer (fast HTML/oEmbed/JSON-LD + headless `WKWebView` fallback + text list paste) matching tracks to YT Music/YouTube while preserving original official titles/artists and auto-creating Re:EX playlists.
- **Generic `.reexpack` Add-on Pack Platform** (`ReEXAddonModels.swift`, `ReEXAddonManager.swift`, `AddonSettingsView.swift`, `Sources/Addons/Runtimes/`):
  - Import single or multi-pack `.reexpack` files directly from the iOS **Files** app (`Documents/Addons/` or tap-to-open) with zero rebuilds; per-addon credentials/URLs stay strictly on-device in Keychain.
  - Includes 4 lightweight, site-agnostic runtimes: Route Extractor (Re:volver), Gallery Collector with streaming ZIP & low-RAM frame-ZIP→GIF (Re:volver), Remote Media Hub (Re:watch), and Remote Archive Hub (Re:ZIP).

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
