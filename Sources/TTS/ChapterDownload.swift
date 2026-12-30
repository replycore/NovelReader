import Foundation
import UIKit

// MARK: - 整章/多章预合成下载（D-131，审计 P1-1）
//
// 提前把本章/后续 N 章逐句合成落盘，离线听时播放
// 直接命中同一 cache key。句计划与播放同源
// （ChapterSentencePlanner：过滤/多音字/韵律/对话
// 音色），合成走 AzureTTSPlayer.synthesize 同一入口
// （引擎/仅 WiFi/重试退避同口径），音频存现有
// TTSAudioCache 目录并钉住豁免过期/容量/清除缓存。
// 状态记录持久化，重启可见已下载/失败可续下；
// 下载队列独立于页面，后台继续（后台任务断言争取
// 时间，进程被系统挂起/杀掉后重启显示中断可续下）。

/// 一章下载状态记录（持久化）。keys 为下载时音色/
// 设置指纹下的逐句 cache key（与句序等长，重复句
// 重复键）；pinnedKeys 为历次下载钉住键并集（换
// 音色重下后旧键仍钉住，删除下载一并释放）。
struct ChapterDownloadRecord: Codable, Equatable, Identifiable {
    enum State: String, Codable, Equatable {
        case queued, downloading, completed, failed
    }
    var bookID: UUID
    var chapterIndex: Int
    var bookTitle: String
    var chapterTitle: String
    var keys: [String]
    var pinnedKeys: [String]
    var fingerprint: String
    var state: State
    var doneCount: Int
    var failureMessage: String?
    var updatedAt: Date

    var id: String { Self.makeID(bookID: bookID,
                                 chapterIndex: chapterIndex) }
    var totalCount: Int { keys.count }
    static func makeID(bookID: UUID, chapterIndex: Int) -> String {
        "\(bookID.uuidString)-\(chapterIndex)"
    }
}

/// 界面展示状态（由记录+当前合成指纹派生，纯函数）
enum ChapterDownloadStatus: Equatable {
    case notDownloaded
    case queued(done: Int, total: Int)
    case downloading(done: Int, total: Int, waitingWiFi: Bool)
    /// staleVoice：已下载但当前音色/引擎/读音已变，
    /// 播放不会命中这批音频，需重下才算当前音色已下载
    case downloaded(total: Int, staleVoice: Bool)
    case failed(message: String, done: Int, total: Int)
    case deleting

    var isActive: Bool {
        switch self {
        case .queued, .downloading: return true
        default: return false
        }
    }
    var label: String {
        switch self {
        case .notDownloaded: return "未下载"
        case .queued(let done, let total):
            return "排队中 \(done)/\(total) 句"
        case .downloading(let done, let total, let waiting):
            return waiting
                ? "等待 WiFi \(done)/\(total) 句"
                : "下载中 \(done)/\(total) 句"
        case .downloaded(_, let stale):
            return stale ? "已下载·音色已变需重下" : "已下载"
        case .failed(_, let done, let total):
            return done > 0
                ? "下载失败 \(done)/\(total) 句" : "下载失败"
        case .deleting: return "删除中…"
        }
    }
}

enum ChapterDownloadPolicy {
    static let offlineMessage =
        "离线语音在本机直接合成、无需下载，也不能预下载；"
        + "切换到 Azure 或导入引擎后可提前下载章节离线听。"
    static let interruptedMessage =
        "上次下载中断，可继续下载（已合成的句子不会重复合成）"
    static let cancelledMessage = "已取消下载，可继续下载或删除"

    /// 「本章起 N 章」章下标（夹到书末，start 越界为空）
    static func chapterIndices(start: Int, count: Int,
                               totalChapters: Int) -> [Int] {
        guard totalChapters > 0, count > 0,
              start >= 0, start < totalChapters else { return [] }
        return Array(start..<min(start + count, totalChapters))
    }

    static func progressFraction(done: Int, total: Int) -> Double {
        total > 0 ? min(max(Double(done) / Double(total), 0), 1) : 0
    }

