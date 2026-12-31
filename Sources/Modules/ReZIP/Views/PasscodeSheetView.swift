// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import SwiftUI

enum PasscodeMode {
    case setup
    case verify(targetURL: URL)
}

struct PasscodeSheetView: View {
    let mode: PasscodeMode
    let accent: Color
    var onSuccess: () -> Void

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var lockManager = LockManager.shared

    @State private var input: String = ""
    @State private var firstEntry: String = ""
    @State private var isConfirmStep: Bool = false
    @State private var errorMsg: String? = nil

    private let maxDigits = 4

    var body: some View {
        NavigationStack {
            VStack(spacing: 24) {
                Spacer(minLength: 10)

                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 44))
                    .foregroundStyle(accent)

                VStack(spacing: 6) {
                    Text(titleText)
                        .font(.title3.weight(.bold))
                    if let errorMsg {
                        Text(errorMsg)
                            .font(.caption)
                            .foregroundStyle(.red)
                    } else {
                        Text(subtitleText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                HStack(spacing: 16) {
                    ForEach(0..<maxDigits, id: \.self) { i in
                        Circle()
                            .fill(i < input.count ? accent : Color.secondary.opacity(0.25))
                            .frame(width: 15, height: 15)
                            .animation(.easeOut(duration: 0.12), value: input.count)
                    }
                }
                .padding(.vertical, 6)

                // テンキー
                VStack(spacing: 12) {
                    ForEach([[1, 2, 3], [4, 5, 6], [7, 8, 9]], id: \.self) { row in
                        HStack(spacing: 20) {
                            ForEach(row, id: \.self) { num in
                                numButton("\(num)") { appendDigit("\(num)") }
                            }
                        }
                    }
                    HStack(spacing: 20) {
                        if case .verify = mode, lockManager.useBiometrics {
                            Button {
                                Task { await tryBiometrics() }
                            } label: {
                                Image(systemName: "faceid")
                                    .font(.title2)
                                    .frame(width: 68, height: 68)
                                    .background(Color.secondary.opacity(0.14))
                                    .clipShape(Circle())
                            }
                        } else {
                            Color.clear.frame(width: 68, height: 68)
                        }

                        numButton("0") { appendDigit("0") }

                        Button {
                            if !input.isEmpty { input.removeLast() }
                        } label: {
                            Image(systemName: "delete.left")
                                .font(.title3)
                                .frame(width: 68, height: 68)
                                .background(Color.secondary.opacity(0.14))
                                .clipShape(Circle())
                        }
                    }
                }

                Spacer()
            }
            .padding(.horizontal, 24)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("キャンセル") { dismiss() }
                }
            }
            .task {
                if case .verify = mode, lockManager.useBiometrics {
                    await tryBiometrics()
                }
            }
        }
        .presentationDetents([.large])
    }

    private var titleText: String {
        switch mode {
        case .setup:
            return isConfirmStep ? "パスコードを再入力" : "パスコードを設定"
        case .verify:
            return "ロックフォルダを解除"
        }
    }

    private var subtitleText: String {
        switch mode {
        case .setup:
            return isConfirmStep ? "確認のためもう一度 4 桁を入力してください" : "ロックフォルダ用の 4 桁パスコードを決めてください"
        case .verify:
            return "4 桁のパスコードまたは生体認証で解除します"
        }
    }

    private func numButton(_ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.title2.weight(.semibold).monospacedDigit())
                .frame(width: 68, height: 68)
                .background(Color.secondary.opacity(0.15))
                .foregroundStyle(.primary)
                .clipShape(Circle())
        }
    }

    private func appendDigit(_ d: String) {
        guard input.count < maxDigits else { return }
        errorMsg = nil
        input += d
        if input.count == maxDigits {
            handleComplete()
        }
    }

    private func handleComplete() {
        switch mode {
        case .setup:
            if !isConfirmStep {
                firstEntry = input
                input = ""
                isConfirmStep = true
            } else if input == firstEntry {
                lockManager.setPasscode(input)
                dismiss()
                onSuccess()
            } else {
                errorMsg = "一致しませんでした。最初からやり直してください。"
                firstEntry = ""
                input = ""
                isConfirmStep = false
            }

        case .verify(let targetURL):
            if lockManager.verifyPasscode(input) {
                lockManager.markUnlocked(targetURL)
                dismiss()
                onSuccess()
            } else {
                errorMsg = "パスコードが違います"
                input = ""
            }
        }
    }

    private func tryBiometrics() async {
        guard case .verify(let targetURL) = mode else { return }
        if await lockManager.authenticateBiometrics() {
            lockManager.markUnlocked(targetURL)
            dismiss()
            onSuccess()
        }
    }
}
