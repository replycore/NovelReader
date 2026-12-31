import Foundation
import SwiftUI
import UIKit

// MARK: - 第六波自定义枚举（D-26）

/// App 外观三档（D-41 自动深色）：默认跟随系统
enum AppearanceMode: String, Codable, CaseIterable, Identifiable {
    case system = "跟随系统", light = "浅色", dark = "深色"
    var id: String { rawValue }
    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
    /// 设置页说明随选择更新（D-56：旧文案写死「跟随系统」，
    /// 选浅色/深色仍显示跟随说明，用户报不实时更新）
    var detailText: String {
        switch self {
        case .system:
            return "跟随系统：随 iOS 深色模式自动切换，阅读页自动夜间（可在 Aa 关）。"
        case .light:
            return "浅色：始终浅色，不随系统深色模式变化。"
        case .dark:
            return "深色：始终深色，阅读页自动夜间（可在 Aa 关）。"
        }
    }
}

/// 屏幕方向锁定三档（D-88）：全局生效（首页/阅读页/
/// 全屏听书/设置同一方向），默认跟随系统。论证：方向是
/// window 级系统属性，逐页切换会在进出阅读页时反复
/// 旋转界面；全局一档行为可预期，界面明示范围。
/// 真实现走 AppDelegate supportedInterfaceOrientations
/// + requestGeometryUpdate（OrientationLockApplier），
/// 不是假开关；在容器（如 LiveStore）内运行时最终
/// 方向取决于宿主窗口，界面文案明示。
enum OrientationLock: String, Codable, CaseIterable, Identifiable {
    case system = "跟随系统", portrait = "锁定竖屏", landscape = "锁定横屏"
    var id: String { rawValue }
    /// 系统方向掩码：跟随=竖+左右横（与 Info.plist
    /// UISupportedInterfaceOrientations 一致，不含倒置）
    var mask: UIInterfaceOrientationMask {
        switch self {
        case .system: return [.portrait, .landscapeLeft, .landscapeRight]
        case .portrait: return .portrait
        case .landscape: return .landscape
        }
    }
    var detailText: String {
        switch self {
        case .system:
            return "跟随系统：随设备转动竖横切换，全局生效（首页/阅读/全屏听书/设置）。"
        case .portrait:
            return "锁定竖屏：全局保持竖屏（首页/阅读/全屏听书/设置），转动设备不旋转。在容器内运行时最终方向取决于宿主窗口。"
        case .landscape:
            return "锁定横屏：全局保持横屏（首页/阅读/全屏听书/设置），阅读页自动双页。在容器内运行时最终方向取决于宿主窗口。"
        }
    }
    /// AppDelegate 在 store 加载前就要答方向，当前档
    /// 镜像一份到 UserDefaults（settings.json 为准，
    /// 镜像只供启动首帧与 delegate 查询）
    static let defaultsKey = "orientationLock"
    static var mirrored: OrientationLock {
        UserDefaults.standard.string(forKey: defaultsKey)
            .flatMap(OrientationLock.init(rawValue:)) ?? .system
    }
    func mirror() {
        UserDefaults.standard.set(rawValue, forKey: Self.defaultsKey)
    }
}

/// 方向锁定应用器（D-88）：改档当场请求系统转到
/// 目标方向并刷新支持方向；跟随系统只刷新不强转。
enum OrientationLockApplier {
    @MainActor
    static func apply(_ lock: OrientationLock) {
        lock.mirror()
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene
            else { continue }
            windowScene.keyWindow?.rootViewController?
                .setNeedsUpdateOfSupportedInterfaceOrientations()
            if lock != .system {
                windowScene.requestGeometryUpdate(
                    .iOS(interfaceOrientations: lock.mask))
            }
        }
    }
}

extension ReaderTheme {
    var isDark: Bool { name == "深灰" || name == "纯黑" }
}

