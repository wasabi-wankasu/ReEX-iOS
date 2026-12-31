// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import SwiftUI
import UIKit

struct ReZIPHomeView: View {
    @ObservedObject var vm: ReaderViewModel
    @ObservedObject private var lockManager = LockManager.shared
    @ObservedObject private var extensionRegistry = ReEXExtensionRegistry.shared

    @State private var isGridView: Bool = true
    @State private var searchText: String = ""

    // ライブラリ階層ナビゲーション（実体は vm.currentFolderURL に保持してリーダー終了後も復元）
    @State private var currentFolderItems: [LibraryWork] = []
    @State private var navForward: Bool = true
    @State private var showTrash: Bool = false
    @State private var activeCatalogProviderID: String? = nil

    private var selectedTab: HomeTab {
        get { HomeTab(rawValue: vm.selectedHomeTab) ?? .library }
    }
    private var selectedTabBinding: Binding<HomeTab> {
        Binding(
            get: { HomeTab(rawValue: vm.selectedHomeTab) ?? .library },
            set: { vm.selectedHomeTab = $0.rawValue }
        )
    }
    private var currentFolderURL: URL { vm.currentFolderURL }

    // 本棚の複数選択モード
    @State private var isSelectMode: Bool = false
    @State private var selectedPaths: Set<String> = []

    // 右下 + FAB メニュー
    @State private var showFabMenu: Bool = false
    @State private var showRemoteInputSheet: Bool = false
    @State private var remoteInputText: String = ""

    // モーダル・ダイアログ
    @State private var showFilePicker: Bool = false
    @State private var showMultiSaveToLibraryPicker: Bool = false
    @State private var showMultiSaveToSDPicker: Bool = false
    @State private var showSDFolderMountPicker: Bool = false
    @State private var pendingSDImportURLs: [URL] = []
    @State private var pendingSDExportWorks: [LibraryWork] = []
    @State private var showSettings: Bool = false
    @State private var showSaves: Bool = false
    @State private var showNewFolderAlert: Bool = false
    @State private var newFolderName: String = ""
    @State private var renameTarget: LibraryWork? = nil
    @State private var renameInput: String = ""
    @State private var showRenameAlert: Bool = false
    @State private var moveTargets: [LibraryWork] = []
    @State private var showMoveSheet: Bool = false
    @State private var pendingPasscodeMode: PasscodePresentation? = nil

    enum HomeTab: Int, CaseIterable, Identifiable {
        case library = 0
        case sdCard = 1
        case extract = 2
        case remote = 3
        var id: Int { rawValue }
        var title: String {
            switch self {
            case .library: return "ライブラリ"
            case .sdCard: return "SDカード"
            case .extract: return "解凍（参照）"
            case .remote: return "リモート"
            }
        }
    }

    struct PasscodePresentation: Identifiable {
        let id = UUID()
        let mode: PasscodeMode
        let onSuccess: () -> Void
    }

    private var theme: AppTheme { vm.settings.theme }
    private var accent: Color { vm.settings.accentColor }

    private var isAtLibraryRoot: Bool {
        currentFolderURL.standardizedFileURL.path == StorageManager.shared.libraryDir.standardizedFileURL.path
    }

    private var isAtSDRoot: Bool {
        guard let root = vm.sdRootURL, let cur = vm.currentSDFolderURL else { return true }
        return cur.standardizedFileURL.path == root.standardizedFileURL.path
    }

