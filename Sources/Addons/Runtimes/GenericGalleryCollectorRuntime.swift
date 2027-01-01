// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import Foundation
import SwiftUI
import WebKit
import ImageIO
import UniformTypeIdentifiers

// MARK: - Lightweight Streaming ZIP Writer (Uncompressed STORE — Low RAM)

private final class LightweightStreamingZipWriter {
    struct Entry {
        let nameData: Data
        let crc32: UInt32
        let size: UInt32
        let offset: UInt32
    }

    private let handle: FileHandle
    private var entries: [Entry] = []
    private var currentOffset: UInt32 = 0

    init(outputURL: URL) throws {
        FileManager.default.createFile(atPath: outputURL.path, contents: nil)
        self.handle = try FileHandle(forWritingTo: outputURL)
    }

    func addFile(name: String, data: Data) throws {
        let nameData = Data(name.utf8)
        let crc = Self.crc32(data)
        let size = UInt32(data.count)
        let offset = currentOffset

        var header = Data()
        header.appendLE(UInt32(0x04034b50)) // Local file header signature
        header.appendLE(UInt16(20))         // Version needed
        header.appendLE(UInt16(0x0800))     // UTF-8 flag
        header.appendLE(UInt16(0))          // Method: STORE
        header.appendLE(UInt16(0))          // Mod time
        header.appendLE(UInt16(0))          // Mod date
        header.appendLE(crc)
        header.appendLE(size)
        header.appendLE(size)
        header.appendLE(UInt16(nameData.count))
        header.appendLE(UInt16(0))          // Extra length
        header.append(nameData)

        try handle.write(contentsOf: header)
        try handle.write(contentsOf: data)
        currentOffset &+= UInt32(header.count + data.count)
        entries.append(Entry(nameData: nameData, crc32: crc, size: size, offset: offset))
    }

    func finish() throws {
        let cdOffset = currentOffset
        var cdSize: UInt32 = 0

        for e in entries {
            var cd = Data()
            cd.appendLE(UInt32(0x02014b50))
            cd.appendLE(UInt16(20))
            cd.appendLE(UInt16(20))
            cd.appendLE(UInt16(0x0800))
            cd.appendLE(UInt16(0))
            cd.appendLE(UInt16(0))
            cd.appendLE(UInt16(0))
            cd.appendLE(e.crc32)
            cd.appendLE(e.size)
            cd.appendLE(e.size)
            cd.appendLE(UInt16(e.nameData.count))
            cd.appendLE(UInt16(0))
            cd.appendLE(UInt16(0))
            cd.appendLE(UInt16(0))
            cd.appendLE(UInt16(0))
            cd.appendLE(UInt32(0))
            cd.appendLE(e.offset)
            cd.append(e.nameData)
            try handle.write(contentsOf: cd)
            cdSize &+= UInt32(cd.count)
        }

        var eocd = Data()
        eocd.appendLE(UInt32(0x06054b50))
        eocd.appendLE(UInt16(0))
        eocd.appendLE(UInt16(0))
        eocd.appendLE(UInt16(entries.count))
        eocd.appendLE(UInt16(entries.count))
        eocd.appendLE(cdSize)
        eocd.appendLE(cdOffset)
        eocd.appendLE(UInt16(0))
        try handle.write(contentsOf: eocd)
        try handle.close()
    }

    private static let crcTable: [UInt32] = {
        (0..<256).map { i -> UInt32 in
            var c = UInt32(i)
            for _ in 0..<8 {
                c = (c & 1) != 0 ? (0xEDB88320 ^ (c >> 1)) : (c >> 1)
            }
            return c
        }
    }()

    private static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFFFFFF
        for byte in data {
            let idx = Int((crc ^ UInt32(byte)) & 0xFF)
            crc = crcTable[idx] ^ (crc >> 8)
        }
        return crc ^ 0xFFFFFFFF
    }
}

private extension Data {
    mutating func appendLE<T: FixedWidthInteger>(_ value: T) {
        var v = value.littleEndian
        Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) }
    }
}

// MARK: - Lightweight Frame-ZIP -> Animated GIF Converter (Low Memory)

private enum LightweightFrameZipToGIF {
    struct FrameTiming {
        let fileName: String
        let delayMs: Int
    }

