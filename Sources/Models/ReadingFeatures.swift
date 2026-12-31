import Foundation

// MARK: - 第九波：书签 / 全文搜索 / 阅读统计（D-46）

/// 书签：按书隔离持久化（LibraryStore.bookmarks），摘录为加书签时
/// 锚点段落前 60 字，跳转按章+段定位。
struct Bookmark: Identifiable, Codable, Equatable, Hashable {
    var id: UUID = UUID()
    var bookID: UUID
    var chapterIndex: Int
    var paragraphIndex: Int
    var chapterTitle: String
    var excerpt: String
    var createdAt: Date = Date()

    static func make(bookID: UUID, chapter: Chapter, paragraphIndex: Int) -> Bookmark {
        let paragraph = chapter.paragraphs.indices.contains(paragraphIndex)
            ? chapter.paragraphs[paragraphIndex] : ""
        return Bookmark(bookID: bookID, chapterIndex: chapter.index,
                        paragraphIndex: max(paragraphIndex, 0),
                        chapterTitle: chapter.title,
                        excerpt: String(paragraph.prefix(60)))
    }
}

/// 全文搜索命中：章+段定位，摘录带命中前后上下文。
struct BookSearchHit: Identifiable, Equatable {
    var chapterIndex: Int
    var chapterTitle: String
    var paragraphIndex: Int
    var excerpt: String
    /// 命中在摘录中的字符偏移（高亮用）
    var matchOffsetInExcerpt: Int
    var matchLength: Int

    var id: String { "\(chapterIndex)-\(paragraphIndex)-\(matchOffsetInExcerpt)" }
}

enum BookSearch {
    static let defaultLimit = 200
    static let contextCharacters = 30

    /// 搜索词的简繁变体（第十三波 D-52）：原词/繁体/简体
    /// 去重。显示繁体时用户可能输简体、原文繁体时用户可能
    /// 输简体，双向都认，不要求用户先切输入法。
    static func queryVariants(_ query: String) -> [String] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return [] }
        var variants: [String] = []
        for candidate in [needle,
                          ChineseConverter.toTraditional(needle),
                          ChineseConverter.toSimplified(needle)]
        where !variants.contains(candidate) {
            variants.append(candidate)
        }
        return variants
    }

    /// 书内全文搜索：全部章节段落，大小写不敏感；同一段多次命中
    /// 逐条出结果；达到 limit 即停（防长篇卡顿），调用方据
    /// hits.count == limit 提示可能还有更多。
    /// traditional=true 时按显示文本（繁体转换后）搜索，
    /// 摘录/章名即显示形态，命中偏移与正文高亮同坐标；
    /// 搜索词简繁变体都匹配（D-52 修旧「搜原文、高亮按
    /// 输入词对显示文本」对不上）。
    static func search(chapters: [Chapter], query: String,
                       traditional: Bool = false,
                       limit: Int = defaultLimit,
                       shouldContinue: () -> Bool = { true })
        -> [BookSearchHit] {
        let variants = queryVariants(query)
        guard !variants.isEmpty, limit > 0 else { return [] }
        var hits: [BookSearchHit] = []
        for chapter in chapters {
            // 后台搜索取消检查（D-53）：逐章查，新搜索作废旧任务
            guard shouldContinue() else { return hits }
            let chapterTitle = ChineseConverter.convert(
                chapter.title, traditional: traditional)
            for (paragraphIndex, rawParagraph) in chapter.paragraphs.enumerated() {
                // 单章超大时逐章检查不够（D-54 审计）：每
                // 128 段再查取消，旧搜索真停不与新搜索抢 CPU
                if paragraphIndex > 0, paragraphIndex % 128 == 0,
                   !shouldContinue() { return hits }
                let paragraph = ChineseConverter.convert(
                    rawParagraph, traditional: traditional)
                var searchStart = paragraph.startIndex
                while searchStart < paragraph.endIndex {
                    // 多变体取位置最靠前（同位取最长）的命中
                    var best: Range<String.Index>?
                    for variant in variants {
                        guard let range = paragraph.range(
                            of: variant, options: .caseInsensitive,
                            range: searchStart..<paragraph.endIndex)
                        else { continue }
                        if let current = best {
                            if range.lowerBound < current.lowerBound
                                || (range.lowerBound == current.lowerBound
                                    && range.upperBound > current.upperBound) {
                                best = range
                            }
                        } else {
                            best = range
                        }
                    }
                    guard let range = best else { break }
                    let matchLength = paragraph.distance(
                        from: range.lowerBound, to: range.upperBound)
                    let matchStart = paragraph.distance(
                        from: paragraph.startIndex, to: range.lowerBound)
                    let excerptStart = max(0, matchStart - contextCharacters)
                    let excerptEnd = min(
                        paragraph.count,
                        matchStart + matchLength + contextCharacters)
                    let excerpt = String(paragraph.dropFirst(excerptStart)
                        .prefix(excerptEnd - excerptStart))
                    hits.append(BookSearchHit(
                        chapterIndex: chapter.index,
                        chapterTitle: chapterTitle,
                        paragraphIndex: paragraphIndex,
                        excerpt: (excerptStart > 0 ? "…" : "") + excerpt
                            + (excerptEnd < paragraph.count ? "…" : ""),
                        matchOffsetInExcerpt: (excerptStart > 0 ? 1 : 0)
                            + (matchStart - excerptStart),
                        matchLength: matchLength))
                    if hits.count >= limit { return hits }
                    searchStart = range.upperBound > range.lowerBound
                        ? range.upperBound
                        : paragraph.index(after: range.lowerBound)
                }
            }
        }
        return hits
    }
}

/// 目录页章节标题搜索（D-135）：只搜章名不搜正文，
/// 输入即过滤。口径与全文搜索一致：大小写不敏感、
/// 简繁变体双向都认（D-52）；空格分多个关键词须
/// 全部命中（「614 保护」）；纯数字词还认章序
/// （第 N 章，标题里没写章号也能按号找）。
/// 原始标题与显示标题（简繁+正文替换后）任一命中
/// 即算，替换改名后新旧名都能搜到。
enum ChapterTitleSearch {
    static func tokens(_ query: String) -> [String] {
        query.split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
    }

    static func isActive(_ query: String) -> Bool {
        !tokens(query).isEmpty
    }

    static func matches(titles: [String], chapterIndex: Int,
                        query: String) -> Bool {
        let words = tokens(query)
        guard !words.isEmpty else { return true }
        return words.allSatisfy { word in
            if let number = Int(word), number == chapterIndex + 1 {
                return true
            }
            return BookSearch.queryVariants(word).contains { variant in
                titles.contains {
                    $0.range(of: variant,
                             options: .caseInsensitive) != nil
                }
            }
        }
    }

    /// displayTitles 与 chapters 等长平行（显示形态章名）；
    /// 不等长时只按原始标题搜，不错位套用。
    static func filter(chapters: [Chapter],
                       displayTitles: [String],
                       query: String) -> [Chapter] {
        guard isActive(query) else { return chapters }
        let aligned = displayTitles.count == chapters.count
        return chapters.enumerated().compactMap { offset, chapter in
            let titles = aligned
                ? [chapter.title, displayTitles[offset]]
                : [chapter.title]
            return matches(titles: titles,
                           chapterIndex: chapter.index,
                           query: query) ? chapter : nil
        }
    }