    private var displayedLibraryItems: [LibraryWork] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !q.isEmpty {
            return StorageManager.shared.searchLibrary(query: q)
        }
        return currentFolderItems
    }

    private var currentActiveItems: [LibraryWork] {
        switch selectedTab {
        case .library: return displayedLibraryItems
        case .sdCard: return vm.sdItems
        case .extract: return vm.extractWorks
        case .remote: return []
        }
    }

    var body: some View {
        NavigationStack {
            ZStack(alignment: .bottomTrailing) {
                theme.bg.ignoresSafeArea()

                VStack(spacing: 0) {
                    if searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Picker("本棚", selection: selectedTabBinding) {
                            ForEach(HomeTab.allCases) { tab in
                                Text(tab.title).tag(tab)
                            }
                        }
                        .pickerStyle(.segmented)
                        .padding(.horizontal, 16)
                        .padding(.top, 6)
                        .padding(.bottom, 10)
                    }

                    contentArea
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .simultaneousGesture(swipeNavigationGesture)

                    if isSelectMode && selectedTab != .remote {
                        shelfBulkToolbar
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }

                // 右下 + フローティングメニュー（FAB）
                if !isSelectMode {
                    FloatingAddMenu(
                        isOpen: $showFabMenu,
                        accent: accent,
                        theme: theme,
                        onPickLocal: {
                            closeFab()
                            showFilePicker = true
                        },
                        onMultiSaveToLibrary: {
                            closeFab()
                            vm.selectedHomeTab = HomeTab.library.rawValue
                            showMultiSaveToLibraryPicker = true
                        },
                        onMultiSaveToSD: {
                            closeFab()
                            showMultiSaveToSDPicker = true
                        },
                        onOpenSDCardDirect: {
                            closeFab()
                            vm.selectedHomeTab = HomeTab.sdCard.rawValue
                            if vm.sdRootURL == nil {
                                showSDFolderMountPicker = true
                            } else {
                                vm.reloadSDItems()
                            }
                        },
                        onOpenRemote: {
                            closeFab()
                            showRemoteInputSheet = true
                        },
                        onCreateFolder: {
                            closeFab()
                            vm.selectedHomeTab = HomeTab.library.rawValue
                            newFolderName = ""
                            showNewFolderAlert = true
                        }
                    )
                }
            }
            .navigationTitle("Re:ZIP")
            .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: "作品・フォルダを検索")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if selectedTab != .remote {
                        Button(isSelectMode ? "完了" : "選択") {
                            withAnimation(.spring(response: 0.36, dampingFraction: 0.86)) {
                                isSelectMode.toggle()
                                showFabMenu = false
                                if !isSelectMode { selectedPaths.removeAll() }
                            }
                        }
                        .fontWeight(.semibold)
                    }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        withAnimation(.spring(response: 0.32, dampingFraction: 0.85)) {
                            isGridView.toggle()
                        }
                    } label: {
                        Image(systemName: isGridView ? "list.bullet" : "square.grid.2x2")
                    }
                    Button { showSaves = true } label: {
                        Image(systemName: "bookmark")
                    }
                    ForEach(extensionRegistry.catalogProviders(for: .rezip), id: \.id) { provider in
                        Button {
                            activeCatalogProviderID = provider.id
                        } label: {
                            Image(systemName: provider.iconName)
                        }
                    }
                    Button { showTrash = true } label: {
                        Image(systemName: "trash")
                    }
                    Button { showSettings = true } label: {
                        Image(systemName: "gearshape")
                    }
                }
            }
            .onAppear {
                reloadCurrentFolder()
                vm.reloadSDItems()
            }
            .onChange(of: vm.libraryWorks) { _, _ in reloadCurrentFolder() }
            .onChange(of: vm.selectedHomeTab) { _, _ in
                withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                    selectedPaths.removeAll()
                }
                if selectedTab == .sdCard {
                    vm.reloadSDItems()
                }
            }
            .sheet(isPresented: $showFilePicker) {
                DocumentPicker { urls in
                    Task { await vm.openExternalFiles(urls: urls, stageToExtractFirst: true) }
                }
            }
            .sheet(isPresented: $showMultiSaveToLibraryPicker) {
                DocumentPicker(allowsMultipleSelection: true) { urls in
                    Task {
                        await vm.importMultipleFiles(urls, destinationDir: currentFolderURL, destinationLabel: "本体ライブラリ")
                        reloadCurrentFolder()
                    }
                }
            }
            .sheet(isPresented: $showMultiSaveToSDPicker) {
                DocumentPicker(allowsMultipleSelection: true) { urls in
                    guard !urls.isEmpty else { return }
                    if let sdDest = vm.currentSDFolderURL ?? vm.sdRootURL {
                        Task {
                            await vm.importMultipleFiles(urls, destinationDir: sdDest, destinationLabel: "SDカード")
                            vm.selectedHomeTab = HomeTab.sdCard.rawValue
                        }
                    } else {
                        pendingSDImportURLs = urls
                        showSDFolderMountPicker = true
                    }
                }
            }
            .sheet(isPresented: $showSDFolderMountPicker) {
                DocumentPicker(allowedTypes: [.folder], allowsMultipleSelection: false) { urls in
                    guard let folderURL = urls.first else {
                        pendingSDImportURLs = []
                        pendingSDExportWorks = []
                        return
                    }
                    vm.mountExternalSDFolder(folderURL)
                    if !pendingSDImportURLs.isEmpty {
                        let queued = pendingSDImportURLs
                        pendingSDImportURLs = []
                        Task {
                            await vm.importMultipleFiles(queued, destinationDir: folderURL, destinationLabel: "SDカード")
                            vm.selectedHomeTab = HomeTab.sdCard.rawValue
                        }
                    } else if !pendingSDExportWorks.isEmpty {
                        let queued = pendingSDExportWorks
                        pendingSDExportWorks = []
                        Task {
                            await vm.exportWorksToSDCard(queued, destinationDir: folderURL)
                        }
                    }
                }
            }
            .sheet(isPresented: $showRemoteInputSheet) {
                RemoteInputSheet(
                    urlText: $remoteInputText,
                    accent: accent,
                    fetchMode: vm.settings.fetchMode,
                    onStream: {
                        let txt = remoteInputText
                        showRemoteInputSheet = false
                        Task { await vm.openRemoteInput(txt, downloadToLibrary: false) }
                    },
                    onDownload: {
                        let txt = remoteInputText
                        showRemoteInputSheet = false
                        Task { await vm.openRemoteInput(txt, downloadToLibrary: true) }
                    }
                )
            }
            .sheet(isPresented: $showSettings) { ReZIPSettingsView(vm: vm) }
            .sheet(isPresented: $showSaves) { SavesManagerView(vm: vm) }
            .sheet(isPresented: $showTrash) { TrashView(vm: vm) }
            .sheet(isPresented: Binding(
                get: { activeCatalogProviderID != nil },
                set: { if !$0 { activeCatalogProviderID = nil } }
            )) {
                if let pid = activeCatalogProviderID,
                   let provider = extensionRegistry.catalogProviders(for: .rezip).first(where: { $0.id == pid }) {
                    provider.makeView(onWillStartPlayback: nil)
                }
            }
            .sheet(item: $pendingPasscodeMode) { pres in
                PasscodeSheetView(mode: pres.mode, accent: accent, onSuccess: pres.onSuccess)
            }
            .sheet(isPresented: $showMoveSheet) {
                LibraryFolderPickerSheet(
                    title: "移動先を選択",
                    confirmButtonTitle: "ここに移動",
                    excludedURLs: moveTargets.filter(\.isDirectory).map(\.url),
                    accent: accent,
                    initialDir: currentFolderURL,
                    onSelect: { destDir in
                        performBulkMove(moveTargets, to: destDir)
                        showMoveSheet = false
                        moveTargets = []
                    }
                )
            }
            .alert("新規フォルダを作成", isPresented: $showNewFolderAlert) {
                TextField("フォルダ名", text: $newFolderName)
                Button("キャンセル", role: .cancel) {}
                Button("作成") {
                    let trimmed = newFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return }
                    _ = try? StorageManager.shared.createFolder(in: currentFolderURL, name: trimmed)
                    vm.refreshAllLists()
                    reloadCurrentFolder()
                }
            }
            .alert("名前を変更", isPresented: $showRenameAlert) {
                TextField("新しい名前", text: $renameInput)
                Button("キャンセル", role: .cancel) {}
                Button("変更") {
                    guard let target = renameTarget else { return }
                    do {
                        let newURL = try StorageManager.shared.renameItem(at: target.url, newName: renameInput)
                        lockManager.updateLockedPathAfterRename(oldURL: target.url, newURL: newURL)
                        vm.refreshAllLists()
                        reloadCurrentFolder()
                        vm.showToast("名前を変更しました")
                    } catch {
                        vm.errorMessage = "変更失敗: \(error.localizedDescription)"
                    }
                }
            }
        }
        .tint(accent)
    }

    private func closeFab() {
        withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
            showFabMenu = false
        }
    }

    private func reloadCurrentFolder() {
        if !FileManager.default.fileExists(atPath: vm.currentFolderURL.path) {
            vm.currentFolderURL = StorageManager.shared.libraryDir
        }
        currentFolderItems = StorageManager.shared.listWorks(in: vm.currentFolderURL)
    }

    // MARK: - スワイプ遷移ジェスチャー（左端スワイプバック＆タブ切替）

    private var swipeNavigationGesture: some Gesture {
        DragGesture(minimumDistance: 28, coordinateSpace: .local)
            .onEnded { value in
                let dx = value.translation.width
                let dy = value.translation.height
                guard abs(dx) > abs(dy) * 1.4, abs(dx) > 56 else { return }

                if selectedTab == .library && !isAtLibraryRoot && dx > 0 && value.startLocation.x < 60 {
                    navigateBackFolder()
                    return
                }
                if selectedTab == .sdCard && !isAtSDRoot && dx > 0 && value.startLocation.x < 60 {
                    navigateBackSDFolder()
                    return
                }
                if searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    let all = HomeTab.allCases
                    if dx < 0, selectedTab.rawValue + 1 < all.count {
                        withAnimation(.spring(response: 0.4, dampingFraction: 0.86)) {
                            vm.selectedHomeTab = all[selectedTab.rawValue + 1].rawValue
                        }
                    } else if dx > 0, selectedTab.rawValue - 1 >= 0 {
                        withAnimation(.spring(response: 0.4, dampingFraction: 0.86)) {
                            vm.selectedHomeTab = all[selectedTab.rawValue - 1].rawValue
                        }
                    }
                }
            }
    }

    private func navigateIntoFolder(_ url: URL) {
        navForward = true
        withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) {
            vm.currentFolderURL = url
            reloadCurrentFolder()
        }
    }

    private func navigateBackFolder() {
        guard !isAtLibraryRoot else { return }
        navForward = false
        withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) {
            vm.currentFolderURL = vm.currentFolderURL.deletingLastPathComponent()
            reloadCurrentFolder()
        }
    }

    private func navigateIntoSDFolder(_ url: URL) {
        navForward = true
        withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) {
            vm.currentSDFolderURL = url
            vm.reloadSDItems()
        }
    }

    private func navigateBackSDFolder() {
        guard !isAtSDRoot, let cur = vm.currentSDFolderURL else { return }
        navForward = false
        withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) {
            vm.currentSDFolderURL = cur.deletingLastPathComponent()
            vm.reloadSDItems()
        }
    }

    // MARK: - コンテンツ領域

    @ViewBuilder
    private var contentArea: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    libraryBrowserView(works: displayedLibraryItems, isSearchResult: true)
                } else {
                    switch selectedTab {
                    case .library:
                        libraryToolbar
                        libraryBrowserView(works: displayedLibraryItems, isSearchResult: false)
                            .id(currentFolderURL.path)
                            .transition(.asymmetric(
                                insertion: .move(edge: navForward ? .trailing : .leading).combined(with: .opacity),
                                removal: .move(edge: navForward ? .leading : .trailing).combined(with: .opacity)
                            ))
                    case .sdCard:
                        sdCardContentView
                    case .extract:
                        extractHeaderBanner
                        extractListView
                            .transition(.opacity)
                    case .remote:
                        remoteBookmarkList
                            .transition(.opacity)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 4)
            .padding(.bottom, 104)
        }
    }

    @ViewBuilder
    private var sdCardContentView: some View {
        if let root = vm.sdRootURL {
            HStack(spacing: 8) {
                if !isAtSDRoot {
                    Button { navigateBackSDFolder() } label: {
                        Label("戻る", systemImage: "chevron.left")
                            .font(.caption.weight(.bold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(theme.surface)
                            .foregroundStyle(accent)
                            .clipShape(RoundedRectangle(cornerRadius: 9))
                    }
                }
                Image(systemName: "externaldrive.fill")
                    .font(.caption)
                    .foregroundStyle(accent)
                Text((vm.currentSDFolderURL ?? root).lastPathComponent)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(theme.text)
                    .lineLimit(1)
                Spacer()
                Button {
                    showSDFolderMountPicker = true
                } label: {
                    Text("変更")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(accent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(accent.opacity(0.14))
                        .clipShape(Capsule())
                }
                Button {
                    vm.unmountExternalSDFolder()
                } label: {
                    Image(systemName: "eject.fill")
                        .font(.caption)
                        .foregroundStyle(theme.muted)
                        .frame(width: 30, height: 30)
                }
            }

            if vm.sdItems.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "externaldrive.badge.questionmark")
                        .font(.largeTitle)
                        .foregroundStyle(theme.muted)
                    Text("このSDフォルダ内に ZIP / フォルダが見つかりません。\nSDカードが接続されているか確認してください。")
                        .font(.footnote)
                        .foregroundStyle(theme.muted)
                        .multilineTextAlignment(.center)
                    Button {
                        vm.reloadSDItems()
                    } label: {
                        Label("再読み込み", systemImage: "arrow.clockwise")
                            .font(.caption.weight(.bold))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(accent)
                            .foregroundStyle(.white)
                            .clipShape(Capsule())
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 44)
                .background(theme.surface)
                .clipShape(RoundedRectangle(cornerRadius: 16))
            } else {
                libraryBrowserView(works: vm.sdItems, isSearchResult: false)
                    .id((vm.currentSDFolderURL ?? root).path)
            }
        } else {
            VStack(spacing: 14) {
                Image(systemName: "externaldrive.fill.badge.plus")
                    .font(.system(size: 42))
                    .foregroundStyle(accent)
                Text("SDカード内の ZIP をコピーせず直接読む")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(theme.text)
                Text("SDカードや「ファイル」アプリのフォルダを接続すると、本体容量を消費せず中の ZIP をそのまま閲覧できます。")
                    .font(.caption)
                    .foregroundStyle(theme.muted)
                    .multilineTextAlignment(.center)
                Button {
                    showSDFolderMountPicker = true
                } label: {
                    Label("SDカード / 外部フォルダを選択", systemImage: "folder.badge.plus")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 18)
                        .frame(height: 44)
                        .background(accent)
                        .clipShape(Capsule())
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity)
            .background(theme.surface)
            .clipShape(RoundedRectangle(cornerRadius: 16))
        }
    }

    private var libraryToolbar: some View {
        HStack(spacing: 8) {
            if !isAtLibraryRoot {
                Button { navigateBackFolder() } label: {
                    Label("戻る", systemImage: "chevron.left")
                        .font(.caption.weight(.bold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(theme.surface)
                        .foregroundStyle(accent)
                        .clipShape(RoundedRectangle(cornerRadius: 9))
                }
                .transition(.move(edge: .leading).combined(with: .opacity))
            }

            Text(isAtLibraryRoot ? "Library" : currentFolderURL.lastPathComponent)
                .font(.subheadline.weight(.bold))
                .foregroundStyle(theme.text)
                .lineLimit(1)

            Spacer()

            Text("\(displayedLibraryItems.count)項目")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(theme.muted)
        }
    }

    @ViewBuilder
    private func libraryBrowserView(works: [LibraryWork], isSearchResult: Bool) -> some View {
        if works.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: isSearchResult ? "magnifyingglass" : "books.vertical")
                    .font(.largeTitle)
                    .foregroundStyle(theme.muted)
                Text(isSearchResult
                     ? "一致する作品・フォルダがありません"
                     : "右下の ＋ ボタンからローカル ZIP や\nGitHub Releases を追加できます")
                    .font(.footnote)
                    .foregroundStyle(theme.muted)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 52)
            .background(theme.surface)
            .clipShape(RoundedRectangle(cornerRadius: 18))
        } else if isGridView {
            let cols = [GridItem(.adaptive(minimum: 112, maximum: 152), spacing: 12)]
            LazyVGrid(columns: cols, spacing: 14) {
                ForEach(works) { work in
                    WorkGridCard(
                        work: work,
                        isLocked: lockManager.isCurrentlyLocked(work.url),
                        isProtectedFolder: lockManager.isLockedFolder(work.url),
                        isSelectMode: isSelectMode,
                        isSelected: selectedPaths.contains(work.id),
                        theme: theme,
                        accent: accent
                    )
                    .onTapGesture { handleItemTap(work, isExtract: false) }
                    .contextMenu { libraryContextMenu(for: work) }
                }
            }
        } else {
            LazyVStack(spacing: 10) {
                ForEach(works) { work in
                    WorkListRow(
                        work: work,
                        isLocked: lockManager.isCurrentlyLocked(work.url),
                        isProtectedFolder: lockManager.isLockedFolder(work.url),
                        isSelectMode: isSelectMode,
                        isSelected: selectedPaths.contains(work.id),
                        theme: theme,
                        accent: accent
                    )
                    .onTapGesture { handleItemTap(work, isExtract: false) }
                    .contextMenu { libraryContextMenu(for: work) }
                }
            }
        }
    }

    private func handleItemTap(_ work: LibraryWork, isExtract: Bool) {
        if isSelectMode {
            withAnimation(.spring(response: 0.28, dampingFraction: 0.78)) {
                if selectedPaths.contains(work.id) { selectedPaths.remove(work.id) }
                else { selectedPaths.insert(work.id) }
            }
            return
        }
        if !isExtract && lockManager.isCurrentlyLocked(work.url) {
            pendingPasscodeMode = PasscodePresentation(mode: .verify(targetURL: work.url)) {
                openUnlockedLibraryItem(work)
            }
            return
        }
        if isExtract {
            Task { await vm.openLibraryWork(work, isExtract: true) }
        } else {
            openUnlockedLibraryItem(work)
        }
    }

    private func openUnlockedLibraryItem(_ work: LibraryWork) {
        let parentDir = work.url.deletingLastPathComponent()
        if work.isDirectory {
            // 直下に画像ファイルがあれば「話」として同フォルダ内の兄弟話とまとめた目次で開く
            if StorageManager.shared.containsDirectImages(in: work.url) {
                Task { await vm.openLibraryWork(work, isExtract: false, siblingContextFolder: parentDir) }
                return
            }
            let children = StorageManager.shared.listWorks(in: work.url)
            let hasSubDir = children.contains { $0.isDirectory }
            if hasSubDir || children.isEmpty {
                searchText = ""
                if selectedTab == .sdCard {
                    navigateIntoSDFolder(work.url)
                } else {
                    navigateIntoFolder(work.url)
                }
            } else {
                Task { await vm.openLibraryWork(work, isExtract: false) }
            }
        } else {
            // 単体ZIP（話）を開いた時も、同フォルダ内にある他の話と同じ目次で開く（SDカードでもコピーせず直読み）
            Task { await vm.openLibraryWork(work, isExtract: false, siblingContextFolder: parentDir) }
        }
    }

    /// 中にサブフォルダがないフォルダでも、必ずフォルダとして開く
    private func forceOpenFolder(_ work: LibraryWork) {
        if lockManager.isCurrentlyLocked(work.url) {
            pendingPasscodeMode = PasscodePresentation(mode: .verify(targetURL: work.url)) {
                searchText = ""
                if selectedTab == .sdCard {
                    navigateIntoSDFolder(work.url)
                } else {
                    navigateIntoFolder(work.url)
                }
            }
            return
        }
        searchText = ""
        if selectedTab == .sdCard {
            navigateIntoSDFolder(work.url)
        } else {
            navigateIntoFolder(work.url)
        }
    }

    @ViewBuilder
    private func libraryContextMenu(for work: LibraryWork) -> some View {
        let lockedNow = lockManager.isCurrentlyLocked(work.url)
        let isLockRegistered = lockManager.isLockedFolder(work.url)

        if work.isDirectory {
            Button { forceOpenFolder(work) } label: {
                Label("フォルダを開く", systemImage: "folder")
            }
            if !lockedNow {
                Button { Task { await vm.openLibraryWork(work, isExtract: false) } } label: {
                    Label("このままリーダーで読む", systemImage: "book")
                }
            }
            Divider()
            Button { toggleLockForFolder(work) } label: {
                Label(
                    isLockRegistered ? "ロック設定を解除" : "パスコードロックを設定",
                    systemImage: isLockRegistered ? "lock.open" : "lock.fill"
                )
            }
        }

        if !lockedNow {
            Button {
                moveTargets = [work]
                showMoveSheet = true
            } label: {
                Label("別フォルダへ移動", systemImage: "folder.badge.gearshape")
            }
            Button {
                renameTarget = work
                renameInput = work.name
                showRenameAlert = true
            } label: {
                Label("名前を変更", systemImage: "pencil")
            }
            Button(role: .destructive) {
                try? StorageManager.shared.deleteWork(at: work.url)
                vm.refreshAllLists()
                reloadCurrentFolder()
                vm.showToast("削除しました")
            } label: {
                Label("削除", systemImage: "trash")
            }
        } else {
            Label("ロック中のため編集・削除不可", systemImage: "lock.slash")
        }
    }

    private func toggleLockForFolder(_ work: LibraryWork) {
        let isLockRegistered = lockManager.isLockedFolder(work.url)
        if !lockManager.hasPasscode {
            pendingPasscodeMode = PasscodePresentation(mode: .setup) {
                lockManager.setFolderLocked(work.url, locked: true)
                vm.showToast("「\(work.name)」をロックしました")
            }
            return
        }
        if isLockRegistered {
            pendingPasscodeMode = PasscodePresentation(mode: .verify(targetURL: work.url)) {
                lockManager.setFolderLocked(work.url, locked: false)
                vm.showToast("「\(work.name)」のロック設定を外しました")
            }
        } else {
            lockManager.setFolderLocked(work.url, locked: true)
            vm.showToast("「\(work.name)」をロックしました")
        }
    }

    // MARK: - 本棚の複数選択一括操作バー

    private var shelfBulkToolbar: some View {
        let selectedWorks = currentActiveItems.filter { selectedPaths.contains($0.id) }
        let allSelected = !currentActiveItems.isEmpty && selectedPaths.count == currentActiveItems.count

        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ShelfActionChip(
                    title: allSelected ? "全解除" : "全選択",
                    systemImage: allSelected ? "circle" : "checkmark.circle",
                    theme: theme,
                    accent: accent
                ) {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.8)) {
                        if allSelected { selectedPaths.removeAll() }
                        else { selectedPaths = Set(currentActiveItems.map(\.id)) }
                    }
                }

                if selectedTab == .library {
                    ShelfActionChip(title: "移動", systemImage: "folder.badge.gearshape", isPrimary: true, theme: theme, accent: accent) {
                        let movable = selectedWorks.filter { !lockManager.isCurrentlyLocked($0.url) }
                        guard !movable.isEmpty else {
                            vm.showToast("ロック中のフォルダは移動できません")
                            return
                        }
                        moveTargets = movable
                        showMoveSheet = true
                    }
                    .disabled(selectedWorks.isEmpty)

                    ShelfActionChip(title: "ロック", systemImage: "lock.fill", theme: theme, accent: accent) {
                        let dirs = selectedWorks.filter(\.isDirectory)
                        guard !dirs.isEmpty else {
                            vm.showToast("ロックはフォルダにのみ設定できます")
                            return
                        }
                        if !lockManager.hasPasscode {
                            pendingPasscodeMode = PasscodePresentation(mode: .setup) {
                                for d in dirs { lockManager.setFolderLocked(d.url, locked: true) }
                                vm.showToast("\(dirs.count)フォルダをロックしました")
                            }
                        } else {
                            for d in dirs { lockManager.setFolderLocked(d.url, locked: true) }
                            vm.showToast("\(dirs.count)フォルダをロックしました")
                        }
                    }
                    .disabled(selectedWorks.isEmpty)
                } else if selectedTab == .extract {
                    ShelfActionChip(title: "一括解体", systemImage: "archivebox.fill", isPrimary: true, theme: theme, accent: accent) {
                        Task {
                            for w in selectedWorks {
                                await vm.disassembleSingleExtractWork(w.url)
                            }
                            selectedPaths.removeAll()
                            reloadCurrentFolder()
                        }
                    }
                    .disabled(selectedWorks.isEmpty)
                }

                if selectedTab == .library || selectedTab == .extract {
                    ShelfActionChip(title: "SDへ保存", systemImage: "externaldrive.fill.badge.plus", theme: theme, accent: accent) {
                        guard !selectedWorks.isEmpty else { return }
                        if let sdDest = vm.currentSDFolderURL ?? vm.sdRootURL {
                            Task {
                                await vm.exportWorksToSDCard(selectedWorks, destinationDir: sdDest)
                                selectedPaths.removeAll()
                            }
                        } else {
                            pendingSDExportWorks = selectedWorks
                            showSDFolderMountPicker = true
                        }
                    }
                    .disabled(selectedWorks.isEmpty)
                }

                ShelfActionChip(title: "削除", systemImage: "trash", isDanger: true, theme: theme, accent: accent) {
                    var deleted = 0
                    var skippedLocked = 0
                    for w in selectedWorks {
                        if selectedTab == .library && lockManager.isCurrentlyLocked(w.url) {
                            skippedLocked += 1
                            continue
                        }
                        try? StorageManager.shared.deleteWork(at: w.url)
                        deleted += 1
                    }
                    selectedPaths.removeAll()
                    vm.refreshAllLists()
                    reloadCurrentFolder()
                    if skippedLocked > 0 {
                        vm.showToast("\(deleted)件削除（ロック中 \(skippedLocked)件スキップ）")
                    } else {
                        vm.showToast("\(deleted)件削除しました")
                    }
                }
                .disabled(selectedWorks.isEmpty)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .background(.ultraThinMaterial)
        .overlay(alignment: .top) { Divider() }
    }

    private func performBulkMove(_ targets: [LibraryWork], to destDir: URL) {
        var moved = 0
        for item in targets {
            do {
                let newURL = try StorageManager.shared.moveItem(at: item.url, to: destDir)
                lockManager.updateLockedPathAfterRename(oldURL: item.url, newURL: newURL)
                moved += 1
            } catch {}
        }
        selectedPaths.removeAll()
        vm.refreshAllLists()
        reloadCurrentFolder()
        vm.showToast("\(moved)件を移動しました")
    }

    // MARK: - 解凍（参照）タブ

    private var extractHeaderBanner: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("解凍フォルダ一括解体")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(theme.text)
                Text("- / 区切りで自動フォルダ化し元ZIPを削除")
                    .font(.caption2)
                    .foregroundStyle(theme.muted)
            }
            Spacer()
            Button {
                Task {
                    await vm.disassembleAllExtract()
                    reloadCurrentFolder()
                }
            } label: {
                Label("解体", systemImage: "archivebox.fill")
                    .font(.caption.weight(.bold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(accent)
                    .foregroundStyle(.white)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
            }
            .disabled(vm.extractWorks.isEmpty)
        }
        .padding(12)
        .background(theme.surface)
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }

    @ViewBuilder
    private var extractListView: some View {
        if vm.extractWorks.isEmpty {
            Text("解凍（参照）フォルダは空です。\n外部 ZIP を開くと一時的にここへ入ります。")
                .font(.footnote)
                .foregroundStyle(theme.muted)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 44)
                .background(theme.surface)
                .clipShape(RoundedRectangle(cornerRadius: 16))
        } else {
            LazyVStack(spacing: 10) {
                ForEach(vm.extractWorks) { work in
                    ExtractWorkRow(
                        work: work,
                        isSelectMode: isSelectMode,
                        isSelected: selectedPaths.contains(work.id),
                        theme: theme,
                        accent: accent,
                        onOpen: { handleItemTap(work, isExtract: true) },
                        onDisassemble: {
                            Task {
                                await vm.disassembleSingleExtractWork(work.url)
                                reloadCurrentFolder()
                            }
                        },
                        onDelete: {
                            try? StorageManager.shared.deleteWork(at: work.url)
                            vm.refreshAllLists()
                        }
                    )
                }
            }
        }
    }

    // MARK: - リモートタブ

    @ViewBuilder
    private var remoteBookmarkList: some View {
        if vm.remoteBookmarks.isEmpty {
            Text("リモート作品の履歴はありません。\n右下の ＋ ボタンから URL / ジョブID を開けます。")
                .font(.footnote)
                .foregroundStyle(theme.muted)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 44)
                .background(theme.surface)
                .clipShape(RoundedRectangle(cornerRadius: 16))
        } else {
            LazyVStack(spacing: 10) {
                ForEach(vm.remoteBookmarks) { bm in
                    HStack(spacing: 12) {
                        Image(systemName: bm.isJobId ? "tray.full.fill" : "globe")
                            .font(.title3)
                            .foregroundStyle(accent)
                            .frame(width: 38, height: 38)
                            .background(accent.opacity(0.16))
                            .clipShape(RoundedRectangle(cornerRadius: 10))

                        VStack(alignment: .leading, spacing: 3) {
                            Text(bm.title)
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(theme.text)
                                .lineLimit(1)
                            Text(bm.sourceInput)
                                .font(.caption2)
                                .foregroundStyle(theme.muted)
                                .lineLimit(1)
                        }
                        Spacer()

                        Button {
                            Task { await vm.openRemoteInput(bm.sourceInput, downloadToLibrary: true) }
                        } label: {
                            Image(systemName: "arrow.down.circle")
                                .font(.title3)
                                .foregroundStyle(accent)
                        }
                    }
                    .padding(12)
                    .background(theme.surface)
                    .clipShape(RoundedRectangle(cornerRadius: 14))
                    .contentShape(Rectangle())
                    .onTapGesture {
                        Task { await vm.openRemoteInput(bm.sourceInput, downloadToLibrary: false) }
                    }
                    .contextMenu {
                        Button {
                            Task { await vm.openRemoteInput(bm.sourceInput, downloadToLibrary: true) }
                        } label: {
                            Label("ライブラリへダウンロード", systemImage: "arrow.down.circle")
                        }
                        Button(role: .destructive) {
                            StorageManager.shared.deleteRemoteBookmark(id: bm.id)
                            vm.refreshAllLists()
                        } label: {
                            Label("履歴から削除", systemImage: "trash")
                        }
                    }
                }
            }
        }
    }
}

