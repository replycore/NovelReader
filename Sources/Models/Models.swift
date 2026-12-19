import Foundation
import SwiftUI

// MARK: - 书与章节

struct Book: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var title: String
    var author: String
    /// 小写扩展名，如 txt / epub / pdf
    var format: String
    /// Documents/Books/<id>/ 下的原文件名
    var fileName: String
    var addedAt: Date = Date()
    var lastReadAt: Date?
    var totalChapters: Int
    var currentChapter: Int = 0
    /// 全书进度 0...1（按章节估算）
    var progress: Double = 0
    /// 封面色种子（无封面图时生成色块封面）
    var coverSeed: Int = Int.random(in: 0..<6)

    var formatLabel: String { format.uppercased() }
}

struct Chapter: Identifiable, Codable, Hashable {
    var index: Int
    var title: String
    var paragraphs: [String]
    /// 图片页文件名（相对 Books/<bookID>/pages/，CBZ/DJVU 页面图）；
    /// 与 paragraphs 并存时阅读页可切换文本/页面图
    var imageNames: [String] = []

    var id: Int { index }
    var isImageChapter: Bool { !imageNames.isEmpty }

    /// 全章句子（朗读与高亮用），保留句末标点
    var sentences: [String] {
        paragraphs.flatMap { SentenceSplitter.split($0) }
    }
}

struct ParsedBook {
    var title: String
    var author: String
    var chapters: [Chapter]
}

// MARK: - 格式分波（D-04 / D-13）

enum BookFormat {
    /// 第一波真支持
    static let wave1: Set<String> = ["txt", "epub", "fb2", "html", "htm", "pdf", "cbz"]
    /// 第二波真支持（DOCX/RTF/MOBI 系/CBT/ZIP 容器/UMD 文本型）
    static let wave2: Set<String> = ["docx", "rtf", "mobi", "azw", "azw3", "prc",
                                     "cbt", "zip", "umd"]
    /// 第三波真支持：DOC 旧二进制（CFB+FIB+piece table，D-20）；
    /// MOBI HUFF/CDIC 与 KF8 重组在 MOBI.swift 内（D-19），扩展名同 wave2
    static let wave3: Set<String> = ["doc"]
    /// 部分支持：能解的解，解不了的抛带原因的 unsupportedFeature（D-14/D-16/D-21/D-24）
    /// CBR/RAR 仅 stored 条目；CHM 未压缩段 + LZX 实验性解码；
    /// DJVU 文本层 TXTa/TXTz（BZZ 真解，D-24）+ 页面图像 JB2/IW44 合成
    /// （D-25）；BGjp/FGjp/Smmr 层与 indirect 文档明确报错
    static let partial: Set<String> = ["cbr", "rar", "chm", "djvu"]
    /// 明确不支持（当前无整格式不支持；解不了的特性走 unsupportedFeature 带原因）
    static let unsupported: Set<String> = []
    static let supported: Set<String> = wave1.union(wave2).union(wave3).union(partial)
    static let allImportable: [String] = Array(supported.union(unsupported)).sorted()
}

enum ParseError: LocalizedError, Equatable {
    case unsupportedFormat(String)   // 明确不支持的格式
    /// 格式可识别但该文件用了暂不支持的特性，detail 写明原因（如 HUFF/CDIC、RAR 压缩、CHM LZX）
    case unsupportedFeature(String)
    case unknownFormat(String)
    case drmProtected
    case emptyContent
    case corrupt(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedFormat(let ext):
            return ".\(ext) 暂不支持导入"
        case .unsupportedFeature(let detail):
            return detail
        case .unknownFormat(let ext):
            return "无法识别的格式 .\(ext)"
        case .drmProtected:
            return "这本书带 DRM 保护，无法打开"
        case .emptyContent:
            return "没有解析到正文内容"
        case .corrupt(let detail):
            return "文件损坏或解析失败：\(detail)"
        }
    }
}

// MARK: - 阅读设置

