import SwiftUI
import UIKit

/// 悬浮球抄参考样式（D-100）：左侧圆形封面球 +
/// 胶囊条（上一句/蓝色圆形暂停/下一句）+ ×。
/// 点封面球展开全屏听书页；长按仍展开旧小面板
/// （收藏音色/缓存/进入配置）。

/// 纯策略（单测覆盖）：胶囊显隐、语速/语调/音量
/// 调整夹取、当前段已读比例、音色显示名。
/// 长按展开振动（D-114）：书内/首页共用，
/// 展开瞬间中强度冲击反馈
enum ListeningBallHaptics {
    static func expand() {
        UIImpactFeedbackGenerator(style: .medium)
            .impactOccurred()
    }
}

enum ListeningControlPolicy {
    /// 胶囊条只在朗读进行中（含暂停/合成）显示，
    /// 未朗读只剩封面球（点按进全屏开始）。
    static func capsuleVisible(isActive: Bool) -> Bool { isActive }

    static func adjustedRate(_ rate: Double, delta: Double) -> Double {
        min(max(rate + delta, -50), 100)
    }
    static func adjustedPitch(_ pitch: Double, delta: Double) -> Double {
        min(max(pitch + delta, -50), 50)
    }
    static func adjustedVolume(_ volume: Double, delta: Double) -> Double {
        min(max(volume + delta, -50), 100)
    }

    /// 当前段已读比例：本段合成单元中下标 ≤ 当前句
    /// 的字数占比（句级渐进，引擎无字级时序不编造）。
    /// 本段无单元/总字数 0 时返回 0。
    static func paragraphReadFraction(
        sentenceLengths: [Int], paragraphIndices: [Int],
        currentIndex: Int) -> Double {
        guard paragraphIndices.indices.contains(currentIndex)
        else { return 0 }
        let paragraph = paragraphIndices[currentIndex]
        var total = 0
        var read = 0
        for (index, para) in paragraphIndices.enumerated()
        where para == paragraph {
            let length = sentenceLengths.indices.contains(index)
                ? max(sentenceLengths[index], 0) : 0
            total += length
            if index <= currentIndex { read += length }
        }
        guard total > 0 else { return 0 }
        return min(max(Double(read) / Double(total), 0), 1)
    }

    /// 全屏底行五钮半屏紧凑定高（D-105）：按内容
    /// 定高不用 .medium，滑杆页最矮、定时两行芯片、
    /// 音色按收藏数夹取封顶可滚，空白不留半屏。
    static func controlSheetHeight(kind: String,
                                   favoriteCount: Int) -> Double {
        switch kind {
        case "sleep": return 232
        case "voice":
            if favoriteCount == 0 { return 168 }
            let rows = Double((favoriteCount + 2) / 3)
            return min(150 + rows * 42, 340)
        default: return 196 // rate/pitch/volume
        }
    }

    /// 全屏听书下拉关闭（D-107）：只跟向下且纵向
    /// 占优的拖动，上滑/横滑不偏移（不抢按钮与
    /// 底行操作）；偏移 1:1 跟手。
    static func swipeDownOffset(translationX: Double,
                                translationY: Double) -> Double {
        guard translationY > 0,
              translationY > abs(translationX) else { return 0 }
        return translationY
    }

    /// 松手判定：下拉超 120pt 收起；或已下拉超
    /// 40pt 且预测落点超 300pt（快速下甩）收起；
    /// 其余回弹。收起只退全屏不停朗读。
    static func swipeDownShouldDismiss(
        translationY: Double,
        predictedEndY: Double) -> Bool {
        if translationY > 120 { return true }
        return translationY > 40 && predictedEndY > 300
    }

    /// 全屏底行音色名：收藏命中显示收藏名，Azure
    /// 内置表命中显示中文名，导入配置显示配置音色，
    /// 离线显示系统语音名兜底，都没有显示原始名。
    static func voiceDisplayName(
        settings: TTSSettings,
        nrsVoiceDisplay: String?) -> String {
        if let favorite = settings.favoriteVoices.first(
            where: { settings.isCurrentFavorite($0) }) {
            return favorite.display
        }
        switch settings.engine {
        case .azure:
            let name = settings.effectiveVoice
            return AzureVoice.builtin.first {
                $0.shortName == name
            }?.name ?? name
        case .nrs:
            return nrsVoiceDisplay ?? "导入音色"
        case .offline:
            return settings.offlineVoiceID.isEmpty
                ? "系统语音" : settings.offlineVoiceID
        }
    }
}


/// 听书配色（D-101）：浅色外观/浅色阅读主题用浅底
/// 深字，深色保持 D-100 原深色。书内按阅读主题判
/// （displaySettings），首页按外观 colorScheme 判。
struct ListeningPalette: Equatable {
    let dark: Bool

    /// 阅读主题是否深色：自定义背景色按相对亮度
    /// （含背景亮度缩放）判，内置主题按 isDark。
    static func readerDark(settings: ReaderSettings) -> Bool {
        if settings.useCustomColors,
           let rgb = HexColor.parse(settings.customBackgroundHex) {
            let luminance = (0.2126 * rgb.r + 0.7152 * rgb.g
                             + 0.0722 * rgb.b)
                * min(max(settings.backgroundBrightness, 0), 1)
            return luminance < 0.45
        }
        return settings.theme.isDark
    }

