import XCTest
@testable import NovelReader

/// D-60 启动自动阅读：目标选择策略与开关默认值/旧 JSON。
final class Wave24AutoReadTests: XCTestCase {

    private func book(title: String = "书",
                      totalChapters: Int = 10,
                      currentChapter: Int = 0,
                      progress: Double = 0,
                      lastReadAt: Date? = nil) -> Book {
        Book(title: title, author: "", format: "txt",
             fileName: "original.txt",
             lastReadAt: lastReadAt,
             totalChapters: totalChapters,
             currentChapter: currentChapter,
             progress: progress)
    }

    private func entry(book: Book, chapter: Int = 2,
                       sentence: Int = 5,
                       updatedAt: Date) -> ListeningHistoryEntry {
        ListeningHistoryEntry(
            bookID: book.id, bookTitle: book.title,
            chapterIndex: chapter, chapterTitle: "第\(chapter + 1)章",
            sentenceIndex: sentence, paragraphIndex: 1,
            sentenceExcerpt: "摘录", updatedAt: updatedAt)
    }

    func testDisabledReturnsNil() {
        let b = book(lastReadAt: Date(), progress: 0.5)
        XCTAssertNil(AutoReadOnLaunchPolicy.target(
            enabled: false,
            history: [entry(book: b, updatedAt: Date())],
            books: [b]))
    }

    func testNoHistoryNoReadingReturnsNil() {
        // 从未读过的书不自动打开（不借 continueReading 的首书兜底）
        XCTAssertNil(AutoReadOnLaunchPolicy.target(
            enabled: true, history: [], books: [book()]))
        XCTAssertNil(AutoReadOnLaunchPolicy.target(
            enabled: true, history: [], books: []))
    }

    func testLatestValidHistoryWins() {
        let a = book(title: "甲"), b = book(title: "乙")
        let now = Date()
        let target = AutoReadOnLaunchPolicy.target(
            enabled: true,
            history: [entry(book: a, updatedAt: now),
                      entry(book: b, chapter: 3, sentence: 7,
                            updatedAt: now.addingTimeInterval(60))],
            books: [a, b])
        XCTAssertEqual(target?.bookID, b.id)
        XCTAssertEqual(target?.chapterIndex, 3)
        XCTAssertEqual(target?.sentenceIndex, 7)
        XCTAssertEqual(target?.paragraphIndex, 1)
    }

    func testInvalidHistoryFallsBackToOlderValid() {
        let a = book(title: "甲")
        let gone = book(title: "已删")
        let now = Date()
        // 最新一条书已删、次新章越界，落到更旧的有效条
        let target = AutoReadOnLaunchPolicy.target(
            enabled: true,
            history: [entry(book: a, chapter: 1, sentence: 2,
                            updatedAt: now),
                      entry(book: a, chapter: 99,
                            updatedAt: now.addingTimeInterval(60)),
                      entry(book: gone,
                            updatedAt: now.addingTimeInterval(120))],
            books: [a])
        XCTAssertEqual(target?.bookID, a.id)
        XCTAssertEqual(target?.chapterIndex, 1)
        XCTAssertEqual(target?.sentenceIndex, 2)
    }

    func testFallsBackToRecentlyReadBook() {
        let old = book(title: "旧", currentChapter: 1, progress: 0.2,
                       lastReadAt: Date(timeIntervalSince1970: 1000))
        let recent = book(title: "新", totalChapters: 5,
                          currentChapter: 3, progress: 0.6,
                          lastReadAt: Date(timeIntervalSince1970: 2000))
        let finished = book(title: "读完", currentChapter: 9,
                            progress: 1,
                            lastReadAt: Date(timeIntervalSince1970: 3000))
        let target = AutoReadOnLaunchPolicy.target(
            enabled: true, history: [],
            books: [old, recent, finished])
        XCTAssertEqual(target?.bookID, recent.id)
        XCTAssertEqual(target?.chapterIndex, 3)
        XCTAssertEqual(target?.sentenceIndex, 0)
    }

    func testDefaultOnAndOldJSONCompatible() throws {
        XCTAssertTrue(TTSSettings().autoReadOnLaunch)
        // 旧 settings 无此字段：默认开，不整包失败
        let old = try JSONDecoder().decode(
            TTSSettings.self, from: Data("{}".utf8))
        XCTAssertTrue(old.autoReadOnLaunch)
        // 关掉后往返保持关
        var off = TTSSettings()
        off.autoReadOnLaunch = false
        let decoded = try JSONDecoder().decode(
            TTSSettings.self,
            from: JSONEncoder().encode(off))
        XCTAssertFalse(decoded.autoReadOnLaunch)
        // 恢复默认回开
        off.resetToDefaultsKeepingVoice()
        XCTAssertTrue(off.autoReadOnLaunch)
    }
}