enum ReaderFont: String, Codable, CaseIterable, Identifiable {
    case song = "宋体", kai = "楷体", hei = "黑体", yuan = "圆体"
    var id: String { rawValue }
    func font(size: Double) -> Font {
        // 宋/楷/圆为 iOS 可下载字体（D-41）：未下载时 custom 名
        // 静默回退系统字体，下载由 FontDownloadManager 触发，
        // 状态在 Aa 面板明示，不在此冒充已生效
        if let name = postScriptName(weight: .regular) {
            return .custom(name, size: size)
        }
        return .system(size: size)
    }
}

struct ReaderTheme: Identifiable, Equatable {
    let name: String
    let background: Color
    let text: Color
    let secondary: Color
    var id: String { name }

    static let all: [ReaderTheme] = [
        ReaderTheme(name: "纸白", background: Color(red: 0.99, green: 0.99, blue: 0.98),
                    text: Color(red: 0.15, green: 0.15, blue: 0.15), secondary: .gray),
        ReaderTheme(name: "米黄", background: Color(red: 0.96, green: 0.93, blue: 0.85),
                    text: Color(red: 0.25, green: 0.20, blue: 0.14), secondary: .brown),
        ReaderTheme(name: "护眼绿", background: Color(red: 0.85, green: 0.92, blue: 0.85),
                    text: Color(red: 0.16, green: 0.25, blue: 0.16), secondary: .green),
        ReaderTheme(name: "羊皮纸", background: Color(red: 0.93, green: 0.87, blue: 0.74),
                    text: Color(red: 0.32, green: 0.24, blue: 0.15), secondary: .brown),
        ReaderTheme(name: "深灰", background: Color(red: 0.18, green: 0.18, blue: 0.19),
                    text: Color(red: 0.85, green: 0.85, blue: 0.83), secondary: .gray),
        ReaderTheme(name: "纯黑", background: .black,
                    text: Color(red: 0.75, green: 0.75, blue: 0.73), secondary: .gray),
    ]
}

struct ReaderSettings: Codable, Equatable {
    var font: ReaderFont = .song
    /// 自定义字体 PostScript 名；非 nil 时覆盖 font（第六波字体导入）
    var customFontName: String? = nil
    var fontSize: Double = 19
    var fontWeight: ReaderFontWeight = .regular
    var letterSpacing: Double = 0
    var lineSpacing: Double = 8
    var paragraphSpacing: Double = 14
    var paragraphBlankLine: Bool = false
    var firstLineIndent: Int = 0 // 0/1/2 字
    var alignment: ReaderAlignment = .leading
    /// 旧版单边距；新版以 horizontalMargin 为准，保留字段兼容旧 JSON
    var margin: Double = 22
    var horizontalMargin: Double = 22
    var verticalMargin: Double = 24
    var themeName: String = "米黄"
    var useCustomColors: Bool = false
    var customBackgroundHex: String = "#F5EED8"
    var customTextHex: String = "#40331F"
    /// 阅读页亮度 0.3...1（黑色遮罩实现，不改系统亮度）
    var brightness: Double = 1
    var nightMode: Bool = false
    /// 跟随外观自动夜间（D-41）：深色外观且当前为浅色主题、
    /// 未用自定义色/背景图时，阅读页自动以纯黑主题渲染
    /// （只改显示不改存储的 themeName，切回浅色即恢复原主题）。
    /// 深色下手动点选浅色主题会关掉此项，尊重手动选择。
    var followAppearanceTheme: Bool = true
    /// 进夜间前的主题名，切回时恢复
    var preNightThemeName: String? = nil
    /// 背景图文件名（Documents/ReaderAssets/ 下），nil 为无
    var backgroundImageName: String? = nil
    var backgroundImageOpacity: Double = 0.35
    var headerEnabled: Bool = false
    var footerEnabled: Bool = true
    var headerContent: HeaderFooterContent = .chapterTitle
    var footerContent: HeaderFooterContent = .progress
    var progressStyle: ProgressStyle = .percent
    var pageTurnMode: PageTurnMode = .tapStep
    /// 翻页动画（第六波追加）；滚动模式不播
    var pageAnimation: PageAnimation = .cover
    /// 左右点按区各占屏宽比例 0.2...0.45
    var tapZoneRatio: Double = 1.0 / 3.0
    var traditional: Bool = false
    var autoScroll: Bool = false
    var autoScrollSpeed: Double = 30 // pt/s

