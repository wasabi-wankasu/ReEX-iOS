// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import SwiftUI

struct TabsSheetView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var vm: BrowserViewModel

    private let columns = [
        GridItem(.adaptive(minimum: 155), spacing: 12)
    ]

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(vm.tabs) { tab in
                        TabCardView(
                            tab: tab,
                            isActive: tab.id == vm.activeTabID,
                            onSelect: {
                                vm.selectTab(tab.id)
                                dismiss()
                            },
                            onClose: {
                                vm.closeTab(tab.id)
                            }
                        )
                    }
                }
                .padding(14)
            }
            .navigationTitle("タブ (\(vm.tabs.count))")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(role: .destructive) {
                        vm.closeAllTabs()
                    } label: {
                        Text("すべて閉じる")
                            .font(.subheadline)
                    }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        vm.openNewTab(url: URL(string: "https://www.google.com")!, switchTo: true)
                        dismiss()
                    } label: {
                        Image(systemName: "plus")
                            .fontWeight(.bold)
                    }
                    Button("完了") {
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
    }
}

private struct TabCardView: View {
    @ObservedObject var tab: BrowserTab
    let isActive: Bool
    let onSelect: () -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: tab.url?.scheme == "https" ? "lock.fill" : "globe")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                Text(tab.displayTitle)
                    .font(.caption.bold())
                    .lineLimit(1)
                    .foregroundColor(.primary)
                Spacer()
                Button(action: onClose) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
            }

            Divider()

            VStack(alignment: .leading, spacing: 4) {
                Text(tab.url?.host ?? "about:blank")
                    .font(.caption2.weight(.medium))
                    .foregroundColor(.blue)
                    .lineLimit(1)
                Text(tab.url?.absoluteString ?? "")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .lineLimit(2)
            }

            Spacer(minLength: 8)

            HStack {
                if tab.isLoading {
                    ProgressView()
                        .scaleEffect(0.7)
                }
                Spacer()
                if isActive {
                    Text("表示中")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.blue)
                        .clipShape(Capsule())
                }
            }
        }
        .padding(10)
        .frame(minHeight: 118, alignment: .topLeading)
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(isActive ? Color.blue : Color(.separator), lineWidth: isActive ? 2.5 : 0.5)
        )
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
    }
}
