import Foundation

// MARK: - 自然听书韵律控制（D-45，按《在线 TTS 自然听书韵律控制
// 开发指南》实现）
//
// 分层：TextPreprocessor（原文保护）→ PunctuationAnalyzer（标点
// 识别）→ SemanticSegmenter（语义分段）→ DialogueAnalyzer（对话
// 边界）→ ProsodyController（参数集中计算停顿）→
// TTSProviderAdapter 能力模型决定 SSML/分段间隔落点；播放队列
// 复用 AzureTTSPlayer 现有生产者-消费者管线（提前缓存/取消/
// 重试/高亮/Now Playing 不变）。
//
// 停顿不叠加：每段只取一个边界，按
// 章节 > 场景 > 段落 > 对话 > 句末 > 标点 > 短语 的优先级定档。
// 引擎原生标点停顿无法精确测量：Manual 档的配置值是系统插入
// 的静音目标，不宣称实际总静音与配置值等值（指南 §9）。
// D-97 真机反馈停顿太长：默认/预设整体降到指南下限附近，
// Hybrid 结构边界是在引擎原生句末停顿之上再补的间隔，
// 故段落/对话默认低于指南总停顿中值；已存用户滑杆值不覆盖。

// MARK: 设置

/// 朗读风格预设（指南 §7）
enum ProsodyStyle: String, Codable, CaseIterable, Identifiable {
    case novel = "小说"
    case suspense = "悬疑"
    case fast = "快节奏"
    case gentle = "舒缓"
    case science = "科普"
    var id: String { rawValue }
}

/// 停顿控制策略（指南 §9）：默认 Hybrid，保留引擎句内韵律，
/// 只补段落/场景/章节/对话边界；Manual 系统全控；Native 全交引擎
enum ProsodyStrategy: String, Codable, CaseIterable, Identifiable {
    case native = "Native 全交引擎"
    case hybrid = "Hybrid 混合"
    case manual = "Manual 系统全控"
    var id: String { rawValue }
}

/// 停顿强度系数（指南 §11）；章节边界不乘系数（保底不被压缩）
enum PauseIntensity: String, Codable, CaseIterable, Identifiable {
    case compact = "紧凑"
    case natural = "自然"
    case gentle = "舒缓"
    case slow = "慢节奏"
    var id: String { rawValue }
    var coefficient: Double {
        switch self {
        case .compact: return 0.75
        case .natural: return 1.00
        case .gentle: return 1.20
        case .slow: return 1.40
        }
    }
}

/// 自然听书设置（指南 §11）：独立开关，关 = 现有逐句停顿行为；
/// 旧 JSON 无此字段时取默认值（开 + 小说 + Hybrid + 自然强度）
struct ProsodySettings: Codable, Equatable {
    var enabled: Bool = true
    var style: ProsodyStyle = .novel
    var strategy: ProsodyStrategy = .hybrid
    var intensity: PauseIntensity = .natural
    /// 段落停顿（用户可调，预设按比例缩放此基准）
    var paragraphPause: Int = 450
    /// 对话轮次切换停顿（用户可调，预设按比例缩放此基准）
    var dialoguePause: Int = 220
    /// 章节结束/切换停顿（用户可调，不乘强度系数）
    var chapterPause: Int = 1000

    /// 进音频缓存键的指纹：任一韵律参数变化换键防串音
    var fingerprint: String {
        [enabled ? "1" : "0", style.rawValue, strategy.rawValue,
         intensity.rawValue, String(paragraphPause),
         String(dialoguePause), String(chapterPause)]
            .joined(separator: ",")
    }

    init() {}
    private enum CodingKeys: String, CodingKey {
        case enabled, style, strategy, intensity
        case paragraphPause, dialoguePause, chapterPause
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ProsodySettings()
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? d.enabled
        style = c.decodeTolerant(ProsodyStyle.self, forKey: .style) ?? d.style
        strategy = c.decodeTolerant(ProsodyStrategy.self, forKey: .strategy)
            ?? d.strategy
        intensity = c.decodeTolerant(PauseIntensity.self, forKey: .intensity)
            ?? d.intensity
        paragraphPause = min(max(try c.decodeIfPresent(Int.self, forKey: .paragraphPause)
                                 ?? d.paragraphPause, 0), 3000)
        dialoguePause = min(max(try c.decodeIfPresent(Int.self, forKey: .dialoguePause)
                                ?? d.dialoguePause, 0), 3000)
        chapterPause = min(max(try c.decodeIfPresent(Int.self, forKey: .chapterPause)
                               ?? d.chapterPause, 0), 5000)
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(enabled, forKey: .enabled)
        try c.encode(style, forKey: .style)
        try c.encode(strategy, forKey: .strategy)
        try c.encode(intensity, forKey: .intensity)
        try c.encode(paragraphPause, forKey: .paragraphPause)
        try c.encode(dialoguePause, forKey: .dialoguePause)
        try c.encode(chapterPause, forKey: .chapterPause)
    }
}

