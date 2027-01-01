// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import Foundation
import SwiftUI

// MARK: - Generic Remote Archive Hub DTOs (Re:ZIP)

struct GenericRemoteArchiveFile: Identifiable, Decodable, Equatable {
    let id: String
    let name: String
    let sizeBytes: Int64?
    let downloadURL: String?
    let updatedAt: String?

    enum CodingKeys: String, CodingKey {
        case id, name, filename, url
        case sizeBytes = "size_bytes"
        case downloadURL = "download_url"
        case streamURL = "stream_url"
        case updatedAt = "updated_at"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let n = (try? c.decode(String.self, forKey: .name))
            ?? (try? c.decode(String.self, forKey: .filename))
            ?? "archive.zip"
        self.name = n
        self.id = (try? c.decode(String.self, forKey: .id)) ?? n
        self.sizeBytes = try? c.decode(Int64.self, forKey: .sizeBytes)
        self.downloadURL = (try? c.decode(String.self, forKey: .downloadURL))
            ?? (try? c.decode(String.self, forKey: .streamURL))
            ?? (try? c.decode(String.self, forKey: .url))
        self.updatedAt = try? c.decode(String.self, forKey: .updatedAt)
    }
}

@MainActor
final class GenericRemoteArchiveHubClient: ObservableObject {
    let addonID: String
    let config: RemoteArchiveHubAddonConfig

    @Published var credentials: ReEXAddonCredentials
    @Published var files: [GenericRemoteArchiveFile] = []
    @Published var isLoading = false
    @Published var statusMessage = ""
    @Published var errorMessage: String?

    init(addonID: String, config: RemoteArchiveHubAddonConfig) {
        self.addonID = addonID
        self.config = config
        self.credentials = ReEXAddonCredentialsStore.load(addonID: addonID)
    }

    var normalizedBaseURL: String {
        credentials.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    func saveCredentials() {
        ReEXAddonCredentialsStore.save(credentials, addonID: addonID)
    }

    func activeToken(preferAdmin: Bool) -> String {
        if preferAdmin && !credentials.adminToken.isEmpty { return credentials.adminToken }
        if !credentials.userToken.isEmpty { return credentials.userToken }
        if !credentials.adminToken.isEmpty { return credentials.adminToken }
        return credentials.apiToken
    }

    func resolveAbsoluteURL(_ raw: String) -> String {
        if raw.hasPrefix("http://") || raw.hasPrefix("https://") { return raw }
        let suffix = raw.hasPrefix("/") ? raw : "/\(raw)"
        return normalizedBaseURL + suffix
    }

    func linkCode(_ code: String) async {
        guard let data = await request(path: config.codeLinkPath, method: "POST", token: nil, body: ["code": code]),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tok = (json["token"] as? String) ?? (json["access_token"] as? String) else { return }
        credentials.userToken = tok
        saveCredentials()
        statusMessage = "連携しました"
    }

    func adminLogin() async {
        let body: [String: Any] = ["username": credentials.adminUsername, "password": credentials.adminPassword]
        guard let data = await request(path: config.adminLoginPath, method: "POST", token: nil, body: body),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tok = (json["token"] as? String) ?? (json["access_token"] as? String) else { return }
        credentials.adminToken = tok
        saveCredentials()
        statusMessage = "管理者ログイン済み"
    }

    func fetchArchiveList(preferAdmin: Bool) async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        let path = preferAdmin ? config.filesListPath : config.jobsListPath
        let tok = activeToken(preferAdmin: preferAdmin)
        guard let data = await request(path: path, method: "GET", token: tok.isEmpty ? nil : tok, body: nil) else { return }

        struct FilesEnvelope: Decodable {
            let files: [GenericRemoteArchiveFile]?
            let items: [GenericRemoteArchiveFile]?
            let jobs: [GenericRemoteArchiveFile]?
        }
        if let env = try? JSONDecoder().decode(FilesEnvelope.self, from: data) {
            files = env.files ?? env.items ?? env.jobs ?? []
        } else if let direct = try? JSONDecoder().decode([GenericRemoteArchiveFile].self, from: data) {
            files = direct
        }
    }

