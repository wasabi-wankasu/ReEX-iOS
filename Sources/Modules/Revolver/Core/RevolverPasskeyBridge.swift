// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import Foundation
import Combine
import CryptoKit
import LocalAuthentication
import SafariServices
import UIKit
import WebKit

// MARK: - Stored Passkey Model (`Revolver/Data/passkeys.json`)

struct StoredPasskeyRecord: Identifiable, Codable, Equatable {
    /// Base64URL-encoded credential ID
    var id: String
    var rpId: String
    var rpName: String
    /// Base64URL-encoded user handle
    var userId: String
    var userName: String
    var userDisplayName: String
    /// Raw 32-byte NIST P-256 private key encoded as Base64
    var privateKeyBase64: String
    var signCount: UInt32
    var createdAt: Date
    var lastUsedAt: Date?
}

// MARK: - Revolver Passkey Vault & WebAuthn Bridge (FIDO2 ES256 + Face ID + Safari Passkey Handoff)

@MainActor
final class RevolverPasskeyManager: ObservableObject {
    static let shared = RevolverPasskeyManager()
    static let handlerName = "revolverPasskey"

    @Published private(set) var passkeys: [StoredPasskeyRecord] = []

    private var fileURL: URL {
        AppPathConfig.shared.fileURL(in: .revolverData, fileName: "passkeys.json")
    }

    private init() {
        loadPasskeys()
    }

    func loadPasskeys() {
        guard let data = try? Data(contentsOf: fileURL) else {
            passkeys = []
            return
        }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        if let decoded = (try? dec.decode([StoredPasskeyRecord].self, from: data))
            ?? (try? JSONDecoder().decode([StoredPasskeyRecord].self, from: data)) {
            passkeys = decoded
        }
    }

    func savePasskeys() {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        if let data = try? enc.encode(passkeys) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }

    func deletePasskey(id: String) {
        passkeys.removeAll { $0.id == id }
        savePasskeys()
    }

    func clearAllPasskeys() {
        passkeys.removeAll()
        savePasskeys()
    }

    /// Opens the given URL inside Apple's `SFSafariViewController` so users can sign in with
    /// iCloud Keychain / Apple Passwords / 1Password / Cross-Device QR Passkeys.
    func openInSafariPasskeySheet(url: URL, from presenter: UIViewController? = nil) {
        guard let vc = presenter ?? Self.topViewController() else { return }
        let config = SFSafariViewController.Configuration()
        config.entersReaderIfAvailable = false
        let safari = SFSafariViewController(url: url, configuration: config)
        safari.dismissButtonStyle = .done
        vc.present(safari, animated: true)
    }

    // MARK: - Handle JS Bridge Request from WKWebView

    func handleBridgeMessage(_ body: Any, webView: WKWebView) {
        guard let dict = body as? [String: Any],
              let reqId = dict["reqId"] as? String,
              let action = dict["action"] as? String,
              let origin = dict["origin"] as? String,
              let options = dict["options"] as? [String: Any] else {
            return
        }

        Task { @MainActor in
            switch action {
            case "create":
                await handleCreate(reqId: reqId, origin: origin, options: options, webView: webView)
            case "get":
                await handleGet(reqId: reqId, origin: origin, options: options, webView: webView)
            default:
                rejectJS(webView: webView, reqId: reqId, name: "NotSupportedError", message: "Unsupported WebAuthn action")
            }
        }
    }

    // MARK: - WebAuthn Registration (`navigator.credentials.create`)

