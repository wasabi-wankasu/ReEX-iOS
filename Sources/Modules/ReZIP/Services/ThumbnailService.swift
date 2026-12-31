// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import UIKit
import CryptoKit

final class ThumbnailService {
    static let shared = ThumbnailService()

    private let memCache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 120
        return c
    }()

    private var diskDir: URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let dir = caches.appendingPathComponent("ReZIPThumbnails", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    private init() {}

    func thumbnail(for workURL: URL) async -> UIImage? {
        let key = cacheKey(for: workURL)
        if let hit = memCache.object(forKey: key as NSString) {
            return hit
        }
        let diskFile = diskDir.appendingPathComponent("\(key).jpg")
        if let data = try? Data(contentsOf: diskFile), let img = UIImage(data: data) {
            memCache.setObject(img, forKey: key as NSString)
            return img
        }

        let generated: UIImage? = await Task.detached(priority: .utility) {
            guard let imgData = Self.extractFirstImageData(from: workURL),
                  let decoded = ImageCache.decodeImage(from: imgData, maxPixelSize: 360) else {
                return nil
            }
            if let jpeg = decoded.jpegData(compressionQuality: 0.72) {
                try? jpeg.write(to: diskFile, options: .atomic)
            }
            return decoded
        }.value

        if let generated {
            memCache.setObject(generated, forKey: key as NSString)
        }
        return generated
    }

    func clearCache() {
        memCache.removeAllObjects()
        try? FileManager.default.removeItem(at: diskDir)
    }

    private func cacheKey(for url: URL) -> String {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let mod = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let raw = "\(url.path)|\(Int(mod))"
        let digest = SHA256.hash(data: Data(raw.utf8))
        return digest.prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    private static func extractFirstImageData(from url: URL, depth: Int = 0) -> Data? {
        guard depth < 3 else { return nil }
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return nil }

        if isDir.boolValue {
            guard let items = try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])
                .sorted(by: { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }) else {
                return nil
            }
            // 1. 直接の画像
            if let firstImg = items.first(where: { ZipEngine.isImagePath($0.lastPathComponent) }) {
                return try? Data(contentsOf: firstImg)
            }
            // 2. 先頭の ZIP
            if let firstZip = items.first(where: { $0.pathExtension.lowercased() == "zip" }),
               let d = extractFirstImageFromZip(firstZip) {
                return d
            }
            // 3. サブフォルダを再帰探索
            for sub in items {
                if (try? sub.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
                   let d = extractFirstImageData(from: sub, depth: depth + 1) {
                    return d
                }
            }
            return nil
        } else if url.pathExtension.lowercased() == "zip" {
            return extractFirstImageFromZip(url)
        }
        return nil
    }

    private static func extractFirstImageFromZip(_ zipURL: URL) -> Data? {
        guard let entries = try? ZipEngine.parseLocalDirectory(url: zipURL)
            .filter({ !ZipEngine.isIgnoredPath($0.name) }) else { return nil }

        let imgs = entries
            .filter { ZipEngine.isImagePath($0.name) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        if let first = imgs.first {
            return try? ZipEngine.extractLocalEntry(url: zipURL, entry: first)
        }

        let nested = entries
            .filter { $0.name.lowercased().hasSuffix(".zip") }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        if let firstNested = nested.first,
           let innerZipData = try? ZipEngine.extractLocalEntry(url: zipURL, entry: firstNested),
           let innerEntries = try? ZipEngine.parseInMemoryZip(data: innerZipData) {
            let innerImgs = innerEntries
                .filter { ZipEngine.isImagePath($0.name) }
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            if let firstInner = innerImgs.first {
                return try? ZipEngine.extractEntryFromChunk(chunk: innerZipData, chunkBaseOffset: 0, entry: firstInner)
            }
        }
        return nil
    }
}
