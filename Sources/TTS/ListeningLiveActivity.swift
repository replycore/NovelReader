import ActivityKit
import Combine
import Foundation
import UIKit

extension Notification.Name {
    /// 灵动岛/锁屏点按进全屏听书（D-111）
    static let openFullscreenListening =
        Notification.Name("openFullscreenListening")
}

/// 听书 Live Activity 同步（D-111）：播放器状态变化
/// 即同步灵动岛/锁屏——朗读中/暂停显示封面+书名
/// 章名+播放状态，停止/试听结束即收。换书重建
/// （封面/书名在 Attributes 静态区）。系统未授权
/// Live Activity 时静默不显示（设置里可开），不打扰
/// 朗读主链。未签名包经侧载签名后扩展能否加载
/// 取决于签名工具对 appex 的处理，属实验结构。
@MainActor
final class ListeningLiveActivityManager: ObservableObject {
    private var cancellables: Set<AnyCancellable> = []
    private var bound = false
    private var currentBookTitle = ""

    func bind(player: AzureTTSPlayer, store: LibraryStore) {
        guard !bound else { return }
        bound = true
        Publishers.CombineLatest4(
            player.$state, player.$nowPlayingTitle,
            player.$nowPlayingChapter,
            player.$currentSentenceIndex)
            .debounce(for: .milliseconds(400),
                      scheduler: RunLoop.main)
            .sink { [weak self, weak player, weak store] _ in
                guard let self, let player, let store else { return }
                self.sync(player: player, store: store)
            }
            .store(in: &cancellables)
    }

    private func sync(player: AzureTTSPlayer,
                      store: LibraryStore) {
        guard ActivityAuthorizationInfo()
            .areActivitiesEnabled else { return }
        let activities = Activity<ListeningActivityAttributes>
            .activities
        guard player.isActive, !player.isPreviewPlayback,
              !player.nowPlayingTitle.isEmpty else {
            currentBookTitle = ""
            for activity in activities {
                Task { await activity.end(nil,
                                          dismissalPolicy: .immediate) }
            }
            return
        }
        let state = ListeningActivityAttributes.ContentState(
            chapterTitle: player.nowPlayingChapter,
            isPlaying: player.state == .playing
                || player.state == .synthesizing,
            sentenceIndex: max(player.currentSentenceIndex + 1, 0),
            sentenceCount: player.sentences.count)
        let content = ActivityContent(state: state,
                                      staleDate: nil)
        if player.nowPlayingTitle == currentBookTitle,
           let activity = activities.first {
            Task { await activity.update(content) }
            return
        }
        // 换书/首次：旧的先收，带新封面重建
        currentBookTitle = player.nowPlayingTitle
        for activity in activities {
            Task { await activity.end(nil,
                                      dismissalPolicy: .immediate) }
        }
        let book = player.currentBookID.flatMap { id in
            store.books.first { $0.id == id }
        }
        let attributes = ListeningActivityAttributes(
            bookTitle: player.nowPlayingTitle,
            coverSeed: book?.coverSeed ?? 0,
            coverJPEG: book.flatMap {
                Self.coverThumbnail(store: store, book: $0)
            })
        do {
            _ = try Activity.request(attributes: attributes,
                                     content: content,
                                     pushType: nil)
        } catch {
            // 授权/配额等失败不影响朗读，下次状态变化重试
            currentBookTitle = ""
        }
    }

    private static func coverThumbnail(store: LibraryStore,
                                       book: Book) -> Data? {
        guard let image = store.customCoverImage(for: book)
        else { return nil }
        let size = CGSize(width: ListeningCoverPolicy.width,
                          height: ListeningCoverPolicy.height)
        let renderer = UIGraphicsImageRenderer(size: size)
        let thumb = renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        return ListeningCoverPolicy.accepted(
            thumb.jpegData(compressionQuality: 0.55))
    }
}