    var theme: ReaderTheme {
        ReaderTheme.all.first { $0.name == themeName } ?? ReaderTheme.all[1]
    }
    var effectiveBackground: Color {
        useCustomColors ? Color(hex: customBackgroundHex) : theme.background
    }
    var effectiveText: Color {
        useCustomColors ? Color(hex: customTextHex) : theme.text
    }

    init() {}

    // 旧 JSON 兼容：所有字段 decodeIfPresent 缺省回退默认值；
    // 旧版只有 margin 时 horizontalMargin 跟随 margin（第六波）
    private enum CodingKeys: String, CodingKey {
        case font, customFontName, fontSize, fontWeight, letterSpacing
        case lineSpacing, paragraphSpacing, paragraphBlankLine, firstLineIndent
        case alignment, margin, horizontalMargin, verticalMargin, themeName
        case useCustomColors, customBackgroundHex, customTextHex, brightness
        case nightMode, followAppearanceTheme, preNightThemeName, backgroundImageName
        case backgroundImageOpacity, headerEnabled, footerEnabled
        case headerContent, footerContent, progressStyle, pageTurnMode, pageAnimation
        case tapZoneRatio, traditional, autoScroll, autoScrollSpeed
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ReaderSettings()
        font = try c.decodeIfPresent(ReaderFont.self, forKey: .font) ?? d.font
        customFontName = try c.decodeIfPresent(String.self, forKey: .customFontName)
        fontSize = try c.decodeIfPresent(Double.self, forKey: .fontSize) ?? d.fontSize
        fontWeight = try c.decodeIfPresent(ReaderFontWeight.self, forKey: .fontWeight) ?? d.fontWeight
        letterSpacing = try c.decodeIfPresent(Double.self, forKey: .letterSpacing) ?? d.letterSpacing
        lineSpacing = try c.decodeIfPresent(Double.self, forKey: .lineSpacing) ?? d.lineSpacing
        paragraphSpacing = try c.decodeIfPresent(Double.self, forKey: .paragraphSpacing) ?? d.paragraphSpacing
        paragraphBlankLine = try c.decodeIfPresent(Bool.self, forKey: .paragraphBlankLine) ?? d.paragraphBlankLine
        firstLineIndent = try c.decodeIfPresent(Int.self, forKey: .firstLineIndent) ?? d.firstLineIndent
        alignment = try c.decodeIfPresent(ReaderAlignment.self, forKey: .alignment) ?? d.alignment
        margin = try c.decodeIfPresent(Double.self, forKey: .margin) ?? d.margin
        horizontalMargin = try c.decodeIfPresent(Double.self, forKey: .horizontalMargin) ?? margin
        verticalMargin = try c.decodeIfPresent(Double.self, forKey: .verticalMargin) ?? d.verticalMargin
        themeName = try c.decodeIfPresent(String.self, forKey: .themeName) ?? d.themeName
        useCustomColors = try c.decodeIfPresent(Bool.self, forKey: .useCustomColors) ?? d.useCustomColors
        customBackgroundHex = try c.decodeIfPresent(String.self, forKey: .customBackgroundHex) ?? d.customBackgroundHex
        customTextHex = try c.decodeIfPresent(String.self, forKey: .customTextHex) ?? d.customTextHex
        brightness = try c.decodeIfPresent(Double.self, forKey: .brightness) ?? d.brightness
        nightMode = try c.decodeIfPresent(Bool.self, forKey: .nightMode) ?? d.nightMode
        followAppearanceTheme = try c.decodeIfPresent(Bool.self, forKey: .followAppearanceTheme) ?? d.followAppearanceTheme
        preNightThemeName = try c.decodeIfPresent(String.self, forKey: .preNightThemeName)
        backgroundImageName = try c.decodeIfPresent(String.self, forKey: .backgroundImageName)
        backgroundImageOpacity = try c.decodeIfPresent(Double.self, forKey: .backgroundImageOpacity) ?? d.backgroundImageOpacity
        headerEnabled = try c.decodeIfPresent(Bool.self, forKey: .headerEnabled) ?? d.headerEnabled
        footerEnabled = try c.decodeIfPresent(Bool.self, forKey: .footerEnabled) ?? d.footerEnabled
        headerContent = try c.decodeIfPresent(HeaderFooterContent.self, forKey: .headerContent) ?? d.headerContent
        footerContent = try c.decodeIfPresent(HeaderFooterContent.self, forKey: .footerContent) ?? d.footerContent
        progressStyle = try c.decodeIfPresent(ProgressStyle.self, forKey: .progressStyle) ?? d.progressStyle
        pageTurnMode = try c.decodeIfPresent(PageTurnMode.self, forKey: .pageTurnMode) ?? d.pageTurnMode
        pageAnimation = try c.decodeIfPresent(PageAnimation.self, forKey: .pageAnimation) ?? d.pageAnimation
        tapZoneRatio = try c.decodeIfPresent(Double.self, forKey: .tapZoneRatio) ?? d.tapZoneRatio
        traditional = try c.decodeIfPresent(Bool.self, forKey: .traditional) ?? d.traditional
        autoScroll = try c.decodeIfPresent(Bool.self, forKey: .autoScroll) ?? d.autoScroll
        autoScrollSpeed = try c.decodeIfPresent(Double.self, forKey: .autoScrollSpeed) ?? d.autoScrollSpeed
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(font, forKey: .font)
        try c.encodeIfPresent(customFontName, forKey: .customFontName)
        try c.encode(fontSize, forKey: .fontSize)
        try c.encode(fontWeight, forKey: .fontWeight)
        try c.encode(letterSpacing, forKey: .letterSpacing)
        try c.encode(lineSpacing, forKey: .lineSpacing)
        try c.encode(paragraphSpacing, forKey: .paragraphSpacing)
        try c.encode(paragraphBlankLine, forKey: .paragraphBlankLine)
        try c.encode(firstLineIndent, forKey: .firstLineIndent)
        try c.encode(alignment, forKey: .alignment)
        try c.encode(margin, forKey: .margin)
        try c.encode(horizontalMargin, forKey: .horizontalMargin)
        try c.encode(verticalMargin, forKey: .verticalMargin)
        try c.encode(themeName, forKey: .themeName)
        try c.encode(useCustomColors, forKey: .useCustomColors)
        try c.encode(customBackgroundHex, forKey: .customBackgroundHex)
        try c.encode(customTextHex, forKey: .customTextHex)
        try c.encode(brightness, forKey: .brightness)
        try c.encode(nightMode, forKey: .nightMode)
        try c.encode(followAppearanceTheme, forKey: .followAppearanceTheme)
        try c.encodeIfPresent(preNightThemeName, forKey: .preNightThemeName)
        try c.encodeIfPresent(backgroundImageName, forKey: .backgroundImageName)
        try c.encode(backgroundImageOpacity, forKey: .backgroundImageOpacity)
        try c.encode(headerEnabled, forKey: .headerEnabled)
        try c.encode(footerEnabled, forKey: .footerEnabled)
        try c.encode(headerContent, forKey: .headerContent)
        try c.encode(footerContent, forKey: .footerContent)
        try c.encode(progressStyle, forKey: .progressStyle)
        try c.encode(pageTurnMode, forKey: .pageTurnMode)
        try c.encode(pageAnimation, forKey: .pageAnimation)
        try c.encode(tapZoneRatio, forKey: .tapZoneRatio)
        try c.encode(traditional, forKey: .traditional)
        try c.encode(autoScroll, forKey: .autoScroll)
        try c.encode(autoScrollSpeed, forKey: .autoScrollSpeed)
    }
}

