import XCTest
@testable import NovelReader

/// D-131 整章/多章预合成下载：状态派生、范围夹取、
/// 共用键删除保护、钉住豁免淘汰/清理、管理器队列
/// 全流程（假合成器按播放同 cache key 真落盘）。
@MainActor
final class Wave90ChapterDownloadTests: XCTestCase {

    private func record(state: ChapterDownloadRecord.State,
                        done: Int = 0, total: Int = 4,
                        fingerprint: String = "fp1",
                        message: String? = nil)
        -> ChapterDownloadRecord {
        ChapterDownloadRecord(
            bookID: UUID(), chapterIndex: 0, bookTitle: "书",
            chapterTitle: "章",
            keys: (0..<total).map { "k\($0)" },
            pinnedKeys: (0..<total).map { "k\($0)" },
            fingerprint: fingerprint, state: state,
            doneCount: done, failureMessage: message,
            updatedAt: Date())
    }

    func testStatusDerivation() {
        XCTAssertEqual(
            ChapterDownloadPolicy.status(
                record: nil, currentFingerprint: "fp1"),
            .notDownloaded)
        XCTAssertEqual(
            ChapterDownloadPolicy.status(
                record: record(state: .downloading, done: 2),
                currentFingerprint: "fp1", waitingWiFi: true),
            .downloading(done: 2, total: 4, waitingWiFi: true))
        XCTAssertEqual(
            ChapterDownloadPolicy.status(
                record: record(state: .queued, done: 1),
                currentFingerprint: "fp1"),
            .queued(done: 1, total: 4))
        XCTAssertEqual(
            ChapterDownloadPolicy.status(
                record: record(state: .completed, done: 4),
                currentFingerprint: "fp1"),
            .downloaded(total: 4, staleVoice: false))
        // 换音色：已下载但标音色已变，不冒充可命中
        XCTAssertEqual(
            ChapterDownloadPolicy.status(
                record: record(state: .completed, done: 4),
                currentFingerprint: "fp2"),
            .downloaded(total: 4, staleVoice: true))
        XCTAssertEqual(
            ChapterDownloadPolicy.status(
                record: record(state: .failed, done: 3,
                               message: "网络失败"),
                currentFingerprint: "fp1"),
            .failed(message: "网络失败", done: 3, total: 4))
    }

    func testChapterIndicesClamping() {
        XCTAssertEqual(
            ChapterDownloadPolicy.chapterIndices(
                start: 0, count: 1, totalChapters: 10), [0])
        XCTAssertEqual(
            ChapterDownloadPolicy.chapterIndices(
                start: 8, count: 5, totalChapters: 10), [8, 9])
        XCTAssertEqual(
            ChapterDownloadPolicy.chapterIndices(
                start: 10, count: 5, totalChapters: 10), [])
        XCTAssertEqual(
            ChapterDownloadPolicy.chapterIndices(
                start: -1, count: 5, totalChapters: 10), [])
        XCTAssertEqual(
            ChapterDownloadPolicy.progressFraction(done: 1,
                                                   total: 4),
            0.25)
        XCTAssertEqual(
            ChapterDownloadPolicy.progressFraction(done: 9,
                                                   total: 4), 1)
    }

    func testExclusiveKeysKeepShared() {
        var mine = record(state: .completed, done: 4)
        mine.pinnedKeys = ["a", "b", "shared"]
        var other = record(state: .completed, done: 4)
        other.pinnedKeys = ["shared", "c"]
        XCTAssertEqual(
            ChapterDownloadPolicy.exclusiveKeys(
                of: mine, others: [other]),
            ["a", "b"])
    }

    func testEvictionExemptsPinned() {
        let now = Date()
        let files = [
            TTSAudioCache.CacheFileInfo(
                name: "pinned.mp3", bytes: 900,
                lastAccess: now.addingTimeInterval(-100)),
            TTSAudioCache.CacheFileInfo(
                name: "old.mp3", bytes: 500,
                lastAccess: now.addingTimeInterval(-50)),
            TTSAudioCache.CacheFileInfo(
                name: "new.mp3", bytes: 500, lastAccess: now),
        ]
        // 总量 1900 > 上限 1000：钉住最旧也不淘汰，
        // 只淘汰未钉住的，仍超上限也保留下载
        XCTAssertEqual(
            TTSAudioCache.evictionVictims(
                files: files, maxBytes: 1000,
                pinnedNames: ["pinned.mp3"]),
            ["old.mp3", "new.mp3"])
        // 无钉住时旧口径不变
        XCTAssertEqual(
            TTSAudioCache.evictionVictims(
                files: files, maxBytes: 1000),
            ["pinned.mp3"])
    }

