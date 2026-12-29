import XCTest
@testable import NovelReader

/// D-135 目录页章节标题搜索 + 分卷分组：标题命中/
/// 简繁变体/多关键词/章号/双认/高亮/卷分组跨卷搜
final class Wave94ChapterTitleSearchTests: XCTestCase {
    private func chapters() -> [Chapter] {
        [
            Chapter(index: 0, title: "第一章 小镇", paragraphs: []),
            Chapter(index: 1, title: "第二章 启程", paragraphs: []),
            Chapter(index: 2, title: "被保护者", paragraphs: []),
            Chapter(index: 3, title: "Chapter 4 Return", paragraphs: []),
        ]
    }

    func testEmptyQueryReturnsAll() {
        XCTAssertEqual(ChapterTitleSearch.filter(
            chapters: chapters(), displayTitles: [],
            query: "  ").count, 4)
        XCTAssertFalse(ChapterTitleSearch.isActive(" "))
        XCTAssertTrue(ChapterTitleSearch.isActive("小镇"))
    }

    func testTitleSubstringAndCaseInsensitive() {
        let hits = ChapterTitleSearch.filter(
            chapters: chapters(), displayTitles: [], query: "保护")
        XCTAssertEqual(hits.map(\.index), [2])
        let english = ChapterTitleSearch.filter(
            chapters: chapters(), displayTitles: [], query: "return")
        XCTAssertEqual(english.map(\.index), [3])
    }

    func testSimplifiedTraditionalVariants() {
        // 原文简体输繁体、原文繁体输简体都认（D-52 口径）
        XCTAssertEqual(ChapterTitleSearch.filter(
            chapters: chapters(), displayTitles: [],
            query: "保護").map(\.index), [2])
        let traditional = [Chapter(index: 0, title: "第一章 鎮上",
                                   paragraphs: [])]
        XCTAssertEqual(ChapterTitleSearch.filter(
            chapters: traditional, displayTitles: [],
            query: "镇上").map(\.index), [0])
    }

    func testMultipleKeywordsAllMustMatch() {
        XCTAssertEqual(ChapterTitleSearch.filter(
            chapters: chapters(), displayTitles: [],
            query: "章 小镇").map(\.index), [0])
        XCTAssertTrue(ChapterTitleSearch.filter(
            chapters: chapters(), displayTitles: [],
            query: "章 保护").isEmpty)
    }

    func testChapterNumberMatchesOrdinal() {
        // 标题没写章号（被保护者是第 3 章）也能按号找
        XCTAssertEqual(ChapterTitleSearch.filter(
            chapters: chapters(), displayTitles: [],
            query: "3").map(\.index), [2])
        XCTAssertEqual(ChapterTitleSearch.filter(
            chapters: chapters(), displayTitles: [],
            query: "3 保护").map(\.index), [2])
    }

    func testRawAndDisplayTitlesBothSearchable() {
        // 正文替换改名后：显示名、原始名都能搜到
        let display = ["第一章 村庄", "第二章 启程",
                       "被保护者", "Chapter 4 Return"]
        XCTAssertEqual(ChapterTitleSearch.filter(
            chapters: chapters(), displayTitles: display,
            query: "村庄").map(\.index), [0])
        XCTAssertEqual(ChapterTitleSearch.filter(
            chapters: chapters(), displayTitles: display,
            query: "小镇").map(\.index), [0])
        // 显示标题不等长不错位套用，只按原始标题
        XCTAssertTrue(ChapterTitleSearch.filter(
            chapters: chapters(), displayTitles: ["村庄"],
            query: "村庄").isEmpty)
    }

    func testMatchRangesHighlight() {
        let ranges = ChapterTitleSearch.matchRanges(
            in: "第一章 小镇小镇", query: "小镇")
        XCTAssertEqual(ranges.map(\.offset), [4, 6])
        XCTAssertEqual(ranges.map(\.length), [2, 2])
        // 简繁变体命中同一位置只出一份高亮（合并重叠）
        let variant = ChapterTitleSearch.matchRanges(
            in: "被保护者", query: "保護")
        XCTAssertEqual(variant.count, 1)
        XCTAssertEqual(variant.first?.offset, 1)
        XCTAssertEqual(variant.first?.length, 2)
        XCTAssertTrue(ChapterTitleSearch.matchRanges(
            in: "第一章", query: " ").isEmpty)
    }