// MARK: - TTS 设置与过滤规则

/// 默认停顿（第六波 srv 定减半）：只改默认值，已保存的用户设置不迁移覆盖
struct PauseSettings: Codable, Equatable {
    var comma: Int = 100        // 逗号/顿号
    var semicolon: Int = 150    // 分号/冒号
    var sentence: Int = 250     // 句间
    var ellipsis: Int = 300     // 省略号
    var paragraph: Int = 500    // 段落
    var title: Int = 400        // 章节标题后
}

/// 朗读引擎：Azure 内置 / 爱阅记 .nrs 导入配置（D-43）
enum TTSEngine: String, Codable, Equatable {
    case azure
    case nrs
}

struct TTSSettings: Codable, Equatable {
    /// 当前引擎（D-43），旧 JSON 无此字段默认 Azure
    var engine: TTSEngine = .azure
    /// engine=.nrs 时选中的导入配置 ID（配置本体存沙盒，见 LibraryStore）
    var nrsConfigID: String?
    var region: String = "eastasia"
    var voice: String = "zh-CN-XiaoxiaoNeural"
    /// 自定义音色名（高级手动输入）；非空时覆盖 voice 作 SSML voice name
    var customVoiceName: String = ""
    var rate: Double = 0    // -50...100 (%)
    var pitch: Double = 0   // -50...50 (%)
    var pauses = PauseSettings()
    var backgroundPlayback: Bool = true
    var sleepMinutes: Int = 0 // 0 = 不定时
    /// 提前缓存字符数 0...10000（第六波追加）：播放时向后预合成到
    /// 已缓存未播字符达到该数；0 = 关闭，只合成当前句
    var preCacheChars: Int = 1000
    /// 已播放音频落盘保留天数 0...90（第六波追加）；0 = 不保留已播缓存
    var audioCacheDays: Int = 7
    /// 自然听书韵律（D-45）：独立开关/风格/策略/强度/边界停顿，
    /// 旧 JSON 无此字段取默认（开+小说+Hybrid+自然）
    var prosody = ProsodySettings()

