// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import Foundation

/// Api監視.js (Domain Redirect & Response URL Collector v5.0.1) の全フレーム軽量フック
/// UIは完全にSwiftUI側で描画し、ON/OFFトグルや設定変更は window.__REV_DRBC_SET_CONFIG__ で即時反映する。
enum DRBCInjectedScript {
    static let source: String = #"""
    (function () {
      'use strict';
      if (window.__REV_DRBC_INSTALLED__) return;
      window.__REV_DRBC_INSTALLED__ = true;

      const MAX_BODY_SCAN_LEN = 180000;
      const URL_REGEX = /https?:\/\/[^\s"'<>`\\)\]}]+/gi;

      const state = {
        enabled: true,
        blockEnabled: true,
        autoCaptureEnabled: true,
        domains: []
      };

      function normalizeDomain(input) {
        if (!input || typeof input !== 'string') return '';
        let s = input.trim().toLowerCase();
        if (!s) return '';
        if (s.includes('://')) {
          try { s = new URL(s).hostname.toLowerCase(); } catch (_) {}
        } else {
          s = s.split('/')[0].split(':')[0];
        }
        return s.replace(/^\.+|\.+$/g, '');
      }

      function toAbsUrl(raw) {
        if (!raw || typeof raw !== 'string') return '';
        const t = raw.trim();
        if (!t || t === '#' || t.startsWith('javascript:')) return '';
        try { return new URL(t, window.location.href).href; } catch (_) { return ''; }
      }

      function extractHost(url) {
        try { return new URL(url).hostname.toLowerCase(); } catch (_) { return ''; }
      }

      function matchesTargetDomains(url) {
        if (!url || !state.domains.length) return false;
        const h = extractHost(url);
        const low = url.toLowerCase();
        for (let i = 0; i < state.domains.length; i++) {
          const d = state.domains[i];
          if ((h && (h === d || h.endsWith('.' + d))) || low.includes(d)) return true;
        }
        return false;
      }

      function shouldBlock(rawUrl) {
        if (!state.enabled || !state.blockEnabled || !state.domains.length) return false;
        const abs = toAbsUrl(rawUrl);
        return abs ? matchesTargetDomains(abs) : false;
      }

      function extractUrlsFromText(text) {
        if (!text || typeof text !== 'string') return [];
        const slice = text.length > MAX_BODY_SCAN_LEN ? text.slice(0, MAX_BODY_SCAN_LEN) : text;
        if (!slice.includes('http')) return [];

        const seen = new Set();
        const out = [];
        const add = (u) => {
          if (!u || typeof u !== 'string') return;
          const c = u.trim().replace(/[.,;]+$/, '');
          if (c.startsWith('http') && !seen.has(c) && out.length < 60) {
            seen.add(c);
            out.push(c);
          }
        };

        const t = slice.trim();
        if ((t.startsWith('{') && t.endsWith('}')) || (t.startsWith('[') && t.endsWith(']'))) {
          try {
            const walk = (n, d) => {
              if (d > 10 || n == null || out.length >= 60) return;
              if (typeof n === 'string') {
                if (n.startsWith('http://') || n.startsWith('https://')) add(n);
                else if (n.includes('http')) {
                  const ms = n.match(URL_REGEX);
                  if (ms) ms.forEach(add);
                }
              } else if (Array.isArray(n)) {
                for (let i = 0; i < n.length; i++) walk(n[i], d + 1);
              } else if (typeof n === 'object') {
                const vals = Object.values(n);
                for (let i = 0; i < vals.length; i++) walk(vals[i], d + 1);
              }
            };
            walk(JSON.parse(t), 0);
          } catch (_) {}
        }

        const decoded = slice
          .replace(/\\\//g, '/')
          .replace(/\\u0026/gi, '&')
          .replace(/\\u003d/gi, '=')
          .replace(/\\u003f/gi, '?')
          .replace(/&amp;/gi, '&');
        const matches = decoded.match(URL_REGEX);
        if (matches) matches.forEach(add);
        return out;
      }

      function post(type, payload) {
        if (!state.enabled && type !== 'HELLO') return;
        try {
          if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.drbcBridge) {
            window.webkit.messageHandlers.drbcBridge.postMessage({
              type: type,
              frameUrl: window.location.href,
              payload: payload || {}
            });
          }
        } catch (_) {}
      }

      function emitNet(kind, url, extra) {
        if (!state.enabled) return;
        const abs = toAbsUrl(url);
        if (!abs) return;
        const e = extra || {};
        post('NET', {
          kind: kind,
          url: abs,
          method: e.method || '',
          status: e.status !== undefined ? String(e.status) : '',
          blocked: Boolean(e.blocked),
          extractedUrls: Array.isArray(e.extractedUrls) ? e.extractedUrls : []
        });
      }

      function emitBlock(kind, url, method) {
        post('BLOCK', {
          kind: kind,
          url: url,
          method: method || ''
        });
        emitNet(kind, url, { method: method || '', blocked: true });
      }

      // Live config update from Swift
      window.__REV_DRBC_SET_CONFIG__ = function (cfg) {
        if (!cfg || typeof cfg !== 'object') return;
        if (typeof cfg.enabled === 'boolean') state.enabled = cfg.enabled;
        if (typeof cfg.blockEnabled === 'boolean') state.blockEnabled = cfg.blockEnabled;
        if (typeof cfg.autoCaptureEnabled === 'boolean') state.autoCaptureEnabled = cfg.autoCaptureEnabled;
        if (Array.isArray(cfg.domains)) {
          state.domains = Array.from(new Set(cfg.domains.map(normalizeDomain).filter(Boolean)));
        }
      };

      // Hooks
      try {
        const origOpen = window.open;
        if (typeof origOpen === 'function') {
          window.open = function (url) {
            const abs = toAbsUrl(url);
            if (abs && shouldBlock(abs)) {
              emitBlock('open', abs, '');
              return null;
            }
            if (abs) emitNet('open', abs);
            return origOpen.apply(this, arguments);
          };
        }
      } catch (_) {}

      try {
        const ap = window.HTMLAnchorElement && window.HTMLAnchorElement.prototype;
        if (ap && typeof ap.click === 'function') {
          const orig = ap.click;
          ap.click = function () {
            const abs = toAbsUrl(this.getAttribute('href') || this.href);
            if (abs && shouldBlock(abs)) {
              emitBlock('a.click', abs, '');
              return;
            }
            if (abs) emitNet('a.click', abs);
            return orig.apply(this, arguments);
          };
        }
      } catch (_) {}

      try {
        const fp = window.HTMLFormElement && window.HTMLFormElement.prototype;
        if (fp && typeof fp.submit === 'function') {
          const orig = fp.submit;
          fp.submit = function () {
            const method = (this.getAttribute('method') || 'GET').toUpperCase();
            let target = toAbsUrl(this.getAttribute('action') || this.action || window.location.href);
            if (method === 'GET' && target) {
              try {
                const qs = new URLSearchParams(new FormData(this)).toString();
                if (qs) target += (target.includes('?') ? '&' : '?') + qs;
              } catch (_) {}
            }
            if (target && shouldBlock(target)) {
              emitBlock('form', target, method);
              return;
            }
            if (target) emitNet('form', target, { method: method });
            return orig.apply(this, arguments);
          };
        }
      } catch (_) {}

      try {
        const lp = window.Location && window.Location.prototype;
        if (lp) {
          ['assign', 'replace'].forEach((fn) => {
            if (typeof lp[fn] === 'function') {
              const orig = lp[fn];
              lp[fn] = function (url) {
                const abs = toAbsUrl(url);
                if (abs && shouldBlock(abs)) {
                  emitBlock('loc.' + fn, abs, '');
                  return;
                }
                return orig.apply(this, arguments);
              };
            }
          });
        }
      } catch (_) {}

      window.addEventListener('click', (e) => {
        if (!state.enabled || !(e.target instanceof Element)) return;
        const a = e.target.closest('a[href]');
        if (!a) return;
        const abs = toAbsUrl(a.getAttribute('href') || a.href);
        if (abs && shouldBlock(abs)) {
          e.preventDefault();
          e.stopPropagation();
          e.stopImmediatePropagation();
          emitBlock('click', abs, '');
        }
      }, true);

      window.addEventListener('submit', (e) => {
        if (!state.enabled || !(e.target instanceof HTMLFormElement)) return;
        const abs = toAbsUrl(e.target.getAttribute('action') || e.target.action || window.location.href);
        if (abs && shouldBlock(abs)) {
          e.preventDefault();
          e.stopPropagation();
          e.stopImmediatePropagation();
          emitBlock('submit', abs, '');
        }
      }, true);

      // fetch
      try {
        const origFetch = window.fetch;
        if (typeof origFetch === 'function') {
          window.fetch = function (input, init) {
            if (!state.enabled) return origFetch.apply(this, arguments);
            const reqUrl = typeof input === 'string' ? input : (input && input.url) || '';
            const method = ((init && init.method) || (input && input.method) || 'GET').toUpperCase();
            return origFetch.apply(this, arguments).then((res) => {
              try {
                if (!state.enabled) return res;
                const finalUrl = res.url || reqUrl;
                const ct = (res.headers.get('content-type') || '').toLowerCase();
                const headerUrls = [];
                const loc = res.headers.get('location');
                if (loc) {
                  const absLoc = toAbsUrl(loc);
                  if (absLoc) headerUrls.push(absLoc);
                }
                if (ct.includes('json') || ct.includes('text') || ct.includes('xml') || ct === '') {
                  res.clone().text().then((body) => {
                    const bodyUrls = extractUrlsFromText(body);
                    const merged = headerUrls.length ? Array.from(new Set(headerUrls.concat(bodyUrls))) : bodyUrls;
                    emitNet('fetch', finalUrl, { method: method, status: res.status, extractedUrls: merged });
                  }).catch(() => emitNet('fetch', finalUrl, { method: method, status: res.status, extractedUrls: headerUrls }));
                } else {
                  emitNet('fetch', finalUrl, { method: method, status: res.status, extractedUrls: headerUrls });
                }
              } catch (_) {}
              return res;
            });
          };
        }
      } catch (_) {}

      // XHR
      try {
        const xp = window.XMLHttpRequest && window.XMLHttpRequest.prototype;
        if (xp) {
          const origOpen = xp.open;
          const origSend = xp.send;
          xp.open = function (method, url) {
            this.__revDrbc = { m: (method || 'GET').toUpperCase(), u: toAbsUrl(url) };
            return origOpen.apply(this, arguments);
          };
          xp.send = function () {
            this.addEventListener('load', function () {
              try {
                if (!state.enabled) return;
                const meta = this.__revDrbc || {};
                const finalUrl = this.responseURL || meta.u || '';
                let body = '';
                if (!this.responseType || this.responseType === 'text') body = this.responseText || '';
                else if (this.responseType === 'json' && this.response) body = JSON.stringify(this.response);
                emitNet('xhr', finalUrl, {
                  method: meta.m || 'GET',
                  status: this.status,
                  extractedUrls: extractUrlsFromText(body)
                });
              } catch (_) {}
            });
            return origSend.apply(this, arguments);
          };
        }
      } catch (_) {}

      post('HELLO', { host: window.location.hostname });
    })();
    """#
}
