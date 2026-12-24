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
    /// 多音字（单个字；旧规则整词存此字段兼容）
    var character: String
    /// 词条件：含该字的词，字可在前/中/后；
    /// 空=无条件，该字全书统一读音
    var contextWord: String = ""
    /// 兼容旧字段：词条件或多音字
    var word: String
    /// 带调拼音，如 chóng（旧数字调解码时迁移）
    var pinyin: String
    var homophone: String = ""
    var scope: TextRuleScope = .book
    var bookID: UUID?
    var enabled: Bool = true

    init(id: UUID = UUID(), character: String,
         contextWord: String = "", pinyin: String,
         homophone: String = "",
         scope: TextRuleScope = .book,
         bookID: UUID? = nil, enabled: Bool = true) {
        self.id = id
        self.character = character
        self.contextWord = contextWord
        self.word = contextWord.isEmpty ? character : contextWord
        self.pinyin = PinyinTone.marked(pinyin) ?? pinyin
        self.homophone = homophone
        self.scope = scope
        self.bookID = bookID
        self.enabled = enabled
    }

    /// 旧调用兼容：整词规则
    init(id: UUID = UUID(), word: String, pinyin: String,
         homophone: String = "",
         scope: TextRuleScope = .book,
         bookID: UUID? = nil, enabled: Bool = true) {
        self.init(id: id, character: word, contextWord: "",
                  pinyin: pinyin, homophone: homophone,
                  scope: scope, bookID: bookID,
                  enabled: enabled)
    }

    enum CodingKeys: String, CodingKey {
        case id, character, contextWord, word, pinyin
        case homophone, scope, bookID, enabled
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        let oldWord = try c.decodeIfPresent(
            String.self, forKey: .word) ?? ""
        character = try c.decodeIfPresent(
            String.self, forKey: .character) ?? oldWord
        contextWord = try c.decodeIfPresent(
            String.self, forKey: .contextWord) ?? ""
        word = contextWord.isEmpty ? character : contextWord
        let rawPinyin = try c.decodeIfPresent(
            String.self, forKey: .pinyin) ?? ""
        pinyin = PinyinTone.marked(rawPinyin) ?? rawPinyin
        homophone = try c.decodeIfPresent(
            String.self, forKey: .homophone) ?? ""
        scope = try c.decodeIfPresent(
            TextRuleScope.self, forKey: .scope) ?? .book
        bookID = try c.decodeIfPresent(UUID.self, forKey: .bookID)
        enabled = try c.decodeIfPresent(
            Bool.self, forKey: .enabled) ?? true
    }

    var summary: String {
        let marked = PinyinTone.marked(pinyin) ?? pinyin
        if contextWord.isEmpty {
            return "\(character) · \(marked)"
        }
        return "\(character) 在「\(contextWord)」中 · \(marked)"
    }

    var isValid: Bool {
        guard !character.isEmpty,
              PinyinTone.marked(pinyin) != nil else {
            return false
        }
        return contextWord.isEmpty
            || contextWord.contains(character)
    }

    func applies(to bookID: UUID) -> Bool {
        enabled && (scope == .allBooks || self.bookID == bookID)
    }
}

/// 带调拼音与数字调互转（D-99）：覆盖
/// āáǎà ēéěè īíǐì ōóǒò ūúǔù ǖǘǚǜ。
/// 存储/显示用带调，Azure sapi 用数字调。
enum PinyinTone {
    private static let table: [(Character, [Character])] = [
        ("a", ["ā", "á", "ǎ", "à"]),
        ("e", ["ē", "é", "ě", "è"]),
        ("i", ["ī", "í", "ǐ", "ì"]),
        ("o", ["ō", "ó", "ǒ", "ò"]),
        ("u", ["ū", "ú", "ǔ", "ù"]),
        ("ü", ["ǖ", "ǘ", "ǚ", "ǜ"]),
    ]

    /// 任意输入（带调/数字调）→ 带调；非法 nil
    static func marked(_ raw: String) -> String? {
        guard let sapi = sapi(raw) else { return nil }
        return sapi.split(separator: " ").map { syllable in
            var chars = Array(syllable)
            guard let last = chars.last, last.isNumber,
                  let tone = Int(String(last)) else {
                return String(chars)
                    .replacingOccurrences(of: "v", with: "ü")
            }
            chars.removeLast()
            if tone == 5 || tone == 0 {
                return String(chars)
                    .replacingOccurrences(of: "v", with: "ü")
            }
            var target: Int?
            for (i, ch) in chars.enumerated() {
                let base = ch == "v" ? Character("ü") : ch
                if base == "a" || base == "e" {
                    target = i; break
                }
            }
            if target == nil,
               let i = chars.firstIndex(of: "o"),
               i + 1 < chars.count, chars[i + 1] == "u" {
                target = i
            }
            if target == nil {
                for (i, ch) in chars.enumerated().reversed()
                where "aeiouüv".contains(ch) {
                    target = i; break
                }
            }
            guard let i = target else { return String(chars) }
            let base = chars[i] == "v"
                ? Character("ü") : chars[i]
            if let entry = table.first(where: { $0.0 == base }) {
                chars[i] = entry.1[tone - 1]
            }
            return String(chars).replacingOccurrences(
                of: "v", with: "ü")
        }.joined(separator: " ")
    }

