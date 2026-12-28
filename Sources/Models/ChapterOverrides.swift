import Foundation

// MARK: - 章节目录人工修正（D-132，审计 P2-8）
//
// TXT 自动分章识别错时，用户在目录页改名/拆分/合并。
// 实现选修正层（override）而非改 chapters.json：
// - 原始解析缓存不动，恢复自动分章 = 删修正文件，
//   不必重解析、也不会丢原始分章；
// - 修正只存「标题 + 原始章段引用」，不复制正文，
//   文件小、随书目录进备份（Books/<id>/ 整目录导出）；
// - 每段正文身份 = (原始章, 原始段)，修正前后靠它
//   精确映射进度/书签/笔记/听书段位置，不靠下标猜。
// 代价：原书被替换/重解析后原始章结构变化时修正可能
// 对不上——存原始章名+段数校验，不符整份修正失效、
// 回自动分章显示（文件保留，目录页明示可删除），
// 绝不按错位段引用硬套出串章正文。

/// 一段原始正文引用：原始章 sourceChapter 的
/// [startParagraph, endParagraph) 段。空原始章
/// （无段落，如图片章）为 [0, 0)。
struct ChapterSegment: Codable, Equatable, Hashable {
    var sourceChapter: Int
    var startParagraph: Int
    var endParagraph: Int

    var paragraphCount: Int { max(endParagraph - startParagraph, 0) }
}

/// 修正后的一章：标题 + 一至多段原始正文（合并多段、
/// 拆分后为原始章的一截）。
struct ChapterOverrideEntry: Codable, Equatable {
    var title: String
    var segments: [ChapterSegment]

    var paragraphCount: Int {
        segments.reduce(0) { $0 + $1.paragraphCount }
    }
}

/// 一本书的全部章节修正。entries 的段引用按顺序恰好
/// 覆盖全部原始章每一段一次（校验见 isValid）。
struct ChapterOverride: Codable, Equatable {
    var version: Int = 1
    /// 校验锚：修正时原始章名与各章段数。重解析后
    /// 任一不符即整份失效（见文件头）。
    var baseTitles: [String]
    var baseParagraphCounts: [Int]
    var entries: [ChapterOverrideEntry]

    /// 修正文件：Books/<id>/ 下，与 chapters.json 并列，
    /// 随书目录进备份；旧备份恢复覆盖本书时它不在
    /// 备份内，按孤儿文件清理（与备份口径一致：
    /// 同书以备份为准）。
    static let fileName = "chapter-overrides.json"

    /// 无修正的等价形态：每原始章整章一章、原标题。
    /// 映射与操作都以它为起点，nil 修正与它等价。
    static func identity(base: [Chapter]) -> ChapterOverride {
        ChapterOverride(
            baseTitles: base.map(\.title),
            baseParagraphCounts: base.map { $0.paragraphs.count },
            entries: base.enumerated().map { index, chapter in
                ChapterOverrideEntry(
                    title: chapter.title,
                    segments: [ChapterSegment(
                        sourceChapter: index,
                        startParagraph: 0,
                        endParagraph: chapter.paragraphs.count)])
            })
    }

    /// 与原始章是否对得上：校验锚一致，且段引用按序
    /// 无缝覆盖全部原始段（无缺段、无重叠、无越界、
    /// 无空段引用冒充正文）。对不上整份不用。
    func isValid(for base: [Chapter]) -> Bool {
        guard version == 1,
              baseTitles == base.map(\.title),
              baseParagraphCounts
                == base.map({ $0.paragraphs.count }),
              !entries.isEmpty || base.isEmpty
        else { return false }
        var source = 0
        var paragraph = 0
        for entry in entries {
            guard !entry.title.trimmingCharacters(
                    in: .whitespacesAndNewlines).isEmpty,
                  !entry.segments.isEmpty
            else { return false }
            for segment in entry.segments {
                guard source < base.count,
                      segment.sourceChapter == source,
                      segment.startParagraph == paragraph,
                      segment.endParagraph >= segment.startParagraph,
                      segment.endParagraph
                        <= base[source].paragraphs.count,
                      // 空引用只许代表空原始章本身，
                      // 否则覆盖游标不前进、可藏缺段
                      segment.paragraphCount > 0
                        || base[source].paragraphs.isEmpty
                else { return false }
                if segment.endParagraph
                    == base[source].paragraphs.count {
                    source += 1
                    paragraph = 0
                } else {
                    paragraph = segment.endParagraph
                }
            }
        }
        return source == base.count
    }

