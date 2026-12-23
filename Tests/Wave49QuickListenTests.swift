import XCTest
@testable import NovelReader

/// D-85：首页快速朗读起点与角标形态。
final class Wave49QuickListenTests: XCTestCase {
    func testStartPointPrefersHistory() {
        let id = UUID()
        let history = [ListeningHistoryEntry(
            bookID: id, bookTitle: "书", chapterIndex: 5,
            chapterTitle: "第五章", sentenceIndex: 12,
            paragraphIndex: 3, sentenceExcerpt: "摘录")]
        let start = QuickListenPolicy.startPoint(
            history: history, bookID: id, currentChapter: 2,
            chapterCount: 100)
        XCTAssertEqual(start.chapter, 5)
        XCTAssertEqual(start.sentence, 12)
    }

    func testStartPointFallsBackToCurrentChapter() {
        let id = UUID()
        // 无历史：当前进度章首
        let start = QuickListenPolicy.startPoint(
            history: [], bookID: id, currentChapter: 7,
            chapterCount: 100)
        XCTAssertEqual(start.chapter, 7)
        XCTAssertEqual(start.sentence, 0)
        // 历史章越界（书变短）：回落进度章不播错章
        let stale = [ListeningHistoryEntry(
            bookID: id, bookTitle: "书", chapterIndex: 500,
            chapterTitle: "旧章", sentenceIndex: 9,
            paragraphIndex: nil, sentenceExcerpt: "")]
        let fallback = QuickListenPolicy.startPoint(
            history: stale, bookID: id, currentChapter: 3,
            chapterCount: 100)
        XCTAssertEqual(fallback.chapter, 3)
        XCTAssertEqual(fallback.sentence, 0)
        // 进度章本身越界也钳制
        let clamped = QuickListenPolicy.startPoint(
            history: [], bookID: id, currentChapter: 999,
            chapterCount: 10)
        XCTAssertEqual(clamped.chapter, 9)
    }

    func testBadgePauseOnlyWhilePlayingThisBook() {
        XCTAssertTrue(QuickListenPolicy.badgeIsPause(
            isCurrentBook: true, isPlayingOrSynthesizing: true))
        XCTAssertFalse(QuickListenPolicy.badgeIsPause(
            isCurrentBook: true, isPlayingOrSynthesizing: false))
        XCTAssertFalse(QuickListenPolicy.badgeIsPause(
            isCurrentBook: false, isPlayingOrSynthesizing: true))
    }
}