    static func convert(zipData: Data, frames: [FrameTiming], outputURL: URL) throws {
        // Parse stored/uncompressed entries directly via ZipEngine or minimal local-header scan
        let extracted = extractAllZipEntries(from: zipData)
        guard !frames.isEmpty,
              let dest = CGImageDestinationCreateWithURL(outputURL as CFURL, UTType.gif.identifier as CFString, frames.count, nil) else {
            throw NSError(domain: "GalleryGIF", code: -1, userInfo: [NSLocalizedDescriptionKey: "GIF生成に失敗しました"])
        }
        let gifProps: [CFString: Any] = [
            kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]
        ]
        CGImageDestinationSetProperties(dest, gifProps as CFDictionary)

        for f in frames {
            autoreleasepool {
                guard let imgData = extracted[f.fileName],
                      let src = CGImageSourceCreateWithData(imgData as CFData, nil),
                      let cgImg = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return }
                let delaySec = max(0.02, Double(f.delayMs) / 1000.0)
                let frameProps: [CFString: Any] = [
                    kCGImagePropertyGIFDictionary: [
                        kCGImagePropertyGIFDelayTime: delaySec,
                        kCGImagePropertyGIFUnclampedDelayTime: delaySec
                    ]
                ]
                CGImageDestinationAddImage(dest, cgImg, frameProps as CFDictionary)
            }
        }
        guard CGImageDestinationFinalize(dest) else {
            throw NSError(domain: "GalleryGIF", code: -2, userInfo: [NSLocalizedDescriptionKey: "GIF書き出しに失敗しました"])
        }
    }

    private static func extractAllZipEntries(from data: Data) -> [String: Data] {
        var result: [String: Data] = [:]
        var pos = 0
        let count = data.count
        while pos + 30 <= count {
            let sig = readUInt32(data, pos)
            guard sig == 0x04034b50 else { break }
            let method = readUInt16(data, pos + 8)
            let compSize = Int(readUInt32(data, pos + 18))
            let nameLen = Int(readUInt16(data, pos + 26))
            let extraLen = Int(readUInt16(data, pos + 28))
            let nameStart = pos + 30
            let dataStart = nameStart + nameLen + extraLen
            let dataEnd = dataStart + compSize
            guard dataEnd <= count else { break }
            if let name = String(data: data[nameStart..<(nameStart + nameLen)], encoding: .utf8),
               method == 0 {
                result[name] = data[dataStart..<dataEnd]
            }
            pos = dataEnd
        }
        return result
    }

    private static func readUInt16(_ d: Data, _ o: Int) -> UInt16 {
        UInt16(d[o]) | (UInt16(d[o + 1]) << 8)
    }

    private static func readUInt32(_ d: Data, _ o: Int) -> UInt32 {
        UInt32(d[o]) | (UInt32(d[o + 1]) << 8) | (UInt32(d[o + 2]) << 16) | (UInt32(d[o + 3]) << 24)
    }
}

// MARK: - Generic Gallery Collector Runtime

struct GalleryRankingEntry: Identifiable, Hashable {
    let id: String
    let rank: Int
    let title: String
    let creatorName: String
    let creatorID: String
    let thumbURL: URL?
    let pageCount: Int
}

@MainActor
final class GenericGalleryCollectorController: ObservableObject {
    let addonID: String
    let displayName: String
    let accentHex: UInt32
    let config: GalleryCollectorAddonConfig

    @Published var isHostMatched = false
    @Published var isPanelExpanded = false
    @Published var currentItemID: String?
    @Published var currentCreatorID: String?
    @Published var isProcessing = false
    @Published var progress: Double = 0
    @Published var statusText = ""
    @Published var downloadedIDs: Set<String> = []
    @Published var rankingEntries: [GalleryRankingEntry] = []
    @Published var isLoadingRanking = false
    @Published var selectedRankingModeID: String

    private var activeTask: Task<Void, Never>?
    private let thumbCache = NSCache<NSString, UIImage>()

    private var historyFileURL: URL {
        AppPathConfig.shared.directoryURL(for: .reexAddons)
            .appendingPathComponent("gallery_history_\(addonID).json")
    }

