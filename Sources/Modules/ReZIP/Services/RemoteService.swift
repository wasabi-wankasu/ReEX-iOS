// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import Foundation

struct RemoteProbeResult {
    let finalURL: URL
    let totalSize: Int64
    let supportsRange: Bool
}

enum RemoteServiceError: LocalizedError {
    case invalidURL
    case httpStatus(Int, String?)

    var errorDescription: String? {
        switch self {
        case .invalidURL: return "URL が正しくありません"
        case .httpStatus(let code, let msg): return "通信エラー (HTTP \(code))" + (msg.map { ": \($0)" } ?? "")
        }
    }
}

final class RemoteService: NSObject, URLSessionDownloadDelegate {
    static let shared = RemoteService()

    private var downloadContinuation: CheckedContinuation<URL, Error>?
    private var downloadProgressHandler: ((Double, Int64, Int64) -> Void)?
    private var downloadDestination: URL?

    func resolveFetchURL(raw: String, settings: AppSettings) throws -> URL {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // GitHub blob URL -> raw.githubusercontent.com
        if let regex = try? NSRegularExpression(pattern: #"^https?://github\.com/([^/]+)/([^/]+)/blob/(.+)$"#),
           let m = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
           let r1 = Range(m.range(at: 1), in: trimmed),
           let r2 = Range(m.range(at: 2), in: trimmed),
           let r3 = Range(m.range(at: 3), in: trimmed),
           let rawURL = URL(string: "https://raw.githubusercontent.com/\(trimmed[r1])/\(trimmed[r2])/\(trimmed[r3])") {
            return rawURL
        }

        // Route via optional user-configured custom HTTP proxy when explicitly selected
        if settings.fetchMode == .proxy {
            let base = settings.apiBaseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
            if !base.isEmpty,
               let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
               let proxyURL = URL(string: "\(base)/proxy?url=\(encoded)") {
                return proxyURL
            }
        }

        guard let url = URL(string: trimmed) else { throw RemoteServiceError.invalidURL }
        return url
    }

    func probe(url: URL) async throws -> RemoteProbeResult {
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue("bytes=0-0", forHTTPHeaderField: "Range")

        let (_, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            return RemoteProbeResult(finalURL: url, totalSize: 0, supportsRange: false)
        }
        let finalURL = http.url ?? url
        var totalSize: Int64 = 0
        var supportsRange = false

        if let cr = http.value(forHTTPHeaderField: "Content-Range"),
           let slash = cr.lastIndex(of: "/"),
           let parsed = Int64(cr[cr.index(after: slash)...]) {
            totalSize = parsed
            supportsRange = true
        }
        if totalSize == 0, let cl = http.value(forHTTPHeaderField: "Content-Length"), let parsed = Int64(cl) {
            totalSize = parsed
        }
        if !supportsRange {
            supportsRange = (http.statusCode == 206) ||
                ((http.value(forHTTPHeaderField: "Accept-Ranges") ?? "").lowercased() == "bytes")
        }
        return RemoteProbeResult(finalURL: finalURL, totalSize: totalSize, supportsRange: supportsRange)
    }

    func fetchRange(url: URL, start: UInt64, end: UInt64) async throws -> Data {
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue("bytes=\(start)-\(end)", forHTTPHeaderField: "Range")
        let (data, response) = try await URLSession.shared.data(for: req)
        if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
            throw RemoteServiceError.httpStatus(http.statusCode, nil)
        }
        return data
    }

    func parseRemoteZipDirectory(url: URL, totalSize: Int64) async throws -> [ZipDirectoryEntry] {
        let totalU64 = UInt64(max(0, totalSize))
        guard totalU64 >= 22 else { throw ZipEngineError.invalidZip }

        let tailLen = min(totalU64, UInt64(65557))
        let tailStart = totalU64 - tailLen
        let tailData = try await fetchRange(url: url, start: tailStart, end: totalU64 - 1)
        let (count, cdSize, cdOffset) = try ZipEngine.parseEOCD(tailData: tailData)

        let cdData: Data
        if cdOffset >= tailStart && (cdOffset + cdSize) <= totalU64 {
            let relStart = Int(cdOffset - tailStart)
            cdData = tailData.subdata(in: relStart..<(relStart + Int(cdSize)))
        } else {
            cdData = try await fetchRange(url: url, start: cdOffset, end: cdOffset + cdSize - 1)
        }
        return ZipEngine.parseCentralDirectory(cdData: cdData, count: count)
    }

    /// 進捗コールバック付きでファイルをディスクへ直接ダウンロード（メモリ消費ゼロ）
    func downloadFile(
        from url: URL,
        to destination: URL,
        onProgress: @escaping (Double, Int64, Int64) -> Void
    ) async throws -> URL {
        try await withCheckedThrowingContinuation { cont in
            self.downloadContinuation = cont
            self.downloadProgressHandler = onProgress
            self.downloadDestination = destination
            let session = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
            session.downloadTask(with: url).resume()
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let ratio = totalBytesExpectedToWrite > 0
            ? Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
            : 0
        downloadProgressHandler?(ratio, totalBytesWritten, totalBytesExpectedToWrite)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let dest = downloadDestination else { return }
        do {
            let fm = FileManager.default
            if fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) }
            try fm.moveItem(at: location, to: dest)
            let c = downloadContinuation
            downloadContinuation = nil
            c?.resume(returning: dest)
        } catch {
            let c = downloadContinuation
            downloadContinuation = nil
            c?.resume(throwing: error)
        }
        session.finishTasksAndInvalidate()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error = error {
            let c = downloadContinuation
            downloadContinuation = nil
            c?.resume(throwing: error)
            session.finishTasksAndInvalidate()
        }
    }
}