    /// 命中在标题中的字符区间（高亮用）：各关键词简繁
    /// 变体的全部出现位置，合并重叠后按序返回
    /// （offset/length 均为字符数）。
    static func matchRanges(in title: String, query: String)
        -> [(offset: Int, length: Int)] {
        var ranges: [(offset: Int, length: Int)] = []
        for word in tokens(query) {
            for variant in BookSearch.queryVariants(word) {
                var start = title.startIndex
                while start < title.endIndex,
                      let range = title.range(
                        of: variant, options: .caseInsensitive,
                        range: start..<title.endIndex) {
                    ranges.append((
                        title.distance(from: title.startIndex,
                                       to: range.lowerBound),
                        title.distance(from: range.lowerBound,
                                       to: range.upperBound)))
                    start = range.upperBound > range.lowerBound
                        ? range.upperBound
                        : title.index(after: range.lowerBound)
                }
            }
        }
        var merged: [(offset: Int, length: Int)] = []
        for range in ranges.sorted(by: { $0.offset < $1.offset }) {
            if let last = merged.last,
               range.offset < last.offset + last.length {
                let end = max(last.offset + last.length,
                              range.offset + range.length)
                merged[merged.count - 1] = (
                    last.offset, end - last.offset)
            } else {
                merged.append(range)
            }
        }
        return merged
    }
}

/// 目录分卷分组（D-135）：卷信息只存在于章标题
/// 「卷名 · 章名」前缀（TXT 分章 D-49 卷分级；
/// EPUB 等无卷层级时标题无此形态）。前缀带卷标记
/// （第X卷/篇/集/部、卷X、上/下卷、上/下部、
/// Volume N 等）即成卷；无标记但同前缀连续 ≥3 章
/// 也成卷（卷名是纯副题如「风起云涌 · 第一章」）。
/// 无卷章节归无标题组平铺。搜索在原分组内过滤，
/// 跨卷结果保留卷头，不因过滤后章数变少丢分组。
struct ChapterVolumeGroup: Identifiable, Equatable {
    var title: String?
    var chapters: [Chapter]
    var id: String {
        "\(chapters.first?.index ?? -1)-\(title ?? "")"
    }
    func contains(chapterIndex: Int) -> Bool {
        chapters.contains { $0.index == chapterIndex }
    }
}

enum ChapterVolumeGrouping {
    static let separator = " · "

    /// 拆「卷名 · 章名」前缀；无分隔符返回 nil
    static func splitPrefix(_ title: String)
        -> (volume: String, own: String)? {
        guard let range = title.range(of: separator)
        else { return nil }
        let volume = String(title[..<range.lowerBound])
            .trimmingCharacters(in: .whitespaces)
        let own = String(title[range.upperBound...])
            .trimmingCharacters(in: .whitespaces)
        guard !volume.isEmpty, !own.isEmpty else { return nil }
        return (volume, own)
    }

    static func isVolumeMarked(_ volume: String) -> Bool {
        let numerals = "0123456789一二三四五六七八九十百千零〇两"
        func isNumeralRun(_ text: Substring) -> Bool {
            !text.isEmpty && text.allSatisfy {
                numerals.contains($0)
            }
        }
        // 第X卷/篇/集/部（可带副题，如「第一卷 风起」）
        if volume.hasPrefix("第") {
            let rest = volume.dropFirst()
            if let mark = rest.firstIndex(where: {
                "卷篇集部".contains($0)
            }), isNumeralRun(rest[..<mark]) {
                return true
            }
        }
        // 卷X / 篇X
        if let first = volume.first, "卷篇".contains(first),
           isNumeralRun(volume.dropFirst().prefix(while: {
               numerals.contains($0)
           })) {
            return true
        }
        // 上卷/下卷/上部/下部/前篇/后篇 等
        if ["上卷", "下卷", "上部", "下部", "前篇", "后篇",
            "上篇", "下篇"].contains(where: {
                volume.hasPrefix($0)
            }) {
            return true
        }
        let lower = volume.lowercased()
        return lower.hasPrefix("volume ")
            || lower.hasPrefix("part ")
            || lower.hasPrefix("book ")
    }

    static func groups(chapters: [Chapter])
        -> [ChapterVolumeGroup] {
        // 先按同前缀连续段切分，再判每段是否成卷
        var runs: [(volume: String?, chapters: [Chapter])] = []
        for chapter in chapters {
            let volume = splitPrefix(chapter.title)?.volume
            if var last = runs.last, last.volume == volume {
                last.chapters.append(chapter)
                runs[runs.count - 1] = last
            } else {
                runs.append((volume, [chapter]))
            }
        }
        var result: [ChapterVolumeGroup] = []
        for run in runs {
            let isVolume = run.volume.map {
                isVolumeMarked($0) || run.chapters.count >= 3
            } ?? false
            if isVolume, let volume = run.volume {
                result.append(ChapterVolumeGroup(
                    title: volume, chapters: run.chapters))
            } else if var last = result.last, last.title == nil {
                last.chapters += run.chapters
                result[result.count - 1] = last
            } else {
                result.append(ChapterVolumeGroup(
                    title: nil, chapters: run.chapters))
            }
        }
        return result
    }

    /// 组内行标题：去掉卷名前缀只留章名；非本组
    /// 前缀原样返回
    static func ownTitle(_ title: String,
                         volume: String?) -> String {
        guard let volume,
              let split = splitPrefix(title),
              split.volume == volume
        else { return title }
        return split.own
    }

    /// 搜索过滤保留分组（D-135 跨卷搜索）：组内按
    /// 标题搜索过滤，空组丢弃；displayTitles 与全部
    /// 章节等长平行，不等长只按原始标题
    static func filteredGroups(
        groups: [ChapterVolumeGroup], chapters: [Chapter],
        displayTitles: [String], query: String)
        -> [ChapterVolumeGroup] {
        guard ChapterTitleSearch.isActive(query) else {
            return groups
        }
        let aligned = displayTitles.count == chapters.count
        let displayByIndex = aligned
            ? Dictionary(uniqueKeysWithValues:
                zip(chapters.map(\.index), displayTitles))
            : [:]
        return groups.compactMap { group in
            let kept = group.chapters.filter { chapter in
                var titles = [chapter.title]
                if let display = displayByIndex[chapter.index] {
                    titles.append(display)
                }
                return ChapterTitleSearch.matches(
                    titles: titles,
                    chapterIndex: chapter.index, query: query)
            }
            guard !kept.isEmpty else { return nil }
            return ChapterVolumeGroup(title: group.title,
                                      chapters: kept)
        }
    }
}

/// 目录定位当前章（D-152）：进目录默认展开当前卷
/// （D-135）但列表停在顶部，当前章深在卷内要自己
/// 划找。进目录自动滚到当前章行；划走后浮出
/// 「回到当前章」一键滚回目录行——只滚目录，
/// 不跳正文、不关目录。纯判定可单测，视图只消费。
enum TOCLocatePolicy {
    /// 目录行滚动锚点 id：带前缀防与其它列表 id 撞
    static func rowID(chapterIndex: Int) -> String {
        "toc-chapter-\(chapterIndex)"
    }

