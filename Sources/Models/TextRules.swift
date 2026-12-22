import Foundation

// MARK: - D-72 正文替换 / 多音字读音校正
//
// 与关键词过滤（FilterRule，只作用于朗读合成前文本）区分：
// 正文替换作用于阅读显示与朗读句计划两处；读音校正只
// 作用于合成发音，不改显示文本。作用域：本书 / 全文
// （所有书）。规则持久化随 settings.json，可管理删除。

enum TextRuleScope: String, Codable, CaseIterable, Identifiable {
    case book = "本书"
    case allBooks = "全文（所有书）"
    var id: String { rawValue }
}

struct TextReplacementRule: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var source: String
    var replacement: String
    var scope: TextRuleScope = .book
    /// scope=.book 时归属书；全文为 nil
    var bookID: UUID?
    var enabled: Bool = true

    func applies(to bookID: UUID) -> Bool {
        enabled && (scope == .allBooks || self.bookID == bookID)
    }
}

struct PronunciationRule: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    /// 多音字/词原文
    var word: String
    /// 拼音（带声调数字，如 chong2；多字空格分隔）
    var pinyin: String
    /// 同音字（导入引擎无 phoneme 时文本替换用，可空；
    /// 空时导入引擎以拼音文本合成，可能逐字母读）
    var homophone: String = ""
    var scope: TextRuleScope = .book
    var bookID: UUID?
    var enabled: Bool = true

    func applies(to bookID: UUID) -> Bool {
        enabled && (scope == .allBooks || self.bookID == bookID)
    }
}

/// 按段跳过合成规则（D-73 内容过滤器）：段前字句匹配
/// 段落开头、段后字句匹配段落结尾，可单填或同填
/// （同填须都符合）；符合整段跳过朗读合成。与关键词
/// 过滤（句内删/换/跳句）、正文替换（改显示文本）
/// 三者区分：本规则不改文本，只决定整段读不读。
struct ParagraphSkipRule: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    /// 段前字句：段落开头须以此开始（空=不限）
    var prefix: String = ""
    /// 段后字句：段落结尾须以此结束（空=不限）
    var suffix: String = ""
    /// 前/后字句按正则匹配（仍锚定段首/段尾）
    var isRegex: Bool = false
    var scope: TextRuleScope = .book
    var bookID: UUID?
    var enabled: Bool = true
    /// 阅读时隐藏该段（默认只淡化标记、不隐藏）
    var hideInReading: Bool = false

    func applies(to bookID: UUID) -> Bool {
        enabled && (scope == .allBooks || self.bookID == bookID)
    }

    /// 至少填一头且正则可编译才有效
    var isValid: Bool {
        ParagraphSkipEngine.isValid(self)
    }

    var summary: String {
        var parts: [String] = []
        if !prefix.isEmpty { parts.append("段前「\(prefix)」") }
        if !suffix.isEmpty { parts.append("段后「\(suffix)」") }
        return parts.joined(separator: " + ")
            + (isRegex ? "（正则）" : "")
    }
}

enum ParagraphSkipEngine {
    static func isValid(_ rule: ParagraphSkipRule) -> Bool {
        let prefix = rule.prefix
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let suffix = rule.suffix
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prefix.isEmpty || !suffix.isEmpty else { return false }
        if rule.isRegex {
            if !prefix.isEmpty, regex(prefix) == nil { return false }
            if !suffix.isEmpty, regex(suffix) == nil { return false }
        }
        return true
    }

