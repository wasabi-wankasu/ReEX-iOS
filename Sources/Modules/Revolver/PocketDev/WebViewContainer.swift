// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import SwiftUI
import UIKit
import WebKit

struct WebViewContainer: UIViewRepresentable {
    let webView: WKWebView
    var isAttached: Bool = true

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> UIView {
        let container = UIView()
        container.backgroundColor = .systemBackground
        if isAttached {
            embed(webView, in: container, coordinator: context.coordinator)
        }
        return container
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        if isAttached {
            if uiView.subviews.first !== webView {
                uiView.subviews.forEach { $0.removeFromSuperview() }
                embed(webView, in: uiView, coordinator: context.coordinator)
            }
            // 読み込み完了時に Pull-to-Refresh インジケータを自然に終了
            if !webView.isLoading, let rc = webView.scrollView.refreshControl, rc.isRefreshing {
                rc.endRefreshing()
            }
        } else if !uiView.subviews.isEmpty {
            // 非アクティブ時は UIWindow から切り離して WebKit の GPU / JS プロセスを省電力休止
            uiView.subviews.forEach { $0.removeFromSuperview() }
        }
    }

    private func embed(_ wv: WKWebView, in container: UIView, coordinator: Coordinator) {
        wv.translatesAutoresizingMaskIntoConstraints = false
        wv.isOpaque = false
        wv.backgroundColor = .systemBackground
        wv.scrollView.backgroundColor = .systemBackground
        wv.scrollView.contentInsetAdjustmentBehavior = .automatic
        wv.allowsLinkPreview = true

        // Safari 風の引っ張って更新（Pull-to-Refresh）を未設定なら付与
        if wv.scrollView.refreshControl == nil {
            let rc = UIRefreshControl()
            rc.addTarget(coordinator, action: #selector(Coordinator.handleRefresh(_:)), for: .valueChanged)
            wv.scrollView.refreshControl = rc
        }
        coordinator.webView = wv

        container.addSubview(wv)
        NSLayoutConstraint.activate([
            wv.topAnchor.constraint(equalTo: container.topAnchor),
            wv.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            wv.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            wv.trailingAnchor.constraint(equalTo: container.trailingAnchor)
        ])
    }

    final class Coordinator: NSObject {
        weak var webView: WKWebView?

        @objc func handleRefresh(_ sender: UIRefreshControl) {
            webView?.reload()
            // 読み込みが極めて速い／失敗した場合でもスピナーが残り続けないよう安全に終了
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak sender, weak webView] in
                guard let sender = sender else { return }
                if webView?.isLoading != true && sender.isRefreshing {
                    sender.endRefreshing()
                }
            }
        }
    }
}