    /// 定位前确保当前章所在卷展开：未手动操作过
    /// （nil）默认已展开当前卷，原样返回；手动集
    /// 缺当前卷（用户收起过）补入，其余展开状态
    /// 不动；当前章不在任何组（数据异常）原样返回
    static func expandedGroupIDsForLocate(
        groups: [ChapterVolumeGroup],
        chapterIndex: Int,
        expanded: Set<String>?) -> Set<String>? {
        guard var expanded else { return nil }
        if let group = groups.first(where: {
            $0.contains(chapterIndex: chapterIndex)
        }) {
            expanded.insert(group.id)
        }
        return expanded
    }

    /// 「回到当前章」浮钮显隐：当前章行不在可视区
    /// 才显；搜索中不显（过滤列表定位无意义，
    /// 清搜索回完整目录会自动定位）
    static func shouldShowReturnButton(
        currentRowVisible: Bool,
        searching: Bool) -> Bool {
        !currentRowVisible && !searching
    }
}

/// 跨书全文搜索跳转目标（D-89）：首页搜全部书籍正文，
/// 点结果进书定位章+段并高亮搜索词（简繁变体同书内口径）。
struct SearchJumpTarget: Equatable, Hashable {
    var chapterIndex: Int
    var paragraphIndex: Int
    var query: String
}

/// 跳段计划（D-103）：搜索/书签/笔记点条目定位。
/// 同章必须同时写卷页锚点（旧 jumpTo 只写
/// anchorParagraph，卷页当前页由 curlAnchorPara
/// 派生，同章点结果页不走）；跨章走 pending 三件套
/// 在 chapterIndex 变更时消费。滚动定位另发请求
/// （锚点值未变时 onChange 不触发，靠请求令牌）。
struct ReaderJumpPlan: Equatable {
    var anchorParagraph: Int?
    var curlAnchorPara: Int?
    var curlAnchorChunk: Int?
    var pendingAnchor: Int?
    var pendingCurlPara: Int?
    var pendingCurlChunk: Int?

    static func make(currentChapter: Int, targetChapter: Int,
                     paragraph: Int) -> ReaderJumpPlan {
        if targetChapter == currentChapter {
            return ReaderJumpPlan(
                anchorParagraph: paragraph,
                curlAnchorPara: paragraph, curlAnchorChunk: 0,
                pendingAnchor: nil, pendingCurlPara: nil,
                pendingCurlChunk: nil)
        }
        return ReaderJumpPlan(
            anchorParagraph: nil, curlAnchorPara: nil,
            curlAnchorChunk: nil, pendingAnchor: paragraph,
            pendingCurlPara: paragraph, pendingCurlChunk: 0)
    }
}

/// 跨书搜索结果按书分组（D-89）。
struct LibrarySearchGroup: Identifiable, Equatable {
    var bookID: UUID
    var bookTitle: String
    var hits: [BookSearchHit]
    var id: UUID { bookID }
}

/// 跨书搜索累加器：逐本喂命中（调用方逐本加载章节，
/// 不把全库章节同时驻内存），单本/总量双上限防长篇
/// 淹没结果；达到总量上限后 add 返回 false 停扫。
struct LibrarySearchAccumulator: Equatable {
    static let perBookLimit = 50
    static let totalLimit = 300
    private(set) var groups: [LibrarySearchGroup] = []
    private(set) var totalHits = 0
    var reachedLimit: Bool { totalHits >= Self.totalLimit }
    /// 本书还可取多少条（传给 BookSearch.search 的 limit）
    var nextBookLimit: Int {
        min(Self.perBookLimit, Self.totalLimit - totalHits)
    }
    @discardableResult
    mutating func add(bookID: UUID, bookTitle: String,
                      hits: [BookSearchHit]) -> Bool {
        let capped = Array(hits.prefix(max(nextBookLimit, 0)))
        if !capped.isEmpty {
            groups.append(LibrarySearchGroup(
                bookID: bookID, bookTitle: bookTitle, hits: capped))
            totalHits += capped.count
        }
        return !reachedLimit
    }
}

/// 阅读计时防挂机：前台停留才计时，无操作超过 idleLimit 秒后
/// 暂停累计（操作=翻页/点按/滚动锚点变化/朗读中，ReaderView
/// 更新 lastInteraction）。纯逻辑可单测，ReaderView 每 5 秒 tick。
struct ReadingTimeAccumulator: Equatable {
    static let idleLimit: TimeInterval = 120
    private(set) var creditedSeconds: Double = 0
    private var lastTick: Date?
    private var lastInteraction: Date?

    mutating func interact(at now: Date) {
        lastInteraction = now
        if lastTick == nil { lastTick = now }
    }

    /// 返回本次新累计秒数（供落盘增量）。
    @discardableResult
    mutating func tick(now: Date, isActive: Bool) -> Double {
        defer { lastTick = now }
        guard isActive, let last = lastTick, let interaction = lastInteraction
        else { return 0 }
        let elapsed = now.timeIntervalSince(last)
        guard elapsed > 0 else { return 0 }
        // 距上次操作已超 idleLimit 的部分不计：只计到
        // interaction+idleLimit 为止，挂机不虚高。
        let creditEnd = min(now, interaction.addingTimeInterval(Self.idleLimit))
        let credit = max(0, creditEnd.timeIntervalSince(last))
        let capped = min(credit, elapsed)
        creditedSeconds += capped
        return capped
    }
}

enum ReadingStatsFormat {
    /// 累计时长展示：<1 分钟「不足 1 分钟」，<1 小时「N 分钟」，
    /// 否则「H 小时 M 分」。
    static func duration(seconds: Double) -> String {
        let total = Int(seconds)
        if total < 60 { return "不足 1 分钟" }
        if total < 3600 { return "\(total / 60) 分钟" }
        return "\(total / 3600) 小时 \((total % 3600) / 60) 分"
    }

    /// 字数展示：万以上用「x.x 万字」。
    static func characters(_ count: Int) -> String {
        if count < 10_000 { return "\(count) 字" }
        return String(format: "%.1f 万字", Double(count) / 10_000)
    }
}

/// 跨章连续朗读策略（第九波 D-46）：纯逻辑可单测。
enum ContinuousChapterPolicy {
    /// 本章自然播完后的下一章下标；开关关或已是最后一章返回 nil。
    static func nextIndex(current: Int, chapterCount: Int,
                          enabled: Bool) -> Int? {
        guard enabled, current + 1 < chapterCount else { return nil }
        return current + 1
    }

    /// 章间等待毫秒：自然听书开时用章节停顿档（默认 1500），
    /// Native 策略不加额外停顿；自然听书关时固定 1500。
    static func pauseMs(settings: TTSSettings) -> Int {
        guard settings.prosody.enabled else { return 1500 }
        return settings.prosody.strategy == .native
            ? 0 : settings.prosody.chapterPause
    }
}

// MARK: - 第十波：划线笔记 / 按章睡眠（D-48）

/// 划线颜色（段落级划线，第十波）：rawValue 存盘，视图映射底色。
enum HighlightColor: String, Codable, CaseIterable, Identifiable {
    case yellow = "黄"
    case green = "绿"
    case blue = "蓝"
    case pink = "粉"
    var id: String { rawValue }
}

