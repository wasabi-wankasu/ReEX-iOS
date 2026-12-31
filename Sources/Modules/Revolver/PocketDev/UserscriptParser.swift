// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import Foundation

enum UserscriptParser {
    /// Parses a Tampermonkey / Greasemonkey `.user.js` file into a `UserScriptItem`.
    static func parse(rawCode: String, fallbackName: String = "Untitled Script") -> UserScriptItem {
        var name = fallbackName
        var descriptionText = ""
        var matches: [String] = []
        var runAt = "document-end"

        if let startRange = rawCode.range(of: "// ==UserScript=="),
           let endRange = rawCode.range(of: "// ==/UserScript==", range: startRange.upperBound..<rawCode.endIndex) {
            let header = String(rawCode[startRange.upperBound..<endRange.lowerBound])
            let lines = header.components(separatedBy: .newlines)

            for line in lines {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard trimmed.hasPrefix("//") else { continue }
                let body = trimmed.dropFirst(2).trimmingCharacters(in: .whitespaces)
                guard body.hasPrefix("@") else { continue }

                let parts = body.split(maxSplits: 1, whereSeparator: { $0.isWhitespace })
                guard parts.count == 2 else { continue }
                let tag = String(parts[0])
                let value = String(parts[1]).trimmingCharacters(in: .whitespaces)

                switch tag {
                case "@name":
                    if !value.isEmpty { name = value }
                case "@description":
                    descriptionText = value
                case "@match", "@include":
                    if !value.isEmpty { matches.append(value) }
                case "@run-at":
                    if value == "document-start" {
                        runAt = "document-start"
                    } else {
                        runAt = "document-end"
                    }
                default:
                    break
                }
            }
        }

        if matches.isEmpty {
            matches = ["*://*/*"]
        }

        return UserScriptItem(
            name: name,
            descriptionText: descriptionText,
            matches: matches,
            runAt: runAt,
            code: rawCode,
            isEnabled: true
        )
    }

    /// Generates JS wrapper with `@match` checks, cross-site native `GM.*Value`, and CORS-free `GM_xmlhttpRequest` via `gmBridge`.
    static func buildExecutableJS(for script: UserScriptItem) -> String {
        let escapedID = script.id.uuidString
        let matchesJSON: String
        if let data = try? JSONSerialization.data(withJSONObject: script.matches),
           let str = String(data: data, encoding: .utf8) {
            matchesJSON = str
        } else {
            matchesJSON = "[\"*://*/*\"]"
        }

        let escapedName = script.name
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")

        return """
        (function() {
          const __patterns = \(matchesJSON);
          const __href = location.href;
          function __matchPattern(pattern, url) {
            if (pattern === '*' || pattern === '*://*/*' || pattern === '<all_urls>') return true;
            try {
              const escaped = pattern
                .replace(/[.+?^${}()|[\\]\\\\]/g, '\\\\$&')
                .replace(/\\*/g, '.*');
              return new RegExp('^' + escaped + '$', 'i').test(url);
            } catch (e) {
              return false;
            }
          }
          if (!__patterns.some(p => __matchPattern(p, __href))) return;

          const __scriptId = "\(escapedID)";
          const __prefix = '__REV_GM_\(escapedID)_';
          const __gmBridge = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.gmBridge;

          const GM_getValue = (k, defVal) => {
            try {
              const raw = localStorage.getItem(__prefix + k);
              return raw === null ? defVal : JSON.parse(raw);
            } catch (e) { return defVal; }
          };
          const GM_setValue = (k, val) => {
            try {
              const serialized = JSON.stringify(val);
              localStorage.setItem(__prefix + k, serialized);
              if (__gmBridge) {
                __gmBridge.postMessage({ op: 'setValue', scriptId: __scriptId, key: k, value: serialized }).catch(() => {});
              }
            } catch (e) {}
          };
          const GM_deleteValue = (k) => {
            try {
              localStorage.removeItem(__prefix + k);
              if (__gmBridge) {
                __gmBridge.postMessage({ op: 'deleteValue', scriptId: __scriptId, key: k }).catch(() => {});
              }
            } catch (e) {}
          };
          const GM_listValues = () => {
            const out = [];
            for (let i = 0; i < localStorage.length; i++) {
              const k = localStorage.key(i);
              if (k && k.startsWith(__prefix)) out.push(k.slice(__prefix.length));
            }
            return out;
          };
          const GM_addStyle = (css) => {
            const s = document.createElement('style');
            s.textContent = css;
            (document.head || document.documentElement).appendChild(s);
            return s;
          };
          const GM_xmlhttpRequest = (details) => {
            if (!details || !details.url) return;
            if (__gmBridge) {
              __gmBridge.postMessage({
                op: 'xhr',
                method: details.method || 'GET',
                url: details.url,
                headers: details.headers || {},
                data: typeof details.data === 'string' ? details.data : '',
                timeout: details.timeout || 30000
              }).then((res) => {
                if (res && res.ok) {
                  if (typeof details.onload === 'function') details.onload(res);
                } else {
                  if (typeof details.onerror === 'function') details.onerror(res || { error: 'Network error' });
                }
              }).catch((err) => {
                if (typeof details.onerror === 'function') details.onerror({ error: String(err) });
              });
            } else {
              fetch(details.url, {
                method: details.method || 'GET',
                headers: details.headers || {},
                body: details.data || undefined
              }).then(async (r) => {
                const text = await r.text();
                if (typeof details.onload === 'function') {
                  details.onload({ status: r.status, statusText: r.statusText, responseText: text, responseHeaders: '' });
                }
              }).catch((err) => {
                if (typeof details.onerror === 'function') details.onerror({ error: String(err) });
              });
            }
          };

          const unsafeWindow = window;
          const GM_info = { script: { name: "\(escapedName)" }, scriptHandler: "Re:volver" };
          const GM = {
            getValue: async (k, defVal) => {
              if (__gmBridge) {
                try {
                  const raw = await __gmBridge.postMessage({ op: 'getValue', scriptId: __scriptId, key: k });
                  if (raw === null || raw === undefined) return defVal;
                  return JSON.parse(raw);
                } catch (e) { return defVal; }
              }
              return GM_getValue(k, defVal);
            },
            setValue: async (k, val) => {
              const serialized = JSON.stringify(val);
              try { localStorage.setItem(__prefix + k, serialized); } catch (e) {}
              if (__gmBridge) {
                await __gmBridge.postMessage({ op: 'setValue', scriptId: __scriptId, key: k, value: serialized });
              }
            },
            deleteValue: async (k) => {
              try { localStorage.removeItem(__prefix + k); } catch (e) {}
              if (__gmBridge) {
                await __gmBridge.postMessage({ op: 'deleteValue', scriptId: __scriptId, key: k });
              }
            },
            listValues: async () => {
              if (__gmBridge) {
                try {
                  const res = await __gmBridge.postMessage({ op: 'listValues', scriptId: __scriptId });
                  return Array.isArray(res) ? res : [];
                } catch (e) { return []; }
              }
              return GM_listValues();
            },
            xmlHttpRequest: GM_xmlhttpRequest,
            addStyle: GM_addStyle,
            info: GM_info
          };

          try {
        \(script.code)
          } catch (err) {
            console.error('[Userscript: \(escapedName)]', err);
          }
        })();
        """
    }
}