extension ReaderSettings {
    /// 实际渲染用设置（D-41）：深色外观 + 跟随自动夜间开启 +
    /// 浅色主题 + 未用自定义色/背景图 → 以纯黑主题渲染；
    /// 只返回显示副本，不改存储设置，切回浅色自动恢复原主题。
    /// 自定义色/背景图是用户显式选择，永不被自动夜间覆盖。
    func displaySettings(colorScheme: ColorScheme) -> ReaderSettings {
        guard colorScheme == .dark, followAppearanceTheme,
              !useCustomColors, backgroundImageName == nil,
              !theme.isDark else { return self }
        var copy = self
        copy.themeName = "纯黑"
        return copy
    }
}

enum ReaderFontWeight: String, Codable, CaseIterable, Identifiable {
    case light = "细", regular = "常规", medium = "中", bold = "粗"
    var id: String { rawValue }
    var fontWeight: Font.Weight {
        switch self {
        case .light: return .light
        case .regular: return .regular
        case .medium: return .medium
        case .bold: return .bold
        }
    }
}

enum ReaderAlignment: String, Codable, CaseIterable, Identifiable {
    case leading = "左对齐", justified = "两端对齐"
    var id: String { rawValue }
    var textAlignment: TextAlignment { self == .justified ? .leading : .leading }
    // SwiftUI Text 无原生两端对齐；justified 时正文 frame 撑满并配合
    // AttributedString 段落样式（见 ReaderView），此处保留语义映射。
}

enum HeaderFooterContent: String, Codable, CaseIterable, Identifiable {
    case bookTitle = "书名", chapterTitle = "章名", time = "时间"
    case progress = "进度", battery = "电量"
    // 第十一波组合内容（D-49）
    case bookAndChapter = "书名+章名", chapterCount = "章节数"
    case chapterProgress = "章内进度", timeAndBattery = "时间+电量"
    var id: String { rawValue }
    /// 内容含时间/电量时阅读页需定时刷新（第十三波 D-52），
    /// 否则页眉页脚只在其它状态变化时才重算、时间会停住
    var needsClockRefresh: Bool {
        self == .time || self == .battery || self == .timeAndBattery
    }
}

/// 页眉页脚对齐（第十一波）
enum HeaderFooterAlignment: String, Codable, CaseIterable, Identifiable {
    case leading = "左", center = "中", trailing = "右"
    var id: String { rawValue }
}

/// 点按区动作自定义（第十一波）：左右/中央区各选动作
enum TapAction: String, Codable, CaseIterable, Identifiable {
    case previousPage = "上一页", nextPage = "下一页"
    case toggleBars = "显隐菜单", none = "无动作"
    var id: String { rawValue }
}

enum ProgressStyle: String, Codable, CaseIterable, Identifiable {
    case percent = "百分比", bar = "进度条", none = "不显示"
    // 第十一波（D-49）
    case ring = "圆环", percentAndBar = "百分比+进度条"
    var id: String { rawValue }
}

/// 页脚去重（D-66）：页脚同时渲染进度样式与内容文本，
/// 默认组合（内容=进度 + 样式=百分比）会并排两个相同百分比。
/// 内容为进度且样式已含百分比时只留样式那一个；样式为
/// 进度条/圆环时与百分比文本互补，保留两者；样式不显示时
/// 靠内容文本显示百分比。
enum FooterProgressDedup {
    static func showsContentText(content: HeaderFooterContent,
                                 style: ProgressStyle) -> Bool {
        !(content == .progress
            && (style == .percent || style == .percentAndBar))
    }
}

/// 阅读布局策略（D-67 审计 D-65/D-66）：悬浮球底距与
/// 偏移夹取的纯逻辑。横屏高约 350pt，展开面板（自然高
/// 约 340，D-74 加收藏/定时后）+ 球（52）+ 默认底距 110
/// 会顶出屏幕上沿、关闭钮不可达。只收底距不够：340+52+8
/// 本身就超横屏高（run 26 定案 416>350），面板有效高度
/// 必须按屏高封顶（可滚动），底距再按有效高度收；
/// 旋转后旧偏移可能把球带出屏外，尺寸变化时重新夹取。
enum ReaderLayoutPolicy {
    /// 页内层级（D-127）：悬浮球全局最上层，盖菜单栏/
    /// 亮度遮罩/Aa 布局面板/选字工具条之上不被遮，
    /// 书内与首页同口径。系统 sheet/fullScreenCover
    /// 是模态层，不在页内 zIndex 体系内。
    static let menuBarsZIndex: Double = 2
    static let brightnessZIndex: Double = 3
    static let aaPanelZIndex: Double = 4
    static let selectionToolbarZIndex: Double = 7
    static let floatingBallZIndex: Double = 100

