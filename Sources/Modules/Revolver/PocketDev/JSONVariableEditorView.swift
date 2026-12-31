// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import SwiftUI

// MARK: - Strongly Typed JSON Value Tree

indirect enum JSONNode: Equatable {
    case object([String: JSONNode])
    case array([JSONNode])
    case string(String)
    case number(Double, isInt: Bool)
    case bool(Bool)
    case null

    static func parse(from text: String) -> JSONNode? {
        guard let data = text.data(using: .utf8),
              let raw = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else {
            return nil
        }
        return fromFoundation(raw)
    }

    /// Returns true only when `d` is finite and fits losslessly in `Int64` (strictly avoiding `Double(Int.max) == 2^63` overflow).
    static func isExactInt(_ d: Double) -> Bool {
        d.isFinite && Int64(exactly: d) != nil
    }

    /// Formats a JSON number without ever performing an unchecked `Int(Double)` cast.
    static func formatNumber(_ d: Double, preferInt: Bool = true) -> String {
        guard d.isFinite else { return "0" }
        if preferInt, let exact = Int64(exactly: d) {
            return "\(exact)"
        }
        return "\(d)"
    }

    static func fromFoundation(_ obj: Any) -> JSONNode {
        if obj is NSNull {
            return .null
        }
        if let num = obj as? NSNumber {
            if CFGetTypeID(num) == CFBooleanGetTypeID() {
                return .bool(num.boolValue)
            }
            let d = num.doubleValue
            let safe = d.isFinite ? d : 0
            return .number(safe, isInt: isExactInt(safe))
        }
        if let str = obj as? String {
            return .string(str)
        }
        if let dict = obj as? [String: Any] {
            var out: [String: JSONNode] = [:]
            for (k, v) in dict {
                out[k] = fromFoundation(v)
            }
            return .object(out)
        }
        if let arr = obj as? [Any] {
            return .array(arr.map { fromFoundation($0) })
        }
        return .string(String(describing: obj))
    }

    func toFoundation() -> Any {
        switch self {
        case .null:
            return NSNull()
        case .bool(let b):
            return NSNumber(value: b)
        case .number(let d, let isInt):
            guard d.isFinite else { return NSNumber(value: 0) }
            if isInt, let exact = Int64(exactly: d) {
                return NSNumber(value: exact)
            }
            return NSNumber(value: d)
        case .string(let s):
            return s
        case .object(let dict):
            var out: [String: Any] = [:]
            for (k, v) in dict { out[k] = v.toFoundation() }
            return out
        case .array(let arr):
            return arr.map { $0.toFoundation() }
        }
    }

    func toJSONString(pretty: Bool = false) -> String? {
        let obj = toFoundation()
        if JSONSerialization.isValidJSONObject(obj) {
            let opts: JSONSerialization.WritingOptions = pretty ? [.prettyPrinted, .sortedKeys] : []
            guard let data = try? JSONSerialization.data(withJSONObject: obj, options: opts) else { return nil }
            return String(data: data, encoding: .utf8)
        }
        switch self {
        case .string(let s): return s
        case .bool(let b): return b ? "true" : "false"
        case .number(let d, let isInt): return Self.formatNumber(d, preferInt: isInt)
        case .null: return "null"
        default: return nil
        }
    }

    var isContainer: Bool {
        switch self {
        case .object, .array: return true
        default: return false
        }
    }

    var typeBadge: String {
        switch self {
        case .object(let d): return "Object (\(d.count))"
        case .array(let a): return "Array [\(a.count)]"
        case .string: return "String"
        case .number(let d, let isInt): return (isInt && Self.isExactInt(d)) ? "Int" : "Float"
        case .bool: return "Bool"
        case .null: return "null"
        }
    }
}

enum JSONPathStep: Hashable {
    case key(String)
    case index(Int)

    var label: String {
        switch self {
        case .key(let k): return k
        case .index(let i): return "[\(i)]"
        }
    }
}

extension JSONNode {
    func node(at path: [JSONPathStep]) -> JSONNode? {
        guard let first = path.first else { return self }
        let rest = Array(path.dropFirst())
        switch (self, first) {
        case (.object(let dict), .key(let k)):
            return dict[k]?.node(at: rest)
        case (.array(let arr), .index(let idx)):
            guard idx >= 0, idx < arr.count else { return nil }
            return arr[idx].node(at: rest)
        default:
            return nil
        }
    }

