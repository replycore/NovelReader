import Foundation

/// 提前缓存规划（纯函数，第六波追加）：从当前句起向后整句预合成，
/// 直到已缓存未播字符数达到 targetChars 为止。
enum PreCachePlanner {
    /// 返回应缓存到的下标（exclusive）：缓存 [currentIndex, 返回值) 的句子。
    /// - targetChars <= 0：关闭提前缓存，只含当前句（返回 currentIndex+1）。
    /// - 整句为单位不截断：累计字符首次达到/超过目标时包含该句后停。
    /// - currentIndex 越界时夹到 [0, count]；空数组返回 0。
    static func cacheEndIndex(sentenceLengths: [Int],
                              currentIndex: Int,
                              targetChars: Int) -> Int {
        let count = sentenceLengths.count
        guard count > 0 else { return 0 }
        let start = min(max(currentIndex, 0), count)
        guard start < count else { return count }
        guard targetChars > 0 else { return start + 1 }
        var accumulated = 0
        var index = start
        while index < count {
            accumulated += max(sentenceLengths[index], 0)
            index += 1
            if accumulated >= targetChars { break }
        }
        return index
    }
}

/// 合成缓存进度（第十一波阅读页显示，第十三波 D-52 改口径）：
/// 分母是 PreCachePlanner 实际规划的窗口 [当前句, cacheEnd)，
/// 不是整章句数、也不是原始 targetChars——规划含当前句整句
/// 累计、章末窗口小于目标、整句包含可超过目标，旧口径
/// （已缓存/整章、当前句后字数/目标）永远到不了满格且与
/// 实际缓存对不上。窗口外缓存（跳句遗留）与窗口外合成中
/// 任务一律不计。纯计算可单测。
struct SynthesisCacheProgress: Equatable {
    /// 窗口内已缓存句数
    var cachedSentences: Int = 0
    /// 规划窗口句数（分母）
    var plannedSentences: Int = 0
    /// 整章总句数（仅作上下文，不作分母）
    var totalSentences: Int = 0
    /// 窗口内已缓存字数（含当前句，与规划累计口径一致）
    var cachedAheadChars: Int = 0
    /// 窗口总字数（分母，章末/整句包含时不等于 targetChars）
    var plannedChars: Int = 0
    /// 用户设定的提前缓存目标字数（0=关闭，只规划当前句）
    var targetChars: Int = 0
    /// 窗口内合成中/排队中句数
    var synthesizingCount: Int = 0

    var fraction: Double {
        plannedSentences > 0
            ? Double(cachedSentences) / Double(plannedSentences) : 0
    }
    var aheadFraction: Double {
        plannedChars > 0
            ? min(Double(cachedAheadChars) / Double(plannedChars), 1) : 0
    }
    /// 窗口是否已全部缓存（关闭提前缓存时窗口=当前句，
    /// 当前句缓存好才算满，不再假满格）
    var isWindowFull: Bool {
        plannedSentences > 0 && cachedSentences >= plannedSentences
    }

    static func compute(sentenceLengths: [Int], currentIndex: Int,
                        cachedIndices: Set<Int>, targetChars: Int,
                        synthesizingIndices: Set<Int> = [])
        -> SynthesisCacheProgress {
        let end = PreCachePlanner.cacheEndIndex(
            sentenceLengths: sentenceLengths,
            currentIndex: currentIndex, targetChars: targetChars)
        let start = min(max(currentIndex, 0), sentenceLengths.count)
        let window: Set<Int> = start < end ? Set(start..<end) : []
        let cachedInWindow = cachedIndices.intersection(window)
        return SynthesisCacheProgress(
            cachedSentences: cachedInWindow.count,
            plannedSentences: window.count,
            totalSentences: sentenceLengths.count,
            cachedAheadChars: cachedInWindow.reduce(0) {
                $0 + max(sentenceLengths[$1], 0)
            },
            plannedChars: window.reduce(0) {
                $0 + max(sentenceLengths[$1], 0)
            },
            targetChars: max(targetChars, 0),
            synthesizingCount: synthesizingIndices
                .intersection(window).count)
    }
}

/// 磁盘缓存探盘口径（D-138）：落盘音频跨重启有效
/// （保留天数内），但旧进度只数内存 audioCache，
/// 重启后内存为空、窗口句全排进合成队列，任务逐个
/// 跑到 synthesizeOnce 才命中磁盘，进度从 1 慢慢涨，
/// 看起来像缓存只活在本生命周期。修：起播/补缓存
/// 先探盘，盘上有的直接计入已缓存且不排合成队列，
/// 播到该句再 load。模拟断网（D-122）落盘不读，
/// 探盘结果一律不计，降级链口径不变。
enum DiskCacheProbePolicy {
    /// 有效已缓存下标：内存 ∪ 探盘命中；
    /// 模拟断网时只认内存（落盘被拦截不读）
    static func effectiveCachedIndices(
        memory: Set<Int>, disk: Set<Int>,
        simulatingOutage: Bool) -> Set<Int> {
        simulatingOutage ? memory : memory.union(disk)
    }

    /// 窗口内真正需要排合成队列的下标：内存/盘上已有、
    /// 合成中、已排队、已失败记账的都不重排
    static func indicesNeedingSynthesis(
        window: Range<Int>, memory: Set<Int>, disk: Set<Int>,
        inFlight: Set<Int>, pending: Set<Int>,
        failed: Set<Int>, simulatingOutage: Bool) -> [Int] {
        let cached = effectiveCachedIndices(
            memory: memory, disk: disk,
            simulatingOutage: simulatingOutage)
        return window.filter {
            !cached.contains($0) && !inFlight.contains($0)
                && !pending.contains($0) && !failed.contains($0)
        }
    }
}

/// 合成失败重试退避（第十一波）：网络/限流/服务端错误自动重试，
/// 配置类错误（密钥/区域/配置缺失/解析规则）不重试直接报错。
enum SynthesisRetryPolicy {
    static let maxAttempts = 3
    /// 第 attempt 次失败后等待秒数（attempt 从 1 起）
    static func delaySeconds(afterAttempt attempt: Int) -> Double {
        switch attempt {
        case 1: return 0.5
        case 2: return 1.5
        default: return 0
        }
    }
    static func shouldRetry(attempt: Int, retryable: Bool) -> Bool {
        retryable && attempt < maxAttempts
    }
    /// HTTP 状态可重试性：429 限流与 5xx 服务端可重试；
    /// 401/403/400 等配置问题重试无用
    static func isRetryableHTTP(_ status: Int) -> Bool {
        status == 429 || status >= 500
    }
}
