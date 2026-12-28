import XCTest
@testable import NovelReader

/// D-132 章节目录人工修正：修正层段引用、改名/
/// 拆分/合并、校验失效、进度/书签等位置按原始段
/// 身份映射、下载记录映射、听书句下标保守口径。
final class Wave91ChapterOverrideTests: XCTestCase {

    private func base() -> [Chapter] {
        [
            Chapter(index: 0, title: "第一章 起",
                    paragraphs: ["a1", "a2", "a3"]),
            Chapter(index: 1, title: "第二章 承",
                    paragraphs: ["b1", "b2"]),
            Chapter(index: 2, title: "第三章 转",
                    paragraphs: ["c1", "c2", "c3", "c4"]),
        ]
    }

    func testIdentityApplyingEqualsBase() {
        let chapters = base()
        let applied = ChapterOverride.identity(base: chapters)
            .applying(to: chapters)
        XCTAssertEqual(applied?.map(\.title),
                       chapters.map(\.title))
        XCTAssertEqual(applied?.map(\.paragraphs),
                       chapters.map(\.paragraphs))
        XCTAssertEqual(applied?.map(\.index), [0, 1, 2])
    }

    func testRenameAndCodableRoundtrip() throws {
        let chapters = base()
        let renamed = ChapterOverride.identity(base: chapters)
            .renamed(chapter: 1, title: "  第二章 改名  ")
        XCTAssertEqual(renamed?.entries[1].title, "第二章 改名")
        XCTAssertNil(ChapterOverride.identity(base: chapters)
            .renamed(chapter: 1, title: "   "))
        XCTAssertNil(ChapterOverride.identity(base: chapters)
            .renamed(chapter: 9, title: "x"))
        let data = try JSONEncoder().encode(renamed)
        let decoded = try JSONDecoder().decode(
            ChapterOverride.self, from: data)
        XCTAssertEqual(decoded, renamed)
        XCTAssertTrue(decoded.isValid(for: chapters))
    }

    func testMergeConcatenatesAndRemapsPositions() {
        let chapters = base()
        let identity = ChapterOverride.identity(base: chapters)
        let merged = identity.mergedWithNext(chapter: 0)!
        let applied = merged.applying(to: chapters)!
        XCTAssertEqual(applied.count, 2)
        XCTAssertEqual(applied[0].title, "第一章 起")
        XCTAssertEqual(applied[0].paragraphs,
                       ["a1", "a2", "a3", "b1", "b2"])
        XCTAssertEqual(applied[1].index, 1)
        // 原第二章第 2 段（书签/进度）跟随到合并章第 5 段
        let mapped = ChapterOverride.remap(
            chapter: 1, paragraph: 1,
            from: identity, to: merged)
        XCTAssertEqual(mapped?.chapter, 0)
        XCTAssertEqual(mapped?.paragraph, 4)
        // 第三章只移下标、段不变
        let shifted = ChapterOverride.remap(
            chapter: 2, paragraph: 3,
            from: identity, to: merged)
        XCTAssertEqual(shifted?.chapter, 1)
        XCTAssertEqual(shifted?.paragraph, 3)
        // 末章无下一章可合并
        XCTAssertNil(identity.mergedWithNext(chapter: 2))
        // 恢复自动分章：合并坐标映射回原始坐标
        let restored = ChapterOverride.remap(
            chapter: 0, paragraph: 4,
            from: merged, to: identity)
        XCTAssertEqual(restored?.chapter, 1)
        XCTAssertEqual(restored?.paragraph, 1)
    }

