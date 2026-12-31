// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import Foundation
import SwiftUI
import UIKit
import WebKit

// MARK: - Revolver Background Download Model (`Revolver/Data/downloads.json`)

enum RevolverDownloadStatus: String, Codable, Equatable {
    case downloading
    case paused
    case completed
    case failed
    case cancelled
}

struct RevolverDownloadItem: Identifiable, Codable, Equatable {
    var id: String = "rvdl-\(UUID().uuidString.lowercased())"
    var urlString: String
    var fileName: String
    var referer: String? = nil
    var userAgent: String? = nil
    var cookieHeader: String? = nil
    var status: RevolverDownloadStatus = .downloading
    var bytesWritten: Int64 = 0
    var totalBytes: Int64 = 0
    var savedFileName: String? = nil
    var errorMessage: String? = nil
    var createdAt: Date = Date()

    var progress: Double {
        guard totalBytes > 0 else { return status == .completed ? 1.0 : 0.0 }
        return min(max(Double(bytesWritten) / Double(totalBytes), 0), 1)
    }

    var savedFileURL: URL? {
        guard let savedFileName, !savedFileName.isEmpty else { return nil }
        return AppPathConfig.shared.directoryURL(for: .revolverDownloads).appendingPathComponent(savedFileName)
    }
}

// MARK: - True iOS Background URLSession Download Manager (Continues via nsurlsessiond even when app is closed)

final class RevolverBackgroundDownloadManager: NSObject, ObservableObject {
    static let shared = RevolverBackgroundDownloadManager()
    static let sessionIdentifier = "org.reex.ios.revolver.bgdownload"

    @Published private(set) var items: [RevolverDownloadItem] = []

    private var backgroundSession: URLSession!
    private var backgroundCompletionHandler: (() -> Void)?
    private var lastProgressUIUpdate: [String: Date] = [:]

    private var downloadsDir: URL {
        AppPathConfig.shared.directoryURL(for: .revolverDownloads)
    }

    private var stateFileURL: URL {
        AppPathConfig.shared.fileURL(in: .revolverData, fileName: "downloads.json")
    }

    private func resumeDataURL(for id: String) -> URL {
        AppPathConfig.shared.fileURL(in: .revolverData, fileName: "resume_\(id).bin")
    }

    var activeCount: Int {
        items.filter { $0.status == .downloading }.count
    }

    var activeDownloadSummary: String? {
        let active = items.filter { $0.status == .downloading }
        guard let first = active.first else { return nil }
        let pct = first.totalBytes > 0 ? "\(Int(first.progress * 100))%" : Self.formatBytes(first.bytesWritten)
        if active.count == 1 {
            return "\(first.fileName) (\(pct))"
        }
        return "\(active.count)件DL中 • \(first.fileName) (\(pct))"
    }

    private override init() {
        super.init()
        loadItems()

        let cfg = URLSessionConfiguration.background(withIdentifier: Self.sessionIdentifier)
        cfg.isDiscretionary = false
        cfg.sessionSendsLaunchEvents = true
        cfg.allowsCellularAccess = true
        cfg.shouldUseExtendedBackgroundIdleMode = true
        cfg.timeoutIntervalForRequest = 60
        cfg.timeoutIntervalForResource = 60 * 60 * 24 // 24 hours max for huge multi-GB downloads

        self.backgroundSession = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
        reconnectExistingBackgroundTasks()
    }

    /// Called by `ReEXAppDelegate.application(_:handleEventsForBackgroundURLSession:completionHandler:)`.
    func attachBackgroundCompletionHandler(_ handler: @escaping () -> Void) {
        DispatchQueue.main.async {
            self.backgroundCompletionHandler = handler
        }
    }

