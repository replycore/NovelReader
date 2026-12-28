import ActivityKit
import Combine
import Foundation
import UIKit

extension Notification.Name {
    /// 灵动岛/锁屏点按进全屏听书（D-111）
    static let openFullscreenListening =
        Notification.Name("openFullscreenListening")
    /// 打开方式导入文件（D-130），object 为文件 URL
    static let openDocumentImport =
        Notification.Name("openDocumentImport")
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
    /// 判别诊断（D-112）：真机封面/灵动岛没生效时
    /// 在听书页高级区直接看卡在哪一环——未授权、
    /// 请求失败（含系统错误）、已启动但占位原因。
    /// 旧版三处全静默，无从判别。
    @Published private(set) var statusText = "未朗读"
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
            .sink { [weak self, weak player, weak store] _ in
                guard let self, let player, let store else { return }
                self.sync(player: player, store: store)
            }
            .store(in: &cancellables)
    }

    private func sync(player: AzureTTSPlayer,
                      store: LibraryStore) {
        guard ActivityAuthorizationInfo()
            .areActivitiesEnabled else {
            // 容器内运行/扩展未被系统注册、或系统设置
            // 关了实时活动，都会停在这一环
            statusText = "系统未授权实时活动（设置›书房›"
                + "实时活动；容器内运行或签名未含扩展时"
                + "系统不注册，也会停在这里）"
            return
        }
        let activities = Activity<ListeningActivityAttributes>
            .activities
        guard player.isActive, !player.isPreviewPlayback,
              !player.nowPlayingTitle.isEmpty else {
            statusText = "未朗读"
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
        let cover = book.flatMap {
            Self.coverThumbnail(store: store, book: $0)
        }
        let attributes = ListeningActivityAttributes(
            bookTitle: player.nowPlayingTitle,
            coverSeed: book?.coverSeed ?? 0,
            coverJPEG: cover?.data)
        do {
            _ = try Activity.request(attributes: attributes,
                                     content: content,
                                     pushType: nil)
            statusText = "已启动 · " + (cover?.note
                ?? "无自定义封面，色块首字占位")
        } catch {
            // 失败不影响朗读，下次状态变化重试；
            // 错误原文进诊断（D-112）不再静默
            statusText = "启动失败：\(error.localizedDescription)"
                + "（容器内运行/扩展未签名注册时常见）"
            currentBookTitle = ""
        }
    }

    /// 阶梯压缩（D-112）：逐档降质/缩小直到进
    /// 字节上限；note 说明封面档位或占位原因
    private static func coverThumbnail(
        store: LibraryStore, book: Book
    ) -> (data: Data?, note: String)? {
        guard let image = store.customCoverImage(for: book)
        else { return nil }
        var datas: [Data?] = []
        for step in ListeningCoverPolicy.ladder {
            let size = CGSize(width: step.width,
                              height: step.height)
            let renderer = UIGraphicsImageRenderer(size: size)
            let thumb = renderer.image { _ in
                image.draw(in: CGRect(origin: .zero,
                                      size: size))
            }
            datas.append(thumb.jpegData(
                compressionQuality: step.quality))
            if let last = datas.last ?? nil,
               last.count <= ListeningCoverPolicy.maxBytes {
                break
            }
        }
        guard let index = ListeningCoverPolicy.pickLadder(
            sizes: datas.map { $0?.count }),
              let data = datas[index] else {
            return (nil, "封面压缩后仍超 "
                    + "\(ListeningCoverPolicy.maxBytes) 字节，"
                    + "色块首字占位")
        }
        return (data, "封面图 \(data.count) 字节")
    }
}
