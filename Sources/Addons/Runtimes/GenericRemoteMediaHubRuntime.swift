// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import Foundation
import SwiftUI
import WebKit

// MARK: - Generic Remote Media Catalog DTOs

struct GenericMediaJobSummary: Identifiable, Decodable, Equatable {
    let jobId: String
    let title: String?
    let status: String?
    let fileCount: Int?
    let totalSizeBytes: Int64?
    let requiresPassword: Bool?
    let updatedAt: String?

    var id: String { jobId }

    enum CodingKeys: String, CodingKey {
        case jobId = "job_id"
        case idFallback = "id"
        case title
        case name
        case status
        case fileCount = "file_count"
        case totalSizeBytes = "total_size_bytes"
        case requiresPassword = "requires_password"
        case updatedAt = "updated_at"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.jobId = (try? c.decode(String.self, forKey: .jobId))
            ?? (try? c.decode(String.self, forKey: .idFallback))
            ?? UUID().uuidString
        self.title = (try? c.decode(String.self, forKey: .title)) ?? (try? c.decode(String.self, forKey: .name))
        self.status = try? c.decode(String.self, forKey: .status)
        self.fileCount = try? c.decode(Int.self, forKey: .fileCount)
        self.totalSizeBytes = try? c.decode(Int64.self, forKey: .totalSizeBytes)
        self.requiresPassword = try? c.decode(Bool.self, forKey: .requiresPassword)
        self.updatedAt = try? c.decode(String.self, forKey: .updatedAt)
    }
}

struct GenericMediaFileItem: Identifiable, Decodable, Equatable {
    let id: String
    let name: String
    let mimeType: String?
    let sizeBytes: Int64?
    let streamURL: String?
    let downloadURL: String?
    let kind: String?

    enum CodingKeys: String, CodingKey {
        case id, name, filename, kind
        case mimeType = "mime_type"
        case sizeBytes = "size_bytes"
        case streamURL = "stream_url"
        case downloadURL = "download_url"
        case url
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let n = (try? c.decode(String.self, forKey: .name))
            ?? (try? c.decode(String.self, forKey: .filename))
            ?? "media"
        self.name = n
        self.id = (try? c.decode(String.self, forKey: .id)) ?? n
        self.mimeType = try? c.decode(String.self, forKey: .mimeType)
        self.sizeBytes = try? c.decode(Int64.self, forKey: .sizeBytes)
        let u = try? c.decode(String.self, forKey: .url)
        self.streamURL = (try? c.decode(String.self, forKey: .streamURL)) ?? u
        self.downloadURL = (try? c.decode(String.self, forKey: .downloadURL)) ?? u
        self.kind = try? c.decode(String.self, forKey: .kind)
    }

    var fileExtension: String {
        URL(fileURLWithPath: name).pathExtension.lowercased()
    }

    var isSubtitle: Bool {
        ["vtt", "srt", "ass"].contains(fileExtension) || kind == "subtitle"
    }

    var isPlayableVideo: Bool {
        ["mp4", "mov", "m4v", "m3u8", "mkv", "webm", "ts"].contains(fileExtension)
            || (mimeType?.hasPrefix("video/") == true)
            || kind == "video"
    }
}

// MARK: - Generic Remote Media Hub Client

@MainActor
final class GenericRemoteMediaHubClient: ObservableObject {
    let addonID: String
    let config: RemoteMediaHubAddonConfig

    @Published var credentials: ReEXAddonCredentials
    @Published var healthStatus: String = ""
    @Published var authStatus: String = ""
    @Published var jobs: [GenericMediaJobSummary] = []
    @Published var isLoading = false
    @Published var errorMessage: String?
    @Published var ssoURL: URL?

