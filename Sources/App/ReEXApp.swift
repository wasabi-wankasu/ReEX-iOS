// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import SwiftUI
import SwiftData
import UIKit

final class ReEXAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        if identifier == RevolverBackgroundDownloadManager.sessionIdentifier {
            RevolverBackgroundDownloadManager.shared.attachBackgroundCompletionHandler(completionHandler)
        } else {
            completionHandler()
        }
    }
}

@main
struct ReEXApp: App {
    @UIApplicationDelegateAdaptor(ReEXAppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase

    @StateObject private var playerManager = PlayerManager()
    @StateObject private var downloadManager = DownloadManager()
    @StateObject private var appRouter = AppRouter()
    @StateObject private var preferences = AppPreferences.shared
    @State private var lastForegroundSyncAt: Date = .distantPast

    let modelContainer: ModelContainer

    init() {
        _ = AppPathConfig.shared
        _ = RevolverBackgroundDownloadManager.shared
        ReEXExtensionRegistry.shared.loadOptionalExtensionsIfPresent()
        ReEXExtensionRegistry.shared.register(mediaResolver: YTDLPMediaResolverPlugin())
        _ = ReEXAddonManager.shared
        Self.cleanupTemporaryDirectory()
        DataFolderService.shared.ensureDirectoriesAndReadme()
        do {
            let schema = Schema([
                MediaItem.self,
                PlaylistItem.self,
                FolderItem.self,
                CreatorProfile.self,
                PlayHistoryEntry.self
            ])
            let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: false)
            self.modelContainer = try ModelContainer(for: schema, configurations: [config])
        } catch {
            fatalError("Failed to initialize SwiftData ModelContainer: \(error)")
        }
    }

    private static func cleanupTemporaryDirectory() {
        let fm = FileManager.default
        let tempDir = StoragePaths.tempDirectory
        if let items = try? fm.contentsOfDirectory(at: tempDir, includingPropertiesForKeys: nil) {
            for item in items {
                try? fm.removeItem(at: item)
            }
        }
    }