// MARK: - 右下 + フローティングメニュー（スプリング遅延展開）

private struct FloatingAddMenu: View {
    @Binding var isOpen: Bool
    let accent: Color
    let theme: AppTheme
    let onPickLocal: () -> Void
    let onMultiSaveToLibrary: () -> Void
    let onMultiSaveToSD: () -> Void
    let onOpenSDCardDirect: () -> Void
    let onOpenRemote: () -> Void
    let onCreateFolder: () -> Void

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            if isOpen {
                Color.black.opacity(0.45)
                    .ignoresSafeArea()
                    .transition(.opacity)
                    .onTapGesture {
                        withAnimation(.spring(response: 0.36, dampingFraction: 0.84)) {
                            isOpen = false
                        }
                    }
            }

            VStack(alignment: .trailing, spacing: 11) {
                if isOpen {
                    fabOption(title: "新規フォルダ作成", systemImage: "folder.badge.plus", delay: 0.15, action: onCreateFolder)
                    fabOption(title: "GitHub URL / ジョブID", systemImage: "globe", delay: 0.12, action: onOpenRemote)
                    fabOption(title: "SDカードのZIPを直接読む", systemImage: "externaldrive.fill", delay: 0.09, action: onOpenSDCardDirect)
                    fabOption(title: "複数選択してSDへ保存", systemImage: "externaldrive.fill.badge.plus", delay: 0.06, action: onMultiSaveToSD)
                    fabOption(title: "複数選択して本体へ保存", systemImage: "square.and.arrow.down.on.square", delay: 0.03, action: onMultiSaveToLibrary)
                    fabOption(title: "ローカルZIPを参照開き", systemImage: "doc.zipper", delay: 0.0, action: onPickLocal)
                }

                Button {
                    withAnimation(.spring(response: 0.38, dampingFraction: 0.78)) {
                        isOpen.toggle()
                    }
                } label: {
                    Image(systemName: "plus")
                        .font(.title2.weight(.bold))
                        .foregroundStyle(.white)
                        .rotationEffect(.degrees(isOpen ? 45 : 0))
                        .frame(width: 58, height: 58)
                        .background(accent)
                        .clipShape(Circle())
                        .shadow(color: accent.opacity(0.42), radius: 14, x: 0, y: 6)
                }
            }
            .padding(.trailing, 20)
            .padding(.bottom, 22)
        }
    }

    private func fabOption(title: String, systemImage: String, delay: Double, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Text(title)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(theme.text)
                Image(systemName: systemImage)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.white)
                    .frame(width: 38, height: 38)
                    .background(accent)
                    .clipShape(Circle())
            }
            .padding(.leading, 14)
            .padding(.trailing, 6)
            .padding(.vertical, 6)
            .background(.regularMaterial)
            .clipShape(Capsule())
            .shadow(color: Color.black.opacity(0.25), radius: 10, x: 0, y: 4)
        }
        .transition(
            .asymmetric(
                insertion: .scale(scale: 0.7, anchor: .bottomTrailing).combined(with: .opacity).animation(.spring(response: 0.38, dampingFraction: 0.8).delay(delay)),
                removal: .scale(scale: 0.7, anchor: .bottomTrailing).combined(with: .opacity)
            )
        )
    }
}