/// 划线样式（D-119 选字工具条）：下划线/波浪线/高亮/虚线。
/// 波浪线系统无原生线型，渲染用下划线+波浪色区分并在
/// DESIGN 明说，不假装真波浪。
enum HighlightStyle: String, Codable, CaseIterable, Identifiable {
    case underline = "下划线"
    case wavy = "波浪线"
    case highlight = "高亮"
    case dashed = "虚线"
    var id: String { rawValue }
}

/// 划线笔记：长按选字划线（颜色/样式可选）+ 可选笔记文字，按书隔离
/// 持久化（LibraryStore.notes），同书同章同段至多一条，重复划线
/// 改颜色/笔记。excerpt 为划线时段落原文（截 200 字），
/// 笔记列表跳转按章+段定位。
struct HighlightNote: Identifiable, Codable, Equatable, Hashable {
    var id: UUID = UUID()
    var bookID: UUID
    var chapterIndex: Int
    var paragraphIndex: Int
    var chapterTitle: String
    var excerpt: String
    var color: HighlightColor = .yellow
    /// 划线样式（D-119）：旧 JSON 无此字段取高亮（旧整段淡底）
    var style: HighlightStyle = .highlight
    /// 选字划线的选中原文（D-119）：nil=旧整段划线；
    /// 渲染时在段内定位此串只画选中范围
    var selectedText: String?
    var note: String = ""
    /// 收藏标记（第十五波 D-54 段落收藏，长按菜单入口）：与划线
    /// 可并存。纯收藏 hasHighlight=false、color 无意义
    /// 不展示；旧 JSON 无此二字段取 划线/未收藏。
    var isFavorite: Bool = false
    var hasHighlight: Bool = true
    var createdAt: Date = Date()
    var updatedAt: Date = Date()

    static func make(bookID: UUID, chapter: Chapter, paragraphIndex: Int,
                     color: HighlightColor = .yellow,
                     style: HighlightStyle = .highlight,
                     selectedText: String? = nil,
                     note: String = "",
                     isFavorite: Bool = false,
                     hasHighlight: Bool = true) -> HighlightNote {
        let paragraph = chapter.paragraphs.indices.contains(paragraphIndex)
            ? chapter.paragraphs[paragraphIndex] : ""
        return HighlightNote(bookID: bookID, chapterIndex: chapter.index,
                             paragraphIndex: max(paragraphIndex, 0),
                             chapterTitle: chapter.title,
                             excerpt: String(paragraph.prefix(200)),
                             color: color, style: style,
                             selectedText: selectedText, note: note,
                             isFavorite: isFavorite,
                             hasHighlight: hasHighlight)
    }

    /// 同位置判定（同书同章同段视为同一条划线）
    func isSamePosition(bookID: UUID, chapterIndex: Int,
                        paragraphIndex: Int) -> Bool {
        self.bookID == bookID && self.chapterIndex == chapterIndex
            && self.paragraphIndex == paragraphIndex
    }
}

/// 按章睡眠策略（第十波 D-48）：纯逻辑可单测。
/// remaining 为本次朗读还可播的章数（含当前章），nil 表示未设
/// 按章停、完全跟随跨章连续开关。设了按章停时：播完一章
/// remaining-1，到 0 停；remaining>1 时即使跨章连续关也续章
/// （用户设「播完 3 章停」的预期就是连播 3 章）。
enum SleepChapterPolicy {
    /// 手动开始朗读时的初始 remaining；sleepChapters<=0 返回 nil
    static func initialRemaining(sleepChapters: Int) -> Int? {
        sleepChapters > 0 ? sleepChapters : nil
    }

    /// 一章自然播完后是否续下一章，及续章后新的 remaining。
    /// hasNext 为是否还有下一章（最后一章永远停）。
    static func afterChapterFinished(remaining: Int?, continuousEnabled: Bool,
                                     hasNext: Bool)
        -> (shouldContinue: Bool, remaining: Int?) {
        guard hasNext else { return (false, remaining) }
        guard let remaining else { return (continuousEnabled, nil) }
        if remaining <= 1 { return (false, 0) }
        return (true, remaining - 1)
    }
}

// MARK: - 容错解码（审计 M9）：缺字段/未知枚举回默认，不整包失败

extension Bookmark {
    private enum CodingKeys: String, CodingKey {
        case id, bookID, chapterIndex, paragraphIndex
        case chapterTitle, excerpt, createdAt
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.decodeTolerant(UUID.self, forKey: .id) ?? UUID()
        bookID = c.decodeTolerant(UUID.self, forKey: .bookID) ?? UUID()
        chapterIndex = c.decodeTolerant(Int.self, forKey: .chapterIndex) ?? 0
        paragraphIndex = c.decodeTolerant(Int.self, forKey: .paragraphIndex) ?? 0
        chapterTitle = c.decodeTolerant(String.self, forKey: .chapterTitle) ?? ""
        excerpt = c.decodeTolerant(String.self, forKey: .excerpt) ?? ""
        createdAt = c.decodeTolerant(Date.self, forKey: .createdAt) ?? Date()
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(bookID, forKey: .bookID)
        try c.encode(chapterIndex, forKey: .chapterIndex)
        try c.encode(paragraphIndex, forKey: .paragraphIndex)
        try c.encode(chapterTitle, forKey: .chapterTitle)
        try c.encode(excerpt, forKey: .excerpt)
        try c.encode(createdAt, forKey: .createdAt)
    }
}

extension HighlightNote {
    private enum CodingKeys: String, CodingKey {
        case id, bookID, chapterIndex, paragraphIndex
        case chapterTitle, excerpt, color, style, selectedText
        case note, isFavorite
        case hasHighlight, createdAt, updatedAt
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.decodeTolerant(UUID.self, forKey: .id) ?? UUID()
        bookID = c.decodeTolerant(UUID.self, forKey: .bookID) ?? UUID()
        chapterIndex = c.decodeTolerant(Int.self, forKey: .chapterIndex) ?? 0
        paragraphIndex = c.decodeTolerant(Int.self, forKey: .paragraphIndex) ?? 0
        chapterTitle = c.decodeTolerant(String.self, forKey: .chapterTitle) ?? ""
        excerpt = c.decodeTolerant(String.self, forKey: .excerpt) ?? ""
        color = c.decodeTolerant(HighlightColor.self, forKey: .color) ?? .yellow
        style = c.decodeTolerant(HighlightStyle.self, forKey: .style) ?? .highlight
        selectedText = c.decodeTolerant(String.self, forKey: .selectedText)
        note = c.decodeTolerant(String.self, forKey: .note) ?? ""
        isFavorite = c.decodeTolerant(Bool.self, forKey: .isFavorite) ?? false
        hasHighlight = c.decodeTolerant(
            Bool.self, forKey: .hasHighlight) ?? true
        createdAt = c.decodeTolerant(Date.self, forKey: .createdAt) ?? Date()
        updatedAt = c.decodeTolerant(Date.self, forKey: .updatedAt) ?? createdAt
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(bookID, forKey: .bookID)
        try c.encode(chapterIndex, forKey: .chapterIndex)
        try c.encode(paragraphIndex, forKey: .paragraphIndex)
        try c.encode(chapterTitle, forKey: .chapterTitle)
        try c.encode(excerpt, forKey: .excerpt)
        try c.encode(color, forKey: .color)
        try c.encode(style, forKey: .style)
        try c.encodeIfPresent(selectedText, forKey: .selectedText)
        try c.encode(note, forKey: .note)
        try c.encode(isFavorite, forKey: .isFavorite)
        try c.encode(hasHighlight, forKey: .hasHighlight)
        try c.encode(createdAt, forKey: .createdAt)
        try c.encode(updatedAt, forKey: .updatedAt)
    }
}