    /// 状态派生（纯函数）：currentFingerprint 为当前
    /// 音色/引擎/读音指纹，nil 表示调用方未提供、
    /// 不判音色已变。
    static func status(record: ChapterDownloadRecord?,
                       currentFingerprint: String?,
                       waitingWiFi: Bool = false,
                       isDeleting: Bool = false)
        -> ChapterDownloadStatus {
        guard let record else { return .notDownloaded }
        if isDeleting { return .deleting }
        let done = min(max(record.doneCount, 0), record.totalCount)
        switch record.state {
        case .queued:
            return .queued(done: done, total: record.totalCount)
        case .downloading:
            return .downloading(done: done,
                                total: record.totalCount,
                                waitingWiFi: waitingWiFi)
        case .completed:
            let stale = currentFingerprint.map {
                $0 != record.fingerprint
            } ?? false
            return .downloaded(total: record.totalCount,
                               staleVoice: stale)
        case .failed:
            return .failed(
                message: record.failureMessage ?? "下载失败",
                done: done, total: record.totalCount)
        }
    }

    /// 删除一章时可真正删文件/解钉的键：与其它下载章
    /// 共用的键（同句同音色跨章/跨书同键）必须保留，
    /// 否则删一章毁另一章已下载音频。
    static func exclusiveKeys(
        of record: ChapterDownloadRecord,
        others: [ChapterDownloadRecord]) -> Set<String> {
        let shared = Set(others.flatMap(\.pinnedKeys))
        return Set(record.pinnedKeys).subtracting(shared)
    }

    /// 非可重试失败（密钥/配置类）停整队：后续章同因
    /// 必失败，逐章重试只浪费配额与时间；可重试失败
    /// （网络/限流耗尽重试后）只失败本章、继续下一章。
    static func shouldStopQueue(retryable: Bool) -> Bool {
        !retryable
    }
}

/// 一章下载请求：句计划由调用方按播放同口径构造
/// （替换/过滤/按段跳过/韵律/对话标记），管理器只
/// 负责排队合成落盘。
struct ChapterDownloadRequest: Equatable {
    var bookID: UUID
    var bookTitle: String
    var chapterIndex: Int
    var chapterTitle: String
    var sentences: [String]
    var dialogueFlags: [Bool]

    init(bookID: UUID, bookTitle: String, chapterIndex: Int,
         chapterTitle: String, sentences: [String],
         dialogueFlags: [Bool] = []) {
        self.bookID = bookID
        self.bookTitle = bookTitle
        self.chapterIndex = chapterIndex
        self.chapterTitle = chapterTitle
        self.sentences = sentences
        // 对话标记与句数对齐，缺位按旁白
        self.dialogueFlags = sentences.indices.map {
            dialogueFlags.indices.contains($0)
                ? dialogueFlags[$0] : false
        }
    }

    var id: String {
        ChapterDownloadRecord.makeID(bookID: bookID,
                                     chapterIndex: chapterIndex)
    }
}

@MainActor
final class ChapterDownloadManager: ObservableObject {
    static let shared = ChapterDownloadManager()

    @Published private(set) var records:
        [String: ChapterDownloadRecord] = [:]
    /// 正在下载的章 id（排队章不在内）
    @Published private(set) var activeID: String?
    /// 仅 WiFi 已开且当前非 WiFi，下载暂停等待
    /// （不走蜂窝、不失败，连上 WiFi 自动继续）
    @Published private(set) var waitingForWiFi = false
    @Published private(set) var deletingIDs: Set<String> = []
    /// 各书已下载占用字节（完成/删除/启动时刷新，
    /// 不随逐批进度反复扫盘）
    @Published private(set) var bytesByBook: [UUID: Int64] = [:]
    /// 仅 WiFi 开关的最新值（界面变更时同步）：下载
    /// 中途关掉即可解除等待，不必取消重下。nil=用
    /// 入队时设置快照。
    var wifiOnlyOverride: Bool?

    typealias Synthesizer = @Sendable (
        String, TTSSettings, NRSConfig?, [PronunciationRule])
        async -> AzureTTSPlayer.SynthesisOutcome

    private struct Job {
        var request: ChapterDownloadRequest
        var settings: TTSSettings
        var nrsConfig: NRSConfig?
        var pronunciation: [PronunciationRule]
        var keys: [String]
        var fingerprint: String
        var id: String { request.id }
    }

