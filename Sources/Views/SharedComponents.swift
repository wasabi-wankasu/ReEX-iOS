// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import SwiftUI
import SwiftData
import UIKit
import ImageIO

/// High-performance in-memory thumbnail cache with ImageIO background downsampling.
/// Eliminates main-thread full-image decoding stutter during fast scrolling.
final class ImageThumbnailCache {
    static let shared = ImageThumbnailCache()

    private let cache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 180
        c.totalCostLimit = 32 * 1024 * 1024
        return c
    }()

    private init() {
        NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.cache.removeAllObjects()
        }
        NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.cache.removeAllObjects()
        }
    }

    func cachedImage(for url: URL, maxPixelSize: CGFloat) -> UIImage? {
        let key = cacheKey(url: url, maxPixelSize: maxPixelSize)
        return cache.object(forKey: key)
    }

    func loadThumbnail(url: URL, maxPixelSize: CGFloat) async -> UIImage? {
        let key = cacheKey(url: url, maxPixelSize: maxPixelSize)
        if let existing = cache.object(forKey: key) {
            return existing
        }

        let path = url.path
        let decoded: UIImage? = await Task.detached(priority: .userInitiated) {
            Self.downsample(atPath: path, maxPixelSize: maxPixelSize)
        }.value

        if let decoded {
            let cost = Int(decoded.size.width * decoded.size.height * decoded.scale * decoded.scale * 4)
            cache.setObject(decoded, forKey: key, cost: max(cost, 1))
        }
        return decoded
    }

    private func cacheKey(url: URL, maxPixelSize: CGFloat) -> NSString {
        "\(url.path)#\(Int(maxPixelSize))" as NSString
    }

    private static func downsample(atPath path: String, maxPixelSize: CGFloat) -> UIImage? {
        let url = URL(fileURLWithPath: path)
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions) else {
            return UIImage(contentsOfFile: path)
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(64, Int(maxPixelSize))
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return UIImage(contentsOfFile: path)
        }
        return UIImage(cgImage: cgImage)
    }
}

/// Custom Re:EX capsule toggle switch with generous tap target and smooth spring animation.
struct ReEXToggle: View {
    let title: String
    var subtitle: String? = nil
    @Binding var isOn: Bool
    var onChangeAction: ((Bool) -> Void)? = nil

    var body: some View {
        Button {
            withAnimation(.spring(response: 0.24, dampingFraction: 0.78)) {
                isOn.toggle()
            }
            onChangeAction?(isOn)
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(ReEXTheme.textSecondary)
                    }
                }
                Spacer(minLength: 8)
                ZStack(alignment: isOn ? .trailing : .leading) {
                    Capsule()
                        .fill(isOn ? ReEXTheme.accent : Color.white.opacity(0.16))
                        .frame(width: 50, height: 28)
                    Circle()
                        .fill(isOn ? Color.black : Color.white)
                        .frame(width: 22, height: 22)
                        .padding(3)
                        .shadow(color: .black.opacity(0.28), radius: 2, y: 1)
                }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Smooth horizontal swipe row for ScrollView + LazyVStack without List gesture conflicts.
/// Right swipe -> Enqueue Next; Left swipe -> Favorite / Delete.
struct ReEXSwipeTrackRow<Content: View>: View {
    let isFavorite: Bool
    let onTap: () -> Void
    let onPlayNext: () -> Void
    let onToggleFavorite: () -> Void
    let onDelete: () -> Void
    @ViewBuilder let content: () -> Content

    @State private var offsetX: CGFloat = 0
    @State private var isDraggingHorizontally = false

    private let leftRevealWidth: CGFloat = 136
    private let rightTriggerThreshold: CGFloat = 72