    func downloadToReZIPLibrary(_ file: GenericRemoteArchiveFile, preferAdmin: Bool) async {
        guard let raw = file.downloadURL else {
            errorMessage = "ダウンロードURLがありません"
            return
        }
        guard let url = URL(string: resolveAbsoluteURL(raw)) else { return }
        statusMessage = "保存中: \(file.name)..."
        var req = URLRequest(url: url)
        req.timeoutInterval = 120
        let tok = activeToken(preferAdmin: preferAdmin)
        if !tok.isEmpty {
            req.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
        }
        do {
            let (tmpURL, resp) = try await URLSession.shared.download(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard (200...299).contains(code) else {
                errorMessage = "保存失敗 (HTTP \(code))"
                return
            }
            let libDir = AppPathConfig.shared.directoryURL(for: .rezipLibrary)
            try? FileManager.default.createDirectory(at: libDir, withIntermediateDirectories: true)
            let dest = libDir.appendingPathComponent(file.name)
            try? FileManager.default.removeItem(at: dest)
            try FileManager.default.moveItem(at: tmpURL, to: dest)
            statusMessage = "Re:ZIP ライブラリへ保存しました: \(file.name)"
            ReEXToastManager.shared.show("Re:ZIP へ保存完了: \(file.name)")
        } catch {
            errorMessage = "保存エラー: \(error.localizedDescription)"
        }
    }

    private func request(path: String, method: String, token: String?, body: [String: Any]?) async -> Data? {
        guard !normalizedBaseURL.isEmpty else {
            errorMessage = "サーバーURLを入力してください"
            return nil
        }
        guard let url = URL(string: resolveAbsoluteURL(path)) else {
            errorMessage = "URLが不正です"
            return nil
        }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = 20
        if let token, !token.isEmpty {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        }
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if (200...299).contains(code) {
                errorMessage = nil
                return data
            }
            errorMessage = "HTTP \(code)"
            return nil
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }
}

struct GenericRemoteArchiveHubView: View {
    @ObservedObject var client: GenericRemoteArchiveHubClient
    let title: String
    let accentHex: UInt32
    @Environment(\.dismiss) private var dismiss

    @State private var useAdmin = true
    @State private var oneTimeCode = ""
    @State private var query = ""

    private var accent: Color { Color(hex: accentHex) }

    private var filteredFiles: [GenericRemoteArchiveFile] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return client.files }
        return client.files.filter { $0.name.lowercased().contains(q) }
    }

    var body: some View {
        NavigationStack {
            List {
                Section("接続先・認証（端末ローカル保存）") {
                    TextField(client.config.baseURLPlaceholder, text: $client.credentials.baseURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Picker("モード", selection: $useAdmin) {
                        Text("管理者ファイル").tag(true)
                        Text("一般ジョブ").tag(false)
                    }
                    .pickerStyle(.segmented)

                    if useAdmin {
                        TextField("ユーザー名", text: $client.credentials.adminUsername)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        SecureField("パスワード", text: $client.credentials.adminPassword)
                        Button("管理者ログイン") {
                            client.saveCredentials()
                            Task { await client.adminLogin() }
                        }
                        .foregroundStyle(accent)
                    } else {
                        HStack {
                            TextField("ワンタイムコード", text: $oneTimeCode)
                            Button("連携") {
                                client.saveCredentials()
                                Task { await client.linkCode(oneTimeCode) }
                            }
                            .foregroundStyle(accent)
                        }
                    }

                    Button("アーカイブ一覧を取得") {
                        client.saveCredentials()
                        Task { await client.fetchArchiveList(preferAdmin: useAdmin) }
                    }
                    .fontWeight(.bold)
                    .foregroundStyle(accent)

                    if !client.statusMessage.isEmpty {
                        Text(client.statusMessage).font(.caption2).foregroundStyle(ReEXTheme.success)
                    }
                    if let err = client.errorMessage {
                        Text(err).font(.caption2).foregroundStyle(ReEXTheme.danger)
                    }
                }
                .listRowBackground(ReEXTheme.surface)

                Section("リモートアーカイブ (\(filteredFiles.count))") {
                    TextField("ファイル名で絞り込み", text: $query)
                    if client.isLoading {
                        ProgressView().tint(accent)
                    } else {
                        ForEach(filteredFiles) { file in
                            HStack(spacing: 10) {
                                Image(systemName: "doc.zipper")
                                    .foregroundStyle(accent)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(file.name)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.white)
                                        .lineLimit(2)
                                    if let sz = file.sizeBytes, sz > 0 {
                                        Text(ByteCountFormatter.string(fromByteCount: sz, countStyle: .file))
                                            .font(.caption2)
                                            .foregroundStyle(ReEXTheme.textSecondary)
                                    }
                                }
                                Spacer()
                                Button {
                                    Task { await client.downloadToReZIPLibrary(file, preferAdmin: useAdmin) }
                                } label: {
                                    Image(systemName: "arrow.down.circle.fill")
                                        .font(.title3)
                                        .foregroundStyle(accent)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                .listRowBackground(ReEXTheme.surface)
            }
            .scrollContentBackground(.hidden)
            .background(ReEXTheme.background.ignoresSafeArea())
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("閉じる") { dismiss() }
                        .foregroundStyle(accent)
                }
            }
        }
    }
}

@MainActor
final class GenericRemoteArchiveHubCatalogPlugin: ReEXCatalogProviderPlugin {
    let id: String
    let title: String
    let iconName: String
    let accentHex: UInt32
    let target: ReEXCatalogTarget = .rezip
    let client: GenericRemoteArchiveHubClient

    init(manifest: ReEXAddonManifest, config: RemoteArchiveHubAddonConfig) {
        self.id = manifest.id
        self.title = config.displayTitle.isEmpty ? manifest.name : config.displayTitle
        self.iconName = manifest.iconName
        self.accentHex = manifest.accentHex
        self.client = GenericRemoteArchiveHubClient(addonID: manifest.id, config: config)
    }

    func makeView(onWillStartPlayback: (() -> Void)?) -> AnyView {
        AnyView(GenericRemoteArchiveHubView(
            client: client,
            title: title,
            accentHex: accentHex
        ))
    }
}