    private var saveDirectory: URL {
        let base = AppPathConfig.shared.directoryURL(for: .revolverDownloads)
        let sub = config.saveSubfolder.trimmingCharacters(in: .whitespacesAndNewlines)
        let dir = sub.isEmpty ? base : base.appendingPathComponent(sub, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    init(manifest: ReEXAddonManifest, config: GalleryCollectorAddonConfig) {
        self.addonID = manifest.id
        self.displayName = manifest.name
        self.accentHex = manifest.accentHex
        self.config = config
        self.selectedRankingModeID = config.rankingModes.first?.id ?? "daily"
        thumbCache.countLimit = max(30, min(config.maxThumbnailCacheCount, 120))
        loadHistory()
    }

    func handlePageFinished(url: URL) {
        let host = (url.host ?? "").lowercased()
        isHostMatched = config.hostPatterns.contains { pat in
            let p = pat.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
            return !p.isEmpty && (host == p || host.hasSuffix("." + p))
        }
        guard isHostMatched else {
            currentItemID = nil
            currentCreatorID = nil
            return
        }
        let full = url.absoluteString
        currentItemID = firstCaptureGroup(in: full, pattern: config.itemIDRegex)
        currentCreatorID = firstCaptureGroup(in: full, pattern: config.creatorIDRegex)
    }

    func cancelActive() {
        activeTask?.cancel()
        activeTask = nil
        isProcessing = false
        statusText = "キャンセルしました"
    }

    func clearHistory() {
        downloadedIDs.removeAll()
        saveHistory()
        statusText = "履歴をクリアしました"
    }

    // MARK: - Single / Batch / Creator Downloads

    func downloadCurrentItem(webView: WKWebView) {
        guard let itemID = currentItemID else {
            statusText = "作品ページを開いてから実行してください"
            return
        }
        startBatch(itemIDs: [itemID], webView: webView, archiveNamePrefix: nil)
    }

    func downloadCreatorAll(webView: WKWebView) {
        activeTask?.cancel()
        isProcessing = true
        progress = 0
        statusText = "作家の作品一覧を取得中..."

        activeTask = Task { [weak self] in
            guard let self else { return }
            let cookies = await getCookies(from: webView)
            var creatorID = currentCreatorID
            if creatorID == nil, let itemID = currentItemID {
                if let detail = await fetchItemDetail(itemID: itemID, cookies: cookies) {
                    creatorID = detail.creatorID
                }
            }
            guard let cid = creatorID, !cid.isEmpty else {
                isProcessing = false
                statusText = "作家IDを取得できませんでした"
                return
            }
            let allIDs = await fetchCreatorWorkIDs(creatorID: cid, cookies: cookies)
            let pending = allIDs.filter { !downloadedIDs.contains($0) }
            guard !pending.isEmpty else {
                isProcessing = false
                statusText = "未取得の作品はありません（全 \(allIDs.count) 件取得済み）"
                return
            }
            await runBatch(itemIDs: pending, cookies: cookies, creatorFolder: "creator_\(cid)")
        }
    }

    func downloadRankingItems(_ ids: [String], webView: WKWebView) {
        let pending = ids.filter { !downloadedIDs.contains($0) }
        guard !pending.isEmpty else {
            statusText = "選択作品はすべて取得済みです"
            return
        }
        startBatch(itemIDs: pending, webView: webView, archiveNamePrefix: "ranking")
    }

    func loadRanking(webView: WKWebView, page: Int = 1) async {
        guard let mode = config.rankingModes.first(where: { $0.id == selectedRankingModeID }) else { return }
        isLoadingRanking = true
        defer { isLoadingRanking = false }
        let urlStr = config.rankingURLTemplate
            .replacingOccurrences(of: "{mode}", with: mode.queryValue)
            .replacingOccurrences(of: "{page}", with: String(page))
        guard let url = URL(string: urlStr) else { return }
        let cookies = await getCookies(from: webView)
        guard let data = await fetchData(url: url, cookies: cookies),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let contents = json["contents"] as? [[String: Any]] else {
            return
        }
        rankingEntries = contents.compactMap { item in
            let idVal = item["illust_id"].map { "\($0)" } ?? (item["id"] as? String ?? "")
            guard !idVal.isEmpty else { return nil }
            return GalleryRankingEntry(
                id: idVal,
                rank: item["rank"] as? Int ?? 0,
                title: item["title"] as? String ?? idVal,
                creatorName: item["user_name"] as? String ?? "",
                creatorID: item["user_id"].map { "\($0)" } ?? "",
                thumbURL: (item["url"] as? String).flatMap(URL.init(string:)),
                pageCount: Int("\(item["illust_page_count"] ?? 1)") ?? 1
            )
        }
    }

    func loadThumbImage(url: URL, webView: WKWebView) async -> UIImage? {
        let key = url.absoluteString as NSString
        if let cached = thumbCache.object(forKey: key) { return cached }
        let cookies = await getCookies(from: webView)
        guard let data = await fetchData(url: url, cookies: cookies),
              let img = UIImage(data: data) else { return nil }
        thumbCache.setObject(img, forKey: key)
        return img
    }

    private func startBatch(itemIDs: [String], webView: WKWebView, archiveNamePrefix: String?) {
        activeTask?.cancel()
        isProcessing = true
        progress = 0
        statusText = "準備中 (\(itemIDs.count)件)..."
        activeTask = Task { [weak self] in
            guard let self else { return }
            let cookies = await getCookies(from: webView)
            await runBatch(itemIDs: itemIDs, cookies: cookies, creatorFolder: archiveNamePrefix)
        }
    }

    private func runBatch(itemIDs: [String], cookies: [HTTPCookie], creatorFolder: String?) async {
        let total = max(itemIDs.count, 1)
        var doneCount = 0
        let targetDir: URL = {
            if let sub = creatorFolder, !sub.isEmpty {
                let d = saveDirectory.appendingPathComponent(sub, isDirectory: true)
                try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
                return d
            }
            return saveDirectory
        }()

        for itemID in itemIDs {
            if Task.isCancelled { break }
            statusText = "取得中 (\(doneCount + 1)/\(itemIDs.count)) ID:\(itemID)"
            let ok = await downloadSingleWork(itemID: itemID, cookies: cookies, targetDir: targetDir)
            if ok {
                downloadedIDs.insert(itemID)
                saveHistory()
            }
            doneCount += 1
            progress = Double(doneCount) / Double(total)
        }

        isProcessing = false
        if !Task.isCancelled {
            statusText = "完了 (\(doneCount)/\(itemIDs.count) 件保存)"
            ReEXToastManager.shared.show("\(displayName): \(doneCount) 件保存完了")
        }
    }

    private struct WorkDetail {
        let title: String
        let creatorName: String
        let creatorID: String
        let isAnimated: Bool
    }

    private func fetchItemDetail(itemID: String, cookies: [HTTPCookie]) async -> WorkDetail? {
        let urlStr = config.itemDetailURLTemplate.replacingOccurrences(of: "{id}", with: itemID)
        guard let url = URL(string: urlStr),
              let data = await fetchData(url: url, cookies: cookies),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let body = json["body"] as? [String: Any] else { return nil }
        let title = (body["illustTitle"] as? String) ?? (body["title"] as? String) ?? itemID
        let creator = (body["userName"] as? String) ?? ""
        let creatorID = body["userId"].map { "\($0)" } ?? ""
        let typeCode = body["illustType"] as? Int ?? 0
        return WorkDetail(title: title, creatorName: creator, creatorID: creatorID, isAnimated: typeCode == 2)
    }

    private func fetchCreatorWorkIDs(creatorID: String, cookies: [HTTPCookie]) async -> [String] {
        let urlStr = config.creatorProfileURLTemplate.replacingOccurrences(of: "{creatorId}", with: creatorID)
        guard let url = URL(string: urlStr),
              let data = await fetchData(url: url, cookies: cookies),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let body = json["body"] as? [String: Any] else { return [] }
        var ids: [String] = []
        if let illusts = body["illusts"] as? [String: Any] { ids.append(contentsOf: illusts.keys) }
        if let manga = body["manga"] as? [String: Any] { ids.append(contentsOf: manga.keys) }
        return ids.sorted { (Int($0) ?? 0) > (Int($1) ?? 0) }
    }

    private func downloadSingleWork(itemID: String, cookies: [HTTPCookie], targetDir: URL) async -> Bool {
        let detail = await fetchItemDetail(itemID: itemID, cookies: cookies)
        let safeTitle = TrackMetadataNormalizer.sanitizeSongFileName(detail?.title ?? itemID, fallback: itemID)

        // Animated frame-ZIP -> GIF path
        if detail?.isAnimated == true && !config.animationMetaURLTemplate.isEmpty {
            let metaStr = config.animationMetaURLTemplate.replacingOccurrences(of: "{id}", with: itemID)
            if let metaURL = URL(string: metaStr),
               let metaData = await fetchData(url: metaURL, cookies: cookies),
               let json = try? JSONSerialization.jsonObject(with: metaData) as? [String: Any],
               let body = json["body"] as? [String: Any],
               let zipStr = (body["originalSrc"] as? String) ?? (body["src"] as? String),
               let zipURL = URL(string: zipStr),
               let rawFrames = body["frames"] as? [[String: Any]],
               let zipData = await fetchData(url: zipURL, cookies: cookies) {
                let frames = rawFrames.compactMap { f -> LightweightFrameZipToGIF.FrameTiming? in
                    guard let file = f["file"] as? String else { return nil }
                    return .init(fileName: file, delayMs: f["delay"] as? Int ?? 60)
                }
                let outGIF = targetDir.appendingPathComponent("\(safeTitle)_\(itemID).gif")
                if (try? LightweightFrameZipToGIF.convert(zipData: zipData, frames: frames, outputURL: outGIF)) != nil {
                    return true
                }
            }
        }

        // Standard single / multi-page image path (streaming ZIP for multi-page -> zero RAM spike!)
        let pagesStr = config.itemPagesURLTemplate.replacingOccurrences(of: "{id}", with: itemID)
        guard let pagesURL = URL(string: pagesStr),
              let pagesData = await fetchData(url: pagesURL, cookies: cookies),
              let json = try? JSONSerialization.jsonObject(with: pagesData) as? [String: Any],
              let body = json["body"] as? [[String: Any]] else { return false }

        let imageURLs: [URL] = body.compactMap { page in
            let urls = page["urls"] as? [String: Any]
            let s = (urls?["original"] as? String) ?? (urls?["regular"] as? String)
            return s.flatMap(URL.init(string:))
        }
        guard !imageURLs.isEmpty else { return false }

        if imageURLs.count == 1 {
            guard let imgData = await fetchData(url: imageURLs[0], cookies: cookies) else { return false }
            let ext = imageURLs[0].pathExtension.isEmpty ? "jpg" : imageURLs[0].pathExtension
            let outFile = targetDir.appendingPathComponent("\(safeTitle)_\(itemID).\(ext)")
            try? imgData.write(to: outFile, options: .atomic)
            return true
        } else {
            let zipOut = targetDir.appendingPathComponent("\(safeTitle)_\(itemID).zip")
            guard let writer = try? LightweightStreamingZipWriter(outputURL: zipOut) else { return false }
            for (idx, imgURL) in imageURLs.enumerated() {
                if Task.isCancelled { break }
                if let imgData = await fetchData(url: imgURL, cookies: cookies) {
                    let ext = imgURL.pathExtension.isEmpty ? "jpg" : imgURL.pathExtension
                    let pageName = String(format: "%03d.%@", idx + 1, ext)
                    try? writer.addFile(name: pageName, data: imgData)
                }
            }
            try? writer.finish()
            return true
        }
    }

    private func fetchData(url: URL, cookies: [HTTPCookie]) async -> Data? {
        var req = URLRequest(url: url)
        req.timeoutInterval = 20
        if !config.refererURL.isEmpty {
            req.setValue(config.refererURL, forHTTPHeaderField: "Referer")
        }
        for (k, v) in config.customHeaders {
            req.setValue(v, forHTTPHeaderField: k)
        }
        let matching = cookies.filter {
            let d = $0.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
            let h = (url.host ?? "").lowercased()
            return !d.isEmpty && (h == d || h.hasSuffix("." + d))
        }
        for (k, v) in HTTPCookie.requestHeaderFields(with: matching) {
            req.setValue(v, forHTTPHeaderField: k)
        }
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse,
              (200...299).contains(http.statusCode) else { return nil }
        return data
    }

    private func getCookies(from webView: WKWebView) async -> [HTTPCookie] {
        await withCheckedContinuation { cont in
            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { list in
                cont.resume(returning: list)
            }
        }
    }

    private func firstCaptureGroup(in text: String, pattern: String) -> String? {
        guard !pattern.isEmpty, let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = text as NSString
        guard let m = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
              m.numberOfRanges >= 2 else { return nil }
        return ns.substring(with: m.range(at: 1))
    }

    private func loadHistory() {
        if let data = try? Data(contentsOf: historyFileURL),
           let list = try? JSONDecoder().decode([String].self, from: data) {
            downloadedIDs = Set(list)
        }
    }

    private func saveHistory() {
        if let data = try? JSONEncoder().encode(Array(downloadedIDs)) {
            try? data.write(to: historyFileURL, options: .atomic)
        }
    }
}

// MARK: - Floating FAB Overlay + Ranking Sheet

struct GenericGalleryCollectorOverlayView: View {
    @ObservedObject var controller: GenericGalleryCollectorController
    let webView: WKWebView
    @State private var showRankingSheet = false

    private var accent: Color { Color(hex: controller.accentHex) }

    var body: some View {
        if controller.isHostMatched {
            VStack(alignment: .trailing, spacing: 8) {
                if controller.isPanelExpanded {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text(controller.displayName)
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.white)
                            Spacer()
                            Text("履歴 \(controller.downloadedIDs.count)")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(ReEXTheme.textSecondary)
                        }

                        if controller.isProcessing {
                            ProgressView(value: controller.progress)
                                .tint(accent)
                            Button("キャンセル") {
                                controller.cancelActive()
                            }
                            .font(.caption.weight(.bold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 7)
                            .background(ReEXTheme.danger.opacity(0.2))
                            .foregroundStyle(ReEXTheme.danger)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                        } else {
                            Button {
                                controller.downloadCurrentItem(webView: webView)
                            } label: {
                                Label(controller.currentItemID != nil ? "この作品を保存" : "作品ページ未検出", systemImage: "arrow.down.circle.fill")
                                    .font(.caption.weight(.bold))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 8)
                                    .background(controller.currentItemID != nil ? accent : ReEXTheme.surfaceElevated)
                                    .foregroundStyle(controller.currentItemID != nil ? .black : ReEXTheme.textSecondary)
                                    .clipShape(RoundedRectangle(cornerRadius: 9))
                            }
                            .disabled(controller.currentItemID == nil)

                            HStack(spacing: 6) {
                                Button {
                                    controller.downloadCreatorAll(webView: webView)
                                } label: {
                                    Label("作家一括", systemImage: "person.2.fill")
                                        .font(.caption2.weight(.bold))
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 8)
                                        .background(ReEXTheme.surfaceElevated)
                                        .foregroundStyle(.white)
                                        .clipShape(RoundedRectangle(cornerRadius: 8))
                                }

                                if !controller.config.rankingURLTemplate.isEmpty {
                                    Button {
                                        showRankingSheet = true
                                    } label: {
                                        Label("ランキング", systemImage: "crown.fill")
                                            .font(.caption2.weight(.bold))
                                            .frame(maxWidth: .infinity)
                                            .padding(.vertical, 8)
                                            .background(ReEXTheme.surfaceElevated)
                                            .foregroundStyle(accent)
                                            .clipShape(RoundedRectangle(cornerRadius: 8))
                                    }
                                }

                                Button {
                                    controller.clearHistory()
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.caption)
                                        .padding(8)
                                        .background(ReEXTheme.surfaceElevated)
                                        .foregroundStyle(ReEXTheme.danger)
                                        .clipShape(RoundedRectangle(cornerRadius: 8))
                                }
                            }
                        }

                        if !controller.statusText.isEmpty {
                            Text(controller.statusText)
                                .font(.caption2)
                                .foregroundStyle(ReEXTheme.textSecondary)
                                .lineLimit(2)
                        }
                    }
                    .padding(12)
                    .frame(width: 256)
                    .background(ReEXTheme.surface.opacity(0.96))
                    .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.white.opacity(0.12), lineWidth: 1))
                    .clipShape(RoundedRectangle(cornerRadius: 14))
                    .shadow(color: .black.opacity(0.45), radius: 10, y: 4)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }

                Button {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                        controller.isPanelExpanded.toggle()
                    }
                } label: {
                    HStack(spacing: 6) {
                        if controller.isProcessing {
                            ProgressView().tint(.black).scaleEffect(0.75)
                        } else {
                            Image(systemName: controller.isPanelExpanded ? "xmark" : "arrow.down.circle.fill")
                        }
                        Text(controller.displayName)
                            .font(.caption.weight(.bold))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(accent)
                    .foregroundStyle(.black)
                    .clipShape(Capsule())
                    .shadow(color: .black.opacity(0.35), radius: 6, y: 3)
                }
            }
            .padding(.trailing, 12)
            .padding(.bottom, 118)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            .sheet(isPresented: $showRankingSheet) {
                GenericGalleryRankingSheet(controller: controller, webView: webView)
            }
        }
    }
}

