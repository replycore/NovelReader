import XCTest
@testable import NovelReader

/// D-118：冷启动首帧直达阅读页——App 在首帧前以
/// 同步载入的 store 算目标注入初始导航状态；
/// 关开关/无目标为 nil 停首页。
final class Wave77ColdLaunchDirectTests: XCTestCase {
    private func book(progress: Double = 0.5,
                      lastReadAt: Date? = Date()) -> Book {
        Book(title: "书", author: "", format: "txt",
             fileName: "original.txt", lastReadAt: lastReadAt,
             totalChapters: 10, currentChapter: 4,
             currentParagraph: 7, progress: progress)
    }

    func testEnabledWithHistoryGivesInitialEntry() {
        let targetBook = book()
        let entry = ListeningHistoryEntry(
            bookID: targetBook.id, bookTitle: targetBook.title, chapterIndex: 4,
            chapterTitle: "第五章", sentenceIndex: 3,
            paragraphIndex: 7, sentenceExcerpt: "",
            updatedAt: Date())
        let target = AutoReadOnLaunchPolicy.target(
            enabled: true, history: [entry], books: [targetBook])
        XCTAssertEqual(target?.bookID, targetBook.id)
        XCTAssertEqual(target?.paragraphIndex, 7)
        XCTAssertEqual(target?.sentenceIndex, 3)
    }

    func testDisabledOrNoBookStaysHome() {
        let targetBook = book()
        XCTAssertNil(AutoReadOnLaunchPolicy.target(
            enabled: false, history: [], books: [targetBook]))
        XCTAssertNil(AutoReadOnLaunchPolicy.target(
            enabled: true, history: [], books: []))
        XCTAssertNil(AutoReadOnLaunchPolicy.target(
            enabled: true, history: [],
            books: [book(progress: 0, lastReadAt: nil)]))
    }

    func testFallbackEntryCarriesReadingPosition() {
        let targetBook = book()
        let target = AutoReadOnLaunchPolicy.target(
            enabled: true, history: [], books: [targetBook])
        XCTAssertEqual(target?.chapterIndex, 4)
        XCTAssertEqual(target?.paragraphIndex, 7)
    }
}