    static let ballDiameter: CGFloat = 56
    /// 面板自然高估算（竖屏封顶值）
    static let ballPanelHeight: CGFloat = 340
    static let ballDefaultBottomPadding: CGFloat = 110
    /// 展开时面板与球间距 / 面板距屏顶最小留白
    static let ballPanelSpacing: CGFloat = 8
    static let ballPanelTopMargin: CGFloat = 8
    static let ballMinBottomPadding: CGFloat = 16

    /// 面板实际渲染高度上限：屏高扣最小底距、球、间距、
    /// 顶留白后与自然高取小。ReaderView 的 frame maxHeight
    /// 必须用这个值，与底距同口径才不顶出屏。
    static func ballPanelMaxHeight(viewHeight: CGFloat) -> CGFloat {
        let available = viewHeight - ballMinBottomPadding
            - ballDiameter - ballPanelSpacing - ballPanelTopMargin
        return min(ballPanelHeight, max(0, available))
    }

    /// 面板渲染高（D-76 紧凑）：按内容实测高，封顶
    /// ballPanelMaxHeight；实测未到（0）先用封顶，
    /// 测到后收紧，不恒占 340 空高
    static func ballPanelHeight(contentHeight: CGFloat,
                                viewHeight: CGFloat) -> CGFloat {
        let cap = ballPanelMaxHeight(viewHeight: viewHeight)
        guard contentHeight > 0 else { return cap }
        return min(contentHeight, cap)
    }

    /// 面板内容高确定估算（D-80/D-84 收紧）：按
    /// caption2/caption 实际行高逐行算——标题 13+
    /// 缓存条 8+控制 33+语速 15+倍速 19+收藏区
    /// （有收藏 40/无 45）+进入配置 30+间距 25+内边距
    /// 18+余量 6。旧估算 298/306 比真内容高约
    /// 60，面板下半全空白（0.10.5 真机截图）；
    /// 不实测回写，无反馈环抖动
    static func ballPanelContentEstimate(
        hasFavorites: Bool,
        isFallbackOffline: Bool = false) -> CGFloat {
        let favorites: CGFloat = hasFavorites ? 40 : 45
        // 降级状态行（D-157）：caption2 一行+
        // VStack 间距 5，约 20
        let fallback: CGFloat = isFallbackOffline ? 20 : 0
        return 13 + 8 + 33 + 15 + 19 + favorites + 30 + 25 + 18 + 6
            + fallback
    }

    static func ballBottomPadding(viewHeight: CGFloat,
                                  expanded: Bool) -> CGFloat {
        guard expanded else { return ballDefaultBottomPadding }
        let fit = viewHeight - ballPanelTopMargin - ballDiameter
            - ballPanelSpacing
            - ballPanelMaxHeight(viewHeight: viewHeight)
        return min(ballDefaultBottomPadding,
                   max(ballMinBottomPadding, fit))
    }

    /// 底栏菜单统一紧凑高（D-115）：目录/睡眠/布局/
    /// 多音字打开同高，按睡眠芯片布局定 308；内容多
    /// 的临时上拉展开（sheet 第二档 .large、Aa 拖拽
    /// 至屏高 85%），关掉重开回紧凑，不记住展开高。
    static let bottomMenuCompactHeight: CGFloat = 308

