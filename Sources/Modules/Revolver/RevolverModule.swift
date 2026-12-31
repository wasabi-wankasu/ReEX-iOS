// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import SwiftUI

// MARK: - Re:volver Module Entry Point

@MainActor
struct RevolverIntegratedModule: ReEXIntegratedAppModule {
    static let moduleID = "reex.module.revolver"

    let id: String = Self.moduleID
    let name: String = "Re:volver"
    let subtitle: String = "開発ブラウザ・BG DL"
    let iconName: String = "safari.fill"
    let accentHex: UInt32 = 0x2563EB

    func makeRootView() -> AnyView {
        AnyView(RevolverRootView())
    }
}