// MARK: TTS 能力模型（指南 §8）

/// 服务能力声明：不假定所有在线 TTS 支持 SSML/break。
/// Azure 走 SSML exact silence；导入配置（.nrs/.itts）是纯文本
/// HTTP 合成，无 SSML，停顿全靠分段合成 + 播放器间隔。
struct TTSProviderCapabilities: Equatable {
    var supportsSSML: Bool
    var supportsBreak: Bool
    var supportsRate: Bool
    var supportsPitch: Bool
    var supportsStreaming: Bool
    var supportsAudioChunking: Bool

    static let azure = TTSProviderCapabilities(
        supportsSSML: true, supportsBreak: true, supportsRate: true,
        supportsPitch: true, supportsStreaming: false,
        supportsAudioChunking: true)
    static let imported = TTSProviderCapabilities(
        supportsSSML: false, supportsBreak: false, supportsRate: false,
        supportsPitch: false, supportsStreaming: false,
        supportsAudioChunking: true)

    static func forEngine(_ engine: TTSEngine) -> TTSProviderCapabilities {
        engine == .azure ? .azure : .imported
    }
}

// MARK: 参数表（集中管理，指南 §3/§7/§13.5）

/// 标点停顿参数：默认/最小/最大（指南 §3.1）
struct PauseRange: Equatable {
    var base: Int
    var min: Int
    var max: Int
}

enum PunctuationKind: String, Equatable {
    case comma, enumerationComma, semicolon, colon
    case period, question, exclamation, ellipsis, dash
    case none
}

struct ProsodyParameters: Equatable {
    // 标点（指南 §3.1）
    var comma = PauseRange(base: 140, min: 140, max: 220)
    var enumerationComma = PauseRange(base: 70, min: 70, max: 120)
    var semicolon = PauseRange(base: 220, min: 220, max: 320)
    var colon = PauseRange(base: 180, min: 180, max: 300)
    var period = PauseRange(base: 320, min: 320, max: 450)
    var question = PauseRange(base: 350, min: 350, max: 500)
    var exclamation = PauseRange(base: 300, min: 300, max: 450)
    var ellipsis = PauseRange(base: 450, min: 450, max: 800)
    var dash = PauseRange(base: 200, min: 200, max: 350)
    // 语义（指南 §3.2）
    var phraseJoin = 50        // 普通短语衔接
    var ideaShift = 120        // 意群转换
    var breath = 160           // 长句内部换气
    var sentenceEnd = 320      // 普通句子结束
    var dialogueTurn = 220     // 对话轮次切换
    var paragraphEnd = 450     // 段落结束
    var sceneChange = 700      // 场景切换
    var chapterEnd = 1000      // 章节结束
    /// 悬疑预设：悬念句（问号/省略号收尾）结束留白（指南 §7.2）
    var suspenseEnd: Int?

    func range(for kind: PunctuationKind) -> PauseRange? {
        switch kind {
        case .comma: return comma
        case .enumerationComma: return enumerationComma
        case .semicolon: return semicolon
        case .colon: return colon
        case .period: return period
        case .question: return question
        case .exclamation: return exclamation
        case .ellipsis: return ellipsis
        case .dash: return dash
        case .none: return nil
        }
    }

    /// 预设参数（指南 §7）：在基础表上改档，用户段落/对话/
    /// 章节滑杆在 ProsodyController 里按预设比例缩放基准值
    static func preset(_ style: ProsodyStyle) -> ProsodyParameters {
        var p = ProsodyParameters()
        switch style {
        case .novel:
            break // 指南 §7.1 即基础表
        case .suspense:
            p.ellipsis = PauseRange(base: 650, min: 550, max: 800)
            p.suspenseEnd = 500
            p.dialogueTurn = 300 // 重要信息前留白（对话切换略长）
        case .fast:
            p.comma = PauseRange(base: 120, min: 100, max: 160)
            p.period = PauseRange(base: 250, min: 250, max: 320)
            p.sentenceEnd = 250
            p.dialogueTurn = 160
            p.paragraphEnd = 350
        case .gentle:
            p.comma = PauseRange(base: 200, min: 180, max: 240)
            p.period = PauseRange(base: 450, min: 400, max: 500)
            p.sentenceEnd = 450
            p.ellipsis = PauseRange(base: 700, min: 600, max: 800)
            p.paragraphEnd = 600
        case .science:
            p.sentenceEnd = 380
            p.period = PauseRange(base: 380, min: 350, max: 450)
            p.paragraphEnd = 550
            p.ideaShift = 150 // 意群分隔更清晰
        }
        return p
    }
}

