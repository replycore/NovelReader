import Foundation

/// 网络波动降级/恢复判定（D-121，纯函数可单测）：
/// 在线缓存将尽时最后一句缓存混音提醒；读完网络未恢复
/// 切本地语音；网络恢复且缓存补满设置字数窗口后，
/// 从本地已读句的下一句恢复在线，不重复本地已读句。
enum NetworkFallbackPolicy {
    /// 当前句是否为「最后一句缓存」且值得提醒：下一句存在、
    /// 未缓存、且已有可重试（网络类）失败记账。下一句还在
    /// 合成中且无失败时不提前吓人，等它失败再提醒。
    static func shouldWarnLastCached(
        currentIndex: Int, sentenceCount: Int,
        cachedIndices: Set<Int>, failedIndices: Set<Int>,
        lastFailureRetryable: Bool) -> Bool {
        let next = currentIndex + 1
        guard next < sentenceCount,
              !cachedIndices.contains(next),
              lastFailureRetryable else { return false }
        return failedIndices.contains(next)
    }

    /// 合成最终失败是否降级本地：仅网络类可重试失败；
    /// 密钥/区域/配置缺失等配置错误仍明确报错，不掩盖。
    static func shouldFallbackToOffline(
        lastFailureRetryable: Bool, isPreview: Bool) -> Bool {
        lastFailureRetryable && !isPreview
    }

    /// 恢复在线是否就绪：从下一句起连续缓存补满
    /// preCacheChars 规划窗口（与 SynthesisCacheProgress
    /// 同口径，窗口以当前句为起点累计）；章末窗口自然
    /// 缩小，补满即就绪。下一句本身未缓存永不就绪。
    static func recoveryReady(
        sentenceLengths: [Int], currentIndex: Int,
        cachedIndices: Set<Int>, targetChars: Int) -> Bool {
        let next = currentIndex + 1
        guard next < sentenceLengths.count else { return false }
        guard cachedIndices.contains(next) else { return false }
        let end = PreCachePlanner.cacheEndIndex(
            sentenceLengths: sentenceLengths,
            currentIndex: currentIndex, targetChars: targetChars)
        guard end > next else { return true }
        return (next..<end).allSatisfy { cachedIndices.contains($0) }
    }

    /// 恢复在线的起始句：本地已读句的下一句，不重复。
    static func resumeOnlineIndex(afterOfflineIndex index: Int) -> Int {
        index + 1
    }
}