    mutating func setNode(_ newNode: JSONNode, at path: [JSONPathStep]) {
        guard let first = path.first else {
            self = newNode
            return
        }
        let rest = Array(path.dropFirst())
        switch (self, first) {
        case (.object(var dict), .key(let k)):
            if rest.isEmpty {
                dict[k] = newNode
            } else if var child = dict[k] {
                child.setNode(newNode, at: rest)
                dict[k] = child
            }
            self = .object(dict)
        case (.array(var arr), .index(let idx)):
            guard idx >= 0, idx < arr.count else { return }
            if rest.isEmpty {
                arr[idx] = newNode
            } else {
                var child = arr[idx]
                child.setNode(newNode, at: rest)
                arr[idx] = child
            }
            self = .array(arr)
        default:
            break
        }
    }

    mutating func removeNode(at path: [JSONPathStep]) {
        guard let first = path.first else { return }
        let rest = Array(path.dropFirst())
        switch (self, first) {
        case (.object(var dict), .key(let k)):
            if rest.isEmpty {
                dict.removeValue(forKey: k)
            } else if var child = dict[k] {
                child.removeNode(at: rest)
                dict[k] = child
            }
            self = .object(dict)
        case (.array(var arr), .index(let idx)):
            guard idx >= 0, idx < arr.count else { return }
            if rest.isEmpty {
                arr.remove(at: idx)
            } else {
                var child = arr[idx]
                child.removeNode(at: rest)
                arr[idx] = child
            }
            self = .array(arr)
        default:
            break
        }
    }
}

// MARK: - Variable-by-Variable Editor Sheet

struct StructuredValueEditorSheet: View {
    let title: String
    let isKeyEditable: Bool
    let showReloadButton: Bool
    let onSave: (_ key: String, _ value: String, _ reloadAfter: Bool) -> Void

    @State private var keyText: String
    @State private var rawText: String
    @State private var rootNode: JSONNode?
    @State private var currentPath: [JSONPathStep] = []
    @State private var editMode: Int = 0 // 0: 変数ごと, 1: 生JSON
    @State private var searchQuery: String = ""
    @State private var isAddingField: Bool = false
    @State private var newFieldKey: String = ""
    @State private var newFieldType: Int = 0 // 0: Number, 1: String, 2: Bool
    @State private var newFieldValue: String = ""
    @State private var newFieldBool: Bool = true
    @State private var parseError: String?

    @Environment(\.dismiss) private var dismiss

    init(
        title: String,
        key: String,
        initialValue: String,
        isKeyEditable: Bool,
        showReloadButton: Bool = true,
        onSave: @escaping (_ key: String, _ value: String, _ reloadAfter: Bool) -> Void
    ) {
        self.title = title
        self.isKeyEditable = isKeyEditable
        self.showReloadButton = showReloadButton
        self.onSave = onSave
        _keyText = State(initialValue: key)
        _rawText = State(initialValue: initialValue)
        if let parsed = JSONNode.parse(from: initialValue), parsed.isContainer {
            _rootNode = State(initialValue: parsed)
            _editMode = State(initialValue: 0)
        } else {
            _rootNode = State(initialValue: nil)
            _editMode = State(initialValue: 0)
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if isKeyEditable {
                    HStack {
                        Text("キー:")
                            .font(.caption.bold())
                        TextField("key", text: $keyText)
                            .textFieldStyle(.roundedBorder)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled(true)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                }

                if rootNode != nil {
                    Picker("編集モード", selection: $editMode) {
                        Text("変数ごと").tag(0)
                        Text("生JSON").tag(1)
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .onChange(of: editMode) { newMode in
                        if newMode == 1 {
                            if let formatted = rootNode?.toJSONString(pretty: true) {
                                rawText = formatted
                            }
                            parseError = nil
                        } else {
                            if let parsed = JSONNode.parse(from: rawText), parsed.isContainer {
                                rootNode = parsed
                                currentPath = []
                                parseError = nil
                            } else {
                                parseError = "JSONの構文エラーがあるため変数モードに戻せません"
                                editMode = 1
                            }
                        }
                    }
                }

                if let err = parseError {
                    Text(err)
                        .font(.caption2)
                        .foregroundColor(.red)
                        .padding(.horizontal, 12)
                        .padding(.bottom, 4)
                }

                if editMode == 0, rootNode != nil {
                    structuredEditorBody
                } else {
                    plainOrRawEditorBody
                }

                if showReloadButton {
                    Divider()
                    Button {
                        commitAndDismiss(reload: true)
                    } label: {
                        Label("保存してページをリロード", systemImage: "arrow.clockwise.circle.fill")
                            .font(.subheadline.bold())
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                    }
                    .buttonStyle(.borderedProminent)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .disabled(keyText.isEmpty)
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("キャンセル") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存") {
                        commitAndDismiss(reload: false)
                    }
                    .disabled(keyText.isEmpty)
                }
            }
            .sheet(isPresented: $isAddingField) {
                addFieldModal
            }
        }
    }