    /// 套到原始章上得修正后章节（下标重排）；不合法
    /// 返回 nil，调用方回自动分章。内嵌图按段归属
    /// 跟随（图在段 p 之前显示，拆分点 p 的图归新章；
    /// 章末图归含章末的那一截）；页面图（imageNames）
    /// 只在整章引用时跟随——拆分/合并图片章在
    /// Store 层拦截，不会出现半章页面图。
    func applying(to base: [Chapter]) -> [Chapter]? {
        guard isValid(for: base) else { return nil }
        return entries.enumerated().map { index, entry in
            var paragraphs: [String] = []
            var imageNames: [String] = []
            var inlineImages: [InlineImage] = []
            for segment in entry.segments {
                let source = base[segment.sourceChapter]
                let offset = paragraphs.count
                paragraphs.append(contentsOf: source.paragraphs[
                    segment.startParagraph..<segment.endParagraph])
                if segment.startParagraph == 0,
                   segment.endParagraph == source.paragraphs.count {
                    imageNames.append(contentsOf: source.imageNames)
                }
                for image in source.inlineImages {
                    let p = image.paragraphIndex
                    let inSegment = p >= segment.startParagraph
                        && (p < segment.endParagraph
                            || (p >= source.paragraphs.count
                                && segment.endParagraph
                                    == source.paragraphs.count))
                    if inSegment {
                        inlineImages.append(InlineImage(
                            paragraphIndex: offset
                                + min(p, segment.endParagraph)
                                - segment.startParagraph,
                            fileName: image.fileName))
                    }
                }
            }
            return Chapter(index: index, title: entry.title,
                           paragraphs: paragraphs,
                           imageNames: imageNames,
                           inlineImages: inlineImages)
        }
    }

    // MARK: 操作（在当前修正形态上，失败返回 nil）

    func renamed(chapter: Int, title: String) -> ChapterOverride? {
        let trimmed = title.trimmingCharacters(
            in: .whitespacesAndNewlines)
        guard entries.indices.contains(chapter),
              !trimmed.isEmpty else { return nil }
        var copy = self
        copy.entries[chapter].title = String(trimmed.prefix(200))
        return copy
    }

    /// 与下一章合并：段引用拼接，标题保留本章
    /// （下一章标题从目录消失、正文全保留；原始
    /// 分章未动，撤销/恢复可找回）。
    func mergedWithNext(chapter: Int) -> ChapterOverride? {
        guard entries.indices.contains(chapter),
              entries.indices.contains(chapter + 1)
        else { return nil }
        var copy = self
        copy.entries[chapter].segments
            += copy.entries[chapter + 1].segments
        copy.entries.remove(at: chapter + 1)
        return copy
    }

    /// 在本章第 atParagraph 段之前拆成两章：前半保留
    /// 原标题，后半用 newTitle（空则「原标题（续）」）。
    /// atParagraph 须在 1..<本章段数，两半都非空。
    func split(chapter: Int, atParagraph: Int,
               newTitle: String) -> ChapterOverride? {
        guard entries.indices.contains(chapter) else { return nil }
        let entry = entries[chapter]
        guard atParagraph >= 1,
              atParagraph < entry.paragraphCount
        else { return nil }
        var first: [ChapterSegment] = []
        var second: [ChapterSegment] = []
        var remaining = atParagraph
        for segment in entry.segments {
            if remaining <= 0 {
                second.append(segment)
            } else if segment.paragraphCount <= remaining {
                first.append(segment)
                remaining -= segment.paragraphCount
            } else {
                let cut = segment.startParagraph + remaining
                first.append(ChapterSegment(
                    sourceChapter: segment.sourceChapter,
                    startParagraph: segment.startParagraph,
                    endParagraph: cut))
                second.append(ChapterSegment(
                    sourceChapter: segment.sourceChapter,
                    startParagraph: cut,
                    endParagraph: segment.endParagraph))
                remaining = 0
            }
        }
        guard !first.isEmpty, !second.isEmpty else { return nil }
        let trimmed = newTitle.trimmingCharacters(
            in: .whitespacesAndNewlines)
        var copy = self
        copy.entries[chapter] = ChapterOverrideEntry(
            title: entry.title, segments: first)
        copy.entries.insert(ChapterOverrideEntry(
            title: trimmed.isEmpty
                ? entry.title + "（续）"
                : String(trimmed.prefix(200)),
            segments: second), at: chapter + 1)
        return copy
    }

    // MARK: 位置映射（原始段身份）

    /// 修正坐标 (章, 段) → 原始坐标。段越界夹到
    /// 本章末段；空章落其首段引用处。不合法坐标 nil。
    func sourcePosition(chapter: Int, paragraph: Int)
        -> (chapter: Int, paragraph: Int)? {
        guard entries.indices.contains(chapter) else { return nil }
        let entry = entries[chapter]
        guard let first = entry.segments.first else { return nil }
        if entry.paragraphCount == 0 {
            return (first.sourceChapter, first.startParagraph)
        }
        var remaining = min(max(paragraph, 0),
                            entry.paragraphCount - 1)
        for segment in entry.segments {
            if remaining < segment.paragraphCount {
                return (segment.sourceChapter,
                        segment.startParagraph + remaining)
            }
            remaining -= segment.paragraphCount
        }
        return nil
    }