// MARK: - リモート URL / ジョブID 入力シート

private struct RemoteInputSheet: View {
    @Binding var urlText: String
    let accent: Color
    let fetchMode: FetchMode
    let onStream: () -> Void
    let onDownload: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("リモート ZIP / アーカイブ URL")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.secondary)
                    TextField("https://example.com/archive.zip", text: $urlText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .padding(14)
                        .background(Color.secondary.opacity(0.14))
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                }

                HStack(spacing: 10) {
                    Button(action: onStream) {
                        Label("閲覧のみ (Range)", systemImage: "eye")
                            .font(.subheadline.weight(.bold))
                            .frame(maxWidth: .infinity)
                            .frame(height: 48)
                            .background(Color.secondary.opacity(0.16))
                            .clipShape(RoundedRectangle(cornerRadius: 13))
                    }
                    .disabled(urlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    Button(action: onDownload) {
                        Label("ダウンロード", systemImage: "arrow.down.circle.fill")
                            .font(.subheadline.weight(.bold))
                            .frame(maxWidth: .infinity)
                            .frame(height: 48)
                            .background(accent)
                            .foregroundStyle(.white)
                            .clipShape(RoundedRectangle(cornerRadius: 13))
                    }
                    .disabled(urlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                Text("現在の通信モード: \(fetchMode.displayName)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                Spacer()
            }
            .padding(20)
            .navigationTitle("リモートから開く")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("閉じる") { dismiss() }
                }
            }
        }
        .presentationDetents([.height(280)])
        .presentationDragIndicator(.visible)
    }
}

