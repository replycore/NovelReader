import XCTest
@testable import NovelReader

/// D-89：首页跨书全文搜索——累加器分组/双上限、
/// 与书内 BookSearch 组合逐本扫描、跳转目标。
final class Wave53LibrarySearchTests: XCTestCase {

    private func hit(_ chapter: Int, _ paragraph: Int) -> BookSearchHit {
        BookSearchHit(chapterIndex: chapter, chapterTitle: "第\(chapter)章",
                      paragraphIndex: paragraph, excerpt: "摘录",
                      matchOffsetInExcerpt: 0, matchLength: 2)
    }

    func testAccumulatorGroupsInBookOrderSkipsEmpty() {
        var acc = LibrarySearchAccumulator()
        let a = UUID(), b = UUID(), c = UUID()
        XCTAssertTrue(acc.add(bookID: a, bookTitle: "甲",
                              hits: [hit(0, 0), hit(1, 2)]))
        XCTAssertTrue(acc.add(bookID: b, bookTitle: "乙", hits: []))
        XCTAssertTrue(acc.add(bookID: c, bookTitle: "丙",
                              hits: [hit(3, 1)]))
        XCTAssertEqual(acc.groups.map(\.bookTitle), ["甲", "丙"])
        XCTAssertEqual(acc.totalHits, 3)
        XCTAssertFalse(acc.reachedLimit)
    }

    func testPerBookAndTotalLimits() {
        var acc = LibrarySearchAccumulator()
        let many = (0..<80).map { hit(0, $0) }
        XCTAssertTrue(acc.add(bookID: UUID(), bookTitle: "甲",
                              hits: many))
        XCTAssertEqual(acc.groups[0].hits.count,
                       LibrarySearchAccumulator.perBookLimit)
        XCTAssertEqual(acc.nextBookLimit,
                       LibrarySearchAccumulator.perBookLimit)
        // 喂满总量：第 6 本后达 300 上限，add 返回 false 停扫
        var keepGoing = true
        for index in 0..<10 where keepGoing {
            keepGoing = acc.add(bookID: UUID(),
                                bookTitle: "书\(index)", hits: many)
        }
        XCTAssertEqual(acc.totalHits,
                       LibrarySearchAccumulator.totalLimit)
        XCTAssertTrue(acc.reachedLimit)
        XCTAssertEqual(acc.nextBookLimit, 0)
    }

    func testCrossBookSearchFindsInEachBook() {
        let books: [(UUID, String, [Chapter])] = [
            (UUID(), "甲", [Chapter(index: 0, title: "一",
                                   paragraphs: ["青山试炼开始", "无关"])]),
            (UUID(), "乙", [Chapter(index: 0, title: "一",
                                   paragraphs: ["没有命中"]),
                            Chapter(index: 1, title: "二",
                                    paragraphs: ["再上青山"])]),
        ]
        var acc = LibrarySearchAccumulator()
        for (id, title, chapters) in books {
            let hits = BookSearch.search(
                chapters: chapters, query: "青山",
                limit: acc.nextBookLimit)
            XCTAssertTrue(acc.add(bookID: id, bookTitle: title,
                                  hits: hits))
        }
        XCTAssertEqual(acc.groups.count, 2)
        XCTAssertEqual(acc.groups[0].hits.first?.paragraphIndex, 0)
        XCTAssertEqual(acc.groups[1].hits.first?.chapterIndex, 1)
    }

    func testSearchJumpTargetCarriesQuery() {
        let jump = SearchJumpTarget(chapterIndex: 5, paragraphIndex: 9,
                                    query: "青山")
        XCTAssertEqual(jump.chapterIndex, 5)
        XCTAssertEqual(jump.paragraphIndex, 9)
        XCTAssertEqual(BookSearch.queryVariants(jump.query).first, "青山")
    }
}
