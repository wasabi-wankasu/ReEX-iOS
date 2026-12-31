// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import SwiftUI
import UIKit

struct ReaderView: View {
    @ObservedObject var vm: ReaderViewModel
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @State private var showBars: Bool = false
    @State private var showChapterSheet: Bool = false
    @State private var showSettingsSheet: Bool = false
    @State private var sliderValue: Double = 0
    @State private var chapterSwipeHint: String? = nil

    private var theme: AppTheme { vm.settings.theme }
    private var accent: Color { vm.settings.accentColor }

    private var useSpread: Bool {
        !vm.isVerticalMode && vm.settings.iPadSpreadEnabled && horizontalSizeClass == .regular
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black.ignoresSafeArea()

                if vm.pageCount > 0 {
                    if vm.isVerticalMode {
                        verticalReader(size: geo.size)
                    } else {
                        horizontalReader()
                    }
                } else if !vm.isBusy {
                    Text("画像がありません")
                        .foregroundStyle(.secondary)
                }

                // スワイプ話切替インジケーター（指の動きに連動）
                if let hint = chapterSwipeHint {
                    Text(hint)
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 10)
                        .background(.ultraThinMaterial)
                        .clipShape(Capsule())
                        .transition(.scale(scale: 0.85).combined(with: .opacity))
                        .allowsHitTesting(false)
                }

