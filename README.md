# Re:EX for iOS

An open-source, modular, offline-first media suite for iOS built with SwiftUI, SwiftData, AVFoundation, WebKit, and FFmpegKit.

Re:EX combines six tightly integrated workspaces under a unified App Hub (`org.reex.ios`), keeping all user libraries, scripts, bookmarks, lyrics, artwork, playback state, and backups stored as transparent, user-accessible files in the iOS **Files** app (`Documents/`).

---

## Included Modules

| Module | Description |
| --- | --- |
| **Re:EX** | Offline-first audio & video library player with 6-band real-time equalizer (`AVAudioEngine`), **5.1ch virtual surround & binaural spatial audio** (for both local music & MP4 videos), ReplayGain, synced `.lrc` lyrics, Picture-in-Picture, **hybrid song title normalization** (offline rules + iTunes / YT Music / MusicBrainz API + physical filename sync), **YT Music / YouTube / Niconico online search + external music playlist import**, parallel native HTTP/HLS + `yt-dlp` downloader, and full uncompressed ZIP / JSON backup & restore. |
| **Re:Tube** | Native-feeling video client with 5-tab navigation (Home, Shorts, Subscriptions, Library, 1-tap Re:EX Save), auto-hiding top header with inline search & speed toggle, double-tap ±seek HUD, long-press 2.0x boost, 2-finger pinch zoom (Fill/Fit), pull-to-refresh, Picture-in-Picture, SponsorBlock, Return YouTube Dislike, Passkey login, and smooth Shorts playback. |
| **Re:watch** | High-performance local & remote video player supporting `.mp4`, `.mov`, `.m3u8` (HLS), `.mkv` / `.webm` remuxing via FFmpegKit, WebVTT (`.vtt`) subtitles, episode queue, playback resume positions, and background HTTP Range / HLS downloads. |
| **Re:ZIP** | Offline & remote HTTP Range ZIP/CBZ archive reader with zero-extraction streaming, library organization, reading history, and optional passcode/biometric lock. |
| **Re:volver** | Power-user WKWebView browser featuring multi-tab management, Greasemonkey-compatible UserScripts (`*.user.js`), PocketDev inspector & JS patches, APIWatcher, WebAuthn Passkey support (`ASAuthorizationController` + Safari handoff), and `URLSession` background downloads that continue after app termination. |
| **Re:voice** | Dual-slot WebRTC browser audio mixer with Web Audio API microphone + BGM + custom SFX injection and cross-slot PCM audio bridging. |

---

## Design Principles

- **100% Transparent File Storage**: Every app stores its data in clean, customizable folders under `Documents/` (configured in `Documents/Paths.json`):
  - `ReEX/` — `Media/` (auto-synced with in-app folders), `Artwork/`, `Lyrics/` (`.lrc`), `Data/` (`library.json`, `playback.json`, `spatial.json`, `stats.json`, `cookies.txt`), `Import/`, `Backup/`
  - `Addons/` — Runtime `.reexpack` add-on packs (imported via Files app without rebuilding; credentials stored locally in Keychain)
  - `ReTube/` — `Data/` (player & enhancement settings)
  - `Revolver/` — `UserScripts/` (`*.user.js`), `Data/` (bookmarks, history, patches, settings), `Downloads/`
  - `ReZIP/` — `Library/`, `Saves/`, `Extract/`, `Data/`
  - `ReWatch/` — `Downloads/`, `Data/`
  - `ReVoice/` — `SFX/`, `Data/`
- **Battery & Thermal Conscious**: Suspends UI progress observers when views are hidden, prefers hardware-offloaded `AVPlayer` when EQ is off, and cleanly manages video surfaces in background.
- **Fast Generic Media Extraction**: Single-pass `yt-dlp` (`ytdlp-apple`) plan resolution (`Sources/Services/YTDLPBackend.swift`) combined with parallel native `URLSession` downloading (`Sources/Services/DownloadManager.swift`) and in-process FFmpegKit muxing/transcoding, without proprietary site-specific scrapers, private APIs, or hardcoded credentials.

---

## Building from Source

### Requirements
- macOS with Xcode 16+ (iOS 17.0 deployment target)
- [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`)
- FFmpegKit 6.0 iOS XCFrameworks placed in `Vendor/ffmpegkit/` (downloaded automatically by the GitHub Actions workflow)
- Swift Package Manager resolves `ytdlp-apple` (`Catlyn-Lab/ytdlp-apple`) automatically; the `postBuildScripts` phase embeds the Python runtime into `ReEX.app`.

### Local Build
```bash
# 1. Install XcodeGen
brew install xcodegen

# 2. Download FFmpegKit 6.0 XCFrameworks into Vendor/ffmpegkit/
mkdir -p Vendor/ffmpegkit
curl -fL "https://github.com/luthviar/ffmpeg-kit-ios-full/releases/download/6.0/ffmpeg-kit-ios-full.zip" -o /tmp/ffmpeg-kit-ios-full.zip
unzip -q /tmp/ffmpeg-kit-ios-full.zip -d /tmp/ffmpeg-kit-extracted
find /tmp/ffmpeg-kit-extracted -maxdepth 4 -type d -name "*.xcframework" -prune -exec mv {} Vendor/ffmpegkit/ \;

# 3. Generate ReEX.xcodeproj
xcodegen generate

# 4. Open in Xcode
open ReEX.xcodeproj
```

### Automated Unsigned IPA Build (GitHub Actions)
Pushes to `main`, version tags (`v*`), or manual `workflow_dispatch` triggers [`.github/workflows/build-ipa.yml`](.github/workflows/build-ipa.yml), which resolves `ytdlp-apple`, embeds Python and FFmpegKit, and uploads `ReEX.ipa` as a workflow artifact.

---

## Extension Points (Adding Custom Plugins Without Editing Core Files)

Re:EX exposes lightweight Swift protocols in [`Sources/Extensions/ReEXExtensionPoints.swift`](Sources/Extensions/ReEXExtensionPoints.swift):

- **`ReEXMediaResolverPlugin`** — Resolve custom URLs into playable/downloadable `ReEXResolvedMediaStream` objects (custom resolvers run before the built-in generic `yt-dlp` fallback).
- **`ReEXCatalogProviderPlugin`** — Add custom remote catalog sheets inside Re:watch, Re:ZIP, or Re:EX.
- **`ReEXBrowserExtensionPlugin`** — Inject custom toolbar actions and tools into Re:volver.

### Zero-Touch Local Bootstrap
The directory `Sources/Extensions/Custom/` is listed in `.gitignore`. To register your own private plugins without modifying any tracked files:

1. Create `Sources/Extensions/Custom/CustomBootstrap.swift`.
2. Define an `@objc(ReEXCustomExtensionBootstrap)` class conforming to `ReEXExtensionBootstrapper`:

```swift
import Foundation

@objc(ReEXCustomExtensionBootstrap)
final class ReEXCustomExtensionBootstrap: NSObject, ReEXExtensionBootstrapper {
    @MainActor
    static func registerAll() {
        let registry = ReEXExtensionRegistry.shared
        // registry.register(mediaResolver: MyCustomResolver())
        // registry.register(catalogProvider: MyCatalogProvider())
        // registry.register(browserExtension: MyBrowserTool())
    }
}
```

3. Run `xcodegen generate` — `ReEXApp` automatically discovers and invokes `ReEXCustomExtensionBootstrap` at launch.

---

## License

Copyright (c) 2026 wasabi-wankasu.
Released under the **MIT License**. See [LICENSE](LICENSE) and [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md) for details.
