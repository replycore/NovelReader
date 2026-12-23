import XCTest
@testable import NovelReader

/// D-82：朗读进行中首页悬浮球。
final class Wave46HomeBallTests: XCTestCase {
    func testVisibleOnlyWhileActiveWithBook() {
        let id = UUID()
        XCTAssertTrue(HomeListeningBallPolicy.visible(
            isActive: true, isPreview: false, bookID: id))
        // 停止/未朗读不显示
        XCTAssertFalse(HomeListeningBallPolicy.visible(
            isActive: false, isPreview: false, bookID: id))
        // 试听不显示
        XCTAssertFalse(HomeListeningBallPolicy.visible(
            isActive: true, isPreview: true, bookID: id))
        // 无书身份不显示
        XCTAssertFalse(HomeListeningBallPolicy.visible(
            isActive: true, isPreview: false, bookID: nil))
    }

    func testResumeEntryUsesLiveIdentityAndSameChapterAnchor() {
        let id = UUID()
        let history = [ListeningHistoryEntry(
            bookID: id, bookTitle: "书", chapterIndex: 3,
            chapterTitle: "旧章", sentenceIndex: 1,
            paragraphIndex: 7, sentenceExcerpt: "摘录")]
        let entry = HomeListeningBallPolicy.resumeEntry(
            bookID: id, bookTitle: "书", chapterIndex: 3,
            chapterTitle: "第三章", sentenceIndex: 42,
            history: history)
        XCTAssertEqual(entry.chapterIndex, 3)
        XCTAssertEqual(entry.sentenceIndex, 42)
        XCTAssertEqual(entry.paragraphIndex, 7)
        // 跨章旧锚点不用
        let other = HomeListeningBallPolicy.resumeEntry(
            bookID: id, bookTitle: "书", chapterIndex: 4,
            chapterTitle: "第四章", sentenceIndex: -1,
            history: history)
        XCTAssertNil(other.paragraphIndex)
        XCTAssertEqual(other.sentenceIndex, 0)
    }
}
