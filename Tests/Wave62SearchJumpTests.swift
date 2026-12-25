import XCTest
@testable import NovelReader

/// D-103 全文搜索点条目定位：同章卷页锚点/跨章 pending
final class Wave62SearchJumpTests: XCTestCase {

    func testSameChapterJumpWritesCurlAnchor() {
        let plan = ReaderJumpPlan.make(
            currentChapter: 3, targetChapter: 3, paragraph: 42)
        XCTAssertEqual(plan.anchorParagraph, 42)
        XCTAssertEqual(plan.curlAnchorPara, 42)
        XCTAssertEqual(plan.curlAnchorChunk, 0)
        XCTAssertNil(plan.pendingAnchor)
        XCTAssertNil(plan.pendingCurlPara)
    }

    func testCrossChapterJumpWritesPendingTrio() {
        let plan = ReaderJumpPlan.make(
            currentChapter: 3, targetChapter: 9, paragraph: 7)
        XCTAssertNil(plan.anchorParagraph)
        XCTAssertNil(plan.curlAnchorPara)
        XCTAssertEqual(plan.pendingAnchor, 7)
        XCTAssertEqual(plan.pendingCurlPara, 7)
        XCTAssertEqual(plan.pendingCurlChunk, 0)
    }

    func testJumpParagraphClampedToChapter() {
        XCTAssertEqual(
            ReadingPositionPolicy.clampedParagraph(
                saved: 999, paragraphCount: 10), 9)
        XCTAssertEqual(
            ReadingPositionPolicy.clampedParagraph(
                saved: -1, paragraphCount: 10), 0)
        XCTAssertEqual(
            ReadingPositionPolicy.clampedParagraph(
                saved: 5, paragraphCount: 0), 0)
    }
}
