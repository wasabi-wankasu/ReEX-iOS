# Contributing to Re:EX

Thank you for your interest in contributing to **Re:EX (`ReEX-iOS`)**!

## Guidelines

1. **Keep the Core Platform-Agnostic**:
   - Do not submit site-specific scrapers, proprietary API specifications, hardcoded third-party credentials, or DRM-bypassing code.
   - If you want to build custom integrations, use the extension protocols in `Sources/Extensions/ReEXExtensionPoints.swift`.
2. **Code Style**:
   - Follow standard Swift / SwiftUI conventions and keep main-thread UI code annotated with `@MainActor`.
   - Include the MIT copyright header at the top of any new `.swift` file:
     ```swift
     // Copyright (c) 2026 wasabi-wankasu
     // Licensed under the MIT License. See LICENSE file in the project root for details.
     ```
3. **Pull Requests**:
   - Fork the repository and create a feature branch from `main`.
   - Ensure `xcodegen generate` and the GitHub Actions iOS build workflow pass cleanly.
   - Describe your changes and motivation clearly in the PR description.

## License

By contributing, you agree that your contributions will be licensed under the MIT License (see [LICENSE](LICENSE)).
