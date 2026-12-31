import SwiftUI

/// 降级本地语音状态文案（D-157）：各处状态
/// 显示同口径——首页悬浮球面板、书内悬浮球
/// 面板、全屏听书、听书配置页。整句可点，
/// 点按立即强制重试网络（同手动恢复口径，
/// D-151），不等退避/探活轮询自动切回。
/// 未降级不显示，不占位。
struct FallbackRetryStatusView: View {
    @ObservedObject var player: AzureTTSPlayer
    var tint: Color = .accentColor

    var body: some View {
        if player.isNetworkFallbackOffline {
            Button {
                player.retryOnlineNow()
            } label: {
                Label(NetworkFallbackPolicy.fallbackStatusText,
                      systemImage: "arrow.clockwise")
                    .font(.caption2)
                    .underline()
                    .multilineTextAlignment(.leading)
            }
            .buttonStyle(.plain)
            .foregroundStyle(tint)
            .accessibilityHint("立即尝试恢复在线合成")
        }
    }
}
