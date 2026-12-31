// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import Foundation

enum InjectedScripts {
    /// Core runtime injected at `.atDocumentStart` so hooks are ready before page scripts execute.
    static let coreRuntimeJS: String = #"""
(function() {
  if (window.__PDB__) return;

  function post(type, payload) {
    try {
      if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.pdbBridge) {
        window.webkit.messageHandlers.pdbBridge.postMessage({ type: type, payload: payload });
      }
    } catch (e) {}
  }

  function safeString(val, maxLen) {
    try {
      if (val === undefined) return 'undefined';
      if (val === null) return 'null';
      var s = typeof val === 'string' ? val : JSON.stringify(val);
      if (typeof s !== 'string') s = String(val);
      return maxLen && s.length > maxLen ? s.slice(0, maxLen) + '...' : s;
    } catch (e) {
      return String(val);
    }
  }

  // MARK: - 0. Capture JSON.parse live game state objects
  var capturedObjects = [];
  var capturedSet = new WeakSet();
  var origJSONParse = JSON.parse;
  JSON.parse = function() {
    var res = origJSONParse.apply(this, arguments);
    try {
      if (res && typeof res === 'object' && !capturedSet.has(res)) {
        var keys = Object.keys(res);
        if (keys.length > 0 && keys.length < 300) {
          capturedSet.add(res);
          capturedObjects.push({
            label: 'parsed#' + capturedObjects.length,
            ref: typeof WeakRef !== 'undefined' ? new WeakRef(res) : res,
            isWeak: typeof WeakRef !== 'undefined'
          });
          if (capturedObjects.length > 100) {
            capturedObjects.shift();
          }
        }
      }
    } catch (e) {}
    return res;
  };

  // MARK: - 1. Storage Diff Monitor
  var origSetItem = Storage.prototype.setItem;
  var origRemoveItem = Storage.prototype.removeItem;
  var origClear = Storage.prototype.clear;

  Storage.prototype.setItem = function(key, value) {
    var area = this === window.localStorage ? 'localStorage' : 'sessionStorage';
    var oldVal = null;
    try { oldVal = this.getItem(key); } catch (e) {}
    origSetItem.apply(this, arguments);
    if (!String(key).startsWith('__PDB_')) {
      post('storageDiff', {
        area: area,
        action: 'set',
        key: String(key),
        oldValue: oldVal,
        newValue: String(value)
      });
    }
  };

  Storage.prototype.removeItem = function(key) {
    var area = this === window.localStorage ? 'localStorage' : 'sessionStorage';
    var oldVal = null;
    try { oldVal = this.getItem(key); } catch (e) {}
    origRemoveItem.apply(this, arguments);
    if (!String(key).startsWith('__PDB_')) {
      post('storageDiff', {
        area: area,
        action: 'remove',
        key: String(key),
        oldValue: oldVal,
        newValue: null
      });
    }
  };

  Storage.prototype.clear = function() {
    var area = this === window.localStorage ? 'localStorage' : 'sessionStorage';
    origClear.apply(this, arguments);
    post('storageDiff', {
      area: area,
      action: 'clear',
      key: '*',
      oldValue: null,
      newValue: null
    });
  };

  // MARK: - 2. Network Monitor (fetch + XHR)
  var origFetch = window.fetch;
  if (origFetch) {
    window.fetch = function(input, init) {
      var start = Date.now();
      var url = typeof input === 'string' ? input : (input && input.url ? input.url : String(input));
      var method = (init && init.method) || (input && input.method) || 'GET';
      return origFetch.apply(this, arguments).then(function(res) {
        var duration = Date.now() - start;
        try {
          var cloned = res.clone();
          cloned.text().then(function(txt) {
            post('networkLog', {
              kind: 'fetch',
              method: String(method).toUpperCase(),
              url: String(url),
              status: res.status || 0,
              durationMs: duration,
              preview: safeString(txt, 500)
            });
          }).catch(function() {
            post('networkLog', {
              kind: 'fetch',
              method: String(method).toUpperCase(),
              url: String(url),
              status: res.status || 0,
              durationMs: duration,
              preview: '[binary or unreadable]'
            });
          });
        } catch (e) {}
        return res;
      }, function(err) {
        post('networkLog', {
          kind: 'fetch',
          method: String(method).toUpperCase(),
          url: String(url),
          status: -1,
          durationMs: Date.now() - start,
          preview: safeString(err && err.message ? err.message : err, 300)
        });
        throw err;
      });
    };
  }

  var origXHROpen = XMLHttpRequest.prototype.open;
  var origXHRSend = XMLHttpRequest.prototype.send;
  XMLHttpRequest.prototype.open = function(method, url) {
    this.__pdbMethod = String(method || 'GET').toUpperCase();
    this.__pdbUrl = String(url || '');
    return origXHROpen.apply(this, arguments);
  };
  XMLHttpRequest.prototype.send = function() {
    var xhr = this;
    var start = Date.now();
    xhr.addEventListener('loadend', function() {
      var preview = '';
      try {
        if (!xhr.responseType || xhr.responseType === 'text') {
          preview = safeString(xhr.responseText, 500);
        } else {
          preview = '[' + xhr.responseType + ']';
        }
      } catch (e) {}
      post('networkLog', {
        kind: 'XHR',
        method: xhr.__pdbMethod || 'GET',
        url: xhr.__pdbUrl || '',
        status: xhr.status || 0,
        durationMs: Date.now() - start,
        preview: preview
      });
    });
    return origXHRSend.apply(this, arguments);
  };

  // MARK: - 3. Time & Speed Control
  var speedMultiplier = 1.0;
  var timeOffsetMs = 0;
  var origDateNow = Date.now.bind(Date);
  var origPerfNow = performance.now.bind(performance);
  var baseRealDate = origDateNow();
  var baseVirtualDate = baseRealDate;
  var baseRealPerf = origPerfNow();
  var baseVirtualPerf = baseRealPerf;

  function syncVirtualTime() {
    var realDate = origDateNow();
    baseVirtualDate = baseVirtualDate + (realDate - baseRealDate) * speedMultiplier;
    baseRealDate = realDate;

    var realPerf = origPerfNow();
    baseVirtualPerf = baseVirtualPerf + (realPerf - baseRealPerf) * speedMultiplier;
    baseRealPerf = realPerf;
  }

  Date.now = function() {
    return Math.floor(baseVirtualDate + (origDateNow() - baseRealDate) * speedMultiplier + timeOffsetMs);
  };

  performance.now = function() {
    return baseVirtualPerf + (origPerfNow() - baseRealPerf) * speedMultiplier + timeOffsetMs;
  };

  var origSetTimeout = window.setTimeout.bind(window);
  var origSetInterval = window.setInterval.bind(window);

  window.setTimeout = function(fn, delay) {
    var args = Array.prototype.slice.call(arguments, 2);
    var scaled = typeof delay === 'number' ? Math.max(0, delay / speedMultiplier) : delay;
    return origSetTimeout.apply(window, [fn, scaled].concat(args));
  };

  window.setInterval = function(fn, delay) {
    var args = Array.prototype.slice.call(arguments, 2);
    var scaled = typeof delay === 'number' ? Math.max(4, delay / speedMultiplier) : delay;
    return origSetInterval.apply(window, [fn, scaled].concat(args));
  };

  // MARK: - 4. Advanced Random Control (Math.random + crypto.getRandomValues)
  var origRandom = Math.random.bind(Math);
  var randomConfig = {
    mode: 'normal',        // normal | fixed | range | bias | sequence
    fixedValue: 0.001,
    minValue: 0.0,
    maxValue: 0.05,
    biasPower: 3.0,        // >1 skews toward 0, <1 skews toward 1
    sequence: [0.001, 0.5, 0.999],
    seqIndex: 0,
    hookCrypto: false,
    logEnabled: false
  };
  var randomCallCount = 0;

  function clamp01(v) {
    var n = Number(v);
    if (isNaN(n)) return 0;
    if (n < 0) return 0;
    if (n >= 1) return 0.999999999;
    return n;
  }

  function nextControlledRandom() {
    var r = origRandom();
    switch (randomConfig.mode) {
      case 'fixed':
        return clamp01(randomConfig.fixedValue);
      case 'range': {
        var lo = clamp01(randomConfig.minValue);
        var hi = clamp01(randomConfig.maxValue);
        if (hi < lo) { var t = lo; lo = hi; hi = t; }
        return clamp01(lo + r * (hi - lo));
      }
      case 'bias': {
        var p = Math.max(0.05, Math.min(20, Number(randomConfig.biasPower) || 1));
        return clamp01(Math.pow(r, p));
      }
      case 'sequence': {
        var seq = randomConfig.sequence;
        if (Array.isArray(seq) && seq.length > 0) {
          var val = seq[randomConfig.seqIndex % seq.length];
          randomConfig.seqIndex = (randomConfig.seqIndex + 1) % seq.length;
          return clamp01(val);
        }
        return r;
      }
      default:
        return r;
    }
  }

  Math.random = function() {
    var out = nextControlledRandom();
    randomCallCount++;
    if (randomConfig.logEnabled) {
      post('randomLog', { index: randomCallCount, api: 'Math.random', value: out.toFixed(6) });
    }
    return out;
  };

  if (window.crypto && typeof window.crypto.getRandomValues === 'function') {
    var origGetRandomValues = window.crypto.getRandomValues.bind(window.crypto);
    window.crypto.getRandomValues = function(typedArray) {
      if (!randomConfig.hookCrypto || randomConfig.mode === 'normal') {
        return origGetRandomValues(typedArray);
      }
      var maxInt = 255;
      if (typedArray instanceof Uint16Array) maxInt = 65535;
      else if (typedArray instanceof Uint32Array) maxInt = 4294967295;
      else if (typedArray instanceof Int8Array) maxInt = 127;
      else if (typedArray instanceof Int16Array) maxInt = 32767;
      else if (typedArray instanceof Int32Array) maxInt = 2147483647;

      for (var i = 0; i < typedArray.length; i++) {
        typedArray[i] = Math.floor(nextControlledRandom() * maxInt);
      }
      randomCallCount++;
      if (randomConfig.logEnabled) {
        post('randomLog', { index: randomCallCount, api: 'crypto', value: String(typedArray[0]) });
      }
      return typedArray;
    };
  }

  // MARK: - 5. Console Capture
  ['log', 'warn', 'error'].forEach(function(level) {
    var orig = console[level];
    if (!orig) return;
    console[level] = function() {
      try {
        var msg = Array.prototype.slice.call(arguments).map(function(a) {
          return safeString(a, 300);
        }).join(' ');
        post('consoleLog', { level: level, message: msg });
      } catch (e) {}
      return orig.apply(console, arguments);
    };
  });

  // MARK: - 6. Deep JS Game Variable Scanner (window + React Fiber + Vue + JSON.parse)
  var matchRegistry = {};
  var lastMatchIds = [];
  var nextMatchSeq = 0;

  var builtinGlobals = new Set([
    '__PDB__', '__pdbErudaShown', 'eruda', 'window', 'self', 'top', 'parent', 'frames',
    'document', 'location', 'navigator', 'history', 'screen', 'webkit', 'performance',
    'localStorage', 'sessionStorage', 'indexedDB', 'caches', 'crypto', 'styleMedia',
    'visualViewport', 'clientInformation', 'chrome', 'external', 'speechSynthesis',
    'customElements', 'cookieStore', 'scheduler', 'trustedTypes', 'navigation',
    'innerWidth', 'innerHeight', 'outerWidth', 'outerHeight', 'scrollX', 'scrollY',
    'pageXOffset', 'pageYOffset', 'screenX', 'screenY', 'screenLeft', 'screenTop',
    'devicePixelRatio', 'length', 'closed', 'name', 'status', 'origin', 'isSecureContext',
    'crossOriginIsolated', 'menubar', 'personalbar', 'scrollbars', 'statusbar', 'toolbar',
    'locationbar', 'opener', 'frameElement', 'event', 'offscreenBuffering'
  ]);

  function isDOMNode(v) {
    try {
      return (typeof Node !== 'undefined' && v instanceof Node) ||
             (typeof Window !== 'undefined' && v instanceof Window);
    } catch (e) {
      return false;
    }
  }

  function coerceValue(existing, rawValue) {
    if (typeof existing === 'number') {
      var n = Number(rawValue);
      return isNaN(n) ? existing : n;
    }
    if (typeof existing === 'boolean') {
      return (rawValue === 'true' || rawValue === '1' || rawValue === true);
    }
    if (typeof existing === 'string') {
      return String(rawValue);
    }
    try { return origJSONParse(rawValue); } catch (e) { return rawValue; }
  }

  function matchesQuery(val, queryStr) {
    if (val === null || val === undefined) return false;
    if (queryStr === null) return true;
    var numQuery = Number(queryStr);
    if (typeof val === 'number' && !isNaN(numQuery) && queryStr.trim() !== '') {
      return val === numQuery;
    }
    if (typeof val === 'string') {
      return val.toLowerCase().indexOf(queryStr.toLowerCase()) !== -1;
    }
    if (typeof val === 'boolean') {
      return String(val) === queryStr.toLowerCase();
    }
    return false;
  }

  function registerEntry(list, source, path, getter, setter, val) {
    var id = 'm_' + (nextMatchSeq++);
    var item = {
      id: id,
      source: source,
      path: path,
      valueType: typeof val,
      valuePreview: safeString(val, 120),
      getter: getter,
      setter: setter
    };
    matchRegistry[id] = item;
    list.push(item);
  }

  function walkObjectTree(rootObj, source, prefix, queryStr, list, visited, maxDepth, limit) {
    function walk(obj, pathStr, depth) {
      if (depth > maxDepth || list.length >= limit) return;
      if (!obj || (typeof obj !== 'object' && typeof obj !== 'function')) return;
      if (isDOMNode(obj)) return;
      if (visited.has(obj)) return;
      visited.add(obj);

      var keys;
      try { keys = Object.keys(obj); } catch (e) { return; }

      for (var i = 0; i < keys.length && list.length < limit; i++) {
        var k = keys[i];
        if (depth === 0 && source === 'window' && (builtinGlobals.has(k) || k.startsWith('on') || k.startsWith('webkit'))) continue;
        var val;
        try { val = obj[k]; } catch (e) { continue; }
        var nextPath = pathStr ? (pathStr + '.' + k) : k;

        if (typeof val === 'number' || typeof val === 'boolean' || (typeof val === 'string' && val.length <= 200)) {
          if (queryStr === null && typeof val === 'string' && val.length === 0) continue;
          if (matchesQuery(val, queryStr)) {
            (function(targetObj, propKey) {
              registerEntry(
                list,
                source,
                nextPath,
                function() { return targetObj[propKey]; },
                function(rawVal) {
                  targetObj[propKey] = coerceValue(targetObj[propKey], rawVal);
                  return true;
                },
                val
              );
            })(obj, k);
          }
        } else if (val && typeof val === 'object' && !isDOMNode(val)) {
          walk(val, nextPath, depth + 1);
        }
      }
    }
    walk(rootObj, prefix, 0);
  }

  function scanReactTrees(queryStr, list, visited, limit) {
    if (!document || !document.querySelectorAll) return;
    var roots = [];
    var allEls = document.querySelectorAll('*');
    var seenFibers = new WeakSet();

    for (var i = 0; i < Math.min(allEls.length, 400); i++) {
      var el = allEls[i];
      var ks = Object.keys(el);
      for (var j = 0; j < ks.length; j++) {
        if (ks[j].startsWith('__reactFiber$') || ks[j].startsWith('__reactInternalInstance$')) {
          roots.push(el[ks[j]]);
          break;
        }
      }
      if (roots.length >= 40) break;
    }

    function walkFiber(fiber, depth) {
      if (!fiber || depth > 25 || list.length >= limit || seenFibers.has(fiber)) return;
      seenFibers.add(fiber);

      var compName = 'Component';
      try {
        if (fiber.type) {
          compName = fiber.type.displayName || fiber.type.name || (typeof fiber.type === 'string' ? fiber.type : 'Component');
        }
      } catch (e) {}

      if (fiber.memoizedState && typeof fiber.type === 'function') {
        var hook = fiber.memoizedState;
        var hookIdx = 0;
        while (hook && hookIdx < 30 && list.length < limit) {
          if (hook.queue && typeof hook.queue.dispatch === 'function') {
            var val = hook.memoizedState;
            var hookPath = compName + '.state[' + hookIdx + ']';
            if (typeof val === 'number' || typeof val === 'boolean' || (typeof val === 'string' && val.length <= 200)) {
              if (matchesQuery(val, queryStr)) {
                (function(h) {
                  registerEntry(
                    list,
                    'React',
                    hookPath,
                    function() { return h.memoizedState; },
                    function(rawVal) {
                      var nextVal = coerceValue(h.memoizedState, rawVal);
                      h.queue.dispatch(nextVal);
                      return true;
                    },
                    val
                  );
                })(hook);
              }
            } else if (val && typeof val === 'object' && !isDOMNode(val)) {
              var objKeys = [];
              try { objKeys = Object.keys(val); } catch (e) {}
              for (var kIdx = 0; kIdx < objKeys.length && list.length < limit; kIdx++) {
                var pk = objKeys[kIdx];
                var pv;
                try { pv = val[pk]; } catch (e) { continue; }
                if (typeof pv === 'number' || typeof pv === 'boolean' || (typeof pv === 'string' && pv.length <= 200)) {
                  if (matchesQuery(pv, queryStr)) {
                    (function(h, propKey) {
                      registerEntry(
                        list,
                        'React',
                        hookPath + '.' + propKey,
                        function() { return h.memoizedState ? h.memoizedState[propKey] : undefined; },
                        function(rawVal) {
                          var cur = h.memoizedState;
                          if (!cur || typeof cur !== 'object') return false;
                          var nextVal = coerceValue(cur[propKey], rawVal);
                          var cloned = Array.isArray(cur) ? cur.slice() : Object.assign({}, cur);
                          cloned[propKey] = nextVal;
                          h.queue.dispatch(cloned);
                          return true;
                        },
                        pv
                      );
                    })(hook, pk);
                  }
                }
              }
            }
          }
          hook = hook.next;
          hookIdx++;
        }
      }

      if (fiber.stateNode && fiber.stateNode.state && typeof fiber.stateNode.setState === 'function') {
        var st = fiber.stateNode.state;
        var stKeys = [];
        try { stKeys = Object.keys(st); } catch (e) {}
        for (var skIdx = 0; skIdx < stKeys.length && list.length < limit; skIdx++) {
          var sk = stKeys[skIdx];
          var sv = st[sk];
          if (typeof sv === 'number' || typeof sv === 'boolean' || (typeof sv === 'string' && sv.length <= 200)) {
            if (matchesQuery(sv, queryStr)) {
              (function(inst, key) {
                registerEntry(
                  list,
                  'React',
                  compName + '.state.' + key,
                  function() { return inst.state[key]; },
                  function(rawVal) {
                    var patch = {};
                    patch[key] = coerceValue(inst.state[key], rawVal);
                    inst.setState(patch);
                    return true;
                  },
                  sv
                );
              })(fiber.stateNode, sk);
            }
          }
        }
      }

      if (fiber.child) walkFiber(fiber.child, depth + 1);
      if (fiber.sibling) walkFiber(fiber.sibling, depth + 1);
    }

    for (var r = 0; r < roots.length; r++) {
      var root = roots[r];
      while (root.return) root = root.return;
      walkFiber(root, 0);
    }
  }

  function scanVueTrees(queryStr, list, visited, limit) {
    if (!document || !document.querySelectorAll) return;
    var allEls = document.querySelectorAll('*');
    var seenComps = new WeakSet();

    for (var i = 0; i < Math.min(allEls.length, 400) && list.length < limit; i++) {
      var el = allEls[i];
      var v3 = el.__vueParentComponent;
      if (v3 && !seenComps.has(v3)) {
        seenComps.add(v3);
        var name3 = (v3.type && (v3.type.name || v3.type.__name)) || 'Vue3';
        if (v3.setupState) walkObjectTree(v3.setupState, 'Vue', name3, queryStr, list, visited, 2, limit);
        if (v3.data) walkObjectTree(v3.data, 'Vue', name3 + '.data', queryStr, list, visited, 2, limit);
      }
      var v2 = el.__vue__;
      if (v2 && !seenComps.has(v2)) {
        seenComps.add(v2);
        var name2 = (v2.$options && v2.$options.name) || 'Vue2';
        if (v2._data) walkObjectTree(v2._data, 'Vue', name2, queryStr, list, visited, 2, limit);
      }
    }
  }

  function scanCapturedJSON(queryStr, list, visited, limit) {
    for (var i = capturedObjects.length - 1; i >= 0 && list.length < limit; i--) {
      var entry = capturedObjects[i];
      var obj = entry.isWeak ? entry.ref.deref() : entry.ref;
      if (!obj) continue;
      walkObjectTree(obj, 'JSON', entry.label, queryStr, list, visited, 3, limit);
    }
  }

  function runUnifiedScan(queryStr) {
    matchRegistry = {};
    var list = [];
    var visited = new WeakSet();
    var limit = 200;

    try { scanReactTrees(queryStr, list, visited, limit); } catch (e) {}
    try { scanVueTrees(queryStr, list, visited, limit); } catch (e) {}

    var rpgGlobals = ['$gameParty', '$gameVariables', '$gameSwitches', '$gameActors', '$gamePlayer'];
    for (var i = 0; i < rpgGlobals.length && list.length < limit; i++) {
      var gName = rpgGlobals[i];
      if (window[gName]) {
        walkObjectTree(window[gName], 'RPGMaker', gName, queryStr, list, visited, 3, limit);
      }
    }

    try { scanCapturedJSON(queryStr, list, visited, limit); } catch (e) {}
    try { walkObjectTree(window, 'window', '', queryStr, list, visited, 3, limit); } catch (e) {}

    lastMatchIds = list.map(function(x) { return x.id; });
    return list.map(function(x) {
      return { id: x.id, source: x.source, path: x.path, valueType: x.valueType, valuePreview: x.valuePreview };
    });
  }

  function refineUnifiedScan(queryStr) {
    var kept = [];
    for (var i = 0; i < lastMatchIds.length; i++) {
      var item = matchRegistry[lastMatchIds[i]];
      if (!item) continue;
      try {
        var val = item.getter();
        if (matchesQuery(val, queryStr)) {
          item.valueType = typeof val;
          item.valuePreview = safeString(val, 120);
          kept.push(item);
        }
      } catch (e) {}
    }
    lastMatchIds = kept.map(function(x) { return x.id; });
    return kept.map(function(x) {
      return { id: x.id, source: x.source, path: x.path, valueType: x.valueType, valuePreview: x.valuePreview };
    });
  }

  function setScannedById(id, rawValue) {
    var item = matchRegistry[id];
    if (!item || !item.setter) return false;
    try {
      return Boolean(item.setter(rawValue));
    } catch (e) {
      return false;
    }
  }

  // MARK: - 7. Auto-Clicker & Element Picker
  var clickerTimer = null;
  var pickerActive = false;

  function buildSelector(el) {
    if (!el || el.nodeType !== 1) return '';
    if (el.id) return '#' + CSS.escape(el.id);
    var parts = [];
    var cur = el;
    var depth = 0;
    while (cur && cur.nodeType === 1 && depth < 5) {
      var sel = cur.tagName.toLowerCase();
      if (cur.className && typeof cur.className === 'string') {
        var cls = cur.className.trim().split(/\s+/).filter(Boolean).slice(0, 2);
        if (cls.length) sel += '.' + cls.map(function(c) { return CSS.escape(c); }).join('.');
      }
      var parent = cur.parentElement;
      if (parent) {
        var siblings = Array.prototype.filter.call(parent.children, function(c) {
          return c.tagName === cur.tagName;
        });
        if (siblings.length > 1) {
          var idx = siblings.indexOf(cur) + 1;
          sel += ':nth-of-type(' + idx + ')';
        }
      }
      parts.unshift(sel);
      cur = parent;
      depth++;
    }
    return parts.join(' > ');
  }

  function onPickClick(e) {
    if (!pickerActive) return;
    e.preventDefault();
    e.stopPropagation();
    pickerActive = false;
    document.removeEventListener('click', onPickClick, true);
    var el = e.target;
    var sel = buildSelector(el);
    var origOutline = el.style.outline;
    el.style.outline = '3px solid #ff3b30';
    origSetTimeout(function() { el.style.outline = origOutline; }, 900);
    post('pickedSelector', { selector: sel });
  }

  // MARK: - 8. Loaded Scripts Discovery
  function listLoadedScripts() {
    var map = {};
    var out = [];
    try {
      var scripts = document.querySelectorAll('script[src]');
      for (var i = 0; i < scripts.length; i++) {
        var s = scripts[i];
        var u = s.src;
        if (u && !map[u] && u.indexOf('eruda') === -1) {
          map[u] = true;
          out.push({ url: u, isModule: (s.type || '').toLowerCase() === 'module' });
        }
      }
    } catch (e) {}
    try {
      var entries = performance.getEntriesByType('resource') || [];
      for (var j = 0; j < entries.length; j++) {
        var en = entries[j];
        if (en.name && (en.initiatorType === 'script' || /\.m?js(\?|$)/i.test(en.name))) {
          if (!map[en.name] && en.name.indexOf('eruda') === -1) {
            map[en.name] = true;
            out.push({ url: en.name, isModule: true });
          }
        }
      }
    } catch (e) {}
    return out;
  }

  // MARK: - 9. IndexedDB Helper
  async function listIDBDatabases() {
    if (!indexedDB || !indexedDB.databases) return [];
    var dbs = await indexedDB.databases();
    var out = [];
    for (var i = 0; i < dbs.length; i++) {
      var info = dbs[i];
      if (!info.name) continue;
      try {
        var stores = await new Promise(function(resolve) {
          var req = indexedDB.open(info.name);
          req.onsuccess = function() {
            var db = req.result;
            var names = Array.from(db.objectStoreNames);
            db.close();
            resolve(names);
          };
          req.onerror = function() { resolve([]); };
        });
        out.push({ name: info.name, version: info.version || 1, stores: stores });
      } catch (e) {}
    }
    return out;
  }

  async function readIDBStore(dbName, storeName, limit) {
    limit = limit || 50;
    return await new Promise(function(resolve) {
      var req = indexedDB.open(dbName);
      req.onsuccess = function() {
        var db = req.result;
        try {
          var tx = db.transaction(storeName, 'readonly');
          var store = tx.objectStore(storeName);
          var items = [];
          var cursorReq = store.openCursor();
          cursorReq.onsuccess = function(e) {
            var cursor = e.target.result;
            if (cursor && items.length < limit) {
              items.push({
                id: safeString(cursor.key, 100),
                keyJSON: JSON.stringify(cursor.key),
                valueJSON: safeString(cursor.value, 12000)
              });
              cursor.continue();
            } else {
              db.close();
              resolve(items);
            }
          };
          cursorReq.onerror = function() { db.close(); resolve([]); };
        } catch (err) {
          db.close();
          resolve([]);
        }
      };
      req.onerror = function() { resolve([]); };
    });
  }

  async function writeIDBRecord(dbName, storeName, keyJSON, valueJSON) {
    return await new Promise(function(resolve) {
      var req = indexedDB.open(dbName);
      req.onsuccess = function() {
        var db = req.result;
        try {
          var tx = db.transaction(storeName, 'readwrite');
          var store = tx.objectStore(storeName);
          var key = origJSONParse(keyJSON);
          var val = origJSONParse(valueJSON);
          if (store.keyPath) {
            store.put(val);
          } else {
            store.put(val, key);
          }
          tx.oncomplete = function() { db.close(); resolve(true); };
          tx.onerror = function() { db.close(); resolve(false); };
        } catch (err) {
          db.close();
          resolve(false);
        }
      };
      req.onerror = function() { resolve(false); };
    });
  }

  async function deleteIDBRecord(dbName, storeName, keyJSON) {
    return await new Promise(function(resolve) {
      var req = indexedDB.open(dbName);
      req.onsuccess = function() {
        var db = req.result;
        try {
          var tx = db.transaction(storeName, 'readwrite');
          var store = tx.objectStore(storeName);
          store.delete(origJSONParse(keyJSON));
          tx.oncomplete = function() { db.close(); resolve(true); };
          tx.onerror = function() { db.close(); resolve(false); };
        } catch (err) {
          db.close();
          resolve(false);
        }
      };
      req.onerror = function() { resolve(false); };
    });
  }

  // MARK: - Public Bridge API
  window.__PDB__ = {
    getStorage: function(area) {
      var st = area === 'sessionStorage' ? window.sessionStorage : window.localStorage;
      var out = {};
      for (var i = 0; i < st.length; i++) {
        var k = st.key(i);
        if (k !== null && !k.startsWith('__PDB_')) {
          out[k] = st.getItem(k);
        }
      }
      return JSON.stringify(out);
    },
    setStorage: function(area, key, value) {
      var st = area === 'sessionStorage' ? window.sessionStorage : window.localStorage;
      st.setItem(key, value);
      return true;
    },
    removeStorage: function(area, key) {
      var st = area === 'sessionStorage' ? window.sessionStorage : window.localStorage;
      st.removeItem(key);
      return true;
    },
    clearStorage: function(area) {
      var st = area === 'sessionStorage' ? window.sessionStorage : window.localStorage;
      st.clear();
      return true;
    },
    restoreSnapshot: function(localObj, sessionObj) {
      origClear.call(window.localStorage);
      Object.keys(localObj || {}).forEach(function(k) {
        origSetItem.call(window.localStorage, k, String(localObj[k]));
      });
      origClear.call(window.sessionStorage);
      Object.keys(sessionObj || {}).forEach(function(k) {
        origSetItem.call(window.sessionStorage, k, String(sessionObj[k]));
      });
      return true;
    },
    setSpeed: function(mult) {
      syncVirtualTime();
      speedMultiplier = Math.max(0.1, Math.min(20.0, Number(mult) || 1.0));
      return speedMultiplier;
    },
    addTimeOffsetMs: function(deltaMs) {
      timeOffsetMs += Number(deltaMs) || 0;
      return timeOffsetMs;
    },
    resetTime: function() {
      syncVirtualTime();
      speedMultiplier = 1.0;
      timeOffsetMs = 0;
      return true;
    },
    setRandomConfig: function(cfg) {
      if (!cfg) return false;
      randomConfig.mode = cfg.mode || 'normal';
      if (cfg.fixedValue !== undefined) randomConfig.fixedValue = Number(cfg.fixedValue);
      if (cfg.minValue !== undefined) randomConfig.minValue = Number(cfg.minValue);
      if (cfg.maxValue !== undefined) randomConfig.maxValue = Number(cfg.maxValue);
      if (cfg.biasPower !== undefined) randomConfig.biasPower = Number(cfg.biasPower);
      if (Array.isArray(cfg.sequence)) {
        randomConfig.sequence = cfg.sequence;
        randomConfig.seqIndex = 0;
      }
      if (cfg.hookCrypto !== undefined) randomConfig.hookCrypto = Boolean(cfg.hookCrypto);
      if (cfg.logEnabled !== undefined) randomConfig.logEnabled = Boolean(cfg.logEnabled);
      return true;
    },
    resetRandomCounter: function() {
      randomCallCount = 0;
      randomConfig.seqIndex = 0;
      return true;
    },
    scan: function(query) {
      return JSON.stringify(runUnifiedScan(String(query)));
    },
    autoDiscover: function() {
      return JSON.stringify(runUnifiedScan(null));
    },
    refine: function(query) {
      return JSON.stringify(refineUnifiedScan(String(query)));
    },
    setScannedById: function(id, rawValue) {
      return setScannedById(String(id), rawValue);
    },
    listLoadedScripts: function() {
      return JSON.stringify(listLoadedScripts());
    },
    startPicker: function() {
      pickerActive = true;
      document.addEventListener('click', onPickClick, true);
      return true;
    },
    startClicker: function(selector, intervalMs) {
      if (clickerTimer) clearInterval(clickerTimer);
      var ms = Math.max(30, Number(intervalMs) || 200);
      clickerTimer = origSetInterval(function() {
        try {
          var el = document.querySelector(selector);
          if (el) { el.click(); }
        } catch (e) {}
      }, ms);
      return true;
    },
    stopClicker: function() {
      if (clickerTimer) {
        clearInterval(clickerTimer);
        clickerTimer = null;
      }
      return true;
    },
    listIDB: function() {
      return listIDBDatabases().then(function(res) { return JSON.stringify(res); });
    },
    readIDB: function(dbName, storeName) {
      return readIDBStore(dbName, storeName, 80).then(function(res) { return JSON.stringify(res); });
    },
    writeIDB: function(dbName, storeName, keyJSON, valueJSON) {
      return writeIDBRecord(dbName, storeName, keyJSON, valueJSON);
    },
    deleteIDB: function(dbName, storeName, keyJSON) {
      return deleteIDBRecord(dbName, storeName, keyJSON);
    },
    toggleEruda: function() {
      if (window.eruda) {
        if (window.__pdbErudaShown) {
          window.eruda.hide();
          window.__pdbErudaShown = false;
        } else {
          window.eruda.show();
          window.__pdbErudaShown = true;
        }
        return 'toggled';
      }
      var s = document.createElement('script');
      s.src = 'https://cdn.jsdelivr.net/npm/eruda';
      s.onload = function() {
        window.eruda.init();
        window.eruda.show();
        window.__pdbErudaShown = true;
      };
      (document.head || document.documentElement).appendChild(s);
      return 'loading';
    }
  };
})();
"""#
}