    private func handleCreate(reqId: String, origin: String, options: [String: Any], webView: WKWebView) async {
        let originHost = URL(string: origin)?.host?.lowercased() ?? webView.url?.host?.lowercased() ?? ""
        let rp = options["rp"] as? [String: Any] ?? [:]
        let rpId = ((rp["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0.lowercased() } ?? originHost
        let rpName = (rp["name"] as? String) ?? rpId

        guard !rpId.isEmpty,
              let challengeB64 = options["challenge"] as? String,
              !challengeB64.isEmpty else {
            rejectJS(webView: webView, reqId: reqId, name: "InvalidStateError", message: "Missing rpId or challenge")
            return
        }

        let user = options["user"] as? [String: Any] ?? [:]
        let userIdB64 = (user["id"] as? String) ?? Self.base64URLEncode(Data(UUID().uuidString.utf8))
        let userName = (user["name"] as? String) ?? "user"
        let userDisplayName = (user["displayName"] as? String) ?? userName

        // Ask user whether to register with Revolver Face ID Passkey or open Safari Passkey sheet
        let choice = await presentPasskeyActionAlert(
            title: "パスキーを登録 (\(rpId))",
            message: "アカウント: \(userName)\nRe:volver の Face ID パスキーとして登録しますか？（Revolver/Data/passkeys.json に保存）",
            primaryTitle: "Face ID でパスキーを作成",
            secondaryTitle: "Apple パスキー (Safari) で開く"
        )

        switch choice {
        case .cancel:
            rejectJS(webView: webView, reqId: reqId, name: "NotAllowedError", message: "User cancelled passkey creation")
            return
        case .openSafari:
            if let pageURL = webView.url ?? URL(string: origin) {
                openInSafariPasskeySheet(url: pageURL)
            }
            rejectJS(webView: webView, reqId: reqId, name: "NotAllowedError", message: "Opened Safari passkey sheet")
            return
        case .proceed:
            break
        }

        let authed = await authenticateBiometrics(reason: "\(rpId) のパスキーを作成（\(userName)）")
        guard authed else {
            rejectJS(webView: webView, reqId: reqId, name: "NotAllowedError", message: "Biometric verification failed")
            return
        }

        // Check excludeCredentials
        if let excludes = options["excludeCredentials"] as? [[String: Any]] {
            let excludeIDs = Set(excludes.compactMap { $0["id"] as? String })
            if passkeys.contains(where: { $0.rpId == rpId && excludeIDs.contains($0.id) }) {
                rejectJS(webView: webView, reqId: reqId, name: "InvalidStateError", message: "Credential already registered")
                return
            }
        }

        // Generate P-256 (ES256 / COSE alg -7) credential
        let privateKey = P256.Signing.PrivateKey()
        let rawPub = privateKey.publicKey.rawRepresentation // 64 bytes: x (32) || y (32)
        guard rawPub.count == 64 else {
            rejectJS(webView: webView, reqId: reqId, name: "OperationError", message: "Key generation failed")
            return
        }
        let pubX = rawPub.prefix(32)
        let pubY = rawPub.suffix(32)

        var credIdBytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, credIdBytes.count, &credIdBytes)
        let credIdData = Data(credIdBytes)
        let credIdB64 = Self.base64URLEncode(credIdData)

        // Build COSE_Key (CBOR map: 1:2, 3:-7, -1:1, -2:x, -3:y)
        let coseKey = Self.encodeCOSEKeyP256(x: Data(pubX), y: Data(pubY))

        // Build authenticatorData: rpIdHash(32) + flags(0x5D: UP|UV|BE|BS|AT) + signCount(4) + aaguid(16) + credIdLen(2) + credId(32) + coseKey
        let rpIdHash = Data(SHA256.hash(data: Data(rpId.utf8)))
        var authData = Data()
        authData.append(rpIdHash)
        authData.append(UInt8(0x5D))
        authData.append(contentsOf: [0, 0, 0, 0]) // signCount = 0
        authData.append(Data(repeating: 0, count: 16)) // AAGUID
        let lenBE = UInt16(credIdData.count).bigEndian
        Swift.withUnsafeBytes(of: lenBE) { authData.append(contentsOf: $0) }
        authData.append(credIdData)
        authData.append(coseKey)

        // Build CBOR attestationObject { "fmt": "none", "attStmt": {}, "authData": authData }
        let attestationObject = Self.encodeNoneAttestationObject(authData: authData)

        // Build clientDataJSON
        guard let clientData = Self.makeClientDataJSON(type: "webauthn.create", challengeB64: challengeB64, origin: origin) else {
            rejectJS(webView: webView, reqId: reqId, name: "OperationError", message: "clientDataJSON encoding failed")
            return
        }

        // Build SPKI DER public key for response.getPublicKey()
        let spkiHeader = Data([
            0x30, 0x59, 0x30, 0x13, 0x06, 0x07, 0x2A, 0x86,
            0x48, 0xCE, 0x3D, 0x02, 0x01, 0x06, 0x08, 0x2A,
            0x86, 0x48, 0xCE, 0x3D, 0x03, 0x01, 0x07, 0x03,
            0x42, 0x00, 0x04
        ])
        let publicKeySPKI = spkiHeader + rawPub

        // Save to Revolver/Data/passkeys.json
        let record = StoredPasskeyRecord(
            id: credIdB64,
            rpId: rpId,
            rpName: rpName,
            userId: userIdB64,
            userName: userName,
            userDisplayName: userDisplayName,
            privateKeyBase64: privateKey.rawRepresentation.base64EncodedString(),
            signCount: 0,
            createdAt: Date(),
            lastUsedAt: Date()
        )
        // Replace existing credential with identical rpId + userId if present
        passkeys.removeAll { $0.rpId == rpId && $0.userId == userIdB64 }
        passkeys.insert(record, at: 0)
        savePasskeys()

        let result: [String: Any] = [
            "id": credIdB64,
            "rawId": credIdB64,
            "type": "public-key",
            "authenticatorAttachment": "platform",
            "response": [
                "clientDataJSON": Self.base64URLEncode(clientData),
                "attestationObject": Self.base64URLEncode(attestationObject),
                "authenticatorData": Self.base64URLEncode(authData),
                "publicKey": Self.base64URLEncode(publicKeySPKI),
                "publicKeyAlgorithm": -7,
                "transports": ["internal", "hybrid"]
            ]
        ]
        resolveJS(webView: webView, reqId: reqId, payload: result)
    }

    // MARK: - WebAuthn Assertion (`navigator.credentials.get`)

    private func handleGet(reqId: String, origin: String, options: [String: Any], webView: WKWebView) async {
        loadPasskeys()
        let originHost = URL(string: origin)?.host?.lowercased() ?? webView.url?.host?.lowercased() ?? ""
        let rpId = ((options["rpId"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0.lowercased() } ?? originHost

        guard !rpId.isEmpty,
              let challengeB64 = options["challenge"] as? String,
              !challengeB64.isEmpty else {
            rejectJS(webView: webView, reqId: reqId, name: "InvalidStateError", message: "Missing rpId or challenge")
            return
        }

        let allowList = (options["allowCredentials"] as? [[String: Any]])?.compactMap { $0["id"] as? String } ?? []
        let allowSet = Set(allowList)

        var candidates = passkeys.filter { rec in
            let rpMatches = (rec.rpId == rpId) || originHost.hasSuffix("." + rec.rpId)
            guard rpMatches else { return false }
            return allowSet.isEmpty || allowSet.contains(rec.id)
        }

        if candidates.isEmpty {
            let choice = await presentPasskeyActionAlert(
                title: "パスキーでログイン (\(rpId))",
                message: "Re:volver 内に「\(rpId)」のパスキーが見つかりません。\niCloud キーチェーン / パスワードアプリのパスキーを使う場合は Safari パスキー画面で開いてください。",
                primaryTitle: "Apple パスキー (Safari) で開く",
                secondaryTitle: nil
            )
            if choice == .proceed, let pageURL = webView.url ?? URL(string: origin) {
                openInSafariPasskeySheet(url: pageURL)
            }
            rejectJS(webView: webView, reqId: reqId, name: "NotAllowedError", message: "No matching local passkey")
            return
        }

        // Select passkey (if multiple accounts exist for this RP, let user choose)
        let selected: StoredPasskeyRecord?
        if candidates.count == 1 {
            let only = candidates[0]
            let choice = await presentPasskeyActionAlert(
                title: "パスキーでログイン (\(rpId))",
                message: "アカウント: \(only.userName)\nFace ID でサインインしますか？",
                primaryTitle: "Face ID でログイン",
                secondaryTitle: "Apple パスキー (Safari) で開く"
            )
            switch choice {
            case .proceed: selected = only
            case .openSafari:
                if let pageURL = webView.url ?? URL(string: origin) {
                    openInSafariPasskeySheet(url: pageURL)
                }
                selected = nil
            case .cancel:
                selected = nil
            }
        } else {
            selected = await presentPasskeyPicker(rpId: rpId, candidates: candidates, pageURL: webView.url ?? URL(string: origin))
        }

        guard var chosen = selected else {
            rejectJS(webView: webView, reqId: reqId, name: "NotAllowedError", message: "User cancelled passkey sign-in")
            return
        }

        let authed = await authenticateBiometrics(reason: "\(rpId) にパスキーでログイン（\(chosen.userName)）")
        guard authed else {
            rejectJS(webView: webView, reqId: reqId, name: "NotAllowedError", message: "Biometric verification failed")
            return
        }

        guard let keyRaw = Data(base64Encoded: chosen.privateKeyBase64),
              let privateKey = try? P256.Signing.PrivateKey(rawRepresentation: keyRaw) else {
            rejectJS(webView: webView, reqId: reqId, name: "OperationError", message: "Corrupted passkey private key")
            return
        }

        chosen.signCount &+= 1
        chosen.lastUsedAt = Date()
        if let idx = passkeys.firstIndex(where: { $0.id == chosen.id }) {
            passkeys[idx] = chosen
            savePasskeys()
        }

        guard let clientData = Self.makeClientDataJSON(type: "webauthn.get", challengeB64: challengeB64, origin: origin) else {
            rejectJS(webView: webView, reqId: reqId, name: "OperationError", message: "clientDataJSON encoding failed")
            return
        }

        let rpIdHash = Data(SHA256.hash(data: Data(chosen.rpId.utf8)))
        var authData = Data()
        authData.append(rpIdHash)
        authData.append(UInt8(0x1D)) // UP | UV | BE | BS
        let countBE = chosen.signCount.bigEndian
        Swift.withUnsafeBytes(of: countBE) { authData.append(contentsOf: $0) }

        let clientDataHash = Data(SHA256.hash(data: clientData))
        var signedPayload = Data()
        signedPayload.append(authData)
        signedPayload.append(clientDataHash)

        guard let sig = try? privateKey.signature(for: signedPayload) else {
            rejectJS(webView: webView, reqId: reqId, name: "OperationError", message: "Signing failed")
            return
        }

        let result: [String: Any] = [
            "id": chosen.id,
            "rawId": chosen.id,
            "type": "public-key",
            "authenticatorAttachment": "platform",
            "response": [
                "clientDataJSON": Self.base64URLEncode(clientData),
                "authenticatorData": Self.base64URLEncode(authData),
                "signature": Self.base64URLEncode(sig.derRepresentation),
                "userHandle": chosen.userId
            ]
        ]
        resolveJS(webView: webView, reqId: reqId, payload: result)
    }

    // MARK: - Biometrics & Native Alerts

    private enum AlertChoice {
        case proceed
        case openSafari
        case cancel
    }

    private func presentPasskeyActionAlert(
        title: String,
        message: String,
        primaryTitle: String,
        secondaryTitle: String?
    ) async -> AlertChoice {
        guard let presenter = Self.topViewController() else { return .cancel }
        return await withCheckedContinuation { cont in
            let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: primaryTitle, style: .default) { _ in cont.resume(returning: .proceed) })
            if let secondaryTitle {
                alert.addAction(UIAlertAction(title: secondaryTitle, style: .default) { _ in cont.resume(returning: .openSafari) })
            }
            alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel) { _ in cont.resume(returning: .cancel) })
            presenter.present(alert, animated: true)
        }
    }

