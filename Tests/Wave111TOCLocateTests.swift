import XCTest
@testable import NovelReader

final class Wave111TOCLocateTests: XCTestCase {
    private func groups() -> [ChapterVolumeGroup] {
        ChapterVolumeGrouping.groups(chapters: [
            Chapter(index: 0, title: "楔子", paragraphs: []),
            Chapter(index: 1, title: "第一卷 · 第一章",
                    paragraphs: []),
            Chapter(index: 2, title: "第一卷 · 第二章",
                    paragraphs: []),
            Chapter(index: 3, title: "第二卷 · 第三章",
                    paragraphs: []),
            Chapter(index: 4, title: "第二卷 · 第四章",
                    paragraphs: []),
        ])
    }

    func testRowIDStableAndDistinct() {
        XCTAssertEqual(TOCLocatePolicy.rowID(chapterIndex: 679),
                       "toc-chapter-679")
        XCTAssertNotEqual(TOCLocatePolicy.rowID(chapterIndex: 1),
                          TOCLocatePolicy.rowID(chapterIndex: 2))
    }

    func testLocateKeepsDefaultExpansion() {
        // 未手动操作过（nil）：默认已展开当前卷，
        // 定位不把展开集钉成手动集
        XCTAssertNil(TOCLocatePolicy
            .expandedGroupIDsForLocate(
                groups: groups(), chapterIndex: 3,
                expanded: nil))
    }

    func testLocateReopensManuallyCollapsedCurrentVolume() {
        let all = groups()
        let firstVolume = all[1]
        let secondVolume = all[2]
        // 用户手动收起当前卷（展开集只有第一卷）：
        // 回当前章先补展开第二卷，第一卷状态不动
        let expanded = TOCLocatePolicy
            .expandedGroupIDsForLocate(
                groups: all, chapterIndex: 4,
                expanded: [firstVolume.id])
        XCTAssertEqual(expanded,
                       [firstVolume.id, secondVolume.id])
        // 当前卷本就展开：原样返回
        XCTAssertEqual(TOCLocatePolicy
            .expandedGroupIDsForLocate(
                groups: all, chapterIndex: 4,
                expanded: [secondVolume.id]),
            [secondVolume.id])
        // 当前章在无卷组：无卷组 id 同口径补入
        XCTAssertEqual(TOCLocatePolicy
            .expandedGroupIDsForLocate(
                groups: all, chapterIndex: 0,
                expanded: []),
            [all[0].id])
        // 当前章不在任何组（数据异常）：原样返回不崩
        XCTAssertEqual(TOCLocatePolicy
            .expandedGroupIDsForLocate(
                groups: all, chapterIndex: 99,
                expanded: [firstVolume.id]),
            [firstVolume.id])
    }

    func testReturnButtonVisibility() {
        // 当前章行划出可视区且不在搜索：浮出
        XCTAssertTrue(TOCLocatePolicy
            .shouldShowReturnButton(
                currentRowVisible: false, searching: false))
        // 当前章行可见：不浮
        XCTAssertFalse(TOCLocatePolicy
            .shouldShowReturnButton(
                currentRowVisible: true, searching: false))
        // 搜索中不浮（过滤列表定位无意义）
        XCTAssertFalse(TOCLocatePolicy
            .shouldShowReturnButton(
                currentRowVisible: false, searching: true))
        XCTAssertFalse(TOCLocatePolicy
            .shouldShowReturnButton(
                currentRowVisible: true, searching: true))
    }
}