    private func volumeChapters() -> [Chapter] {
        [
            Chapter(index: 0, title: "楔子", paragraphs: []),
            Chapter(index: 1, title: "第一卷 风起 · 第一章 小镇",
                    paragraphs: []),
            Chapter(index: 2, title: "第一卷 风起 · 第二章 启程",
                    paragraphs: []),
            Chapter(index: 3, title: "第二卷 · 第三章 被保护者",
                    paragraphs: []),
            Chapter(index: 4, title: "第二卷 · 第四章 归途",
                    paragraphs: []),
        ]
    }

    func testVolumeGroupingMarkedPrefixes() {
        let groups = ChapterVolumeGrouping.groups(
            chapters: volumeChapters())
        XCTAssertEqual(groups.count, 3)
        XCTAssertNil(groups[0].title)
        XCTAssertEqual(groups[0].chapters.map(\.index), [0])
        XCTAssertEqual(groups[1].title, "第一卷 风起")
        XCTAssertEqual(groups[1].chapters.map(\.index), [1, 2])
        XCTAssertEqual(groups[2].title, "第二卷")
        XCTAssertTrue(groups[2].contains(chapterIndex: 4))
        XCTAssertFalse(groups[1].contains(chapterIndex: 4))
        // 组内行只留章名
        XCTAssertEqual(ChapterVolumeGrouping.ownTitle(
            "第一卷 风起 · 第一章 小镇", volume: "第一卷 风起"),
            "第一章 小镇")
        XCTAssertEqual(ChapterVolumeGrouping.ownTitle(
            "楔子", volume: nil), "楔子")
    }

    func testVolumeGroupingUnmarkedNeedsThree() {
        // 纯副题卷名同前缀连续 ≥3 章成卷；2 章不成卷
        // 并回无标题组（不把作者·标题误判成分卷）
        let three = (0..<3).map {
            Chapter(index: $0, title: "风起云涌 · 第\($0 + 1)章",
                    paragraphs: [])
        }
        XCTAssertEqual(ChapterVolumeGrouping.groups(
            chapters: three).first?.title, "风起云涌")
        let two = Array(three.prefix(2))
        let groups = ChapterVolumeGrouping.groups(chapters: two)
        XCTAssertEqual(groups.count, 1)
        XCTAssertNil(groups[0].title)
        XCTAssertEqual(groups[0].chapters.count, 2)
    }

    func testNoVolumeSingleFlatGroup() {
        let groups = ChapterVolumeGrouping.groups(
            chapters: chapters())
        XCTAssertEqual(groups.count, 1)
        XCTAssertNil(groups[0].title)
        XCTAssertEqual(groups[0].chapters.count, 4)
    }

    func testSearchAcrossVolumesKeepsHeaders() {
        let all = volumeChapters()
        let groups = ChapterVolumeGrouping.groups(chapters: all)
        // 跨卷命中：两卷各出一章，卷头保留
        let hits = ChapterVolumeGrouping.filteredGroups(
            groups: groups, chapters: all,
            displayTitles: [], query: "章")
        XCTAssertEqual(hits.map(\.title),
                       ["第一卷 风起", "第二卷"])
        XCTAssertEqual(hits.map { $0.chapters.count }, [2, 2])
        // 按卷名搜整卷
        let byVolume = ChapterVolumeGrouping.filteredGroups(
            groups: groups, chapters: all,
            displayTitles: [], query: "第二卷")
        XCTAssertEqual(byVolume.count, 1)
        XCTAssertEqual(byVolume[0].chapters.map(\.index), [3, 4])
        // 无命中空组全丢
        XCTAssertTrue(ChapterVolumeGrouping.filteredGroups(
            groups: groups, chapters: all,
            displayTitles: [], query: "不存在").isEmpty)
    }
}
