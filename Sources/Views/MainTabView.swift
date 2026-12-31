// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import SwiftUI

struct MainTabView: View {
    @EnvironmentObject private var player: PlayerManager
    @EnvironmentObject private var downloadManager: DownloadManager
    @EnvironmentObject private var router: AppRouter
    @EnvironmentObject private var preferences: AppPreferences

    var body: some View {
        ZStack(alignment: .bottom) {
            ReEXTheme.background
                .ignoresSafeArea()

            TabView(selection: $router.selectedTab) {
                HomeView()
                    .tabItem { Label("ホーム", systemImage: "house.fill") }
                    .tag(AppRouter.Tab.home)

                LocalSearchView()
                    .tabItem { Label("検索", systemImage: "magnifyingglass") }
                    .tag(AppRouter.Tab.search)

                LibraryView()
                    .tabItem { Label("ライブラリ", systemImage: "square.stack.fill") }
                    .tag(AppRouter.Tab.library)
            }
            .tint(ReEXTheme.accent)

            if player.hasActivePlayback {
                MiniPlayerBar()
                    .padding(.horizontal, 10)
                    .padding(.bottom, 54)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            ReEXToastOverlay()
        }
        .animation(.spring(response: 0.30, dampingFraction: 0.85), value: player.hasActivePlayback)
        .onChange(of: router.showFullPlayer) { _, isPresented in
            player.isFullPlayerPresented = isPresented
        }
        .fullScreenCover(isPresented: $router.showFullPlayer) {
            FullPlayerView()
                .environmentObject(player)
                .environmentObject(downloadManager)
                .environmentObject(router)
                .environmentObject(preferences)
        }
        .sheet(isPresented: $router.showDownloadSheet) {
            DownloadView()
                .environmentObject(downloadManager)
                .environmentObject(router)
                .environmentObject(preferences)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $router.showStatsSheet) {
            StatsView()
                .environmentObject(player)
                .environmentObject(router)
        }
        .sheet(isPresented: $router.showSettingsSheet) {
            SettingsView()
                .environmentObject(preferences)
                .environmentObject(router)
                .environmentObject(player)
        }
        .sheet(isPresented: $router.showBrowserSheet) {
            CookieBrowserView()
        }
    }
}
