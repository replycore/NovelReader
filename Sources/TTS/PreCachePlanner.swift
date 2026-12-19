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