// MARK: - サムネイル・カード・リスト行・移動シート

private struct ShelfActionChip: View {
    let title: String
    let systemImage: String
    var isPrimary: Bool = false
    var isDanger: Bool = false
    let theme: AppTheme
    let accent: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.caption.weight(.bold))
                .padding(.horizontal, 12)
                .frame(height: 36)
                .background(isPrimary ? accent : (isDanger ? Color.red.opacity(0.15) : theme.surface2))
                .foregroundStyle(isPrimary ? .white : (isDanger ? .red : theme.text))
                .clipShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
    }
}

private struct WorkThumbnailView: View {
    let url: URL
    let isLocked: Bool
    let isDirectory: Bool
    let accent: Color

    @State private var image: UIImage? = nil

    var body: some View {
        Color.secondary.opacity(0.15)
            .overlay {
                if isLocked {
                    VStack(spacing: 6) {
                        Image(systemName: "lock.fill")
                            .font(.title2)
                            .foregroundStyle(accent)
                        Text("LOCKED")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.secondary)
                    }
                } else if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    Image(systemName: isDirectory ? "folder.fill" : "doc.zipper")
                        .font(.title2)
                        .foregroundStyle(accent)
                }
            }
            .clipped()
        .task(id: "\(url.path)_\(isLocked)") {
            guard !isLocked else { image = nil; return }
            image = await ThumbnailService.shared.thumbnail(for: url)
        }
    }
}