    /// Reconnects to tasks that kept downloading via `nsurlsessiond` while the app was terminated.
    private func reconnectExistingBackgroundTasks() {
        backgroundSession.getAllTasks { [weak self] tasks in
            guard let self else { return }
            let runningIDs = Set(tasks.compactMap { $0.taskDescription })
            DispatchQueue.main.async {
                var changed = false
                for idx in self.items.indices {
                    let id = self.items[idx].id
                    if self.items[idx].status == .downloading && !runningIDs.contains(id) {
                        // If a task finished before we reconnected or disappeared without delegate callback,
                        // check if we have saved resume data so user can resume cleanly.
                        if FileManager.default.fileExists(atPath: self.resumeDataURL(for: id).path) {
                            self.items[idx].status = .paused
                            changed = true
                        }
                    }
                }
                for task in tasks {
                    guard let id = task.taskDescription,
                          let idx = self.items.firstIndex(where: { $0.id == id }) else { continue }
                    if task.state == .running {
                        self.items[idx].status = .downloading
                        if task.countOfBytesReceived > 0 {
                            self.items[idx].bytesWritten = task.countOfBytesReceived
                        }
                        if task.countOfBytesExpectedToReceive > 0 {
                            self.items[idx].totalBytes = task.countOfBytesExpectedToReceive
                        }
                        changed = true
                    }
                }
                if changed { self.saveItems() }
            }
        }
    }

    // MARK: - Enqueue From WKWebView (Copies Cookies + Referer + UA into Background Request)

    @MainActor
    func enqueueFromWebView(
        url: URL,
        suggestedFileName: String? = nil,
        referer: String? = nil,
        userAgent: String? = nil,
        webView: WKWebView? = nil
    ) {
        let host = url.host?.lowercased() ?? ""
        if let webView {
            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { [weak self] cookies in
                let matched = cookies.filter { cookie in
                    let dom = cookie.domain.lowercased()
                    let cleanDom = dom.hasPrefix(".") ? String(dom.dropFirst()) : dom
                    guard !cleanDom.isEmpty else { return false }
                    return host == cleanDom || host.hasSuffix("." + cleanDom)
                }
                let cookieHeader = matched.isEmpty
                    ? nil
                    : matched.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")

                Task { @MainActor [weak self] in
                    self?.enqueueDownload(
                        url: url,
                        suggestedFileName: suggestedFileName,
                        referer: referer,
                        userAgent: userAgent,
                        cookieHeader: cookieHeader
                    )
                }
            }
        } else {
            enqueueDownload(
                url: url,
                suggestedFileName: suggestedFileName,
                referer: referer,
                userAgent: userAgent,
                cookieHeader: nil
            )
        }
    }

    @MainActor
    func enqueueDownload(
        url: URL,
        suggestedFileName: String? = nil,
        referer: String? = nil,
        userAgent: String? = nil,
        cookieHeader: String? = nil
    ) {
        let fileName = Self.resolveFileName(suggested: suggestedFileName, url: url)
        let item = RevolverDownloadItem(
            urlString: url.absoluteString,
            fileName: fileName,
            referer: referer,
            userAgent: userAgent,
            cookieHeader: cookieHeader,
            status: .downloading
        )
        items.insert(item, at: 0)
        saveItems()
        startBackgroundTask(for: item)
        ReEXToastManager.shared.show("BGダウンロード開始: \(fileName)（アプリを閉じても継続）", icon: "arrow.down.circle.fill")
    }

    private func startBackgroundTask(for item: RevolverDownloadItem) {
        guard let url = URL(string: item.urlString) else { return }
        var req = URLRequest(url: url)
        if let ua = item.userAgent, !ua.isEmpty {
            req.setValue(ua, forHTTPHeaderField: "User-Agent")
        }
        if let ref = item.referer, !ref.isEmpty {
            req.setValue(ref, forHTTPHeaderField: "Referer")
        }
        if let cookie = item.cookieHeader, !cookie.isEmpty {
            req.setValue(cookie, forHTTPHeaderField: "Cookie")
        }

        let task = backgroundSession.downloadTask(with: req)
        task.taskDescription = item.id
        task.resume()
    }

    // MARK: - Controls (Pause / Resume / Cancel / Retry / Clear)

    @MainActor
    func pause(id: String) {
        backgroundSession.getAllTasks { [weak self] tasks in
            guard let self else { return }
            for task in tasks where task.taskDescription == id {
                if let dlTask = task as? URLSessionDownloadTask {
                    dlTask.cancel { [weak self] resumeData in
                        guard let self else { return }
                        if let resumeData, !resumeData.isEmpty {
                            try? resumeData.write(to: self.resumeDataURL(for: id), options: .atomic)
                        }
                        DispatchQueue.main.async {
                            if let idx = self.items.firstIndex(where: { $0.id == id }) {
                                self.items[idx].status = .paused
                                self.items[idx].errorMessage = nil
                                self.saveItems()
                            }
                        }
                    }
                    return
                }
            }
            DispatchQueue.main.async {
                if let idx = self.items.firstIndex(where: { $0.id == id }) {
                    self.items[idx].status = .paused
                    self.saveItems()
                }
            }
        }
    }