/// 收藏切换判定（第十五波 D-54，纯逻辑）：同位置
/// 已有记录时只动收藏标记，不吞划线/笔记；纯收藏再
/// 切换整条删除；有划线的取消收藏只摘标记保留划线。
enum FavoriteToggleLogic {
    enum Decision: Equatable {
        case createFavorite
        case markFavorite
        case unmarkKeepHighlight
        case deletePureFavorite
    }
    static func decision(existing: HighlightNote?) -> Decision {
        guard let existing else { return .createFavorite }
        if !existing.isFavorite { return .markFavorite }
        return existing.hasHighlight
            ? .unmarkKeepHighlight : .deletePureFavorite
    }
}

/// 睡眠淡出策略（第十五波 D-54，纯逻辑）：分钟定时
/// 最后 30 秒线性渐弱到 0；按章停无预知整章时长，
/// 只在最后一句音频已知时长后、其最后至多 5 秒
/// （且不超过该句一半）渐弱，文案如实说明。
enum SleepFadePolicy {
    static let minuteFadeSeconds: TimeInterval = 30
    static let chapterFadeMaxSeconds: TimeInterval = 5

    /// 距分钟截止 remaining 秒时的音量 0...1；
    /// 淡出关恒 1，截止后 0。
    static func minuteVolume(remaining: TimeInterval,
                             enabled: Bool) -> Double {
        guard enabled else { return 1 }
        if remaining <= 0 { return 0 }
        return min(remaining / minuteFadeSeconds, 1)
    }

    /// 是否进入分钟淡出窗口
    static func isInMinuteFadeWindow(remaining: TimeInterval,
                                     enabled: Bool) -> Bool {
        enabled && remaining > 0
            && remaining <= minuteFadeSeconds
    }

    /// 按章停最后一句的淡出时长：至多 5 秒、不超过
    /// 该句时长一半（短句不整句无声）；非最后一章/
    /// 淡出关/时长未知返回 0 不淡出。
    static func chapterFadeDuration(audioDuration: TimeInterval,
                                    enabled: Bool,
                                    isFinalSleepChapter: Bool)
        -> TimeInterval {
        guard enabled, isFinalSleepChapter,
              audioDuration > 0 else { return 0 }
        return min(chapterFadeMaxSeconds, audioDuration / 2)
    }
}

// MARK: - 第十三波：听书历史 / 章节预加载（D-52）

/// 听书历史一条：最近朗读的书+章+句位置+时间，首页一键
/// 续播从记录句开始。同书只保留最新一条（逻辑见下）。
struct ListeningHistoryEntry: Identifiable, Codable, Equatable, Hashable {
    var bookID: UUID
    var bookTitle: String
    var chapterIndex: Int
    var chapterTitle: String
    /// 句下标（与朗读管线 sentences 同坐标，续播直接作起点）
    var sentenceIndex: Int
    /// 记录句所在段下标（第十六波 D-55）：续播锚点直接
    /// 用它，不再靠摘录文本匹配（过滤改写过的句旧法
    /// 找不到、锚点停章首）。旧记录无此字段为 nil，
    /// 回退摘录匹配。
    var paragraphIndex: Int? = nil
    var sentenceExcerpt: String = ""
    var updatedAt: Date = Date()

    var id: UUID { bookID }
}

enum ListeningHistoryLogic {
    static let limit = 20

    /// 记一条：同书去重保留最新，按时间倒序，超上限裁最旧。
    static func upsert(_ entry: ListeningHistoryEntry,
                       into entries: [ListeningHistoryEntry],
                       limit: Int = limit) -> [ListeningHistoryEntry] {
        var result = entries.filter { $0.bookID != entry.bookID }
        result.append(entry)
        result.sort { $0.updatedAt > $1.updatedAt }
        return Array(result.prefix(max(limit, 0)))
    }

    /// 删书连带清理 / 备份恢复后只留仍在书架的书。
    static func pruning(_ entries: [ListeningHistoryEntry],
                        keepingBookIDs: Set<UUID>) -> [ListeningHistoryEntry] {
        entries.filter { keepingBookIDs.contains($0.bookID) }
    }

    static func removing(bookIDs: Set<UUID>,
                         from entries: [ListeningHistoryEntry])
        -> [ListeningHistoryEntry] {
        entries.filter { !bookIDs.contains($0.bookID) }
    }
}

extension ListeningHistoryEntry {
    private enum CodingKeys: String, CodingKey {
        case bookID, bookTitle, chapterIndex, chapterTitle
        case sentenceIndex, paragraphIndex, sentenceExcerpt, updatedAt
    }
    // 容错解码：旧 settings.json 无此字段由调用方取空数组，
    // 单条缺字段回默认不整包失败
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        bookID = c.decodeTolerant(UUID.self, forKey: .bookID) ?? UUID()
        bookTitle = c.decodeTolerant(String.self, forKey: .bookTitle) ?? ""
        chapterIndex = max(
            c.decodeTolerant(Int.self, forKey: .chapterIndex) ?? 0, 0)
        chapterTitle = c.decodeTolerant(
            String.self, forKey: .chapterTitle) ?? ""
        sentenceIndex = max(
            c.decodeTolerant(Int.self, forKey: .sentenceIndex) ?? 0, 0)
        paragraphIndex = c.decodeTolerant(
            Int.self, forKey: .paragraphIndex).map { max($0, 0) }
        sentenceExcerpt = c.decodeTolerant(
            String.self, forKey: .sentenceExcerpt) ?? ""
        updatedAt = c.decodeTolerant(Date.self, forKey: .updatedAt) ?? Date()
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(bookID, forKey: .bookID)
        try c.encode(bookTitle, forKey: .bookTitle)
        try c.encode(chapterIndex, forKey: .chapterIndex)
        try c.encode(chapterTitle, forKey: .chapterTitle)
        try c.encode(sentenceIndex, forKey: .sentenceIndex)
        try c.encodeIfPresent(paragraphIndex,
                              forKey: .paragraphIndex)
        try c.encode(sentenceExcerpt, forKey: .sentenceExcerpt)
        try c.encode(updatedAt, forKey: .updatedAt)
    }
}

/// 启动自动阅读目标选择（D-60）：开关开时优先最近一条
/// 有效听书历史（书仍在架、章下标未越界）；无历史则取
/// 最近在读书（读过且未读完）从当前章首句开始；都没有
/// 返回 nil，冷启动停在首页不动作。纯逻辑可单测。
enum AutoReadOnLaunchPolicy {
    static func target(enabled: Bool,
                       history: [ListeningHistoryEntry],
                       books: [Book]) -> ListeningHistoryEntry? {
        guard enabled else { return nil }
        let valid = history
            .sorted { $0.updatedAt > $1.updatedAt }
            .first { entry in
                guard let book = books.first(
                    where: { $0.id == entry.bookID })
                else { return false }
                return entry.chapterIndex
                    < max(book.totalChapters, 1)
            }
        if let valid { return valid }
        guard let book = books
            .filter({ $0.lastReadAt != nil && $0.progress < 1 })
            .max(by: {
                ($0.lastReadAt ?? .distantPast)
                    < ($1.lastReadAt ?? .distantPast)
            })
        else { return nil }
        return ListeningHistoryEntry(
            bookID: book.id, bookTitle: book.title,
            chapterIndex: min(max(book.currentChapter, 0),
                              max(book.totalChapters - 1, 0)),
            chapterTitle: "", sentenceIndex: 0,
            paragraphIndex: max(book.currentParagraph, 0),
            sentenceExcerpt: "",
            updatedAt: book.lastReadAt ?? Date())
    }
}