    var body: some Scene {
        WindowGroup {
            ReEXRootHubView()
                .environmentObject(playerManager)
                .environmentObject(downloadManager)
                .environmentObject(appRouter)
                .environmentObject(preferences)
                .tint(ReEXTheme.accent)
                .task {
                    playerManager.attachModelContext(modelContainer.mainContext)
                    downloadManager.attachModelContext(modelContainer.mainContext)
                    lastForegroundSyncAt = Date()
                    if let restored = DataFolderService.shared.autoRestoreFromBackupFolderIfNeeded(context: modelContainer.mainContext) {
                        ReEXToastManager.shared.show(restored.summaryText, icon: "arrow.counterclockwise.circle.fill")
                    }
                    DataFolderService.shared.startObservingPairingChanges(context: modelContainer.mainContext)
                    _ = LibraryMaintenanceService.shared.purgeExpiredTrash(context: modelContainer.mainContext)
                    _ = await DataFolderService.shared.syncDataFolders(context: modelContainer.mainContext)
                    _ = await LibraryMaintenanceService.shared.runDailyAutoRepairIfNeeded(context: modelContainer.mainContext)
                    _ = await CreatorJSONService.shared.backfillMissingCreatorAvatars(context: modelContainer.mainContext, maxCount: 8)
                    DataFolderService.shared.saveAutoBackupSnapshot(context: modelContainer.mainContext, force: true)
                }
                .onChange(of: scenePhase) { _, phase in
                    playerManager.isAppInForeground = (phase != .background)
                    if phase == .background {
                        playerManager.savePlaybackState()
                        DataFolderService.shared.saveAutoBackupSnapshot(context: modelContainer.mainContext, force: true)
                    } else if phase == .active {
                        let now = Date()
                        let minSyncInterval: TimeInterval = AppPreferences.shared.powerSaverModeEnabled ? 300 : 60
                        if now.timeIntervalSince(lastForegroundSyncAt) >= minSyncInterval {
                            lastForegroundSyncAt = now
                            Task {
                                _ = await DataFolderService.shared.syncDataFolders(context: modelContainer.mainContext)
                                _ = await LibraryMaintenanceService.shared.runDailyAutoRepairIfNeeded(context: modelContainer.mainContext)
                            }
                        }
                    }
                }
                .onOpenURL { url in
                    let scheme = url.scheme?.lowercased()
                    let ext = url.pathExtension.lowercased()
                    if url.isFileURL && ext == "reexpack" {
                        do {
                            let imported = try ReEXAddonManager.shared.importPackFile(from: url)
                            let names = imported.map(\.manifest.name).joined(separator: ", ")
                            ReEXToastManager.shared.show("追加コンテンツを読み込みました (\(imported.count)件): \(names)", icon: "puzzlepiece.extension.fill")
                        } catch {
                            ReEXToastManager.shared.show("パック読み込み失敗: \(error.localizedDescription)", icon: "exclamationmark.triangle.fill")
                        }
                        return
                    }
                    if url.isFileURL && ext == "json" {
                        if let imported = try? ReEXAddonManager.shared.importPackFile(from: url), !imported.isEmpty {
                            let names = imported.map(\.manifest.name).joined(separator: ", ")
                            ReEXToastManager.shared.show("追加コンテンツを読み込みました (\(imported.count)件): \(names)", icon: "puzzlepiece.extension.fill")
                            return
                        }
                        AppHubManager.shared.switchToModule(AppHubManager.coreReEXID)
                        do {
                            let report = try CreatorJSONService.shared.importLibraryJSON(
                                from: url,
                                context: modelContainer.mainContext
                            )
                            DataFolderService.shared.saveAutoBackupSnapshot(context: modelContainer.mainContext, force: true)
                            ReEXToastManager.shared.show(report.summaryText, icon: "checkmark.circle.fill")
                        } catch {
                            ReEXToastManager.shared.show("JSON復元失敗: \(error.localizedDescription)", icon: "exclamationmark.triangle.fill")
                        }
                        return
                    }
                    if url.isFileURL && ext == "zip" && FullBackupArchiveService.isReEXBackupArchive(url: url) {
                        AppHubManager.shared.switchToModule(AppHubManager.coreReEXID)
                        ReEXToastManager.shared.show("バックアップZIPを復元中...", icon: "archivebox.fill")
                        Task {
                            do {
                                let report = try await FullBackupArchiveService.shared.importFullBackupArchive(
                                    from: url,
                                    context: modelContainer.mainContext
                                ) { _ in }
                                ReEXToastManager.shared.show(report.summaryText, icon: "checkmark.circle.fill")
                            } catch {
                                ReEXToastManager.shared.show("ZIP復元失敗: \(error.localizedDescription)", icon: "exclamationmark.triangle.fill")
                            }
                        }
                        return
                    }
                    if scheme == "rezip" || ext == "zip" {
                        AppHubManager.shared.switchToModule(ReZIPIntegratedModule.moduleID)
                        ReZIPModuleBridge.shared.handleIncomingURL(url)
                        return
                    }
                    if url.isFileURL && ["mkv", "m3u8", "webm", "avi", "ts", "mts", "m2ts"].contains(ext) {
                        AppHubManager.shared.switchToModule(ReWatchIntegratedModule.moduleID)
                        ReWatchStore.shared.addLocalFiles([url], autoPlayFirst: true)
                        return
                    }
                    AppHubManager.shared.switchToModule(AppHubManager.coreReEXID)
                    appRouter.handleIncomingURL(
                        url,
                        context: modelContainer.mainContext,
                        player: playerManager
                    )
                }
        }
        .modelContainer(modelContainer)
    }
}

@MainActor
final class AppRouter: ObservableObject {
    enum Tab: Hashable {
        case home
        case search
        case library
    }

    @Published var selectedTab: Tab = .home
    @Published var incomingSharedURL: String = ""
    @Published var showFullPlayer: Bool = false

    // Top-pinned sheet destinations
    @Published var showDownloadSheet: Bool = false
    @Published var showStatsSheet: Bool = false
    @Published var showSettingsSheet: Bool = false
    @Published var showBrowserSheet: Bool = false

    /// Handles extensible `reex://` deep links (`open?url=`, `import`, `play?uid=`) and direct HTTP(S) URLs.
    func handleIncomingURL(_ url: URL, context: ModelContext? = nil, player: PlayerManager? = nil) {
        if url.scheme?.lowercased() == "reex" {
            let host = url.host?.lowercased() ?? ""
            let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)

            if host == "import" {
                if let context {
                    Task {
                        _ = await DataFolderService.shared.syncDataFolders(context: context)
                    }
                }
                selectedTab = .library
                return
            }

            if host == "play",
               let uid = comps?.queryItems?.first(where: { $0.name == "uid" })?.value,
               !uid.isEmpty,
               let context,
               let player {
                let desc = FetchDescriptor<MediaItem>(predicate: #Predicate { $0.uid == uid })
                if let track = try? context.fetch(desc).first {
                    player.play(track: track)
                    showFullPlayer = true
                }
                return
            }

            if let shared = comps?.queryItems?.first(where: { $0.name == "url" })?.value,
               !shared.isEmpty {
                incomingSharedURL = shared
                selectedTab = .search
                showDownloadSheet = true
                return
            }
        }
        if let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
            incomingSharedURL = url.absoluteString
            selectedTab = .search
            showDownloadSheet = true
        }
    }
}
