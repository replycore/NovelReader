import SwiftUI

/// 底栏菜单统一配色（D-112，C 版渐变浮层）：目录/
/// 睡眠/布局 Aa/多音字等阅读弹层共用——底为阅读
/// 主题色派生的纵向渐变（上浅下深），Form/List
/// 行卡为主题色提亮的同色系卡面，不再系统白卡；
/// 深色主题/自动夜间同理派生深色渐变。纯 hex 派生
/// 可单测，视图只消费 Color。
struct ReaderMenuPalette: Equatable {
    let dark: Bool
    let gradientTopHex: String
    let gradientBottomHex: String
    let cardHex: String
    let chipHex: String
    let textHex: String

    init(settings: ReaderSettings) {
        self.init(
            backgroundHex: settings.effectiveBackground.hexString,
            textHex: settings.effectiveText.hexString,
            dark: ListeningPalette.readerDark(settings: settings))
    }

    init(backgroundHex: String, textHex: String, dark: Bool) {
        self.dark = dark
        self.textHex = textHex
        if dark {
            gradientTopHex = HexColor.blend(
                backgroundHex, "#FFFFFF", fraction: 0.12)
            gradientBottomHex = HexColor.blend(
                backgroundHex, "#000000", fraction: 0.25)
            cardHex = HexColor.blend(
                backgroundHex, "#FFFFFF", fraction: 0.09)
            chipHex = HexColor.blend(
                backgroundHex, "#FFFFFF", fraction: 0.14)
        } else {
            gradientTopHex = HexColor.blend(
                backgroundHex, "#FFFFFF", fraction: 0.38)
            gradientBottomHex = HexColor.blend(
                backgroundHex, "#000000", fraction: 0.07)
            cardHex = HexColor.blend(
                backgroundHex, "#FFFFFF", fraction: 0.55)
            chipHex = HexColor.blend(
                backgroundHex, textHex, fraction: 0.10)
        }
    }

    var gradient: LinearGradient {
        LinearGradient(
            colors: [Color(hex: gradientTopHex),
                     Color(hex: gradientBottomHex)],
            startPoint: .top, endPoint: .bottom)
    }
    var card: Color { Color(hex: cardHex) }
    var chip: Color { Color(hex: chipHex) }
    var foreground: Color { Color(hex: textHex) }
    var secondary: Color { foreground.opacity(0.65) }
    var divider: Color { foreground.opacity(0.14) }
    var colorScheme: ColorScheme { dark ? .dark : .light }
}

extension HexColor {
    /// 两色线性混合（D-112）：fraction 为 b 占比，
    /// 非法 hex 回退 a 不崩
    static func blend(_ a: String, _ b: String,
                      fraction: Double) -> String {
        guard let x = parse(a), let y = parse(b) else { return a }
        let t = min(max(fraction, 0), 1)
        return format(r: x.r + (y.r - x.r) * t,
                      g: x.g + (y.g - x.g) * t,
                      b: x.b + (y.b - x.b) * t)
    }
}

extension View {
    /// 弹层外壳（D-112）：渐变底 + 主题文字色 +
    /// 明暗跟阅读主题（系统控件/语义色随之），
    /// 替代 appAppearance 的外观跟随——底栏菜单
    /// 跟阅读主题不跟系统外观
    func readerMenuSurface(_ palette: ReaderMenuPalette)
        -> some View {
        self
            .background(palette.gradient)
            .readerMenuList(palette)
            .foregroundStyle(palette.foreground)
            .environment(\.colorScheme, palette.colorScheme)
    }

    /// Sheet 版外壳（D-112）：presentationBackground
    /// 渐变铺满含安全区，导航栏底透明露出渐变，
    /// 不留系统白底/毛玻璃条
    func readerMenuSheet(_ palette: ReaderMenuPalette)
        -> some View {
        self
            .presentationBackground { palette.gradient }
            .toolbarBackground(.hidden, for: .navigationBar)
            .readerMenuList(palette)
            .foregroundStyle(palette.foreground)
            .environment(\.colorScheme, palette.colorScheme)
    }

    /// 底栏菜单两档高度（D-115）：打开统一紧凑高
    /// 308（同睡眠），上拉临时展开 .large 显示更多，
    /// 下拉回紧凑/关闭；目录、多音字共用
    func readerMenuDetents() -> some View {
        self
            .presentationDetents(
                [.height(ReaderLayoutPolicy
                    .bottomMenuCompactHeight), .large])
            .presentationDragIndicator(.visible)
    }

    /// Form/List 容器（D-112/D-113）：只藏系统分组底
    /// 露出渐变。行背景是行修饰符，挂容器不向行传播
    /// （D-112 挂容器真机行卡仍白，布局/多音字实证），
    /// 必须逐 Section/ForEach/行挂 readerMenuRow
    func readerMenuList(_ palette: ReaderMenuPalette)
        -> some View {
        self.scrollContentBackground(.hidden)
    }

    /// 行卡（D-113）：挂在 Section（覆盖其全部行）/
    /// ForEach / 单行上，行背景换主题同色系卡面，
    /// 分隔线同色，无白卡
    func readerMenuRow(_ palette: ReaderMenuPalette)
        -> some View {
        self
            .listRowBackground(palette.card)
            .listRowSeparatorTint(palette.divider)
    }
}
