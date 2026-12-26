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

    /// 封面压缩阶梯（D-112）：54x72 q0.55 细节封面
    /// 常超 3000 字节上限，旧版一超就丢图走占位
    /// （真机「封面没生效」嫌疑一）。逐档降质/缩小
    /// 直到进上限，保住真封面。
    static let ladder: [(width: Double, height: Double,
                         quality: Double)] = [
        (54, 72, 0.55), (54, 72, 0.35), (45, 60, 0.40),
        (36, 48, 0.40), (30, 40, 0.35),
    ]

    /// 按阶梯产出字节数选档：首个进上限者；
    /// 全超限返回 nil（走占位并报诊断）
    static func pickLadder(sizes: [Int?]) -> Int? {
        for (index, size) in sizes.enumerated() {
            if let size, size > 0, size <= maxBytes {
                return index
            }
        }
        return nil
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