    private var structuredEditorBody: some View {
        VStack(spacing: 6) {
            // Breadcrumb bar
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    Button("ルート") {
                        currentPath = []
                        searchQuery = ""
                    }
                    .font(.caption.bold())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(currentPath.isEmpty ? Color.blue : Color(.secondarySystemBackground))
                    .foregroundColor(currentPath.isEmpty ? .white : .primary)
                    .clipShape(Capsule())

                    ForEach(Array(currentPath.enumerated()), id: \.offset) { idx, step in
                        Image(systemName: "chevron.right")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                        Button(step.label) {
                            currentPath = Array(currentPath.prefix(idx + 1))
                            searchQuery = ""
                        }
                        .font(.caption.bold())
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(idx == currentPath.count - 1 ? Color.blue : Color(.secondarySystemBackground))
                        .foregroundColor(idx == currentPath.count - 1 ? .white : .primary)
                        .clipShape(Capsule())
                    }
                }
                .padding(.horizontal, 12)
            }
            .padding(.top, 4)

            HStack {
                TextField("変数名で絞り込み...", text: $searchQuery)
                    .textFieldStyle(.roundedBorder)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)

                if case .object = currentNode {
                    Button {
                        newFieldKey = ""
                        newFieldValue = ""
                        isAddingField = true
                    } label: {
                        Image(systemName: "plus.circle.fill")
                            .font(.title3)
                    }
                }
            }
            .padding(.horizontal, 12)

            List {
                switch currentNode {
                case .object(let dict):
                    let keys = dict.keys.sorted().filter {
                        searchQuery.isEmpty || $0.localizedCaseInsensitiveContains(searchQuery)
                    }
                    if keys.isEmpty {
                        Text("該当する変数がありません")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    } else {
                        ForEach(keys, id: \.self) { k in
                            if let val = dict[k] {
                                variableRow(label: k, step: .key(k), node: val)
                            }
                        }
                    }

                case .array(let arr):
                    let indices = Array(arr.indices).filter { idx in
                        searchQuery.isEmpty || "[\(idx)]".contains(searchQuery)
                    }
                    if indices.isEmpty {
                        Text("要素がありません")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    } else {
                        ForEach(indices, id: \.self) { idx in
                            variableRow(label: "[\(idx)]", step: .index(idx), node: arr[idx])
                        }
                    }

                default:
                    EmptyView()
                }
            }
            .listStyle(.plain)
        }
    }

    private var currentNode: JSONNode? {
        rootNode?.node(at: currentPath)
    }

    @ViewBuilder
    private func variableRow(label: String, step: JSONPathStep, node: JSONNode) -> some View {
        let fullPath = currentPath + [step]

        switch node {
        case .object, .array:
            Button {
                currentPath.append(step)
                searchQuery = ""
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(label)
                            .font(.subheadline.bold().monospaced())
                            .foregroundColor(.primary)
                        Text(node.typeBadge)
                            .font(.caption2)
                            .foregroundColor(.blue)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .padding(.vertical, 2)
            }
            .swipeActions {
                Button(role: .destructive) {
                    rootNode?.removeNode(at: fullPath)
                } label: {
                    Label("削除", systemImage: "trash")
                }
            }

        case .bool(let b):
            Toggle(isOn: Binding(
                get: { b },
                set: { newVal in rootNode?.setNode(.bool(newVal), at: fullPath) }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(label)
                        .font(.subheadline.bold().monospaced())
                    Text("Bool")
                        .font(.caption2)
                        .foregroundColor(.purple)
                }
            }
            .swipeActions {
                Button(role: .destructive) {
                    rootNode?.removeNode(at: fullPath)
                } label: {
                    Label("削除", systemImage: "trash")
                }
            }

        case .number(let d, let isInt):
            RevolverJSONNumberRowView(
                label: label,
                value: d,
                isInt: isInt
            ) { newVal, newIsInt in
                rootNode?.setNode(.number(newVal, isInt: newIsInt), at: fullPath)
            }
            .id(fullPath)
            .padding(.vertical, 4)
            .swipeActions {
                Button(role: .destructive) {
                    rootNode?.removeNode(at: fullPath)
                } label: {
                    Label("削除", systemImage: "trash")
                }
            }

        case .string(let s):
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(label)
                        .font(.subheadline.bold().monospaced())
                    Spacer()
                    Text("String")
                        .font(.caption2)
                        .foregroundColor(.green)
                }
                TextField("文字列", text: Binding(
                    get: { s },
                    set: { newStr in rootNode?.setNode(.string(newStr), at: fullPath) }
                ))
                .textFieldStyle(.roundedBorder)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(true)
                .font(.caption.monospaced())
            }
            .padding(.vertical, 4)
            .swipeActions {
                Button(role: .destructive) {
                    rootNode?.removeNode(at: fullPath)
                } label: {
                    Label("削除", systemImage: "trash")
                }
            }

        case .null:
            HStack {
                Text(label)
                    .font(.subheadline.bold().monospaced())
                Spacer()
                Text("null")
                    .font(.caption.monospaced())
                    .foregroundColor(.secondary)
            }
            .swipeActions {
                Button(role: .destructive) {
                    rootNode?.removeNode(at: fullPath)
                } label: {
                    Label("削除", systemImage: "trash")
                }
            }
        }
    }

    private var plainOrRawEditorBody: some View {
        VStack(alignment: .leading, spacing: 8) {
            if rootNode == nil {
                // Single primitive value helper
                if let num = Double(rawText.trimmingCharacters(in: .whitespacesAndNewlines)), num.isFinite {
                    HStack(spacing: 8) {
                        Button("+100") {
                            let next = num + 100
                            if next.isFinite { rawText = formatNum(next) }
                        }
                        .buttonStyle(.bordered).controlSize(.small)
                        Button("+1000") {
                            let next = num + 1000
                            if next.isFinite { rawText = formatNum(next) }
                        }
                        .buttonStyle(.bordered).controlSize(.small)
                        Button("999999") { rawText = "999999" }
                            .buttonStyle(.bordered).controlSize(.small)
                        Button("0") { rawText = "0" }
                            .buttonStyle(.bordered).controlSize(.small)
                    }
                    .padding(.horizontal, 12)
                    .padding(.top, 8)
                } else if rawText == "true" || rawText == "false" {
                    Toggle("値 (Boolean)", isOn: Binding(
                        get: { rawText == "true" },
                        set: { rawText = $0 ? "true" : "false" }
                    ))
                    .padding(.horizontal, 12)
                    .padding(.top, 8)
                }
            }

            TextEditor(text: $rawText)
                .font(.caption.monospaced())
                .padding(8)
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.25)))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
        }
    }

    private var addFieldModal: some View {
        NavigationStack {
            Form {
                Section("変数名") {
                    TextField("例: coins", text: $newFieldKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                }
                Section("型") {
                    Picker("型", selection: $newFieldType) {
                        Text("数値").tag(0)
                        Text("文字列").tag(1)
                        Text("真偽値").tag(2)
                    }
                    .pickerStyle(.segmented)
                }
                Section("初期値") {
                    if newFieldType == 2 {
                        Toggle("値", isOn: $newFieldBool)
                    } else {
                        TextField(newFieldType == 0 ? "例: 9999" : "例: unlocked", text: $newFieldValue)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled(true)
                    }
                }
            }
            .navigationTitle("変数を追加")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("キャンセル") { isAddingField = false } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("追加") {
                        let node: JSONNode
                        if newFieldType == 0 {
                            let trimmed = newFieldValue.trimmingCharacters(in: .whitespacesAndNewlines)
                            if let parsed = Double(trimmed), parsed.isFinite {
                                node = .number(parsed, isInt: !trimmed.contains(".") && JSONNode.isExactInt(parsed))
                            } else if let parsed = Double(trimmed), parsed.isInfinite {
                                let clamped = parsed > 0 ? Double.greatestFiniteMagnitude : -Double.greatestFiniteMagnitude
                                node = .number(clamped, isInt: false)
                            } else {
                                node = .number(0, isInt: true)
                            }
                        } else if newFieldType == 2 {
                            node = .bool(newFieldBool)
                        } else {
                            node = .string(newFieldValue)
                        }
                        rootNode?.setNode(node, at: currentPath + [.key(newFieldKey)])
                        isAddingField = false
                    }
                    .disabled(newFieldKey.isEmpty)
                }
            }
        }
    }

    private func formatNum(_ d: Double) -> String {
        JSONNode.formatNumber(d, preferInt: true)
    }

    private func commitAndDismiss(reload: Bool) {
        let finalValue: String
        if editMode == 0, let node = rootNode, let serialized = node.toJSONString(pretty: false) {
            finalValue = serialized
        } else {
            finalValue = rawText
        }
        onSave(keyText, finalValue, reload)
        dismiss()
    }
}