    private func presentPasskeyPicker(rpId: String, candidates: [StoredPasskeyRecord], pageURL: URL?) async -> StoredPasskeyRecord? {
        guard let presenter = Self.topViewController() else { return nil }
        return await withCheckedContinuation { cont in
            let sheet = UIAlertController(title: "パスキーを選択 (\(rpId))", message: nil, preferredStyle: .actionSheet)
            for rec in candidates {
                let label = rec.userDisplayName.isEmpty || rec.userDisplayName == rec.userName
                    ? rec.userName
                    : "\(rec.userDisplayName) (\(rec.userName))"
                sheet.addAction(UIAlertAction(title: label, style: .default) { _ in cont.resume(returning: rec) })
            }
            if let pageURL {
                sheet.addAction(UIAlertAction(title: "Apple パスキー (Safari) で開く", style: .default) { _ in
                    self.openInSafariPasskeySheet(url: pageURL)
                    cont.resume(returning: nil)
                })
            }
            sheet.addAction(UIAlertAction(title: "キャンセル", style: .cancel) { _ in cont.resume(returning: nil) })
            if let pop = sheet.popoverPresentationController {
                pop.sourceView = presenter.view
                pop.sourceRect = CGRect(x: presenter.view.bounds.midX, y: presenter.view.bounds.midY, width: 1, height: 1)
            }
            presenter.present(sheet, animated: true)
        }
    }

