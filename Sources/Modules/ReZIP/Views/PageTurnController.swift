// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import SwiftUI
import UIKit

/// 100% UIKit ベース（UIPageViewController + UIScrollView）のネイティブページャー
/// - SwiftUI の DragGesture を一切使わないため、横スワイプ（次のページ／前のページ）が一切阻害されない
/// - ピンチズーム ON/OFF・ダブルタップ拡大・iPad 見開き・右綴じ/左綴じ・滑らかスライド/紙めくり完全対応
/// - 明確な縦スワイプ時のみ話切替ジェスチャーが開始されるため横スワイプと競合ゼロ
struct NativePageTurnView: UIViewControllerRepresentable {
    let slots: [[Int]]
    @Binding var currentSlotIndex: Int
    let pageImages: [Int: UIImage]
    let readingDirection: ReadingDirection
    let turnStyle: PageTurnStyle
    let zoomEnabled: Bool
    let onTapLocation: (CGFloat, CGFloat) -> Void
    let onChapterSwipeHint: (String?) -> Void
    let onChapterSwipeCommit: (Int) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIViewController(context: Context) -> UIPageViewController {
        let style: UIPageViewController.TransitionStyle = (turnStyle == .curl) ? .pageCurl : .scroll
        let options: [UIPageViewController.OptionsKey: Any]? = (style == .scroll) ? [.interPageSpacing: 14] : nil
        let pvc = UIPageViewController(
            transitionStyle: style,
            navigationOrientation: .horizontal,
            options: options
        )
        pvc.view.backgroundColor = .black
        pvc.dataSource = context.coordinator
        pvc.delegate = context.coordinator

        // 縦スワイプ専用ジェスチャー（横スワイプのときは shouldBegin で false を返し一切邪魔しない）
        let pan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleVerticalChapterPan(_:)))
        pan.delegate = context.coordinator
        pan.cancelsTouchesInView = false
        pvc.view.addGestureRecognizer(pan)

        if slots.indices.contains(currentSlotIndex) {
            let vc = context.coordinator.makePageVC(for: currentSlotIndex)
            pvc.setViewControllers([vc], direction: .forward, animated: false)
            context.coordinator.displayedSlot = currentSlotIndex
        }
        return pvc
    }

    func updateUIViewController(_ pvc: UIPageViewController, context: Context) {
        context.coordinator.parent = self

        // 表示中ページの画像（遅延デコード完了分）とズーム設定を反映
        if let currentVC = pvc.viewControllers?.first as? ZoomableUIKitPageController {
            let idx = currentVC.slotIndex
            if slots.indices.contains(idx) {
                currentVC.update(images: orderedImages(for: idx), zoomEnabled: zoomEnabled)
            }
        }

        // タップ・シークバー等からページ変更されたときだけアニメーション遷移
        guard slots.indices.contains(currentSlotIndex) else { return }
        if context.coordinator.displayedSlot != currentSlotIndex {
            let old = context.coordinator.displayedSlot
            let goingNext = currentSlotIndex > old
            let navDir: UIPageViewController.NavigationDirection
            if readingDirection == .rtl {
                navDir = goingNext ? .reverse : .forward
            } else {
                navDir = goingNext ? .forward : .reverse
            }
            let animated = abs(currentSlotIndex - old) == 1
            let vc = context.coordinator.makePageVC(for: currentSlotIndex)
            context.coordinator.displayedSlot = currentSlotIndex
            pvc.setViewControllers([vc], direction: navDir, animated: animated)
        }
    }

    func orderedImages(for slotIndex: Int) -> [UIImage?] {
        let pages = slots.indices.contains(slotIndex) ? slots[slotIndex] : []
        let ordered = (readingDirection == .rtl) ? Array(pages.reversed()) : pages
        return ordered.map { pageImages[$0] }
    }

    final class Coordinator: NSObject, UIPageViewControllerDataSource, UIPageViewControllerDelegate, UIGestureRecognizerDelegate {
        var parent: NativePageTurnView
        var displayedSlot: Int = 0

        init(parent: NativePageTurnView) {
            self.parent = parent
        }

        func makePageVC(for slotIndex: Int) -> ZoomableUIKitPageController {
            ZoomableUIKitPageController(
                slotIndex: slotIndex,
                images: parent.orderedImages(for: slotIndex),
                zoomEnabled: parent.zoomEnabled,
                onSingleTap: parent.onTapLocation
            )
        }

        // 明確な縦スワイプのときだけ開始（横スワイプでのページめくりを100%邪魔しない）
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            if let pan = gestureRecognizer as? UIPanGestureRecognizer {
                guard pan.numberOfTouches <= 1 else { return false }
                let v = pan.velocity(in: pan.view)
                return abs(v.y) > abs(v.x) * 1.5
            }
            return true
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            false
        }

        @objc func handleVerticalChapterPan(_ pan: UIPanGestureRecognizer) {
            let t = pan.translation(in: pan.view)
            let v = pan.velocity(in: pan.view)
            switch pan.state {
            case .changed:
                if abs(t.y) > 42 {
                    parent.onChapterSwipeHint(t.y < 0 ? "次の話へ" : "前の話へ")
                } else {
                    parent.onChapterSwipeHint(nil)
                }
            case .ended:
                parent.onChapterSwipeHint(nil)
                if abs(t.y) > 76 || abs(v.y) > 650 {
                    parent.onChapterSwipeCommit(t.y < 0 ? 1 : -1)
                }
            case .cancelled, .failed:
                parent.onChapterSwipeHint(nil)
            default:
                break
            }
        }

        func pageViewController(
            _ pageViewController: UIPageViewController,
            viewControllerBefore viewController: UIViewController
        ) -> UIViewController? {
            guard let vc = viewController as? ZoomableUIKitPageController else { return nil }
            let target = (parent.readingDirection == .rtl) ? (vc.slotIndex + 1) : (vc.slotIndex - 1)
            guard parent.slots.indices.contains(target) else { return nil }
            return makePageVC(for: target)
        }

        func pageViewController(
            _ pageViewController: UIPageViewController,
            viewControllerAfter viewController: UIViewController
        ) -> UIViewController? {
            guard let vc = viewController as? ZoomableUIKitPageController else { return nil }
            let target = (parent.readingDirection == .rtl) ? (vc.slotIndex - 1) : (vc.slotIndex + 1)
            guard parent.slots.indices.contains(target) else { return nil }
            return makePageVC(for: target)
        }

        func pageViewController(
            _ pageViewController: UIPageViewController,
            didFinishAnimating finished: Bool,
            previousViewControllers: [UIViewController],
            transitionCompleted completed: Bool
        ) {
            guard completed, let vc = pageViewController.viewControllers?.first as? ZoomableUIKitPageController else { return }
            displayedSlot = vc.slotIndex
            parent.currentSlotIndex = vc.slotIndex
        }
    }
}

