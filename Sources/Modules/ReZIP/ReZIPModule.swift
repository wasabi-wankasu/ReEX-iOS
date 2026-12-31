// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import SwiftUI

// MARK: - Re:ZIP Module Bridge & Entry Point

@MainActor
final class ReZIPModuleBridge: ObservableObject {
    static let shared = ReZIPModuleBridge()

    private var _viewModel: ReaderViewModel?
    var viewModel: ReaderViewModel {
        if let existing = _viewModel { return existing }
        let created = ReaderViewModel()
        _viewModel = created
        preferredColorScheme = created.settings.theme.colorScheme
        return created
    }

    @Published var preferredColorScheme: ColorScheme? = .dark

    private init() {}

    var hasActiveSessionOrWork: Bool {
        guard let vm = _viewModel else { return false }
        return vm.isReaderPresented || vm.isBusy || vm.bgDownloadPendingCount > 0
    }

    func releaseMemory(force: Bool) {
        if force || !hasActiveSessionOrWork {
            _viewModel = nil
        }
    }

    func handleIncomingURL(_ url: URL) {
        viewModel.handleIncomingURL(url)
    }
}

struct ReZIPRootView: View {
    @ObservedObject private var vm = ReZIPModuleBridge.shared.viewModel
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack {
            if vm.isReaderPresented {
                ReaderView(vm: vm)
                    .transition(.asymmetric(
                        insertion: .scale(scale: 0.96).combined(with: .opacity),
                        removal: .opacity
                    ))
            } else {
                ReZIPHomeView(vm: vm)
                    .transition(.opacity)
            }

            // 処理中・ダウンロード進捗オーバーレイ
            if vm.isBusy {
                ZStack {
                    Color.black.opacity(0.65).ignoresSafeArea()
                    VStack(spacing: 14) {
                        if let progress = vm.busyProgress {
                            ProgressView(value: progress)
                                .progressViewStyle(.linear)
                                .tint(vm.settings.accentColor)
                                .frame(width: 220)
                        } else {
                            ProgressView()
                                .tint(vm.settings.accentColor)
                        }
                        Text(vm.busyMessage)
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.primary)
                            .multilineTextAlignment(.center)
                    }
                    .padding(22)
                    .background(.regularMaterial)
                    .clipShape(RoundedRectangle(cornerRadius: 18))
                    .padding(.horizontal, 32)
                }
                .transition(.opacity)
            }

            // 非ブロッキング・バックグラウンドダウンロード進捗ピル（閲覧中でも操作を妨げない）
            if let bgMsg = vm.bgDownloadMessage {
                VStack {
                    Spacer()
                    HStack(spacing: 10) {
                        ProgressView()
                            .controlSize(.small)
                            .tint(vm.settings.accentColor)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(bgMsg)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                            if let p = vm.bgDownloadProgress {
                                ProgressView(value: p)
                                    .progressViewStyle(.linear)
                                    .tint(vm.settings.accentColor)
                                    .frame(width: 140)
                            }
                        }
                        if vm.bgDownloadPendingCount > 1 {
                            Text("残り\(vm.bgDownloadPendingCount)")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.white.opacity(0.85))
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Color.black.opacity(0.82))
                    .clipShape(Capsule())
                    .shadow(color: .black.opacity(0.35), radius: 8, y: 4)
                    .padding(.bottom, 20)
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .allowsHitTesting(false)
            }

            // トースト通知
            if let toast = vm.toastMessage {
                VStack {
                    Text(toast)
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(Color.black.opacity(0.85))
                        .clipShape(Capsule())
                        .padding(.top, 12)
                    Spacer()
                }
                .transition(.move(edge: .top).combined(with: .opacity))
                .allowsHitTesting(false)
            }
        }
        .animation(.spring(response: 0.38, dampingFraction: 0.88), value: vm.isReaderPresented)
        .tint(vm.settings.accentColor)
        .onAppear {
            ReZIPModuleBridge.shared.preferredColorScheme = vm.settings.theme.colorScheme
        }
        .onChange(of: vm.settings.theme) { _, newTheme in
            ReZIPModuleBridge.shared.preferredColorScheme = newTheme.colorScheme
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .background {
                LockManager.shared.relockAll()
            }
        }
        .alert("エラー", isPresented: Binding(
            get: { vm.errorMessage != nil },
            set: { if !$0 { vm.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { vm.errorMessage = nil }
        } message: {
            Text(vm.errorMessage ?? "")
        }
        .sheet(item: Binding(
            get: { vm.shareFileURL.map { ReZIPIdentifiableURL(url: $0) } },
            set: { if $0 == nil { vm.shareFileURL = nil } }
        )) { item in
            ShareSheetView(activityItems: [item.url]) {
                StorageManager.shared.cleanupTempShareDir()
                vm.shareFileURL = nil
            }
        }
    }
}

private struct ReZIPIdentifiableURL: Identifiable {
    let id = UUID()
    let url: URL
}

// MARK: - ReEXIntegratedAppModule Conformance

@MainActor
struct ReZIPIntegratedModule: ReEXIntegratedAppModule {
    static let moduleID = "reex.module.rezip"

    let id: String = Self.moduleID
    let name: String = "Re:ZIP"
    let subtitle: String = "漫画リーダー"
    let iconName: String = "book.pages.fill"
    let accentHex: UInt32 = 0x0A84FF

    func makeRootView() -> AnyView {
        AnyView(ReZIPRootView())
    }
}
