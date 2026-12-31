import Foundation
import SwiftUI

/// 容错解码（审计 H3/M9）：字段缺失/类型不符/枚举未知 rawValue
/// 一律返回 nil 走默认值，不让单个坏字段拖垮整包 settings。
extension KeyedDecodingContainer {
    func decodeTolerant<T: Decodable>(_ type: T.Type, forKey key: Key) -> T? {
        (try? decodeIfPresent(type, forKey: key)) ?? nil
    }
}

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
    /// 当前章内阅读锚点段下标（D-96）：打开书籍定位到
    /// 上次读到的段，不再只记章回章首；旧数据缺省 0
    var currentParagraph: Int = 0
    /// 卷页长段切块下标（D-96）：与 currentParagraph
    /// 一起定位到上次那一页，滚动/点按模式恒 0
    var currentParagraphChunk: Int = 0
    /// 全书进度 0...1（按章节估算）
    var progress: Double = 0
    /// 封面色种子（无封面图时生成色块封面）
    var coverSeed: Int = Int.random(in: 0..<6)
    /// 累计阅读时长秒（第九波 D-46，前台停留+防挂机累计）
    var readingSeconds: Double = 0
    /// 全书总字数（导入时按章节段落统计；旧书为 0，打开时回填）
    var totalCharacters: Int = 0
    /// 已读字数（按当前章之前章节+本章锚点段估算，打开/换章回填）
    var readCharacters: Int = 0
    /// 所属书架分组（第十二波 D-50），nil=未分组
    var groupID: UUID? = nil
    /// 自定义封面文件名（Books/<id>/ 下，第十二波 D-50），nil=默认色块封面
    var customCoverFileName: String? = nil

    var formatLabel: String { format.uppercased() }

    init(id: UUID = UUID(), title: String, author: String, format: String,
         fileName: String, addedAt: Date = Date(), lastReadAt: Date? = nil,
         totalChapters: Int, currentChapter: Int = 0,
         currentParagraph: Int = 0, currentParagraphChunk: Int = 0,
         progress: Double = 0,
         coverSeed: Int = Int.random(in: 0..<6), readingSeconds: Double = 0,
         totalCharacters: Int = 0, readCharacters: Int = 0,
         groupID: UUID? = nil, customCoverFileName: String? = nil) {
        self.id = id; self.title = title; self.author = author
        self.format = format; self.fileName = fileName; self.addedAt = addedAt
        self.lastReadAt = lastReadAt; self.totalChapters = totalChapters
        self.currentChapter = currentChapter
        self.currentParagraph = currentParagraph
        self.currentParagraphChunk = currentParagraphChunk
        self.progress = progress
        self.coverSeed = coverSeed; self.readingSeconds = readingSeconds
        self.totalCharacters = totalCharacters
        self.readCharacters = readCharacters
        self.groupID = groupID
        self.customCoverFileName = customCoverFileName
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, author, format, fileName, addedAt, lastReadAt
        case totalChapters, currentChapter, currentParagraph
        case currentParagraphChunk, progress, coverSeed
        case readingSeconds, totalCharacters, readCharacters
        case groupID, customCoverFileName
    }
    // 旧 library.json 无统计字段：decodeIfPresent 取默认，不丢书架
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        author = try c.decode(String.self, forKey: .author)
        format = try c.decode(String.self, forKey: .format)
        fileName = try c.decode(String.self, forKey: .fileName)
        addedAt = try c.decodeIfPresent(Date.self, forKey: .addedAt) ?? Date()
        lastReadAt = try c.decodeIfPresent(Date.self, forKey: .lastReadAt)
        totalChapters = try c.decode(Int.self, forKey: .totalChapters)
        currentChapter = try c.decodeIfPresent(Int.self, forKey: .currentChapter) ?? 0
        currentParagraph = try c.decodeIfPresent(
            Int.self, forKey: .currentParagraph) ?? 0
        currentParagraphChunk = try c.decodeIfPresent(
            Int.self, forKey: .currentParagraphChunk) ?? 0
        progress = try c.decodeIfPresent(Double.self, forKey: .progress) ?? 0
        coverSeed = try c.decodeIfPresent(Int.self, forKey: .coverSeed) ?? 0
        readingSeconds = try c.decodeIfPresent(Double.self, forKey: .readingSeconds) ?? 0
        totalCharacters = try c.decodeIfPresent(Int.self, forKey: .totalCharacters) ?? 0
        readCharacters = try c.decodeIfPresent(Int.self, forKey: .readCharacters) ?? 0
        groupID = try c.decodeIfPresent(UUID.self, forKey: .groupID)
        customCoverFileName = try c.decodeIfPresent(String.self,
                                                    forKey: .customCoverFileName)
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id); try c.encode(title, forKey: .title)
        try c.encode(author, forKey: .author); try c.encode(format, forKey: .format)
        try c.encode(fileName, forKey: .fileName); try c.encode(addedAt, forKey: .addedAt)
        try c.encodeIfPresent(lastReadAt, forKey: .lastReadAt)
        try c.encode(totalChapters, forKey: .totalChapters)
        try c.encode(currentChapter, forKey: .currentChapter)
        try c.encode(currentParagraph, forKey: .currentParagraph)
        try c.encode(currentParagraphChunk,
                     forKey: .currentParagraphChunk)
        try c.encode(progress, forKey: .progress)
        try c.encode(coverSeed, forKey: .coverSeed)
        try c.encode(readingSeconds, forKey: .readingSeconds)
        try c.encode(totalCharacters, forKey: .totalCharacters)
        try c.encode(readCharacters, forKey: .readCharacters)
        try c.encodeIfPresent(groupID, forKey: .groupID)
        try c.encodeIfPresent(customCoverFileName, forKey: .customCoverFileName)
    }
}

/// 章内嵌图（第九波 D-46）：EPUB/MOBI 原文 img 位置提取落盘
/// Books/<id>/images/<fileName>，paragraphIndex 为插入点
/// （该段之前显示；== paragraphs.count 表示章末）。
struct InlineImage: Codable, Equatable, Hashable {
    var paragraphIndex: Int
    var fileName: String
}

struct Chapter: Identifiable, Codable, Hashable {
    var index: Int
    var title: String
    var paragraphs: [String]
    /// 图片页文件名（相对 Books/<bookID>/pages/，CBZ/DJVU 页面图）；
    /// 与 paragraphs 并存时阅读页可切换文本/页面图
    var imageNames: [String] = []
    /// 内嵌图（EPUB/MOBI，第九波）；旧 chapters.json 无此字段取空
    var inlineImages: [InlineImage] = []

    var id: Int { index }

