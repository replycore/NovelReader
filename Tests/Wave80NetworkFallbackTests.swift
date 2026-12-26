import XCTest
@testable import NovelReader

final class Wave80NetworkFallbackTests: XCTestCase {
    func testWarnOnlyLastCachedWithRetryableFailure() {
        // 下一句未缓存且网络类失败已记账：提醒
        XCTAssertTrue(NetworkFallbackPolicy.shouldWarnLastCached(
            currentIndex: 9, sentenceCount: 85,
            cachedIndices: [9], failedIndices: [10],
            lastFailureRetryable: true))
        // 下一句已缓存：不提醒
        XCTAssertFalse(NetworkFallbackPolicy.shouldWarnLastCached(
            currentIndex: 9, sentenceCount: 85,
            cachedIndices: [9, 10], failedIndices: [11],
            lastFailureRetryable: true))
        // 配置类失败（不可重试）：不提醒不降级
        XCTAssertFalse(NetworkFallbackPolicy.shouldWarnLastCached(
            currentIndex: 9, sentenceCount: 85,
            cachedIndices: [9], failedIndices: [10],
            lastFailureRetryable: false))
        // 章末最后一句：无下一句不提醒
        XCTAssertFalse(NetworkFallbackPolicy.shouldWarnLastCached(
            currentIndex: 84, sentenceCount: 85,
            cachedIndices: [84], failedIndices: [],
            lastFailureRetryable: true))
        // 下一句还在合成、无失败记账：不提前提醒
        XCTAssertFalse(NetworkFallbackPolicy.shouldWarnLastCached(
            currentIndex: 9, sentenceCount: 85,
            cachedIndices: [9], failedIndices: [],
            lastFailureRetryable: true))
    }

    func testFallbackOnlyRetryableNotPreview() {
        XCTAssertTrue(NetworkFallbackPolicy.shouldFallbackToOffline(
            lastFailureRetryable: true, isPreview: false))
        XCTAssertFalse(NetworkFallbackPolicy.shouldFallbackToOffline(
            lastFailureRetryable: false, isPreview: false))
        XCTAssertFalse(NetworkFallbackPolicy.shouldFallbackToOffline(
            lastFailureRetryable: true, isPreview: true))
    }

    func testRecoveryReadyNeedsFullWindow() {
        let lengths = [50, 50, 50, 50, 50]
        // 目标 120 字：窗口 [0,3)，下一句起 1,2 均缓存才就绪
        XCTAssertFalse(NetworkFallbackPolicy.recoveryReady(
            sentenceLengths: lengths, currentIndex: 0,
            cachedIndices: [1], targetChars: 120))
        XCTAssertTrue(NetworkFallbackPolicy.recoveryReady(
            sentenceLengths: lengths, currentIndex: 0,
            cachedIndices: [1, 2], targetChars: 120))
        // 下一句未缓存永不就绪
        XCTAssertFalse(NetworkFallbackPolicy.recoveryReady(
            sentenceLengths: lengths, currentIndex: 0,
            cachedIndices: [2, 3, 4], targetChars: 120))
        // 章末窗口缩小：补满即就绪
        XCTAssertTrue(NetworkFallbackPolicy.recoveryReady(
            sentenceLengths: lengths, currentIndex: 3,
            cachedIndices: [4], targetChars: 1000))
        // 目标 0（关提前缓存）：下一句缓存好即恢复
        XCTAssertTrue(NetworkFallbackPolicy.recoveryReady(
            sentenceLengths: lengths, currentIndex: 0,
            cachedIndices: [1], targetChars: 0))
    }

    func testResumeOnlineNextSentenceNoRepeat() {
        XCTAssertEqual(
            NetworkFallbackPolicy.resumeOnlineIndex(afterOfflineIndex: 10),
            11)
    }
}