    /// 任意输入（带调/数字调）→ sapi 数字调；非法 nil
    static func sapi(_ raw: String) -> String? {
        var s = raw.trimmingCharacters(in: .whitespaces)
            .lowercased()
        guard !s.isEmpty, s.count <= 60 else { return nil }
        for (base, markedForms) in table {
            for (index, form) in markedForms.enumerated() {
                s = s.replacingOccurrences(
                    of: String(form),
                    with: "\(base)\u{1}\(index + 1)")
            }
        }
        s = s.replacingOccurrences(of: "ü", with: "v")
        var syllables: [String] = []
        for part in s.split(separator: " ") {
            var tone: Int?
            var letters = ""
            for ch in part {
                if ch == "\u{1}" { continue }
                if ch.isNumber {
                    guard tone == nil,
                          let n = Int(String(ch)),
                          (0...5).contains(n) else { return nil }
                    tone = n
                } else if ch.isLetter && ch.isASCII {
                    letters.append(ch)
                } else {
                    return nil
                }
            }
            guard !letters.isEmpty else { return nil }
            syllables.append(
                letters + (tone.map { String($0) } ?? ""))
        }
        guard !syllables.isEmpty else { return nil }
        return syllables.joined(separator: " ")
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
        rules.filter { $0.applies(to: bookID) && $0.isValid }
    }

    /// 拼音合法性：带调/数字调均可，返回 sapi
    /// 数字调（SSML 用）；非法 nil 防注入
    static func normalizedPinyin(_ raw: String) -> String? {
        PinyinTone.sapi(raw)
    }

    /// 命中位置：词条件命中时只标该字（字在词中
    /// 前/中/后均可，词内多处同字全标）；无词
    /// 条件标全书该字。长词条件优先，命中不重叠。
    static func pronunciationHits(
        _ text: String, rules: [PronunciationRule]
    ) -> [(range: Range<String.Index>,
           rule: PronunciationRule)] {
        let usable = rules.filter {
            $0.enabled && $0.isValid
        }.sorted {
            $0.contextWord.count > $1.contextWord.count
        }
        var hits: [(Range<String.Index>, PronunciationRule)] = []
        for rule in usable {
            let needle = rule.contextWord.isEmpty
                ? rule.character : rule.contextWord
            var search = text.startIndex..<text.endIndex
            while let found = text.range(
                of: needle, range: search) {
                if rule.contextWord.isEmpty {
                    hits.append((found, rule))
                } else {
                    var inner = found.lowerBound..<found.upperBound
                    while let charRange = text.range(
                        of: rule.character, range: inner) {
                        hits.append((charRange, rule))
                        inner = charRange.upperBound
                            ..<found.upperBound
                    }
                }
                search = found.upperBound..<text.endIndex
            }
        }
        var kept: [(Range<String.Index>, PronunciationRule)] = []
        for hit in hits where !kept.contains(where: {
            $0.0.overlaps(hit.0)
        }) {
            kept.append(hit)
        }
        return kept.sorted { $0.0.lowerBound < $1.0.lowerBound }
            .map { (range: $0.0, rule: $0.1) }
    }

    /// 导入引擎读音口径：命中位置换同音字，
    /// 否则换带调拼音文本
    static func applyForImportedEngine(
        _ text: String, rules: [PronunciationRule]) -> String {
        let hits = pronunciationHits(text, rules: rules)
        guard !hits.isEmpty else { return text }
        var result = ""
        var cursor = text.startIndex
        for hit in hits {
            result += text[cursor..<hit.range.lowerBound]
            result += hit.rule.homophone.isEmpty
                ? (PinyinTone.marked(hit.rule.pinyin)
                   ?? String(text[hit.range]))
                : hit.rule.homophone
            cursor = hit.range.upperBound
        }
        result += text[cursor...]
        return result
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
            hasher.combine(rule.character)
            hasher.combine(rule.contextWord)
            hasher.combine(rule.pinyin)
            hasher.combine(rule.homophone)
        }
        return String(hasher.finalize())
    }
}