    init(index: Int, title: String, paragraphs: [String],
         imageNames: [String] = [], inlineImages: [InlineImage] = []) {
        self.index = index; self.title = title; self.paragraphs = paragraphs
        self.imageNames = imageNames; self.inlineImages = inlineImages
    }
    private enum CodingKeys: String, CodingKey {
        case index, title, paragraphs, imageNames, inlineImages
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        index = try c.decode(Int.self, forKey: .index)
        title = try c.decode(String.self, forKey: .title)
        paragraphs = try c.decode([String].self, forKey: .paragraphs)
        imageNames = try c.decodeIfPresent([String].self, forKey: .imageNames) ?? []
        inlineImages = try c.decodeIfPresent([InlineImage].self,
                                             forKey: .inlineImages) ?? []
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(index, forKey: .index); try c.encode(title, forKey: .title)
        try c.encode(paragraphs, forKey: .paragraphs)
        try c.encode(imageNames, forKey: .imageNames)
        try c.encode(inlineImages, forKey: .inlineImages)
    }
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
    /// 第九波真支持：CBR/RAR 经 UnRAR 解压（D-47，含包内书）
    static let wave4: Set<String> = ["cbr", "rar"]
    /// 部分支持：能解的解，解不了的抛带原因的 unsupportedFeature（D-16/D-21/D-24）
    /// CHM 未压缩段 + LZX 实验性解码；
    /// DJVU 文本层 TXTa/TXTz（BZZ 真解，D-24）+ 页面图像 JB2/IW44 合成
    /// （D-25）；BGjp/FGjp/Smmr 层与 indirect 文档明确报错
    static let partial: Set<String> = ["chm", "djvu"]
    /// 明确不支持（当前无整格式不支持；解不了的特性走 unsupportedFeature 带原因）
    static let unsupported: Set<String> = []
    static let supported: Set<String> = wave1.union(wave2).union(wave3).union(wave4).union(partial)
    /// 尚无真实文件样本验证的格式（第十三波 D-52 设置页标注）：
    /// AZW3/KF8 内嵌图映射与 UMD 真实块序变体只经构造样本/
    /// 规格验证，不与已真机验证格式同等宣称
    static let unverifiedWithRealSamples: Set<String> = ["azw3", "umd"]
    /// 设置页格式标签：未验证格式带 * 后缀
    static func settingsLabel(for format: String) -> String {
        let upper = format.uppercased()
        return unverifiedWithRealSamples.contains(format.lowercased())
            ? upper + "*" : upper
    }
    static let allImportable: [String] = Array(supported.union(unsupported)).sorted()

    /// 打开方式（D-130）：每个可导入扩展名对应的
    /// UTType 标识，与 project.yml 的
    /// CFBundleDocumentTypes / UTImportedTypeDeclarations
    /// 一一对应（改一处须同步另一处，单测锁覆盖面）。
    /// 系统已有类型用系统标识，无系统类型的电子书格式
    /// 用 com.novelreader.* 导入类型声明扩展名标签。
    static let documentTypeIdentifiers: [String: String] = [
        "txt": "public.plain-text",
        "epub": "org.idpf.epub-container",
        "pdf": "com.adobe.pdf",
        "html": "public.html",
        "htm": "public.html",
        "docx": "org.openxmlformats.wordprocessingml.document",
        "doc": "com.microsoft.word.doc",
        "rtf": "public.rtf",
        "zip": "public.zip-archive",
        "rar": "com.rarlab.rar-archive",
        "fb2": "com.novelreader.fb2",
        "mobi": "com.novelreader.mobi",
        "azw": "com.novelreader.azw",
        "azw3": "com.novelreader.azw3",
        "prc": "com.novelreader.prc",
        "cbz": "com.novelreader.cbz",
        "cbt": "com.novelreader.cbt",
        "cbr": "com.novelreader.cbr",
        "umd": "com.novelreader.umd",
        "chm": "com.novelreader.chm",
        "djvu": "com.novelreader.djvu",
    ]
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
    /// 字体/背景各自亮度 0.3...1（D-90 主题页）：按比例
    /// 缩放颜色 RGB，与整体 brightness 遮罩叠加
    var textBrightness: Double = 1
    var backgroundBrightness: Double = 1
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
    // 第十一波自定义增强（D-49）：页眉页脚对齐、点按动作、长按选词
    var headerAlignment: HeaderFooterAlignment = .leading
    var footerAlignment: HeaderFooterAlignment = .trailing
    var leftTapAction: TapAction = .previousPage
    var rightTapAction: TapAction = .nextPage
    var centerTapAction: TapAction = .toggleBars
    var textSelectionEnabled: Bool = true
    var traditional: Bool = false
    var autoScroll: Bool = false
    var autoScrollSpeed: Double = 30 // pt/s
    // D-71 阅读布局配置（参考布局编辑器分区）：常规/大标题/
    // 正文加粗/页面双页/小部件，全部真接渲染，旧 JSON 缺省
    /// 布局配置名（常规区可改，存预设时作默认名）
    var layoutName: String = "简洁"
    /// 状态栏常显；关时菜单隐藏后状态栏一并隐藏
    var statusBarAlwaysVisible: Bool = true
    /// 大标题：章首大标题显示/对齐/上边距/与正文距/与字数行距
    var showChapterTitle: Bool = true
    var titleAlignment: HeaderFooterAlignment = .leading
    var titleTopMargin: Double = 0
    var titleBodySpacing: Double = 14
    var titleParagraphSpacing: Double = 0
    /// 正文加粗量 0...1（描边加粗，导入字体同样生效，
    /// 与离散字重叠加；0=不额外加粗）
    var boldAmount: Double = 0
    /// 页面排版：单页/双页 + 横屏自动双页与双页线参数
    var pageLayoutMode: PageLayoutMode = .single
    var landscapeAutoDoublePage: Bool = true
    var doublePageLineEnabled: Bool = true
    var doublePageGap: Double = 35
    var doublePageLineWidth: Double = 1
    var doublePageLineHeightRatio: Double = 0.8
    var doublePageLineOpacity: Double = 0.8
    /// 小部件（小标题）：字号/位置/偏移/标题内容口径
    var widgetTitleEnabled: Bool = false
    var widgetFontSize: Double = 12
    var widgetTitlePosition: WidgetTitlePosition = .topLeading
    var widgetOffsetX: Double = 0
    var widgetOffsetY: Double = 0
    var widgetTitleContent: WidgetTitleContent = .chapterExceptFirstPage

    var theme: ReaderTheme {
        ReaderTheme.all.first { $0.name == themeName } ?? ReaderTheme.all[1]
    }
    var effectiveBackground: Color {
        (useCustomColors ? Color(hex: customBackgroundHex)
                         : theme.background)
            .scaledBrightness(backgroundBrightness)
    }
    var effectiveText: Color {
        (useCustomColors ? Color(hex: customTextHex) : theme.text)
            .scaledBrightness(textBrightness)
    }

    init() {}

