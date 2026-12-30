import XCTest
@testable import NovelReader

final class Wave102DebugLogTests: XCTestCase {
    func testRangesCompressIndices() {
        XCTAssertEqual(DebugLog.ranges([Int]()), "-")
        XCTAssertEqual(DebugLog.ranges([5]), "5")
        XCTAssertEqual(
            DebugLog.ranges([14, 15, 16, 18, 20, 21, 22]),
            "14-16,18,20-22")
        // 重复与乱序归一
        XCTAssertEqual(DebugLog.ranges([3, 1, 2, 2]), "1-3")
        // 洞可见：下一句缺、后面有缓存正是要判别的形态
        XCTAssertEqual(
            DebugLog.ranges([10, 12, 13, 14]), "10,12-14")
    }

    func testSanitizeSingleLineAndLimit() {
        XCTAssertEqual(
            DebugLog.sanitize("a\nb\rc"), "a b c")
        let long = String(repeating: "x", count: 500)
        let clean = DebugLog.sanitize(long)
        XCTAssertEqual(clean.count, 401)
        XCTAssertTrue(clean.hasSuffix("…"))
        XCTAssertEqual(DebugLog.sanitize("short"), "short")
    }

    func testFormatLineShape() {
        let date = Date(timeIntervalSince1970: 0)
        let line = DebugLog.formatLine(
            date: date, sequence: 7, category: "warn",
            event: "last_cached_prompt",
            detail: "idx=10 next=11 nextCached=false")
        XCTAssertTrue(line.contains("#7 [warn]"))
        XCTAssertTrue(line.contains("last_cached_prompt"))
        XCTAssertTrue(line.contains("nextCached=false"))
        XCTAssertFalse(line.contains("\n"))
        let bare = DebugLog.formatLine(
            date: date, sequence: 8, category: "debug",
            event: "disabled", detail: "")
        XCTAssertTrue(bare.hasSuffix("[debug] disabled"))
    }

    func testShortKeyOnlyPrefix() {
        XCTAssertEqual(DebugLog.shortKey(nil), "-")
        XCTAssertEqual(DebugLog.shortKey(""), "-")
        XCTAssertEqual(
            DebugLog.shortKey("abcdef1234567890"), "abcdef12")
    }

    func testCapsBounded() {
        // 文件封顶且保留尾部小于上限，长期开启不涨爆
        XCTAssertGreaterThan(DebugLog.maxFileBytes, 0)
        XCTAssertLessThan(
            DebugLog.keepTailBytes, DebugLog.maxFileBytes)
    }
}
