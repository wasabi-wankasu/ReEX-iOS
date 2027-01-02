// Copyright (c) 2026 wasabi-wankasu
// Licensed under the MIT License. See LICENSE file in the project root for details.

import SwiftUI
import UIKit

enum ReEXTheme {
    private static var isPowerSaverOLED: Bool {
        (UserDefaults.standard.object(forKey: "reex_pref_power_saver_mode") as? Bool) ?? true
    }

    // Original Re:EX Obsidian & Indigo dark palette (OLED pure black in Power Saver mode)
    static var background: Color {
        isPowerSaverOLED ? Color.black : Color(hex: 0x0A0D12)
    }
    static var surface: Color {
        isPowerSaverOLED ? Color(hex: 0x0B0E14) : Color(hex: 0x131822)
    }
    static var surfaceElevated: Color {
        isPowerSaverOLED ? Color(hex: 0x141923) : Color(hex: 0x1C2432)
    }
    static let accent = Color(hex: 0x6366F1)       // Re:EX Electric Indigo
    static let accentDeep = Color(hex: 0x8B5CF6)   // Re:EX Vivid Violet
    static let textPrimary = Color.white
    static let textSecondary = Color(hex: 0x94A3B8)
    static let danger = Color(hex: 0xF43F5E)
    static let success = Color(hex: 0x10B981)
    static let warning = Color(hex: 0xF59E0B)

    static let accentGradient = LinearGradient(
        colors: [accent, accentDeep],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
}

extension Color {
    init(hex: UInt32, alpha: Double = 1.0) {
        let r = Double((hex >> 16) & 0xFF) / 255.0
        let g = Double((hex >> 8) & 0xFF) / 255.0
        let b = Double(hex & 0xFF) / 255.0
        self.init(.sRGB, red: r, green: g, blue: b, opacity: alpha)
    }
}

enum ArtworkColorExtractor {
    /// Extracts a muted dominant color from cover artwork for dynamic player backgrounds.
    static func dominantColor(from image: UIImage?) -> Color {
        guard let image, let cgImage = image.cgImage else {
            return Color(hex: 0x161B2E)
        }
        let width = 16
        let height = 16
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        var rawData = [UInt8](repeating: 0, count: width * height * 4)
        guard let context = CGContext(
            data: &rawData,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return Color(hex: 0x161B2E)
        }
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        var rSum: Double = 0
        var gSum: Double = 0
        var bSum: Double = 0
        let count = Double(width * height)
        for i in stride(from: 0, to: rawData.count, by: 4) {
            rSum += Double(rawData[i])
            gSum += Double(rawData[i + 1])
            bSum += Double(rawData[i + 2])
        }
        let r = (rSum / count) / 255.0 * 0.65
        let g = (gSum / count) / 255.0 * 0.65
        let b = (bSum / count) / 255.0 * 0.65
        return Color(red: max(0.06, r), green: max(0.07, g), blue: max(0.11, b))
    }
}