    // 旧 JSON 兼容：所有字段 decodeIfPresent 缺省回退默认值；
    // 旧版只有 margin 时 horizontalMargin 跟随 margin（第六波）
    private enum CodingKeys: String, CodingKey {
        case font, customFontName, fontSize, fontWeight, letterSpacing
        case lineSpacing, paragraphSpacing, paragraphBlankLine, firstLineIndent
        case alignment, margin, horizontalMargin, verticalMargin, themeName
        case useCustomColors, customBackgroundHex, customTextHex, brightness
        case textBrightness, backgroundBrightness
        case nightMode, followAppearanceTheme, preNightThemeName, backgroundImageName
        case backgroundImageOpacity, headerEnabled, footerEnabled
        case headerContent, footerContent, progressStyle, pageTurnMode, pageAnimation
        case tapZoneRatio, traditional, autoScroll, autoScrollSpeed
        case headerAlignment, footerAlignment
        case leftTapAction, rightTapAction, centerTapAction
        case textSelectionEnabled
        case layoutName, statusBarAlwaysVisible
        case showChapterTitle, titleAlignment, titleTopMargin
        case titleBodySpacing, titleParagraphSpacing, boldAmount
        case pageLayoutMode, landscapeAutoDoublePage
        case doublePageLineEnabled, doublePageGap
        case doublePageLineWidth, doublePageLineHeightRatio
        case doublePageLineOpacity, widgetTitleEnabled
        case widgetFontSize, widgetTitlePosition
        case widgetOffsetX, widgetOffsetY, widgetTitleContent
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ReaderSettings()
        font = c.decodeTolerant(ReaderFont.self, forKey: .font) ?? d.font
        customFontName = try c.decodeIfPresent(String.self, forKey: .customFontName)
        fontSize = try c.decodeIfPresent(Double.self, forKey: .fontSize) ?? d.fontSize
        fontWeight = c.decodeTolerant(ReaderFontWeight.self, forKey: .fontWeight) ?? d.fontWeight
        letterSpacing = try c.decodeIfPresent(Double.self, forKey: .letterSpacing) ?? d.letterSpacing
        lineSpacing = try c.decodeIfPresent(Double.self, forKey: .lineSpacing) ?? d.lineSpacing
        paragraphSpacing = try c.decodeIfPresent(Double.self, forKey: .paragraphSpacing) ?? d.paragraphSpacing
        paragraphBlankLine = try c.decodeIfPresent(Bool.self, forKey: .paragraphBlankLine) ?? d.paragraphBlankLine
        firstLineIndent = try c.decodeIfPresent(Int.self, forKey: .firstLineIndent) ?? d.firstLineIndent
        alignment = c.decodeTolerant(ReaderAlignment.self, forKey: .alignment) ?? d.alignment
        margin = try c.decodeIfPresent(Double.self, forKey: .margin) ?? d.margin
        horizontalMargin = try c.decodeIfPresent(Double.self, forKey: .horizontalMargin) ?? margin
        verticalMargin = try c.decodeIfPresent(Double.self, forKey: .verticalMargin) ?? d.verticalMargin
        themeName = try c.decodeIfPresent(String.self, forKey: .themeName) ?? d.themeName
        useCustomColors = try c.decodeIfPresent(Bool.self, forKey: .useCustomColors) ?? d.useCustomColors
        customBackgroundHex = try c.decodeIfPresent(String.self, forKey: .customBackgroundHex) ?? d.customBackgroundHex
        customTextHex = try c.decodeIfPresent(String.self, forKey: .customTextHex) ?? d.customTextHex
        brightness = try c.decodeIfPresent(Double.self, forKey: .brightness) ?? d.brightness
        textBrightness = try c.decodeIfPresent(Double.self, forKey: .textBrightness) ?? d.textBrightness
        backgroundBrightness = try c.decodeIfPresent(Double.self, forKey: .backgroundBrightness) ?? d.backgroundBrightness
        nightMode = try c.decodeIfPresent(Bool.self, forKey: .nightMode) ?? d.nightMode
        followAppearanceTheme = try c.decodeIfPresent(Bool.self, forKey: .followAppearanceTheme) ?? d.followAppearanceTheme
        preNightThemeName = try c.decodeIfPresent(String.self, forKey: .preNightThemeName)
        backgroundImageName = try c.decodeIfPresent(String.self, forKey: .backgroundImageName)
        backgroundImageOpacity = try c.decodeIfPresent(Double.self, forKey: .backgroundImageOpacity) ?? d.backgroundImageOpacity
        headerEnabled = try c.decodeIfPresent(Bool.self, forKey: .headerEnabled) ?? d.headerEnabled
        footerEnabled = try c.decodeIfPresent(Bool.self, forKey: .footerEnabled) ?? d.footerEnabled
        headerContent = c.decodeTolerant(HeaderFooterContent.self, forKey: .headerContent) ?? d.headerContent
        footerContent = c.decodeTolerant(HeaderFooterContent.self, forKey: .footerContent) ?? d.footerContent
        progressStyle = c.decodeTolerant(ProgressStyle.self, forKey: .progressStyle) ?? d.progressStyle
        pageTurnMode = c.decodeTolerant(PageTurnMode.self, forKey: .pageTurnMode) ?? d.pageTurnMode
        pageAnimation = c.decodeTolerant(PageAnimation.self, forKey: .pageAnimation) ?? d.pageAnimation
        tapZoneRatio = try c.decodeIfPresent(Double.self, forKey: .tapZoneRatio) ?? d.tapZoneRatio
        traditional = try c.decodeIfPresent(Bool.self, forKey: .traditional) ?? d.traditional
        autoScroll = try c.decodeIfPresent(Bool.self, forKey: .autoScroll) ?? d.autoScroll
        autoScrollSpeed = try c.decodeIfPresent(Double.self, forKey: .autoScrollSpeed) ?? d.autoScrollSpeed
        headerAlignment = c.decodeTolerant(HeaderFooterAlignment.self, forKey: .headerAlignment) ?? d.headerAlignment
        footerAlignment = c.decodeTolerant(HeaderFooterAlignment.self, forKey: .footerAlignment) ?? d.footerAlignment
        leftTapAction = c.decodeTolerant(TapAction.self, forKey: .leftTapAction) ?? d.leftTapAction
        rightTapAction = c.decodeTolerant(TapAction.self, forKey: .rightTapAction) ?? d.rightTapAction
        centerTapAction = c.decodeTolerant(TapAction.self, forKey: .centerTapAction) ?? d.centerTapAction
        textSelectionEnabled = try c.decodeIfPresent(Bool.self, forKey: .textSelectionEnabled) ?? d.textSelectionEnabled
        layoutName = try c.decodeIfPresent(String.self, forKey: .layoutName) ?? d.layoutName
        statusBarAlwaysVisible = try c.decodeIfPresent(Bool.self, forKey: .statusBarAlwaysVisible) ?? d.statusBarAlwaysVisible
        showChapterTitle = try c.decodeIfPresent(Bool.self, forKey: .showChapterTitle) ?? d.showChapterTitle
        titleAlignment = c.decodeTolerant(HeaderFooterAlignment.self, forKey: .titleAlignment) ?? d.titleAlignment
        titleTopMargin = try c.decodeIfPresent(Double.self, forKey: .titleTopMargin) ?? d.titleTopMargin
        titleBodySpacing = try c.decodeIfPresent(Double.self, forKey: .titleBodySpacing) ?? d.titleBodySpacing
        titleParagraphSpacing = try c.decodeIfPresent(Double.self, forKey: .titleParagraphSpacing) ?? d.titleParagraphSpacing
        boldAmount = try c.decodeIfPresent(Double.self, forKey: .boldAmount) ?? d.boldAmount
        pageLayoutMode = c.decodeTolerant(PageLayoutMode.self, forKey: .pageLayoutMode) ?? d.pageLayoutMode
        landscapeAutoDoublePage = try c.decodeIfPresent(Bool.self, forKey: .landscapeAutoDoublePage) ?? d.landscapeAutoDoublePage
        doublePageLineEnabled = try c.decodeIfPresent(Bool.self, forKey: .doublePageLineEnabled) ?? d.doublePageLineEnabled
        doublePageGap = try c.decodeIfPresent(Double.self, forKey: .doublePageGap) ?? d.doublePageGap
        doublePageLineWidth = try c.decodeIfPresent(Double.self, forKey: .doublePageLineWidth) ?? d.doublePageLineWidth
        doublePageLineHeightRatio = try c.decodeIfPresent(Double.self, forKey: .doublePageLineHeightRatio) ?? d.doublePageLineHeightRatio
        doublePageLineOpacity = try c.decodeIfPresent(Double.self, forKey: .doublePageLineOpacity) ?? d.doublePageLineOpacity
        widgetTitleEnabled = try c.decodeIfPresent(Bool.self, forKey: .widgetTitleEnabled) ?? d.widgetTitleEnabled
        widgetFontSize = try c.decodeIfPresent(Double.self, forKey: .widgetFontSize) ?? d.widgetFontSize
        widgetTitlePosition = c.decodeTolerant(WidgetTitlePosition.self, forKey: .widgetTitlePosition) ?? d.widgetTitlePosition
        widgetOffsetX = try c.decodeIfPresent(Double.self, forKey: .widgetOffsetX) ?? d.widgetOffsetX
        widgetOffsetY = try c.decodeIfPresent(Double.self, forKey: .widgetOffsetY) ?? d.widgetOffsetY
        widgetTitleContent = c.decodeTolerant(WidgetTitleContent.self, forKey: .widgetTitleContent) ?? d.widgetTitleContent
        // 数值夹取（审计 L4）：备份/手改 JSON 越界值不进渲染
        fontSize = min(max(fontSize, 10), 40)
        letterSpacing = min(max(letterSpacing, -2), 10)
        lineSpacing = min(max(lineSpacing, 0), 30)
        paragraphSpacing = min(max(paragraphSpacing, 0), 40)
        firstLineIndent = min(max(firstLineIndent, 0), 2)
        horizontalMargin = min(max(horizontalMargin, 0), 60)
        verticalMargin = min(max(verticalMargin, 0), 60)
        brightness = min(max(brightness, 0.1), 1)
        textBrightness = min(max(textBrightness, 0.3), 1)
        backgroundBrightness = min(max(backgroundBrightness, 0.3), 1)
        backgroundImageOpacity = min(max(backgroundImageOpacity, 0), 1)
        tapZoneRatio = min(max(tapZoneRatio, 0.1), 0.45)
        autoScrollSpeed = min(max(autoScrollSpeed, 5), 120)
        titleTopMargin = min(max(titleTopMargin, 0), 80)
        titleBodySpacing = min(max(titleBodySpacing, 0), 60)
        titleParagraphSpacing = min(max(titleParagraphSpacing, 0), 40)
        boldAmount = min(max(boldAmount, 0), 1)
        doublePageGap = min(max(doublePageGap, 0), 80)
        doublePageLineWidth = min(max(doublePageLineWidth, 0), 4)
        doublePageLineHeightRatio = min(max(doublePageLineHeightRatio, 0), 1)
        doublePageLineOpacity = min(max(doublePageLineOpacity, 0), 1)
        widgetFontSize = min(max(widgetFontSize, 8), 24)
        widgetOffsetX = min(max(widgetOffsetX, -60), 60)
        widgetOffsetY = min(max(widgetOffsetY, -60), 60)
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
        try c.encode(textBrightness, forKey: .textBrightness)
        try c.encode(backgroundBrightness, forKey: .backgroundBrightness)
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
        try c.encode(headerAlignment, forKey: .headerAlignment)
        try c.encode(footerAlignment, forKey: .footerAlignment)
        try c.encode(leftTapAction, forKey: .leftTapAction)
        try c.encode(rightTapAction, forKey: .rightTapAction)
        try c.encode(centerTapAction, forKey: .centerTapAction)
        try c.encode(textSelectionEnabled, forKey: .textSelectionEnabled)
        try c.encode(layoutName, forKey: .layoutName)
        try c.encode(statusBarAlwaysVisible, forKey: .statusBarAlwaysVisible)
        try c.encode(showChapterTitle, forKey: .showChapterTitle)
        try c.encode(titleAlignment, forKey: .titleAlignment)
        try c.encode(titleTopMargin, forKey: .titleTopMargin)
        try c.encode(titleBodySpacing, forKey: .titleBodySpacing)
        try c.encode(titleParagraphSpacing, forKey: .titleParagraphSpacing)
        try c.encode(boldAmount, forKey: .boldAmount)
        try c.encode(pageLayoutMode, forKey: .pageLayoutMode)
        try c.encode(landscapeAutoDoublePage, forKey: .landscapeAutoDoublePage)
        try c.encode(doublePageLineEnabled, forKey: .doublePageLineEnabled)
        try c.encode(doublePageGap, forKey: .doublePageGap)
        try c.encode(doublePageLineWidth, forKey: .doublePageLineWidth)
        try c.encode(doublePageLineHeightRatio, forKey: .doublePageLineHeightRatio)
        try c.encode(doublePageLineOpacity, forKey: .doublePageLineOpacity)
        try c.encode(widgetTitleEnabled, forKey: .widgetTitleEnabled)
        try c.encode(widgetFontSize, forKey: .widgetFontSize)
        try c.encode(widgetTitlePosition, forKey: .widgetTitlePosition)
        try c.encode(widgetOffsetX, forKey: .widgetOffsetX)
        try c.encode(widgetOffsetY, forKey: .widgetOffsetY)
        try c.encode(widgetTitleContent, forKey: .widgetTitleContent)
    }
}