    var body: some View {
        ZStack {
            // Background swipe action trays
            HStack(spacing: 0) {
                if offsetX > 0 {
                    HStack(spacing: 6) {
                        Image(systemName: "text.insert")
                            .font(.subheadline.weight(.bold))
                        Text("次に再生")
                            .font(.caption.weight(.bold))
                    }
                    .foregroundStyle(.black)
                    .padding(.horizontal, 18)
                    .frame(maxHeight: .infinity)
                    .background(ReEXTheme.accent)
                }

                Spacer(minLength: 0)

                if offsetX < 0 {
                    HStack(spacing: 0) {
                        Button {
                            withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                                offsetX = 0
                            }
                            onToggleFavorite()
                        } label: {
                            VStack(spacing: 3) {
                                Image(systemName: isFavorite ? "heart.slash.fill" : "heart.fill")
                                Text(isFavorite ? "解除" : "お気に入り")
                                    .font(.caption2.weight(.bold))
                            }
                            .foregroundStyle(.black)
                            .frame(width: 68)
                            .frame(maxHeight: .infinity)
                            .background(ReEXTheme.accent)
                        }
                        .buttonStyle(.plain)

                        Button {
                            withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                                offsetX = 0
                            }
                            onDelete()
                        } label: {
                            VStack(spacing: 3) {
                                Image(systemName: "trash.fill")
                                Text("削除")
                                    .font(.caption2.weight(.bold))
                            }
                            .foregroundStyle(.white)
                            .frame(width: 68)
                            .frame(maxHeight: .infinity)
                            .background(ReEXTheme.danger)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            // Foreground track row
            content()
                .background(ReEXTheme.background)
                .offset(x: offsetX)
                .contentShape(Rectangle())
                .onTapGesture {
                    if abs(offsetX) > 2 {
                        withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                            offsetX = 0
                        }
                    } else {
                        onTap()
                    }
                }
                .simultaneousGesture(
                    DragGesture(minimumDistance: 18)
                        .onChanged { value in
                            let dx = value.translation.width
                            let dy = value.translation.height
                            if !isDraggingHorizontally {
                                // Only engage horizontal swipe if clearly more horizontal than vertical
                                guard abs(dx) > abs(dy) * 1.4 else { return }
                                isDraggingHorizontally = true
                            }
                            if dx > 0 {
                                offsetX = min(dx, 108)
                            } else {
                                offsetX = max(dx, -leftRevealWidth)
                            }
                        }
                        .onEnded { value in
                            guard isDraggingHorizontally else { return }
                            isDraggingHorizontally = false
                            let dx = value.translation.width
                            if dx >= rightTriggerThreshold {
                                onPlayNext()
                                withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                                    offsetX = 0
                                }
                            } else if dx <= -56 {
                                withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                                    offsetX = -leftRevealWidth
                                }
                            } else {
                                withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                                    offsetX = 0
                                }
                            }
                        }
                )
        }
        .clipped()
    }
}

/// Strictly bounds any artwork image (e.g. 16:9 widescreen thumbnail or portrait photo)
/// to its proposed frame and center-crops overflowing edges cleanly without blocking scrolling.
struct ArtworkThumbnailView: View {
    let url: URL?
    var cornerRadius: CGFloat = 10
    var fallbackIcon: String = "music.note"
    var maxPixelSize: CGFloat = 200

    @State private var loadedImage: UIImage?

    var body: some View {
        let immediate = url.flatMap { ImageThumbnailCache.shared.cachedImage(for: $0, maxPixelSize: maxPixelSize) }
        let displayImage = immediate ?? loadedImage

        Color.clear
            .overlay {
                if let img = displayImage {
                    Image(uiImage: img)
                        .resizable()
                        .scaledToFill()
                } else {
                    ZStack {
                        ReEXTheme.surfaceElevated
                        Image(systemName: fallbackIcon)
                            .font(.title2)
                            .foregroundStyle(ReEXTheme.accent)
                    }
                }
            }
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .task(id: url?.path) {
                guard let url else {
                    loadedImage = nil
                    return
                }
                if let cached = ImageThumbnailCache.shared.cachedImage(for: url, maxPixelSize: maxPixelSize) {
                    loadedImage = cached
                } else {
                    loadedImage = await ImageThumbnailCache.shared.loadThumbnail(url: url, maxPixelSize: maxPixelSize)
                }
            }
    }
}

/// 2x2 mosaic cover grid for playlists (falls back to single cover or icon).
struct PlaylistArtworkMosaicView: View {
    let artworkURLs: [URL]
    var cornerRadius: CGFloat = 12

