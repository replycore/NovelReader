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
        switch self {
        case .song: return .custom("STSongti-SC-Regular", size: size)
        case .kai: return .custom("STKaiti-SC-Regular", size: size)
        case .hei: return .system(size: size)
        case .yuan: return .system(size: size, design: .rounded)
        }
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
    var fontSize: Double = 19
    var lineSpacing: Double = 8
    var paragraphSpacing: Double = 14
    var margin: Double = 22
    var themeName: String = "米黄"
    var traditional: Bool = false
    var autoScroll: Bool = false
    var autoScrollSpeed: Double = 30 // pt/s

    var theme: ReaderTheme {
        ReaderTheme.all.first { $0.name == themeName } ?? ReaderTheme.all[1]
    }
}

// MARK: - TTS 设置与过滤规则

struct PauseSettings: Codable, Equatable {
    var comma: Int = 200        // 逗号/顿号
    var semicolon: Int = 300    // 分号/冒号
    var sentence: Int = 500     // 句间
    var ellipsis: Int = 600     // 省略号
    var paragraph: Int = 1000   // 段落
    var title: Int = 800        // 章节标题后
}

struct TTSSettings: Codable, Equatable {
    var region: String = "eastasia"
    var voice: String = "zh-CN-XiaoxiaoNeural"
    var rate: Double = 0    // -50...100 (%)
    var pitch: Double = 0   // -50...50 (%)
    var pauses = PauseSettings()
    var backgroundPlayback: Bool = true
    var sleepMinutes: Int = 0 // 0 = 不定时

    static let regions = ["eastasia", "southeastasia", "eastus", "westeurope"]
    static let voices: [(id: String, name: String)] = [
        ("zh-CN-XiaoxiaoNeural", "晓晓"),
        ("zh-CN-YunxiNeural", "云希"),
        ("zh-CN-XiaoyiNeural", "晓伊"),
        ("zh-CN-YunjianNeural", "云健"),
    ]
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