// MARK: - 純粋 UIKit ページビュー（UIScrollView ズーム + UIImageView）

final class ZoomableUIKitPageController: UIViewController, UIScrollViewDelegate {
    let slotIndex: Int
    private var images: [UIImage?]
    private var zoomEnabled: Bool
    private let onSingleTap: (CGFloat, CGFloat) -> Void

    private let scrollView = UIScrollView()
    private let containerStack = UIStackView()
    private var imageViews: [UIImageView] = []
    private let spinner = UIActivityIndicatorView(style: .large)
    private var singleTapRecognizer: UITapGestureRecognizer?
    private var doubleTapRecognizer: UITapGestureRecognizer?

    init(
        slotIndex: Int,
        images: [UIImage?],
        zoomEnabled: Bool,
        onSingleTap: @escaping (CGFloat, CGFloat) -> Void
    ) {
        self.slotIndex = slotIndex
        self.images = images
        self.zoomEnabled = zoomEnabled
        self.onSingleTap = onSingleTap
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black

        scrollView.delegate = self
        scrollView.backgroundColor = .black
        scrollView.minimumZoomScale = 1.0
        scrollView.maximumZoomScale = zoomEnabled ? 4.0 : 1.0
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.bouncesZoom = true
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)

        containerStack.axis = .horizontal
        containerStack.alignment = .fill
        containerStack.distribution = .fillEqually
        containerStack.spacing = 2
        containerStack.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(containerStack)

        spinner.color = .white
        spinner.hidesWhenStopped = true
        spinner.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(spinner)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            containerStack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            containerStack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            containerStack.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            containerStack.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            containerStack.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor),
            containerStack.heightAnchor.constraint(equalTo: scrollView.frameLayoutGuide.heightAnchor),

            spinner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: view.centerYAnchor),
        ])

        let singleTap = UITapGestureRecognizer(target: self, action: #selector(handleSingleTap(_:)))
        singleTap.numberOfTapsRequired = 1
        scrollView.addGestureRecognizer(singleTap)
        self.singleTapRecognizer = singleTap

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        scrollView.addGestureRecognizer(doubleTap)
        self.doubleTapRecognizer = doubleTap

        if zoomEnabled {
            singleTap.require(toFail: doubleTap)
        }
        doubleTap.isEnabled = zoomEnabled

        applyImages()
    }

    func update(images: [UIImage?], zoomEnabled: Bool) {
        self.images = images
        if self.zoomEnabled != zoomEnabled {
            self.zoomEnabled = zoomEnabled
            scrollView.maximumZoomScale = zoomEnabled ? 4.0 : 1.0
            if !zoomEnabled && scrollView.zoomScale > 1.0 {
                scrollView.setZoomScale(1.0, animated: false)
            }
            doubleTapRecognizer?.isEnabled = zoomEnabled
        }
        if isViewLoaded {
            applyImages()
        }
    }

    private func applyImages() {
        let count = max(1, images.count)
        if imageViews.count != count {
            imageViews.forEach { $0.removeFromSuperview() }
            imageViews = (0..<count).map { _ in
                let iv = UIImageView()
                iv.contentMode = .scaleAspectFit
                iv.backgroundColor = .black
                iv.clipsToBounds = true
                containerStack.addArrangedSubview(iv)
                return iv
            }
        }
        var anyMissing = false
        for i in 0..<count {
            let img = i < images.count ? images[i] : nil
            imageViews[i].image = img
            if img == nil { anyMissing = true }
        }
        if anyMissing { spinner.startAnimating() } else { spinner.stopAnimating() }
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? {
        zoomEnabled ? containerStack : nil
    }

    @objc private func handleSingleTap(_ tap: UITapGestureRecognizer) {
        let loc = tap.location(in: view)
        onSingleTap(loc.x, view.bounds.width)
    }

    @objc private func handleDoubleTap(_ tap: UITapGestureRecognizer) {
        guard zoomEnabled else { return }
        if scrollView.zoomScale > 1.1 {
            scrollView.setZoomScale(1.0, animated: true)
        } else {
            let point = tap.location(in: containerStack)
            let zoomScale: CGFloat = 2.4
            let w = scrollView.bounds.width / zoomScale
            let h = scrollView.bounds.height / zoomScale
            let rect = CGRect(x: point.x - w / 2, y: point.y - h / 2, width: w, height: h)
            scrollView.zoom(to: rect, animated: true)
        }
    }
}