// MARK: - TTS 设置与过滤规则

/// 默认停顿（第六波 srv 定减半）：只改默认值，已保存的用户设置不迁移覆盖
struct PauseSettings: Codable, Equatable {
    private enum CodingKeys: String, CodingKey {
        case comma, semicolon, sentence, ellipsis, paragraph, title
    }
    init() {}
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = PauseSettings()
        comma = c.decodeTolerant(Int.self, forKey: .comma) ?? d.comma
        semicolon = c.decodeTolerant(Int.self, forKey: .semicolon) ?? d.semicolon
        sentence = c.decodeTolerant(Int.self, forKey: .sentence) ?? d.sentence
        ellipsis = c.decodeTolerant(Int.self, forKey: .ellipsis) ?? d.ellipsis
        paragraph = c.decodeTolerant(Int.self, forKey: .paragraph) ?? d.paragraph
        title = c.decodeTolerant(Int.self, forKey: .title) ?? d.title
    }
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
    /// 离线语音驱动（D-79）：系统 AVSpeechSynthesizer，
    /// 无需网络/密钥，音色用系统已装语音
    case offline
}

/// 收藏音色（D-74）：Azure 音色或导入配置音色统一收藏，
/// 悬浮球展开面板横滑快捷切换。configID 仅导入引擎有；
/// display 为收藏时展示名（配置改名不回溯，切换以
/// engine+configID+voiceName 为准）。
struct FavoriteVoice: Codable, Equatable, Identifiable {
    var engine: TTSEngine
    var configID: String?
    var voiceName: String
    var display: String
    var id: String {
        "\(engine.rawValue)|\(configID ?? "")|\(voiceName)"
    }
}

