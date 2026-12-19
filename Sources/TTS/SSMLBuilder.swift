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

    private static func percent(_ value: Double) -> String {
        let v = Int(value.rounded())
        return v >= 0 ? "+\(v)%" : "\(v)%"
    }

    /// - Parameters:
    ///   - title: 章节标题（可选），读完后插入标题档 break
    ///   - paragraphs: 已过滤的段落文本，段间插入段落档 break
    static func build(title: String?, paragraphs: [String], settings: TTSSettings) -> String {
        let p = settings.pauses
        // Azure 无独立省略号 silence 类型：句间档取 sentence/ellipsis 较大值近似（D-06）
        let sentenceMs = max(p.sentence, p.ellipsis)
        var body = ""
        if let title, !title.isEmpty {
            body += escapeXML(title)
            body += "<break time=\"\(p.title)ms\"/>"
        }
        for (i, paragraph) in paragraphs.enumerated() where !paragraph.isEmpty {
            if i > 0 { body += "<break time=\"\(p.paragraph)ms\"/>" }
            body += escapeXML(paragraph)
        }
        return """
        <speak version="1.0" xmlns="http://www.w3.org/2001/10/synthesis" \
        xmlns:mstts="https://www.w3.org/2001/mstts" xml:lang="zh-CN">\
        <voice name="\(settings.effectiveVoice)">\
        <mstts:silence type="Comma-exact" value="\(p.comma)ms"/>\
        <mstts:silence type="Enumerationcomma-exact" value="\(p.comma)ms"/>\
        <mstts:silence type="Semicolon-exact" value="\(p.semicolon)ms"/>\
        <mstts:silence type="Sentenceboundary-exact" value="\(sentenceMs)ms"/>\
        <prosody rate="\(percent(settings.rate))" pitch="\(percent(settings.pitch))">\
        \(body)</prosody></voice></speak>
        """
    }

    /// 单句 SSML（逐句合成播放用；句间停顿由播放器在句间等待，见 AzureTTSPlayer）
    static func buildSentence(_ sentence: String, settings: TTSSettings) -> String {
        build(title: nil, paragraphs: [sentence], settings: settings)
    }
}
