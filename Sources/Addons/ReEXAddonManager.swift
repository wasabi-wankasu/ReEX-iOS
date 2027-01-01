// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import Foundation
import SwiftUI

/// Manages dynamic `.reexpack` add-on packs stored in `Documents/Addons/` (and imported from Files / Share Sheet).
/// Registers and unregisters generic browser & catalog runtimes live without requiring app rebuilds.
@MainActor
final class ReEXAddonManager: ObservableObject {
    static let shared = ReEXAddonManager()

    @Published private(set) var installedAddons: [InstalledReEXAddon] = []

    private var addonsDir: URL {
        let dir = AppPathConfig.shared.directoryURL(for: .reexAddons)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private var indexFileURL: URL {
        addonsDir.appendingPathComponent("installed_addons.json")
    }

    private init() {
        loadAndActivateAll()
    }

    func loadAndActivateAll() {
        if let data = try? Data(contentsOf: indexFileURL),
           let saved = try? JSONDecoder().decode([InstalledReEXAddon].self, from: data) {
            installedAddons = saved
        }
        // Also scan any dropped .reexpack files inside Documents/Addons/
        scanAddonsDirectoryForNewPacks()
        syncAllWithExtensionRegistry()
    }

    /// Imports either a single `ReEXAddonManifest` or a multi-pack `ReEXAddonBundle` from a `.reexpack` or `.json` file.
    @discardableResult
    func importPackFile(from url: URL) throws -> [InstalledReEXAddon] {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }

        let data = try Data(contentsOf: url)
        return try importPackData(data, sourceFileName: url.lastPathComponent)
    }

    @discardableResult
    func importPackData(_ data: Data, sourceFileName: String) throws -> [InstalledReEXAddon] {
        let decoder = JSONDecoder()
        let manifests: [ReEXAddonManifest]
        if let bundle = try? decoder.decode(ReEXAddonBundle.self, from: data), !bundle.addons.isEmpty {
            manifests = bundle.addons
        } else if let single = try? decoder.decode(ReEXAddonManifest.self, from: data) {
            manifests = [single]
        } else {
            throw NSError(
                domain: "ReEXAddonManager",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "有効な .reexpack フォーマットではありません"]
            )
        }

        // Persist a clean copy inside Documents/Addons/
        let copiedFile = addonsDir.appendingPathComponent(sourceFileName)
        if !FileManager.default.fileExists(atPath: copiedFile.path) {
            try? data.write(to: copiedFile, options: .atomic)
        }

        var imported: [InstalledReEXAddon] = []
        for manifest in manifests {
            if let existingIdx = installedAddons.firstIndex(where: { $0.id == manifest.id }) {
                let wasEnabled = installedAddons[existingIdx].isEnabled
                installedAddons[existingIdx] = InstalledReEXAddon(
                    manifest: manifest,
                    isEnabled: wasEnabled,
                    installedAt: Date(),
                    sourceFileName: sourceFileName
                )
                imported.append(installedAddons[existingIdx])
            } else {
                let rec = InstalledReEXAddon(
                    manifest: manifest,
                    isEnabled: manifest.enabledByDefault,
                    installedAt: Date(),
                    sourceFileName: sourceFileName
                )
                installedAddons.append(rec)
                imported.append(rec)
            }
        }

        persistIndex()
        syncAllWithExtensionRegistry()
        return imported
    }

    func setEnabled(_ enabled: Bool, for addonID: String) {
        guard let idx = installedAddons.firstIndex(where: { $0.id == addonID }) else { return }
        installedAddons[idx].isEnabled = enabled
        persistIndex()
        syncAllWithExtensionRegistry()
    }

    func removeAddon(id addonID: String) {
        guard let idx = installedAddons.firstIndex(where: { $0.id == addonID }) else { return }
        let removed = installedAddons.remove(at: idx)
        unregisterPlugin(for: removed.manifest)
        ReEXAddonCredentialsStore.delete(addonID: addonID)
        persistIndex()
    }

    func scanAddonsDirectoryForNewPacks() {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: addonsDir, includingPropertiesForKeys: nil) else { return }
        for item in items where item.pathExtension.lowercased() == "reexpack" {
            if let data = try? Data(contentsOf: item) {
                let decoder = JSONDecoder()
                let manifests: [ReEXAddonManifest]
                if let bundle = try? decoder.decode(ReEXAddonBundle.self, from: data) {
                    manifests = bundle.addons
                } else if let single = try? decoder.decode(ReEXAddonManifest.self, from: data) {
                    manifests = [single]
                } else {
                    continue
                }
                var changed = false
                for m in manifests where !installedAddons.contains(where: { $0.id == m.id }) {
                    installedAddons.append(InstalledReEXAddon(
                        manifest: m,
                        isEnabled: m.enabledByDefault,
                        installedAt: Date(),
                        sourceFileName: item.lastPathComponent
                    ))
                    changed = true
                }
                if changed { persistIndex() }
            }
        }
    }

    private func syncAllWithExtensionRegistry() {
        for item in installedAddons {
            if item.isEnabled {
                registerPlugin(for: item.manifest)
            } else {
                unregisterPlugin(for: item.manifest)
            }
        }
    }

    private func registerPlugin(for manifest: ReEXAddonManifest) {
        let registry = ReEXExtensionRegistry.shared
        switch manifest.kind {
        case .routeExtractor:
            if let cfg = manifest.routeExtractor {
                registry.register(browserExtension: GenericRouteExtractorBrowserPlugin(manifest: manifest, config: cfg))
            }
        case .galleryCollector:
            if let cfg = manifest.galleryCollector {
                registry.register(browserExtension: GenericGalleryCollectorBrowserPlugin(manifest: manifest, config: cfg))
            }
        case .remoteMediaHub:
            if let cfg = manifest.remoteMediaHub {
                registry.register(catalogProvider: GenericRemoteMediaHubCatalogPlugin(manifest: manifest, config: cfg))
            }
        case .remoteArchiveHub:
            if let cfg = manifest.remoteArchiveHub {
                registry.register(catalogProvider: GenericRemoteArchiveHubCatalogPlugin(manifest: manifest, config: cfg))
            }
        }
    }

    private func unregisterPlugin(for manifest: ReEXAddonManifest) {
        let registry = ReEXExtensionRegistry.shared
        switch manifest.kind {
        case .routeExtractor, .galleryCollector:
            registry.unregister(browserExtensionID: manifest.id)
        case .remoteMediaHub, .remoteArchiveHub:
            registry.unregister(catalogProviderID: manifest.id)
        }
    }

    private func persistIndex() {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(installedAddons) {
            try? data.write(to: indexFileURL, options: .atomic)
        }
    }
}
