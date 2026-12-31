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

    /// 恢复在线所需连续缓存上限（字，D-142）：目标
    /// 再大也不必等整窗补满才恢复——本地朗读推进
    /// 使窗口不断滑动，整窗全满是追赶目标，单句
    /// 慢/失败成洞就永不恢复（网络明明已好）。
    /// 连续缓存达到此量已足够缓冲，恢复后在线
    /// 补缓存继续按设置目标推进。
    static let recoveryBufferCapChars = 500

    /// 恢复在线是否就绪（D-142 连续缓冲口径）：
    /// 下一句已缓存，且从下一句起连续缓存字数达到
    /// min(提前缓存目标-当前句长, 500)；连续段后
    /// 的洞不卡恢复（播到洞句再按失败链处理）。
    /// 目标 0/不大于当前句长时下一句缓存即就绪；
    /// 连续段抵达章末即就绪。下一句未缓存永不就绪。
    static func recoveryReady(
        sentenceLengths: [Int], currentIndex: Int,
        cachedIndices: Set<Int>, targetChars: Int) -> Bool {
        let next = currentIndex + 1
        guard next < sentenceLengths.count,
              cachedIndices.contains(next) else { return false }
        let currentLength = sentenceLengths.indices
            .contains(currentIndex)
            ? max(sentenceLengths[currentIndex], 0) : 0
        let needed = min(
            max(targetChars - currentLength, 0),
            recoveryBufferCapChars)
        guard needed > 0 else { return true }
        var accumulated = 0
        var index = next
        while index < sentenceLengths.count,
              cachedIndices.contains(index) {
            accumulated += max(sentenceLengths[index], 0)
            if accumulated >= needed { return true }
            index += 1
        }
        return index >= sentenceLengths.count
    }

    /// 降级中补缓存窗口下限（D-142）：提前缓存关
    /// （目标 0）或目标不大于当前句长时规划窗口
    /// 只含当前句，下一句永不排合成、永不恢复。
    /// 降级中至少排到下一句探活。
    static func degradedRefillEnd(
        windowEnd: Int, currentIndex: Int,
        sentenceCount: Int, isDegraded: Bool) -> Int {
        guard isDegraded else { return windowEnd }
        return min(sentenceCount,
                   max(windowEnd, currentIndex + 2))
    }

    // MARK: - 失败句间隔重置重试（D-140）

    /// 预缓存失败句的重置间隔（秒）：合成入口内已有
    /// 3 次尝试退避（0.5/1.5s），整轮仍失败后不能
    /// 永久记账排除——旧实现 failedIndices 永不重排，
    /// 只能等播到该句再整轮重试，期间窗口不再补，
    /// 播到时长时间静默。改为间隔重置：轮次越靠后
    /// 间隔越长（5/10/20/30 封顶），网络恢复后自动
    /// 补满提前缓存目标，不用等播到见底才发现。
    static func retryResetDelaySeconds(round: Int) -> Double {
        // D-149 真机日志：单句确定性空音频 12 分钟
        // 重试 11 轮、暂停后台也不停。30 秒封顶
        // 太密，后段继续拉长到 300 秒封顶，网络
        // 真恢复时最迟 5 分钟补上，播到洞句仍
        // 0 等待降级不卡听。
        switch round {
        case ...1: return 5
        case 2: return 10
        case 3: return 20
        case 4: return 30
        case 5: return 60
        case 6: return 120
        default: return 300
        }
    }

    /// 孤立短句洞（D-149）：下一句未缓存但再
    /// 下一句已缓存（或下一句是章末），且洞句
    /// 本身短。真机日志 idx64 仅 2 字、65-94
    /// 全缓存，却混音提示网络异常、离线读一
    /// 短句、紧接着又提示网络恢复——双提示
    /// 纯噪音。此形静默离线读完洞句即回在线，
    /// 不提示；洞句长或后面也未缓存（真见底）
    /// 仍按原口径提醒。
    static let isolatedHoleMaxChars = 20
    static func isIsolatedShortHole(
        currentIndex: Int, sentenceLengths: [Int],
        cachedIndices: Set<Int>) -> Bool {
        let next = currentIndex + 1
        guard sentenceLengths.indices.contains(next),
              !cachedIndices.contains(next),
              sentenceLengths[next] <= isolatedHoleMaxChars
        else { return false }
        return next + 1 >= sentenceLengths.count
            || cachedIndices.contains(next + 1)
    }

    /// 失败句是否到重置重试时间：仅网络类可重试失败；
    /// 配置类失败重置无用，仍播到时明确报错。
    static func shouldResetFailedRetry(
        retryable: Bool, failedAt: Date, now: Date,
        round: Int, isDegraded: Bool = false) -> Bool {
        let elapsed = now.timeIntervalSince(failedAt)
        if retryable {
            return elapsed
                >= retryResetDelaySeconds(round: round)
        }
        // 非网络类失败成洞同样卡恢复（D-142）：如
        // 仅 WiFi 合成被拦、服务端一时 400。降级中
        // 60 秒间隔重置一次探活，不高频锤配置错误；
        // 未降级仍播到时明确报错不重置。
        return isDegraded && elapsed >= 60
    }

    /// 最后一句缓存混音提醒（D-140 近句末口径）：
    /// 当前句是最后一句缓存（下一句未缓存）、句末
    /// 临近（剩余 <=6 秒，提示约 3.4 秒能在句内
    /// 混完）、且网络问题已证实（下一句/窗口内有
    /// 网络类失败记账，或下一句合成已挂起 >=8 秒
    /// 无结果）才提醒。句还长时先靠间隔重置重试
    /// 补缓存，补上就不提醒，避免一失败就频繁提示。
    static func shouldWarnLastCachedNearEnd(
        currentIndex: Int, sentenceCount: Int,
        cachedIndices: Set<Int>,
        retryableFailedIndices: Set<Int>,
        nextInFlightSeconds: Double?,
        remainingSeconds: Double,
        sentenceLengths: [Int] = []) -> Bool {
        let next = currentIndex + 1
        guard next < sentenceCount,
              !cachedIndices.contains(next),
              remainingSeconds <= 6 else { return false }
        // 孤立短句洞静默离线（D-149），不提示
        if isIsolatedShortHole(
            currentIndex: currentIndex,
            sentenceLengths: sentenceLengths,
            cachedIndices: cachedIndices) {
            return false
        }
        if retryableFailedIndices.contains(where: { $0 >= next }) {
            return true
        }
        return (nextInFlightSeconds ?? 0) >= 8
    }

    /// 最后一句缓存提醒是否已被同一慢合成 episode
    /// 占用（D-156）：提醒后下一句迟到成功继续在线、
    /// 再下一句仍慢时不重复提醒，一次慢合成只提醒
    /// 一次；观察到下一句已缓存（补上）后重新武装。
    static func warnEpisodeRearmed(nextCached: Bool) -> Bool {
        nextCached
    }

    /// 播到未缓存句的等待上限（秒，D-140）：
    /// 连续朗读边界（上一句刚播完）只等 3 秒宽限，
    /// 合成任务继续在后台跑，超时先降级本地接读
    /// 不长静默（后台无声还可能被系统挂起）；已证实
    /// 网络类失败的句 0 等待直接降级；冷启动/跳句
    /// 首句等 12 秒（D-155：旧不限时在合成挂起时
    /// 永久停在「合成中」，单请求超时 20 秒×3 次
    /// 重试可静默逾分钟，用户只能暂停/停止；超时
    /// 先本地接读、合成后台继续、探活恢复在线）。
    /// 试听不降级不限时。nil=不限时。
    static func boundaryWaitSeconds(
        isContinuousBoundary: Bool,
        knownRetryableFailure: Bool,
        isPreview: Bool) -> Double? {
        if isPreview { return nil }
        if knownRetryableFailure { return 0 }
        return isContinuousBoundary ? 3 : 12
    }

    /// 恢复在线的起始句：本地已读句的下一句，不重复。
    static func resumeOnlineIndex(afterOfflineIndex index: Int) -> Int {
        index + 1
    }

    // MARK: - 手动暂停后恢复播放强制重试（D-151）

    /// 降级本地语音后用户手动暂停、再手动播放，
    /// 是明确的「现在重试在线」信号：失败句退避
    /// 后段最长 300 秒（D-149），恢复播放只做普通
    /// refill 时未到期失败句仍被排除在合成队列外，
    /// 下一句又是失败洞时恢复判定永不就绪，网络
    /// 已好也长时间不尝试在线。中断自动恢复不算
    /// 手动信号，不强制（Siri 短播报不该锤请求）；
    /// 试听/离线引擎无在线合成可重试。
    static func shouldForceOnlineRetryOnResume(
        isDegraded: Bool, engineIsOffline: Bool,
        isPreview: Bool,
        fromInterruptionResume: Bool) -> Bool {
        isDegraded && !engineIsOffline && !isPreview
            && !fromInterruptionResume
    }

    /// 降级状态文案点按立即重试（D-157，srv
    /// 2026-12-31）：与手动恢复播放同为明确手动
    /// 信号，同口径强制重试，不等退避/探活轮询；
    /// 暂停中点按也放行摘记账+补缓存，探活在
    /// 暂停期停摆（D-151），恢复播放即接上。
    /// 未降级/离线引擎/试听无在线可重试。
    static func shouldForceOnlineRetryOnTap(
        isDegraded: Bool, engineIsOffline: Bool,
        isPreview: Bool) -> Bool {
        isDegraded && !engineIsOffline && !isPreview
    }

    /// 降级状态文案（D-157）：各处状态显示同
    /// 口径，整句可点，文案明示点按立即重试，
    /// 不再只是被动等自动切回。
    static let fallbackStatusText =
        "本地语音（网络恢复后自动切回）· 点此立即重试"

    /// 手动恢复时立即摘记账重排的失败句：当前句
    /// 起的网络类失败（当前句可能还没开播就被
    /// 暂停在播前等待，一并放行）；已播过句不
    /// 重排，配置类失败不放行（重试无用，仍按
    /// 降级中 60 秒重置探活口径）。轮次保留，
    /// 再失败退避继续拉长，不因反复暂停/播放
    /// 把自动退避清零。
    static func forcedRetryIndices(
        retryableFailedIndices: Set<Int>,
        currentIndex: Int) -> Set<Int> {
        retryableFailedIndices.filter { $0 >= currentIndex }
    }

    /// 降级探活在暂停时不 refill（D-151）：旧探活
    /// 每 3 秒无条件 refill，绕过 D-149「暂停时
    /// 重置守望停摆」，暂停期间仍重置失败句锤
    /// 请求；且宣布恢复本就要求 playing，暂停期
    /// 合成只白耗流量。暂停只保活任务，手动恢复
    /// 时强制重试+refill 一并补上。
    static func fallbackProbeShouldWork(
        stateIsPaused: Bool) -> Bool {
        !stateIsPaused
    }

    /// 降级中手动指定句已缓存（内存/落盘）时播
    /// 缓存音频不读本地语音（D-151）：已朗读句
    /// 手动回读在保留天数内本应复用落盘，旧实现
    /// 降级分支不看缓存一律系统合成。只放行手动
    /// 指定句（跳句/从此处朗读首句），连续朗读
    /// 的后续缓存句仍走探活宣布恢复口径，不因
    /// 孤立缓存句在线/本地来回跳音色。
    static func shouldUseCachedAudioWhileDegraded(
        isDegraded: Bool, isCached: Bool,
        isManualTarget: Bool) -> Bool {
        isDegraded && isCached && isManualTarget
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

    /// 合成队列按句序优先（D-158 日志定案）：
    /// 失败句重置/强制重试是后追加进队列的，
    /// FIFO 会让它排在远处句后面（日志：WiFi
    /// 已恢复、33-53 句已缓存，强制重试的
    /// idx32 仍排在 45 句之后，恢复被拖到
    /// cur34）。队列恒按下标升序，离当前句
    /// 最近的先合成，恢复窗口不被远处句占用。
    static func prioritizedPendingQueue(
        _ queue: [Int]) -> [Int] {
        queue.sorted()
    }
}