/// 定时关闭朗读快捷档（D-74 悬浮球面板）：分钟/章数两路，
/// 与听书页睡眠定时同一设置字段，任一先到先停（D-48）。
enum SleepTimerPreset {
    static let minutes = [15, 30, 45, 60]
    static let chapters = [1, 2, 3, 5]
    /// 剩余分钟文案：向上取整，<1 分钟显示「不到 1 分钟」
    static func remainingText(deadline: Date, now: Date) -> String {
        let seconds = deadline.timeIntervalSince(now)
        if seconds <= 0 { return "即将停止" }
        if seconds < 60 { return "不到 1 分钟后停" }
        return "\(Int(ceil(seconds / 60))) 分钟后停"
    }
}

/// 阅读底栏动作（D-92 定、D-93 srv 改）：目录/睡眠/布局。
/// 布局与 Aa 重复，不要 Aa 钮——布局进 Aa 面板「页面」
/// 区，面板内可切常规/主题等分区，功能不丢；睡眠直达
/// 定时关闭。纯逻辑可单测。
enum ReaderBottomBarAction: String, CaseIterable {
    case toc = "目录", sleep = "睡眠", layout = "布局", polyphone = "多音字"
    var icon: String {
        switch self {
        case .toc: return "list.bullet"
        case .sleep: return "moon.zzz"
        case .layout: return "rectangle.split.2x1"
        case .polyphone: return "character.book.closed"
        }
    }
}

struct TTSSettings: Codable, Equatable {
    /// 当前引擎（D-43），旧 JSON 无此字段默认 Azure
    var engine: TTSEngine = .azure
    /// engine=.nrs 时选中的导入配置 ID（配置本体存沙盒，见 LibraryStore）
    var nrsConfigID: String?
    /// 导入配置音色选择：配置 ID -> voiceList 音色 name。
    /// 无记录/不在表内时用配置第一个音色（见 NRSConfig）
    var nrsVoiceByConfigID: [String: String] = [:]
    var region: String = "eastasia"
    var voice: String = "zh-CN-XiaoxiaoNeural"
    /// 自定义音色名（高级手动输入）；非空时覆盖 voice 作 SSML voice name
    var customVoiceName: String = ""
    var rate: Double = 0    // -50...100 (%)
    var pitch: Double = 0   // -50...50 (%)
    /// 音量 -50...100 (%)，0=默认；Azure SSML prosody volume，
    /// 导入配置 @json:volume/空 volume 参数映射此值
    var volume: Double = 0
    /// Azure 情感风格（第十一波 D-49）：空=默认中性；取值必须在
    /// 该音色 voices/list 的 StyleList 内（UI 按在线表校验提示），
    /// SSML 以 mstts:express-as 注入。导入引擎不适用。
    var azureStyle: String = ""
    /// 风格强度 0.01...2（Azure styledegree，默认 1）
    var azureStyleDegree: Double = 1
    var pauses = PauseSettings()
    var backgroundPlayback: Bool = true
    var sleepMinutes: Int = 0 // 0 = 不定时
    /// 按章睡眠（第十波 D-48）：播完 N 章停，0 = 不按章停；
    /// 与 sleepMinutes 并列，任一先到先停。>0 时即使跨章连续
    /// 关也会自动续章到 N 章播完（手动重播重新计数）
    var sleepChapters: Int = 0
    /// 睡眠定时淡出（第十五波 D-54）：默认开——只在设了
    /// 分钟/按章睡眠时触发，未设定时无任何作用；分钟定时
    /// 最后 30 秒音量渐弱，按章停最后一句最后至多 5 秒渐弱。
    var sleepFadeEnabled: Bool = true
    /// 提前缓存字符数 0...10000（第六波追加）：播放时向后预合成到
    /// 已缓存未播字符达到该数；0 = 关闭，只合成当前句
    var preCacheChars: Int = 1000
    /// 已播放音频落盘保留天数 0...90（第六波追加）；0 = 不保留已播缓存
    var audioCacheDays: Int = 7
    /// 磁盘音频缓存容量上限 MB（第十三波 D-52，与保留天数
    /// 并列，超限按最久未用淘汰）；0 = 不限，默认 200
    var audioCacheMaxMB: Int = 200
    /// 自然听书韵律（D-45）：独立开关/风格/策略/强度/边界停顿，
    /// 旧 JSON 无此字段取默认（开+小说+Hybrid+自然）
    var prosody = ProsodySettings()
    /// 跨章连续朗读（第九波 D-46）：本章自然播完等章节停顿后
    /// 自动下一章，默认开；最后一章停
    var continuousChapter: Bool = true
    /// 对话多音色（第十四波 D-53）：开后引号对话句用对话
    /// 音色、旁白用上面音色；仅 Azure，导入引擎不支持。
    /// 默认关。情感风格只作用旁白（对话音色未必支持同一风格）
    var dialogueVoiceEnabled: Bool = false
    var dialogueVoice: String = "zh-CN-YunxiNeural"
    /// 启动自动阅读（D-60，srv 明确要求）：冷启动自动打开
    /// 上次听书/在读书并从记录句朗读；默认开，可在设置关。
    /// 从后台回前台不重复触发（首页一次性标记）。
    var autoReadOnLaunch: Bool = true
    /// 收藏音色（D-74）：听书页音色列表星标收藏，悬浮球
    /// 面板快捷切换；恢复默认保留（同音色选择口径）
    var favoriteVoices: [FavoriteVoice] = []
    // MARK: 听书补全（D-79，参考爱阅记逐项真实现）
    /// 听书独占音频：开=不混音（打断其它音频），
    /// 关=与其它音频混音共存。默认开（与旧行为一致）
    var exclusiveAudio: Bool = true
    /// 通知混音播放（D-154）：开=Siri 通知播报时
    /// 朗读不暂停，会话 mixWithOthers+duckOthers，
    /// 播报期间朗读自动降音量、播报完恢复；
    /// 优先于独占音频。默认关（旧中断暂停口径）
    var notificationMixPlayback: Bool = false
    /// 听书时进入全屏听书界面（手动开始朗读时）
    var enterFullscreenOnPlay: Bool = false
    /// 进入全屏听书界面直接播放（未朗读时自动开始）
    var fullscreenAutoPlay: Bool = false
    /// 全屏听书屏幕常亮档
    var fullscreenKeepAwake: FullscreenKeepAwake = .system
    /// 系统控制界面（锁屏 Now Playing）显示内容档
    var nowPlayingStyle: NowPlayingStyle = .bookChapter
    /// 仅 WiFi 在线合成：非 WiFi 暂停在线合成，
    /// 已缓存可播，离线引擎不受影响
    var wifiOnlySynthesis: Bool = false
    /// 自动过滤全角符号（合成前，中文标点保留）
    var filterFullWidthSymbols: Bool = false
    /// 听书时翻页/翻章自动从当前页首句播放
    var pageTurnAutoPlay: Bool = false
    /// 进入后台时朗读动作（不操作=跟随后台播放开关）
    var backgroundPauseAction: BackgroundPauseAction = .none
    /// 离线语音音色 identifier（空=系统中文默认语音）
    var offlineVoiceID: String = ""
    /// 离线语音单独语速/音调/音量（D-125）：在线合成与
    /// 本地系统语音默认语速不同，共用一份会快慢不一致；
    /// 离线引擎与网络降级本地句吃这组，恢复在线吃上面
    /// rate/pitch/volume。旧 JSON 缺字段时继承在线值
    /// （迁移不跳速），之后各自独立调整
    var offlineRate: Double = 0    // -50...100 (%)
    var offlinePitch: Double = 0   // -50...50 (%)
    var offlineVolume: Double = 0  // -50...100 (%)