struct GenericGalleryRankingSheet: View {
    @ObservedObject var controller: GenericGalleryCollectorController
    let webView: WKWebView
    @Environment(\.dismiss) private var dismiss
    @State private var selectedIDs: Set<String> = []

    var body: some View {
        NavigationStack {
            VStack(spacing: 8) {
                if !controller.config.rankingModes.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(controller.config.rankingModes) { mode in
                                let sel = controller.selectedRankingModeID == mode.id
                                Button {
                                    controller.selectedRankingModeID = mode.id
                                    Task { await controller.loadRanking(webView: webView) }
                                } label: {
                                    Text(mode.title)
                                        .font(.caption.weight(.bold))
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 6)
                                        .background(sel ? ReEXTheme.accent : ReEXTheme.surface)
                                        .foregroundStyle(sel ? .black : .white)
                                        .clipShape(Capsule())
                                }
                            }
                        }
                        .padding(.horizontal, 14)
                    }
                }

                if controller.isLoadingRanking {
                    Spacer()
                    ProgressView("ランキングを読み込み中...").tint(ReEXTheme.accent)
                    Spacer()
                } else {
                    List(controller.rankingEntries) { item in
                        HStack(spacing: 10) {
                            Button {
                                if selectedIDs.contains(item.id) { selectedIDs.remove(item.id) }
                                else { selectedIDs.insert(item.id) }
                            } label: {
                                Image(systemName: selectedIDs.contains(item.id) ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(selectedIDs.contains(item.id) ? ReEXTheme.accent : ReEXTheme.textSecondary)
                            }
                            .buttonStyle(.plain)

                            VStack(alignment: .leading, spacing: 2) {
                                Text("#\(item.rank) \(item.title)")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                Text("\(item.creatorName) · \(item.pageCount)P")
                                    .font(.caption2)
                                    .foregroundStyle(ReEXTheme.textSecondary)
                            }
                            Spacer()
                            if controller.downloadedIDs.contains(item.id) {
                                Image(systemName: "checkmark.seal.fill")
                                    .foregroundStyle(ReEXTheme.success)
                            }
                        }
                        .listRowBackground(ReEXTheme.surface)
                    }
                    .scrollContentBackground(.hidden)
                }
            }
            .background(ReEXTheme.background.ignoresSafeArea())
            .navigationTitle("\(controller.displayName) ランキング")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("閉じる") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("選択DL (\(selectedIDs.count))") {
                        controller.downloadRankingItems(Array(selectedIDs), webView: webView)
                        dismiss()
                    }
                    .disabled(selectedIDs.isEmpty)
                    .fontWeight(.bold)
                }
            }
            .task {
                if controller.rankingEntries.isEmpty {
                    await controller.loadRanking(webView: webView)
                }
            }
        }
    }
}

@MainActor
final class GenericGalleryCollectorBrowserPlugin: ReEXBrowserExtensionPlugin {
    let id: String
    let displayName: String
    let controller: GenericGalleryCollectorController

    init(manifest: ReEXAddonManifest, config: GalleryCollectorAddonConfig) {
        self.id = manifest.id
        self.displayName = manifest.name
        self.controller = GenericGalleryCollectorController(manifest: manifest, config: config)
    }

    func webViewDidFinishNavigation(_ webView: WKWebView, url: URL) {
        controller.handlePageFinished(url: url)
    }

    func makeFloatingOverlay(webView: WKWebView) -> AnyView? {
        AnyView(GenericGalleryCollectorOverlayView(controller: controller, webView: webView))
    }
}
