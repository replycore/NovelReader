import XCTest
@testable import NovelReader

/// D-65 录屏帧修复：全书进度合成（其余为布局层修复，
/// 靠真机清单验证：翻页不透叠/顶栏不压灵动岛/菜单不重排）
final class Wave29ReaderLayoutTests: XCTestCase {

    func testProgressIncludesWithinChapter() {
        // 千章书第 1 章读到一半：不再是 0%
        let f = ReaderProgress.fraction(chapterIndex: 0, chapterCount: 1000,
                                        anchor: 50, paragraphCount: 100)
        XCTAssertEqual(f, 0.0005, accuracy: 1e-9)
        XCTAssertEqual(ReaderProgress.percentText(f), "0.1%")
        // 第 10 章章首 = 1.0%，与章内进度连续不跳变
        let g = ReaderProgress.fraction(chapterIndex: 10, chapterCount: 1000,
                                        anchor: 0, paragraphCount: 100)
        XCTAssertEqual(ReaderProgress.percentText(g), "1.0%")
    }

    func testProgressBounds() {
        XCTAssertEqual(ReaderProgress.fraction(
            chapterIndex: 0, chapterCount: 0, anchor: 0, paragraphCount: 0), 0)
        XCTAssertEqual(ReaderProgress.fraction(
            chapterIndex: 99, chapterCount: 10, anchor: 999,
            paragraphCount: 10), 1)
        XCTAssertEqual(ReaderProgress.percentText(0), "0%")
        XCTAssertEqual(ReaderProgress.percentText(0.456), "46%")
        XCTAssertEqual(ReaderProgress.percentText(1), "100%")
    }
}
