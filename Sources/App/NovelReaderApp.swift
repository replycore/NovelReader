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
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            HomeView()
                .environmentObject(store)
                .environmentObject(ttsPlayer)
                // 外观三档（D-41 撤 D-33 锁定浅色）：跟随系统（nil）/
                // 浅色/深色，用户在设置页选，默认跟随系统。各页已
                // 语义化配色，深色下不再白底白字；阅读页深色自动
                // 夜间见 ReaderSettings.displaySettings。
                .preferredColorScheme(store.appearanceMode.colorScheme)
                // 后台播放开关真接线（D-40）：关=进后台自动暂停；
                // 开=不暂停，容器内取决于宿主保活
                .onChange(of: scenePhase) { _, phase in
                    if phase == .background {
                        ttsPlayer.handleEnterBackground(
                            backgroundPlaybackEnabled: store.ttsSettings.backgroundPlayback,
                            action: store.ttsSettings.backgroundPauseAction)
                    }
                }
        }
    }
}