// MARK: 分段结果

/// 段后边界档位（优先级从高到低：章节 > 场景 > 段落 > 对话 >
/// 句末 > 标点/意群 > 短语；标题按段落档）
enum ProsodyBoundary: String, Equatable {
    case chapter, scene, paragraph, title, dialogue
    case sentence, clause, phrase

    /// Hybrid 策略只补这些边界，句内标点交引擎原生韵律
    var isStructural: Bool {
        switch self {
        case .chapter, .scene, .paragraph, .title, .dialogue: return true
        case .sentence, .clause, .phrase: return false
        }
    }
}

struct ProsodySegment: Equatable {
    /// 送合成的标准化文本（过滤后、空白规整；不删标点不改字）
    var text: String
    /// 对应原文片段（原文保护，指南 §4.1）
    var originalText: String
    /// 本段播完后播放器静音间隔（毫秒，已按策略折算）
    var pauseAfterMs: Int
    var boundary: ProsodyBoundary
    var isDialogue: Bool
    /// 章节标题段（第十五波 D-54：对话多音色标题恒旁白，
    /// 计划层据此强制 dialogueFlag=false）
    var isTitle: Bool = false
    /// 所在段下标（第十六波 D-55，听书历史锚点直存）；
    /// 标题段 -1，原始长文本入口按段序
    var paragraphIndex: Int = -1
}

// MARK: 文本预处理（指南 §4）

enum TextPreprocessor {
    struct Paragraph: Equatable {
        var original: String
        var normalized: String
        var isSceneMarker: Bool
        var isTitle: Bool
    }

    /// 标准化：全角空格去除、连续空白压一、首尾修剪；
    /// 不删标点、不合并句子、不替换文字
    static func normalize(_ text: String) -> String {
        var s = text.replacingOccurrences(of: "\u{3000}", with: "")
        s = s.replacingOccurrences(of: "[ \\t]{2,}", with: " ",
                                   options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 场景切换标记行：*** / ※※※ / ——— 等单独成段的分隔行
    static func isSceneMarker(_ text: String) -> Bool {
        let t = normalize(text)
        guard t.count >= 3 else { return false }
        let markers: Set<Character> = ["*", "＊", "※", "-", "—", "=", "·", "•", "#"]
        return t.allSatisfy { markers.contains($0) || $0 == " " }
    }

    /// 章节标题行：第X章/节/卷/回、Chapter N、序章/楔子等
    static func isChapterTitle(_ text: String) -> Bool {
        let t = normalize(text)
        guard t.count <= 40 else { return false }
        let patterns = [
            "^第[0-9一二三四五六七八九十百千零两]+[章节卷回部篇]",
            "^(序章|楔子|引子|尾声|后记|番外|终章)",
            "^Chapter\\s+\\d+",
        ]
        return patterns.contains {
            t.range(of: $0, options: .regularExpression) != nil
        }
    }

    /// 原始长文本切段落：空行 = 段落边界，普通换行只作
    /// 段内衔接（不逐行成段，指南 §4.3）
    static func paragraphs(fromRawText text: String) -> [Paragraph] {
        var result: [Paragraph] = []
        var current: [String] = []
        func flush() {
            guard !current.isEmpty else { return }
            let original = current.joined(separator: "\n")
            let joined = current.map { normalize($0) }
                .filter { !$0.isEmpty }.joined(separator: "")
            if !joined.isEmpty {
                result.append(Paragraph(
                    original: original, normalized: joined,
                    isSceneMarker: isSceneMarker(joined),
                    isTitle: result.isEmpty && isChapterTitle(joined)))
            }
            current = []
        }
        for line in text.components(separatedBy: "\n") {
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                flush()
            } else {
                current.append(line)
            }
        }
        flush()
        return result
    }
}

// MARK: 标点分析（指南 §4.2）

enum PunctuationAnalyzer {
    /// 英文缩写：句点不作句末（Mr. Smith 等）
    private static let abbreviations: Set<String> = [
        "mr", "mrs", "ms", "dr", "st", "prof", "sr", "jr",
        "vs", "etc", "e.g", "i.e", "u.s", "u.k", "no", "fig",
    ]

