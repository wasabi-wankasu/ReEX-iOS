# Third-Party Licenses & Notices

Re:EX (`ReEX-iOS`) is licensed under the **MIT License** (see [LICENSE](LICENSE)).
When built into an iOS application bundle, it dynamically links against or optionally loads the following third-party open-source software components, each governed by its respective license.

---

## 1. FFmpegKit & FFmpeg

- **Project**: [FFmpegKit](https://github.com/arthenica/ffmpeg-kit) / prebuilt iOS full XCFrameworks ([`luthviar/ffmpeg-kit-ios-full`](https://github.com/luthviar/ffmpeg-kit-ios-full))
- **Upstream Multimedia Engine**: [FFmpeg](https://ffmpeg.org/)
- **License**: GNU Lesser General Public License v3.0 (LGPL-3.0) (with optional codec libraries governed by their respective open-source licenses; verify the specific prebuilt XCFramework binary configuration if redistributing compiled IPAs)
- **Integration**:
  - Not committed to this repository; downloaded at build time into `Vendor/ffmpegkit/` (ignored via `.gitignore`).
  - Configured in `project.yml` as dynamically embedded XCFrameworks (`embed: true` when dynamic) so end users can relink or replace the FFmpegKit libraries in compliance with LGPL-3.0.
  - Full LGPL-3.0 license text: https://www.gnu.org/licenses/lgpl-3.0.en.html

## 2. ytdlp-apple, yt-dlp, and Embedded CPython

- **Swift Package Wrapper**: [Catlyn-Lab/ytdlp-apple](https://github.com/Catlyn-Lab/ytdlp-apple) (MIT License)
- **Media Extractor Engine**: [yt-dlp](https://github.com/yt-dlp/yt-dlp) (**The Unlicense** / Public Domain)
- **Embedded Python Runtime**: [CPython](https://www.python.org/) (**Python Software Foundation License Version 2**, PSF-2.0)
- **Integration**:
  - Resolved via Swift Package Manager in `project.yml` and embedded at build time via `install-python.sh`.
  - Used purely as a generic, site-agnostic URL extraction backend (`Sources/Services/YTDLPBackend.swift`) alongside FFmpegKit for in-process remuxing and format conversion.

## 3. Eruda (Optional On-Demand In-Browser DevTools)

- **Project**: [Eruda](https://github.com/liriliri/eruda)
- **License**: MIT License
- **Integration**:
  - Not bundled in the repository. Loaded on demand over HTTPS (`https://cdn.jsdelivr.net/npm/eruda`) only when a user explicitly invokes the Eruda console action inside Re:volver PocketDev.

## 4. LRCLIB Public Lyrics API (Optional Runtime Request)

- **Project**: [LRCLIB](https://lrclib.net/)
- **Integration**:
  - Optionally queried at runtime when automatic synced lyrics lookup is enabled by the user. Local `.lrc` files stored under `ReEX/Lyrics/` are always preferred offline.

## 5. Apple Platform Frameworks

- Re:EX uses standard Apple iOS SDK frameworks (`SwiftUI`, `SwiftData`, `AVFoundation`, `AVKit`, `WebKit`, `AuthenticationServices`, `LocalAuthentication`, `CryptoKit`, `Compression`, `MediaPlayer`, `PhotosUI`, `UniformTypeIdentifiers`, `Network`), governed by Apple's SDK license terms.
