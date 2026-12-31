// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import SwiftUI
import SwiftData
import Charts

struct StatsView: View {
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \PlayHistoryEntry.playedAt, order: .reverse) private var history: [PlayHistoryEntry]
    @Query(sort: \MediaItem.playCount, order: .reverse) private var tracks: [MediaItem]

    private struct DailyBucket: Identifiable {
        let id: Date
        let label: String
        let minutes: Double
    }

    private var totalSeconds: Double {
        history.reduce(0) { $0 + $1.listenedSeconds }
    }

    private var last7DaysData: [DailyBucket] {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        let fmt = DateFormatter()
        fmt.dateFormat = "M/d"

        return (0..<7).reversed().map { offset in
            let day = cal.date(byAdding: .day, value: -offset, to: today)!
            let nextDay = cal.date(byAdding: .day, value: 1, to: day)!
            let secs = history
                .filter { $0.playedAt >= day && $0.playedAt < nextDay }
                .reduce(0) { $0 + $1.listenedSeconds }
            return DailyBucket(id: day, label: fmt.string(from: day), minutes: secs / 60.0)
        }
    }

    private var topArtists: [(name: String, minutes: Double, plays: Int)] {
        var map: [String: (Double, Int)] = [:]
        for h in history {
            let cur = map[h.artistName] ?? (0, 0)
            map[h.artistName] = (cur.0 + h.listenedSeconds / 60.0, cur.1 + 1)
        }
        return map.map { ($0.key, $0.value.0, $0.value.1) }
            .sorted { $0.minutes > $1.minutes }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    // KPI Summary Cards
                    HStack(spacing: 12) {
                        statCard(title: "総再生時間", value: TimeFormatterUtil.humanDuration(totalSeconds), icon: "clock.fill")
                        statCard(title: "総再生回数", value: "\(max(history.count, tracks.reduce(0) { $0 + $1.playCount }))回", icon: "play.circle.fill")
                    }
                    .padding(.horizontal)

                    // 7-Day Listening Chart
                    VStack(alignment: .leading, spacing: 10) {
                        Text("直近7日間の再生時間 (分)")
                            .font(.headline)
                            .foregroundStyle(.white)
                        Chart(last7DaysData) { bucket in
                            BarMark(
                                x: .value("日付", bucket.label),
                                y: .value("分", bucket.minutes)
                            )
                            .foregroundStyle(ReEXTheme.accentGradient)
                            .cornerRadius(6)
                        }
                        .frame(height: 190)
                    }
                    .padding()
                    .background(ReEXTheme.surface)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .padding(.horizontal)

                    // Top Artists
                    if !topArtists.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("トップ作者 / アーティスト")
                                .font(.headline)
                                .foregroundStyle(.white)
                            ForEach(Array(topArtists.prefix(5).enumerated()), id: \.offset) { idx, item in
                                HStack {
                                    Text("#\(idx + 1)")
                                        .font(.headline.monospacedDigit())
                                        .foregroundStyle(ReEXTheme.accent)
                                        .frame(width: 32, alignment: .leading)
                                    Text(item.name)
                                        .font(.subheadline.weight(.semibold))
                                        .lineLimit(1)
                                    Spacer()
                                    Text(String(format: "%.1f分 (%d回)", item.minutes, item.plays))
                                        .font(.caption)
                                        .foregroundStyle(ReEXTheme.textSecondary)
                                }
                                .padding(.vertical, 4)
                            }
                        }
                        .padding()
                        .background(ReEXTheme.surface)
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .padding(.horizontal)
                    }

                    // Recent History Timeline
                    VStack(alignment: .leading, spacing: 10) {
                        Text("再生履歴")
                            .font(.headline)
                            .foregroundStyle(.white)
                        if history.isEmpty {
                            Text("まだ再生履歴がありません。曲を再生すると自動で集計されます。")
                                .font(.caption)
                                .foregroundStyle(ReEXTheme.textSecondary)
                        } else {
                            ForEach(history.prefix(25)) { entry in
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(entry.trackTitle)
                                            .font(.subheadline.weight(.semibold))
                                            .lineLimit(1)
                                        Text(entry.artistName)
                                            .font(.caption)
                                            .foregroundStyle(ReEXTheme.textSecondary)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    VStack(alignment: .trailing, spacing: 2) {
                                        Text(TimeFormatterUtil.mmss(entry.listenedSeconds))
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(ReEXTheme.accent)
                                        Text(entry.playedAt.formatted(date: .abbreviated, time: .shortened))
                                            .font(.caption2)
                                            .foregroundStyle(ReEXTheme.textSecondary)
                                    }
                                }
                                .padding(.vertical, 4)
                                Divider().overlay(Color.white.opacity(0.08))
                            }
                        }
                    }
                    .padding()
                    .background(ReEXTheme.surface)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .padding(.horizontal)
                }
                .padding(.bottom, 120)
            }
            .background(ReEXTheme.background.ignoresSafeArea())
            .navigationTitle("再生統計")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("閉じる") { dismiss() }
                        .foregroundStyle(ReEXTheme.accent)
                }
            }
        }
    }

    private func statCard(title: String, value: String, icon: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Image(systemName: icon)
                .font(.title2)
                .foregroundStyle(ReEXTheme.accent)
            Text(value)
                .font(.title2.weight(.bold))
                .foregroundStyle(.white)
            Text(title)
                .font(.caption)
                .foregroundStyle(ReEXTheme.textSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(ReEXTheme.surface)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}