    /// 段尾标点分类（跳过收尾引号/括号看最后一个实义标点）
    static func endingKind(of text: String) -> PunctuationKind {
        let chars = Array(text)
        var i = chars.count - 1
        while i >= 0, "”’」』）)\"'".contains(chars[i]) { i -= 1 }
        guard i >= 0 else { return .none }
        // 连续省略号 …… 或 ... 先判
        if chars[i] == "…" { return .ellipsis }
        if chars[i] == ".", i >= 2, chars[i - 1] == ".", chars[i - 2] == "." {
            return .ellipsis
        }
        if chars[i] == "—" { return .dash }
        switch chars[i] {
        case "，", ",": return .comma
        case "、": return .enumerationComma
        case "；", ";": return .semicolon
        case "：", ":": return .colon
        case "。", ".": return .period
        case "？", "?": return .question
        case "！", "!": return .exclamation
        default: return .none
        }
    }

    /// 英文句点是否真句末：小数/版本号（3.14、iOS 17.5）、
    /// 缩写（Mr.）、单字母首字母缩写（J. R.）都不切
    static func isSentencePeriod(chars: [Character], at i: Int) -> Bool {
        guard chars[i] == "." else { return false }
        let prev: Character? = i > 0 ? chars[i - 1] : nil
        let next: Character? = i + 1 < chars.count ? chars[i + 1] : nil
        // 数字.数字：小数/版本号
        if let prev, let next, prev.isNumber, next.isNumber { return false }
        // 省略号 ... 由调用方整组处理
        if prev == "." || next == "." { return false }
        // 前一个词是缩写或单字母
        var word = ""
        var j = i - 1
        while j >= 0, chars[j].isLetter || chars[j] == "." {
            word = String(chars[j]) + word
            j -= 1
        }
        let lower = word.lowercased()
        if abbreviations.contains(lower) { return false }
        if word.count == 1, word.first?.isUppercase == true { return false }
        // 句点后紧跟字母（域名/文件名）不切
        if let next, next.isLetter, prev?.isLetter == true { return false }
        return true
    }

    /// 引号深度（嵌套引用识别，指南 §6.6）：开引号 +1 闭引号 -1
    static func quoteDepthDelta(_ c: Character) -> Int {
        switch c {
        case "“", "‘", "「", "『": return 1
        case "”", "’", "」", "』": return -1
        default: return 0
        }
    }
}

// MARK: 对话分析（指南 §6）

enum DialogueAnalyzer {
    private static let speechVerbs = ["说", "道", "问", "答", "喊", "叫",
                                      "笑", "叹", "吼", "嚷", "嘀咕", "开口"]

    /// 段内含引号对话内容（开引号后有实义文字）
    static func containsDialogue(_ text: String) -> Bool {
        var depth = 0
        for c in text {
            depth += PunctuationAnalyzer.quoteDepthDelta(c)
            if depth > 0, c.isLetter || c.isNumber { return true }
        }
        return false
    }

    /// 以引号开头（纯对话段）
    static func startsWithQuote(_ text: String) -> Bool {
        guard let first = text.first else { return false }
        return "“‘「『\"".contains(first)
    }

    /// 旁白归属段：含说话动词（他说/她回答/笑道…）
    static func isAttribution(_ text: String) -> Bool {
        speechVerbs.contains { text.contains($0) }
    }

    /// 引号内实义字数占比（第十四波 D-53 对话多音色）：
    /// 引号内字母/数字/汉字数 ÷ 全句实义字数。嵌套引号
    /// 深度≥1 都算对话内；无实义字返回 0。
    static func quotedRatio(_ text: String) -> Double {
        var depth = 0
        var quoted = 0
        var total = 0
        for c in text {
            let delta = PunctuationAnalyzer.quoteDepthDelta(c)
            if delta != 0 {
                depth = max(0, depth + delta)
                continue
            }
            guard c.isLetter || c.isNumber else { continue }
            total += 1
            if depth > 0 { quoted += 1 }
        }
        guard total > 0 else { return 0 }
        return Double(quoted) / Double(total)
    }