    init(addonID: String, config: RemoteMediaHubAddonConfig) {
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

    func authHeaders(preferAdmin: Bool) -> [String: String] {
        let tok = activeToken(preferAdmin: preferAdmin)
        guard !tok.isEmpty else { return [:] }
        return ["Authorization": "Bearer \(tok)"]
    }

    func resolveAbsoluteURL(_ raw: String) -> String {
        if raw.hasPrefix("http://") || raw.hasPrefix("https://") { return raw }
        let suffix = raw.hasPrefix("/") ? raw : "/\(raw)"
        return normalizedBaseURL + suffix
    }

    func checkHealth() async {
        guard let data = await request(path: config.healthPath, method: "GET", token: nil, body: nil) else { return }
        healthStatus = (String(data: data, encoding: .utf8) ?? "OK").prefix(60).description
    }

    func linkOneTimeCode(_ code: String) async {
        let payload: [String: Any] = ["code": code.trimmingCharacters(in: .whitespacesAndNewlines)]
        guard let data = await request(path: config.codeLinkPath, method: "POST", token: nil, body: payload),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        if let token = (json["token"] as? String) ?? (json["access_token"] as? String) {
            credentials.userToken = token
            saveCredentials()
            authStatus = "ユーザー連携済み"
        }
    }

    func adminLogin() async {
        let payload: [String: Any] = [
            "username": credentials.adminUsername,
            "password": credentials.adminPassword
        ]
        guard let data = await request(path: config.adminLoginPath, method: "POST", token: nil, body: payload),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        if let token = (json["token"] as? String) ?? (json["access_token"] as? String) {
            credentials.adminToken = token
            saveCredentials()
            authStatus = "管理者ログイン済み"
        }
    }

    func refreshAdminToken() async {
        let tok = credentials.adminToken
        guard !tok.isEmpty,
              let data = await request(path: config.adminRefreshPath, method: "POST", token: tok, body: nil),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        if let token = (json["token"] as? String) ?? (json["access_token"] as? String) {
            credentials.adminToken = token
            saveCredentials()
            authStatus = "管理者トークン更新済み"
        }
    }

    func requestSSOTicket() async {
        let tok = activeToken(preferAdmin: true)
        guard !tok.isEmpty,
              let data = await request(path: config.ssoTicketPath, method: "POST", token: tok, body: nil),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        if let urlStr = (json["url"] as? String) ?? (json["redirect_url"] as? String) {
            ssoURL = URL(string: resolveAbsoluteURL(urlStr))
        }
    }

    func fetchJobs(preferAdmin: Bool) async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        let tok = activeToken(preferAdmin: preferAdmin)
        guard let data = await request(path: config.jobsListPath, method: "GET", token: tok.isEmpty ? nil : tok, body: nil) else { return }
        struct JobsEnvelope: Decodable {
            let jobs: [GenericMediaJobSummary]?
            let items: [GenericMediaJobSummary]?
        }
        if let env = try? JSONDecoder().decode(JobsEnvelope.self, from: data) {
            jobs = env.jobs ?? env.items ?? []
        } else if let direct = try? JSONDecoder().decode([GenericMediaJobSummary].self, from: data) {
            jobs = direct
        }
    }

    func fetchJobFiles(jobId: String, preferAdmin: Bool, password: String?) async -> [GenericMediaFileItem] {
        var path = config.jobDetailPathTemplate.replacingOccurrences(of: "{job_id}", with: jobId)
        if let pw = password, !pw.isEmpty,
           let enc = pw.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) {
            path += (path.contains("?") ? "&" : "?") + "password=\(enc)"
        }
        let tok = activeToken(preferAdmin: preferAdmin)
        guard let data = await request(path: path, method: "GET", token: tok.isEmpty ? nil : tok, body: nil) else { return [] }
        struct DetailEnvelope: Decodable {
            let files: [GenericMediaFileItem]?
            let items: [GenericMediaFileItem]?
        }
        if let env = try? JSONDecoder().decode(DetailEnvelope.self, from: data) {
            return env.files ?? env.items ?? []
        }
        return (try? JSONDecoder().decode([GenericMediaFileItem].self, from: data)) ?? []
    }

    private func request(path: String, method: String, token: String?, body: [String: Any]?) async -> Data? {
        guard !normalizedBaseURL.isEmpty else {
            errorMessage = "サーバーURLを入力してください"
            return nil
        }
        let fullStr = resolveAbsoluteURL(path)
        guard let url = URL(string: fullStr) else {
            errorMessage = "URLが不正です: \(fullStr)"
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
            } else {
                let txt = String(data: data, encoding: .utf8) ?? ""
                errorMessage = "HTTP \(code): \(txt.prefix(120))"
                return nil
            }
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }
}

// MARK: - SwiftUI Remote Media Hub View (Re:watch)

struct GenericRemoteMediaHubView: View {
    @ObservedObject var client: GenericRemoteMediaHubClient
    let title: String
    let accentHex: UInt32
    let onWillStartPlayback: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @State private var useAdmin = false
    @State private var oneTimeCode = ""
    @State private var jobPassword = ""
    @State private var searchQuery = ""
    @State private var selectedJob: GenericMediaJobSummary?
    @State private var selectedJobFiles: [GenericMediaFileItem] = []

