import SwiftUI

@main
struct NovelReaderApp: App {
    @StateObject private var store = LibraryStore()
    @StateObject private var ttsPlayer = AzureTTSPlayer()

    var body: some Scene {
        WindowGroup {
            HomeView()
                .environmentObject(store)
                .environmentObject(ttsPlayer)
        }
    }
}
