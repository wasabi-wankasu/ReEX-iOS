// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import Foundation

enum JSScriptPatcher {
    /// Downloads a JS file natively via URLSession (bypasses browser CORS).
    static func fetchText(from urlString: String) async throws -> String {
        guard let url = URL(string: urlString) else {
            throw URLError(.badURL)
        }
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, _) = try await URLSession.shared.data(for: request)
        return String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
    }

    /// Extracts named numeric constants / system parameters from a downloaded JS bundle.
    static func extractConstants(from source: String, scriptURL: String, limit: Int = 400) -> [ExtractedJSConstant] {
        let patterns: [(regex: String, kind: String)] = [
            (#"(?:const|let|var)\s+([A-Za-z_$][A-Za-z0-9_$]{1,32})\s*=\s*(-?\d+(?:\.\d+)?)\b"#, "var"),
            (#"([A-Za-z_$][A-Za-z0-9_$]{1,32})\s*:\s*(-?\d+(?:\.\d+)?)\b"#, "prop"),
            (#"\.([A-Za-z_$][A-Za-z0-9_$]{1,32})\s*=\s*(-?\d+(?:\.\d+)?)\b"#, "assign")
        ]

        let nsSource = source as NSString
        let totalLen = nsSource.length
        var results: [ExtractedJSConstant] = []
        var seenMatches = Set<String>()

        // Ignore noisy CSS / SVG / common layout keys
        let noisyKeys: Set<String> = [
            "width", "height", "top", "left", "right", "bottom", "zIndex", "opacity",
            "fontSize", "lineHeight", "padding", "margin", "borderRadius", "flex",
            "x", "y", "r", "g", "b", "a", "status", "code", "type", "index", "length"
        ]

        for (pattern, kind) in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { continue }
            let matches = regex.matches(in: source, options: [], range: NSRange(location: 0, length: totalLen))

            for match in matches {
                if results.count >= limit { break }
                guard match.numberOfRanges >= 3 else { continue }

                let fullRange = match.range(at: 0)
                let nameRange = match.range(at: 1)
                let valRange = match.range(at: 2)

                let fullMatch = nsSource.substring(with: fullRange)
                let name = nsSource.substring(with: nameRange)
                let value = nsSource.substring(with: valRange)

                if noisyKeys.contains(name) { continue }
                if seenMatches.contains(fullMatch) { continue }
                seenMatches.insert(fullMatch)

                let ctxStart = max(0, fullRange.location - 28)
                let ctxEnd = min(totalLen, fullRange.location + fullRange.length + 28)
                let ctxRange = NSRange(location: ctxStart, length: ctxEnd - ctxStart)
                let snippet = nsSource.substring(with: ctxRange)
                    .replacingOccurrences(of: "\n", with: " ")
                    .replacingOccurrences(of: "\r", with: " ")

                results.append(ExtractedJSConstant(
                    id: "\(kind)_\(results.count)_\(name)_\(value)",
                    scriptURL: scriptURL,
                    name: name,
                    value: value,
                    fullMatch: fullMatch,
                    contextSnippet: snippet,
                    kind: kind
                ))
            }
        }

        return results
    }

    /// Downloads the page HTML and all matching external JS scripts, applies patch rules,
    /// rewrites relative ES module imports, and returns self-contained patched HTML.
    static func buildPatchedHTML(for pageURL: URL, rules: [JSPatchRule]) async throws -> (html: String, appliedCount: Int) {
        let enabledRules = rules.filter { $0.isEnabled && !$0.findText.isEmpty }
        var html = try await fetchText(from: pageURL.absoluteString)
        var appliedCount = 0

        // Apply rules targeting inline scripts / HTML directly if scriptFilter == "*" or "index.html"
        for rule in enabledRules where rule.scriptFilter == "*" || rule.scriptFilter.lowercased().contains(".html") {
            if html.contains(rule.findText) {
                html = html.replacingOccurrences(of: rule.findText, with: rule.replaceText)
                appliedCount += 1
            }
        }

        // Find all <script ... src="...">...</script> tags
        let scriptTagPattern = #"<script\b([^>]*?)\bsrc\s*=\s*["']([^"']+)["']([^>]*)>\s*</script>"#
        guard let regex = try? NSRegularExpression(pattern: scriptTagPattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else {
            return (html, appliedCount)
        }

        let nsHTML = html as NSString
        let matches = regex.matches(in: html, options: [], range: NSRange(location: 0, length: nsHTML.length))

        // Process in reverse order so ranges stay valid while replacing
        var mutableHTML = html
        for match in matches.reversed() {
            guard match.numberOfRanges >= 4 else { continue }
            let fullRange = match.range(at: 0)
            let beforeAttrs = nsHTML.substring(with: match.range(at: 1))
            let srcRaw = nsHTML.substring(with: match.range(at: 2))
            let afterAttrs = nsHTML.substring(with: match.range(at: 3))

            guard let resolvedURL = URL(string: srcRaw, relativeTo: pageURL)?.absoluteURL else { continue }
            let filename = resolvedURL.lastPathComponent

            let matchingRules = enabledRules.filter { rule in
                rule.scriptFilter == "*" ||
                rule.scriptFilter == filename ||
                resolvedURL.absoluteString.contains(rule.scriptFilter)
            }
            if matchingRules.isEmpty { continue }

            do {
                var jsCode = try await fetchText(from: resolvedURL.absoluteString)
                var scriptWasPatched = false
                for rule in matchingRules {
                    if jsCode.contains(rule.findText) {
                        jsCode = jsCode.replacingOccurrences(of: rule.findText, with: rule.replaceText)
                        appliedCount += 1
                        scriptWasPatched = true
                    }
                }
                guard scriptWasPatched else { continue }

                let combinedAttrs = (beforeAttrs + " " + afterAttrs)
                let isModule = combinedAttrs.lowercased().contains("module")

                if isModule {
                    jsCode = rewriteRelativeModuleImports(in: jsCode, scriptURL: resolvedURL)
                }

                // Escape </script> inside JS string literals so HTML parser doesn't break
                let safeJS = jsCode.replacingOccurrences(of: "</script", with: "<\\/script", options: .caseInsensitive)
                let replacementTag = isModule
                    ? "<script type=\"module\">\n\(safeJS)\n</script>"
                    : "<script>\n\(safeJS)\n</script>"

                if let swiftRange = Range(fullRange, in: mutableHTML) {
                    mutableHTML.replaceSubrange(swiftRange, with: replacementTag)
                }
            } catch {
                // Keep original script tag if download fails
                continue
            }
        }

        return (mutableHTML, appliedCount)
    }

    /// Rewrites relative ES module imports (`from "./foo.js"`, `import("./bar.js")`) to absolute URLs
    /// so inlined `<script type="module">` tags still load sibling chunks properly.
    private static func rewriteRelativeModuleImports(in js: String, scriptURL: URL) -> String {
        let baseDir = scriptURL.deletingLastPathComponent()
        var output = js

        let importPatterns = [
            (#"(from\s*["'])(\.\.?/[^"']+)(["'])"#),
            (#"(import\s*\(\s*["'])(\.\.?/[^"']+)(["']\s*\))"#),
            (#"(import\s*["'])(\.\.?/[^"']+)(["'])"#)
        ]

        for pattern in importPatterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { continue }
            let nsOut = output as NSString
            let matches = regex.matches(in: output, options: [], range: NSRange(location: 0, length: nsOut.length))
            for match in matches.reversed() {
                guard match.numberOfRanges >= 4 else { continue }
                let prefix = nsOut.substring(with: match.range(at: 1))
                let relPath = nsOut.substring(with: match.range(at: 2))
                let suffix = nsOut.substring(with: match.range(at: 3))
                if let absURL = URL(string: relPath, relativeTo: baseDir)?.absoluteURL.absoluteString,
                   let swiftRange = Range(match.range(at: 0), in: output) {
                    output.replaceSubrange(swiftRange, with: "\(prefix)\(absURL)\(suffix)")
                }
            }
        }
        return output
    }
}