    private func authenticateBiometrics(reason: String) async -> Bool {
        let context = LAContext()
        var error: NSError?
        if context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) {
            return await withCheckedContinuation { cont in
                context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { success, _ in
                    cont.resume(returning: success)
                }
            }
        }
        return true
    }

    private func resolveJS(webView: WKWebView, reqId: String, payload: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8) else { return }
        let safeReq = reqId.replacingOccurrences(of: "'", with: "")
        let js = "window.__revolverPasskeyResolve && window.__revolverPasskeyResolve('\(safeReq)', \(json));"
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

    private func rejectJS(webView: WKWebView, reqId: String, name: String, message: String) {
        let safeReq = reqId.replacingOccurrences(of: "'", with: "")
        let safeName = name.replacingOccurrences(of: "'", with: "")
        let safeMsg = message.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'")
        let js = "window.__revolverPasskeyReject && window.__revolverPasskeyReject('\(safeReq)', '\(safeName)', '\(safeMsg)');"
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

    static func topViewController() -> UIViewController? {
        guard let scene = UIApplication.shared.connectedScenes.first(where: { $0.activationState == .foregroundActive }) as? UIWindowScene,
              let root = scene.windows.first(where: { $0.isKeyWindow })?.rootViewController else {
            return nil
        }
        var top = root
        while let presented = top.presentedViewController {
            top = presented
        }
        return top
    }

    // MARK: - Minimal Spec-Compliant CBOR & Base64URL Encoders

    static func base64URLEncode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func makeClientDataJSON(type: String, challengeB64: String, origin: String) -> Data? {
        let obj: [String: Any] = [
            "type": type,
            "challenge": challengeB64,
            "origin": origin,
            "crossOrigin": false
        ]
        return try? JSONSerialization.data(withJSONObject: obj, options: [.withoutEscapingSlashes])
    }

    private static func cborHeader(major: UInt8, length: UInt64) -> Data {
        let prefix = major << 5
        if length < 24 {
            return Data([prefix | UInt8(length)])
        } else if length <= 0xFF {
            return Data([prefix | 24, UInt8(length)])
        } else if length <= 0xFFFF {
            var d = Data([prefix | 25])
            var be = UInt16(length).bigEndian
            Swift.withUnsafeBytes(of: &be) { d.append(contentsOf: $0) }
            return d
        } else {
            var d = Data([prefix | 26])
            var be = UInt32(length).bigEndian
            Swift.withUnsafeBytes(of: &be) { d.append(contentsOf: $0) }
            return d
        }
    }

    private static func cborUInt(_ v: UInt64) -> Data { cborHeader(major: 0, length: v) }
    private static func cborNegInt(_ v: Int) -> Data { cborHeader(major: 1, length: UInt64(-1 - v)) }
    private static func cborBytes(_ data: Data) -> Data { cborHeader(major: 2, length: UInt64(data.count)) + data }
    private static func cborText(_ s: String) -> Data {
        let utf8 = Data(s.utf8)
        return cborHeader(major: 3, length: UInt64(utf8.count)) + utf8
    }

    private static func encodeCOSEKeyP256(x: Data, y: Data) -> Data {
        var d = cborHeader(major: 5, length: 5) // 5-entry map
        d.append(cborUInt(1)); d.append(cborUInt(2))       // kty: EC2
        d.append(cborUInt(3)); d.append(cborNegInt(-7))   // alg: ES256 (-7)
        d.append(cborNegInt(-1)); d.append(cborUInt(1))   // crv: P-256 (1)
        d.append(cborNegInt(-2)); d.append(cborBytes(x))  // x
        d.append(cborNegInt(-3)); d.append(cborBytes(y))  // y
        return d
    }

    private static func encodeNoneAttestationObject(authData: Data) -> Data {
        var d = cborHeader(major: 5, length: 3)
        d.append(cborText("fmt")); d.append(cborText("none"))
        d.append(cborText("attStmt")); d.append(cborHeader(major: 5, length: 0))
        d.append(cborText("authData")); d.append(cborBytes(authData))
        return d
    }

    // MARK: - Injected WebAuthn Shim JS (`document-start`)

    static let injectedScript: String = """
    (function() {
      if (window.__revolverPasskeyInstalled) return;
      window.__revolverPasskeyInstalled = true;

      const pending = new Map();
      let seq = 0;

      function toB64Url(buf) {
        if (!buf) return '';
        let bytes;
        if (buf instanceof ArrayBuffer) {
          bytes = new Uint8Array(buf);
        } else if (ArrayBuffer.isView(buf)) {
          bytes = new Uint8Array(buf.buffer, buf.byteOffset, buf.byteLength);
        } else if (typeof buf === 'string') {
          return buf;
        } else {
          return '';
        }
        let bin = '';
        for (let i = 0; i < bytes.length; i++) bin += String.fromCharCode(bytes[i]);
        return btoa(bin).replace(/\\+/g, '-').replace(/\\//g, '_').replace(/=+$/g, '');
      }

      function fromB64Url(str) {
        if (!str) return new ArrayBuffer(0);
        let b64 = String(str).replace(/-/g, '+').replace(/_/g, '/');
        while (b64.length % 4) b64 += '=';
        const bin = atob(b64);
        const bytes = new Uint8Array(bin.length);
        for (let i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i);
        return bytes.buffer;
      }

      function serializeCreateOptions(pk) {
        return {
          rp: pk.rp ? { id: pk.rp.id || location.hostname, name: pk.rp.name || location.hostname } : { id: location.hostname, name: location.hostname },
          user: pk.user ? {
            id: toB64Url(pk.user.id),
            name: pk.user.name || 'user',
            displayName: pk.user.displayName || pk.user.name || 'user'
          } : { id: '', name: 'user', displayName: 'user' },
          challenge: toB64Url(pk.challenge),
          pubKeyCredParams: Array.isArray(pk.pubKeyCredParams) ? pk.pubKeyCredParams : [{ type: 'public-key', alg: -7 }],
          excludeCredentials: Array.isArray(pk.excludeCredentials) ? pk.excludeCredentials.map(c => ({ id: toB64Url(c.id), type: c.type || 'public-key' })) : []
        };
      }

      function serializeGetOptions(pk) {
        return {
          rpId: pk.rpId || location.hostname,
          challenge: toB64Url(pk.challenge),
          allowCredentials: Array.isArray(pk.allowCredentials) ? pk.allowCredentials.map(c => ({ id: toB64Url(c.id), type: c.type || 'public-key' })) : []
        };
      }

      function buildCredentialObject(action, payload) {
        const rawId = fromB64Url(payload.rawId || payload.id);
        const r = payload.response || {};
        const clientDataJSON = fromB64Url(r.clientDataJSON);
        let responseObj;
        if (action === 'create') {
          const attObj = fromB64Url(r.attestationObject);
          const authData = fromB64Url(r.authenticatorData);
          const pubKey = fromB64Url(r.publicKey);
          const transports = Array.isArray(r.transports) ? r.transports : ['internal'];
          responseObj = {
            clientDataJSON,
            attestationObject: attObj,
            getTransports: () => transports.slice(),
            getAuthenticatorData: () => authData,
            getPublicKey: () => pubKey,
            getPublicKeyAlgorithm: () => (typeof r.publicKeyAlgorithm === 'number' ? r.publicKeyAlgorithm : -7)
          };
        } else {
          const authData = fromB64Url(r.authenticatorData);
          const signature = fromB64Url(r.signature);
          const userHandle = r.userHandle ? fromB64Url(r.userHandle) : null;
          responseObj = {
            clientDataJSON,
            authenticatorData: authData,
            signature,
            userHandle
          };
        }
        return {
          id: payload.id,
          rawId,
          type: 'public-key',
          authenticatorAttachment: payload.authenticatorAttachment || 'platform',
          response: responseObj,
          getClientExtensionResults: () => ({}),
          toJSON: () => payload
        };
      }

      window.__revolverPasskeyResolve = function(reqId, payload) {
        const entry = pending.get(reqId);
        if (!entry) return;
        pending.delete(reqId);
        try {
          entry.resolve(buildCredentialObject(entry.action, payload));
        } catch (e) {
          entry.reject(new DOMException(String(e), 'OperationError'));
        }
      };

      window.__revolverPasskeyReject = function(reqId, name, message) {
        const entry = pending.get(reqId);
        if (!entry) return;
        pending.delete(reqId);
        entry.reject(new DOMException(message || 'Passkey operation cancelled', name || 'NotAllowedError'));
      };

      function callNative(action, pkOptions) {
        return new Promise((resolve, reject) => {
          const handler = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.\(handlerName);
          if (!handler) {
            reject(new DOMException('Passkey bridge unavailable', 'NotSupportedError'));
            return;
          }
          const reqId = 'pk_' + Date.now() + '_' + (++seq);
          pending.set(reqId, { action, resolve, reject });
          handler.postMessage({
            reqId,
            action,
            origin: location.origin,
            options: action === 'create' ? serializeCreateOptions(pkOptions) : serializeGetOptions(pkOptions)
          });
        });
      }

      try {
        if (!window.PublicKeyCredential) {
          window.PublicKeyCredential = function PublicKeyCredential() {};
        }
        window.PublicKeyCredential.isUserVerifyingPlatformAuthenticatorAvailable = function() {
          return Promise.resolve(true);
        };
        window.PublicKeyCredential.isConditionalMediationAvailable = function() {
          return Promise.resolve(true);
        };
        if (!window.PublicKeyCredential.parseCreationOptionsFromJSON) {
          window.PublicKeyCredential.parseCreationOptionsFromJSON = function(json) {
            const copy = Object.assign({}, json);
            if (typeof copy.challenge === 'string') copy.challenge = fromB64Url(copy.challenge);
            if (copy.user && typeof copy.user.id === 'string') {
              copy.user = Object.assign({}, copy.user, { id: fromB64Url(copy.user.id) });
            }
            if (Array.isArray(copy.excludeCredentials)) {
              copy.excludeCredentials = copy.excludeCredentials.map(c => Object.assign({}, c, { id: fromB64Url(c.id) }));
            }
            return copy;
          };
        }
        if (!window.PublicKeyCredential.parseRequestOptionsFromJSON) {
          window.PublicKeyCredential.parseRequestOptionsFromJSON = function(json) {
            const copy = Object.assign({}, json);
            if (typeof copy.challenge === 'string') copy.challenge = fromB64Url(copy.challenge);
            if (Array.isArray(copy.allowCredentials)) {
              copy.allowCredentials = copy.allowCredentials.map(c => Object.assign({}, c, { id: fromB64Url(c.id) }));
            }
            return copy;
          };
        }
      } catch (_) {}

      try {
        const origCreds = navigator.credentials;
        const origCreate = origCreds && origCreds.create ? origCreds.create.bind(origCreds) : null;
        const origGet = origCreds && origCreds.get ? origCreds.get.bind(origCreds) : null;

        const patchedCreds = {
          create: function(options) {
            if (options && options.publicKey) {
              return callNative('create', options.publicKey);
            }
            return origCreate ? origCreate(options) : Promise.reject(new DOMException('Unsupported', 'NotSupportedError'));
          },
          get: function(options) {
            if (options && options.publicKey) {
              return callNative('get', options.publicKey);
            }
            return origGet ? origGet(options) : Promise.reject(new DOMException('Unsupported', 'NotSupportedError'));
          },
          preventSilentAccess: function() { return Promise.resolve(); },
          store: function(cred) { return Promise.resolve(cred); }
        };

        try {
          Object.defineProperty(navigator, 'credentials', {
            value: patchedCreds,
            configurable: true,
            enumerable: true
          });
        } catch (_) {
          if (origCreds) {
            origCreds.create = patchedCreds.create;
            origCreds.get = patchedCreds.get;
          }
        }
      } catch (_) {}
    })();
    """
}