    /// 原始坐标 → 本修正坐标。原始段为章末之后
    /// （== 段数）夹到该原始章末段；空原始章落
    /// 含它的修正章段偏移处。
    func correctedPosition(sourceChapter: Int,
                           sourceParagraph: Int,
                           baseParagraphCounts: [Int])
        -> (chapter: Int, paragraph: Int)? {
        guard baseParagraphCounts.indices.contains(sourceChapter)
        else { return nil }
        let count = baseParagraphCounts[sourceChapter]
        let target = count == 0 ? 0
            : min(max(sourceParagraph, 0), count - 1)
        for (index, entry) in entries.enumerated() {
            var offset = 0
            for segment in entry.segments {
                if segment.sourceChapter == sourceChapter,
                   target >= segment.startParagraph,
                   target < segment.endParagraph
                    || (count == 0
                        && segment.startParagraph == 0) {
                    return (index, offset
                            + target - segment.startParagraph)
                }
                offset += segment.paragraphCount
            }
        }
        return nil
    }

    /// 修正前后位置映射：旧坐标 → 原始段 → 新坐标。
    /// 进度/书签/笔记/听书段位置都走它，精确跟随。
    static func remap(chapter: Int, paragraph: Int,
                      from old: ChapterOverride,
                      to new: ChapterOverride)
        -> (chapter: Int, paragraph: Int)? {
        guard let source = old.sourcePosition(
                chapter: chapter, paragraph: paragraph)
        else { return nil }
        return new.correctedPosition(
            sourceChapter: source.chapter,
            sourceParagraph: source.paragraph,
            baseParagraphCounts: new.baseParagraphCounts)
    }

    /// 某修正章的段引用（内容身份）：拆分/合并波及
    /// 的章段引用与修正前不等，下载记录/听书句下标
    /// 据此判「内容已变」保守处理，未波及章只移下标。
    func segments(ofChapter chapter: Int) -> [ChapterSegment]? {
        entries.indices.contains(chapter)
            ? entries[chapter].segments : nil
    }

    /// 下载记录下标映射：旧章内容（段引用）在新形态
    /// 里原样存在的移到新下标；被拆/被并/恢复后
    /// 内容变了的映射 nil = 删除该章下载记录
    /// （音频按文本键不会串播，但「已下载」标记
    /// 不能冒充新章整章已下，界面明示需重下）。
    static func downloadMapping(from old: ChapterOverride,
                                to new: ChapterOverride)
        -> [Int: Int?] {
        var mapping: [Int: Int?] = [:]
        for (index, entry) in old.entries.enumerated() {
            // .some 包裹：直赋 nil 会删键而非存「删除」标记
            mapping[index] = .some(new.entries.firstIndex {
                $0.segments == entry.segments
            })
        }
        return mapping
    }

    /// 听书历史句下标是否可保留：所在章内容未变
    /// （含只改名/只移下标）保留；被拆/被并则句序
    /// 已变、无法精确换算（句计划含过滤/韵律），
    /// 保守回该章开头，段位置仍精确跟随，界面明示。
    static func listeningSentenceKept(
        oldChapter: Int, newChapter: Int,
        from old: ChapterOverride,
        to new: ChapterOverride) -> Bool {
        guard let oldSegments = old.segments(ofChapter: oldChapter),
              let newSegments = new.segments(ofChapter: newChapter)
        else { return false }
        return oldSegments == newSegments
    }
}

/// 修正文件状态：无文件 / 有且有效 / 有但与当前
/// 原始章对不上已失效（回自动分章，文件保留待删）。
struct ChapterOverrideState: Equatable {
    var override: ChapterOverride?
    var hasFile: Bool

    static let none = ChapterOverrideState(
        override: nil, hasFile: false)
    var isInvalid: Bool { hasFile && override == nil }
    var hasOverride: Bool { override != nil }
}

/// 目录页章节修正操作（Store 执行，含引用重映射）。
enum ChapterEditOperation: Equatable {
    case rename(index: Int, title: String)
    case mergeWithNext(index: Int)
    case split(index: Int, atParagraph: Int, newTitle: String)
    /// 恢复自动分章：删修正文件，引用按原始段映射回
    case restoreOriginal
    /// 撤销上次修正：回到操作前修正快照（nil=无修正）
    case replace(ChapterOverride?)

    /// 结构变化（拆/并/恢复/撤销）：朗读与下载队列
    /// 坐标会变，执行前停朗读、下载中拦截；改名不算。
    var isStructural: Bool {
        if case .rename = self { return false }
        return true
    }
}
