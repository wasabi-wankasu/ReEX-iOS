// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import Foundation

/// Native backing store for Userscript GM.*Value (cross-site persistent JSON) and GM.xmlHttpRequest (CORS-free URLSession).
actor GMBridgeStore {
    static let shared = GMBridgeStore()

    private var baseDir: URL {
        AppPathConfig.shared.directoryURL(for: .revolverGMStorage)
    }
    private let session: URLSession
    private var cache: [String: [String: String]] = [:]

    init() {
        _ = AppPathConfig.shared.directoryURL(for: .revolverGMStorage)

        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 30
        cfg.timeoutIntervalForResource = 60
        cfg.httpMaximumConnectionsPerHost = 12
        self.session = URLSession(configuration: cfg)
    }

    private func fileURL(for scriptId: String) -> URL {
        let safe = scriptId.replacingOccurrences(of: "[^A-Za-z0-9_-]", with: "_", options: .regularExpression)
        return baseDir.appendingPathComponent("\(safe).json")
    }

    private func loadDict(for scriptId: String) -> [String: String] {
        if let cached = cache[scriptId] { return cached }
        let url = fileURL(for: scriptId)
        if let data = try? Data(contentsOf: url),
           let decoded = try? JSONDecoder().decode([String: String].self, from: data) {
            cache[scriptId] = decoded
            return decoded
        }
        cache[scriptId] = [:]
        return [:]
    }

    private func saveDict(_ dict: [String: String], for scriptId: String) {
        cache[scriptId] = dict
        let url = fileURL(for: scriptId)
        if let data = try? JSONEncoder().encode(dict) {
            try? data.write(to: url, options: .atomic)
        }
    }

    func getValue(scriptId: String, key: String) -> String? {
        loadDict(for: scriptId)[key]
    }

    func setValue(scriptId: String, key: String, jsonValue: String) {
        var dict = loadDict(for: scriptId)
        dict[key] = jsonValue
        saveDict(dict, for: scriptId)
    }

    func deleteValue(scriptId: String, key: String) {
        var dict = loadDict(for: scriptId)
        dict.removeValue(forKey: key)
        saveDict(dict, for: scriptId)
    }

    func listValues(scriptId: String) -> [String] {
        Array(loadDict(for: scriptId).keys).sorted()
    }

    func xmlHttpRequest(payload: [String: Any]) async -> [String: Any] {
        guard let urlStr = payload["url"] as? String,
              let url = URL(string: urlStr) else {
            return ["ok": false, "error": "Invalid URL"]
        }

        var req = URLRequest(url: url)
        req.httpMethod = (payload["method"] as? String ?? "GET").uppercased()
        if let timeoutMs = payload["timeout"] as? Double, timeoutMs > 0 {
            req.timeoutInterval = max(5, timeoutMs / 1000.0)
        }
        if let headers = payload["headers"] as? [String: String] {
            for (k, v) in headers {
                req.setValue(v, forHTTPHeaderField: k)
            }
        }
        if let bodyStr = payload["data"] as? String, !bodyStr.isEmpty {
            req.httpBody = bodyStr.data(using: .utf8)
        }

        do {
            let (data, response) = try await session.data(for: req)
            let http = response as? HTTPURLResponse
            let status = http?.statusCode ?? 0
            let text = String(data: data, encoding: .utf8) ?? ""
            var headerLines: [String] = []
            if let allHeaders = http?.allHeaderFields {
                for (k, v) in allHeaders {
                    headerLines.append("\(k): \(v)")
                }
            }
            return [
                "ok": true,
                "status": status,
                "statusText": HTTPURLResponse.localizedString(forStatusCode: status),
                "responseText": text,
                "responseHeaders": headerLines.joined(separator: "\r\n"),
                "finalUrl": response.url?.absoluteString ?? urlStr
            ]
        } catch {
            return ["ok": false, "error": error.localizedDescription]
        }
    }
}