    /// 胶囊/×/全屏底面板底色
    var controlBackground: Color {
        dark ? Color(red: 0.10, green: 0.11, blue: 0.13)
             : Color(red: 1.0, green: 0.99, blue: 0.97)
    }
    var controlForeground: Color {
        dark ? .white : Color(red: 0.16, green: 0.15, blue: 0.13)
    }
    var controlStroke: Color {
        dark ? Color.white.opacity(0.12)
             : Color.black.opacity(0.14)
    }
    /// 全屏听书页底色
    var pageBackground: Color {
        dark ? .black
             : Color(red: 0.97, green: 0.95, blue: 0.91)
    }
    var panelBackground: Color {
        dark ? Color(red: 0.09, green: 0.10, blue: 0.12)
             : Color(red: 1.0, green: 0.99, blue: 0.97)
    }
    var primaryText: Color {
        dark ? .white : Color(red: 0.16, green: 0.15, blue: 0.13)
    }
    var secondaryText: Color {
        dark ? Color.white.opacity(0.6)
             : Color.black.opacity(0.55)
    }
    /// 当前段未读部分（已读蓝两档共用）
    var unreadText: Color {
        dark ? Color.white.opacity(0.55)
             : Color.black.opacity(0.45)
    }
    var readText: Color {
        dark ? Color(red: 0.35, green: 0.62, blue: 0.95)
             : Color(red: 0.08, green: 0.38, blue: 0.78)
    }
}

/// 圆形封面球：自定义封面裁圆，无封面用色块+
/// 书名首字。直径默认 56（截图比例）。
struct CoverBallView: View {
    @EnvironmentObject private var store: LibraryStore
    @Environment(\.colorScheme) private var colorScheme
    let book: Book?
    var diameter: CGFloat = 56
    /// 书内传阅读主题深浅，nil 按外观（D-101）
    var dark: Bool? = nil

    var body: some View {
        Group {
            if let book, let image = store.customCoverImage(for: book) {
                Image(uiImage: image)
                    .resizable().scaledToFill()
            } else {
                ZStack {
                    Circle().fill(Color(red: 0.13, green: 0.42,
                                        blue: 0.33))
                    Text(book.map { String($0.title.prefix(2)) }
                         ?? "听书")
                        .font(.system(size: diameter * 0.28,
                                      weight: .semibold,
                                      design: .serif))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                }
            }
        }
        .frame(width: diameter, height: diameter)
        .clipShape(Circle())
        .overlay(Circle().stroke(
            (dark ?? (colorScheme == .dark))
                ? Color.white.opacity(0.35)
                : Color.black.opacity(0.18),
            lineWidth: 0.5))
    }
}

/// 胶囊控制条 + ×（截图1）：上一句 / 蓝色
/// 圆形暂停·播放 / 下一句，× 在胶囊外右侧。
/// 不透明底无阴影（D-78 防残影口径）；底色跟随
/// 外观/阅读主题（D-101，浅色浅底深字）。
struct ListeningCapsuleBar: View {
    @Environment(\.colorScheme) private var colorScheme
    /// 书内传阅读主题深浅，nil 按外观（D-101）
    var dark: Bool? = nil
    private var palette: ListeningPalette {
        ListeningPalette(dark: dark ?? (colorScheme == .dark))
    }
    var isPlaying: Bool
    var canPrevious: Bool
    var canNext: Bool
    var onPrevious: () -> Void
    var onToggle: () -> Void
    var onNext: () -> Void
    var onClose: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 22) {
                Button(action: onPrevious) {
                    Image(systemName: "backward.end.fill")
                        .font(.body)
                }
                .disabled(!canPrevious)
                .opacity(canPrevious ? 1 : 0.35)
                .accessibilityLabel("上一句")

                Button(action: onToggle) {
                    ZStack {
                        Circle().fill(Color(red: 0.16, green: 0.45,
                                            blue: 0.85))
                        Image(systemName: isPlaying
                              ? "pause.fill" : "play.fill")
                            .font(.headline)
                            .foregroundStyle(.white)
                    }
                    .frame(width: 46, height: 46)
                }
                .accessibilityLabel(isPlaying ? "暂停" : "播放")

                Button(action: onNext) {
                    Image(systemName: "forward.end.fill")
                        .font(.body)
                }
                .disabled(!canNext)
                .opacity(canNext ? 1 : 0.35)
                .accessibilityLabel("下一句")
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 5)
            .foregroundStyle(palette.controlForeground)
            .background(palette.controlBackground, in: Capsule())
            .overlay(Capsule().stroke(palette.controlStroke,
                                      lineWidth: 0.5))

            Button(action: onClose) {
                ZStack {
                    Circle().fill(palette.controlBackground)
                    Image(systemName: "xmark")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(
                            palette.controlForeground.opacity(0.85))
                }
                .frame(width: 44, height: 44)
                .overlay(Circle().stroke(palette.controlStroke,
                                         lineWidth: 0.5))
            }
            .accessibilityLabel("关闭朗读")
        }
    }
}