    /// 管理页内编辑状态（D-120）：多音字/规则管理
    /// 与编辑共用同一 sheet，点行/添加只在 sheet
    /// 内切到编辑页，保存/取消回列表页，sheet 本身
    /// 不收起重弹，detent（308/上拉 .large）全程
    /// 不变。旧链先关管理 sheet、延迟 0.35s 再开
    /// .medium 编辑 sheet，真机高度跳变且收起重弹。
    struct RuleManagerSheetState<Kind: Equatable>: Equatable {
        private(set) var editor: Kind?
        var isEditing: Bool { editor != nil }
        mutating func openEditor(_ kind: Kind) { editor = kind }
        /// 保存/取消：回同一 sheet 的列表页
        mutating func finishEditor() { editor = nil }
        /// sheet 关闭后复位，下次打开回列表页
        mutating func reset() { editor = nil }
    }

    /// 底栏菜单点外收起（D-116）：菜单打开时点窗口
    /// 外露出正文只收起菜单，该次点击不翻页、不触发
    /// 正文任何动作；菜单未打开时点按照常走正文。
    /// 目录/睡眠/多音字是系统 sheet，模态层点外系统
    /// 收起且点不到正文；布局 Aa 是悬浮面板，靠捕获
    /// 层 + 本判定统一同一口径。
    enum BottomMenuOutsideTap: Equatable {
        case dismissOnly
        case passToBody
    }

    static func bottomMenuOutsideTap(
        menuOpen: Bool) -> BottomMenuOutsideTap {
        menuOpen ? .dismissOnly : .passToBody
    }

    /// Aa 面板高钳制（D-77/D-115）：未拖过用统一
    /// 紧凑高 308，拖拽临时上拉夹在 300 到屏高
    /// 85% 之间；拖拽逐帧直达不动画
    static func aaPanelHeight(stored: CGFloat,
                              viewHeight: CGFloat) -> CGFloat {
        let base = stored > 0 ? stored : bottomMenuCompactHeight
        return min(max(base, 300), max(viewHeight * 0.85, 300))
    }

    /// 展开面板宽（D-108）：书内内容宽 252+内边距
    /// 18=270，窄屏按屏宽扣左右边距收；首页 260 同口径
    static func ballPanelWidth(viewWidth: CGFloat,
                               natural: CGFloat = 270) -> CGFloat {
        min(natural, max(viewWidth - 32, 0))
    }

    /// 展开面板独立夹取（D-108）：整栈随球偏移，球贴
    /// 右边时面板（270 宽）被带出右屏（真机截图）；
    /// 面板单独偏移夹回屏内四边留边距——横向夹在
    /// [16, 屏宽-16-面板宽]；纵向默认在球上方，球靠
    /// 顶上方放不下时翻到球下方，再夹上下边距。
    /// totalOffset 为球当前总偏移（含拖动中），
    /// bottomPadding 为整栈底距，返回面板附加偏移。
    static func ballPanelShift(totalOffset: CGSize,
                               panelWidth: CGFloat,
                               panelHeight: CGFloat,
                               viewWidth: CGFloat,
                               viewHeight: CGFloat,
                               bottomPadding: CGFloat) -> CGSize {
        let panelLeft = 16 + totalOffset.width
        let maxLeft = max(viewWidth - 16 - panelWidth, 16)
        let clampedLeft = min(max(panelLeft, 16), maxLeft)
        let ballTop = viewHeight - bottomPadding
            - ballDiameter + totalOffset.height
        var panelTop = ballTop - 6 - panelHeight
        if panelTop < ballPanelTopMargin {
            // 球靠顶：面板翻到球下方
            panelTop = ballTop + ballDiameter + 6
        }
        let maxTop = max(viewHeight - ballPanelTopMargin
            - panelHeight, ballPanelTopMargin)
        let clampedTop = min(max(panelTop, ballPanelTopMargin),
                             maxTop)
        let naturalTop = ballTop - 6 - panelHeight
        return CGSize(width: clampedLeft - panelLeft,
                      height: clampedTop - naturalTop)
    }

    static func clampedBallOffset(_ offset: CGSize,
                                  viewWidth: CGFloat,
                                  viewHeight: CGFloat) -> CGSize {
        // D-100 封面球默认左下：横向偏移为正向右，
        // 夹在 0...屏宽-球径-边距
        let maxRight = max(viewWidth - ballDiameter - 32, 0)
        let maxUp = -max(viewHeight - 220, 0)
        return CGSize(width: min(max(offset.width, 0), maxRight),
                      height: min(max(offset.height, maxUp), 0))
    }
}

