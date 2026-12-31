import XCTest
@testable import NovelReader

final class Wave116QueuePriorityTests: XCTestCase {
    func testForcedRetryJumpsAheadOfFarSentences() {
        // D-158 日志形态：强制重试 idx32 后追加，
        // 队列里已有 45-70，近句必须先合成
        XCTAssertEqual(NetworkFallbackPolicy
            .prioritizedPendingQueue([45, 46, 47, 32]),
            [32, 45, 46, 47])
    }

    func testAlreadyOrderedQueueUnchanged() {
        XCTAssertEqual(NetworkFallbackPolicy
            .prioritizedPendingQueue([10, 11, 12]),
            [10, 11, 12])
        XCTAssertEqual(NetworkFallbackPolicy
            .prioritizedPendingQueue([]), [])
    }

    func testResetHoleReordersIntoPlace() {
        // 间隔重置的洞句回到句序位置，
        // 不排整窗末尾
        XCTAssertEqual(NetworkFallbackPolicy
            .prioritizedPendingQueue([20, 21, 22, 17]),
            [17, 20, 21, 22])
    }
}
