import Combine
import Foundation

/// 听书位置实时记录判定（D-136）纯逻辑：同一
/// 书+章+句不重复记；段变化才更新阅读进度。
enum ListeningPositionPolicy {
    struct Key: Equatable {
        var bookID: UUID
        var chapterIndex: Int
        var sentenceIndex: Int
    }

    static func shouldRecord(key: Key, last: Key?) -> Bool {
        key != last
    }

    /// 历史落盘节流：距上次落盘够间隔立即写，
    /// 否则等尾随合并；暂停/停止/进后台强制刷。
    static func shouldSaveNow(lastSaveAt: Date?, now: Date,
                              interval: TimeInterval = 2) -> Bool {
        guard let lastSaveAt else { return true }
        return now.timeIntervalSince(lastSaveAt) >= interval
    }

    /// 停止后恢复句位（D-160）：待播句位（冷启动
    /// 定位/手动停止时捕获的当前句）优先；无待播
    /// 时回落听书历史同书同章句位（首页/听书页/
    /// 全屏等不经阅读页停止入口停的，历史由记录器
    /// 逐句落盘仍是对的）；历史章与当前章不同不
    /// 套用（手动翻到别章回章首，不播错章句位）。
    /// 旧实现只认待播句位、缺省 0：待播句位冷
    /// 启动用一次即清，停止后点球重播恒回章首。
    static func resumeSentence(pending: Int?,
                               history: [ListeningHistoryEntry],
                               bookID: UUID,
                               chapterIndex: Int) -> Int {
        if let pending, pending >= 0 { return pending }
        if let entry = history.first(where: {
            $0.bookID == bookID
                && $0.chapterIndex == chapterIndex
        }) {
            return max(entry.sentenceIndex, 0)
        }
        return 0
    }

    /// 手动停止时捕获待播句位：仅当停止的正是
    /// 本书当前阅读章且句位有效；别书/别章停止
    /// 不写本页待播（恢复走历史同章判定）。
    static func capturedPendingOnStop(
        playerBookID: UUID?, playerChapterIndex: Int,
        playerSentenceIndex: Int, bookID: UUID,
        chapterIndex: Int) -> Int? {
        guard playerBookID == bookID,
              playerChapterIndex == chapterIndex,
              playerSentenceIndex >= 0 else { return nil }
        return playerSentenceIndex
    }
}

/// 听书位置实时记录器（D-136）：绑在 App 层订阅
/// 播放器句下标，不依赖任何视图。旧实现句级记录
/// 只挂 ReaderView.onChange——后台 scene 不活跃时
/// SwiftUI 视图更新不保证执行，退回首页后阅读页
/// 更已销毁，首页快速朗读则根本没有句级记录，
/// 只有起播/跨章章首一条；后台听多章后停止、
/// 被杀，冷启动只能回到旧位置。记录器在播放器
/// 每句变化时同步记历史（章+句+段）并更新书籍
/// 阅读进度，暂停/停止/失败时强制刷盘，后台
/// 跨章、锁屏停止、睡眠定时停都落到当前句。
@MainActor
final class ListeningPositionRecorder: ObservableObject {
    private var cancellables: Set<AnyCancellable> = []
    private var bound = false
    private var lastKey: ListeningPositionPolicy.Key?
    private var lastProgressKey: String?

    func bind(player: AzureTTSPlayer, store: LibraryStore) {
        guard !bound else { return }
        bound = true
        Publishers.CombineLatest4(
            player.$state, player.$currentSentenceIndex,
            player.$currentBookID, player.$currentChapterIndex)
            .sink { [weak self, weak player, weak store] _ in
                guard let self, let player, let store else { return }
                self.sync(player: player, store: store)
            }
            .store(in: &cancellables)
    }

    private func sync(player: AzureTTSPlayer,
                      store: LibraryStore) {
        // 暂停/停止/失败：把已记位置强制刷盘，
        // 防停播后进程被挂起/杀掉丢尾随合并那一笔
        if player.state == .paused || player.state == .idle {
            store.flushListeningHistory()
        }
        if case .failed = player.state {
            store.flushListeningHistory()
        }
        guard player.isActive, !player.isPreviewPlayback,
              let bookID = player.currentBookID,
              player.currentChapterIndex >= 0,
              player.currentSentenceIndex >= 0,
              player.sentences.indices
                .contains(player.currentSentenceIndex),
              let book = store.books.first(
                where: { $0.id == bookID })
        else {
            if !player.isActive { lastKey = nil }
            return
        }
        let key = ListeningPositionPolicy.Key(
            bookID: bookID,
            chapterIndex: player.currentChapterIndex,
            sentenceIndex: player.currentSentenceIndex)
        guard ListeningPositionPolicy.shouldRecord(
            key: key, last: lastKey) else { return }
        lastKey = key
        let paragraph = player.paragraphIndices.indices
            .contains(key.sentenceIndex)
            && player.paragraphIndices[key.sentenceIndex] >= 0
            ? player.paragraphIndices[key.sentenceIndex] : nil
        store.recordListening(
            book: book, chapterIndex: key.chapterIndex,
            chapterTitle: player.nowPlayingChapter,
            sentenceIndex: key.sentenceIndex,
            sentenceExcerpt: player.sentences[key.sentenceIndex],
            paragraphIndex: paragraph)
        // 书籍阅读进度同实时跟：冷启动无历史时也落
        // 当前章段，不再停在进后台前的位置。段未变
        // 不重复写 library.json
        let progressKey = "\(bookID)|\(key.chapterIndex)"
            + "|\(paragraph ?? 0)"
        if progressKey != lastProgressKey {
            lastProgressKey = progressKey
            store.updateProgress(
                bookID: bookID, chapter: key.chapterIndex,
                paragraph: paragraph ?? 0)
        }
    }
}
