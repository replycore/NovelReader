import Foundation

/// Azure SSML 生成（D-06）：mstts:silence 管标点/句间，break 管段落/标题，prosody 管语速/音调。
enum SSMLBuilder {
    static func escapeXML(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }

    /// style 合法性：仅字母/数字/连字符（防 SSML 注入）；非法或
    /// 空返回 nil 表示不注入 express-as（UI 另行提示不支持）
    static func validStyle(_ style: String) -> String? {
        let s = style.trimmingCharacters(in: .whitespaces)
        guard !s.isEmpty, s.count <= 40,
              s.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" })
        else { return nil }
        return s
    }

    private static func percent(_ value: Double) -> String {
        let v = Int(value.rounded())
        return v >= 0 ? "+\(v)%" : "\(v)%"
    }

    /// - Parameters:
    ///   - title: 章节标题（可选），读完后插入标题档 break
    ///   - paragraphs: 已过滤的段落文本，段间插入段落档 break
    /// 多音字注音（D-72）：原文分段转义，命中词包
    /// <phoneme alphabet="sapi" ph="拼音">词</phoneme>，
    /// Azure zh-CN 按拼音声调发音；拼音非法不注入
    static func phonemeAnnotated(_ text: String,
                                 rules: [PronunciationRule]) -> String {
        let usable = rules.filter {
            $0.enabled && !$0.word.isEmpty
                && TextRuleEngine.normalizedPinyin($0.pinyin) != nil
        }
        guard !usable.isEmpty else { return escapeXML(text) }
        var result = ""
        var rest = Substring(text)
        while !rest.isEmpty {
            var best: (rule: PronunciationRule, range: Range<Substring.Index>)?
            for rule in usable {
                if let r = rest.range(of: rule.word),
                   best == nil || r.lowerBound < best!.range.lowerBound {
                    best = (rule, r)
                }
            }
            guard let hit = best else {
                result += escapeXML(String(rest))
                break
            }
            result += escapeXML(String(rest[..<hit.range.lowerBound]))
            let ph = TextRuleEngine.normalizedPinyin(hit.rule.pinyin) ?? ""
            result += "<phoneme alphabet=\"sapi\" ph=\"\(ph)\">"
                + escapeXML(hit.rule.word) + "</phoneme>"
            rest = rest[hit.range.upperBound...]
        }
        return result
    }

    static func build(title: String?, paragraphs: [String], settings: TTSSettings,
                      pronunciation: [PronunciationRule] = []) -> String {
        let p = settings.pauses
        // Azure 无独立省略号 silence 类型：句间档取 sentence/ellipsis 较大值近似（D-06）
        let sentenceMs = max(p.sentence, p.ellipsis)
        var body = ""
        // 自然听书开时段落/标题停顿由播放器段间间隔执行，
        // SSML 内不再写 break 防重复叠加（D-45）
        let useBreaks = !settings.prosody.enabled
        if let title, !title.isEmpty {
            body += phonemeAnnotated(title, rules: pronunciation)
            if useBreaks { body += "<break time=\"\(p.title)ms\"/>" }
        }
        for (i, paragraph) in paragraphs.enumerated() where !paragraph.isEmpty {
            if i > 0, useBreaks { body += "<break time=\"\(p.paragraph)ms\"/>" }
            body += phonemeAnnotated(paragraph, rules: pronunciation)
        }
        // 自然听书（D-45）：Manual 用计算值 exact silence 且句间
        // 置 0（句间停顿由播放器间隔执行，防重复叠加）；
        // Hybrid/Native 省略 silence 保留引擎原生韵律；
        // 自然听书关走旧六档。
        let silence: String
        if let values = ProsodyController.ssmlSilenceValues(
            settings: settings.prosody) {
            silence = values.sorted { $0.key < $1.key }
                .map { "<mstts:silence type=\"\($0.key)\" value=\"\($0.value)ms\"/>" }
                .joined()
        } else if ProsodyController.omitsSSMLSilence(settings: settings.prosody) {
            silence = ""
        } else {
            silence = """
            <mstts:silence type="Comma-exact" value="\(p.comma)ms"/>\
            <mstts:silence type="Enumerationcomma-exact" value="\(p.comma)ms"/>\
            <mstts:silence type="Semicolon-exact" value="\(p.semicolon)ms"/>\
            <mstts:silence type="Sentenceboundary-exact" value="\(sentenceMs)ms"/>
            """
        }
        // 情感风格（第十一波）：express-as 包 prosody，styledegree
        // 夹 0.01...2；style 非法字符不注入（不冒充生效）
        let prosody = "<prosody rate=\"\(percent(settings.rate))\" "
            + "pitch=\"\(percent(settings.pitch))\" "
            + "volume=\"\(percent(settings.volume))\">\(body)</prosody>"
        let styled: String
        if let style = validStyle(settings.azureStyle) {
            let degree = min(max(settings.azureStyleDegree, 0.01), 2)
            styled = "<mstts:express-as style=\"\(style)\" "
                + "styledegree=\"\(String(format: "%.2f", degree))\">"
                + prosody + "</mstts:express-as>"
        } else {
            styled = prosody
        }
        return """
        <speak version="1.0" xmlns="http://www.w3.org/2001/10/synthesis" \
        xmlns:mstts="https://www.w3.org/2001/mstts" xml:lang="zh-CN">\
        <voice name="\(escapeXML(settings.effectiveVoice))">\(silence)\(styled)</voice></speak>
        """
    }

    /// 单句 SSML（逐句合成播放用；句间停顿由播放器在句间等待，见 AzureTTSPlayer）
    static func buildSentence(_ sentence: String, settings: TTSSettings,
                              pronunciation: [PronunciationRule] = []) -> String {
        build(title: nil, paragraphs: [sentence], settings: settings,
              pronunciation: pronunciation)
    }
}
