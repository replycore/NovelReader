import Foundation

/// 跨章续读判定（D-159）纯逻辑：远程 play/toggle
/// 到达时按播放器状态决定动作。暂停=续播本句；
/// 章末自然播完停在 idle 但书/章身份保留=续下一章；
/// 其余（在播/合成中/无保留身份）不动作。
enum RemoteResumePolicy {
    enum Action: Equatable {
        case resume, continueNextChapter, ignore
    }

    static func action(isPaused: Bool, isIdle: Bool,
                       hasRetainedBook: Bool) -> Action {
        if isPaused { return .resume }
        if isIdle, hasRetainedBook {
            return .continueNextChapter
        }
        return .ignore
    }
}

/// 跨章连续朗读协调器（D-159）：绑 App 层，不依赖
/// 阅读页/首页视图存活。旧实现回调挂 ReaderView，
/// onDisappear 作废 token——退回首页/后台听完整章
/// 后不续下一章（srv 2026-12-31 日志：第 651 章
/// 71 句自然播完 chapter_natural_finish 后无续章，
/// 无中断/远程停止/路由/错误，停止来源即此）。
/// 协调器持有书/章/按章睡眠剩余，章末按
/// SleepChapterPolicy 判定（面包屑记录判定输入，
/// 不再静默 return 无从判别），等待章节停顿后
/// 后台加载下一章句计划续播并重新武装；阅读页
/// 在场时经 player.currentChapterIndex 变化同步翻章。
/// 章末停住（连续关/按章睡眠到章/最后一章）时
/// 保留武装：耳机/锁屏 play 经
/// onRemoteResumeWhenIdle 手动续下一章（最后一章
/// 重播本章），手动停止清身份后不再响应。
@MainActor
final class ContinuousChapterCoordinator: ObservableObject {
    private weak var player: AzureTTSPlayer?
    private weak var store: LibraryStore?
    private var token = 0
    private var pendingTask: Task<Void, Never>?
    private var armedBookID: UUID?
    private var armedChapterIndex = -1
    private var sleepRemaining: Int?

    func bind(player: AzureTTSPlayer, store: LibraryStore) {
        self.player = player
        self.store = store
    }

    /// 起播后武装（阅读页/首页同口径）：登记本章
    /// 自然播完回调与 idle 远程续播入口。手动重播
    /// 再次 arm 覆盖旧登记，token 作废旧等待。
    func arm(bookID: UUID, chapterIndex: Int,
             sleepRemaining: Int?) {
        guard let player else { return }
        token += 1
        pendingTask?.cancel()
        pendingTask = nil
        armedBookID = bookID
        armedChapterIndex = chapterIndex
        self.sleepRemaining = sleepRemaining
        let armedToken = token
        player.onNaturalFinish = { [weak self] in
            self?.chapterFinished(token: armedToken)
        }
        player.onRemoteResumeWhenIdle = { [weak self] in
            self?.remoteResumeWhenIdle(token: armedToken)
                ?? false
        }
    }

    /// 朗读中改按章睡眠：剩余章数以当前章重计，
    /// 同步协调器登记（阅读页 onChange 调用）。
    func updateSleepRemaining(_ remaining: Int?) {
        sleepRemaining = remaining
    }

    private func chapterFinished(token armedToken: Int) {
        guard armedToken == token, let player, let store,
              let bookID = armedBookID else { return }
        let finished = armedChapterIndex
        // 章数未知时先按有下一章判定，加载后核实；
        // 判定面包屑恒记录，日志可判别停因
        Task { @MainActor in
            guard let book = store.books.first(
                where: { $0.id == bookID }) else { return }
            let chapters = await store.chaptersAsync(for: book)
            guard armedToken == token else { return }
            let decision = SleepChapterPolicy
                .afterChapterFinished(
                    remaining: sleepRemaining,
                    continuousEnabled:
                        store.ttsSettings.continuousChapter,
                    hasNext: finished + 1 < chapters.count)
            DebugLog.log("play", "chapter_continue_decision",
                "finished=\(finished) chapters=\(chapters.count) "
                + "continuous=\(store.ttsSettings.continuousChapter) "
                + "remaining=\(sleepRemaining.map(String.init) ?? "-") "
                + "continue=\(decision.shouldContinue)")
            guard decision.shouldContinue else { return }
            let pauseMs = ContinuousChapterPolicy.pauseMs(
                settings: store.ttsSettings)
            pendingTask = Task { @MainActor in
                if pauseMs > 0 {
                    try? await Task.sleep(
                        nanoseconds: UInt64(pauseMs)
                            * 1_000_000)
                }
                guard !Task.isCancelled,
                      armedToken == token else { return }
                pendingTask = nil
                // 等待中手动停止/改播别书：身份已变不续
                guard player.state == .idle,
                      player.currentBookID == bookID,
                      player.currentChapterIndex == finished
                else {
                    DebugLog.log("play",
                        "chapter_continue_aborted",
                        "state=\(player.state)")
                    return
                }
                startChapter(book: book, chapters: chapters,
                             index: finished + 1,
                             remaining: decision.remaining)
            }
        }
    }

