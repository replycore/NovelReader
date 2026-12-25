import ActivityKit
import Foundation

/// 灵动岛/锁屏听书 Live Activity（D-111）：主 App 与
/// 小组件扩展共享的 Attributes。封面以小尺寸 JPEG
/// 内嵌（不依赖 App Group，未签名侧载签名形态下
/// App Group 未必授予）；无封面/图过大时 coverJPEG
/// 为 nil，小组件按 coverSeed 色块+首字占位，与
/// 书架默认封面同色板。
struct ListeningActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var chapterTitle: String
        var isPlaying: Bool
        /// 当前句/总句（合成单元口径），0 表示未知
        var sentenceIndex: Int
        var sentenceCount: Int
    }

    var bookTitle: String
    var coverSeed: Int
    var coverJPEG: Data?
}

/// 封面缩略图口径（D-111）：Live Activity 内容有
/// 尺寸上限，封面压到小图并限字节，超限不用图
/// 走占位，不让 Activity 请求因过大失败。
enum ListeningCoverPolicy {
    static let maxBytes = 3000
    static let width = 54.0
    static let height = 72.0

    static func accepted(_ data: Data?) -> Data? {
        guard let data, !data.isEmpty,
              data.count <= maxBytes else { return nil }
        return data
    }

    /// 默认封面色板（与书架 BookCoverView 同六色，
    /// RGB 分量共享给小组件占位）
    static let palette: [(r: Double, g: Double, b: Double)] = [
        (0.13, 0.42, 0.33), (0.55, 0.25, 0.20),
        (0.20, 0.30, 0.55), (0.85, 0.72, 0.45),
        (0.35, 0.25, 0.45), (0.25, 0.25, 0.27),
    ]

    static func paletteIndex(seed: Int) -> Int {
        abs(seed) % palette.count
    }
}