    func testPinnedSurvivesPruneAndZeroDaysLoad() {
        let key = "wave90-\(UUID().uuidString)"
        defer {
            TTSAudioCache.unpin(keys: [key])
            TTSAudioCache.remove(key: key)
        }
        // 保留 0 天也落盘（下载钉住）
        TTSAudioCache.store(data: Data([1, 2, 3]), key: key,
                            days: 0, pinned: true)
        XCTAssertTrue(TTSAudioCache.exists(key: key))
        XCTAssertTrue(TTSAudioCache.isPinned(key: key))
        // 清全部（立即清除缓存）豁免钉住
        TTSAudioCache.clearAll()
        XCTAssertTrue(TTSAudioCache.exists(key: key))
        // 保留 0 天播放仍命中
        XCTAssertEqual(
            TTSAudioCache.load(key: key, days: 0),
            Data([1, 2, 3]))
        // 解钉后清全部可删
        TTSAudioCache.unpin(keys: [key])
        TTSAudioCache.clearAll()
        XCTAssertFalse(TTSAudioCache.exists(key: key))
    }

    func testCacheKeyNilForOfflineAndMissingNRS() {
        var settings = TTSSettings()
        settings.engine = .offline
        XCTAssertNil(AzureTTSPlayer.cacheKey(
            sentence: "你好。", settings: settings,
            nrsConfig: nil))
        settings.engine = .nrs
        XCTAssertNil(AzureTTSPlayer.cacheKey(
            sentence: "你好。", settings: settings,
            nrsConfig: nil))
        settings.engine = .azure
        XCTAssertNotNil(AzureTTSPlayer.cacheKey(
            sentence: "你好。", settings: settings,
            nrsConfig: nil))
    }

    // MARK: - 管理器全流程

