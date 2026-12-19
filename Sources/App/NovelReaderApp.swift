import SwiftUI

@main
struct NovelReaderApp: App {
    @StateObject private var store = LibraryStore()
    @StateObject private var ttsPlayer = AzureTTSPlayer()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            HomeView()
                .environmentObject(store)
                .environmentObject(ttsPlayer)
                // 全局锁定浅色（D-33）：首页浅米底硬编码+语义文字色，
                // 系统深色下文字变白成白底白字。阅读主题/自定义色/夜间
                // 纯黑均显式指定颜色，不受此锁定影响。
                .preferredColorScheme(.light)
                // 后台播放开关真接线（D-40）：关=进后台自动暂停；
                // 开=不暂停，容器内取决于宿主保活
                .onChange(of: scenePhase) { _, phase in
                    if phase == .background {
                        ttsPlayer.handleEnterBackground(
                            backgroundPlaybackEnabled: store.ttsSettings.backgroundPlayback)
                    }
                }
        }
    }
}
