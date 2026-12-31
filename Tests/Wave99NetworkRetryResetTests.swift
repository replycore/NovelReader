import XCTest
@testable import NovelReader

final class Wave99NetworkRetryResetTests: XCTestCase {
    func testRetryResetDelayLadder() {
        XCTAssertEqual(
            NetworkFallbackPolicy.retryResetDelaySeconds(round: 1), 5)
        XCTAssertEqual(
            NetworkFallbackPolicy.retryResetDelaySeconds(round: 2), 10)
        XCTAssertEqual(
            NetworkFallbackPolicy.retryResetDelaySeconds(round: 3), 20)
        XCTAssertEqual(
            NetworkFallbackPolicy.retryResetDelaySeconds(round: 4), 30)
        // D-149：后段继续拉长，300 秒封顶
        XCTAssertEqual(
            NetworkFallbackPolicy.retryResetDelaySeconds(round: 9), 300)
    }

    func testResetOnlyRetryableAfterDelay() {
        let failedAt = Date(timeIntervalSince1970: 1000)
        // 未到间隔不重置，不频繁请求
        XCTAssertFalse(NetworkFallbackPolicy.shouldResetFailedRetry(
            retryable: true, failedAt: failedAt,
            now: failedAt.addingTimeInterval(4), round: 1))
        // 到间隔重置补缓存
        XCTAssertTrue(NetworkFallbackPolicy.shouldResetFailedRetry(
            retryable: true, failedAt: failedAt,
            now: failedAt.addingTimeInterval(5), round: 1))
        // 后续轮次间隔拉长
        XCTAssertFalse(NetworkFallbackPolicy.shouldResetFailedRetry(
            retryable: true, failedAt: failedAt,
            now: failedAt.addingTimeInterval(9), round: 2))
        // 配置类失败永不重置
        XCTAssertFalse(NetworkFallbackPolicy.shouldResetFailedRetry(
            retryable: false, failedAt: failedAt,
            now: failedAt.addingTimeInterval(3600), round: 1))
    }

    func testWarnNearEndOnly() {
        // 最后一句缓存、临近句末、下一句网络类失败：提醒
        XCTAssertTrue(NetworkFallbackPolicy
            .shouldWarnLastCachedNearEnd(
                currentIndex: 9, sentenceCount: 85,
                cachedIndices: [9],
                retryableFailedIndices: [10],
                nextInFlightSeconds: nil, remainingSeconds: 5))
        // 句还长：先间隔重试补缓存，不提前提示
        XCTAssertFalse(NetworkFallbackPolicy
            .shouldWarnLastCachedNearEnd(
                currentIndex: 9, sentenceCount: 85,
                cachedIndices: [9],
                retryableFailedIndices: [10],
                nextInFlightSeconds: nil, remainingSeconds: 30))
        // 下一句已缓存：不提醒
        XCTAssertFalse(NetworkFallbackPolicy
            .shouldWarnLastCachedNearEnd(
                currentIndex: 9, sentenceCount: 85,
                cachedIndices: [9, 10],
                retryableFailedIndices: [11],
                nextInFlightSeconds: nil, remainingSeconds: 3))
        // 无失败记账且合成未挂起：不提醒
        XCTAssertFalse(NetworkFallbackPolicy
            .shouldWarnLastCachedNearEnd(
                currentIndex: 9, sentenceCount: 85,
                cachedIndices: [9],
                retryableFailedIndices: [],
                nextInFlightSeconds: 2, remainingSeconds: 3))
        // 下一句合成挂起无结果：临近句末提醒
        XCTAssertTrue(NetworkFallbackPolicy
            .shouldWarnLastCachedNearEnd(
                currentIndex: 9, sentenceCount: 85,
                cachedIndices: [9],
                retryableFailedIndices: [],
                nextInFlightSeconds: 9, remainingSeconds: 3))
    }

    func testBoundaryWaitPolicy() {
        // 已证实网络类失败：0 等待直接降级本地
        XCTAssertEqual(NetworkFallbackPolicy.boundaryWaitSeconds(
            isContinuousBoundary: true,
            knownRetryableFailure: true, isPreview: false), 0)
        // 连续边界合成中：3 秒宽限后先本地接读
        XCTAssertEqual(NetworkFallbackPolicy.boundaryWaitSeconds(
            isContinuousBoundary: true,
            knownRetryableFailure: false, isPreview: false), 3)
        // 冷启动/跳句首句：12 秒上限（D-155），
        // 合成挂起超时先本地接读不永久「合成中」
        XCTAssertEqual(NetworkFallbackPolicy.boundaryWaitSeconds(
            isContinuousBoundary: false,
            knownRetryableFailure: false, isPreview: false), 12)
        // 试听不降级：不限时
        XCTAssertNil(NetworkFallbackPolicy.boundaryWaitSeconds(
            isContinuousBoundary: true,
            knownRetryableFailure: true, isPreview: true))
    }
}
