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

    /// 衔接句间总间隔下限（D-123）：韵律合并单元边界
    /// 计划停顿常为 0（靠同一引擎音频内自然停顿），
    /// 在线↔本地切换时新引擎没有上一引擎的尾音停顿，
    /// 直撞下一句。切换处总间隔（上一句播完到下一句
    /// 开播）至少正常句间停顿；计划停顿（段落/标题档）
    /// 或合成重试已耗时间超过下限则不额外等，不叠加。
    static func additionalTransitionWaitMs(
        normalSentencePauseMs: Int, elapsedSincePreviousEndMs: Int)
        -> Int {
        max(0, normalSentencePauseMs - elapsedSincePreviousEndMs)
    }

    // MARK: - 开发者模拟断网（D-122，测试包手动触发降级链）

    /// 模拟失败文案：与真实网络失败同走可重试口径，
    /// 文案明示模拟，恢复后据此忽略迟到的模拟失败记账。
    static let simulatedFailureMessage = "模拟断网：合成网络失败（开发者测试）"

    /// 模拟开启时在线合成一律网络类失败：落盘缓存也不读，
    /// 否则已播缓存命中会绕过断网、测不到降级。离线引擎
    /// 本就本地直读，不受模拟影响。
    static func shouldBlockSynthesis(simulating: Bool,
                                     engineIsOffline: Bool) -> Bool {
        simulating && !engineIsOffline
    }

    /// 开模拟时内存缓存只留当前句起 4 句：真实提前缓存
    /// 1000 字要播约 27 句才见底，测试等不起；留 4 句
    /// 让模拟失败（重试退避约 2 秒）先记账，再走
    /// 「最后一句缓存混音提醒→下一句本地接读」，不因
    /// 句太短提醒还没记账就播完。当前句未知（-1）不裁。
    static func simulatedKeepThroughIndex(currentIndex: Int) -> Int? {
        currentIndex >= 0 ? currentIndex + 3 : nil
    }

    /// 模拟开启后迟到的合成成功（断网前已发出）丢弃并
    /// 按模拟失败记账，防它把缓存又补回去测不到见底；
    /// 保留窗口内的成功保留。
    static func shouldDiscardSimulatedSuccess(
        simulating: Bool, index: Int, currentIndex: Int) -> Bool {
        guard simulating,
              let keep = simulatedKeepThroughIndex(
                currentIndex: currentIndex) else { return false }
        return index > keep
    }

    /// 关模拟（模拟恢复）后迟到的模拟失败不记账：否则
    /// 失败记账挡住补缓存，恢复链要等探活清账才动。
    static func shouldIgnoreSimulatedFailure(
        simulating: Bool, message: String) -> Bool {
        !simulating && message == simulatedFailureMessage
    }
}