enum PageTurnMode: String, Codable, CaseIterable, Identifiable {
    case tapStep = "点按步进", scroll = "上下滚动", swipeChapter = "左右滑动换章"
    var id: String { rawValue }
}

/// 翻页动画（第六波追加）：点按/滑动换页换章时播放，滚动模式不播。
/// curl 为 UIPageViewController .pageCurl 真卷页（D-68）。
enum PageAnimation: String, Codable, CaseIterable, Identifiable {
    case none = "无", cover = "覆盖滑动", fade = "淡入淡出", curl = "仿真卷曲"
    var id: String { rawValue }
}

enum ShelfLayout: String, Codable, CaseIterable, Identifiable {
    case grid = "网格", list = "列表"
    var id: String { rawValue }
}

enum ShelfSort: String, Codable, CaseIterable, Identifiable {
    case recent = "最近阅读", title = "书名"
    /// 第十五波 D-54：旧「导入时间」即按 addedAt 倒序，
    /// 改名「最近添加」不新增重复档；旧 JSON 的
    /// "导入时间" 经下方自定义解码映射到本档，不丢偏好。
    case recentAdded = "最近添加"
    case charactersDesc = "字数多到少"
    case charactersAsc = "字数少到多"
    var id: String { rawValue }

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer()
            .decode(String.self)
        switch raw {
        case "导入时间": self = .recentAdded
        default:
            guard let value = ShelfSort(rawValue: raw) else {
                throw DecodingError.dataCorrupted(.init(
                    codingPath: decoder.codingPath,
                    debugDescription: "未知书架排序：\(raw)"))
            }
            self = value
        }
    }
    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

enum CoverSize: String, Codable, CaseIterable, Identifiable {
    case small = "小", medium = "中", large = "大"
    var id: String { rawValue }
    var width: CGFloat {
        switch self { case .small: return 72; case .medium: return 96; case .large: return 124 }
    }
    var height: CGFloat { width * 1.4 }
}

struct ShelfSettings: Codable, Equatable {
    var layout: ShelfLayout = .grid
    var sort: ShelfSort = .recent
    var coverSize: CoverSize = .medium

    init() {}
    private enum CodingKeys: String, CodingKey { case layout, sort, coverSize }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        layout = c.decodeTolerant(ShelfLayout.self, forKey: .layout) ?? .grid
        sort = c.decodeTolerant(ShelfSort.self, forKey: .sort) ?? .recent
        coverSize = c.decodeTolerant(CoverSize.self, forKey: .coverSize) ?? .medium
    }
}

// MARK: - Hex 颜色