    /// 当前是否应吃离线组（离线引擎或网络降级中）
    func usesOfflineProsody(fallbackOffline: Bool) -> Bool {
        engine == .offline || fallbackOffline
    }
    func effectiveRate(fallbackOffline: Bool) -> Double {
        usesOfflineProsody(fallbackOffline: fallbackOffline)
            ? offlineRate : rate
    }
    func effectivePitch(fallbackOffline: Bool) -> Double {
        usesOfflineProsody(fallbackOffline: fallbackOffline)
            ? offlinePitch : pitch
    }
    func effectiveVolume(fallbackOffline: Bool) -> Double {
        usesOfflineProsody(fallbackOffline: fallbackOffline)
            ? offlineVolume : volume
    }
    mutating func setEffectiveRate(_ value: Double,
                                   fallbackOffline: Bool) {
        let v = min(max(value, -50), 100)
        if usesOfflineProsody(fallbackOffline: fallbackOffline) {
            offlineRate = v
        } else { rate = v }
    }
    mutating func setEffectivePitch(_ value: Double,
                                    fallbackOffline: Bool) {
        let v = min(max(value, -50), 50)
        if usesOfflineProsody(fallbackOffline: fallbackOffline) {
            offlinePitch = v
        } else { pitch = v }
    }
    mutating func setEffectiveVolume(_ value: Double,
                                     fallbackOffline: Bool) {
        let v = min(max(value, -50), 100)
        if usesOfflineProsody(fallbackOffline: fallbackOffline) {
            offlineVolume = v
        } else { volume = v }
    }
    /// 混音提醒提示音量 %（D-122）：网络降级/恢复提醒
    /// 语音音量，默认 50 小于正文（正文混音时压至 60%）；
    /// 提示音为其一半。听书高级滑杆 0...100 可调
    var promptVolumePercent: Int = 50
    /// 在线↔本地衔接停顿 ms（D-128）：nil=跟随正常
    /// 句间停顿 pauses.sentence（默认）；滑杆调过后
    /// 独立固定值，0=不补停顿。范围 0...2000
    var transitionPauseMs: Int? = nil
    var effectiveTransitionPauseMs: Int {
        min(max(transitionPauseMs ?? pauses.sentence, 0), 2000)
    }

    func isFavoriteVoice(engine: TTSEngine, configID: String?,
                         voiceName: String) -> Bool {
        favoriteVoices.contains {
            $0.engine == engine && $0.configID == configID
                && $0.voiceName == voiceName
        }
    }

    /// 收藏/取消收藏（同 engine+config+音色视为同一项，
    /// 重复收藏不叠加）；返回操作后是否收藏
    @discardableResult
    mutating func toggleFavoriteVoice(_ favorite: FavoriteVoice) -> Bool {
        if let i = favoriteVoices.firstIndex(where: {
            $0.engine == favorite.engine
                && $0.configID == favorite.configID
                && $0.voiceName == favorite.voiceName
        }) {
            favoriteVoices.remove(at: i)
            return false
        }
        favoriteVoices.append(favorite)
        return true
    }

    /// 收藏项是否为当前生效音色（面板高亮口径）
    func isCurrentFavorite(_ favorite: FavoriteVoice) -> Bool {
        switch favorite.engine {
        case .azure:
            return engine == .azure
                && effectiveVoice == favorite.voiceName
        case .offline:
            return engine == .offline
                && offlineVoiceID == favorite.voiceName
        case .nrs:
            guard engine == .nrs,
                  nrsConfigID == favorite.configID else { return false }
            // 未显式选过音色时 effective 为配置第一个，
            // 设置层无从得知，这里只认显式选择
            return nrsVoiceByConfigID[favorite.configID ?? ""]
                == favorite.voiceName
        }
    }

    /// 应用收藏音色：切引擎+音色（导入配置切到其配置并
    /// 选该音色）；Azure 清自定义名与不兼容情感风格由
    /// 调用方/听书页校验兜底，这里只切音色本体
    mutating func applyFavoriteVoice(_ favorite: FavoriteVoice) {
        engine = favorite.engine
        switch favorite.engine {
        case .azure:
            voice = favorite.voiceName
            customVoiceName = ""
        case .offline:
            offlineVoiceID = favorite.voiceName
        case .nrs:
            nrsConfigID = favorite.configID
            if let configID = favorite.configID {
                nrsVoiceByConfigID[configID] = favorite.voiceName
            }
        }
    }

    /// 恢复默认（D-41）：语速/音调/停顿/缓存/睡眠/后台回默认；
    /// 区域、音色与引擎选择保留（密钥不在本结构、过滤规则独立，均不动）
    mutating func resetToDefaultsKeepingVoice() {
        let d = TTSSettings()
        rate = d.rate; pitch = d.pitch; volume = d.volume; pauses = d.pauses
        offlineRate = d.offlineRate; offlinePitch = d.offlinePitch
        offlineVolume = d.offlineVolume
        azureStyle = d.azureStyle; azureStyleDegree = d.azureStyleDegree
        backgroundPlayback = d.backgroundPlayback
        sleepMinutes = d.sleepMinutes
        sleepChapters = d.sleepChapters
        sleepFadeEnabled = d.sleepFadeEnabled
        preCacheChars = d.preCacheChars
        audioCacheDays = d.audioCacheDays
        audioCacheMaxMB = d.audioCacheMaxMB
        prosody = d.prosody
        continuousChapter = d.continuousChapter
        dialogueVoiceEnabled = d.dialogueVoiceEnabled
        autoReadOnLaunch = d.autoReadOnLaunch
        exclusiveAudio = d.exclusiveAudio
        notificationMixPlayback = d.notificationMixPlayback
        enterFullscreenOnPlay = d.enterFullscreenOnPlay
        fullscreenAutoPlay = d.fullscreenAutoPlay
        fullscreenKeepAwake = d.fullscreenKeepAwake
        nowPlayingStyle = d.nowPlayingStyle
        wifiOnlySynthesis = d.wifiOnlySynthesis
        filterFullWidthSymbols = d.filterFullWidthSymbols
        pageTurnAutoPlay = d.pageTurnAutoPlay
        backgroundPauseAction = d.backgroundPauseAction
        promptVolumePercent = d.promptVolumePercent
        transitionPauseMs = d.transitionPauseMs
        // dialogueVoice/offlineVoiceID 选择保留（同旁白音色）
    }