/// 阅读位置锚点（D-96）：章+段+切块持久化在 Book，
/// 打开书籍定位到上次位置。保存取段口径与恢复夹取
/// 纯逻辑可单测；视图层只负责何时保存/恢复。
enum ReadingPositionPolicy {
    /// 保存的段：滚动模式取可见首段（实际读到处），
    /// 其余模式取导航锚点（当前页首段）
    static func paragraphToSave(isScroll: Bool,
                                visibleMin: Int?,
                                anchor: Int) -> Int {
        max(isScroll ? (visibleMin ?? anchor) : anchor, 0)
    }
    /// 恢复夹取：书变短/旧数据越界时落到末段，
    /// 空章落 0，不定位到不存在的段
    static func clampedParagraph(saved: Int,
                                 paragraphCount: Int) -> Int {
        guard paragraphCount > 0 else { return 0 }
        return min(max(saved, 0), paragraphCount - 1)
    }
}

/// 一章朗读句计划：过滤+切句/韵律分段的结果，playChapter
/// 与章节预加载共用同一构造（预加载的计划切章时直接消费，
/// 不重复算）。fingerprint 绑定影响计划的设置/规则/章内容，
/// 不匹配的预加载计划一律不消费、现场重算。
struct ChapterSentencePlan: Equatable {
    var chapterIndex: Int
    var sentences: [String]
    /// 与 sentences 等长：该句是否用对话音色（D-53，
    /// DialogueAnalyzer.usesDialogueVoice 判定）
    var dialogueFlags: [Bool] = []
    /// 与 sentences 等长：句所在段下标，标题句 -1（D-55
    /// 听书历史锚点直存，不靠摘录匹配）
    var paragraphIndices: [Int] = []
    var pauseOverrides: [Int: Int]
    var fingerprint: String
    var characterCount: Int
    /// 内嵌图文件名（预加载顺带预热图片解码用，最多取前几张）
    var inlineImageFileNames: [String]
}

/// 从此处朗读定位（D-109）：长按段落取该段首句，
/// 长按选字取选中文本所在句；该段被按段过滤跳过
/// （无句）取其后第一句，全章其后无句返回 nil
/// 由调用方回退章首。选中文本与句计划文本口径
/// 可能差关键词过滤/全角处理，匹配不到回退段首句，
/// 不猜位置。
enum ReadFromHerePolicy {
    static func sentenceIndex(sentences: [String],
                              paragraphIndices: [Int],
                              paragraph: Int,
                              selectedText: String? = nil) -> Int? {
        let candidates = paragraphIndices.indices.filter {
            paragraphIndices[$0] == paragraph
        }
        guard let first = candidates.first else {
            return paragraphIndices.firstIndex { $0 > paragraph }
        }
        guard let selectedText else { return first }
        let needle = normalized(selectedText)
        guard needle.count >= 2 else { return first }
        for index in candidates where sentences.indices.contains(index) {
            let sentence = normalized(sentences[index])
            if sentence.contains(needle)
                || (sentence.count >= 2 && needle.contains(sentence)) {
                return index
            }
        }
        return first
    }

    private static func normalized(_ text: String) -> String {
        text.filter { !$0.isWhitespace }
    }
}

/// 可朗读文本判定（D-150）：含字母或数字才有
/// 可合成内容。单独一行省略号「……」（srv 截图
/// 证实洞句形态）、纯标点/符号/表情句送引擎
/// 确定性返回空音频，成洞触发降级双提示；
/// 句计划层剔除、不请求引擎，停顿并入前句。
enum SpeakableTextPolicy {
    static func isSpeakable(_ text: String) -> Bool {
        text.unicodeScalars.contains {
            CharacterSet.alphanumerics.contains($0)
        }
    }
}

enum ChapterSentencePlanner {
    static func fingerprint(chapter: Chapter, settings: TTSSettings,
                            rules: [FilterRule],
                            skippedParagraphs: Set<Int> = []) -> String {
        var hasher = Hasher()
        hasher.combine(chapter.index)
        hasher.combine(chapter.title)
        hasher.combine(chapter.paragraphs.count)
        // 全段入指纹（D-54 审计）：旧指纹只吃首尾段+总
        // 字数，中间段同长改动（备份覆盖等）会误消费
        // 旧预加载计划；一章文本哈希成本远小于切句
        for paragraph in chapter.paragraphs {
            hasher.combine(paragraph)
        }
        for image in chapter.inlineImages {
            hasher.combine(image.paragraphIndex)
            hasher.combine(image.fileName)
        }
        hasher.combine(settings.prosody.fingerprint)
        hasher.combine(settings.pauses.title)
        hasher.combine(settings.pauses.paragraph)
        hasher.combine(settings.engine.rawValue)
        hasher.combine(settings.filterFullWidthSymbols)
        for rule in rules where rule.enabled {
            hasher.combine(rule.keyword)
            hasher.combine(rule.action.rawValue)
            hasher.combine(rule.replacement)
            hasher.combine(rule.isRegex)
        }
        // 按段跳过集合（D-73）：规则改动命中集合即变，
        // 预加载计划不误消费
        for index in skippedParagraphs.sorted() {
            hasher.combine(index)
        }
        return String(hasher.finalize())
    }

    /// 全角符号过滤（D-79）：开关开时合成前过滤，
    /// 阅读显示不受影响
    private static func fullWidthFiltered(
        _ text: String, settings: TTSSettings) -> String {
        settings.filterFullWidthSymbols
            ? FullWidthSymbolFilter.apply(text) : text
    }

