// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import SwiftUI
import UIKit

@MainActor
final class ReaderViewModel: ObservableObject {
    @Published var settings: AppSettings {
        didSet { StorageManager.shared.saveSettings(settings) }
    }

    // 本棚状態（リーダーを閉じても開いていたフォルダ・タブを維持）
    @Published var currentFolderURL: URL = StorageManager.shared.libraryDir
    @Published var selectedHomeTab: Int = 0
    @Published var libraryWorks: [LibraryWork] = []
    @Published var extractWorks: [LibraryWork] = []
    @Published var remoteBookmarks: [RemoteBookmark] = []
    @Published var saveRecords: [SaveRecord] = []

    // SDカード / 外部フォルダ直読み状態（本体コピーなしで直接ZIP・フォルダを閲覧）
    @Published var sdRootURL: URL? = nil
    @Published var currentSDFolderURL: URL? = nil
    @Published var sdItems: [LibraryWork] = []
    private var activeSDScopedRoot: URL? = nil
    private let sdBookmarkKey = "rezip_sd_card_root_bookmark_v1"

    // リーダー状態
    @Published var isReaderPresented: Bool = false
    @Published var currentWorkKey: String = ""
    @Published var currentWorkTitle: String = ""
    @Published var currentExtractSourceURL: URL? = nil // 参照開き（Extract）中なら非nil → 解凍(Library移動)ボタンを表示
    @Published var chapters: [ChapterItem] = []
    @Published var currentChapterIndex: Int = 0
    @Published var activeChapterID: UUID? = nil

    // ページ状態（現在の話のみ保持＋先読みキャッシュ）
    @Published var pageCount: Int = 0
    @Published var currentPageIndex: Int = 0
    @Published var isVerticalMode: Bool = false
    @Published var pageImages: [Int: UIImage] = [:]
    private var currentChapterPageData: [Data] = []
    private var currentChapterPageURLs: [URL] = []

    // 編集・Undo
    @Published var undoStack: [ChapterSnapshot] = []

    // ステータス・進捗・トースト・共有
    @Published var isBusy: Bool = false
    @Published var busyMessage: String = ""
    @Published var busyProgress: Double? = nil

    // 他の作品を読んでいても進むバックグラウンドダウンロード状態
    @Published var bgDownloadMessage: String? = nil
    @Published var bgDownloadProgress: Double? = nil
    @Published var bgDownloadPendingCount: Int = 0
    private var bgDownloadQueue: [() async -> Void] = []
    private var isProcessingBgDownloads: Bool = false
    @Published var errorMessage: String? = nil
    @Published var toastMessage: String? = nil
    @Published var shareFileURL: URL? = nil

    private let maxUndo = 20
    private let flatChunkPages = 20
    private var toastTask: Task<Void, Never>?

    init() {
        self.settings = StorageManager.shared.loadSettings()
        restoreExternalSDFolderIfSaved()
        refreshAllLists()
    }

    func refreshAllLists() {
        libraryWorks = StorageManager.shared.listWorks(in: StorageManager.shared.libraryDir)
        extractWorks = StorageManager.shared.listWorks(in: StorageManager.shared.extractDir)
        remoteBookmarks = StorageManager.shared.listRemoteBookmarks()
        saveRecords = StorageManager.shared.listSaves()
        reloadSDItems()
    }