    /// 导入配置通用占位变量：@json:/{{}} 占位映射到这里。
    /// rate/pitch/volume 用带符号百分比（+10%/-5%/+0%），
    /// 与 Azure SSML prosody 同口径、edge 系转发服务通用。
    func nrsAppVariables(voiceName: String?) -> [String: String] {
        func signedPercent(_ value: Double) -> String {
            let v = Int(value.rounded())
            return v >= 0 ? "+\(v)%" : "\(v)%"
        }
        var variables = ["rate": signedPercent(rate),
                         "pitch": signedPercent(pitch),
                         "volume": signedPercent(volume)]
        if let voiceName { variables["voiceName"] = voiceName }
        return variables
    }

    var effectiveVoice: String {
        let custom = customVoiceName.trimmingCharacters(in: .whitespaces)
        return custom.isEmpty ? voice : custom
    }

    /// 某句实际合成设置（第十四波 D-53）：对话句且开关开
    /// 且 Azure 时换对话音色并清情感风格/自定义名；其余原样。
    /// 缓存键吃返回设置的音色，对话/旁白天然分键不串音。
    /// 对话音色与旁白实际音色相同且无情感风格差异时，
    /// 对话句音频与旁白无区别（第十六波清 D-54 记账）：
    /// 开关/同音色切换不失效缓存、不重合成。风格非空时
    /// 对话清风格，音频确有差异，不算同音色。
    var dialogueVoiceIsDistinct: Bool {
        dialogueVoiceEnabled && engine == .azure
            && (dialogueVoice != effectiveVoice
                || !azureStyle.isEmpty)
    }

    func synthesisSettings(isDialogue: Bool) -> TTSSettings {
        guard dialogueVoiceIsDistinct, isDialogue
        else { return self }
        var copy = self
        copy.voice = dialogueVoice
        copy.customVoiceName = ""
        copy.azureStyle = ""
        return copy
    }

    static let regions = ["eastasia", "southeastasia", "eastus", "westeurope"]
    /// 兼容旧引用；完整内置表见 AzureVoice.builtin（第六波扩至 30 个）
    static var voices: [(id: String, name: String)] {
        AzureVoice.builtin.map { ($0.shortName, $0.name) }
    }