enum HexColor {
    /// "#RRGGBB" / "RRGGBB" → (r,g,b) 0...1；非法返回 nil
    static func parse(_ hex: String) -> (r: Double, g: Double, b: Double)? {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        return (Double((v >> 16) & 0xFF) / 255,
                Double((v >> 8) & 0xFF) / 255,
                Double(v & 0xFF) / 255)
    }
    /// 亮度缩放（D-90）：RGB 同乘系数夹 0...1
    static func scaled(_ hex: String, brightness: Double) -> String {
        guard let rgb = parse(hex) else { return hex }
        let f = min(max(brightness, 0), 1)
        return format(r: rgb.r * f, g: rgb.g * f, b: rgb.b * f)
    }
    static func format(r: Double, g: Double, b: Double) -> String {
        func byte(_ x: Double) -> Int { Int((min(max(x, 0), 1) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", byte(r), byte(g), byte(b))
    }
}

extension Color {
    init(hex: String) {
        if let rgb = HexColor.parse(hex) {
            self.init(red: rgb.r, green: rgb.g, blue: rgb.b)
        } else {
            self.init(red: 0.96, green: 0.93, blue: 0.85)
        }
    }
    /// 亮度缩放（D-90 主题页字体/背景亮度）
    func scaledBrightness(_ factor: Double) -> Color {
        if factor >= 1 { return self }
        return Color(hex: HexColor.scaled(hexString, brightness: factor))
    }
    var hexString: String {
        let ui = UIColor(self)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard ui.getRed(&r, green: &g, blue: &b, alpha: &a) else { return "#000000" }
        return HexColor.format(r: Double(r), g: Double(g), b: Double(b))
    }
}

// MARK: - 阅读预设

struct ReaderPreset: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var name: String
    var settings: ReaderSettings

    static var builtins: [ReaderPreset] {
        var eye = ReaderSettings()
        eye.themeName = "护眼绿"; eye.fontSize = 19; eye.lineSpacing = 10
        var night = ReaderSettings()
        night.themeName = "纯黑"; night.nightMode = true; night.brightness = 0.8
        var large = ReaderSettings()
        large.fontSize = 24; large.lineSpacing = 12; large.fontWeight = .medium
        return [ReaderPreset(id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
                             name: "护眼", settings: eye),
                ReaderPreset(id: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!,
                             name: "夜间", settings: night),
                ReaderPreset(id: UUID(uuidString: "00000000-0000-0000-0000-000000000003")!,
                             name: "大字", settings: large)]
    }
}

// MARK: - 每本书独立设置（纯逻辑，可单测）

struct ReaderSettingsResolver: Codable, Equatable {
    var global = ReaderSettings()
    var perBookEnabled: Set<String> = []
    var perBook: [String: ReaderSettings] = [:]

    func isEnabled(bookID: UUID?) -> Bool {
        guard let bookID else { return false }
        return perBookEnabled.contains(bookID.uuidString)
    }
    func effective(bookID: UUID?) -> ReaderSettings {
        guard let bookID, isEnabled(bookID: bookID),
              let own = perBook[bookID.uuidString] else { return global }
        return own
    }
    mutating func set(_ settings: ReaderSettings, bookID: UUID?) {
        if let bookID, isEnabled(bookID: bookID) {
            perBook[bookID.uuidString] = settings
        } else {
            global = settings
        }
    }
    /// 开：以当前全局为起点复制一份独立设置；关：保留已存独立设置，切回全局
    mutating func setEnabled(_ enabled: Bool, bookID: UUID) {
        if enabled {
            perBookEnabled.insert(bookID.uuidString)
            if perBook[bookID.uuidString] == nil {
                perBook[bookID.uuidString] = global
            }
        } else {
            perBookEnabled.remove(bookID.uuidString)
        }
    }

    init() {}
    private enum CodingKeys: String, CodingKey { case global, perBookEnabled, perBook }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        global = try c.decodeIfPresent(ReaderSettings.self, forKey: .global) ?? ReaderSettings()
        perBookEnabled = try c.decodeIfPresent(Set<String>.self, forKey: .perBookEnabled) ?? []
        perBook = try c.decodeIfPresent([String: ReaderSettings].self, forKey: .perBook) ?? [:]
    }
}

// MARK: - 自定义字体记录

struct CustomFont: Identifiable, Codable, Equatable {
    var id: String { postScriptName }
    var fileName: String        // Documents/Fonts/ 下
    var postScriptName: String
    var displayName: String
}

// MARK: - 过滤规则按动作分组（纯逻辑，可单测）

enum FilterGrouping {
    /// 固定顺序：删除 / 替换 / 跳过整句 / 改读
    static let order: [FilterAction] = [.delete, .replace, .skipSentence, .pronounce]

    struct Group: Identifiable {
        var action: FilterAction
        var rules: [FilterRule]
        var id: String { action.rawValue }
        var enabledCount: Int { rules.filter(\.enabled).count }
        var title: String { "\(action.rawValue)（\(enabledCount)/\(rules.count)）" }
    }

    static func groups(rules: [FilterRule]) -> [Group] {
        order.map { action in Group(action: action, rules: rules.filter { $0.action == action }) }
    }

    struct HitGroup: Identifiable {
        var action: FilterAction
        var hits: [FilterHit]
        var id: String { action.rawValue }
    }