    private func tempDirectory() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "wave90-\(UUID().uuidString)", isDirectory: true)
    }

    private func waitIdle(
        _ manager: ChapterDownloadManager) async {
        for _ in 0..<200 {
            if !manager.isBusy { return }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("下载队列未在时限内结束")
    }

    /// 假合成器：按播放同 cache key 落盘钉住，
    /// 与真实 synthesize 的落盘口径一致
    private func storingSynthesizer()
        -> ChapterDownloadManager.Synthesizer {
        { sentence, settings, config, pronunciation in
            guard let key = AzureTTSPlayer.cacheKey(
                sentence: sentence, settings: settings,
                nrsConfig: config,
                pronunciation: pronunciation) else {
                return .failure("无缓存键")
            }
            TTSAudioCache.store(
                data: Data(sentence.utf8), key: key,
                days: settings.audioCacheDays, pinned: true)
            return .success(Data(sentence.utf8))
        }
    }

    func testManagerDownloadsPersistsAndDeletes() async {
        let dir = tempDirectory()
        let bookID = UUID()
        let marker = UUID().uuidString
        let sentences = ["第一句\(marker)。", "第二句\(marker)。",
                         "第一句\(marker)。"]
        let manager = ChapterDownloadManager(
            directory: dir, synthesizer: storingSynthesizer(),
            isWiFi: { true })
        var settings = TTSSettings()
        settings.audioCacheDays = 0 // 下载不受保留天数影响
        let request = ChapterDownloadRequest(
            bookID: bookID, bookTitle: "书", chapterIndex: 2,
            chapterTitle: "第三章", sentences: sentences)
        XCTAssertNil(manager.enqueue(
            requests: [request], settings: settings,
            nrsConfig: nil, pronunciation: []))
        await waitIdle(manager)
        let record = manager.record(bookID: bookID,
                                    chapterIndex: 2)
        XCTAssertEqual(record?.state, .completed)
        XCTAssertEqual(record?.doneCount, 3)
        // 重复句同键，文件都在盘且钉住
        for key in Set(record?.keys ?? []) {
            XCTAssertTrue(TTSAudioCache.exists(key: key))
            XCTAssertTrue(TTSAudioCache.isPinned(key: key))
            // 播放口径：保留 0 天仍命中
            XCTAssertNotNil(
                TTSAudioCache.load(key: key, days: 0))
        }
        // 重启（新管理器同目录）：状态持久可见
        let relaunched = ChapterDownloadManager(
            directory: dir, synthesizer: storingSynthesizer(),
            isWiFi: { true })
        XCTAssertEqual(
            relaunched.record(bookID: bookID,
                              chapterIndex: 2)?.state,
            .completed)
        // 已下载再入队整批跳过并明示
        XCTAssertNotNil(relaunched.enqueue(
            requests: [request], settings: settings,
            nrsConfig: nil, pronunciation: []))
        // 删除释放文件与钉住
        let keys = Set(record?.keys ?? [])
        relaunched.delete(id: request.id)
        XCTAssertNil(relaunched.record(bookID: bookID,
                                       chapterIndex: 2))
        for key in keys {
            XCTAssertFalse(TTSAudioCache.exists(key: key))
            XCTAssertFalse(TTSAudioCache.isPinned(key: key))
        }
        try? FileManager.default.removeItem(at: dir)
    }

    func testManagerFailureStopsQueueOnConfigError() async {
        let dir = tempDirectory()
        let bookID = UUID()
        let manager = ChapterDownloadManager(
            directory: dir,
            synthesizer: { _, _, _, _ in
                .failure("未填 Azure 密钥", retryable: false)
            },
            isWiFi: { true })
        let requests = (0..<2).map { index in
            ChapterDownloadRequest(
                bookID: bookID, bookTitle: "书",
                chapterIndex: index, chapterTitle: "第\(index)章",
                sentences: ["句子\(UUID().uuidString)。"])
        }
        XCTAssertNil(manager.enqueue(
            requests: requests, settings: TTSSettings(),
            nrsConfig: nil, pronunciation: []))
        await waitIdle(manager)
        // 本章失败带句号原因，排队章同因停队明示
        let first = manager.record(bookID: bookID,
                                   chapterIndex: 0)
        XCTAssertEqual(first?.state, .failed)
        XCTAssertTrue(first?.failureMessage?
            .contains("第 1 句合成失败") == true)
        let second = manager.record(bookID: bookID,
                                    chapterIndex: 1)
        XCTAssertEqual(second?.state, .failed)
        XCTAssertTrue(second?.failureMessage?
            .contains("已停止下载") == true)
        manager.deleteAll()
        try? FileManager.default.removeItem(at: dir)
    }

    func testManagerOfflineRejectedExplicitly() {
        let manager = ChapterDownloadManager(
            directory: tempDirectory(),
            synthesizer: storingSynthesizer(),
            isWiFi: { true })
        var settings = TTSSettings()
        settings.engine = .offline
        let message = manager.enqueue(
            requests: [ChapterDownloadRequest(
                bookID: UUID(), bookTitle: "书", chapterIndex: 0,
                chapterTitle: "章", sentences: ["你好。"])],
            settings: settings, nrsConfig: nil,
            pronunciation: [])
        XCTAssertEqual(message,
                       ChapterDownloadPolicy.offlineMessage)
        XCTAssertTrue(manager.records.isEmpty)
    }

    func testManagerWaitsForWiFiThenContinues() async {
        let dir = tempDirectory()
        let bookID = UUID()
        // 前两次判定非 WiFi，之后连上：等待不失败
        final class Counter: @unchecked Sendable {
            var value = 0
            let lock = NSLock()
            func next() -> Bool {
                lock.lock(); defer { lock.unlock() }
                value += 1
                return value > 2
            }
        }
        let counter = Counter()
        let manager = ChapterDownloadManager(
            directory: dir, synthesizer: storingSynthesizer(),
            isWiFi: { counter.next() })
        var settings = TTSSettings()
        settings.wifiOnlySynthesis = true
        let request = ChapterDownloadRequest(
            bookID: bookID, bookTitle: "书", chapterIndex: 0,
            chapterTitle: "章",
            sentences: ["等网句\(UUID().uuidString)。"])
        XCTAssertNil(manager.enqueue(
            requests: [request], settings: settings,
            nrsConfig: nil, pronunciation: []))
        await waitIdle(manager)
        XCTAssertEqual(
            manager.record(bookID: bookID,
                           chapterIndex: 0)?.state, .completed)
        manager.deleteAll()
        try? FileManager.default.removeItem(at: dir)
    }

    func testInterruptedRecordReconciledOnLaunch() throws {
        let dir = tempDirectory()
        try FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true)
        let bookID = UUID()
        var interrupted = record(state: .downloading, done: 2)
        interrupted.bookID = bookID
        interrupted.keys = ["wave90-missing-\(UUID())"]
        interrupted.pinnedKeys = interrupted.keys
        let data = try JSONEncoder().encode([interrupted])
        try data.write(to: dir.appendingPathComponent(
            "records.json"))
        let manager = ChapterDownloadManager(
            directory: dir, synthesizer: storingSynthesizer(),
            isWiFi: { true })
        let loaded = manager.record(bookID: bookID,
                                    chapterIndex: 0)
        XCTAssertEqual(loaded?.state, .failed)
        XCTAssertEqual(loaded?.failureMessage,
                       ChapterDownloadPolicy.interruptedMessage)
        XCTAssertEqual(loaded?.doneCount, 0)
        manager.deleteAll()
        try? FileManager.default.removeItem(at: dir)
    }
}