    /// 对话音色判定：引号内占实义字一半以上才用对话
    /// 音色——「他说：『走吧。』」归对话，「『走。』他转身
    /// 离开房间」归旁白，避免一句里频繁换声。纯旁白无
    /// 引号恒 false；标题由计划层强制旁白（D-54）。
    static func usesDialogueVoice(_ text: String) -> Bool {
        quotedRatio(text) >= 0.5
    }
}

// MARK: 语义分段（指南 §5）

enum SemanticSegmenter {
    struct RawSegment: Equatable {
        var text: String
        var isSentenceEnd: Bool
        var isDialogue: Bool
    }

    /// 意群转换连接词：长句在此前断开用意群停顿
    private static let ideaShiftWords = ["但是", "然而", "不过", "只是",
                                         "于是", "因此", "所以", "却",
                                         "反而", "其实", "原来", "突然"]

    /// 段落切句：句末标点切分，连续问叹/省略号整组，
    /// 收尾引号并入本句；嵌套引号内（深度≥2）句末不切；
    /// 英文句点经 PunctuationAnalyzer 判真伪
    static func sentences(in paragraph: String) -> [RawSegment] {
        let chars = Array(paragraph)
        var result: [RawSegment] = []
        var current = ""
        var depth = 0
        var i = 0
        func flush(sentenceEnd: Bool) {
            let t = current.trimmingCharacters(in: .whitespaces)
            if !t.isEmpty {
                result.append(RawSegment(
                    text: t, isSentenceEnd: sentenceEnd,
                    isDialogue: DialogueAnalyzer.containsDialogue(t)))
            }
            current = ""
        }
        while i < chars.count {
            let c = chars[i]
            depth = max(0, depth + PunctuationAnalyzer.quoteDepthDelta(c))
            current.append(c)
            let isEnder: Bool
            switch c {
            case "。", "！", "？", "!", "?":
                isEnder = depth < 2
            case "…":
                // …… 整组：只在最后一个 … 处切
                isEnder = depth < 2
                    && !(i + 1 < chars.count && chars[i + 1] == "…")
            case ".":
                // ... 省略号整组，或真句末句点
                if i + 2 < chars.count, chars[i + 1] == ".", chars[i + 2] == "." {
                    current.append("..")
                    i += 2
                    isEnder = depth < 2
                } else {
                    isEnder = depth < 2
                        && PunctuationAnalyzer.isSentencePeriod(chars: chars, at: i)
                }
            default:
                isEnder = false
            }
            if isEnder {
                // 连续问叹并入同一句（？！、！！）
                while i + 1 < chars.count, "！？!?".contains(chars[i + 1]) {
                    i += 1
                    current.append(chars[i])
                }
                // 收尾引号/括号并入
                while i + 1 < chars.count, "”’」』）)\"".contains(chars[i + 1]) {
                    depth = max(0, depth
                        + PunctuationAnalyzer.quoteDepthDelta(chars[i + 1]))
                    i += 1
                    current.append(chars[i])
                }
                flush(sentenceEnd: true)
            }
            i += 1
        }
        flush(sentenceEnd: false)
        return result
    }

    /// 长句内部换气/意群切分：>48 字在逗号/分号/冒号/破折号处
    /// 断成意群段（每段 ≥10 字），短句不拆（指南 §5/§6.5：
    /// 不把每句引号文本都拆成独立音频段，短对话保持连贯）
    static func clauses(of segment: RawSegment) -> [RawSegment] {
        guard segment.text.count > 48 else { return [segment] }
        let chars = Array(segment.text)
        var parts: [RawSegment] = []
        var current = ""
        var depth = 0
        var i = 0
        while i < chars.count {
            let c = chars[i]
            depth = max(0, depth + PunctuationAnalyzer.quoteDepthDelta(c))
            current.append(c)
            let breakPunct: Set<Character> = ["，", ",", "；", ";", "：", ":", "、"]
            let remaining = chars.count - i - 1
            if depth == 0, breakPunct.contains(c),
               current.count >= 12, remaining >= 10 {
                parts.append(RawSegment(
                    text: current.trimmingCharacters(in: .whitespaces),
                    isSentenceEnd: false,
                    isDialogue: DialogueAnalyzer.containsDialogue(current)))
                current = ""
            }
            i += 1
        }
        let tail = current.trimmingCharacters(in: .whitespaces)
        if !tail.isEmpty {
            parts.append(RawSegment(
                text: tail, isSentenceEnd: segment.isSentenceEnd,
                isDialogue: DialogueAnalyzer.containsDialogue(tail)))
        }
        return parts.count > 1 ? parts : [segment]
    }