private struct WorkGridCard: View {
    let work: LibraryWork
    let isLocked: Bool
    let isProtectedFolder: Bool
    let isSelectMode: Bool
    let isSelected: Bool
    let theme: AppTheme
    let accent: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .topTrailing) {
                WorkThumbnailView(url: work.url, isLocked: isLocked, isDirectory: work.isDirectory, accent: accent)
                    .aspectRatio(0.72, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 12))

                if isSelectMode {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(isSelected ? accent : .white)
                        .shadow(radius: 3)
                        .padding(6)
                        .transition(.scale.combined(with: .opacity))
                } else if isProtectedFolder {
                    Image(systemName: isLocked ? "lock.fill" : "lock.open.fill")
                        .font(.caption2.weight(.bold))
                        .padding(6)
                        .background(.ultraThinMaterial)
                        .clipShape(Circle())
                        .padding(6)
                }
            }

            Text(work.name)
                .font(.caption.weight(.bold))
                .foregroundStyle(theme.text)
                .lineLimit(2)

            Text(work.isDirectory ? "\(work.itemCount)項目" : ByteCountFormatter.string(fromByteCount: work.totalBytes, countStyle: .file))
                .font(.caption2)
                .foregroundStyle(theme.muted)
        }
        .padding(8)
        .background(isSelected ? accent.opacity(0.16) : theme.surface)
        .overlay(
            RoundedRectangle(cornerRadius: 15)
                .stroke(isSelected ? accent : Color.clear, lineWidth: 1.5)
        )
        .clipShape(RoundedRectangle(cornerRadius: 15))
        .scaleEffect(isSelected ? 0.96 : 1.0)
        .animation(.spring(response: 0.28, dampingFraction: 0.78), value: isSelected)
    }
}