    static func hitGroups(hits: [FilterHit]) -> [HitGroup] {
        order.compactMap { action in
            let group = hits.filter { $0.action == action }
            return group.isEmpty ? nil : HitGroup(action: action, hits: group)
        }
    }
}

// MARK: - D-71 阅读布局配置分区

/// 页面排版方式：单页 / 双页（双页竖屏亦两栏，
/// 单页+横屏自动双页时横屏两栏）
enum PageLayoutMode: String, Codable, CaseIterable, Identifiable {
    case single = "单页", double = "双页"
    var id: String { rawValue }
}

/// 小部件小标题位置（六方位）
enum WidgetTitlePosition: String, Codable, CaseIterable, Identifiable {
    case topLeading = "顶部靠左", topCenter = "顶部居中"
    case topTrailing = "顶部靠右", bottomLeading = "底部靠左"
    case bottomCenter = "底部居中", bottomTrailing = "底部靠右"
    var id: String { rawValue }
    var isTop: Bool {
        self == .topLeading || self == .topCenter || self == .topTrailing
    }
    var alignment: Alignment {
        switch self {
        case .topLeading: return .topLeading
        case .topCenter: return .top
        case .topTrailing: return .topTrailing
        case .bottomLeading: return .bottomLeading
        case .bottomCenter: return .bottom
        case .bottomTrailing: return .bottomTrailing
        }
    }
}

/// 小标题内容口径
enum WidgetTitleContent: String, Codable, CaseIterable, Identifiable {
    case chapterExceptFirstPage = "首页不显示，其它章节名"
    case chapterAlways = "始终章节名"
    case bookTitle = "书名"
    case bookAndChapter = "书名+章节名"
    var id: String { rawValue }
}

/// 双页判定纯逻辑：双页模式恒双栏；单页模式仅
/// 横屏且自动双页开时双栏
enum ReaderPageLayoutPolicy {
    static func isDoublePage(mode: PageLayoutMode,
                             landscapeAutoDouble: Bool,
                             isLandscape: Bool) -> Bool {
        mode == .double || (isLandscape && landscapeAutoDouble)
    }
    /// 双栏单栏宽：总宽减左右边距与页间距后对半
    static func columnWidth(viewWidth: Double,
                            horizontalMargin: Double,
                            gap: Double) -> Double {
        max((viewWidth - horizontalMargin * 2 - gap) / 2, 80)
    }
    /// 按累计字数把段落下标对半分两栏（左栏先读）：
    /// 返回左栏段数，至少 1 段（空章 0）
    static func leftColumnCount(paragraphLengths: [Int]) -> Int {
        guard paragraphLengths.count > 1 else {
            return paragraphLengths.count
        }
        let half = paragraphLengths.reduce(0, +) / 2
        var acc = 0
        for (i, len) in paragraphLengths.enumerated() {
            acc += len
            if acc >= half { return min(i + 1, paragraphLengths.count - 1) }
        }
        return paragraphLengths.count - 1
    }
}

/// 小标题文案纯逻辑；nil=不显示
enum WidgetTitlePolicy {
    static func text(content: WidgetTitleContent,
                     bookTitle: String, chapterTitle: String,
                     isFirstPage: Bool) -> String? {
        switch content {
        case .chapterExceptFirstPage:
            return isFirstPage ? nil : chapterTitle
        case .chapterAlways:
            return chapterTitle
        case .bookTitle:
            return bookTitle
        case .bookAndChapter:
            return bookTitle + " · " + chapterTitle
        }
    }
}

/// Aa 草稿模型（D-71）：打开面板时以生效设置建草稿，
/// 改动只改草稿实时预览正文；保存才写回 store 持久化，
/// 取消丢弃草稿恢复原样
struct ReaderSettingsDraft: Equatable {
    let original: ReaderSettings
    var draft: ReaderSettings
    init(original: ReaderSettings) {
        self.original = original
        self.draft = original
    }
    var isDirty: Bool { draft != original }
    /// 保存生效值
    var savedSettings: ReaderSettings { draft }
    /// 取消恢复值
    var cancelledSettings: ReaderSettings { original }
}
