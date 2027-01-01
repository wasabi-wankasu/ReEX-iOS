# Changelog

All notable changes to **Re:EX (`ReEX-iOS`)** will be documented in this file.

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