private struct WorkListRow: View {
    let work: LibraryWork
    let isLocked: Bool
    let isProtectedFolder: Bool
    let isSelectMode: Bool
    let isSelected: Bool
    let theme: AppTheme
    let accent: Color

    var body: some View {
        HStack(spacing: 12) {
            if isSelectMode {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? accent : theme.muted)
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }

            WorkThumbnailView(url: work.url, isLocked: isLocked, isDirectory: work.isDirectory, accent: accent)
                .frame(width: 44, height: 58)
                .clipShape(RoundedRectangle(cornerRadius: 8))

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(work.name)
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(theme.text)
                        .lineLimit(1)
                    if isProtectedFolder {
                        Image(systemName: isLocked ? "lock.fill" : "lock.open.fill")
                            .font(.caption2)
                            .foregroundStyle(accent)
                    }
                }
                Text(work.isDirectory ? "\(work.itemCount)項目 ・ \(ByteCountFormatter.string(fromByteCount: work.totalBytes, countStyle: .file))" : ByteCountFormatter.string(fromByteCount: work.totalBytes, countStyle: .file))
                    .font(.caption)
                    .foregroundStyle(theme.muted)
            }
            Spacer()
            if !isSelectMode {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(theme.muted)
            }
        }
        .padding(10)
        .background(isSelected ? accent.opacity(0.16) : theme.surface)
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(isSelected ? accent : Color.clear, lineWidth: 1.5)
        )
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .contentShape(Rectangle())
    }
}

