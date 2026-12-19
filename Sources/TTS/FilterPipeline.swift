import Foundation

/// 关键词过滤管线（D-07）：合成前按规则顺序依次作用，返回过滤文本与命中报告。
enum FilterPipeline {
    struct Result: Equatable {
        var text: String
        var hits: [FilterHit]
    }

    static func apply(_ text: String, rules: [FilterRule]) -> Result {
        var current = text
        var hits: [FilterHit] = []
        for rule in rules where rule.enabled && !rule.keyword.isEmpty {
            guard let regex = makeRegex(rule) else { continue }
            switch rule.action {
            case .skipSentence:
                let sentences = SentenceSplitter.split(current)
                var kept: [String] = []
                var removed = 0
                for sentence in sentences {
                    if regex.firstMatch(in: sentence,
                                        range: NSRange(sentence.startIndex..., in: sentence)) != nil {
                        removed += 1
                    } else {
                        kept.append(sentence)
                    }
                }
                if removed > 0 {
                    current = kept.joined()
                    hits.append(FilterHit(id: rule.id, keyword: rule.keyword,
                                          action: rule.action, count: removed))
                }
            case .delete, .replace, .pronounce:
                let replacement = rule.action == .delete ? "" : rule.replacement
                let ns = current as NSString
                let matches = regex.matches(in: current, range: NSRange(location: 0, length: ns.length))
                guard !matches.isEmpty else { continue }
                // 改读/替换：正则时支持 $1 引用；字面量时 replacement 按纯文本转义
                let template = rule.isRegex ? replacement
                    : NSRegularExpression.escapedTemplate(for: replacement)
                current = regex.stringByReplacingMatches(
                    in: current, range: NSRange(location: 0, length: ns.length),
                    withTemplate: template)
                hits.append(FilterHit(id: rule.id, keyword: rule.keyword,
                                      action: rule.action, count: matches.count))
            }
        }
        // 清理删除后残留的连续空格与孤立标点前空格
        current = current.replacingOccurrences(of: " {2,}", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return Result(text: current, hits: hits)
    }

    private static func makeRegex(_ rule: FilterRule) -> NSRegularExpression? {
        let pattern = rule.isRegex ? rule.keyword
            : NSRegularExpression.escapedPattern(for: rule.keyword)
        return try? NSRegularExpression(pattern: pattern)
    }
}