    @MainActor
    func resume(id: String) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        items[idx].status = .downloading
        items[idx].errorMessage = nil
        let item = items[idx]
        saveItems()

        let resumeURL = resumeDataURL(for: id)
        if let resumeData = try? Data(contentsOf: resumeURL), !resumeData.isEmpty {
            try? FileManager.default.removeItem(at: resumeURL)
            let task = backgroundSession.downloadTask(withResumeData: resumeData)
            task.taskDescription = id
            task.resume()
        } else {
            startBackgroundTask(for: item)
        }
    }

    @MainActor
    func cancelAndRemove(id: String) {
        backgroundSession.getAllTasks { tasks in
            for task in tasks where task.taskDescription == id {
                task.cancel()
            }
        }
        try? FileManager.default.removeItem(at: resumeDataURL(for: id))
        items.removeAll { $0.id == id }
        saveItems()
    }

    @MainActor
    func clearCompleted() {
        items.removeAll { $0.status == .completed || $0.status == .cancelled }
        saveItems()
    }

    // MARK: - Persistence & Helpers

    private func loadItems() {
        guard let data = try? Data(contentsOf: stateFileURL) else { return }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        if let decoded = (try? dec.decode([RevolverDownloadItem].self, from: data))
            ?? (try? JSONDecoder().decode([RevolverDownloadItem].self, from: data)) {
            items = decoded
        }
    }

    private func saveItems() {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        if let data = try? enc.encode(items) {
            try? data.write(to: stateFileURL, options: .atomic)
        }
    }

    static func resolveFileName(suggested: String?, url: URL) -> String {
        let candidate: String
        if let suggested, !suggested.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, suggested != "Unknown" {
            candidate = suggested
        } else if !url.lastPathComponent.isEmpty && url.lastPathComponent != "/" {
            candidate = url.lastPathComponent.removingPercentEncoding ?? url.lastPathComponent
        } else {
            candidate = "download_\(Int(Date().timeIntervalSince1970)).bin"
        }
        let invalid = CharacterSet(charactersIn: "/\\:*?\"<>|\0\r\n\t")
        let cleaned = candidate
            .components(separatedBy: invalid)
            .joined(separator: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "download_\(Int(Date().timeIntervalSince1970)).bin" : String(cleaned.prefix(120))
    }

    static func uniqueDestinationURL(in dir: URL, preferredName: String) -> URL {
        let fm = FileManager.default
        let initial = dir.appendingPathComponent(preferredName)
        if !fm.fileExists(atPath: initial.path) { return initial }
        let stem = (preferredName as NSString).deletingPathExtension
        let ext = (preferredName as NSString).pathExtension
        for i in 1...999 {
            let name = ext.isEmpty ? "\(stem) (\(i))" : "\(stem) (\(i)).\(ext)"
            let candidate = dir.appendingPathComponent(name)
            if !fm.fileExists(atPath: candidate.path) { return candidate }
        }
        return dir.appendingPathComponent("\(Int(Date().timeIntervalSince1970))_\(preferredName)")
    }

    static func parseContentDispositionFilename(_ header: String?) -> String? {
        guard let header, !header.isEmpty else { return nil }
        // RFC 5987: filename*=UTF-8''...
        if let range = header.range(of: "filename*=", options: .caseInsensitive) {
            var tail = String(header[range.upperBound...])
            if let semi = tail.firstIndex(of: ";") { tail = String(tail[..<semi]) }
            tail = tail.trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
            if let sep = tail.range(of: "''") {
                let encoded = String(tail[sep.upperBound...])
                if let decoded = encoded.removingPercentEncoding, !decoded.isEmpty {
                    return decoded
                }
            }
        }
        if let range = header.range(of: "filename=", options: .caseInsensitive) {
            var tail = String(header[range.upperBound...])
            if let semi = tail.firstIndex(of: ";") { tail = String(tail[..<semi]) }
            let trimmed = tail.trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
            if !trimmed.isEmpty {
                return trimmed.removingPercentEncoding ?? trimmed
            }
        }
        return nil
    }

    static func formatBytes(_ bytes: Int64) -> String {
        let fmt = ByteCountFormatter()
        fmt.allowedUnits = [.useKB, .useMB, .useGB]
        fmt.countStyle = .file
        return fmt.string(fromByteCount: max(0, bytes))
    }
}

