import XCTest
@testable import NovelReader

/// D-160 停止后恢复位置：待播句位优先、无待播
/// 回落历史同书同章、别章不套用；停止捕获只认
/// 本书当前阅读章。旧实现 pending ?? 0，待播
/// 用一次即清，停止后点球重播恒回章首。
final class Wave118StopResumePositionTests: XCTestCase {
    private func entry(bookID: UUID, chapter: Int,
                       sentence: Int) -> ListeningHistoryEntry {
        ListeningHistoryEntry(
            bookID: bookID, bookTitle: "书",
            chapterIndex: chapter, chapterTitle: "章",
            sentenceIndex: sentence)
    }

    func testPendingWinsOverHistory() {
        let bookID = UUID()
        XCTAssertEqual(ListeningPositionPolicy.resumeSentence(
            pending: 30,
            history: [entry(bookID: bookID, chapter: 651,
                            sentence: 12)],
            bookID: bookID, chapterIndex: 651), 30)
    }

    func testHistoryFallbackSameChapter() {
        // 首页/听书页/全屏停止不经阅读页捕获，
        // 历史逐句落盘句位即恢复点
        let bookID = UUID()
        XCTAssertEqual(ListeningPositionPolicy.resumeSentence(
            pending: nil,
            history: [entry(bookID: bookID, chapter: 651,
                            sentence: 30)],
            bookID: bookID, chapterIndex: 651), 30)
    }

    func testHistoryOtherChapterNotApplied() {
        // 手动翻到别章：历史句位不套用，回章首
        let bookID = UUID()
        XCTAssertEqual(ListeningPositionPolicy.resumeSentence(
            pending: nil,
            history: [entry(bookID: bookID, chapter: 651,
                            sentence: 30)],
            bookID: bookID, chapterIndex: 652), 0)
        // 别书历史同章号也不套用
        XCTAssertEqual(ListeningPositionPolicy.resumeSentence(
            pending: nil,
            history: [entry(bookID: UUID(), chapter: 651,
                            sentence: 30)],
            bookID: bookID, chapterIndex: 651), 0)
        XCTAssertEqual(ListeningPositionPolicy.resumeSentence(
            pending: nil, history: [],
            bookID: bookID, chapterIndex: 651), 0)
    }

    func testCaptureOnStopOnlyCurrentBookChapter() {
        let bookID = UUID()
        XCTAssertEqual(ListeningPositionPolicy
            .capturedPendingOnStop(
                playerBookID: bookID, playerChapterIndex: 651,
                playerSentenceIndex: 30,
                bookID: bookID, chapterIndex: 651), 30)
        // 朗读章与阅读章不同不写本页待播
        XCTAssertNil(ListeningPositionPolicy
            .capturedPendingOnStop(
                playerBookID: bookID, playerChapterIndex: 652,
                playerSentenceIndex: 5,
                bookID: bookID, chapterIndex: 651))
        // 别书/无句位不捕获
        XCTAssertNil(ListeningPositionPolicy
            .capturedPendingOnStop(
                playerBookID: UUID(), playerChapterIndex: 651,
                playerSentenceIndex: 30,
                bookID: bookID, chapterIndex: 651))
        XCTAssertNil(ListeningPositionPolicy
            .capturedPendingOnStop(
                playerBookID: bookID, playerChapterIndex: 651,
                playerSentenceIndex: -1,
                bookID: bookID, chapterIndex: 651))
        XCTAssertNil(ListeningPositionPolicy
            .capturedPendingOnStop(
                playerBookID: nil, playerChapterIndex: -1,
                playerSentenceIndex: -1,
                bookID: bookID, chapterIndex: 651))
    }
}