    var body: some View {
        Group {
            if artworkURLs.count >= 4 {
                VStack(spacing: 1) {
                    HStack(spacing: 1) {
                        ArtworkThumbnailView(url: artworkURLs[0], cornerRadius: 0, maxPixelSize: 120)
                        ArtworkThumbnailView(url: artworkURLs[1], cornerRadius: 0, maxPixelSize: 120)
                    }
                    HStack(spacing: 1) {
                        ArtworkThumbnailView(url: artworkURLs[2], cornerRadius: 0, maxPixelSize: 120)
                        ArtworkThumbnailView(url: artworkURLs[3], cornerRadius: 0, maxPixelSize: 120)
                    }
                }
            } else if let first = artworkURLs.first {
                ArtworkThumbnailView(url: first, cornerRadius: 0, maxPixelSize: 160)
            } else {
                ZStack {
                    ReEXTheme.surfaceElevated
                    Image(systemName: "music.note.list")
                        .font(.title2)
                        .foregroundStyle(ReEXTheme.accent)
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

enum TimeFormatterUtil {
    static func mmss(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds > 0 else { return "0:00" }
        let total = Int(seconds)
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%d:%02d", m, s)
    }

    static func humanDuration(_ seconds: Double) -> String {
        let total = Int(seconds)
        let h = total / 3600
        let m = (total % 3600) / 60
        if h > 0 { return "\(h)時間 \(m)分" }
        return "\(m)分"
    }
}


// MARK: - Auto-Dismissing Toast Manager (Temporary Logs Auto-Clean)

@MainActor
final class ReEXToastManager: ObservableObject {
    static let shared = ReEXToastManager()

    @Published var message: String?
    @Published var icon: String = "checkmark.circle.fill"
    private var dismissTask: Task<Void, Never>?

    private init() {}

    func show(_ text: String, icon: String = "checkmark.circle.fill", duration: Double = 2.8) {
        dismissTask?.cancel()
        withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
            self.icon = icon
            self.message = text
        }
        dismissTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(1.2, duration) * 1_000_000_000))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.25)) {
                self?.message = nil
            }
        }
    }
}

struct ReEXToastOverlay: View {
    @ObservedObject private var toast = ReEXToastManager.shared

