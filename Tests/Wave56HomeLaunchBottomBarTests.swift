import XCTest
@testable import NovelReader

/// D-92：首页去最近听书（历史数据保留）、冷启动开关
/// 默认开且关时不自动打开、底栏目录/睡眠/布局/Aa。
final class Wave56HomeLaunchBottomBarTests: XCTestCase {

    func testBottomBarActionsOrderAndIcons() {
        XCTAssertEqual(ReaderBottomBarAction.allCases.map(\.rawValue),
                       ["目录", "睡眠", "布局", "Aa"])
        XCTAssertEqual(ReaderBottomBarAction.toc.icon, "list.bullet")
        XCTAssertEqual(ReaderBottomBarAction.sleep.icon, "moon.zzz")
        XCTAssertEqual(ReaderBottomBarAction.layout.icon,
                       "rectangle.split.2x1")
        XCTAssertNil(ReaderBottomBarAction.aa.icon)
    }

    func testColdLaunchSwitchDefaultOnAndOffStopsAutoOpen() {
        XCTAssertTrue(TTSSettings().autoReadOnLaunch)
        let book = Book(title: "书", author: "", format: "txt",
                        fileName: "original.txt",
                        lastReadAt: Date(), totalChapters: 10,
                        currentChapter: 1, progress: 0.5)
        XCTAssertNotNil(AutoReadOnLaunchPolicy.target(
            enabled: true, history: [], books: [book]))
        XCTAssertNil(AutoReadOnLaunchPolicy.target(
            enabled: false, history: [], books: [book]))
    }

    func testListeningHistoryDataRetainedForResume() {
        // 首页区去除不删数据：历史仍驱动冷启动/续句定位
        let book = Book(title: "书", author: "", format: "txt",
                        fileName: "original.txt",
                        totalChapters: 10)
        let entry = ListeningHistoryEntry(
            bookID: book.id, bookTitle: book.title,
            chapterIndex: 2, chapterTitle: "第三章",
            sentenceIndex: 5, paragraphIndex: 1,
            sentenceExcerpt: "摘录", updatedAt: Date())
        let target = AutoReadOnLaunchPolicy.target(
            enabled: true, history: [entry], books: [book])
        XCTAssertEqual(target?.sentenceIndex, 5)
    }

    func testSleepPresetsSharedWithBottomBarSheet() {
        XCTAssertEqual(SleepTimerPreset.minutes, [15, 30, 45, 60])
        XCTAssertEqual(SleepTimerPreset.chapters, [1, 2, 3, 5])
    }
}