// MARK: - URLSessionDownloadDelegate

extension RevolverBackgroundDownloadManager: URLSessionDownloadDelegate {
    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard let id = downloadTask.taskDescription else { return }
        let now = Date()
        let last = lastProgressUIUpdate[id] ?? .distantPast
        if now.timeIntervalSince(last) < 0.25 && totalBytesWritten != totalBytesExpectedToWrite {
            return
        }
        lastProgressUIUpdate[id] = now

        DispatchQueue.main.async {
            guard let idx = self.items.firstIndex(where: { $0.id == id }) else { return }
            self.items[idx].status = .downloading
            self.items[idx].bytesWritten = totalBytesWritten
            if totalBytesExpectedToWrite > 0 {
                self.items[idx].totalBytes = totalBytesExpectedToWrite
            }
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        // CRITICAL: Move temp file SYNCHRONOUSLY before returning from delegate callback!
        let id = downloadTask.taskDescription ?? ""
        let fm = FileManager.default
        let dir = downloadsDir
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)

        let httpResp = downloadTask.response as? HTTPURLResponse
        let cdName = Self.parseContentDispositionFilename(httpResp?.value(forHTTPHeaderField: "Content-Disposition"))
        let existingName = items.first(where: { $0.id == id })?.fileName
        let preferredName = Self.resolveFileName(
            suggested: cdName ?? httpResp?.suggestedFilename ?? existingName,
            url: downloadTask.originalRequest?.url ?? URL(string: "https://example.com/file.bin")!
        )
        let destURL = Self.uniqueDestinationURL(in: dir, preferredName: preferredName)

        do {
            try fm.moveItem(at: location, to: destURL)
            let finalSize = (try? fm.attributesOfItem(atPath: destURL.path)[.size] as? Int64) ?? 0
            try? fm.removeItem(at: resumeDataURL(for: id))

            DispatchQueue.main.async {
                if let idx = self.items.firstIndex(where: { $0.id == id }) {
                    self.items[idx].status = .completed
                    self.items[idx].fileName = destURL.lastPathComponent
                    self.items[idx].savedFileName = destURL.lastPathComponent
                    self.items[idx].bytesWritten = max(finalSize, self.items[idx].bytesWritten)
                    self.items[idx].totalBytes = max(finalSize, self.items[idx].totalBytes)
                    self.items[idx].errorMessage = nil
                    self.saveItems()
                }
                ReEXToastManager.shared.show("ダウンロード完了: \(destURL.lastPathComponent)", icon: "checkmark.circle.fill")
            }
        } catch {
            DispatchQueue.main.async {
                if let idx = self.items.firstIndex(where: { $0.id == id }) {
                    self.items[idx].status = .failed
                    self.items[idx].errorMessage = "保存失敗: \(error.localizedDescription)"
                    self.saveItems()
                }
            }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error, let id = task.taskDescription else { return }
        let nsErr = error as NSError
        if let resumeData = nsErr.userInfo[NSURLSessionDownloadTaskResumeData] as? Data, !resumeData.isEmpty {
            try? resumeData.write(to: resumeDataURL(for: id), options: .atomic)
        }
        DispatchQueue.main.async {
            guard let idx = self.items.firstIndex(where: { $0.id == id }) else { return }
            if nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorCancelled {
                if self.items[idx].status != .paused {
                    self.items[idx].status = .paused
                }
            } else {
                self.items[idx].status = .failed
                self.items[idx].errorMessage = error.localizedDescription
            }
            self.saveItems()
        }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        DispatchQueue.main.async {
            let handler = self.backgroundCompletionHandler
            self.backgroundCompletionHandler = nil
            handler?()
        }
    }
}

// MARK: - Revolver Background Downloads & Passkeys Management Sheet