    private enum ChapterOutcome {
        case completed
        case failed(message: String, retryable: Bool)
        case cancelled
    }

    private let directory: URL
    private let synthesizer: Synthesizer
    private let isWiFi: @Sendable () -> Bool
    private var queue: [Job] = []
    private var queueTask: Task<Void, Never>?
    private var chapterTask: Task<ChapterOutcome, Never>?
    private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid

    private var recordsFileURL: URL {
        directory.appendingPathComponent("records.json")
    }

    init(directory: URL? = nil,
         synthesizer: Synthesizer? = nil,
         isWiFi: (@Sendable () -> Bool)? = nil) {
        self.directory = directory ?? {
            let base = FileManager.default.urls(
                for: .applicationSupportDirectory,
                in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            return base.appendingPathComponent(
                "TTSDownloads", isDirectory: true)
        }()
        self.synthesizer = synthesizer ?? { sentence, settings,
            config, pronunciation in
            await AzureTTSPlayer.synthesize(
                sentence: sentence, settings: settings,
                nrsConfig: config, pronunciation: pronunciation,
                pinnedStore: true, logContext: "download")
        }
        self.isWiFi = isWiFi ?? {
            NetworkReachability.shared.isWiFi
        }
        NetworkReachability.shared.start()
        loadRecords()
    }

    // MARK: - 查询

    func record(bookID: UUID, chapterIndex: Int)
        -> ChapterDownloadRecord? {
        records[ChapterDownloadRecord.makeID(
            bookID: bookID, chapterIndex: chapterIndex)]
    }

    func status(bookID: UUID, chapterIndex: Int,
                currentFingerprint: String?)
        -> ChapterDownloadStatus {
        let record = record(bookID: bookID,
                            chapterIndex: chapterIndex)
        return ChapterDownloadPolicy.status(
            record: record,
            currentFingerprint: currentFingerprint,
            waitingWiFi: waitingForWiFi
                && record?.id == activeID,
            isDeleting: record.map {
                deletingIDs.contains($0.id)
            } ?? false)
    }

    var isBusy: Bool { queueTask != nil }
    var queuedCount: Int { queue.count }
    var totalBytes: Int64 {
        bytesByBook.values.reduce(0, +)
    }
    func downloadedChapterCount(bookID: UUID) -> Int {
        records.values.filter {
            $0.bookID == bookID && $0.state == .completed
        }.count
    }

    // MARK: - 入队

    /// 入队下载所选章节。返回 nil 表示已入队（状态在
    /// 目录/听书页可见）；返回文案表示整批未入队原因
    /// （离线引擎/未选配置/已全部下载），界面明示。
    @discardableResult
    func enqueue(requests: [ChapterDownloadRequest],
                 settings: TTSSettings,
                 nrsConfig: NRSConfig?,
                 pronunciation: [PronunciationRule]) -> String? {
        guard settings.engine != .offline else {
            return ChapterDownloadPolicy.offlineMessage
        }
        if settings.engine == .nrs, nrsConfig == nil {
            return "未选中听书配置，或选中的配置已被删除，"
                + "请在听书页重新选择引擎后再下载"
        }
        let fingerprint = AzureTTSPlayer
            .synthesisContextFingerprint(
                settings: settings, nrsConfig: nrsConfig,
                pronunciation: pronunciation)
        var enqueued = 0
        var skippedDownloaded = 0
        var skippedActive = 0
        for request in requests {
            if let existing = records[request.id],
               existing.state == .queued
                || existing.state == .downloading {
                skippedActive += 1
                continue
            }
            // 逐句键与播放同口径：对话句换对话音色分键
            var keys: [String] = []
            keys.reserveCapacity(request.sentences.count)
            var keyFailed = false
            for (index, sentence) in
                request.sentences.enumerated() {
                let sentenceSettings = settings.synthesisSettings(
                    isDialogue: request.dialogueFlags[index])
                guard let key = AzureTTSPlayer.cacheKey(
                    sentence: sentence,
                    settings: sentenceSettings,
                    nrsConfig: nrsConfig,
                    pronunciation: pronunciation) else {
                    keyFailed = true
                    break
                }
                keys.append(key)
            }
            if keyFailed {
                return "当前引擎无法合成下载，请检查听书引擎配置"
            }
            if let existing = records[request.id],
               existing.state == .completed,
               existing.fingerprint == fingerprint,
               Set(keys).allSatisfy(TTSAudioCache.exists) {
                skippedDownloaded += 1
                continue
            }
            let done = keys.filter(TTSAudioCache.exists).count
            var record = records[request.id]
                ?? ChapterDownloadRecord(
                    bookID: request.bookID,
                    chapterIndex: request.chapterIndex,
                    bookTitle: request.bookTitle,
                    chapterTitle: request.chapterTitle,
                    keys: keys, pinnedKeys: [],
                    fingerprint: fingerprint, state: .queued,
                    doneCount: done, failureMessage: nil,
                    updatedAt: Date())
            record.bookTitle = request.bookTitle
            record.chapterTitle = request.chapterTitle
            record.keys = keys
            record.pinnedKeys = Array(
                Set(record.pinnedKeys).union(keys)).sorted()
            record.fingerprint = fingerprint
            record.doneCount = done
            record.updatedAt = Date()
            if request.sentences.isEmpty {
                // 过滤后无句：明确失败不静默跳过
                record.state = .failed
                record.failureMessage =
                    "本章无可朗读句子（过滤后为空），无需下载"
                records[request.id] = record
                continue
            }
            record.state = .queued
            record.failureMessage = nil
            records[request.id] = record
            // 入队即钉住：已缓存句立即豁免清理，
            // 排队期间不被保留策略清掉
            TTSAudioCache.pin(keys: keys)
            queue.append(Job(request: request,
                             settings: settings,
                             nrsConfig: nrsConfig,
                             pronunciation: pronunciation,
                             keys: keys,
                             fingerprint: fingerprint))
            enqueued += 1
        }
        persist()
        if enqueued > 0 {
            startQueueIfNeeded()
            return nil
        }
        if skippedDownloaded > 0, skippedActive == 0 {
            return "所选章节已下载（当前音色），离线可直接听"
        }
        if skippedActive > 0 {
            return "所选章节已在下载队列中"
        }
        return "没有可下载的章节"
    }

    // MARK: - 取消 / 删除

    func cancel(id: String) {
        if let index = queue.firstIndex(where: { $0.id == id }) {
            queue.remove(at: index)
            applyCancelled(id: id)
            persist()
            return
        }
        if activeID == id {
            chapterTask?.cancel()
        }
    }

    func cancelAll() {
        let queued = queue
        queue = []
        for job in queued { applyCancelled(id: job.id) }
        if activeID != nil { chapterTask?.cancel() }
        persist()
    }

    /// 删除一章下载：释放钉住与音频文件（共用键保留）。
    /// 正在下载的先取消、任务收尾后真正删除。
    func delete(id: String) {
        guard records[id] != nil else { return }
        if let index = queue.firstIndex(where: { $0.id == id }) {
            queue.remove(at: index)
            removeRecord(id: id)
            persist()
            refreshBytes()
            return
        }
        if activeID == id {
            deletingIDs.insert(id)
            chapterTask?.cancel()
            return
        }
        removeRecord(id: id)
        persist()
        refreshBytes()
    }

    /// 取消本书全部排队/下载中章节（其它书不受影响）
    func cancelBook(bookID: UUID) {
        let queued = queue.filter {
            $0.request.bookID == bookID
        }
        queue.removeAll { $0.request.bookID == bookID }
        for job in queued { applyCancelled(id: job.id) }
        if let activeID,
           records[activeID]?.bookID == bookID {
            chapterTask?.cancel()
        }
        persist()
    }

    func deleteAll() {
        for id in Array(records.keys) { delete(id: id) }
    }

    /// 章节修正后重映射本书下载记录（D-132）：
    /// mapping 旧下标→新下标（内容未变章，章名一并
    /// 更新）；映射 nil 的章内容已被拆/并，删记录
    /// 释放钉住与独占音频（共用键保留），重下才算
    /// 已下载。结构修正前 Store 已拦截排队/下载中，
    /// 这里不会动正在跑的任务；改名时任务下标不变、
    /// 只更新记录章名，任务收尾不覆盖章名。
    func remapChapters(bookID: UUID,
                       mapping: [Int: Int?],
                       titles: [Int: String]) {
        let mine = records.values.filter { $0.bookID == bookID }
        guard !mine.isEmpty else { return }
        var kept: [ChapterDownloadRecord] = []
        var removed: [ChapterDownloadRecord] = []
        for record in mine {
            if let target = mapping[record.chapterIndex],
               let newIndex = target {
                var moved = record
                moved.chapterIndex = newIndex
                if let title = titles[newIndex] {
                    moved.chapterTitle = title
                }
                moved.updatedAt = Date()
                kept.append(moved)
            } else {
                removed.append(record)
            }
        }
        for record in mine { records[record.id] = nil }
        for record in kept { records[record.id] = record }
        // 被删记录已不在 records 里：独占判定只对
        // 保留记录，与保留章共用的键不删；被删章
        // 之间共用的键随删除一并释放
        for record in removed {
            let others = Array(records.values)
            let exclusive = ChapterDownloadPolicy.exclusiveKeys(
                of: record, others: others)
            TTSAudioCache.unpin(keys: exclusive)
            for key in exclusive { TTSAudioCache.remove(key: key) }
            deletingIDs.remove(record.id)
        }
        persist()
        refreshBytes()
    }

    /// 删书连带删该书全部下载（LibraryStore 调用）
    func deleteBooks(ids: Set<UUID>) {
        for record in records.values
        where ids.contains(record.bookID) {
            delete(id: record.id)
        }
    }

    private func applyCancelled(id: String) {
        guard var record = records[id] else { return }
        let existing = record.keys
            .filter(TTSAudioCache.exists).count
        record.doneCount = existing
        if existing == 0,
           !record.pinnedKeys.contains(
               where: TTSAudioCache.exists) {
            // 一句没下到且无旧下载文件：回到未下载，
            // 不留失败记录；换音色重下取消时旧批文件
            // 还在，保留记录可删除/续下，不误删旧下载
            removeRecord(id: id)
            return
        }
        record.state = .failed
        record.failureMessage =
            ChapterDownloadPolicy.cancelledMessage
        record.updatedAt = Date()
        records[id] = record
    }

    private func removeRecord(id: String) {
        guard let record = records[id] else { return }
        let others = records.values.filter { $0.id != id }
        let exclusive = ChapterDownloadPolicy.exclusiveKeys(
            of: record, others: Array(others))
        TTSAudioCache.unpin(keys: exclusive)
        for key in exclusive { TTSAudioCache.remove(key: key) }
        records[id] = nil
        deletingIDs.remove(id)
    }

    // MARK: - 队列执行

    private func startQueueIfNeeded() {
        guard queueTask == nil, !queue.isEmpty else { return }
        beginBackgroundTask()
        queueTask = Task { @MainActor [weak self] in
            while let self, !self.queue.isEmpty {
                let job = self.queue.removeFirst()
                self.activeID = job.id
                let task = Task<ChapterOutcome, Never> {
                    @MainActor [weak self] in
                    guard let self else { return .cancelled }
                    return await self.runChapter(job)
                }
                self.chapterTask = task
                let outcome = await task.value
                self.chapterTask = nil
                self.activeID = nil
                self.waitingForWiFi = false
                self.finishChapter(job: job, outcome: outcome)
                if case .failed(let message, let retryable)
                    = outcome,
                   ChapterDownloadPolicy.shouldStopQueue(
                       retryable: retryable),
                   !self.queue.isEmpty {
                    // 配置类失败停整队，排队章同因标记
                    // 失败明示，不逐章白试
                    let remaining = self.queue
                    self.queue = []
                    for pending in remaining {
                        if var record = self.records[pending.id] {
                            record.state = .failed
                            record.failureMessage =
                                "已停止下载：\(message)"
                            record.updatedAt = Date()
                            self.records[pending.id] = record
                        }
                    }
                    self.persist()
                }
            }
            self?.queueTask = nil
            self?.endBackgroundTask()
            self?.refreshBytes()
        }
    }

    private func finishChapter(job: Job,
                               outcome: ChapterOutcome) {
        if deletingIDs.contains(job.id) {
            removeRecord(id: job.id)
            persist()
            refreshBytes()
            return
        }
        guard var record = records[job.id] else { return }
        switch outcome {
        case .completed:
            record.state = .completed
            record.doneCount = record.totalCount
            record.failureMessage = nil
        case .failed(let message, _):
            record.state = .failed
            record.failureMessage = message
            record.doneCount = record.keys
                .filter(TTSAudioCache.exists).count
        case .cancelled:
            applyCancelled(id: job.id)
            persist()
            refreshBytes()
            return
        }
        record.updatedAt = Date()
        records[job.id] = record
        persist()
        refreshBytes()
    }

    /// 一章合成：未缓存句按 key 去重、2 并行（与播放
    /// 预缓存同并发），逐批更新进度落盘；仅 WiFi 时
    /// 非 WiFi 暂停等待不失败；失败明确带句号与原因。
    private func runChapter(_ job: Job) async -> ChapterOutcome {
        if var record = records[job.id] {
            record.state = .downloading
            record.failureMessage = nil
            record.updatedAt = Date()
            records[job.id] = record
            persist()
        }
        // 待合成工作项：同 key 多句只合成一次，
        // positions 为该 key 覆盖的句数（进度口径）
        struct WorkItem {
            var key: String
            var sentence: String
            var isDialogue: Bool
            var firstIndex: Int
            var positions: Int
        }
        var pending: [WorkItem] = []
        var seenKeys: Set<String> = []
        for (index, key) in job.keys.enumerated()
        where !TTSAudioCache.exists(key: key) {
            if seenKeys.contains(key) {
                if let i = pending.firstIndex(
                    where: { $0.key == key }) {
                    pending[i].positions += 1
                }
                continue
            }
            seenKeys.insert(key)
            pending.append(WorkItem(
                key: key,
                sentence: job.request.sentences[index],
                isDialogue: job.request.dialogueFlags[index],
                firstIndex: index, positions: 1))
        }
        var done = job.keys.count
            - pending.reduce(0) { $0 + $1.positions }
        updateProgress(id: job.id, done: done)

        while !pending.isEmpty {
            if Task.isCancelled { return .cancelled }
            // 等待/排队期间播放可能已合成同句：命中
            // 直接计完成，不重复合成
            var stillPending: [WorkItem] = []
            for item in pending {
                if TTSAudioCache.exists(key: item.key) {
                    done += item.positions
                } else {
                    stillPending.append(item)
                }
            }
            pending = stillPending
            updateProgress(id: job.id, done: done)
            if pending.isEmpty { break }

            // 仅 WiFi 尊重：非 WiFi 暂停等待，连上
            // 自动继续；中途关开关立即解除
            let wifiOnly = wifiOnlyOverride
                ?? job.settings.wifiOnlySynthesis
            if wifiOnly, !isWiFi() {
                waitingForWiFi = true
                try? await Task.sleep(
                    nanoseconds: 1_000_000_000)
                if Task.isCancelled {
                    waitingForWiFi = false
                    return .cancelled
                }
                continue
            }
            waitingForWiFi = false

            let batch = Array(pending.prefix(2))
            pending.removeFirst(batch.count)
            var mutableSettings = job.settings
            mutableSettings.wifiOnlySynthesis = wifiOnly
            let settings = mutableSettings
            let synthesizer = self.synthesizer
            let config = job.nrsConfig
            let pronunciation = job.pronunciation
            let results = await withTaskGroup(
                of: (WorkItem,
                     AzureTTSPlayer.SynthesisOutcome).self
            ) { group in
                for item in batch {
                    group.addTask {
                        let sentenceSettings = settings
                            .synthesisSettings(
                                isDialogue: item.isDialogue)
                        let outcome = await synthesizer(
                            item.sentence, sentenceSettings,
                            config, pronunciation)
                        return (item, outcome)
                    }
                }
                var collected: [(WorkItem,
                                 AzureTTSPlayer
                                     .SynthesisOutcome)] = []
                for await result in group {
                    collected.append(result)
                }
                return collected
            }
            if Task.isCancelled { return .cancelled }
            var wifiBlocked: [WorkItem] = []
            for (item, outcome) in results {
                switch outcome {
                case .success:
                    done += item.positions
                case .failure(let message, let retryable):
                    if message == WiFiOnlySynthesisPolicy
                        .blockedMessage {
                        // 判定与合成间网络切换的竞态：
                        // 回队列等 WiFi，不算失败
                        wifiBlocked.append(item)
                    } else {
                        updateProgress(id: job.id, done: done)
                        return .failed(
                            message: "第 \(item.firstIndex + 1) 句"
                                + "合成失败：\(message)",
                            retryable: retryable)
                    }
                }
            }
            pending = wifiBlocked + pending
            updateProgress(id: job.id, done: done)
        }
        // 合成成功但落盘失败（磁盘满等）不冒充已下载：
        // 逐键验盘，缺失明确失败可续下
        let landed = job.keys.filter(TTSAudioCache.exists).count
        guard landed == job.keys.count else {
            return .failed(
                message: "部分句子音频未落盘（\(landed)/"
                    + "\(job.keys.count) 句），"
                    + "请检查存储空间后继续下载",
                retryable: true)
        }
        return .completed
    }

    private func updateProgress(id: String, done: Int) {
        guard var record = records[id],
              record.doneCount != done else { return }
        record.doneCount = done
        record.updatedAt = Date()
        records[id] = record
        persist()
    }

    // MARK: - 持久化与对账

    private func loadRecords() {
        let loaded = (try? Data(contentsOf: recordsFileURL))
            .flatMap { try? JSONDecoder().decode(
                [ChapterDownloadRecord].self, from: $0) } ?? []
        var reconciled: [String: ChapterDownloadRecord] = [:]
        for var record in loaded {
            let existing = record.keys
                .filter(TTSAudioCache.exists).count
            record.doneCount = existing
            switch record.state {
            case .queued, .downloading:
                // 进程被杀/挂起中断：明确失败可续下，
                // 不冒充还在下载
                record.state = .failed
                record.failureMessage =
                    ChapterDownloadPolicy.interruptedMessage
            case .completed where existing < record.totalCount:
                record.state = .failed
                record.failureMessage =
                    "已下载文件不完整（\(existing)/"
                    + "\(record.totalCount) 句），可继续下载"
            case .completed, .failed:
                break
            }
            reconciled[record.id] = record
            // 钉住集合与记录对账：pin 文件丢失时
            // 按记录恢复豁免
            TTSAudioCache.pin(keys: record.pinnedKeys)
        }
        records = reconciled
        refreshBytes()
    }

    private func persist() {
        let fm = FileManager.default
        try? fm.createDirectory(at: directory,
                                withIntermediateDirectories: true)
        var url = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
        let list = records.values.sorted {
            ($0.bookID.uuidString, $0.chapterIndex)
                < ($1.bookID.uuidString, $1.chapterIndex)
        }
        if let data = try? JSONEncoder().encode(list) {
            try? data.write(to: recordsFileURL, options: .atomic)
        }
    }

    private func refreshBytes() {
        var byBook: [UUID: Int64] = [:]
        var keysByBook: [UUID: Set<String>] = [:]
        for record in records.values {
            keysByBook[record.bookID, default: []]
                .formUnion(record.pinnedKeys)
        }
        for (bookID, keys) in keysByBook {
            byBook[bookID] = TTSAudioCache.bytes(forKeys: keys)
        }
        bytesByBook = byBook
    }

    // MARK: - 后台断言

    /// 离开页面/切后台继续下载：后台任务断言争取
    /// 系统给的时间；断言过期进程仍可能被挂起，
    /// 记录保持下载中、重启按中断对账可续下。
    private func beginBackgroundTask() {
        guard backgroundTaskID == .invalid else { return }
        backgroundTaskID = UIApplication.shared
            .beginBackgroundTask(withName: "ChapterDownload") {
                [weak self] in
                Task { @MainActor in
                    self?.endBackgroundTask()
                }
            }
    }

    private func endBackgroundTask() {
        guard backgroundTaskID != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTaskID)
        backgroundTaskID = .invalid
    }
}
