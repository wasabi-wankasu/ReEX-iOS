// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import SwiftUI

struct ModesView: View {
    @ObservedObject var vm: BrowserViewModel
    let dismissSheet: () -> Void

    var body: some View {
        Form {
            // MARK: - Advanced Random Control
            Section("乱数コントロール (Math.random / crypto)") {
                Picker("乱数モード", selection: $vm.randomMode) {
                    ForEach(RandomMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .onChange(of: vm.randomMode) { _ in vm.applyRandomMode() }

                switch vm.randomMode {
                case .normal:
                    Text("通常の乱数を返します")
                        .font(.caption2)
                        .foregroundColor(.secondary)

                case .fixed:
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("固定値 (0〜0.999999)")
                                .font(.caption)
                            Spacer()
                            TextField("0.001", text: $vm.fixedRandomText)
                                .keyboardType(.decimalPad)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 110)
                                .font(.caption.monospaced())
                                .onChange(of: vm.fixedRandomText) { _ in vm.applyRandomMode() }
                        }
                        Slider(value: $vm.fixedRandomValue, in: 0.0...0.9999, step: 0.001)
                            .onChange(of: vm.fixedRandomValue) { val in
                                vm.fixedRandomText = String(format: "%.4f", val)
                                vm.applyRandomMode()
                            }
                        HStack(spacing: 6) {
                            ForEach(["0.00001", "0.001", "0.01", "0.5", "0.9999"], id: \.self) { preset in
                                Button(preset) {
                                    vm.fixedRandomText = preset
                                    vm.fixedRandomValue = Double(preset) ?? 0
                                    vm.applyRandomMode()
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                            }
                        }
                    }

                case .range:
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("最小値 (Min)")
                            Spacer()
                            Text(String(format: "%.4f", vm.randomMinValue))
                                .font(.caption.monospaced())
                        }
                        Slider(value: $vm.randomMinValue, in: 0.0...0.999, step: 0.005)
                            .onChange(of: vm.randomMinValue) { _ in vm.applyRandomMode() }

                        HStack {
                            Text("最大値 (Max)")
                            Spacer()
                            Text(String(format: "%.4f", vm.randomMaxValue))
                                .font(.caption.monospaced())
                        }
                        Slider(value: $vm.randomMaxValue, in: 0.001...0.9999, step: 0.005)
                            .onChange(of: vm.randomMaxValue) { _ in vm.applyRandomMode() }

                        HStack(spacing: 6) {
                            Button("超レア帯 (0〜0.01)") {
                                vm.randomMinValue = 0.0
                                vm.randomMaxValue = 0.01
                                vm.applyRandomMode()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)

                            Button("高レア帯 (0〜0.05)") {
                                vm.randomMinValue = 0.0
                                vm.randomMaxValue = 0.05
                                vm.applyRandomMode()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }
                    }

                case .bias:
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("偏り指数 (r^p)")
                            Spacer()
                            Text(String(format: "p = %.2f", vm.randomBiasPower))
                                .font(.caption.bold().monospaced())
                                .foregroundColor(.orange)
                        }
                        Slider(value: $vm.randomBiasPower, in: 0.2...10.0, step: 0.2)
                            .onChange(of: vm.randomBiasPower) { _ in vm.applyRandomMode() }
                        Text("p > 1 で 0 寄り（低確率が出やすい）、p < 1 で 1 寄りになります")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }

                case .sequence:
                    VStack(alignment: .leading, spacing: 6) {
                        Text("カンマ区切りで返す順番を指定 (ループ実行)")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                        TextField("0.0001, 0.01, 0.5, 0.999", text: $vm.randomSequenceText)
                            .textFieldStyle(.roundedBorder)
                            .font(.caption.monospaced())
                            .onChange(of: vm.randomSequenceText) { _ in vm.applyRandomMode() }
                    }
                }

                Toggle("crypto.getRandomValues もフック", isOn: $vm.hookCryptoRandom)
                    .onChange(of: vm.hookCryptoRandom) { _ in vm.applyRandomMode() }

