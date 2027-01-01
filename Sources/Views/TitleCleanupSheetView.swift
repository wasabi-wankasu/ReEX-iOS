// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import SwiftUI
import SwiftData

struct TitleCleanupProposal: Identifiable {
    let id: String
    let track: MediaItem
    let beforeTitle: String
    let beforeArtist: String
    let afterTitle: String
    let afterArtist: String
    let source: NormalizedTrackMetadata.Source
    var isSelected: Bool
}

struct TitleCleanupSheetView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \MediaItem.addedAt, order: .reverse) private var allTracks: [MediaItem]

    @State private var useOnlineAPIs = true
    @State private var renamePhysicalFiles = true
    @State private var isScanning = false
    @State private var scanProgress: Double = 0
    @State private var scanStatusText = ""
    @State private var proposals: [TitleCleanupProposal] = []
    @State private var appliedBanner: String?

    private var activeTracks: [MediaItem] {
        allTracks.filter { !$0.isInTrash }
    }

    private var restorableCount: Int {
        activeTracks.filter { ($0.originalTitle?.isEmpty == false) && $0.originalTitle != $0.title }.count
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                controlsHeader

                if let banner = appliedBanner {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(ReEXTheme.success)
                        Text(banner)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                        Spacer()
                    }
                    .padding(12)
                    .background(ReEXTheme.surfaceElevated)
                }

                if isScanning {
                    VStack(spacing: 12) {
                        ProgressView(value: scanProgress)
                            .tint(ReEXTheme.accent)
                        Text(scanStatusText)
                            .font(.caption)
                            .foregroundStyle(ReEXTheme.textSecondary)
                    }
                    .padding(24)
                    Spacer()
                } else if proposals.isEmpty {
                    emptyStateView
                } else {
                    proposalListView
                }
            }
            .background(ReEXTheme.background.ignoresSafeArea())
            .navigationTitle("曲名の一括クリーニング")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("閉じる") { dismiss() }
                        .foregroundStyle(ReEXTheme.textSecondary)
                }
                if !proposals.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("選択を適用 (\(proposals.filter(\.isSelected).count))") {
                            applySelectedProposals()
                        }
                        .fontWeight(.bold)
                        .foregroundStyle(ReEXTheme.accent)
                        .disabled(proposals.filter(\.isSelected).isEmpty)
                    }
                }
            }
        }
    }

    private var controlsHeader: some View {
        VStack(spacing: 10) {
            Toggle(isOn: $useOnlineAPIs) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("公式 API 照合を併用")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                    Text("iTunes / YT Music / MusicBrainz で公式曲名・アーティストを照合")
                        .font(.caption2)
                        .foregroundStyle(ReEXTheme.textSecondary)
                }
            }
            .tint(ReEXTheme.accent)

            Toggle(isOn: $renamePhysicalFiles) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Media フォルダの実ファイル名も曲名に合わせる")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                    Text("元のタイトルは保持され、いつでも復元できます")
                        .font(.caption2)
                        .foregroundStyle(ReEXTheme.textSecondary)
                }
            }
            .tint(ReEXTheme.accent)

            HStack(spacing: 10) {
                Button {
                    Task { await runScan() }
                } label: {
                    Label(proposals.isEmpty ? "ライブラリをスキャン (\(activeTracks.count)件)" : "再スキャン", systemImage: "wand.and.stars")
                        .font(.subheadline.weight(.bold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(ReEXTheme.accentGradient)
                        .foregroundStyle(.black)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .disabled(isScanning || activeTracks.isEmpty)

                if restorableCount > 0 {
                    Button {
                        restoreAllOriginalTitles()
                    } label: {
                        Label("元に戻す (\(restorableCount))", systemImage: "arrow.uturn.backward")
                            .font(.caption.weight(.bold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .background(ReEXTheme.surfaceElevated)
                            .foregroundStyle(.white)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .disabled(isScanning)
                }
            }
        }
        .padding(14)
        .background(ReEXTheme.surface)
    }

    private var emptyStateView: some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: "text.badge.checkmark")
                .font(.system(size: 42))
                .foregroundStyle(ReEXTheme.accent.opacity(0.8))
            Text("曲名クリーニングのプレビュー")
                .font(.headline)
                .foregroundStyle(.white)
            Text("【公式MV】や (Official Video) などを除去し、\nアーティストと曲名を分離＋公式APIで照合します。\n変更前・変更後を確認してから適用できます。")
                .font(.caption)
                .multilineTextAlignment(.center)
                .foregroundStyle(ReEXTheme.textSecondary)
                .padding(.horizontal, 28)
            Spacer()
        }
    }

    private var proposalListView: some View {
        List {
            Section {
                HStack {
                    Button("すべて選択") {
                        for i in proposals.indices { proposals[i].isSelected = true }
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(ReEXTheme.accent)
                    Spacer()
                    Button("すべて解除") {
                        for i in proposals.indices { proposals[i].isSelected = false }
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(ReEXTheme.textSecondary)
                }
                .listRowBackground(ReEXTheme.surface)
            }

            Section("変更候補 (\(proposals.count)件)") {
                ForEach($proposals) { $item in
                    HStack(alignment: .top, spacing: 10) {
                        Button {
                            item.isSelected.toggle()
                        } label: {
                            Image(systemName: item.isSelected ? "checkmark.circle.fill" : "circle")
                                .font(.title3)
                                .foregroundStyle(item.isSelected ? ReEXTheme.accent : ReEXTheme.textSecondary)
                                .padding(.top, 2)
                        }
                        .buttonStyle(.plain)

                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text(item.source.rawValue)
                                    .font(.system(size: 10, weight: .bold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(ReEXTheme.accent.opacity(0.18))
                                    .foregroundStyle(ReEXTheme.accent)
                                    .clipShape(Capsule())
                                Text("変更前: \(item.beforeTitle)")
                                    .font(.caption2)
                                    .foregroundStyle(ReEXTheme.textSecondary)
                                    .lineLimit(1)
                            }
                            Text(item.afterTitle)
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(.white)
                            Text("\(item.beforeArtist) → \(item.afterArtist)")
                                .font(.caption2)
                                .foregroundStyle(item.beforeArtist != item.afterArtist ? ReEXTheme.success : ReEXTheme.textSecondary)
                        }
                    }
                    .listRowBackground(ReEXTheme.surface)
                }
            }
        }
        .scrollContentBackground(.hidden)
    }

    private func runScan() async {
        isScanning = true
        appliedBanner = nil
        proposals = []
        let targets = activeTracks
        let total = max(targets.count, 1)
        var built: [TitleCleanupProposal] = []

        for (idx, track) in targets.enumerated() {
            scanProgress = Double(idx + 1) / Double(total)
            scanStatusText = "解析中 (\(idx + 1)/\(targets.count)): \(track.title)"
            let rawSourceTitle = track.originalTitle?.isEmpty == false ? track.originalTitle! : track.title
            let norm = await TrackMetadataNormalizer.shared.normalize(
                rawTitle: rawSourceTitle,
                rawArtist: track.artist,
                durationSeconds: track.durationSeconds,
                useOnlineAPIs: useOnlineAPIs
            )
            let differs = (norm.title != track.title) || (norm.artist != track.artist)
            if differs {
                built.append(TitleCleanupProposal(
                    id: track.uid,
                    track: track,
                    beforeTitle: track.title,
                    beforeArtist: track.artist,
                    afterTitle: norm.title,
                    afterArtist: norm.artist,
                    source: norm.source,
                    isSelected: true
                ))
            }
        }

        proposals = built
        isScanning = false
        if built.isEmpty {
            appliedBanner = "すべてのトラックのタイトルが既に綺麗に整っています！"
        }
    }

    private func applySelectedProposals() {
        var count = 0
        for item in proposals where item.isSelected {
            if item.track.originalTitle == nil || item.track.originalTitle?.isEmpty == true {
                item.track.originalTitle = item.beforeTitle
            }
            item.track.title = item.afterTitle
            item.track.artist = item.afterArtist
            if renamePhysicalFiles {
                TrackMetadataNormalizer.renamePhysicalFileIfNeeded(for: item.track)
            }
            count += 1
        }
        try? modelContext.save()
        DataFolderService.shared.saveAutoBackupSnapshot(context: modelContext)
        proposals.removeAll(where: \.isSelected)
        appliedBanner = "\(count) 件の曲名を整形しました"
    }

    private func restoreAllOriginalTitles() {
        var count = 0
        for track in activeTracks {
            if let orig = track.originalTitle, !orig.isEmpty, orig != track.title {
                track.title = orig
                if renamePhysicalFiles {
                    TrackMetadataNormalizer.renamePhysicalFileIfNeeded(for: track)
                }
                count += 1
            }
        }
        try? modelContext.save()
        DataFolderService.shared.saveAutoBackupSnapshot(context: modelContext)
        appliedBanner = "\(count) 件を元のタイトルへ復元しました"
    }
}
