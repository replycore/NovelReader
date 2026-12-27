import XCTest
@testable import NovelReader

final class Wave83DeveloperModeTests: XCTestCase {
    func testFiveConsecutiveTapsUnlock() {
        let start = Date(timeIntervalSince1970: 1000)
        var count = 0
        var last: Date?
        for step in 0..<4 {
            let result = DeveloperModePolicy.registerTap(
                count: count, lastTapAt: last,
                now: start.addingTimeInterval(Double(step) * 0.3))
            XCTAssertFalse(result.unlocked)
            count = result.count
            last = start.addingTimeInterval(Double(step) * 0.3)
        }
        let fifth = DeveloperModePolicy.registerTap(
            count: count, lastTapAt: last,
            now: start.addingTimeInterval(1.2))
        XCTAssertTrue(fifth.unlocked)
        XCTAssertEqual(fifth.count, 0)
    }

    func testSlowTapsResetCount() {
        let start = Date(timeIntervalSince1970: 1000)
        let first = DeveloperModePolicy.registerTap(
            count: 4, lastTapAt: start,
            now: start.addingTimeInterval(3))
        XCTAssertFalse(first.unlocked)
        XCTAssertEqual(first.count, 1)
    }
}
