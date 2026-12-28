import SwiftUI

/// 开发者模式入口判定（D-124/D-129）：设置页版本号
/// 连点五次进入；两次点按间隔超 2 秒重新计数，防
/// 日常误触累计。开启只在本次 App 生命周期有效
/// （进程内存标记，不落盘）：本次运行内设置页常显
/// 「开发者模式」入口，杀进程/重启后隐藏，须连点
/// 五次重新开启。模拟断网等开发者项集中在单独
/// 页面，不再混在听书高级区。
enum DeveloperModePolicy {
    static let requiredTaps = 5
    static let tapWindowSeconds: TimeInterval = 2

    /// 旧版（D-124）持久化键，D-129 起不再读取，
    /// 设置页出现时清掉残留，避免误以为仍持久化。
    static let legacyPersistedKey = "developerModeEnabled"

    /// 本次生命周期是否已开启：静态变量随进程生灭，
    /// 重启自动回 false，不写 UserDefaults/文件。
    static var isUnlockedThisLaunch = false

    static func unlockForThisLaunch() {
        isUnlockedThisLaunch = true
    }

    static func clearLegacyPersistedFlag(
        defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: legacyPersistedKey)
    }

    /// 返回新计数与是否达成进入：间隔超窗从 1 重数，
    /// 达成五次返回 0（下次重新计数）。
    static func registerTap(count: Int, lastTapAt: Date?,
                            now: Date) -> (count: Int, unlocked: Bool) {
        let withinWindow = lastTapAt.map {
            now.timeIntervalSince($0) <= tapWindowSeconds
        } ?? false
        let next = withinWindow ? count + 1 : 1
        if next >= requiredTaps { return (0, true) }
        return (next, false)
    }
}

/// 开发者模式单独页面（D-124）：模拟断网等测试项
/// 集中于此。提示音量是用户设置，仍在听书高级区。
struct DeveloperModeView: View {
    @EnvironmentObject private var ttsPlayer: AzureTTSPlayer

    var body: some View {
        Form {
            Section("网络测试") {
                Toggle("模拟断网", isOn: Binding(
                    get: { ttsPlayer.simulateNetworkOutage },
                    set: { ttsPlayer.setSimulateNetworkOutage($0) }))
                Text("测网络波动降级用：朗读中打开，后续合成强制"
                     + "网络失败、缓存只留当前起 4 句，走最后一句"
                     + "缓存混音提醒→本地语音接读；关掉即模拟恢复，"
                     + "缓存补满提前缓存字数后下一句恢复在线。"
                     + "不持久化，重启自动关；测完记得关。")
                    .font(.caption2).foregroundStyle(.secondary)
                if ttsPlayer.simulateNetworkOutage {
                    Text(ttsPlayer.isNetworkFallbackOffline
                         ? "模拟断网中 · 已降级本地语音，关开关模拟恢复"
                         : "模拟断网中 · 缓存播完将降级本地语音")
                        .font(.caption2).foregroundStyle(.orange)
                }
            }
        }
        .denseSettingsForm()
        .navigationTitle("开发者模式")
        .navigationBarTitleDisplayMode(.inline)
    }
}