    /// skippedParagraphs：按段跳过合成的段下标集合
    /// （D-73，阅读页按显示文本判定后传入，显示与
    /// 朗读同口径）；命中段整段不进句计划
    static func plan(chapter: Chapter, settings: TTSSettings,
                     rules: [FilterRule],
                     skippedParagraphs: Set<Int> = [])
        -> ChapterSentencePlan {
        var sentences: [String] = []
        var dialogueFlags: [Bool] = []
        var paragraphIndices: [Int] = []
        var pauseOverrides: [Int: Int] = [:]
        if settings.prosody.enabled {
            // 自然听书（D-45）：逐段过滤后交韵律引擎分段
            let filteredTitle = FilterPipeline.apply(
                fullWidthFiltered(chapter.title, settings: settings),
                rules: rules).text
            // 跳过段置空：韵律引擎跳过空段且段下标
            // 锚点不移位
            let filteredParagraphs = chapter.paragraphs
                .enumerated().map { index, paragraph in
                    skippedParagraphs.contains(index) ? ""
                        : FilterPipeline.apply(
                            fullWidthFiltered(paragraph,
                                              settings: settings),
                            rules: rules).text
                }
            let segments = ProsodyController.plan(
                title: filteredTitle, paragraphs: filteredParagraphs,
                settings: settings.prosody,
                capabilities: TTSProviderCapabilities.forEngine(
                    settings.engine),
                // 对话多音色开启时对话边界保留分段换声（D-98）
                mergeDialogue: !settings.dialogueVoiceIsDistinct)
            sentences = segments.map(\.text)
            // 标题恒旁白（D-54 审计：带引号的章名旧实现
            // 会误用对话音色，与 D-53 声明不符）
            dialogueFlags = segments.map {
                !$0.isTitle
                    && DialogueAnalyzer.usesDialogueVoice($0.text)
            }
            paragraphIndices = segments.map(\.paragraphIndex)
            for (index, segment) in segments.enumerated() {
                pauseOverrides[index] = segment.pauseAfterMs
            }
        } else {
            let segments = [chapter.title] + chapter.paragraphs
            for (segmentIndex, segment) in segments.enumerated() {
                // 按段跳过（D-73）：segmentIndex-1 为段下标
                if skippedParagraphs.contains(segmentIndex - 1) {
                    continue
                }
                let filtered = FilterPipeline.apply(
                    fullWidthFiltered(segment, settings: settings),
                    rules: rules).text
                let segmentSentences = filtered
                    .components(separatedBy: "\n")
                    .flatMap { SentenceSplitter.split($0) }
                guard !segmentSentences.isEmpty else { continue }
                sentences.append(contentsOf: segmentSentences)
                // segmentIndex 0 为标题，恒旁白（同上）
                dialogueFlags.append(contentsOf: segmentSentences.map {
                    segmentIndex != 0
                        && DialogueAnalyzer.usesDialogueVoice($0)
                })
                paragraphIndices.append(contentsOf: Array(
                    repeating: segmentIndex - 1,
                    count: segmentSentences.count))
                pauseOverrides[sentences.count - 1] = segmentIndex == 0
                    ? settings.pauses.title : settings.pauses.paragraph
            }
        }
        // 纯标点句剔除（D-150）：「……」单独成段
        // 两条分句路径都会成句，统一在此收口；
        // 其句后停顿并入前句（取较大，省略号的
        // 段落停顿不丢），章首纯标点无前句直接丢
        var keptSentences: [String] = []
        var keptDialogue: [Bool] = []
        var keptParagraphs: [Int] = []
        var keptPauses: [Int: Int] = [:]
        for index in sentences.indices {
            if SpeakableTextPolicy.isSpeakable(sentences[index]) {
                keptSentences.append(sentences[index])
                keptDialogue.append(dialogueFlags.indices
                    .contains(index) ? dialogueFlags[index] : false)
                keptParagraphs.append(paragraphIndices.indices
                    .contains(index) ? paragraphIndices[index] : -1)
                if let pause = pauseOverrides[index] {
                    keptPauses[keptSentences.count - 1] = pause
                }
            } else if let pause = pauseOverrides[index],
                      !keptSentences.isEmpty {
                let last = keptSentences.count - 1
                keptPauses[last] = max(keptPauses[last] ?? 0, pause)
            }
        }
        return ChapterSentencePlan(
            chapterIndex: chapter.index,
            sentences: keptSentences,
            dialogueFlags: keptDialogue,
            paragraphIndices: keptParagraphs,
            pauseOverrides: keptPauses,
            fingerprint: fingerprint(
                chapter: chapter, settings: settings, rules: rules,
                skippedParagraphs: skippedParagraphs),
            characterCount: chapter.paragraphs.reduce(0) { $0 + $1.count },
            inlineImageFileNames: Array(
                chapter.inlineImages.map(\.fileName).prefix(6)))
    }
}

/// 笔记导出 Markdown（第十四波 D-53）：按章分组、章内按
/// 段序；摘录逐行引用块，笔记正文与颜色/时间附后。
/// 标题里的 # 等标记转义防破坏结构；空笔记只出摘录。
enum NotesMarkdownExporter {
    static func markdown(bookTitle: String, author: String,
                         notes: [HighlightNote]) -> String {
        let sorted = notes.sorted {
            ($0.chapterIndex, $0.paragraphIndex, $0.createdAt)
                < ($1.chapterIndex, $1.paragraphIndex, $1.createdAt)
        }
        var lines: [String] = ["# 《\(escape(bookTitle))》笔记与收藏", ""]
        if !author.isEmpty {
            lines.append("作者：\(escape(author))")
            lines.append("")
        }
        lines.append("共 \(sorted.count) 条")
        var currentChapter: Int?
        for note in sorted {
            if note.chapterIndex != currentChapter {
                currentChapter = note.chapterIndex
                lines.append("")
                lines.append("## \(escape(note.chapterTitle))")
            }
            lines.append("")
            for excerptLine in note.excerpt
                .components(separatedBy: "\n") {
                lines.append("> \(excerptLine)")
            }
            let noteText = note.note.trimmingCharacters(
                in: .whitespacesAndNewlines)
            if !noteText.isEmpty {
                lines.append("")
                // 笔记行首 # 转义防冒充标题破坏结构（D-54）
                lines.append(noteText.components(separatedBy: "\n")
                    .map { $0.hasPrefix("#") ? "\\" + $0 : $0 }
                    .joined(separator: "\n"))
            }
            lines.append("")
            // 收藏标记（D-54）：纯收藏不写颜色（无颜色
            // 区分），收藏+划线两者都写
            var tags: [String] = []
            if note.isFavorite { tags.append("收藏") }
            if note.hasHighlight {
                tags.append("划线颜色：\(note.color.rawValue)")
            }
            lines.append("- " + tags.joined(separator: " · ")
                + (tags.isEmpty ? "" : " · ")
                + note.updatedAt.formatted(
                    date: .abbreviated, time: .shortened))
        }
        lines.append("")
        return lines.joined(separator: "\n")
    }

    /// 文件名：书名-笔记.md。非法字符/控制字符（含
    /// 换行）替换下划线、去首尾点与空白防隐藏文件、
    /// 书名部分截 60 字防超长文件名导出失败（D-54
    /// 审计：旧实现长书名/带换行书名会导出失败）
    static func fileName(bookTitle: String) -> String {
        var illegal = CharacterSet(charactersIn: "/\\:*?\"<>|")
        illegal.formUnion(.controlCharacters)
        let cleaned = bookTitle.components(separatedBy: illegal)
            .joined(separator: "_")
            .trimmingCharacters(in: CharacterSet(
                charactersIn: " ."))
        let capped = String(cleaned.prefix(60))
            .trimmingCharacters(in: CharacterSet(
                charactersIn: " ."))
        return "\(capped.isEmpty ? "未命名" : capped)-笔记.md"
    }

    private static func escape(_ text: String) -> String {
        // 标题单行化：换行/控制字符折成空格防破坏结构
        let singleLine = text.components(
            separatedBy: .controlCharacters)
            .joined(separator: " ")
        return singleLine.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "#", with: "\\#")
            .replacingOccurrences(of: "*", with: "\\*")
            .replacingOccurrences(of: "_", with: "\\_")
            .replacingOccurrences(of: "[", with: "\\[")
            .replacingOccurrences(of: "]", with: "\\]")
            .replacingOccurrences(of: "`", with: "\\`")
    }
}

