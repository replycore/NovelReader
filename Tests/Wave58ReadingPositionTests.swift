import XCTest
@testable import NovelReader

/// D-96：打开书籍定位上次阅读位置——段+切块锚点
/// 持久化、保存取段口径、恢复夹取、冷启动兜底带段。
final class Wave58ReadingPositionTests: XCTestCase {

    func testSaveParagraphScrollUsesVisibleMin() {
        XCTAssertEqual(ReadingPositionPolicy.paragraphToSave(
            isScroll: true, visibleMin: 42, anchor: 7), 42)
        // 滚动无可见段（刚换章）回退导航锚点
        XCTAssertEqual(ReadingPositionPolicy.paragraphToSave(
            isScroll: true, visibleMin: nil, anchor: 7), 7)
        // 卷页/点按取当前页首段锚点
        XCTAssertEqual(ReadingPositionPolicy.paragraphToSave(
            isScroll: false, visibleMin: 42, anchor: 7), 7)
        XCTAssertEqual(ReadingPositionPolicy.paragraphToSave(
            isScroll: false, visibleMin: nil, anchor: -1), 0)
    }

    func testClampedParagraph() {
        XCTAssertEqual(ReadingPositionPolicy.clampedParagraph(
            saved: 42, paragraphCount: 100), 42)
        // 书变短越界落末段，不定位不存在的段
        XCTAssertEqual(ReadingPositionPolicy.clampedParagraph(
            saved: 42, paragraphCount: 10), 9)
        XCTAssertEqual(ReadingPositionPolicy.clampedParagraph(
            saved: -3, paragraphCount: 10), 0)
        XCTAssertEqual(ReadingPositionPolicy.clampedParagraph(
            saved: 42, paragraphCount: 0), 0)
    }

    func testBookPositionRoundTripAndOldJSON() throws {
        var book = Book(title: "书", author: "", format: "txt",
                        fileName: "original.txt",
                        totalChapters: 10, currentChapter: 3,
                        currentParagraph: 42,
                        currentParagraphChunk: 2)
        book.progress = 0.4
        let decoded = try JSONDecoder().decode(
            Book.self, from: JSONEncoder().encode(book))
        XCTAssertEqual(decoded.currentChapter, 3)
        XCTAssertEqual(decoded.currentParagraph, 42)
        XCTAssertEqual(decoded.currentParagraphChunk, 2)
        // 旧 library.json 无段锚点字段：缺省章首不丢书
        let oldJSON = """
        {"id":"\(UUID().uuidString)","title":"旧书","author":"",
         "format":"txt","fileName":"original.txt",
         "totalChapters":5,"currentChapter":2,"progress":0.4}
        """
        let old = try JSONDecoder().decode(
            Book.self, from: Data(oldJSON.utf8))
        XCTAssertEqual(old.currentChapter, 2)
        XCTAssertEqual(old.currentParagraph, 0)
        XCTAssertEqual(old.currentParagraphChunk, 0)
    }

    func testColdLaunchFallbackCarriesParagraph() {
        // 无听书历史时冷启动兜底带阅读段锚点，
        // 不再只定位到章首
        let book = Book(title: "书", author: "", format: "txt",
                        fileName: "original.txt",
                        lastReadAt: Date(),
                        totalChapters: 10, currentChapter: 3,
                        currentParagraph: 42, progress: 0.4)
        let target = AutoReadOnLaunchPolicy.target(
            enabled: true, history: [], books: [book])
        XCTAssertEqual(target?.chapterIndex, 3)
        XCTAssertEqual(target?.paragraphIndex, 42)
    }
}
