import XCTest
@testable import NovelReader

/// D-79：测高带 .usesFontLeading 把楷体 leading 算进
/// 每行，页底空四分之一。渲染/测高共用显式行高
/// ascender−descender+行距，安全边距降至 6。
final class Wave43LinePitchTests: XCTestCase {

    func testLinePitchExcludesFontLeading() {
        // 截图反推：字号 19 楷体 ascent+descent≈19，
        // 行距 8 → 渲染行距 27（旧测高含 leading 约 33.7）
        XCTAssertEqual(PagePaginator.linePitch(
            ascender: 16.7, descender: -2.3, lineSpacing: 8), 27)
        XCTAssertEqual(PagePaginator.linePitch(
            ascender: 18.0, descender: -4.5, lineSpacing: 8), 31)
        XCTAssertEqual(PagePaginator.linePitch(
            ascender: 16.7, descender: -2.3, lineSpacing: 0), 19)
    }

    func testUsableHeightSmallMargin() {
        XCTAssertEqual(PagePaginator.usableHeight(
            pageHeight: 789, lineHeight: 27), 787)
        XCTAssertEqual(PagePaginator.usableHeight(
            pageHeight: 90, lineHeight: 27), 100)
    }

    /// 截图页复算：可用高 787，标题块 38，段距 14，
    /// 行高 27 时一页应装下比截图 19 行更多的行，
    /// 页底剩余不足一行+段距
    func testScreenshotPageFillsToBottom() {
        let usable = PagePaginator.usableHeight(
            pageHeight: 789, lineHeight: 27)
        var used = 38.0 // 标题+正文距
        var lines = 0
        // 每段 2 行、段间 14，拆段逐行填（D-77）
        while true {
            let gap = lines > 0 && lines % 2 == 0 ? 14.0 : 0
            if used + gap + 27 > usable { break }
            used += gap + 27
            lines += 1
        }
        XCTAssertGreaterThan(lines, 19)
        XCTAssertLessThan(usable - used, 27 + 14)
    }
}