/// 章节预加载策略（纯逻辑）：接近章末预加载下一章、
/// 接近章首预加载上一章；缓存只留当前章与相邻章（至多
/// 3 章计划），切远/切书/删书即释放。不预合成音频——
/// 那是已有提前缓存（PreCachePlanner）的事。
enum ChapterPreloadPolicy {
    /// 阅读锚点距章末段数阈值
    static let nearEndParagraphs = 4
    /// 朗读句进度阈值（句下标/总句数）
    static let nearEndSentenceFraction = 0.8

    static func shouldPreloadNext(anchorParagraph: Int,
                                  paragraphCount: Int,
                                  sentenceIndex: Int = -1,
                                  sentenceCount: Int = 0) -> Bool {
        if paragraphCount > 0,
           anchorParagraph >= paragraphCount - nearEndParagraphs {
            return true
        }
        if sentenceCount > 0, sentenceIndex >= 0,
           Double(sentenceIndex + 1) / Double(sentenceCount)
               >= nearEndSentenceFraction {
            return true
        }
        return false
    }

    static func shouldPreloadPrevious(anchorParagraph: Int) -> Bool {
        anchorParagraph <= 2
    }

    /// 允许保留的章下标集合：当前章 + 相邻章，有界。
    static func retainedIndices(current: Int,
                                chapterCount: Int) -> Set<Int> {
        Set([current - 1, current, current + 1]
            .filter { $0 >= 0 && $0 < chapterCount })
    }

    /// 把计划缓存裁到保留集合，返回裁后字典。
    static func trimming(_ plans: [Int: ChapterSentencePlan],
                         current: Int, chapterCount: Int)
        -> [Int: ChapterSentencePlan] {
        let keep = retainedIndices(current: current,
                                   chapterCount: chapterCount)
        return plans.filter { keep.contains($0.key) }
    }
}


// MARK: - 第十六波：倍速快捷档 / 章节字数与预计时长（D-55）

/// 听书倍速快捷档：rate 为百分比偏移（0=1.0x），
/// 与语速滑杆同一字段，一键设值不另存状态。
enum SpeechRatePreset {
    static let all: [(label: String, rate: Double)] = [
        ("0.8x", -20), ("1.0x", 0), ("1.25x", 25),
        ("1.5x", 50), ("2.0x", 100),
    ]
    /// 当前 rate 是否正落在某档（滑杆微调后无档高亮）
    static func isSelected(rate: Double, preset: Double) -> Bool {
        abs(rate - preset) < 0.5
    }
}

/// 章节字数与预计阅读时长：速度取本书记载的
/// 已读字数/阅读秒数推算（样本太少不用），夹在
/// 200–800 字/分；无样本按 400 字/分，文案标预计。
enum ChapterReadingEstimate {
    static let defaultCharsPerMinute: Double = 400

    static func charsPerMinute(readCharacters: Int,
                               readingSeconds: Double) -> Double {
        guard readingSeconds >= 300, readCharacters >= 2000
        else { return defaultCharsPerMinute }
        let speed = Double(readCharacters) / readingSeconds * 60
        return min(max(speed, 200), 800)
    }

    /// 预计分钟（向上取整，至少 1；空章 0）
    static func minutes(characters: Int,
                        charsPerMinute: Double) -> Int {
        guard characters > 0, charsPerMinute > 0 else { return 0 }
        return max(1, Int((Double(characters)
                            / charsPerMinute).rounded(.up)))
    }

    static func text(characters: Int, readCharacters: Int,
                     readingSeconds: Double) -> String {
        let mins = minutes(
            characters: characters,
            charsPerMinute: charsPerMinute(
                readCharacters: readCharacters,
                readingSeconds: readingSeconds))
        return mins > 0
            ? "本章 \(characters) 字 · 预计约 \(mins) 分钟"
            : "本章 \(characters) 字"
    }
}


/// 选字浮动工具条定位（D-119，纯逻辑可单测）：选区
/// 下方放得下放下方，否则放上方；横向夹在屏内边距内。
enum SelectionToolbarPolicy {
    static let toolbarHeight: Double = 104
    static let margin: Double = 8
    /// 返回工具条中心点（窗口坐标）
    static func center(selectionRect: CGRect, screen: CGSize,
                       toolbarWidth: Double) -> CGPoint {
        let halfW = toolbarWidth / 2
        let x = min(max(selectionRect.midX, margin + halfW),
                    max(screen.width - margin - halfW, margin + halfW))
        let below = selectionRect.maxY + margin + toolbarHeight / 2
        let y = below + toolbarHeight / 2 <= screen.height - margin
            ? below
            : max(selectionRect.minY - margin - toolbarHeight / 2,
                  margin + toolbarHeight / 2)
        return CGPoint(x: x, y: y)
    }
    /// 点外取消捕获洞（D-153）：选区矩形外扩拖柄
    /// 余量后夹屏内，洞内触摸放行正文（拖柄调选区
    /// 不被捕获层挡）；选区矩形不可得（零）时无洞，
    /// 全屏捕获点外取消
    static let handleAllowance: Double = 28
    static func captureHole(selectionRect: CGRect,
                            screen: CGSize) -> CGRect {
        guard selectionRect.width > 0,
              selectionRect.height > 0 else { return .zero }
        let expanded = selectionRect.insetBy(
            dx: -handleAllowance, dy: -handleAllowance)
        return expanded.intersection(
            CGRect(origin: .zero, size: screen))
    }
    /// 捕获条（D-153）：全屏减捕获洞的上/下/左/右
    /// 四条，点按/拖动落在条上只取消选区工具条，
    /// 不翻页不触发正文；洞占满全屏时无条
    static func captureStrips(hole: CGRect,
                              screen: CGSize) -> [CGRect] {
        let full = CGRect(origin: .zero, size: screen)
        guard hole.width > 0, hole.height > 0 else {
            return [full]
        }
        let clamped = hole.intersection(full)
        guard clamped.width > 0, clamped.height > 0 else {
            return [full]
        }
        var strips: [CGRect] = []
        if clamped.minY > 0 {
            strips.append(CGRect(
                x: 0, y: 0, width: screen.width,
                height: clamped.minY))
        }
        if clamped.maxY < screen.height {
            strips.append(CGRect(
                x: 0, y: clamped.maxY, width: screen.width,
                height: screen.height - clamped.maxY))
        }
        if clamped.minX > 0 {
            strips.append(CGRect(
                x: 0, y: clamped.minY, width: clamped.minX,
                height: clamped.height))
        }
        if clamped.maxX < screen.width {
            strips.append(CGRect(
                x: clamped.maxX, y: clamped.minY,
                width: screen.width - clamped.maxX,
                height: clamped.height))
        }
        return strips
    }
    /// 选中串在段内的渲染范围：找不到（替换/简繁后）回退整段
    static func styleRange(selectedText: String?, in paragraph: String)
        -> NSRange {
        let full = NSRange(location: 0,
                           length: (paragraph as NSString).length)
        guard let selectedText, !selectedText.isEmpty else { return full }
        let range = (paragraph as NSString).range(of: selectedText)
        return range.location == NSNotFound ? full : range
    }
}