    /// 意群段后停顿档：连接词起头的新意群用意群转换，
    /// 超长意群后用换气，其余按段尾标点
    static func clausePauseKind(current: RawSegment,
                                next: RawSegment?) -> (base: Int, isIdeaShift: Bool) {
        if let next, ideaShiftWords.contains(where: { next.text.hasPrefix($0) }) {
            return (0, true) // base 由参数表 ideaShift 填
        }
        return (current.text.count > 60 ? -1 : 0, false) // -1 = 换气档
    }
}

// MARK: 韵律控制（指南 §3/§7/§9/§11）

enum ProsodyController {
    /// 确定性微变：同标点停顿按段文本哈希在 ±8% 内微变，
    /// 避免机械一致；同输入恒同输出（可测、缓存稳定）
    static func varied(base: Int, seed: String, range: PauseRange?) -> Int {
        var hash: UInt64 = 1469598103934665603
        for byte in seed.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1099511628211
        }
        let unit = Double(hash % 1000) / 1000.0 // 0..<1
        var value = Double(base) * (0.92 + 0.16 * unit)
        if let range {
            // D-97 后多档 base==min，下半微变直接钳到 min
            // 会让同档停顿全相等（微变失效）；低于下限的
            // 部分反射到下限上方，保下限也保微变。
            if value < Double(range.min) {
                value = 2 * Double(range.min) - value
            }
            value = min(max(value, Double(range.min)), Double(range.max))
        }
        return Int(value.rounded())
    }

    /// 主入口：标题 + 段落（已过滤文本）→ 段 + 段后停顿。
    /// 过滤在调用方先行（不改原文，指南 §4.1）；场景标记段
    /// 不朗读，只把前一段边界升为场景切换。
    static func plan(title: String?, paragraphs: [String],
                     settings: ProsodySettings,
                     capabilities: TTSProviderCapabilities,
                     mergeDialogue: Bool = true) -> [ProsodySegment] {
        var blocks: [(text: String, isTitle: Bool, isScene: Bool,
                      paragraphIndex: Int)] = []
        if let title, !TextPreprocessor.normalize(title).isEmpty {
            blocks.append((TextPreprocessor.normalize(title),
                           true, false, -1))
        }
        for (paragraphIndex, paragraph) in paragraphs.enumerated() {
            // 段内普通换行只作衔接：逐行规整后拼接（§4.3）
            let joined = paragraph.components(separatedBy: "\n")
                .map { TextPreprocessor.normalize($0) }
                .filter { !$0.isEmpty }.joined(separator: "")
            guard !joined.isEmpty else { continue }
            blocks.append((joined, false,
                           TextPreprocessor.isSceneMarker(joined),
                           paragraphIndex))
        }
        return plan(blocks: blocks, settings: settings,
                    capabilities: capabilities,
                    mergeDialogue: mergeDialogue)
    }

    /// 原始长文本入口：预处理切段落（空行分段、标题/场景识别）
    static func plan(rawText: String, settings: ProsodySettings,
                     capabilities: TTSProviderCapabilities) -> [ProsodySegment] {
        let blocks = TextPreprocessor.paragraphs(fromRawText: rawText)
            .enumerated()
            .map { (text: $1.normalized, isTitle: $1.isTitle,
                    isScene: $1.isSceneMarker,
                    paragraphIndex: $1.isTitle ? -1 : $0) }
        return plan(blocks: blocks, settings: settings,
                    capabilities: capabilities)
    }