    /// 恢复默认（D-41）：语速/音调/停顿/缓存/睡眠/后台回默认；
    /// 区域、音色与引擎选择保留（密钥不在本结构、过滤规则独立，均不动）
    mutating func resetToDefaultsKeepingVoice() {
        let d = TTSSettings()
        rate = d.rate; pitch = d.pitch; pauses = d.pauses
        backgroundPlayback = d.backgroundPlayback
        sleepMinutes = d.sleepMinutes
        preCacheChars = d.preCacheChars
        audioCacheDays = d.audioCacheDays
        prosody = d.prosody
    }

    var effectiveVoice: String {
        let custom = customVoiceName.trimmingCharacters(in: .whitespaces)
        return custom.isEmpty ? voice : custom
    }

    static let regions = ["eastasia", "southeastasia", "eastus", "westeurope"]
    /// 兼容旧引用；完整内置表见 AzureVoice.builtin（第六波扩至 30 个）
    static var voices: [(id: String, name: String)] {
        AzureVoice.builtin.map { ($0.shortName, $0.name) }
    }

    init() {}
    private enum CodingKeys: String, CodingKey {
        case engine, nrsConfigID, region, voice, customVoiceName, rate, pitch, pauses
        case backgroundPlayback, sleepMinutes, preCacheChars, audioCacheDays, prosody
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = TTSSettings()
        engine = try c.decodeIfPresent(TTSEngine.self, forKey: .engine) ?? d.engine
        nrsConfigID = try c.decodeIfPresent(String.self, forKey: .nrsConfigID)
        region = try c.decodeIfPresent(String.self, forKey: .region) ?? d.region
        voice = try c.decodeIfPresent(String.self, forKey: .voice) ?? d.voice
        customVoiceName = try c.decodeIfPresent(String.self, forKey: .customVoiceName) ?? ""
        rate = try c.decodeIfPresent(Double.self, forKey: .rate) ?? d.rate
        pitch = try c.decodeIfPresent(Double.self, forKey: .pitch) ?? d.pitch
        pauses = try c.decodeIfPresent(PauseSettings.self, forKey: .pauses) ?? d.pauses
        backgroundPlayback = try c.decodeIfPresent(Bool.self, forKey: .backgroundPlayback) ?? d.backgroundPlayback
        sleepMinutes = try c.decodeIfPresent(Int.self, forKey: .sleepMinutes) ?? d.sleepMinutes
        preCacheChars = min(max(try c.decodeIfPresent(Int.self, forKey: .preCacheChars)
                                ?? d.preCacheChars, 0), 10000)
        audioCacheDays = min(max(try c.decodeIfPresent(Int.self, forKey: .audioCacheDays)
                                 ?? d.audioCacheDays, 0), 90)
        prosody = try c.decodeIfPresent(ProsodySettings.self, forKey: .prosody)
            ?? d.prosody
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(engine, forKey: .engine)
        try c.encodeIfPresent(nrsConfigID, forKey: .nrsConfigID)
        try c.encode(region, forKey: .region)
        try c.encode(voice, forKey: .voice)
        try c.encode(customVoiceName, forKey: .customVoiceName)
        try c.encode(rate, forKey: .rate)
        try c.encode(pitch, forKey: .pitch)
        try c.encode(pauses, forKey: .pauses)
        try c.encode(backgroundPlayback, forKey: .backgroundPlayback)
        try c.encode(sleepMinutes, forKey: .sleepMinutes)
        try c.encode(preCacheChars, forKey: .preCacheChars)
        try c.encode(audioCacheDays, forKey: .audioCacheDays)
        try c.encode(prosody, forKey: .prosody)
    }
}