    var body: some View {
        VStack {
            if let msg = toast.message {
                HStack(spacing: 8) {
                    Image(systemName: toast.icon)
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(ReEXTheme.accent)
                    Text(msg)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(ReEXTheme.surfaceElevated.opacity(0.94))
                .clipShape(Capsule())
                .overlay(
                    Capsule().stroke(ReEXTheme.accent.opacity(0.35), lineWidth: 0.8)
                )
                .shadow(color: .black.opacity(0.35), radius: 6, y: 3)
                .padding(.top, 8)
                .padding(.horizontal, 16)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
            Spacer()
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Creator Avatar View

struct CreatorAvatarView: View {
    let creator: CreatorProfile
    var size: CGFloat = 48

    var body: some View {
        Group {
            if let localURL = creator.localAvatarURL {
                ArtworkThumbnailView(
                    url: localURL,
                    cornerRadius: size / 2,
                    fallbackIcon: "person.fill",
                    maxPixelSize: max(size * 2.5, 120)
                )
            } else if let remoteStr = creator.avatarURL, let remoteURL = URL(string: remoteStr) {
                AsyncImage(url: remoteURL) { phase in
                    switch phase {
                    case .success(let image):
                        image.resizable().scaledToFill()
                    default:
                        fallbackCircle
                    }
                }
            } else {
                fallbackCircle
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
    }

    private var fallbackCircle: some View {
        ZStack {
            ReEXTheme.surfaceElevated
            Image(systemName: "person.fill")
                .font(.system(size: max(14, size * 0.42), weight: .semibold))
                .foregroundStyle(ReEXTheme.accent)
        }
    }
}

// MARK: - Link Local Track to Creator Sheet

struct CreatorLinkSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \CreatorProfile.name) private var creators: [CreatorProfile]

    let track: MediaItem
    @State private var channelInput = ""
    @State private var isResolving = false
    @State private var errorText: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("対象トラック")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(ReEXTheme.textSecondary)
                        Text(track.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .lineLimit(2)
                        Text("現在の作者: \(track.artist)")
                            .font(.caption)
                            .foregroundStyle(ReEXTheme.accent)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(ReEXTheme.surface)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                    VStack(alignment: .leading, spacing: 10) {
                        Text("作者名 / プロフィールURL / UID から紐付け")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(ReEXTheme.textSecondary)

                        TextField("作者名 または https://... / UID", text: $channelInput)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .padding(12)
                            .background(ReEXTheme.surface)
                            .foregroundStyle(.white)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                        Button {
                            Task { await resolveAndLinkChannel() }
                        } label: {
                            HStack {
                                if isResolving {
                                    ProgressView().tint(.white)
                                } else {
                                    Image(systemName: "link.badge.plus")
                                }
                                Text(isResolving ? "情報を取得中..." : "この作者を紐付け")
                                    .font(.subheadline.weight(.bold))
                            }
                            .frame(maxWidth: .infinity)
                            .frame(height: 44)
                            .background(ReEXTheme.accentGradient)
                            .foregroundStyle(.white)
                            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                        }
                        .disabled(channelInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isResolving)

                        if let err = errorText {
                            Text(err)
                                .font(.caption)
                                .foregroundStyle(ReEXTheme.danger)
                        }
                    }

                    if !creators.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("既存の作者から選択")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(ReEXTheme.textSecondary)

                            LazyVStack(spacing: 6) {
                                ForEach(creators) { creator in
                                    Button {
                                        track.creatorUID = creator.uid
                                        track.artist = creator.name
                                        creator.updatedAt = Date()
                                        try? modelContext.save()
                                        ReEXToastManager.shared.show("「\(creator.name)」に紐付けました")
                                        dismiss()
                                    } label: {
                                        HStack(spacing: 12) {
                                            CreatorAvatarView(creator: creator, size: 40)
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(creator.name)
                                                    .font(.subheadline.weight(.semibold))
                                                    .foregroundStyle(.white)
                                                    .lineLimit(1)
                                                Text(creator.uid)
                                                    .font(.caption2)
                                                    .foregroundStyle(ReEXTheme.textSecondary)
                                                    .lineLimit(1)
                                            }
                                            Spacer()
                                            if track.creatorUID == creator.uid {
                                                Image(systemName: "checkmark.circle.fill")
                                                    .foregroundStyle(ReEXTheme.accent)
                                            }
                                        }
                                        .padding(10)
                                        .background(ReEXTheme.surface)
                                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 12)
            }
            .background(ReEXTheme.background.ignoresSafeArea())
            .navigationTitle("作者紐付け")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("閉じる") { dismiss() }
                        .foregroundStyle(ReEXTheme.accent)
                }
            }
        }
    }

    private func resolveAndLinkChannel() async {
        let raw = channelInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return }
        isResolving = true
        errorText = nil
        defer { isResolving = false }

        let isHTTPURL = raw.hasPrefix("http://") || raw.hasPrefix("https://")
        let normalizedURL: String? = isHTTPURL ? raw : nil

        if let existing = creators.first(where: {
            $0.uid == raw ||
            (normalizedURL != nil && $0.channelURL?.lowercased() == normalizedURL?.lowercased()) ||
            $0.name.lowercased() == raw.lowercased()
        }) {
            track.creatorUID = existing.uid
            track.artist = existing.name
            try? modelContext.save()
            ReEXToastManager.shared.show("「\(existing.name)」に紐付けました")
            dismiss()
            return
        }

        var resolvedName = raw
        var resolvedBio = ""
        var resolvedAvatar: String? = nil

        if let normalizedURL, let url = URL(string: normalizedURL) {
            var req = URLRequest(url: url)
            req.timeoutInterval = 10
            req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
            if let (data, _) = try? await URLSession.shared.data(for: req),
               let html = String(data: data, encoding: .utf8) {
                if let ogTitle = Self.extractMeta(html: html, property: "og:title"), !ogTitle.isEmpty {
                    resolvedName = ogTitle
                }
                if let ogDesc = Self.extractMeta(html: html, property: "og:description"), !ogDesc.isEmpty {
                    resolvedBio = ogDesc
                }
                if let ogImg = Self.extractMeta(html: html, property: "og:image"), !ogImg.isEmpty {
                    resolvedAvatar = ogImg
                }
            }
        }

        let newCreator = CreatorProfile(
            name: resolvedName,
            channelURL: normalizedURL,
            avatarURL: resolvedAvatar,
            isFollowed: true,
            bio: resolvedBio
        )
        modelContext.insert(newCreator)
        track.creatorUID = newCreator.uid
        track.artist = newCreator.name
        try? modelContext.save()
        ReEXToastManager.shared.show("「\(newCreator.name)」を作成して紐付けました")
        dismiss()
    }

    private static func extractMeta(html: String, property: String) -> String? {
        let escaped = NSRegularExpression.escapedPattern(for: property)
        let patterns = [
            "<meta[^>]*property=[\"']\(escaped)[\"'][^>]*content=[\"']([^\"']+)[\"']",
            "<meta[^>]*content=[\"']([^\"']+)[\"'][^>]*property=[\"']\(escaped)[\"']"
        ]
        for p in patterns {
            if let regex = try? NSRegularExpression(pattern: p, options: [.caseInsensitive]),
               let m = regex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
               m.numberOfRanges >= 2,
               let r = Range(m.range(at: 1), in: html) {
                return String(html[r])
                    .replacingOccurrences(of: "&amp;", with: "&")
                    .replacingOccurrences(of: "&quot;", with: "\"")
                    .replacingOccurrences(of: "&#39;", with: "'")
            }
        }
        return nil
    }
}