    func testSplitAtParagraphAndRemapsPositions() {
        let chapters = base()
        let identity = ChapterOverride.identity(base: chapters)
        // 默认新章名
        let split = identity.split(
            chapter: 2, atParagraph: 2, newTitle: "")!
        let applied = split.applying(to: chapters)!
        XCTAssertEqual(applied.count, 4)
        XCTAssertEqual(applied[2].paragraphs, ["c1", "c2"])
        XCTAssertEqual(applied[3].title, "第三章 转（续）")
        XCTAssertEqual(applied[3].paragraphs, ["c3", "c4"])
        // 拆分点后段落跟随到新章，点前留在原章
        let after = ChapterOverride.remap(
            chapter: 2, paragraph: 3,
            from: identity, to: split)
        XCTAssertEqual(after?.chapter, 3)
        XCTAssertEqual(after?.paragraph, 1)
        let before = ChapterOverride.remap(
            chapter: 2, paragraph: 1,
            from: identity, to: split)
        XCTAssertEqual(before?.chapter, 2)
        XCTAssertEqual(before?.paragraph, 1)
        // 显式新章名；非法拆分点拒绝
        XCTAssertEqual(identity.split(
            chapter: 0, atParagraph: 1,
            newTitle: "新章")?.entries[1].title, "新章")
        XCTAssertNil(identity.split(
            chapter: 0, atParagraph: 0, newTitle: ""))
        XCTAssertNil(identity.split(
            chapter: 0, atParagraph: 3, newTitle: ""))
    }

    func testSplitMergedChapterAtSegmentBoundary() {
        let chapters = base()
        let identity = ChapterOverride.identity(base: chapters)
        // 合并后在原章界拆回、新章名填原名 = 原始形态
        // （Store 据此删修正文件回自动分章）
        let roundtrip = identity.mergedWithNext(chapter: 0)!
            .split(chapter: 0, atParagraph: 3,
                   newTitle: "第二章 承")!
        XCTAssertEqual(roundtrip.entries, identity.entries)
        // 合并章中段拆分跨段引用正确
        let split = identity.mergedWithNext(chapter: 0)!
            .split(chapter: 0, atParagraph: 4, newTitle: "后半")!
        let applied = split.applying(to: chapters)!
        XCTAssertEqual(applied[0].paragraphs,
                       ["a1", "a2", "a3", "b1"])
        XCTAssertEqual(applied[1].paragraphs, ["b2"])
        XCTAssertTrue(split.isValid(for: chapters))
    }

    func testValidationRejectsMismatchAndGaps() {
        let chapters = base()
        let identity = ChapterOverride.identity(base: chapters)
        // 原书结构变了（段数不同）：整份失效
        var changed = chapters
        changed[0].paragraphs.append("a4")
        XCTAssertFalse(identity.isValid(for: changed))
        XCTAssertNil(identity.applying(to: changed))
        // 章名变了同样失效，不硬套错位引用
        changed = chapters
        changed[1].title = "别的标题"
        XCTAssertFalse(identity.isValid(for: changed))
        // 缺段（跳过一段）不合法
        var gap = identity
        gap.entries[0].segments[0].endParagraph = 2
        XCTAssertFalse(gap.isValid(for: chapters))
        // 重叠引用不合法
        var overlap = identity
        overlap.entries[1].segments[0].sourceChapter = 0
        XCTAssertFalse(overlap.isValid(for: chapters))
        // 空标题不合法
        var emptyTitle = identity
        emptyTitle.entries[0].title = "  "
        XCTAssertFalse(emptyTitle.isValid(for: chapters))
    }

    func testInlineImagesFollowSplit() {
        var chapters = base()
        chapters[2].inlineImages = [
            InlineImage(paragraphIndex: 1, fileName: "x.jpg"),
            InlineImage(paragraphIndex: 2, fileName: "y.jpg"),
            InlineImage(paragraphIndex: 4, fileName: "z.jpg"),
        ]
        let split = ChapterOverride.identity(base: chapters)
            .split(chapter: 2, atParagraph: 2, newTitle: "")!
        let applied = split.applying(to: chapters)!
        // 拆分点段前的图归新章且偏移重算，章末图归后半
        XCTAssertEqual(applied[2].inlineImages.map(\.fileName),
                       ["x.jpg"])
        XCTAssertEqual(applied[2].inlineImages[0].paragraphIndex, 1)
        XCTAssertEqual(applied[3].inlineImages.map(\.fileName),
                       ["y.jpg", "z.jpg"])
        XCTAssertEqual(applied[3].inlineImages.map(\.paragraphIndex),
                       [0, 2])
    }