struct RevolverDownloadsAndPasskeysSheet: View {
    enum Tab: String, CaseIterable {
        case downloads = "BGダウンロード"
        case passkeys = "パスキー管理"
    }

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var dlManager = RevolverBackgroundDownloadManager.shared
    @ObservedObject private var passkeyManager = RevolverPasskeyManager.shared
    @State private var selectedTab: Tab
    @State private var manualURL = ""
    let currentBrowserURL: URL?

    init(initialTab: Tab = .downloads, currentBrowserURL: URL? = nil) {
        self._selectedTab = State(initialValue: initialTab)
        self.currentBrowserURL = currentBrowserURL
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 10) {
                Picker("", selection: $selectedTab) {
                    ForEach(Tab.allCases, id: \.self) { t in
                        Text(t.rawValue).tag(t)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 12)
                .padding(.top, 6)

                if selectedTab == .downloads {
                    downloadsBody
                } else {
                    passkeysBody
                }
            }
            .background(ReEXTheme.background.ignoresSafeArea())
            .navigationTitle(selectedTab == .downloads ? "Re:volver ダウンロード" : "Re:volver パスキー")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("閉じる") { dismiss() }
                        .foregroundStyle(ReEXTheme.accent)
                }
            }
        }
    }

    private var downloadsBody: some View {
        ScrollView {
            VStack(spacing: 10) {
                // Quick Manual Background Download Bar
                HStack(spacing: 6) {
                    TextField("直リンクURLをバックグラウンドDL", text: $manualURL)
                        .font(.caption)
                        .foregroundStyle(.white)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("開始") {
                        if let u = URL(string: manualURL.trimmingCharacters(in: .whitespacesAndNewlines)),
                           ["http", "https"].contains(u.scheme?.lowercased() ?? "") {
                            dlManager.enqueueDownload(url: u)
                            manualURL = ""
                        }
                    }
                    .font(.caption.weight(.bold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(ReEXTheme.accent)
                    .foregroundStyle(.black)
                    .clipShape(Capsule())
                    .disabled(manualURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .padding(.horizontal, 10)
                .frame(height: 40)
                .background(ReEXTheme.surface)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                HStack {
                    Text("保存先: Documents/\(AppPathConfig.shared.relativePath(for: .revolverDownloads))")
                        .font(.caption2.monospaced())
                        .foregroundStyle(ReEXTheme.textSecondary)
                        .lineLimit(1)
                    Spacer()
                    if dlManager.items.contains(where: { $0.status == .completed || $0.status == .cancelled }) {
                        Button("完了をクリア") { dlManager.clearCompleted() }
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(ReEXTheme.accent)
                    }
                }
                .padding(.horizontal, 4)

                if dlManager.items.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "arrow.down.circle")
                            .font(.largeTitle)
                            .foregroundStyle(ReEXTheme.textSecondary)
                        Text("ダウンロード履歴はありません")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                        Text("ブラウザでダウンロードリンクを開くと、iOS バックグラウンド転送でアプリを完全に閉じても進捗が進みます。")
                            .font(.caption)
                            .foregroundStyle(ReEXTheme.textSecondary)
                            .multilineTextAlignment(.center)
                    }
                    .padding(.vertical, 32)
                } else {
                    ForEach(dlManager.items) { item in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 8) {
                                Text(item.fileName)
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                Spacer()
                                statusPill(for: item)
                            }

                            if item.status == .downloading || item.status == .paused {
                                ProgressView(value: item.progress)
                                    .tint(item.status == .paused ? ReEXTheme.warning : ReEXTheme.accent)
                            }

                            HStack(spacing: 8) {
                                let sizeStr = item.totalBytes > 0
                                    ? "\(RevolverBackgroundDownloadManager.formatBytes(item.bytesWritten)) / \(RevolverBackgroundDownloadManager.formatBytes(item.totalBytes))"
                                    : RevolverBackgroundDownloadManager.formatBytes(item.bytesWritten)
                                Text(item.errorMessage ?? sizeStr)
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(item.errorMessage != nil ? ReEXTheme.danger : ReEXTheme.textSecondary)
                                    .lineLimit(1)
                                Spacer()

                                if item.status == .downloading {
                                    Button("一時停止") { dlManager.pause(id: item.id) }
                                        .font(.caption2.weight(.bold))
                                        .foregroundStyle(ReEXTheme.warning)
                                } else if item.status == .paused || item.status == .failed {
                                    Button("再開") { dlManager.resume(id: item.id) }
                                        .font(.caption2.weight(.bold))
                                        .foregroundStyle(ReEXTheme.accent)
                                } else if item.status == .completed, let fileURL = item.savedFileURL, FileManager.default.fileExists(atPath: fileURL.path) {
                                    let ext = fileURL.pathExtension.lowercased()
                                    if ext == "zip" {
                                        Button("Re:ZIPで開く") {
                                            dismiss()
                                            AppHubManager.shared.switchToModule(ReZIPIntegratedModule.moduleID)
                                            ReZIPModuleBridge.shared.handleIncomingURL(fileURL)
                                        }
                                        .font(.caption2.weight(.bold))
                                        .foregroundStyle(ReEXTheme.accent)
                                    } else if ["mp4", "mkv", "mov", "webm", "m3u8", "ts", "avi"].contains(ext) {
                                        Button("Re:watchで再生") {
                                            dismiss()
                                            AppHubManager.shared.switchToModule(ReWatchIntegratedModule.moduleID)
                                            ReWatchStore.shared.addLocalFiles([fileURL], autoPlayFirst: true)
                                        }
                                        .font(.caption2.weight(.bold))
                                        .foregroundStyle(Color(hex: 0xF59E0B))
                                    }
                                    ShareLink(item: fileURL) {
                                        Image(systemName: "square.and.arrow.up")
                                            .font(.caption)
                                            .foregroundStyle(ReEXTheme.accent)
                                    }
                                }

                                Button {
                                    dlManager.cancelAndRemove(id: item.id)
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.caption)
                                        .foregroundStyle(ReEXTheme.danger)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(10)
                        .background(ReEXTheme.surface)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 20)
        }
    }

    private var passkeysBody: some View {
        ScrollView {
            VStack(spacing: 10) {
                if let url = currentBrowserURL {
                    Button {
                        dismiss()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                            passkeyManager.openInSafariPasskeySheet(url: url)
                        }
                    } label: {
                        Label("現在のページを Apple パスキー (Safari) で開く", systemImage: "person.badge.key.fill")
                            .font(.caption.weight(.bold))
                            .frame(maxWidth: .infinity)
                            .frame(height: 40)
                            .background(ReEXTheme.accentGradient)
                            .foregroundStyle(.black)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }

                Text("保存先: Documents/\(AppPathConfig.shared.relativePath(for: .revolverData))/passkeys.json\nサイト側でパスキー作成/ログインを押すと自動で Face ID 認証が起動します。")
                    .font(.caption2)
                    .foregroundStyle(ReEXTheme.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if passkeyManager.passkeys.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "key.fill")
                            .font(.largeTitle)
                            .foregroundStyle(ReEXTheme.textSecondary)
                        Text("保存済みのパスキーはありません")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                    }
                    .padding(.vertical, 32)
                } else {
                    ForEach(passkeyManager.passkeys) { pk in
                        HStack(spacing: 10) {
                            Image(systemName: "person.badge.key.fill")
                                .font(.title3)
                                .foregroundStyle(ReEXTheme.accent)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(pk.rpId)
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(.white)
                                Text(pk.userDisplayName.isEmpty ? pk.userName : "\(pk.userDisplayName) (\(pk.userName))")
                                    .font(.caption2)
                                    .foregroundStyle(ReEXTheme.textSecondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Button(role: .destructive) {
                                passkeyManager.deletePasskey(id: pk.id)
                            } label: {
                                Image(systemName: "trash")
                                    .font(.caption)
                                    .foregroundStyle(ReEXTheme.danger)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(10)
                        .background(ReEXTheme.surface)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 20)
        }
    }

    private func statusPill(for item: RevolverDownloadItem) -> some View {
        let (text, color): (String, Color) = {
            switch item.status {
            case .downloading: return ("BG転送中", ReEXTheme.accent)
            case .paused: return ("一時停止", ReEXTheme.warning)
            case .completed: return ("完了", ReEXTheme.success)
            case .failed: return ("失敗", ReEXTheme.danger)
            case .cancelled: return ("中止", ReEXTheme.textSecondary)
            }
        }()
        return Text(text)
            .font(.system(size: 10, weight: .bold))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(color.opacity(0.2))
            .foregroundStyle(color)
            .clipShape(Capsule())
    }
}
