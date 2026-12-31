// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import SwiftUI

struct CookieAndIDBView: View {
    @ObservedObject var vm: BrowserViewModel
    @State private var subTab = 0 // 0: Cookies, 1: IndexedDB

    // Cookie states
    @State private var editingCookie: CookieItem?
    @State private var isAddingCookie = false

    // IDB states
    @State private var selectedDB: String = ""
    @State private var selectedStore: String = ""
    @State private var editingIDBRecord: IDBRecordItem?

    var body: some View {
        VStack(spacing: 8) {
            Picker("ストレージ", selection: $subTab) {
                Text("Cookie (\(vm.cookies.count))").tag(0)
                Text("IndexedDB (\(vm.idbDatabases.count))").tag(1)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 12)
            .padding(.top, 8)

            if subTab == 0 {
                cookiesSection
            } else {
                idbSection
            }
        }
        .onAppear {
            vm.refreshCookies()
            vm.refreshIDBDatabases()
        }
        .sheet(item: $editingCookie) { item in
            CookieEditModal(item: item) { updated in
                vm.saveCookie(updated)
            }
        }
        .sheet(isPresented: $isAddingCookie) {
            CookieEditModal(
                item: CookieItem(
                    name: "",
                    value: "",
                    domain: vm.currentURL?.host ?? "",
                    path: "/",
                    isSecure: true,
                    isHTTPOnly: false,
                    expiresDate: Date().addingTimeInterval(86400 * 30)
                )
            ) { created in
                vm.saveCookie(created)
            }
        }
        .sheet(item: $editingIDBRecord) { rec in
            StructuredValueEditorSheet(
                title: "IDB: \(rec.id)",
                key: rec.keyJSON,
                initialValue: rec.valueJSON,
                isKeyEditable: false,
                showReloadButton: false
            ) { _, updatedJSON, _ in
                vm.updateIDBRecord(dbName: selectedDB, storeName: selectedStore, keyJSON: rec.keyJSON, valueJSON: updatedJSON)
            }
        }
    }

    private var cookiesSection: some View {
        VStack(spacing: 6) {
            HStack {
                Text("WKHTTPCookieStore (HttpOnly含む)")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Spacer()
                Button { vm.refreshCookies() } label: { Image(systemName: "arrow.clockwise") }
                Button { isAddingCookie = true } label: { Image(systemName: "plus.circle.fill") }
            }
            .padding(.horizontal, 12)

            List {
                if vm.cookies.isEmpty {
                    Text("Cookieがありません")
                        .font(.caption)
                        .foregroundColor(.secondary)
                } else {
                    ForEach(vm.cookies) { cookie in
                        Button {
                            editingCookie = cookie
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack {
                                    Text(cookie.name)
                                        .font(.caption.bold())
                                        .foregroundColor(.primary)
                                    if cookie.isHTTPOnly {
                                        Text("HttpOnly")
                                            .font(.system(size: 9, weight: .bold))
                                            .padding(.horizontal, 4)
                                            .padding(.vertical, 1)
                                            .background(Color.orange.opacity(0.2))
                                            .clipShape(Capsule())
                                    }
                                    Spacer()
                                    Text(cookie.domain)
                                        .font(.caption2)
                                        .foregroundColor(.secondary)
                                }
                                Text(cookie.value)
                                    .font(.caption2.monospaced())
                                    .foregroundColor(.secondary)
                                    .lineLimit(2)
                            }
                        }
                        .swipeActions {
                            Button(role: .destructive) {
                                vm.deleteCookie(cookie)
                            } label: {
                                Label("削除", systemImage: "trash")
                            }
                        }
                    }
                }
            }
            .listStyle(.plain)
        }
    }

    private var idbSection: some View {
        VStack(spacing: 6) {
            HStack {
                Text("IndexedDB エクスプローラー")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Spacer()
                Button("DB再読込") { vm.refreshIDBDatabases() }
                    .font(.caption)
            }
            .padding(.horizontal, 12)

            if vm.idbDatabases.isEmpty {
                Spacer()
                Text("このページにIndexedDBが見つかりません")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Spacer()
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(vm.idbDatabases) { db in
                            ForEach(db.stores, id: \.self) { store in
                                let active = (selectedDB == db.name && selectedStore == store)
                                Button("\(db.name) / \(store)") {
                                    selectedDB = db.name
                                    selectedStore = store
                                    vm.loadIDBRecords(dbName: db.name, storeName: store)
                                }
                                .font(.caption2.bold())
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(active ? Color.blue : Color(.secondarySystemBackground))
                                .foregroundColor(active ? .white : .primary)
                                .clipShape(Capsule())
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                }

                List {
                    if vm.idbRecords.isEmpty {
                        Text("上のストアを選択するとレコードが表示されます")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    } else {
                        ForEach(vm.idbRecords) { rec in
                            Button {
                                editingIDBRecord = rec
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("Key: \(rec.keyJSON)")
                                        .font(.caption.bold())
                                        .foregroundColor(.primary)
                                    Text(rec.valueJSON)
                                        .font(.caption2.monospaced())
                                        .foregroundColor(.secondary)
                                        .lineLimit(3)
                                }
                            }
                            .swipeActions {
                                Button(role: .destructive) {
                                    vm.deleteIDBRecord(dbName: selectedDB, storeName: selectedStore, keyJSON: rec.keyJSON)
                                } label: {
                                    Label("削除", systemImage: "trash")
                                }
                            }
                        }
                    }
                }
                .listStyle(.plain)
            }
        }
    }
}

private struct CookieEditModal: View {
    @State var item: CookieItem
    let onSave: (CookieItem) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("基本情報") {
                    TextField("Name", text: $item.name)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                    TextField("Domain", text: $item.domain)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                    TextField("Path", text: $item.path)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                    Toggle("Secure", isOn: $item.isSecure)
                }
                Section("Value") {
                    TextEditor(text: $item.value)
                        .font(.caption.monospaced())
                        .frame(minHeight: 120)
                }
            }
            .navigationTitle(item.name.isEmpty ? "新規Cookie" : item.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("キャンセル") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存") {
                        onSave(item)
                        dismiss()
                    }
                    .disabled(item.name.isEmpty)
                }
            }
        }
    }
}
