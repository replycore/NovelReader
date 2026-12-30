import XCTest
@testable import NovelReader

/// D-149 真机日志（2026-12-30 22:01 导出）：
/// idx64 仅 2 字确定性空音频、65-94 全缓存，
/// 仍混音提示网络异常+离线一短句+恢复提示；
/// 失败句暂停/后台 12 分钟重试 11 轮。
final class Wave108IsolatedHoleTests: XCTestCase {
    func testIsolatedShortHoleDetected() {
        // 日志形态：当前 63，洞 64 长 2，65 起全缓存
        let lengths = [Int](repeating: 30, count: 95)
            .enumerated().map { $0.offset == 64 ? 2 : $0.element }
        XCTAssertTrue(NetworkFallbackPolicy.isIsolatedShortHole(
            currentIndex: 63, sentenceLengths: lengths,
            cachedIndices: Set(65..<95)))
        // 洞句长：不是孤立短洞
        var longHole = lengths; longHole[64] = 80
        XCTAssertFalse(NetworkFallbackPolicy.isIsolatedShortHole(
            currentIndex: 63, sentenceLengths: longHole,
            cachedIndices: Set(65..<95)))
        // 后面也未缓存（真见底）：不是孤立洞
        XCTAssertFalse(NetworkFallbackPolicy.isIsolatedShortHole(
            currentIndex: 63, sentenceLengths: lengths,
            cachedIndices: []))
        // 下一句已缓存：无洞
        XCTAssertFalse(NetworkFallbackPolicy.isIsolatedShortHole(
            currentIndex: 63, sentenceLengths: lengths,
            cachedIndices: Set(64..<95)))
    }

    func testWarnSuppressedForIsolatedShortHole() {
        let lengths = [Int](repeating: 30, count: 95)
            .enumerated().map { $0.offset == 64 ? 2 : $0.element }
        // 日志 #1800 形态：不再提示
        XCTAssertFalse(NetworkFallbackPolicy
            .shouldWarnLastCachedNearEnd(
                currentIndex: 63, sentenceCount: 95,
                cachedIndices: Set(65..<95),
                retryableFailedIndices: [64, 83],
                nextInFlightSeconds: nil,
                remainingSeconds: 4.09,
                sentenceLengths: lengths))
        // 真见底（后面未缓存）仍提示
        XCTAssertTrue(NetworkFallbackPolicy
            .shouldWarnLastCachedNearEnd(
                currentIndex: 63, sentenceCount: 95,
                cachedIndices: [63],
                retryableFailedIndices: [64],
                nextInFlightSeconds: nil,
                remainingSeconds: 4.09,
                sentenceLengths: lengths))
    }

    func testRetryBackoffLengthensBeyondRound4() {
        XCTAssertEqual(
            NetworkFallbackPolicy.retryResetDelaySeconds(round: 5), 60)
        XCTAssertEqual(
            NetworkFallbackPolicy.retryResetDelaySeconds(round: 6), 120)
        XCTAssertEqual(
            NetworkFallbackPolicy.retryResetDelaySeconds(round: 7), 300)
        XCTAssertEqual(
            NetworkFallbackPolicy.retryResetDelaySeconds(round: 12), 300)
    }
}