// MARK: - Crash-Safe Numeric Row Editor (Supports Large Digits & Scientific Notation)

private struct RevolverJSONNumberRowView: View {
    let label: String
    let value: Double
    let isInt: Bool
    let onCommit: (_ value: Double, _ isInt: Bool) -> Void

    @State private var text: String
    @State private var validationHint: String?

    init(
        label: String,
        value: Double,
        isInt: Bool,
        onCommit: @escaping (_ value: Double, _ isInt: Bool) -> Void
    ) {
        self.label = label
        self.value = value
        self.isInt = isInt
        self.onCommit = onCommit
        _text = State(initialValue: JSONNode.formatNumber(value, preferInt: isInt))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(label)
                    .font(.subheadline.bold().monospaced())
                Spacer()
                Text((isInt && JSONNode.isExactInt(value)) ? "Int" : "Float")
                    .font(.caption2)
                    .foregroundColor(.orange)
            }

            TextField("数値", text: $text)
                .keyboardType(.numbersAndPunctuation)
                .textFieldStyle(.roundedBorder)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(true)
                .font(.subheadline.monospaced())
                .onChange(of: text) { _, newText in
                    handleTextChange(newText)
                }
                .onChange(of: value) { _, newValue in
                    // Sync external updates (e.g. quick buttons or switching modes) without fighting user typing
                    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if let currentParsed = Double(trimmed), currentParsed.isFinite, currentParsed == newValue {
                        return
                    }
                    text = JSONNode.formatNumber(newValue, preferInt: isInt)
                    validationHint = nil
                }

