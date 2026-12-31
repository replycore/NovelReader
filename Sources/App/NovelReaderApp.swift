import SwiftUI
import UIKit

/// 方向锁定（D-88）：系统问窗口支持方向时按当前档答，
/// 改档经 OrientationLockApplier 请求几何更新当场转。
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        OrientationLock.mirrored.mask
    }
}

@main
struct NovelReaderApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self)
    private var appDelegate
    @StateObject private var store = LibraryStore()
    @StateObject private var ttsPlayer = AzureTTSPlayer()
    /// 灵动岛/锁屏听书同步（D-111）
    @StateObject private var liveActivity =
        ListeningLiveActivityManager()
    /// 听书位置实时记录（D-136）：App 层订阅播放器，
    /// 后台/首页/锁屏都实时落盘，不依赖视图存活
    @StateObject private var positionRecorder =
        ListeningPositionRecorder()
    /// 跨章连续朗读协调器（D-159）：App 层持有，
    /// 退首页/后台听完整章也续下一章，不靠阅读页存活
    @StateObject private var continuousCoordinator =
        ContinuousChapterCoordinator()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            // 冷启动直达阅读页（D-118）：store 在首帧前
            // 已同步载入，目标在此算好注入 HomeView
            // 初始导航状态，首帧即阅读页不闪首页；
            // 关开关/无目标传 nil 停首页
            HomeView(initialAutoReadEntry:
                AutoReadOnLaunchPolicy.target(
                    enabled: store.ttsSettings.autoReadOnLaunch,
                    history: store.listeningHistory,
                    books: store.books))
                .environmentObject(store)
                .environmentObject(ttsPlayer)
                // D-148：设置页弱引用取播放器不订阅发布
                .environment(\.ttsPlayerReference,
                             TTSPlayerReference(ttsPlayer))
                .environmentObject(liveActivity)
                .environmentObject(continuousCoordinator)
                // 外观三档（D-41 撤 D-33 锁定浅色）：跟随系统（nil）/
                // 浅色/深色，用户在设置页选，默认跟随系统。各页已
                // 语义化配色，深色下不再白底白字；阅读页深色自动
                // 夜间见 ReaderSettings.displaySettings。
                .preferredColorScheme(store.appearanceMode.colorScheme)
                // 后台播放开关真接线（D-40）：关=进后台自动暂停；
                // 开=不暂停，容器内取决于宿主保活
                .onChange(of: scenePhase) { _, phase in
                    DebugLog.log("app", "scene_phase",
                        "phase=\(phase)")
                    if phase == .background {
                        // 进后台先刷当前位置（D-136）
                        store.flushListeningHistory()
                        ttsPlayer.handleEnterBackground(
                            backgroundPlaybackEnabled: store.ttsSettings.backgroundPlayback,
                            action: store.ttsSettings.backgroundPauseAction)
                    }
                }
                .task {
                    DebugLog.log("app", "launch",
                        DebugLog.appVersionDetail)
                    liveActivity.bind(player: ttsPlayer,
                                      store: store)
                    positionRecorder.bind(player: ttsPlayer,
                                          store: store)
                    continuousCoordinator.bind(
                        player: ttsPlayer, store: store)
                }
                // 灵动岛/锁屏点按（D-111）：进全屏听书，
                // 首页/阅读页按当前所在页接（阅读页优先）
                .onOpenURL { url in
                    if url.scheme == "novelreader",
                       url.host == "listening" {
                        NotificationCenter.default.post(
                            name: .openFullscreenListening,
                            object: nil)
                        return
                    }
                    // 打开方式导入（D-130）：文件 App/微信
                    // 「用书房打开」送来的文件 URL 转首页
                    // 走现有导入确认队列；不支持扩展名
                    // 也送过去由导入管线明确报错，不静默
                    if url.isFileURL {
                        NotificationCenter.default.post(
                            name: .openDocumentImport,
                            object: url)
                    }
                }
        }
    }
}
