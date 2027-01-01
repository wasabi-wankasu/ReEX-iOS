// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import Foundation

enum OnlineSearchSource: String, CaseIterable, Identifiable {
    case ytMusic = "YT Music"
    case youtube = "YouTube"
    case niconico = "ニコニコ動画"

    var id: String { rawValue }

    var systemImage: String {
        switch self {
        case .ytMusic: return "music.note"
        case .youtube: return "play.rectangle.fill"
        case .niconico: return "tv.fill"
        }
    }
}

@MainActor
final class OnlineSearchService: ObservableObject {
    static let shared = OnlineSearchService()

    @Published var selectedSource: OnlineSearchSource = .ytMusic
    @Published var results: [OnlineTrackItem] = []
    @Published var isSearching = false
    @Published var lastError: String?
    @Published var recentQueries: [String] = []

    private let recentKey = "reex_online_recent_queries_v1"

    private init() {
        recentQueries = UserDefaults.standard.stringArray(forKey: recentKey) ?? []
    }

    func search(query: String, source: OnlineSearchSource? = nil) async {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            results = []
            return
        }
        let activeSource = source ?? selectedSource
        selectedSource = activeSource
        isSearching = true
        lastError = nil
        recordQuery(trimmed)

        switch activeSource {
        case .ytMusic:
            let hits = await InnerTubeService.shared.searchYTMusic(query: trimmed, limit: 24)
            results = hits.map { hit in
                OnlineTrackItem(
                    id: hit.videoId,
                    title: hit.title,
                    artist: hit.artist,
                    channelId: hit.channelId,
                    channelURL: hit.channelId.map { "https://www.youtube.com/channel/\($0)" },
                    webpageURL: "https://music.youtube.com/watch?v=\(hit.videoId)",
                    thumbnailURL: hit.thumbnailURL,
                    duration: hit.durationSeconds,
                    platform: .other,
                    viewCount: nil
                )
            }
        case .youtube:
            let hits = await InnerTubeService.shared.searchYouTube(query: trimmed, limit: 24)
            results = hits.map { hit in
                OnlineTrackItem(
                    id: hit.videoId,
                    title: hit.title,
                    artist: hit.artist,
                    channelId: hit.channelId,
                    channelURL: hit.channelId.map { "https://www.youtube.com/channel/\($0)" },
                    webpageURL: "https://www.youtube.com/watch?v=\(hit.videoId)",
                    thumbnailURL: hit.thumbnailURL,
                    duration: hit.durationSeconds,
                    platform: .other,
                    viewCount: nil
                )
            }
        case .niconico:
            results = await InnerTubeService.shared.searchNiconico(query: trimmed, limit: 24)
        }

        if results.isEmpty {
            lastError = "検索結果が見つかりませんでした"
        }
        isSearching = false
    }

    func removeRecentQuery(_ query: String) {
        recentQueries.removeAll { $0 == query }
        UserDefaults.standard.set(recentQueries, forKey: recentKey)
    }

    private func recordQuery(_ q: String) {
        guard !q.hasPrefix("http://"), !q.hasPrefix("https://") else { return }
        recentQueries.removeAll { $0.caseInsensitiveCompare(q) == .orderedSame }
        recentQueries.insert(q, at: 0)
        if recentQueries.count > 12 {
            recentQueries = Array(recentQueries.prefix(12))
        }
        UserDefaults.standard.set(recentQueries, forKey: recentKey)
    }
}