    private static func plan(
        blocks: [(text: String, isTitle: Bool, isScene: Bool,
                  paragraphIndex: Int)],
        settings: ProsodySettings,
        capabilities: TTSProviderCapabilities,
        mergeDialogue: Bool = true) -> [ProsodySegment] {
        let params = ProsodyParameters.preset(settings.style)
        // 用户滑杆为基准，预设按比例缩放（小说档比例 1）
        let paragraphBase = scaled(settings.paragraphPause,
                                   preset: params.paragraphEnd, novel: 450)
        let dialogueBase = scaled(settings.dialoguePause,
                                  preset: params.dialogueTurn, novel: 220)

        struct Item {
            var raw: SemanticSegmenter.RawSegment
            var blockIndex: Int
            var isTitle: Bool
            var paragraphIndex: Int
        }
        var items: [Item] = []
        var sceneAfterBlock: Set<Int> = []
        for (blockIndex, block) in blocks.enumerated() {
            if block.isScene {
                sceneAfterBlock.insert(blockIndex - 1)
                continue
            }
            if block.isTitle {
                items.append(Item(
                    raw: .init(text: block.text, isSentenceEnd: true,
                               isDialogue: false),
                    blockIndex: blockIndex, isTitle: true,
                    paragraphIndex: -1))
                continue
            }
            for sentence in SemanticSegmenter.sentences(in: block.text) {
                for clause in SemanticSegmenter.clauses(of: sentence) {
                    items.append(Item(raw: clause, blockIndex: blockIndex,
                                      isTitle: false,
                                      paragraphIndex: block.paragraphIndex))
                }
            }
        }

        var segments: [ProsodySegment] = []
        for (index, item) in items.enumerated() {
            let next: Item? = index + 1 < items.count ? items[index + 1] : nil
            let boundary: ProsodyBoundary
            var base: Int
            var range: PauseRange?
            if next == nil {
                boundary = .chapter
                base = settings.chapterPause // 不乘强度系数（§11 保底）
            } else if sceneAfterBlock.contains(item.blockIndex) {
                boundary = .scene
                base = params.sceneChange
            } else if item.isTitle {
                boundary = .title
                base = paragraphBase
            } else if next!.blockIndex != item.blockIndex {
                boundary = .paragraph
                base = paragraphBase
            } else if isDialogueTransition(current: item.raw, next: next!.raw) {
                boundary = .dialogue
                base = dialogueBase
            } else if item.raw.isSentenceEnd {
                boundary = .sentence
                let kind = PunctuationAnalyzer.endingKind(of: item.raw.text)
                if let suspense = params.suspenseEnd,
                   kind == .question || kind == .ellipsis {
                    base = suspense
                } else if let r = params.range(for: kind) {
                    // 句号/问号/叹号/省略号按标点表，普通句末取较大者
                    // 与语义句末档对齐（不叠加，取一档）
                    base = max(r.base, kind == .period ? params.sentenceEnd : 0)
                    range = r
                } else {
                    base = params.sentenceEnd
                }
            } else {
                // 意群/短语：连接词起头意群转换，超长换气，
                // 其余按段尾标点（逗号/顿号/分号/冒号/破折号）
                let kind = PunctuationAnalyzer.endingKind(of: item.raw.text)
                if let nextRaw = next?.raw,
                   SemanticSegmenter.clausePauseKind(current: item.raw,
                                                     next: nextRaw).isIdeaShift {
                    boundary = .clause
                    base = params.ideaShift
                } else if item.raw.text.count > 60 {
                    boundary = .clause
                    base = params.breath
                } else if let r = params.range(for: kind) {
                    boundary = .clause
                    base = r.base
                    range = r
                } else {
                    boundary = .phrase
                    base = params.phraseJoin
                }
            }

            // 微变 + 强度系数（章节档不乘系数、不微变）
            var pause: Int
            if boundary == .chapter {
                pause = base
            } else {
                let variedBase = varied(base: base,
                                        seed: item.raw.text + boundary.rawValue,
                                        range: range)
                pause = Int((Double(variedBase)
                             * settings.intensity.coefficient).rounded())
            }
            // 策略折算（指南 §9）
            switch settings.strategy {
            case .native:
                pause = 0
            case .hybrid:
                if !boundary.isStructural { pause = 0 }
            case .manual:
                break
            }
            // 防叠加（D-97）：Manual + Azure 时逗号/顿号/分号
            // 已由 SSML exact silence 写进本段音频，播放器再等
            // 同一档就是双倍停顿；句末 Sentenceboundary 已置 0，
            // 结构边界无 SSML 落点，仍由播放器间隔执行。
            if settings.strategy == .manual,
               capabilities.supportsSSML, boundary == .clause {
                switch PunctuationAnalyzer.endingKind(of: item.raw.text) {
                case .comma, .enumerationComma, .semicolon:
                    pause = 0
                default:
                    break
                }
            }
            segments.append(ProsodySegment(
                text: item.raw.text, originalText: item.raw.text,
                pauseAfterMs: pause, boundary: boundary,
                isDialogue: item.raw.isDialogue,
                isTitle: item.isTitle,
                paragraphIndex: item.paragraphIndex))
        }
        return mergedForSynthesis(segments, settings: settings,
                                  mergeDialogue: mergeDialogue)
    }