            if let hint = validationHint {
                Text(hint)
                    .font(.caption2)
                    .foregroundColor(.orange)
            }

            HStack(spacing: 6) {
                Button("+100") { applyDelta(100) }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                Button("+1000") { applyDelta(1000) }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                Button("999999") {
                    setPreset(999999, isInt: true)
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                Button("0") {
                    setPreset(0, isInt: true)
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }
        }
    }

    private func handleTextChange(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "-" || trimmed == "." || trimmed == "-." {
            validationHint = nil
            return
        }
        guard let parsed = Double(trimmed) else {
            validationHint = "数値形式で入力してください"
            return
        }
        guard parsed.isFinite else {
            validationHint = "上限 (1e308) を超えているため前の有効値を保持します"
            return
        }
        let whole = !trimmed.contains(".") && JSONNode.isExactInt(parsed)
        if abs(parsed) > 9_007_199_254_740_991 {
            validationHint = "大きい桁のため浮動小数点 (JS Number) として保存されます"
        } else {
            validationHint = nil
        }
        onCommit(parsed, whole)
    }

    private func applyDelta(_ delta: Double) {
        let next = value + delta
        guard next.isFinite else {
            validationHint = "上限 (1e308) を超えるため加算できません"
            return
        }
        let whole = isInt && JSONNode.isExactInt(next)
        validationHint = nil
        text = JSONNode.formatNumber(next, preferInt: whole)
        onCommit(next, whole)
    }

    private func setPreset(_ preset: Double, isInt: Bool) {
        validationHint = nil
        text = JSONNode.formatNumber(preset, preferInt: isInt)
        onCommit(preset, isInt)
    }
}
