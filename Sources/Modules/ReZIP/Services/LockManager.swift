// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import Foundation
import CryptoKit
import LocalAuthentication

@MainActor
final class LockManager: ObservableObject {
    static let shared = LockManager()

    private struct LockStateDTO: Codable {
        var useBiometrics: Bool
        var passcodeHash: String?
        var lockedRelativePaths: [String]
    }

    private var lockFileURL: URL {
        AppPathConfig.shared.fileURL(in: .rezipData, fileName: "lock.json")
    }

    private var isBootstrapping = true
    private var passcodeHash: String? = nil

    @Published private(set) var lockedRelativePaths: Set<String> = []
    @Published private(set) var unlockedSessionPaths: Set<String> = []
    @Published var useBiometrics: Bool {
        didSet {
            UserDefaults.standard.set(useBiometrics, forKey: biometricsKey)
            persistLockStateToFile()
        }
    }

    private let hashKey = "rezip_passcode_hash_v1"
    private let lockedPathsKey = "rezip_locked_folder_paths_v1"
    private let biometricsKey = "rezip_lock_biometrics_v1"

    private init() {
        let targetURL = AppPathConfig.shared.fileURL(in: .rezipData, fileName: "lock.json")
        let fileDTO = (try? Data(contentsOf: targetURL)).flatMap { try? JSONDecoder().decode(LockStateDTO.self, from: $0) }
        self.useBiometrics = fileDTO?.useBiometrics ?? (UserDefaults.standard.object(forKey: biometricsKey) as? Bool ?? true)
        self.passcodeHash = fileDTO?.passcodeHash ?? UserDefaults.standard.string(forKey: hashKey)
        if let filePaths = fileDTO?.lockedRelativePaths {
            self.lockedRelativePaths = Set(filePaths)
        } else if let saved = UserDefaults.standard.array(forKey: lockedPathsKey) as? [String] {
            self.lockedRelativePaths = Set(saved)
        }
        self.isBootstrapping = false
        if fileDTO == nil {
            persistLockStateToFile()
        }
    }

    var hasPasscode: Bool {
        !(passcodeHash ?? "").isEmpty
    }

    func setPasscode(_ code: String) {
        let hash = sha256(code)
        passcodeHash = hash
        UserDefaults.standard.set(hash, forKey: hashKey)
        persistLockStateToFile()
    }

    func verifyPasscode(_ code: String) -> Bool {
        guard let stored = passcodeHash, !stored.isEmpty else {
            return true
        }
        return sha256(code) == stored
    }

    private func persistLockStateToFile() {
        guard !isBootstrapping else { return }
        let dto = LockStateDTO(
            useBiometrics: useBiometrics,
            passcodeHash: passcodeHash,
            lockedRelativePaths: Array(lockedRelativePaths).sorted()
        )
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(dto) {
            try? data.write(to: lockFileURL, options: .atomic)
        }
    }

    func relativeLibraryPath(for url: URL) -> String {
        let libPath = StorageManager.shared.libraryDir.standardizedFileURL.path
        let targetPath = url.standardizedFileURL.path
        if targetPath.hasPrefix(libPath) {
            let rel = String(targetPath.dropFirst(libPath.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            return rel
        }
        return targetPath
    }

    /// 自身または親フォルダがロック対象に登録されているか
    func isLockedFolder(_ url: URL) -> Bool {
        let rel = relativeLibraryPath(for: url)
        guard !rel.isEmpty else { return false }
        if lockedRelativePaths.contains(rel) { return true }
        for locked in lockedRelativePaths where rel.hasPrefix(locked + "/") {
            return true
        }
        return false
    }

    /// 現在セッションで施錠中（＝閲覧・削除・編集をブロックすべき状態）か
    func isCurrentlyLocked(_ url: URL) -> Bool {
        let rel = relativeLibraryPath(for: url)
        guard !rel.isEmpty else { return false }
        if lockedRelativePaths.contains(rel) {
            return !unlockedSessionPaths.contains(rel)
        }
        for locked in lockedRelativePaths where rel.hasPrefix(locked + "/") {
            if !unlockedSessionPaths.contains(locked) {
                return true
            }
        }
        return false
    }

    func setFolderLocked(_ url: URL, locked: Bool) {
        let rel = relativeLibraryPath(for: url)
        guard !rel.isEmpty else { return }
        if locked {
            lockedRelativePaths.insert(rel)
            unlockedSessionPaths.remove(rel)
        } else {
            lockedRelativePaths.remove(rel)
            unlockedSessionPaths.remove(rel)
        }
        persistLockedPaths()
    }

    func updateLockedPathAfterRename(oldURL: URL, newURL: URL) {
        let oldRel = relativeLibraryPath(for: oldURL)
        let newRel = relativeLibraryPath(for: newURL)
        guard !oldRel.isEmpty, !newRel.isEmpty, oldRel != newRel else { return }
        var updated: Set<String> = []
        for p in lockedRelativePaths {
            if p == oldRel {
                updated.insert(newRel)
            } else if p.hasPrefix(oldRel + "/") {
                updated.insert(newRel + String(p.dropFirst(oldRel.count)))
            } else {
                updated.insert(p)
            }
        }
        lockedRelativePaths = updated
        if unlockedSessionPaths.remove(oldRel) != nil {
            unlockedSessionPaths.insert(newRel)
        }
        persistLockedPaths()
    }

    func markUnlocked(_ url: URL) {
        let rel = relativeLibraryPath(for: url)
        if lockedRelativePaths.contains(rel) {
            unlockedSessionPaths.insert(rel)
        } else {
            for locked in lockedRelativePaths where rel.hasPrefix(locked + "/") {
                unlockedSessionPaths.insert(locked)
            }
        }
    }

    func relockAll() {
        unlockedSessionPaths.removeAll()
    }

    func authenticateBiometrics(reason: String = "ロックフォルダを解除") async -> Bool {
        guard useBiometrics else { return false }
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error) else {
            return false
        }
        return await withCheckedContinuation { cont in
            context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: reason) { success, _ in
                cont.resume(returning: success)
            }
        }
    }

    private func persistLockedPaths() {
        UserDefaults.standard.set(Array(lockedRelativePaths), forKey: lockedPathsKey)
        persistLockStateToFile()
    }

    private func sha256(_ input: String) -> String {
        let digest = SHA256.hash(data: Data(input.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