    /// 段落是否命中：首尾空白先裁，段前锚段首、段后
    /// 锚段尾；同填两头都须符合。无效规则永不命中。
    static func matches(_ paragraph: String,
                        rule: ParagraphSkipRule) -> Bool {
        guard isValid(rule) else { return false }
        let text = paragraph
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return false }
        let prefix = rule.prefix
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let suffix = rule.suffix
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !prefix.isEmpty {
            if rule.isRegex {
                guard let re = regex(prefix),
                      let m = re.firstMatch(
                        in: text,
                        range: NSRange(text.startIndex..., in: text)),
                      m.range.location == 0
                else { return false }
            } else if !text.hasPrefix(prefix) {
                return false
            }
        }
        if !suffix.isEmpty {
            if rule.isRegex {
                // 任一匹配抵达段尾即算（首个匹配未抵尾
                // 不代表没有抵尾的匹配，如 a|ab 匹配 ab）
                guard let re = regex(suffix) else { return false }
                let full = NSRange(text.startIndex..., in: text)
                let reachesEnd = re.matches(in: text, range: full)
                    .contains {
                        $0.range.location + $0.range.length
                            == full.length
                    }
                guard reachesEnd else { return false }
            } else if !text.hasSuffix(suffix) {
                return false
            }
        }
        return true
    }

    /// 一章命中段集合（skip=跳过合成，hide=其中阅读
    /// 隐藏的段，hide ⊆ skip）。paragraphs 为调用方
    /// 口径文本（阅读页传显示文本，朗读同集合消费）。
    static func skippedIndices(
        paragraphs: [String], rules: [ParagraphSkipRule],
        bookID: UUID
    ) -> (skip: Set<Int>, hide: Set<Int>) {
        var skip: Set<Int> = []
        var hide: Set<Int> = []
        let active = rules.filter { $0.applies(to: bookID) }
        guard !active.isEmpty else { return (skip, hide) }
        for (index, paragraph) in paragraphs.enumerated() {
            for rule in active where matches(paragraph, rule: rule) {
                skip.insert(index)
                if rule.hideInReading { hide.insert(index) }
            }
        }
        return (skip, hide)
    }

    /// 试匹配：当前章命中段数（编辑器预览用，草稿
    /// 规则不看 enabled/作用域，只看匹配本身）
    static func trialCount(paragraphs: [String],
                           rule: ParagraphSkipRule) -> Int {
        paragraphs.filter { matches($0, rule: rule) }.count
    }

    /// 规则指纹（卷页重分页/句计划失效用）
    static func fingerprint(rules: [ParagraphSkipRule],
                            bookID: UUID) -> String {
        var hasher = Hasher()
        for rule in rules where rule.applies(to: bookID) {
            hasher.combine(rule.prefix)
            hasher.combine(rule.suffix)
            hasher.combine(rule.isRegex)
            hasher.combine(rule.hideInReading)
        }
        return String(hasher.finalize())
    }

    // 正则编译缓存：逐段逐渲染重复编译是浪费；句计划
    // 预加载在后台线程跑，缓存加锁。dotMatchesLineSeparators
    // 让段内换行也能被 . 跨过（作者的话常多行一段）。
    private static let cacheLock = NSLock()
    private static var cache: [String: NSRegularExpression] = [:]
    private static func regex(_ pattern: String)
        -> NSRegularExpression? {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        if let hit = cache[pattern] { return hit }
        guard let compiled = try? NSRegularExpression(
            pattern: pattern, options: [.dotMatchesLineSeparators])
        else { return nil }
        if cache.count > 64 { cache.removeAll() }
        cache[pattern] = compiled
        return compiled
    }
}

enum TextRuleEngine {
    /// 正文替换：按规则顺序字面替换（非正则），
    /// 只应用启用且作用域匹配的规则
    static func applyReplacements(_ text: String,
                                  rules: [TextReplacementRule],
                                  bookID: UUID) -> String {
        var result = text
        for rule in rules where rule.applies(to: bookID)
            && !rule.source.isEmpty {
            result = result.replacingOccurrences(
                of: rule.source, with: rule.replacement)
        }
        return result
    }

    static func applicablePronunciations(
        _ rules: [PronunciationRule], bookID: UUID
    ) -> [PronunciationRule] {
        rules.filter { $0.applies(to: bookID) && !$0.word.isEmpty }
    }

    /// 拼音合法性：字母/声调数字/空格（ü 写 v），
    /// 防 SSML 属性注入；非法返回 nil 不注入
    static func normalizedPinyin(_ raw: String) -> String? {
        let s = raw.trimmingCharacters(in: .whitespaces)
            .lowercased()
            .replacingOccurrences(of: "ü", with: "v")
        guard !s.isEmpty, s.count <= 60,
              s.allSatisfy({ $0.isLetter && $0.isASCII
                             || $0.isNumber || $0 == " " })
        else { return nil }
        return s
    }

    /// 导入引擎读音口径：有同音字换同音字，否则换拼音文本
    static func applyForImportedEngine(
        _ text: String, rules: [PronunciationRule]) -> String {
        var result = text
        for rule in rules where rule.enabled && !rule.word.isEmpty {
            let spoken = rule.homophone.isEmpty
                ? (normalizedPinyin(rule.pinyin) ?? rule.word)
                : rule.homophone
            result = result.replacingOccurrences(
                of: rule.word, with: spoken)
        }
        return result
    }

    /// 规则指纹（音频缓存键/句计划失效用）
    static func fingerprint(replacements: [TextReplacementRule],
                            pronunciations: [PronunciationRule],
                            bookID: UUID) -> String {
        var hasher = Hasher()
        for rule in replacements where rule.applies(to: bookID) {
            hasher.combine(rule.source)
            hasher.combine(rule.replacement)
        }
        for rule in pronunciations where rule.applies(to: bookID) {
            hasher.combine(rule.word)
            hasher.combine(rule.pinyin)
            hasher.combine(rule.homophone)
        }
        return String(hasher.finalize())
    }
}
