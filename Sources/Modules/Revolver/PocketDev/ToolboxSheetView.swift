// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import SwiftUI

struct ToolboxSheetView: View {
    @ObservedObject var vm: BrowserViewModel
    @Binding var isPresented: Bool
    @State var selectedTab: ToolboxTab = .storage
    var onOpenAPIWatcher: (() -> Void)? = nil

    var body: some View {
        ZStack {
            Color.black.opacity(0.38)
                .ignoresSafeArea()
                .onTapGesture { isPresented = false }

            VStack(spacing: 0) {
                // Custom Header (Non-Apple NavigationStack)
                HStack(spacing: 8) {
                    Text("Re:volver ツール")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundColor(.white)

                    Spacer()

                    if vm.debugToolsEnabled {
                        Button {
                            vm.toggleAutoClicker()
                        } label: {
                            Image(systemName: vm.isClickerRunning ? "hand.tap.fill" : "hand.tap")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundColor(vm.isClickerRunning ? .red : .white.opacity(0.85))
                                .frame(width: 28, height: 28)
                                .background(Color.white.opacity(0.1))
                                .clipShape(Circle())
                        }
                        .buttonStyle(.plain)

                        Button {
                            vm.toggleEruda()
                            isPresented = false
                        } label: {
                            Image(systemName: "wrench.and.screwdriver")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(.white.opacity(0.85))
                                .frame(width: 28, height: 28)
                                .background(Color.white.opacity(0.1))
                                .clipShape(Circle())
                        }
                        .buttonStyle(.plain)
                    }

                    Button {
                        isPresented = false
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundColor(.white.opacity(0.75))
                            .frame(width: 28, height: 28)
                            .background(Color.white.opacity(0.1))
                            .clipShape(Circle())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)

                // Tool ON/OFF Toggle Strip + Direct Launchers for Independent Panels
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        toolToggleChip(
                            title: "API監視",
                            icon: "waveform.path.ecg",
                            color: vm.drbcManager.config.mode == .rules ? .green : .orange,
                            isOn: Binding(
                                get: { vm.apiWatcherEnabled },
                                set: { vm.setToolEnabled(.apiWatcher, enabled: $0) }
                            ),
                            onOpen: onOpenAPIWatcher
                        )
                        toolToggleChip(
                            title: "デバッグ",
                            icon: "wrench.and.screwdriver",
                            color: .purple,
                            isOn: Binding(
                                get: { vm.debugToolsEnabled },
                                set: { vm.setToolEnabled(.debugTools, enabled: $0) }
                            )
                        )
                        toolToggleChip(
                            title: "Script",
                            icon: "terminal",
                            color: .teal,
                            isOn: Binding(
                                get: { vm.userscriptsEnabled },
                                set: { vm.setToolEnabled(.userscripts, enabled: $0) }
                            )
                        )
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
                }

                Rectangle().fill(Color.white.opacity(0.12)).frame(height: 1)

                // PocketDev Sub-Tabs
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(ToolboxTab.allCases) { tab in
                            Button {
                                selectedTab = tab
                            } label: {
                                Label(tab.rawValue, systemImage: tab.icon)
                                    .font(.system(size: 11, weight: .bold))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(selectedTab == tab ? Color.blue : Color.white.opacity(0.08))
                                    .foregroundColor(selectedTab == tab ? .white : .white.opacity(0.75))
                                    .clipShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                }

                Rectangle().fill(Color.white.opacity(0.12)).frame(height: 1)

                Group {
                    switch selectedTab {
                    case .storage:
                        StorageToolsView(vm: vm)
                    case .cookieIDB:
                        CookieAndIDBView(vm: vm)
                    case .scanner:
                        ScannerAndConsoleView(vm: vm)
                    case .jsPatch:
                        JSPatchView(vm: vm, dismissSheet: { isPresented = false })
                    case .modes:
                        ModesView(vm: vm, dismissSheet: { isPresented = false })
                    case .scriptsNet:
                        ScriptsAndNetworkView(vm: vm)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxWidth: 460)
            .frame(maxHeight: 560)
            .background(Color(red: 0.08, green: 0.09, blue: 0.12))
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(Color.white.opacity(0.14), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.55), radius: 18, y: 8)
            .padding(.horizontal, 12)
            .padding(.vertical, 16)
            .preferredColorScheme(.dark)
        }
    }

    private func toolToggleChip(
        title: String,
        icon: String,
        color: Color,
        isOn: Binding<Bool>,
        onOpen: (() -> Void)? = nil
    ) -> some View {
        HStack(spacing: 4) {
            Button {
                isOn.wrappedValue.toggle()
            } label: {
                HStack(spacing: 4) {
                    Circle()
                        .fill(isOn.wrappedValue ? color : Color.gray.opacity(0.45))
                        .frame(width: 7, height: 7)
                    Image(systemName: icon)
                        .font(.system(size: 10, weight: .semibold))
                    Text(title)
                        .font(.system(size: 11, weight: .bold))
                }
            }
            .buttonStyle(.plain)

            if let onOpen {
                Button {
                    isPresented = false
                    onOpen()
                } label: {
                    Image(systemName: "arrow.up.right.square")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(color)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(isOn.wrappedValue ? color.opacity(0.18) : Color.white.opacity(0.07))
        .foregroundColor(isOn.wrappedValue ? color : .white.opacity(0.55))
        .overlay(
            Capsule()
                .stroke(isOn.wrappedValue ? color.opacity(0.55) : Color.white.opacity(0.12), lineWidth: 1)
        )
        .clipShape(Capsule())
    }
}