    /// 章末停住后耳机/锁屏 play：手动续下一章
    /// （最后一章重播本章），按章睡眠按设置重计。
    private func remoteResumeWhenIdle(token armedToken: Int)
        -> Bool {
        guard armedToken == token, let player, let store,
              let bookID = armedBookID,
              player.currentBookID == bookID else {
            return false
        }
        let finished = armedChapterIndex
        Task { @MainActor in
            guard let book = store.books.first(
                where: { $0.id == bookID }) else { return }
            let chapters = await store.chaptersAsync(for: book)
            guard armedToken == token,
                  player.state == .idle,
                  player.currentBookID == bookID else { return }
            let next = finished + 1 < chapters.count
                ? finished + 1 : finished
            DebugLog.log("remote", "idle_resume_continue",
                "finished=\(finished) next=\(next)")
            startChapter(
                book: book, chapters: chapters, index: next,
                remaining: SleepChapterPolicy.initialRemaining(
                    sleepChapters:
                        store.ttsSettings.sleepChapters))
        }
        return true
    }

    /// 与阅读页 playChapter/首页 playQuickChapter
    /// 同口径建句计划起播：正文替换、按段跳过
    /// （简繁+替换显示文本判定）、过滤/规则/引擎。
    private func startChapter(book: Book,
                              chapters: [Chapter],
                              index: Int,
                              remaining: Int?) {
        guard let player, let store,
              chapters.indices.contains(index) else { return }
        let chapter = chapters[index]
        let settings = store.effectiveSettings(bookID: book.id)
        var planChapter = chapter
        planChapter.title = TextRuleEngine.applyReplacements(
            chapter.title, rules: store.replacementRules,
            bookID: book.id)
        planChapter.paragraphs = chapter.paragraphs.map {
            TextRuleEngine.applyReplacements(
                $0, rules: store.replacementRules,
                bookID: book.id)
        }
        let skipped: Set<Int>
        if store.paragraphSkipRules.contains(
            where: { $0.applies(to: book.id) }) {
            skipped = ParagraphSkipEngine.skippedIndices(
                paragraphs: chapter.paragraphs.map {
                    TextRuleEngine.applyReplacements(
                        ChineseConverter.convert(
                            $0, traditional: settings.traditional),
                        rules: store.replacementRules,
                        bookID: book.id)
                },
                rules: store.paragraphSkipRules,
                bookID: book.id).skip
        } else {
            skipped = []
        }
        let plan = ChapterSentencePlanner.plan(
            chapter: planChapter, settings: store.ttsSettings,
            rules: store.filterRules, skippedParagraphs: skipped)
        guard !plan.sentences.isEmpty else {
            DebugLog.log("play", "chapter_continue_empty",
                "index=\(index)")
            return
        }
        player.play(sentences: plan.sentences, from: 0,
                    settings: store.ttsSettings,
                    title: book.title,
                    chapterTitle: chapter.title,
                    pauseOverrides: plan.pauseOverrides,
                    dialogueFlags: plan.dialogueFlags,
                    nrsConfig: store.selectedNRSConfig,
                    pronunciationRules: TextRuleEngine
                        .applicablePronunciations(
                            store.pronunciationRules,
                            bookID: book.id),
                    resetSleepTimer: false,
                    isFinalSleepChapter: remaining == 1,
                    bookID: book.id, chapterIndex: index,
                    paragraphIndices: plan.paragraphIndices)
        arm(bookID: book.id, chapterIndex: index,
            sleepRemaining: remaining)
    }
}
