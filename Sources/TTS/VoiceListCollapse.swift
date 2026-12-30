import Foundation

/// 音色列表折叠口径（D-147）：导入配置/离线系统
/// 音色多时平铺占满听书页。默认折叠只显当前音色，
/// 手动展开选音色/星标收藏，再手动折叠；音色少
/// （<=3）默认展开，省一次点击。手动状态只记本次
/// 页面生命周期，不落盘——每次进听书页按默认口径，
/// 长列表不占屏。
enum VoiceListCollapsePolicy {
    /// 不超过此数默认展开
    static let autoExpandThreshold = 3

    static func defaultExpanded(count: Int) -> Bool {
        count <= autoExpandThreshold
    }

    /// manual 为 nil 表示用户还没手动切换，用默认口径
    static func isExpanded(manual: Bool?, count: Int) -> Bool {
        manual ?? defaultExpanded(count: count)
    }

    /// 折叠头右侧摘要：当前音色 + 总数。
    /// 当前音色为空（未选/列表空）时只显总数，
    /// 不编造当前音色。
    static func summary(currentDisplay: String?,
                        count: Int) -> String {
        let current = currentDisplay?
            .trimmingCharacters(in: .whitespaces)
        if let current, !current.isEmpty {
            return "\(current) · \(count) 个"
        }
        return "\(count) 个音色"
    }
}