enum FilterAction: String, Codable, CaseIterable, Identifiable {
    case delete = "删除"
    case replace = "替换"
    case skipSentence = "跳过整句"
    case pronounce = "改读"
    var id: String { rawValue }
    var needsReplacement: Bool { self == .replace || self == .pronounce }
}

struct FilterRule: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var keyword: String
    var action: FilterAction
    var replacement: String = ""
    var isRegex: Bool = false
    var enabled: Bool = true

    static let defaults: [FilterRule] = [
        FilterRule(keyword: "本章完", action: .delete),
        FilterRule(keyword: "求推荐票", action: .skipSentence),
        FilterRule(keyword: "淼", action: .replace, replacement: "水"),
    ]
}

struct FilterHit: Identifiable, Equatable {
    var id: UUID
    var keyword: String
    var action: FilterAction
    var count: Int
}

// MARK: - 句子切分

enum SentenceSplitter {
    /// 按句末标点切分，标点留在句尾；无标点的尾巴单独成句
    static func split(_ text: String) -> [String] {
        var result: [String] = []
        var current = ""
        let enders: Set<Character> = ["。", "！", "？", "!", "?", "…"]
        var chars = Array(text)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            current.append(c)
            if enders.contains(c) {
                // 连续省略号/感叹号并入同一句
                while i + 1 < chars.count, enders.contains(chars[i + 1]) {
                    i += 1
                    current.append(chars[i])
                }
                // 句末引号并入
                while i + 1 < chars.count, "”’」』）)".contains(chars[i + 1]) {
                    i += 1
                    current.append(chars[i])
                }
                let trimmed = current.trimmingCharacters(in: .whitespaces)
                if !trimmed.isEmpty { result.append(trimmed) }
                current = ""
            }
            i += 1
        }
        let tail = current.trimmingCharacters(in: .whitespaces)
        if !tail.isEmpty { result.append(tail) }
        return result
    }
}

// MARK: - 简繁转换（D-12）

enum ChineseConverter {
    static func toTraditional(_ text: String) -> String { transform(text, "Hans-Hant") }
    static func toSimplified(_ text: String) -> String { transform(text, "Hant-Hans") }
    static func convert(_ text: String, traditional: Bool) -> String {
        traditional ? toTraditional(text) : text
    }
    private static func transform(_ text: String, _ name: String) -> String {
        let mutable = NSMutableString(string: text)
        CFStringTransform(mutable, nil, name as CFString, false)
        return mutable as String
    }
}