                // ヘッダー＆フッター（上下スライド / 左右から巻物）
                VStack(spacing: 0) {
                    headerBar
                        .modifier(MenuBarAnimModifier(
                            visible: showBars,
                            style: vm.settings.menuAnim,
                            isTop: true
                        ))
                    Spacer()
                    footerBar
                        .modifier(MenuBarAnimModifier(
                            visible: showBars,
                            style: vm.settings.menuAnim,
                            isTop: false
                        ))
                }
                .ignoresSafeArea(edges: [.top, .bottom])
            }
            // 縦読み時の横スワイプ話切替（横読み時は NativePageTurnView 側の UIPanGestureRecognizer で検知）
            .simultaneousGesture(verticalModeChapterSwipeGesture)
        }
        .statusBarHidden(!showBars)
        .onChange(of: vm.currentPageIndex) { _, newVal in
            sliderValue = Double(newVal)
            vm.preloadAround(page: newVal)
        }
        .sheet(isPresented: $showChapterSheet) {
            ChapterMenuSheet(vm: vm)
        }
        .sheet(isPresented: $showSettingsSheet) {
            ReZIPSettingsView(vm: vm)
        }
    }

    // MARK: - 縦読み時の横スワイプ話切替

    private var verticalModeChapterSwipeGesture: some Gesture {
        DragGesture(minimumDistance: 24, coordinateSpace: .local)
            .onChanged { value in
                guard vm.isVerticalMode else { return }
                let dx = value.translation.width
                let dy = value.translation.height
                if abs(dx) > abs(dy) * 1.35 && abs(dx) > 44 {
                    let nextHint = dx < 0 ? "次の話へ" : "前の話へ"
                    if chapterSwipeHint != nextHint {
                        withAnimation(.spring(response: 0.25, dampingFraction: 0.8)) {
                            chapterSwipeHint = nextHint
                        }
                    }
                } else if chapterSwipeHint != nil {
                    withAnimation(.easeOut(duration: 0.15)) { chapterSwipeHint = nil }
                }
            }
            .onEnded { value in
                guard vm.isVerticalMode else { return }
                let dx = value.translation.width
                let dy = value.translation.height
                withAnimation(.easeOut(duration: 0.18)) { chapterSwipeHint = nil }
                if abs(dx) > abs(dy) * 1.35 && abs(dx) > 72 {
                    switchChapter(delta: dx < 0 ? 1 : -1)
                }
            }
    }

    private func switchChapter(delta: Int) {
        let next = vm.currentChapterIndex + delta
        if vm.chapters.indices.contains(next) {
            vm.showToast(delta > 0 ? "次の話へ" : "前の話へ")
            Task { await vm.loadChapter(at: next, targetPage: 0) }
        } else {
            vm.showToast(delta > 0 ? "最後の話です" : "最初の話です")
        }
    }

    // MARK: - 横読み（UIPageViewController による極上スライド＆カール対応）

    private func horizontalReader() -> some View {
        let slots = buildHorizontalSlots()
        let binding = Binding<Int>(
            get: { slotIndex(forPage: vm.currentPageIndex, in: slots) },
            set: { newSlot in
                if slots.indices.contains(newSlot), let first = slots[newSlot].first {
                    vm.currentPageIndex = first
                }
            }
        )
        return NativePageTurnView(
            slots: slots,
            currentSlotIndex: binding,
            pageImages: vm.pageImages,
            readingDirection: vm.settings.readingDirection,
            turnStyle: vm.settings.pageTurnStyle,
            zoomEnabled: vm.settings.pinchZoomEnabled,
            onTapLocation: { x, width in
                handleReaderTap(x: x, width: width)
            },
            onChapterSwipeHint: { hint in
                if chapterSwipeHint != hint {
                    withAnimation(.spring(response: 0.24, dampingFraction: 0.82)) {
                        chapterSwipeHint = hint
                    }
                }
            },
            onChapterSwipeCommit: { delta in
                switchChapter(delta: delta)
            }
        )
        // 設定切替やチャプター切替で UIPageViewController をクリーンに再構築
        .id("\(vm.activeChapterID?.uuidString ?? "none")_\(vm.settings.pageTurnStyle.rawValue)_\(vm.settings.readingDirection.rawValue)_\(useSpread)")
        .ignoresSafeArea()
    }

    private func buildHorizontalSlots() -> [[Int]] {
        guard vm.pageCount > 0 else { return [] }
        if !useSpread {
            return (0..<vm.pageCount).map { [$0] }
        }
        var slots: [[Int]] = []
        var i = 0
        if vm.settings.spreadFirstPageSingle {
            slots.append([0])
            i = 1
        }
        while i < vm.pageCount {
            if i + 1 < vm.pageCount {
                slots.append([i, i + 1])
                i += 2
            } else {
                slots.append([i])
                i += 1
            }
        }
        return slots
    }

    private func slotIndex(forPage page: Int, in slots: [[Int]]) -> Int {
        slots.firstIndex { $0.contains(page) } ?? 0
    }

    // MARK: - 縦読み

    private func verticalReader(size: CGSize) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(spacing: 4) {
                    ForEach(0..<vm.pageCount, id: \.self) { idx in
                        Group {
                            if let img = vm.pageImages[idx] {
                                Image(uiImage: img)
                                    .resizable()
                                    .scaledToFit()
                            } else {
                                ProgressView()
                                    .frame(height: size.height * 0.6)
                            }
                        }
                        .frame(maxWidth: 820)
                        .id(idx)
                        .onAppear {
                            vm.currentPageIndex = idx
                        }
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(.spring(response: 0.44, dampingFraction: 0.86)) {
                    showBars.toggle()
                }
            }
            .onChange(of: sliderValue) { _, newVal in
                let target = Int(newVal)
                if abs(target - vm.currentPageIndex) > 1 {
                    withAnimation(.easeOut(duration: 0.25)) {
                        proxy.scrollTo(target, anchor: .top)
                    }
                }
            }
        }
    }

    private func handleReaderTap(x: CGFloat, width: CGFloat) {
        let ratio = x / max(1, width)
        if ratio < 0.28 {
            stepPage(delta: vm.settings.readingDirection == .rtl ? 1 : -1)
        } else if ratio > 0.72 {
            stepPage(delta: vm.settings.readingDirection == .rtl ? -1 : 1)
        } else {
            withAnimation(.spring(response: 0.44, dampingFraction: 0.86)) {
                showBars.toggle()
            }
        }
    }

    private func stepPage(delta: Int) {
        let step = useSpread ? 2 : 1
        let next = vm.currentPageIndex + (delta * step)
        if next >= vm.pageCount {
            switchChapter(delta: 1)
        } else if next < 0 {
            switchChapter(delta: -1)
        } else {
            vm.currentPageIndex = next
        }
    }

    // MARK: - ヘッダー & フッター

    private var headerBar: some View {
        HStack(spacing: 8) {
            Button {
                showChapterSheet = true
            } label: {
                HStack(spacing: 6) {
                    Text(currentChapterLabel)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.down")
                        .font(.caption.weight(.bold))
                }
                .padding(.horizontal, 12)
                .frame(height: 40)
                .background(theme.surface2)
                .foregroundStyle(theme.text)
                .clipShape(RoundedRectangle(cornerRadius: 10))
            }

            if vm.currentExtractSourceURL != nil {
                Button {
                    vm.moveCurrentExtractToLibrary()
                } label: {
                    Image(systemName: "tray.and.arrow.down")
                        .frame(width: 40, height: 40)
                        .background(accent.opacity(0.18))
                        .foregroundStyle(accent)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                }
            }

            Button {
                vm.saveCurrentProgress()
            } label: {
                Image(systemName: "bookmark")
                    .frame(width: 40, height: 40)
                    .background(accent.opacity(0.18))
                    .foregroundStyle(accent)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
            }

            Button {
                showSettingsSheet = true
            } label: {
                Image(systemName: "gearshape")
                    .frame(width: 40, height: 40)
                    .background(theme.surface2)
                    .foregroundStyle(theme.text)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
            }

            Button {
                vm.closeReader()
            } label: {
                Image(systemName: "xmark")
                    .frame(width: 40, height: 40)
                    .background(Color.red.opacity(0.16))
                    .foregroundStyle(.red)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 54)
        .padding(.bottom, 10)
        .background(.ultraThinMaterial)
    }

    private var footerBar: some View {
        HStack(spacing: 12) {
            Button {
                withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                    vm.isVerticalMode.toggle()
                }
                vm.showToast(vm.isVerticalMode ? "タテ読み" : "ヨコ読み")
            } label: {
                Label(
                    vm.isVerticalMode ? "ヨコ読み" : "タテ読み",
                    systemImage: vm.isVerticalMode ? "arrow.left.and.right" : "arrow.up.and.down"
                )
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 10)
                .frame(height: 38)
                .background(theme.surface2)
                .foregroundStyle(theme.text)
                .clipShape(RoundedRectangle(cornerRadius: 10))
            }

            Slider(
                value: $sliderValue,
                in: 0...Double(max(1, vm.pageCount - 1)),
                step: 1,
                onEditingChanged: { editing in
                    if !editing {
                        vm.currentPageIndex = Int(sliderValue)
                    }
                }
            )
            .disabled(vm.pageCount <= 1)
            .tint(accent)
            .environment(\.layoutDirection, vm.settings.readingDirection == .rtl ? .rightToLeft : .leftToRight)

            Text("\(vm.currentPageIndex + 1) / \(max(1, vm.pageCount))")
                .font(.caption.weight(.bold).monospacedDigit())
                .foregroundStyle(theme.text)
                .frame(minWidth: 52, alignment: .trailing)
        }
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 32)
        .background(.ultraThinMaterial)
    }

    private var currentChapterLabel: String {
        guard vm.chapters.indices.contains(vm.currentChapterIndex) else { return "話数メニュー" }
        return "[\(vm.currentChapterIndex + 1)/\(vm.chapters.count)] \(vm.chapters[vm.currentChapterIndex].name)"
    }
}

// MARK: - 上下スライド / 左右から巻物 アニメーション

private struct MenuBarAnimModifier: ViewModifier {
    let visible: Bool
    let style: MenuAnimStyle
    let isTop: Bool

    func body(content: Content) -> some View {
        switch style {
        case .slide:
            content
                .offset(y: visible ? 0 : (isTop ? -140 : 140))
                .allowsHitTesting(visible)
                .animation(.spring(response: 0.48, dampingFraction: 0.86), value: visible)

        case .scroll:
            content
                .mask(
                    GeometryReader { g in
                        Rectangle()
                            .frame(width: visible ? g.size.width : 0)
                            .frame(maxWidth: .infinity, alignment: isTop ? .trailing : .leading)
                    }
                )
                .offset(x: visible ? 0 : (isTop ? 26 : -26))
                .allowsHitTesting(visible)
                .animation(.spring(response: 0.54, dampingFraction: 0.86), value: visible)
        }
    }
}
