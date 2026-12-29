import XCTest
@testable import NovelReader

final class Wave101RecoveryAuditTests: XCTestCase {
    func testRecoveryNotHostageToHoleBeyondBuffer() {
        // 目标 1000、当前句 50：连续 500 字即恢复，
        // 连续段后的洞不卡（旧整窗全满永不恢复）
        let lengths = [Int](repeating: 50, count: 30)
        let cached = Set(1...10) // 连续 500 字，11 是洞
        XCTAssertTrue(NetworkFallbackPolicy.recoveryReady(
            sentenceLengths: lengths, currentIndex: 0,
            cachedIndices: cached, targetChars: 1000))
        // 连续不足 500 且有洞：不恢复
        XCTAssertFalse(NetworkFallbackPolicy.recoveryReady(
            sentenceLengths: lengths, currentIndex: 0,
            cachedIndices: Set(1...5), targetChars: 1000))
        // 洞在连续段中间：只认洞前连续量
        XCTAssertFalse(NetworkFallbackPolicy.recoveryReady(
            sentenceLengths: lengths, currentIndex: 0,
            cachedIndices: Set([1, 2, 4, 5, 6, 7, 8, 9, 10, 11]),
            targetChars: 1000))
    }

    func testDegradedRefillAlwaysQueuesNextSentence() {
        // 提前缓存关/目标小：窗口只含当前句时降级
        // 中至少排到下一句，否则永不探活恢复
        XCTAssertEqual(NetworkFallbackPolicy.degradedRefillEnd(
            windowEnd: 6, currentIndex: 5, sentenceCount: 20,
            isDegraded: true), 7)
        XCTAssertEqual(NetworkFallbackPolicy.degradedRefillEnd(
            windowEnd: 6, currentIndex: 5, sentenceCount: 20,
            isDegraded: false), 6)
        // 章末不越界
        XCTAssertEqual(NetworkFallbackPolicy.degradedRefillEnd(
            windowEnd: 20, currentIndex: 19, sentenceCount: 20,
            isDegraded: true), 20)
        // 大窗口不缩小
        XCTAssertEqual(NetworkFallbackPolicy.degradedRefillEnd(
            windowEnd: 15, currentIndex: 5, sentenceCount: 20,
            isDegraded: true), 15)
    }

    func testNonRetryableHoleResetsWhileDegraded() {
        let failedAt = Date(timeIntervalSince1970: 0)
        // 降级中非网络类失败 60 秒重置探活
        XCTAssertFalse(NetworkFallbackPolicy
            .shouldResetFailedRetry(
                retryable: false, failedAt: failedAt,
                now: failedAt.addingTimeInterval(59),
                round: 1, isDegraded: true))
        XCTAssertTrue(NetworkFallbackPolicy
            .shouldResetFailedRetry(
                retryable: false, failedAt: failedAt,
                now: failedAt.addingTimeInterval(60),
                round: 1, isDegraded: true))
        // 未降级不重置，仍播到时明确报错
        XCTAssertFalse(NetworkFallbackPolicy
            .shouldResetFailedRetry(
                retryable: false, failedAt: failedAt,
                now: failedAt.addingTimeInterval(3600),
                round: 1, isDegraded: false))
    }
}