                Toggle("乱数呼び出しログを記録 (\(vm.randomLogs.count))", isOn: $vm.randomLogEnabled)
                    .onChange(of: vm.randomLogEnabled) { _ in vm.applyRandomMode() }

                if vm.randomLogEnabled && !vm.randomLogs.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("直近の返却値")
                                .font(.caption2.bold())
                                .foregroundColor(.secondary)
                            Spacer()
                            Button("リセット") { vm.resetRandomCounter() }
                                .font(.caption2)
                        }
                        ForEach(vm.randomLogs.prefix(6)) { log in
                            HStack {
                                Text("#\(log.index) [\(log.api)]")
                                    .font(.caption2.monospaced())
                                    .foregroundColor(.secondary)
                                Spacer()
                                Text(log.value)
                                    .font(.caption2.bold().monospaced())
                                    .foregroundColor(.green)
                            }
                        }
                    }
                }
            }

            // MARK: - Speed & Time Control
            Section("時間・ゲーム速度操作") {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("タイマー倍率")
                        Spacer()
                        Text(String(format: "%.2fx", vm.speedMultiplier))
                            .font(.subheadline.bold().monospaced())
                            .foregroundColor(.orange)
                    }
                    Slider(value: $vm.speedMultiplier, in: 0.25...10.0, step: 0.25)
                        .onChange(of: vm.speedMultiplier) { newVal in
                            vm.applySpeed(newVal)
                        }
                    HStack(spacing: 8) {
                        ForEach([0.5, 1.0, 2.0, 5.0, 10.0], id: \.self) { preset in
                            Button("\(preset == 1.0 ? "1x" : String(format: "%.1fx", preset))") {
                                vm.applySpeed(preset)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }
                    }
                }

                HStack {
                    Text("仮想時刻オフセット: \(Int(vm.timeOffsetHours))時間")
                        .font(.caption)
                    Spacer()
                    Button("+1時間") { vm.jumpTime(hours: 1) }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    Button("+24時間") { vm.jumpTime(hours: 24) }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                }

                Button("時間設定をリセット", role: .destructive) {
                    vm.resetTimeControls()
                }
            }

            // MARK: - Auto-Clicker
            Section("オートクリッカー (自動連打)") {
                TextField("CSSセレクタ (例: #gacha-btn)", text: $vm.clickerSelector)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                    .font(.caption.monospaced())

                Button {
                    dismissSheet()
                    vm.startElementPicker()
                } label: {
                    Label("画面上の要素をタップして選択", systemImage: "viewfinder")
                }

                VStack(alignment: .leading) {
                    HStack {
                        Text("連打間隔")
                        Spacer()
                        Text("\(Int(vm.clickerIntervalMs)) ms")
                            .font(.caption.monospaced())
                    }
                    Slider(value: $vm.clickerIntervalMs, in: 50...2000, step: 50)
                }

                Button(vm.isClickerRunning ? "オートクリッカーを停止" : "オートクリッカーを開始") {
                    vm.toggleAutoClicker()
                }
                .foregroundColor(vm.isClickerRunning ? .red : .blue)
            }

            // MARK: - User-Agent
            Section("User-Agent 切り替え") {
                Picker("UA", selection: $vm.userAgentMode) {
                    ForEach(UserAgentMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .onChange(of: vm.userAgentMode) { newMode in
                    vm.switchUserAgent(to: newMode)
                }
            }

            // MARK: - Multi-Profile
            Section("マルチプロファイル (データ分離)") {
                Picker("プロファイル", selection: $vm.activeProfile) {
                    ForEach(BrowserProfile.allCases) { prof in
                        Text(prof.rawValue).tag(prof)
                    }
                }
                .onChange(of: vm.activeProfile) { newProf in
                    vm.switchProfile(to: newProf)
                }

                Text("iOS 17以降では「サブ 1 / サブ 2」が完全に独立したセーブデータ領域を持ちます。「シークレット」は終了時に消去されます。")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
        }
    }
}