    init() {}
    private enum CodingKeys: String, CodingKey {
        case engine, nrsConfigID, nrsVoiceByConfigID, region, voice, customVoiceName, rate, pitch, volume, pauses
        case azureStyle, azureStyleDegree
        case backgroundPlayback, sleepMinutes, sleepChapters, sleepFadeEnabled, preCacheChars, audioCacheDays, audioCacheMaxMB, prosody
        case continuousChapter
        case dialogueVoiceEnabled, dialogueVoice, autoReadOnLaunch, favoriteVoices
        case exclusiveAudio, notificationMixPlayback
        case enterFullscreenOnPlay, fullscreenAutoPlay
        case fullscreenKeepAwake, nowPlayingStyle, wifiOnlySynthesis
        case filterFullWidthSymbols, pageTurnAutoPlay
        case backgroundPauseAction, offlineVoiceID, promptVolumePercent
        case offlineRate, offlinePitch, offlineVolume
        case transitionPauseMs
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = TTSSettings()
        engine = c.decodeTolerant(TTSEngine.self, forKey: .engine) ?? d.engine
        nrsConfigID = try c.decodeIfPresent(String.self, forKey: .nrsConfigID)
        nrsVoiceByConfigID = c.decodeTolerant(
            [String: String].self, forKey: .nrsVoiceByConfigID) ?? [:]
        // 区域白名单（审计 B H-1）：备份/手改注入的非法 region
        // 回默认，密钥绝不发往非微软主机
        let decodedRegion = c.decodeTolerant(String.self, forKey: .region)
        region = decodedRegion.flatMap {
            TTSSettings.regions.contains($0) ? $0 : nil
        } ?? d.region
        voice = try c.decodeIfPresent(String.self, forKey: .voice) ?? d.voice
        customVoiceName = try c.decodeIfPresent(String.self, forKey: .customVoiceName) ?? ""
        rate = min(max(try c.decodeIfPresent(Double.self, forKey: .rate) ?? d.rate, -50), 100)
        pitch = min(max(try c.decodeIfPresent(Double.self, forKey: .pitch) ?? d.pitch, -50), 50)
        volume = min(max(c.decodeTolerant(Double.self, forKey: .volume) ?? d.volume, -50), 100)
        azureStyle = try c.decodeIfPresent(String.self, forKey: .azureStyle) ?? ""
        azureStyleDegree = min(max(try c.decodeIfPresent(Double.self, forKey: .azureStyleDegree) ?? 1, 0.01), 2)
        pauses = try c.decodeIfPresent(PauseSettings.self, forKey: .pauses) ?? d.pauses
        backgroundPlayback = try c.decodeIfPresent(Bool.self, forKey: .backgroundPlayback) ?? d.backgroundPlayback
        sleepMinutes = min(max(try c.decodeIfPresent(Int.self, forKey: .sleepMinutes) ?? d.sleepMinutes, 0), 600)
        sleepChapters = min(max(try c.decodeIfPresent(Int.self, forKey: .sleepChapters)
                                ?? d.sleepChapters, 0), 99)
        // 旧 JSON 无此字段取默认开（D-54）；类型不符容错回默认
        sleepFadeEnabled = c.decodeTolerant(
            Bool.self, forKey: .sleepFadeEnabled) ?? d.sleepFadeEnabled
        preCacheChars = min(max(try c.decodeIfPresent(Int.self, forKey: .preCacheChars)
                                ?? d.preCacheChars, 0), 10000)
        audioCacheDays = min(max(try c.decodeIfPresent(Int.self, forKey: .audioCacheDays)
                                 ?? d.audioCacheDays, 0), 90)
        audioCacheMaxMB = min(max(try c.decodeIfPresent(Int.self, forKey: .audioCacheMaxMB)
                                  ?? d.audioCacheMaxMB, 0), 2048)
        prosody = try c.decodeIfPresent(ProsodySettings.self, forKey: .prosody)
            ?? d.prosody
        continuousChapter = try c.decodeIfPresent(Bool.self, forKey: .continuousChapter)
            ?? d.continuousChapter
        dialogueVoiceEnabled = try c.decodeIfPresent(
            Bool.self, forKey: .dialogueVoiceEnabled)
            ?? d.dialogueVoiceEnabled
        dialogueVoice = try c.decodeIfPresent(String.self, forKey: .dialogueVoice)
            ?? d.dialogueVoice
        // 旧 JSON 无此字段取默认开（D-60）；类型不符容错回默认
        autoReadOnLaunch = c.decodeTolerant(
            Bool.self, forKey: .autoReadOnLaunch) ?? d.autoReadOnLaunch
        // 旧 JSON 无收藏字段取空；类型不符容错回空不丢其余设置
        favoriteVoices = c.decodeTolerant(
            [FavoriteVoice].self, forKey: .favoriteVoices) ?? []
        // D-79 字段：旧 JSON 无则取默认，类型不符容错
        exclusiveAudio = c.decodeTolerant(
            Bool.self, forKey: .exclusiveAudio) ?? d.exclusiveAudio
        notificationMixPlayback = c.decodeTolerant(
            Bool.self, forKey: .notificationMixPlayback)
            ?? d.notificationMixPlayback
        enterFullscreenOnPlay = c.decodeTolerant(
            Bool.self, forKey: .enterFullscreenOnPlay)
            ?? d.enterFullscreenOnPlay
        fullscreenAutoPlay = c.decodeTolerant(
            Bool.self, forKey: .fullscreenAutoPlay)
            ?? d.fullscreenAutoPlay
        fullscreenKeepAwake = c.decodeTolerant(
            FullscreenKeepAwake.self, forKey: .fullscreenKeepAwake)
            ?? d.fullscreenKeepAwake
        nowPlayingStyle = c.decodeTolerant(
            NowPlayingStyle.self, forKey: .nowPlayingStyle)
            ?? d.nowPlayingStyle
        wifiOnlySynthesis = c.decodeTolerant(
            Bool.self, forKey: .wifiOnlySynthesis)
            ?? d.wifiOnlySynthesis
        filterFullWidthSymbols = c.decodeTolerant(
            Bool.self, forKey: .filterFullWidthSymbols)
            ?? d.filterFullWidthSymbols
        pageTurnAutoPlay = c.decodeTolerant(
            Bool.self, forKey: .pageTurnAutoPlay)
            ?? d.pageTurnAutoPlay
        backgroundPauseAction = c.decodeTolerant(
            BackgroundPauseAction.self, forKey: .backgroundPauseAction)
            ?? d.backgroundPauseAction
        offlineVoiceID = c.decodeTolerant(
            String.self, forKey: .offlineVoiceID) ?? ""
        promptVolumePercent = min(max(c.decodeTolerant(
            Int.self, forKey: .promptVolumePercent)
            ?? d.promptVolumePercent, 0), 100)
        // D-125 旧 JSON 无离线组：继承在线值迁移不跳速
        offlineRate = min(max(c.decodeTolerant(
            Double.self, forKey: .offlineRate) ?? rate, -50), 100)
        offlinePitch = min(max(c.decodeTolerant(
            Double.self, forKey: .offlinePitch) ?? pitch, -50), 50)
        offlineVolume = min(max(c.decodeTolerant(
            Double.self, forKey: .offlineVolume) ?? volume, -50), 100)
        // D-128 旧 JSON 无字段=nil 跟随句间；有值夹范围
        transitionPauseMs = c.decodeTolerant(
            Int.self, forKey: .transitionPauseMs)
            .map { min(max($0, 0), 2000) }
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(engine, forKey: .engine)
        try c.encodeIfPresent(nrsConfigID, forKey: .nrsConfigID)
        try c.encode(nrsVoiceByConfigID, forKey: .nrsVoiceByConfigID)
        try c.encode(region, forKey: .region)
        try c.encode(voice, forKey: .voice)
        try c.encode(customVoiceName, forKey: .customVoiceName)
        try c.encode(rate, forKey: .rate)
        try c.encode(pitch, forKey: .pitch)
        try c.encode(volume, forKey: .volume)
        try c.encode(azureStyle, forKey: .azureStyle)
        try c.encode(azureStyleDegree, forKey: .azureStyleDegree)
        try c.encode(pauses, forKey: .pauses)
        try c.encode(backgroundPlayback, forKey: .backgroundPlayback)
        try c.encode(sleepMinutes, forKey: .sleepMinutes)
        try c.encode(sleepChapters, forKey: .sleepChapters)
        try c.encode(sleepFadeEnabled, forKey: .sleepFadeEnabled)
        try c.encode(preCacheChars, forKey: .preCacheChars)
        try c.encode(audioCacheDays, forKey: .audioCacheDays)
        try c.encode(audioCacheMaxMB, forKey: .audioCacheMaxMB)
        try c.encode(prosody, forKey: .prosody)
        try c.encode(continuousChapter, forKey: .continuousChapter)
        try c.encode(dialogueVoiceEnabled, forKey: .dialogueVoiceEnabled)
        try c.encode(dialogueVoice, forKey: .dialogueVoice)
        try c.encode(autoReadOnLaunch, forKey: .autoReadOnLaunch)
        try c.encode(favoriteVoices, forKey: .favoriteVoices)
        try c.encode(exclusiveAudio, forKey: .exclusiveAudio)
        try c.encode(notificationMixPlayback,
                     forKey: .notificationMixPlayback)
        try c.encode(enterFullscreenOnPlay, forKey: .enterFullscreenOnPlay)
        try c.encode(fullscreenAutoPlay, forKey: .fullscreenAutoPlay)
        try c.encode(fullscreenKeepAwake, forKey: .fullscreenKeepAwake)
        try c.encode(nowPlayingStyle, forKey: .nowPlayingStyle)
        try c.encode(wifiOnlySynthesis, forKey: .wifiOnlySynthesis)
        try c.encode(filterFullWidthSymbols, forKey: .filterFullWidthSymbols)
        try c.encode(pageTurnAutoPlay, forKey: .pageTurnAutoPlay)
        try c.encode(backgroundPauseAction, forKey: .backgroundPauseAction)
        try c.encode(offlineVoiceID, forKey: .offlineVoiceID)
        try c.encode(promptVolumePercent, forKey: .promptVolumePercent)
        try c.encode(offlineRate, forKey: .offlineRate)
        try c.encode(offlinePitch, forKey: .offlinePitch)
        try c.encode(offlineVolume, forKey: .offlineVolume)
        try c.encodeIfPresent(transitionPauseMs, forKey: .transitionPauseMs)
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
    private enum CodingKeys: String, CodingKey {
        case id, keyword, action, replacement, isRegex, enabled
    }
    init(id: UUID = UUID(), keyword: String, action: FilterAction,
         replacement: String = "", isRegex: Bool = false,
         enabled: Bool = true) {
        self.id = id; self.keyword = keyword; self.action = action
        self.replacement = replacement; self.isRegex = isRegex
        self.enabled = enabled
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.decodeTolerant(UUID.self, forKey: .id) ?? UUID()
        keyword = c.decodeTolerant(String.self, forKey: .keyword) ?? ""
        // 未知动作（未来版本）降为禁用规则，不误删文本
        let decodedAction = c.decodeTolerant(FilterAction.self, forKey: .action)
        action = decodedAction ?? .delete
        replacement = c.decodeTolerant(String.self, forKey: .replacement) ?? ""
        isRegex = c.decodeTolerant(Bool.self, forKey: .isRegex) ?? false
        enabled = (c.decodeTolerant(Bool.self, forKey: .enabled) ?? true)
            && decodedAction != nil
    }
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
