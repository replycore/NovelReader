import XCTest
@testable import NovelReader

/// D-136 后台播放位置实时记录：记录判定去重与
/// 落盘前沿节流（停播刷盘不丢当前位置）
final class Wave95ListeningPositionTests: XCTestCase {
    func testShouldRecordDedupSameSentence() {
        let bookID = UUID()
        let key = ListeningPositionPolicy.Key(
            bookID: bookID, chapterIndex: 3, sentenceIndex: 7)
        XCTAssertTrue(ListeningPositionPolicy.shouldRecord(
            key: key, last: nil))
        XCTAssertFalse(ListeningPositionPolicy.shouldRecord(
            key: key, last: key))
        // 下一句/跨章/换书都记
        XCTAssertTrue(ListeningPositionPolicy.shouldRecord(
            key: .init(bookID: bookID, chapterIndex: 3,
                       sentenceIndex: 8), last: key))
        XCTAssertTrue(ListeningPositionPolicy.shouldRecord(
            key: .init(bookID: bookID, chapterIndex: 4,
                       sentenceIndex: 0), last: key))
        XCTAssertTrue(ListeningPositionPolicy.shouldRecord(
            key: .init(bookID: UUID(), chapterIndex: 3,
                       sentenceIndex: 7), last: key))
    }

    func testSaveNowLeadingThrottle() {
        let now = Date()
        // 从未落盘立即写
        XCTAssertTrue(ListeningPositionPolicy.shouldSaveNow(
            lastSaveAt: nil, now: now))
        // 间隔内合并，不立即写
        XCTAssertFalse(ListeningPositionPolicy.shouldSaveNow(
            lastSaveAt: now.addingTimeInterval(-1), now: now))
        // 够 2 秒立即写（后台每句基本都落盘，
        // 不再等 5 秒尾随任务被挂起吞掉）
        XCTAssertTrue(ListeningPositionPolicy.shouldSaveNow(
            lastSaveAt: now.addingTimeInterval(-2), now: now))
        XCTAssertTrue(ListeningPositionPolicy.shouldSaveNow(
            lastSaveAt: now.addingTimeInterval(-30), now: now))
    }
}
