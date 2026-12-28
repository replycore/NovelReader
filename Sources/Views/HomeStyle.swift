import SwiftUI

/// 首页视觉语言（D-133）：设置页与首页共用同一套
/// 配色/圆角/间距，改一处两页同步，不各写一份漂移。
/// 浅色奶油纸面+白透卡片+墨绿强调，深色深绿灰底
/// +白透卡片+亮绿强调（D-41 双色口径）。
enum HomeStyle {
    static let cardCornerRadius: CGFloat = 14
    static let pageHorizontalPadding: CGFloat = 16
    static let sectionSpacing: CGFloat = 12

    struct RGB: Equatable {
        var red: Double
        var green: Double
        var blue: Double
    }

    static func pageRGB(dark: Bool) -> RGB {
        dark ? RGB(red: 0.07, green: 0.08, blue: 0.07)
             : RGB(red: 0.97, green: 0.95, blue: 0.91)
    }

    static func accentRGB(dark: Bool) -> RGB {
        dark ? RGB(red: 0.35, green: 0.75, blue: 0.60)
             : RGB(red: 0.13, green: 0.42, blue: 0.33)
    }

    static func cardWhiteOpacity(dark: Bool) -> Double {
        dark ? 0.08 : 0.75
    }

    static func pageBackground(dark: Bool) -> Color {
        let rgb = pageRGB(dark: dark)
        return Color(red: rgb.red, green: rgb.green, blue: rgb.blue)
    }

    static func cardBackground(dark: Bool) -> Color {
        Color.white.opacity(cardWhiteOpacity(dark: dark))
    }

    static func accent(dark: Bool) -> Color {
        let rgb = accentRGB(dark: dark)
        return Color(red: rgb.red, green: rgb.green, blue: rgb.blue)
    }
}