    func testEmptyImageChapterIdentityAndRemap() {
        let chapters = [
            Chapter(index: 0, title: "封面", paragraphs: [],
                    imageNames: ["p1.jpg"]),
            Chapter(index: 1, title: "正文",
                    paragraphs: ["t1", "t2"]),
        ]
        let identity = ChapterOverride.identity(base: chapters)
        XCTAssertTrue(identity.isValid(for: chapters))
        let applied = identity.applying(to: chapters)!
        XCTAssertEqual(applied[0].imageNames, ["p1.jpg"])
        let mapped = ChapterOverride.remap(
            chapter: 0, paragraph: 0,
            from: identity, to: identity)
        XCTAssertEqual(mapped?.chapter, 0)
        XCTAssertEqual(mapped?.paragraph, 0)
    }

    func testDownloadMapping() {
        let chapters = base()
        let identity = ChapterOverride.identity(base: chapters)
        // 改名：全部保留原下标
        let renamed = identity.renamed(
            chapter: 1, title: "新名")!
        XCTAssertEqual(
            ChapterOverride.downloadMapping(
                from: identity, to: renamed),
            [0: 0, 1: 1, 2: 2])
        // 合并前两章：两章记录删除，第三章移下标保留
        let merged = identity.mergedWithNext(chapter: 0)!
        let mergeMapping = ChapterOverride.downloadMapping(
            from: identity, to: merged)
        XCTAssertEqual(mergeMapping[0] ?? -1, nil)
        XCTAssertEqual(mergeMapping[1] ?? -1, nil)
        XCTAssertEqual(mergeMapping[2] ?? -1, 1)
        // 拆分第三章：该章记录删除，前两章保留
        let split = identity.split(
            chapter: 2, atParagraph: 2, newTitle: "")!
        let splitMapping = ChapterOverride.downloadMapping(
            from: identity, to: split)
        XCTAssertEqual(splitMapping[0] ?? -1, 0)
        XCTAssertEqual(splitMapping[2] ?? -1, nil)
    }

    func testListeningSentenceKeptOnlyWhenContentUnchanged() {
        let chapters = base()
        let identity = ChapterOverride.identity(base: chapters)
        let merged = identity.mergedWithNext(chapter: 0)!
        // 被合并章句序已变：不保留（回章首）
        XCTAssertFalse(ChapterOverride.listeningSentenceKept(
            oldChapter: 1, newChapter: 0,
            from: identity, to: merged))
        // 只移下标的章保留句位置
        XCTAssertTrue(ChapterOverride.listeningSentenceKept(
            oldChapter: 2, newChapter: 1,
            from: identity, to: merged))
        // 只改名保留
        let renamed = identity.renamed(
            chapter: 1, title: "新名")!
        XCTAssertTrue(ChapterOverride.listeningSentenceKept(
            oldChapter: 1, newChapter: 1,
            from: identity, to: renamed))
    }

    func testOperationStructuralAndBackupPath() {
        XCTAssertFalse(ChapterEditOperation.rename(
            index: 0, title: "x").isStructural)
        XCTAssertTrue(ChapterEditOperation.mergeWithNext(
            index: 0).isStructural)
        XCTAssertTrue(ChapterEditOperation.restoreOriginal
            .isStructural)
        // 修正文件随书目录进备份，路径过安全检查
        let path = "Books/\(UUID().uuidString)/"
            + ChapterOverride.fileName
        XCTAssertTrue(BackupLogic.isSafeEntryPath(path))
        XCTAssertEqual(ChapterOverrideState.none.hasFile, false)
        XCTAssertTrue(ChapterOverrideState(
            override: nil, hasFile: true).isInvalid)
    }
}