private struct ExtractWorkRow: View {
    let work: LibraryWork
    let isSelectMode: Bool
    let isSelected: Bool
    let theme: AppTheme
    let accent: Color
    let onOpen: () -> Void
    let onDisassemble: () -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            if isSelectMode {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? accent : theme.muted)
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }

            WorkThumbnailView(url: work.url, isLocked: false, isDirectory: work.isDirectory, accent: accent)
                .frame(width: 44, height: 58)
                .clipShape(RoundedRectangle(cornerRadius: 8))

            VStack(alignment: .leading, spacing: 3) {
                Text(work.name)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(theme.text)
                    .lineLimit(1)
                Text(ByteCountFormatter.string(fromByteCount: work.totalBytes, countStyle: .file))
                    .font(.caption)
                    .foregroundStyle(theme.muted)
            }
            Spacer()

            if !isSelectMode {
                Button(action: onDisassemble) {
                    Label("解体", systemImage: "tray.and.arrow.down")
                        .font(.caption.weight(.bold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(accent.opacity(0.16))
                        .foregroundStyle(accent)
                        .clipShape(RoundedRectangle(cornerRadius: 9))
                }
            }
        }
        .padding(10)
        .background(isSelected ? accent.opacity(0.16) : theme.surface)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .contentShape(Rectangle())
        .onTapGesture(perform: onOpen)
        .contextMenu {
            Button(role: .destructive, action: onDelete) {
                Label("削除", systemImage: "trash")
            }
        }
    }
}