    private var accent: Color { Color(hex: accentHex) }

    private var filteredJobs: [GenericMediaJobSummary] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return client.jobs }
        return client.jobs.filter {
            ($0.title ?? "").lowercased().contains(q) || $0.jobId.lowercased().contains(q)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section("接続先・認証（端末ローカル保存）") {
                    TextField(client.config.baseURLPlaceholder, text: $client.credentials.baseURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onSubmit { client.saveCredentials() }

                    Picker("認証モード", selection: $useAdmin) {
                        Text("一般 / ワンタイムコード").tag(false)
                        Text("管理者").tag(true)
                    }
                    .pickerStyle(.segmented)

                    if useAdmin {
                        TextField("管理者ユーザー名", text: $client.credentials.adminUsername)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        SecureField("管理者パスワード", text: $client.credentials.adminPassword)
                        HStack {
                            Button("ログイン") {
                                client.saveCredentials()
                                Task { await client.adminLogin() }
                            }
                            .foregroundStyle(accent)
                            Spacer()
                            Button("トークン更新") {
                                Task { await client.refreshAdminToken() }
                            }
                            Spacer()
                            Button("管理画面SSO") {
                                Task { await client.requestSSOTicket() }
                            }
                        }
                    } else {
                        HStack {
                            TextField("ワンタイム連携コード", text: $oneTimeCode)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                            Button("連携") {
                                client.saveCredentials()
                                Task { await client.linkOneTimeCode(oneTimeCode) }
                            }
                            .foregroundStyle(accent)
                        }
                    }

                    HStack {
                        Button("疎通確認") {
                            client.saveCredentials()
                            Task { await client.checkHealth() }
                        }
                        Spacer()
                        Button("一覧を取得") {
                            client.saveCredentials()
                            Task { await client.fetchJobs(preferAdmin: useAdmin) }
                        }
                        .fontWeight(.bold)
                        .foregroundStyle(accent)
                    }

                    if !client.healthStatus.isEmpty {
                        Text("Health: \(client.healthStatus)").font(.caption2).foregroundStyle(ReEXTheme.success)
                    }
                    if !client.authStatus.isEmpty {
                        Text(client.authStatus).font(.caption2).foregroundStyle(ReEXTheme.success)
                    }
                    if let err = client.errorMessage {
                        Text(err).font(.caption2).foregroundStyle(ReEXTheme.danger)
                    }
                }
                .listRowBackground(ReEXTheme.surface)

                Section("リモートジョブ一覧 (\(filteredJobs.count))") {
                    TextField("ジョブ名で絞り込み", text: $searchQuery)
                    if client.isLoading {
                        ProgressView().tint(accent)
                    } else {
                        ForEach(filteredJobs) { job in
                            Button {
                                Task {
                                    selectedJobFiles = await client.fetchJobFiles(
                                        jobId: job.jobId,
                                        preferAdmin: useAdmin,
                                        password: jobPassword.isEmpty ? nil : jobPassword
                                    )
                                    selectedJob = job
                                }
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(job.title ?? job.jobId)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.white)
                                        .lineLimit(1)
                                    HStack(spacing: 8) {
                                        if let cnt = job.fileCount {
                                            Text("\(cnt) ファイル")
                                        }
                                        if let st = job.status {
                                            Text(st)
                                        }
                                        if job.requiresPassword == true {
                                            Image(systemName: "lock.fill")
                                        }
                                    }
                                    .font(.caption2)
                                    .foregroundStyle(ReEXTheme.textSecondary)
                                }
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
            .sheet(item: $selectedJob) { job in
                GenericRemoteMediaJobDetailSheet(
                    job: job,
                    files: selectedJobFiles,
                    client: client,
                    useAdmin: useAdmin,
                    accent: accent,
                    onWillStartPlayback: {
                        onWillStartPlayback?()
                        dismiss()
                    }
                )
            }
        }
    }
}

private struct GenericRemoteMediaJobDetailSheet: View {
    let job: GenericMediaJobSummary
    let files: [GenericMediaFileItem]
    let client: GenericRemoteMediaHubClient
    let useAdmin: Bool
    let accent: Color
    let onWillStartPlayback: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(Array(files.enumerated()), id: \.element.id) { idx, file in
                    HStack(spacing: 10) {
                        Image(systemName: file.isPlayableVideo ? "play.rectangle.fill" : (file.isSubtitle ? "captions.bubble.fill" : "doc.fill"))
                            .foregroundStyle(file.isPlayableVideo ? accent : ReEXTheme.textSecondary)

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

                        if file.isPlayableVideo {
                            Button {
                                startEpisodeQueue(startingAt: idx)
                            } label: {
                                Image(systemName: "play.circle.fill")
                                    .font(.title2)
                                    .foregroundStyle(accent)
                            }
                            .buttonStyle(.plain)
                        }

                        Button {
                            enqueueDownload(file)
                        } label: {
                            Image(systemName: "arrow.down.circle")
                                .font(.title3)
                                .foregroundStyle(.white)
                        }
                        .buttonStyle(.plain)
                    }
                    .listRowBackground(ReEXTheme.surface)
                }
            }
            .scrollContentBackground(.hidden)
            .background(ReEXTheme.background.ignoresSafeArea())
            .navigationTitle(job.title ?? job.jobId)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("閉じる") { dismiss() }
                }
            }
        }
    }

    private func matchedSubtitleURL(for video: GenericMediaFileItem) -> String? {
        let stem = URL(fileURLWithPath: video.name).deletingPathExtension().lastPathComponent.lowercased()
        let sub = files.first {
            $0.isSubtitle && URL(fileURLWithPath: $0.name).deletingPathExtension().lastPathComponent.lowercased() == stem
        }
        guard let raw = sub?.streamURL ?? sub?.downloadURL else { return nil }
        return client.resolveAbsoluteURL(raw)
    }

    private func startEpisodeQueue(startingAt idx: Int) {
        let headers = client.authHeaders(preferAdmin: useAdmin)
        let videos = files.filter(\.isPlayableVideo)
        let targetFile = files[idx]
        let queueItems: [ReWatchItem] = videos.compactMap { f in
            guard let raw = f.streamURL ?? f.downloadURL else { return nil }
            return ReWatchItem(
                title: f.name,
                seriesName: job.title ?? "",
                sourceKind: .remoteStream,
                urlString: client.resolveAbsoluteURL(raw),
                fileExtension: f.fileExtension,
                externalKey: "\(client.addonID):\(job.jobId):\(f.id)",
                customHeaders: headers.isEmpty ? nil : headers,
                downloadURLString: (f.downloadURL ?? f.streamURL).map(client.resolveAbsoluteURL),
                subtitleURLString: matchedSubtitleURL(for: f)
            )
        }
        let startIndex = videos.firstIndex(where: { $0.id == targetFile.id }) ?? 0
        guard !queueItems.isEmpty else { return }
        ReWatchStore.shared.playEpisodeQueue(queueItems, startIndex: startIndex)
        dismiss()
        onWillStartPlayback()
    }

    private func enqueueDownload(_ file: GenericMediaFileItem) {
        guard let raw = file.downloadURL ?? file.streamURL else { return }
        let full = client.resolveAbsoluteURL(raw)
        ReWatchDownloadManager.shared.enqueueDownload(
            urlString: full,
            title: file.name,
            destination: .device,
            headers: client.authHeaders(preferAdmin: useAdmin),
            fileNameOverride: file.name,
            knownTotalBytes: file.sizeBytes ?? 0,
            isDirectAuthenticatedStream: true
        )
        ReEXToastManager.shared.show("ダウンロードを開始しました: \(file.name)")
    }
}

@MainActor
final class GenericRemoteMediaHubCatalogPlugin: ReEXCatalogProviderPlugin {
    let id: String
    let title: String
    let iconName: String
    let accentHex: UInt32
    let target: ReEXCatalogTarget = .rewatch
    let client: GenericRemoteMediaHubClient

    init(manifest: ReEXAddonManifest, config: RemoteMediaHubAddonConfig) {
        self.id = manifest.id
        self.title = config.displayTitle.isEmpty ? manifest.name : config.displayTitle
        self.iconName = manifest.iconName
        self.accentHex = manifest.accentHex
        self.client = GenericRemoteMediaHubClient(addonID: manifest.id, config: config)
    }

    func makeView(onWillStartPlayback: (() -> Void)?) -> AnyView {
        AnyView(GenericRemoteMediaHubView(
            client: client,
            title: title,
            accentHex: accentHex,
            onWillStartPlayback: onWillStartPlayback
        ))
    }
}