    func showToast(_ message: String) {
        toastTask?.cancel()
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
            toastMessage = message
        }
        toastTask = Task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.25)) {
                toastMessage = nil
            }
        }
    }

    // MARK: - 外部URL / ファイルアプリ / rezip:// 連携ハンドラ

    func handleIncomingURL(_ url: URL) {
        if url.scheme?.lowercased() == "rezip" {
            handleCustomScheme(url)
            return
        }
        if url.isFileURL {
            Task {
                await openExternalFiles(urls: [url], stageToExtractFirst: true)
            }
        }
    }

    private func handleCustomScheme(_ url: URL) {
        guard let comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return }
        let params = Dictionary(
            (comps.queryItems ?? []).map { ($0.name.lowercased(), $0.value ?? "") },
            uniquingKeysWith: { _, last in last }
        )
        if let api = params["api"], !api.isEmpty {
            settings.apiBaseURL = api.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        }
        let downloadMode = (params["mode"]?.lowercased() == "download")
        if let job = params["job"], !job.isEmpty {
            Task { await openRemoteInput(job, downloadToLibrary: downloadMode) }
        } else if let target = params["url"], !target.isEmpty {
            Task { await openRemoteInput(target, downloadToLibrary: downloadMode) }
        }
    }

    // MARK: - ローカル作品を開く（ライブラリ / 解凍 / 外部選択）

    func openExternalFiles(urls: [URL], stageToExtractFirst: Bool) async {
        let zipURLs = urls.filter { $0.pathExtension.lowercased() == "zip" }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        let jsonURLs = urls.filter { $0.pathExtension.lowercased() == "json" }

        guard !zipURLs.isEmpty else {
            if !jsonURLs.isEmpty {
                errorMessage = "JSON だけでなく、対象の ZIP ファイルも一緒に選択してください。"
            }
            return
        }

        isBusy = true
        busyProgress = nil
        busyMessage = "解凍フォルダへ配置中..."
        errorMessage = nil

        do {
            let externalSaves = parseExternalSaves(from: jsonURLs)
            let workKey = StorageManager.shared.deriveWorkKey(from: zipURLs.map { $0.lastPathComponent })

            if stageToExtractFirst {
                let stagedFolder = try StorageManager.shared.stageToExtract(sourceURLs: zipURLs, workTitle: workKey)
                refreshAllLists()
                try await openLocalWorkURL(
                    stagedFolder,
                    workKey: workKey,
                    workTitle: workKey,
                    isExtractWork: true,
                    externalSaves: externalSaves
                )
            } else {
                let libFolder = try StorageManager.shared.createLibraryWorkFolder(name: workKey)
                for src in zipURLs {
                    let scoped = src.startAccessingSecurityScopedResource()
                    defer { if scoped { src.stopAccessingSecurityScopedResource() } }
                    let dst = libFolder.appendingPathComponent(src.lastPathComponent)
                    if !FileManager.default.fileExists(atPath: dst.path) {
                        try FileManager.default.copyItem(at: src, to: dst)
                    }
                }
                refreshAllLists()
                try await openLocalWorkURL(
                    libFolder,
                    workKey: workKey,
                    workTitle: workKey,
                    isExtractWork: false,
                    externalSaves: externalSaves
                )
            }
        } catch {
            errorMessage = "読み込み失敗: \(error.localizedDescription)"
        }
        isBusy = false
    }

    // MARK: - SDカード直読み（コピー不要マウント）＆複数選択保存（本体 / SD）

    func mountExternalSDFolder(_ folderURL: URL) {
        if let prev = activeSDScopedRoot, prev != folderURL {
            prev.stopAccessingSecurityScopedResource()
            activeSDScopedRoot = nil
        }
        if folderURL.startAccessingSecurityScopedResource() {
            activeSDScopedRoot = folderURL
        }
        if let bookmark = try? folderURL.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
            UserDefaults.standard.set(bookmark, forKey: sdBookmarkKey)
        }
        sdRootURL = folderURL
        currentSDFolderURL = folderURL
        reloadSDItems()
        showToast("SDカード「\(folderURL.lastPathComponent)」を直読み接続しました")
    }

    func restoreExternalSDFolderIfSaved() {
        guard let data = UserDefaults.standard.data(forKey: sdBookmarkKey) else { return }
        var isStale = false
        guard let resolved = try? URL(
            resolvingBookmarkData: data,
            options: [],
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        ) else { return }
        if resolved.startAccessingSecurityScopedResource() {
            activeSDScopedRoot = resolved
        }
        if isStale, let fresh = try? resolved.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
            UserDefaults.standard.set(fresh, forKey: sdBookmarkKey)
        }
        if FileManager.default.fileExists(atPath: resolved.path) {
            sdRootURL = resolved
            if currentSDFolderURL == nil {
                currentSDFolderURL = resolved
            }
        }
    }

    func unmountExternalSDFolder() {
        if let prev = activeSDScopedRoot {
            prev.stopAccessingSecurityScopedResource()
            activeSDScopedRoot = nil
        }
        UserDefaults.standard.removeObject(forKey: sdBookmarkKey)
        sdRootURL = nil
        currentSDFolderURL = nil
        sdItems = []
        showToast("SDカードの接続を解除しました")
    }

    func reloadSDItems() {
        guard let dir = currentSDFolderURL ?? sdRootURL else {
            sdItems = []
            return
        }
        if FileManager.default.fileExists(atPath: dir.path) {
            sdItems = StorageManager.shared.listWorks(in: dir)
        } else {
            sdItems = []
        }
    }

    /// 複数選択したファイルを本体ライブラリ または SDカード（指定フォルダ）へ保存する
    func importMultipleFiles(_ urls: [URL], destinationDir: URL, destinationLabel: String) async {
        guard !urls.isEmpty else { return }
        isBusy = true
        busyProgress = 0
        busyMessage = "\(destinationLabel)へ保存中..."
        errorMessage = nil

        let fm = FileManager.default
        let destScoped = destinationDir.startAccessingSecurityScopedResource()
        defer { if destScoped { destinationDir.stopAccessingSecurityScopedResource() } }

        var saved = 0
        var skipped = 0
        let total = urls.count
        for (idx, src) in urls.enumerated() {
            busyProgress = Double(idx) / Double(max(1, total))
            busyMessage = "\(destinationLabel)へ保存中 (\(idx + 1)/\(total))..."
            let srcScoped = src.startAccessingSecurityScopedResource()
            defer { if srcScoped { src.stopAccessingSecurityScopedResource() } }

            let dst = destinationDir.appendingPathComponent(src.lastPathComponent)
            if fm.fileExists(atPath: dst.path) {
                skipped += 1
                continue
            }
            do {
                try fm.copyItem(at: src, to: dst)
                saved += 1
            } catch {
                errorMessage = "保存失敗 (\(src.lastPathComponent)): \(error.localizedDescription)"
            }
        }

        isBusy = false
        busyProgress = nil
        refreshAllLists()
        if saved > 0 {
            let skipNote = skipped > 0 ? "（重複 \(skipped)件スキップ）" : ""
            showToast("\(destinationLabel)へ \(saved)件 保存しました\(skipNote)")
        } else if skipped > 0 {
            showToast("すべて既に存在するためスキップしました")
        }
    }

    /// ライブラリ等で複数選択した作品を SDカードへコピー保存する
    func exportWorksToSDCard(_ works: [LibraryWork], destinationDir: URL) async {
        guard !works.isEmpty else { return }
        isBusy = true
        busyProgress = 0
        busyMessage = "SDカードへ保存中..."
        errorMessage = nil

        let fm = FileManager.default
        let destScoped = destinationDir.startAccessingSecurityScopedResource()
        defer { if destScoped { destinationDir.stopAccessingSecurityScopedResource() } }

        var saved = 0
        var skipped = 0
        let total = works.count
        for (idx, w) in works.enumerated() {
            busyProgress = Double(idx) / Double(max(1, total))
            busyMessage = "SDカードへ保存中 (\(idx + 1)/\(total))..."
            let dst = destinationDir.appendingPathComponent(w.url.lastPathComponent)
            if fm.fileExists(atPath: dst.path) {
                skipped += 1
                continue
            }
            do {
                try fm.copyItem(at: w.url, to: dst)
                saved += 1
            } catch {
                errorMessage = "SD保存失敗 (\(w.name)): \(error.localizedDescription)"
            }
        }

        isBusy = false
        busyProgress = nil
        reloadSDItems()
        if saved > 0 {
            let skipNote = skipped > 0 ? "（重複 \(skipped)件スキップ）" : ""
            showToast("SDカードへ \(saved)件 保存しました\(skipNote)")
        } else if skipped > 0 {
            showToast("すべて既にSDカードに存在します")
        }
    }

    func openLibraryWork(_ work: LibraryWork, isExtract: Bool, siblingContextFolder: URL? = nil) async {
        isBusy = true
        busyProgress = nil
        busyMessage = "\(work.name) の目次を読み込み中..."
        errorMessage = nil
        do {
            // 同フォルダ内にある兄弟の話（サブフォルダが混在していても同階層の話のみ）をまとめて1つの目次にする
            if let parentDir = siblingContextFolder, !work.isDirectory || StorageManager.shared.containsDirectImages(in: work.url) {
                let targetPath = work.url.standardizedFileURL.path
                let (builtChapters, initialIdx) = try await Task.detached(priority: .userInitiated) {
                    try Self.buildSiblingChapters(in: parentDir, selectedPath: targetPath)
                }.value

                if !builtChapters.isEmpty {
                    let isRoot = parentDir.standardizedFileURL.path == StorageManager.shared.libraryDir.standardizedFileURL.path
                    let title = isRoot ? work.name : parentDir.lastPathComponent
                    currentExtractSourceURL = isExtract ? work.url : nil
                    await startReader(
                        chapters: builtChapters,
                        workKey: title,
                        workTitle: title,
                        externalSaves: [],
                        explicitStartChapterIndex: initialIdx
                    )
                    isBusy = false
                    return
                }
            }

            try await openLocalWorkURL(
                work.url,
                workKey: work.name,
                workTitle: work.name,
                isExtractWork: isExtract,
                externalSaves: []
            )
        } catch {
            errorMessage = "読み込み失敗: \(error.localizedDescription)"
        }
        isBusy = false
    }

    private func openLocalWorkURL(
        _ url: URL,
        workKey: String,
        workTitle: String,
        isExtractWork: Bool,
        externalSaves: [SaveRecord]
    ) async throws {
        let builtChapters = try await Task.detached(priority: .userInitiated) {
            try Self.buildChaptersFromLocalURL(url)
        }.value

        guard !builtChapters.isEmpty else {
            throw ZipEngineError.ioFailed("表示できる画像・ZIP が見つかりませんでした")
        }

        currentExtractSourceURL = isExtractWork ? url : nil
        await startReader(
            chapters: builtChapters,
            workKey: workKey,
            workTitle: workTitle,
            externalSaves: externalSaves
        )
    }

    /// 同じフォルダ内にある「話」（ZIP および直下に画像を持つ話フォルダ）をまとめて1つの目次にする
    /// （途中にサブフォルダがあっても無視して同階層の話を統一目次にまとめる）
    nonisolated private static func buildSiblingChapters(in parentDir: URL, selectedPath: String) throws -> ([ChapterItem], Int?) {
        let fm = FileManager.default
        let children = try fm.contentsOfDirectory(
            at: parentDir,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ).sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }

        var result: [ChapterItem] = []
        var matchedIndex: Int? = nil

        for child in children {
            let isDir = (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            let isSelected = child.standardizedFileURL.path == selectedPath

            if !isDir && child.pathExtension.lowercased() == "zip" {
                let startIdx = result.count
                let items = try buildChaptersFromSingleZip(child)
                result.append(contentsOf: items)
                if isSelected && !items.isEmpty {
                    matchedIndex = startIdx
                }
            } else if isDir {
                // 直下に画像を持つフォルダのみ「話」として同じ目次に含める（別作品の入れ子フォルダは除外）
                let subItems = (try? fm.contentsOfDirectory(at: child, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
                if subItems.contains(where: { ZipEngine.isImagePath($0.lastPathComponent) }) {
                    if isSelected { matchedIndex = result.count }
                    result.append(ChapterItem(name: child.lastPathComponent, source: .localImageDirectory(url: child)))
                }
            }
        }
        return (result, matchedIndex)
    }

    nonisolated private static func buildChaptersFromLocalURL(_ url: URL) throws -> [ChapterItem] {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return [] }

        if isDir.boolValue {
            let children = try fm.contentsOfDirectory(
                at: url,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ).sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }

            // 直下に画像があれば単体話フォルダ
            if children.contains(where: { ZipEngine.isImagePath($0.lastPathComponent) }) {
                return [ChapterItem(name: url.lastPathComponent, source: .localImageDirectory(url: url))]
            }

            // 同階層の ZIP と直下画像フォルダをまとめて同じ目次に結合（サブフォルダ混在にも対応）
            let (siblingItems, _) = try buildSiblingChapters(in: url, selectedPath: "")
            if !siblingItems.isEmpty {
                return siblingItems
            }
            return []
        } else {
            return try buildChaptersFromSingleZip(url)
        }
    }

    nonisolated private static func buildChaptersFromSingleZip(_ zipURL: URL) throws -> [ChapterItem] {
        let entries = try ZipEngine.parseLocalDirectory(url: zipURL)
            .filter { !ZipEngine.isIgnoredPath($0.name) }

        let nestedZips = entries
            .filter { $0.name.lowercased().hasSuffix(".zip") }
            .sorted {
                ($0.name as NSString).lastPathComponent.localizedStandardCompare(($1.name as NSString).lastPathComponent) == .orderedAscending
            }

        if !nestedZips.isEmpty {
            return nestedZips.map { entry in
                ChapterItem(
                    name: (entry.name as NSString).lastPathComponent,
                    source: .localNestedEntry(containerURL: zipURL, entry: entry)
                )
            }
        }

        return [ChapterItem(name: zipURL.lastPathComponent, source: .localZipFile(url: zipURL))]
    }

    /// 解凍フォルダの作品を解体してライブラリへ整理（- / 全区切り・話ZIP展開・元ZIP削除）
    func moveCurrentExtractToLibrary(customName: String? = nil) {
        guard let extractURL = currentExtractSourceURL else { return }
        Task {
            isBusy = true
            busyProgress = nil
            busyMessage = "解体してライブラリへ整理中..."
            do {
                let targetDir = try await Task.detached(priority: .userInitiated) {
                    try StorageManager.shared.disassembleSingleTarget(extractURL)
                }.value
                currentExtractSourceURL = nil
                currentWorkTitle = targetDir.lastPathComponent
                currentWorkKey = targetDir.lastPathComponent
                refreshAllLists()
                let keepIndex = currentChapterIndex
                let keepPage = currentPageIndex
                if let rebuilt = try? Self.buildChaptersFromLocalURL(targetDir), !rebuilt.isEmpty {
                    self.chapters = rebuilt
                    let idx = min(keepIndex, rebuilt.count - 1)
                    self.currentChapterIndex = idx
                    self.activeChapterID = rebuilt[idx].id
                    self.currentPageIndex = keepPage
                }
                showToast("ライブラリ「\(targetDir.lastPathComponent)」へ解体・移動しました")
            } catch {
                errorMessage = "解体失敗: \(error.localizedDescription)"
            }
            isBusy = false
        }
    }

    func disassembleAllExtract() async {
        isBusy = true
        busyProgress = nil
        busyMessage = "解凍フォルダ内の ZIP を一括解体中..."
        do {
            let count = try await Task.detached(priority: .userInitiated) {
                try StorageManager.shared.disassembleAllInExtract()
            }.value
            refreshAllLists()
            showToast("\(count)件の ZIP をライブラリへ解体しました")
        } catch {
            errorMessage = "一括解体エラー: \(error.localizedDescription)"
        }
        isBusy = false
    }

    func disassembleSingleExtractWork(_ url: URL) async {
        isBusy = true
        busyProgress = nil
        busyMessage = "\(url.lastPathComponent) を解体中..."
        do {
            let dest = try await Task.detached(priority: .userInitiated) {
                try StorageManager.shared.disassembleSingleTarget(url)
            }.value
            refreshAllLists()
            showToast("「\(dest.lastPathComponent)」へ解体しました")
        } catch {
            errorMessage = "解体エラー: \(error.localizedDescription)"
        }
        isBusy = false
    }

    // MARK: - リモート作品（閲覧のみ / ダウンロード選択）

    // MARK: - バックグラウンドダウンロードキュー（閲覧をブロックしない）

    func enqueueBackgroundDownload(_ job: @escaping () async -> Void) {
        bgDownloadQueue.append(job)
        bgDownloadPendingCount = bgDownloadQueue.count + (isProcessingBgDownloads ? 1 : 0)
        guard !isProcessingBgDownloads else { return }
        isProcessingBgDownloads = true
        Task {
            while !bgDownloadQueue.isEmpty {
                let next = bgDownloadQueue.removeFirst()
                bgDownloadPendingCount = bgDownloadQueue.count + 1
                await next()
            }
            isProcessingBgDownloads = false
            bgDownloadPendingCount = 0
            bgDownloadMessage = nil
            bgDownloadProgress = nil
        }
    }

    func openRemoteInput(_ rawInput: String, downloadToLibrary: Bool) async {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            errorMessage = "ZIP ファイルの URL を入力してください"
            return
        }

        isBusy = true
        busyProgress = nil
        errorMessage = nil

        do {
            guard let parsed = URL(string: trimmed) else { throw RemoteServiceError.invalidURL }
            let fname = parsed.lastPathComponent.isEmpty ? "remote.zip" : parsed.lastPathComponent
            let workKey = StorageManager.shared.normalizeSingleZipKey(fname)
            let workTitle = workKey
            let sources: [(name: String, rawURL: String, sizeBytes: Int64)] = [(fname, trimmed, 0)]

            if downloadToLibrary {
                // 他の作品を読んでいても進むようバックグラウンドキューでダウンロード保存
                let capturedSources = sources
                let capturedTitle = workTitle
                let capturedSettings = settings
                isBusy = false
                busyProgress = nil
                showToast("「\(capturedTitle)」のバックグラウンドDLを開始しました")
                enqueueBackgroundDownload { [weak self] in
                    guard let self else { return }
                    do {
                        let libFolder = try StorageManager.shared.createLibraryWorkFolder(name: capturedTitle)
                        for (idx, src) in capturedSources.enumerated() {
                            let fetchURL = try RemoteService.shared.resolveFetchURL(raw: src.rawURL, settings: capturedSettings)
                            let dst = libFolder.appendingPathComponent(StorageManager.shared.sanitizeFileName(src.name, fallback: "part_\(idx + 1).zip"))
                            self.bgDownloadMessage = "DL中 (\(idx + 1)/\(capturedSources.count)): \(src.name)"
                            self.bgDownloadProgress = 0
                            _ = try await RemoteService.shared.downloadFile(from: fetchURL, to: dst) { [weak self] ratio, written, total in
                                Task { @MainActor in
                                    self?.bgDownloadProgress = ratio
                                    let wMB = String(format: "%.1f", Double(written) / 1_048_576.0)
                                    let tMB = total > 0 ? String(format: "%.1f MB", Double(total) / 1_048_576.0) : "..."
                                    self?.bgDownloadMessage = "DL中 (\(idx + 1)/\(capturedSources.count)) \(wMB) / \(tMB)"
                                }
                            }
                        }
                        self.refreshAllLists()
                        self.showToast("「\(capturedTitle)」をライブラリに保存しました")
                    } catch {
                        self.showToast("DL失敗: \(error.localizedDescription)")
                    }
                }
                return
            } else {
                // 閲覧のみ（Range モード / ブックマーク登録）
                StorageManager.shared.upsertRemoteBookmark(title: workTitle, sourceInput: trimmed, isJobId: false)
                refreshAllLists()

                var allChapters: [ChapterItem] = []
                for src in sources {
                    let targetURL = try RemoteService.shared.resolveFetchURL(raw: src.rawURL, settings: settings)
                    busyMessage = "\(src.name) のサイズを確認中..."
                    let probe = try await RemoteService.shared.probe(url: targetURL)
                    let totalSize = probe.totalSize > 0 ? probe.totalSize : src.sizeBytes
                    let thresholdBytes = Int64(max(10, settings.thresholdMB)) * 1_048_576
                    let useRange = probe.supportsRange && totalSize > 0 && (
                        settings.rangePolicy == .always || totalSize >= thresholdBytes
                    )

                    if useRange {
                        busyMessage = "\(src.name) の目次を取得中（省メモリ Range）..."
                        let entries = try await RemoteService.shared.parseRemoteZipDirectory(url: probe.finalURL, totalSize: totalSize)
                            .filter { !ZipEngine.isIgnoredPath($0.name) }

                        let nested = entries
                            .filter { $0.name.lowercased().hasSuffix(".zip") }
                            .sorted { ($0.name as NSString).lastPathComponent.localizedStandardCompare(($1.name as NSString).lastPathComponent) == .orderedAscending }

                        if !nested.isEmpty {
                            for e in nested {
                                allChapters.append(ChapterItem(
                                    name: (e.name as NSString).lastPathComponent,
                                    source: .remoteNestedEntry(fetchURL: probe.finalURL, totalSize: totalSize, entry: e)
                                ))
                            }
                        } else {
                            let imgs = entries
                                .filter { ZipEngine.isImagePath($0.name) }
                                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                            let stem = (src.name as NSString).deletingPathExtension
                            for start in stride(from: 0, to: imgs.count, by: flatChunkPages) {
                                let end = min(imgs.count, start + flatChunkPages)
                                let slice = Array(imgs[start..<end])
                                allChapters.append(ChapterItem(
                                    name: "\(stem)_\(start + 1)-\(end).zip",
                                    source: .remoteFlatChunk(fetchURL: probe.finalURL, totalSize: totalSize, entries: slice)
                                ))
                            }
                        }
                    } else {
                        // 一括取得して Extract へ一時保存して開く
                        let tmpFolder = try StorageManager.shared.createLibraryWorkFolder(name: workTitle)
                        let dst = tmpFolder.appendingPathComponent(StorageManager.shared.sanitizeFileName(src.name, fallback: "remote.zip"))
                        busyMessage = "\(src.name) をダウンロード中..."
                        _ = try await RemoteService.shared.downloadFile(from: probe.finalURL, to: dst) { [weak self] ratio, _, _ in
                            Task { @MainActor in self?.busyProgress = ratio }
                        }
                        allChapters.append(contentsOf: try Self.buildChaptersFromSingleZip(dst))
                    }
                }

                guard !allChapters.isEmpty else {
                    throw ZipEngineError.ioFailed("表示できる画像が見つかりませんでした")
                }
                currentExtractSourceURL = nil
                await startReader(chapters: allChapters, workKey: workKey, workTitle: workTitle, externalSaves: [])
            }
        } catch {
            errorMessage = error.localizedDescription
        }
        isBusy = false
        busyProgress = nil
    }

    // MARK: - リーダー起動・話数読み込み・先読みキャッシュ

    private func startReader(
        chapters: [ChapterItem],
        workKey: String,
        workTitle: String,
        externalSaves: [SaveRecord],
        explicitStartChapterIndex: Int? = nil
    ) async {
        self.chapters = chapters
        self.currentWorkKey = workKey
        self.currentWorkTitle = workTitle
        self.undoStack = []

        let bestSave = StorageManager.shared.resolveBestSave(workKey: workKey, externalRecords: externalSaves)
        let startCh: Int
        let startPage: Int
        if let explicit = explicitStartChapterIndex {
            startCh = min(max(0, explicit), chapters.count - 1)
            startPage = (bestSave?.chapterIndex == startCh) ? max(0, bestSave?.pageIndex ?? 0) : 0
        } else {
            startCh = bestSave.map { min(max(0, $0.chapterIndex), chapters.count - 1) } ?? 0
            startPage = bestSave.map { max(0, $0.pageIndex) } ?? 0
        }

        isReaderPresented = true
        await loadChapter(at: startCh, targetPage: startPage)
        if explicitStartChapterIndex == nil && bestSave != nil {
            showToast("セーブから再開（\(startCh + 1)話 \(startPage + 1)P）")
        }
    }

    func loadChapter(at index: Int, targetPage: Int = 0) async {
        guard chapters.indices.contains(index) else { return }
        currentChapterIndex = index
        let chapter = chapters[index]
        activeChapterID = chapter.id

        ImageCache.shared.clear()
        pageImages = [:]
        currentChapterPageData = []
        currentChapterPageURLs = []
        pageCount = 0

        isBusy = true
        busyProgress = nil
        busyMessage = "\(chapter.name) を読み込み中..."

        do {
            switch chapter.source {
            case .localImageDirectory(let dirURL):
                let imgs = try FileManager.default.contentsOfDirectory(at: dirURL, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
                    .filter { ZipEngine.isImagePath($0.lastPathComponent) }
                    .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
                currentChapterPageURLs = imgs
                pageCount = imgs.count

            case .localZipFile(let zipURL):
                let datas = try await Task.detached(priority: .userInitiated) {
                    let entries = try ZipEngine.parseLocalDirectory(url: zipURL)
                        .filter { ZipEngine.isImagePath($0.name) }
                        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                    return try entries.map { try ZipEngine.extractLocalEntry(url: zipURL, entry: $0) }
                }.value
                currentChapterPageData = datas
                pageCount = datas.count

            case .localNestedEntry(let containerURL, let entry):
                let datas = try await Task.detached(priority: .userInitiated) {
                    let innerZipData = try ZipEngine.extractLocalEntry(url: containerURL, entry: entry)
                    let innerEntries = try ZipEngine.parseInMemoryZip(data: innerZipData)
                        .filter { ZipEngine.isImagePath($0.name) }
                        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                    return try innerEntries.map {
                        try ZipEngine.extractEntryFromChunk(chunk: innerZipData, chunkBaseOffset: 0, entry: $0)
                    }
                }.value
                currentChapterPageData = datas
                pageCount = datas.count

            case .remoteNestedEntry(let fetchURL, let totalSize, let entry):
                let rangeEnd = min(UInt64(max(0, totalSize - 1)), entry.approxEnd)
                let chunk = try await RemoteService.shared.fetchRange(url: fetchURL, start: entry.localOffset, end: rangeEnd)
                let datas = try await Task.detached(priority: .userInitiated) {
                    let innerZipData = try ZipEngine.extractEntryFromChunk(chunk: chunk, chunkBaseOffset: entry.localOffset, entry: entry)
                    let innerEntries = try ZipEngine.parseInMemoryZip(data: innerZipData)
                        .filter { ZipEngine.isImagePath($0.name) }
                        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                    return try innerEntries.map {
                        try ZipEngine.extractEntryFromChunk(chunk: innerZipData, chunkBaseOffset: 0, entry: $0)
                    }
                }.value
                currentChapterPageData = datas
                pageCount = datas.count

            case .remoteFlatChunk(let fetchURL, let totalSize, let entries):
                guard let minOff = entries.map(\.localOffset).min(),
                      let maxEndRaw = entries.map(\.approxEnd).max() else { break }
                let maxEnd = min(UInt64(max(0, totalSize - 1)), maxEndRaw)
                let chunk = try await RemoteService.shared.fetchRange(url: fetchURL, start: minOff, end: maxEnd)
                let datas = try await Task.detached(priority: .userInitiated) {
                    try entries.map { try ZipEngine.extractEntryFromChunk(chunk: chunk, chunkBaseOffset: minOff, entry: $0) }
                }.value
                currentChapterPageData = datas
                pageCount = datas.count
            }

            let clamped = min(max(0, targetPage), max(0, pageCount - 1))
            currentPageIndex = clamped
            preloadAround(page: clamped)
        } catch {
            errorMessage = "チャプター読込エラー: \(error.localizedDescription)"
        }
        isBusy = false
    }

    func preloadAround(page: Int) {
        guard pageCount > 0 else { return }
        let range = max(0, page - 2)...min(pageCount - 1, page + 3)
        // 範囲外の画像は辞書から即解放（省メモリ）
        for key in pageImages.keys where !range.contains(key) {
            pageImages.removeValue(forKey: key)
        }
        for idx in range {
            if pageImages[idx] != nil { continue }
            let cacheKey = "\(activeChapterID?.uuidString ?? "")_\(idx)"
            if let cached = ImageCache.shared.image(forKey: cacheKey) {
                pageImages[idx] = cached
                continue
            }
            if idx < currentChapterPageData.count {
                let data = currentChapterPageData[idx]
                Task.detached(priority: .userInitiated) {
                    if let img = ImageCache.decodeImage(from: data) {
                        ImageCache.shared.setImage(img, forKey: cacheKey)
                        await MainActor.run { [weak self] in
                            guard let self, self.pageCount > idx else { return }
                            self.pageImages[idx] = img
                        }
                    }
                }
            } else if idx < currentChapterPageURLs.count {
                let url = currentChapterPageURLs[idx]
                Task.detached(priority: .userInitiated) {
                    if let data = try? Data(contentsOf: url),
                       let img = ImageCache.decodeImage(from: data) {
                        ImageCache.shared.setImage(img, forKey: cacheKey)
                        await MainActor.run { [weak self] in
                            guard let self, self.pageCount > idx else { return }
                            self.pageImages[idx] = img
                        }
                    }
                }
            }
        }
    }

    func closeReader() {
        isReaderPresented = false
        ImageCache.shared.clear()
        pageImages = [:]
        currentChapterPageData = []
        currentChapterPageURLs = []
        chapters = []
        activeChapterID = nil
        undoStack = []
        StorageManager.shared.cleanupTempShareDir()
        refreshAllLists()
    }

    // MARK: - セーブ（手動セーブのみ・自動セーブなし）

    func saveCurrentProgress() {
        guard chapters.indices.contains(currentChapterIndex) else { return }
        let ch = chapters[currentChapterIndex]
        do {
            try StorageManager.shared.writeSave(
                workKey: currentWorkKey.isEmpty ? currentWorkTitle : currentWorkKey,
                title: currentWorkTitle.isEmpty ? currentWorkKey : currentWorkTitle,
                chapterIndex: currentChapterIndex,
                chapterName: ch.name,
                pageIndex: currentPageIndex
            )
            refreshAllLists()
            showToast("セーブ完了（\(currentChapterIndex + 1)話 / \(currentPageIndex + 1)P）")
        } catch {
            errorMessage = "セーブ失敗: \(error.localizedDescription)"
        }
    }

    private func parseExternalSaves(from urls: [URL]) -> [SaveRecord] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var out: [SaveRecord] = []
        for u in urls {
            let scoped = u.startAccessingSecurityScopedResource()
            defer { if scoped { u.stopAccessingSecurityScopedResource() } }
            if let data = try? Data(contentsOf: u),
               let rec = try? decoder.decode(SaveRecord.self, from: data) {
                out.append(rec)
            }
        }
        return out
    }

    // MARK: - 編集・実ファイル改名・Undo・削除後アクティブ追従

    private var undoTrashDir: URL {
        let dir = StorageManager.shared.tempShareDir.appendingPathComponent("UndoTrash", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    private func pushUndo(fileMoves: [FileMoveRecord] = []) {
        undoStack.append(ChapterSnapshot(
            chapters: chapters,
            currentIndex: currentChapterIndex,
            activeChapterID: activeChapterID,
            fileMoves: fileMoves
        ))
        if undoStack.count > maxUndo { undoStack.removeFirst() }
    }

    func undo() async {
        guard let snap = undoStack.popLast() else {
            showToast("戻せる操作がありません")
            return
        }
        let fm = FileManager.default
        // 実ファイルの改名・削除を逆順に巻き戻し（2段階リネームで衝突回避）
        if !snap.fileMoves.isEmpty {
            var tempPairs: [(tmp: URL, target: URL)] = []
            for rec in snap.fileMoves.reversed() {
                guard fm.fileExists(atPath: rec.toURL.path) else { continue }
                let tmpURL = rec.toURL.deletingLastPathComponent()
                    .appendingPathComponent(".__rezip_undo_\(UUID().uuidString)")
                if (try? fm.moveItem(at: rec.toURL, to: tmpURL)) != nil {
                    tempPairs.append((tmpURL, rec.fromURL))
                }
            }
            for pair in tempPairs {
                try? fm.moveItem(at: pair.tmp, to: pair.target)
            }
            refreshAllLists()
        }

        chapters = snap.chapters
        await syncActiveChapterAfterEdit(fallbackIndex: snap.currentIndex)
        showToast("1つ前の状態に戻しました")
    }

    func renameChapter(id: UUID, newName: String) {
        guard let idx = chapters.firstIndex(where: { $0.id == id }) else { return }
        let isDir: Bool
        if case .localImageDirectory = chapters[idx].source { isDir = true } else { isDir = false }
        let cleaned = isDir
            ? StorageManager.shared.sanitizeFileName(newName, fallback: chapters[idx].name)
            : ensureZipExtension(StorageManager.shared.sanitizeFileName(newName, fallback: chapters[idx].name))
        guard !cleaned.isEmpty, cleaned != chapters[idx].name else { return }

        let oldChapters = chapters
        var fileMoves: [FileMoveRecord] = []
        var renamedOnDisk = false

        do {
            switch chapters[idx].source {
            case .localZipFile(let oldURL):
                let newURL = oldURL.deletingLastPathComponent().appendingPathComponent(cleaned)
                if oldURL.standardizedFileURL.path != newURL.standardizedFileURL.path {
                    if FileManager.default.fileExists(atPath: newURL.path) {
                        errorMessage = "同じ名前のファイルがすでに存在します: \(cleaned)"
                        return
                    }
                    try FileManager.default.moveItem(at: oldURL, to: newURL)
                    fileMoves.append(FileMoveRecord(fromURL: oldURL, toURL: newURL))
                    chapters[idx].source = .localZipFile(url: newURL)
                    renamedOnDisk = true
                }
            case .localImageDirectory(let oldURL):
                let newURL = oldURL.deletingLastPathComponent().appendingPathComponent(cleaned)
                if oldURL.standardizedFileURL.path != newURL.standardizedFileURL.path {
                    if FileManager.default.fileExists(atPath: newURL.path) {
                        errorMessage = "同じ名前のフォルダがすでに存在します: \(cleaned)"
                        return
                    }
                    try FileManager.default.moveItem(at: oldURL, to: newURL)
                    fileMoves.append(FileMoveRecord(fromURL: oldURL, toURL: newURL))
                    chapters[idx].source = .localImageDirectory(url: newURL)
                    renamedOnDisk = true
                }
            default:
                break
            }
        } catch {
            errorMessage = "ファイル改名に失敗しました: \(error.localizedDescription)"
            return
        }

        undoStack.append(ChapterSnapshot(
            chapters: oldChapters,
            currentIndex: currentChapterIndex,
            activeChapterID: activeChapterID,
            fileMoves: fileMoves
        ))
        if undoStack.count > maxUndo { undoStack.removeFirst() }

        chapters[idx].name = cleaned
        if renamedOnDisk {
            refreshAllLists()
            showToast("ファイルを「\(cleaned)」に改名しました")
        } else {
            showToast("出力名を「\(cleaned)」に変更しました（未解体/リモート）")
        }
    }

    func bulkRename(ids: Set<UUID>, prefix: String) {
        let trimmed = StorageManager.shared.sanitizeFileName(prefix, fallback: "")
        guard !trimmed.isEmpty, !ids.isEmpty else { return }

        let oldChapters = chapters
        let padWidth = String(max(ids.count, chapters.count)).count
        let ordered = chapters
            .filter { ids.contains($0.id) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }

        let fm = FileManager.default
        var stageMoves: [(idx: Int, oldURL: URL, tmpURL: URL, finalURL: URL, finalName: String, isDir: Bool)] = []
        var memoryOnlyUpdates: [(idx: Int, finalName: String)] = []

        for (i, ch) in ordered.enumerated() {
            guard let idx = chapters.firstIndex(where: { $0.id == ch.id }) else { continue }
            let num = String(format: "%0\(padWidth)d", i + 1)
            switch chapters[idx].source {
            case .localZipFile(let oldURL):
                let finalName = "\(trimmed)_\(num).zip"
                let parent = oldURL.deletingLastPathComponent()
                let tmpURL = parent.appendingPathComponent(".__rezip_rn_\(UUID().uuidString).zip")
                let finalURL = parent.appendingPathComponent(finalName)
                stageMoves.append((idx, oldURL, tmpURL, finalURL, finalName, false))
            case .localImageDirectory(let oldURL):
                let finalName = "\(trimmed)_\(num)"
                let parent = oldURL.deletingLastPathComponent()
                let tmpURL = parent.appendingPathComponent(".__rezip_rn_\(UUID().uuidString)")
                let finalURL = parent.appendingPathComponent(finalName)
                stageMoves.append((idx, oldURL, tmpURL, finalURL, finalName, true))
            default:
                memoryOnlyUpdates.append((idx, "\(trimmed)_\(num).zip"))
            }
        }

        // 2段階リネームで既存ファイル同士の名前入れ替え衝突を完全に防ぐ
        var movedToTmp: [(oldURL: URL, tmpURL: URL)] = []
        var completedMoves: [FileMoveRecord] = []
        do {
            for item in stageMoves {
                try fm.moveItem(at: item.oldURL, to: item.tmpURL)
                movedToTmp.append((item.oldURL, item.tmpURL))
            }
            for item in stageMoves {
                if fm.fileExists(atPath: item.finalURL.path) {
                    throw ZipEngineError.ioFailed("同名のファイルがすでに存在します: \(item.finalName)")
                }
                try fm.moveItem(at: item.tmpURL, to: item.finalURL)
                completedMoves.append(FileMoveRecord(fromURL: item.oldURL, toURL: item.finalURL))
                chapters[item.idx].name = item.finalName
                chapters[item.idx].source = item.isDir
                    ? .localImageDirectory(url: item.finalURL)
                    : .localZipFile(url: item.finalURL)
            }
        } catch {
            // 失敗時は全ロールバック
            for rec in completedMoves.reversed() {
                try? fm.moveItem(at: rec.toURL, to: rec.fromURL)
            }
            for pair in movedToTmp {
                if fm.fileExists(atPath: pair.tmpURL.path) {
                    try? fm.moveItem(at: pair.tmpURL, to: pair.oldURL)
                }
            }
            chapters = oldChapters
            errorMessage = "一括改名に失敗しました: \(error.localizedDescription)"
            return
        }

        for m in memoryOnlyUpdates {
            chapters[m.idx].name = m.finalName
        }

        undoStack.append(ChapterSnapshot(
            chapters: oldChapters,
            currentIndex: currentChapterIndex,
            activeChapterID: activeChapterID,
            fileMoves: completedMoves
        ))
        if undoStack.count > maxUndo { undoStack.removeFirst() }

        if !completedMoves.isEmpty {
            refreshAllLists()
            showToast("\(completedMoves.count)件のファイルを一括改名しました")
        } else {
            showToast("\(ordered.count)話の出力名を一括変更しました")
        }
    }

    func deleteChapters(ids: Set<UUID>) async {
        guard !ids.isEmpty else { return }
        if ids.count >= chapters.count {
            showToast("すべての話は削除できません")
            return
        }
        let oldChapters = chapters
        let prevIndex = currentChapterIndex
        var fileMoves: [FileMoveRecord] = []
        let fm = FileManager.default

        for ch in chapters where ids.contains(ch.id) {
            switch ch.source {
            case .localZipFile(let url), .localImageDirectory(let url):
                if let trashDst = try? StorageManager.shared.moveToTrash(url) {
                    fileMoves.append(FileMoveRecord(fromURL: url, toURL: trashDst))
                }
            default:
                break
            }
        }

        undoStack.append(ChapterSnapshot(
            chapters: oldChapters,
            currentIndex: prevIndex,
            activeChapterID: activeChapterID,
            fileMoves: fileMoves
        ))
        if undoStack.count > maxUndo { undoStack.removeFirst() }

        chapters.removeAll { ids.contains($0.id) }
        if !fileMoves.isEmpty { refreshAllLists() }
        await syncActiveChapterAfterEdit(fallbackIndex: prevIndex)
        showToast("\(ids.count)話をゴミ箱へ移動しました")
    }

    private func syncActiveChapterAfterEdit(fallbackIndex: Int) async {
        guard !chapters.isEmpty else {
            activeChapterID = nil
            currentChapterIndex = 0
            return
        }
        if let activeID = activeChapterID,
           let found = chapters.firstIndex(where: { $0.id == activeID }) {
            // 開いていた話が残っている → 順番が変わっても表示中の話はそのまま維持
            currentChapterIndex = found
        } else {
            // 開いていた話自体が削除された → 新しい順番の話へ即切替
            let nextIdx = min(max(0, fallbackIndex), chapters.count - 1)
            await loadChapter(at: nextIdx, targetPage: 0)
        }
    }

    // MARK: - 単体共有 & 無圧縮（STORE）ネスト ZIP まとめ共有（ディスク直書き・省メモリ）

    func shareChapters(ids: [UUID], bundleFileName: String?) async {
        let targets = chapters.filter { ids.contains($0.id) }
        guard !targets.isEmpty else { return }

        isBusy = true
        busyProgress = 0
        StorageManager.shared.cleanupTempShareDir()

        let workTmp = StorageManager.shared.tempShareDir.appendingPathComponent("work_\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: workTmp, withIntermediateDirectories: true)

        do {
            var prepared: [(name: String, fileURL: URL)] = []
            var usedNames: Set<String> = []

            for (i, ch) in targets.enumerated() {
                busyMessage = "\(i + 1) / \(targets.count) 話を準備中: \(ch.name)"
                busyProgress = Double(i) / Double(targets.count)

                var entryName = ensureZipExtension(ch.name)
                if usedNames.contains(entryName) {
                    let stem = (entryName as NSString).deletingPathExtension
                    entryName = "\(stem)_\(i + 1).zip"
                }
                usedNames.insert(entryName)

                let partURL = workTmp.appendingPathComponent("part_\(i).zip")
                try await materializeChapterZip(ch, to: partURL)
                prepared.append((entryName, partURL))
            }

            let outName: String
            if targets.count == 1 {
                outName = prepared[0].name
            } else {
                outName = ensureZipExtension(bundleFileName ?? "\(currentWorkTitle)_\(targets.count)話まとめ.zip")
            }
            let finalURL = StorageManager.shared.tempShareDir.appendingPathComponent(
                StorageManager.shared.sanitizeFileName(outName, fallback: "export.zip")
            )
            if FileManager.default.fileExists(atPath: finalURL.path) {
                try? FileManager.default.removeItem(at: finalURL)
            }

            if prepared.count == 1 {
                try FileManager.default.moveItem(at: prepared[0].fileURL, to: finalURL)
            } else {
                busyMessage = "無圧縮 ZIP をディスクへ結合中..."
                busyProgress = nil
                try await Task.detached(priority: .userInitiated) {
                    try ZipEngine.writeStoreZipToDisk(outputURL: finalURL, entries: prepared)
                }.value
            }

            try? FileManager.default.removeItem(at: workTmp)
            isBusy = false
            busyProgress = nil
            shareFileURL = finalURL
        } catch {
            try? FileManager.default.removeItem(at: workTmp)
            isBusy = false
            busyProgress = nil
            errorMessage = "共有準備エラー: \(error.localizedDescription)"
        }
    }

    private func materializeChapterZip(_ chapter: ChapterItem, to destURL: URL) async throws {
        switch chapter.source {
        case .localZipFile(let srcURL):
            try FileManager.default.copyItem(at: srcURL, to: destURL)

        case .localNestedEntry(let containerURL, let entry):
            let data = try await Task.detached(priority: .userInitiated) {
                try ZipEngine.extractLocalEntry(url: containerURL, entry: entry)
            }.value
            try data.write(to: destURL)

        case .localImageDirectory(let dirURL):
            let imgs = try FileManager.default.contentsOfDirectory(at: dirURL, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
                .filter { ZipEngine.isImagePath($0.lastPathComponent) }
                .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            let pairs = imgs.map { ($0.lastPathComponent, $0) }
            try await Task.detached(priority: .userInitiated) {
                try ZipEngine.writeStoreZipToDisk(outputURL: destURL, entries: pairs)
            }.value

        case .remoteNestedEntry(let fetchURL, let totalSize, let entry):
            let rangeEnd = min(UInt64(max(0, totalSize - 1)), entry.approxEnd)
            let chunk = try await RemoteService.shared.fetchRange(url: fetchURL, start: entry.localOffset, end: rangeEnd)
            let data = try await Task.detached(priority: .userInitiated) {
                try ZipEngine.extractEntryFromChunk(chunk: chunk, chunkBaseOffset: entry.localOffset, entry: entry)
            }.value
            try data.write(to: destURL)

        case .remoteFlatChunk(let fetchURL, let totalSize, let entries):
            guard let minOff = entries.map(\.localOffset).min(),
                  let maxEndRaw = entries.map(\.approxEnd).max() else { return }
            let maxEnd = min(UInt64(max(0, totalSize - 1)), maxEndRaw)
            let chunk = try await RemoteService.shared.fetchRange(url: fetchURL, start: minOff, end: maxEnd)
            try await Task.detached(priority: .userInitiated) {
                var items: [(String, Data)] = []
                for e in entries {
                    let d = try ZipEngine.extractEntryFromChunk(chunk: chunk, chunkBaseOffset: minOff, entry: e)
                    items.append(((e.name as NSString).lastPathComponent, d))
                }
                try ZipEngine.writeStoreZipFromDataEntries(outputURL: destURL, entries: items)
            }.value
        }
    }

    private func ensureZipExtension(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "chapter.zip" }
        return trimmed.lowercased().hasSuffix(".zip") ? trimmed : trimmed + ".zip"
    }
}