    /// 合成单元合并（D-98）：Hybrid/Native 句内韵律交引擎，
    /// 若仍逐句/逐意群送合成，每段段界韵律重置（句首重音、
    /// 句末收尾）加播放器切换，停顿全调 0 也一顿一顿。
    /// 故非结构边界（句末/意群/短语）相邻段合并为整段/
    /// 多句一次合成，引擎在单元内自然连读；只在结构边界
    /// （标题/段落/场景/章节，及需停顿或换声的对话边界）
    /// 分段，播放器间隔也只落在这些边界。Manual 系统全控
    /// 逐段停顿，不合并。对话边界：对话停顿为 0（或
    /// Native）且无独立对话音色（mergeDialogue）时跨界
    /// 合并；停顿 >0 或对话多音色开启时保留分段。
    /// 单元上限 280 字防超引擎单次合成长度，超限在句界
    /// 断开。高亮/历史锚点按段下标映射，合并段同属一段
    /// 不受影响；句数口径变为合成单元数。
    static let maxSynthesisUnitChars = 280

    static func mergedForSynthesis(
        _ segments: [ProsodySegment], settings: ProsodySettings,
        mergeDialogue: Bool = true) -> [ProsodySegment] {
        guard settings.strategy != .manual else { return segments }
        var merged: [ProsodySegment] = []
        for segment in segments {
            if var last = merged.last,
               canMerge(last, segment, settings: settings,
                        mergeDialogue: mergeDialogue) {
                last.text += segment.text
                last.originalText += segment.originalText
                last.pauseAfterMs = segment.pauseAfterMs
                last.boundary = segment.boundary
                last.isDialogue = last.isDialogue || segment.isDialogue
                merged[merged.count - 1] = last
            } else {
                merged.append(segment)
            }
        }
        return merged
    }

    private static func canMerge(
        _ last: ProsodySegment, _ next: ProsodySegment,
        settings: ProsodySettings, mergeDialogue: Bool) -> Bool {
        guard !last.isTitle, !next.isTitle,
              last.paragraphIndex == next.paragraphIndex,
              last.text.count + next.text.count
                <= maxSynthesisUnitChars
        else { return false }
        if !last.boundary.isStructural { return true }
        // 对话边界：无停顿需求且不换声才跨界合并
        if last.boundary == .dialogue, mergeDialogue,
           settings.strategy == .native
            || settings.dialoguePause == 0 {
            return true
        }
        return false
    }

    private static func scaled(_ userValue: Int, preset: Int,
                               novel: Int) -> Int {
        Int((Double(userValue) * Double(preset) / Double(novel)).rounded())
    }

    /// 对话边界：对话↔旁白转换，或相邻两段独立引号对话
    /// （人物切换）；引号本身不产生大停顿（指南 §6.1/§6.2）
    private static func isDialogueTransition(
        current: SemanticSegmenter.RawSegment,
        next: SemanticSegmenter.RawSegment) -> Bool {
        if current.isDialogue != next.isDialogue { return true }
        if current.isDialogue, next.isDialogue {
            // 同一引号内连续短句保持口语连贯（§6.4），不算切换；
            // 下一段以引号起头或带归属（她回答：…）才是人物切换
            if DialogueAnalyzer.startsWithQuote(next.text)
                || DialogueAnalyzer.isAttribution(next.text) {
                return true
            }
        }
        return false
    }

    /// Azure SSML silence 落点（指南 §8/§9）：
    /// - Manual：句内标点用 mstts:silence exact 按计算值，
    ///   句间停顿由播放器间隔执行，Sentenceboundary 置 0
    ///   避免与播放器间隔重复叠加；
    /// - Hybrid/Native：不写 silence，保留引擎原生韵律；
    /// - 自然听书关：返回 nil，调用方走旧六档逻辑。
    /// 返回 nil = 不写 mstts:silence 元素。
    static func ssmlSilenceValues(settings: ProsodySettings)
        -> [String: Int]? {
        guard settings.enabled, settings.strategy == .manual else {
            return nil
        }
        let params = ProsodyParameters.preset(settings.style)
        let k = settings.intensity.coefficient
        func scaled(_ v: Int) -> Int {
            Int((Double(v) * k).rounded())
        }
        return [
            "Comma-exact": scaled(params.comma.base),
            "Enumerationcomma-exact": scaled(params.enumerationComma.base),
            "Semicolon-exact": scaled(params.semicolon.base),
            "Sentenceboundary-exact": 0,
        ]
    }

    /// 是否应在 SSML 中省略 silence（自然开 + Hybrid/Native）
    static func omitsSSMLSilence(settings: ProsodySettings) -> Bool {
        settings.enabled && settings.strategy != .manual
    }
}
