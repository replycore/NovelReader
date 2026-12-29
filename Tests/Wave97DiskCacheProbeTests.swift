import XCTest
@testable import NovelReader

/// D-138：已缓存音频跨重启有效，进度探盘口径
final class Wave97DiskCacheProbeTests: XCTestCase {

    func testEffectiveCachedUnionAndSimulateExcludesDisk() {
        // 重启后内存空、盘上有：有效已缓存 = 盘上句，
        // 进度不再从 1 慢慢涨
        XCTAssertEqual(
            DiskCacheProbePolicy.effectiveCachedIndices(
                memory: [], disk: [3, 4, 5],
                simulatingOutage: false),
            [3, 4, 5])
        XCTAssertEqual(
            DiskCacheProbePolicy.effectiveCachedIndices(
                memory: [3], disk: [4, 5],
                simulatingOutage: false),
            [3, 4, 5])
        // 模拟断网落盘不读（D-122）：只认内存
        XCTAssertEqual(
            DiskCacheProbePolicy.effectiveCachedIndices(
                memory: [3], disk: [4, 5],
                simulatingOutage: true),
            [3])
    }

    func testDiskCachedNotQueuedForSynthesis() {
        // 窗口 0..<6：0 内存、1/2 盘上、3 合成中、
        // 4 已失败，只剩 5 需要排合成队列
        XCTAssertEqual(
            DiskCacheProbePolicy.indicesNeedingSynthesis(
                window: 0..<6, memory: [0], disk: [1, 2],
                inFlight: [3], pending: [],
                failed: [4], simulatingOutage: false),
            [5])
        // 模拟断网：盘上句也要排队列走模拟失败链
        XCTAssertEqual(
            DiskCacheProbePolicy.indicesNeedingSynthesis(
                window: 0..<6, memory: [0], disk: [1, 2],
                inFlight: [3], pending: [],
                failed: [4], simulatingOutage: true),
            [1, 2, 5])
    }

    func testProgressCountsDiskCachedWindowFull() {
        // 重启起播窗口全在盘上：进度直接满格
        let progress = SynthesisCacheProgress.compute(
            sentenceLengths: [100, 100, 100],
            currentIndex: 0,
            cachedIndices: DiskCacheProbePolicy
                .effectiveCachedIndices(
                    memory: [], disk: [0, 1, 2],
                    simulatingOutage: false),
            targetChars: 250)
        XCTAssertEqual(progress.cachedSentences, 3)
        XCTAssertEqual(progress.plannedSentences, 3)
        XCTAssertTrue(progress.isWindowFull)
    }

    func testIsAvailableMatchesLoadEligibility() {
        let key = "wave97-\(UUID().uuidString)"
        defer {
            TTSAudioCache.unpin(keys: [key])
            TTSAudioCache.remove(key: key)
        }
        // 盘上没有：不命中
        XCTAssertFalse(
            TTSAudioCache.isAvailable(key: key, days: 7))
        TTSAudioCache.store(
            data: Data([1, 2, 3]), key: key, days: 7)
        XCTAssertTrue(
            TTSAudioCache.isAvailable(key: key, days: 7))
        // 保留 0 天未钉住：load 不读，探盘也不认
        XCTAssertFalse(
            TTSAudioCache.isAvailable(key: key, days: 0))
        // 超期：不认（与 load 同口径）
        XCTAssertFalse(TTSAudioCache.isAvailable(
            key: key, days: 7,
            now: Date().addingTimeInterval(8 * 86_400)))
        // 钉住（整章下载）：0 天/超期都认
        TTSAudioCache.pin(keys: [key])
        XCTAssertTrue(
            TTSAudioCache.isAvailable(key: key, days: 0))
        XCTAssertTrue(TTSAudioCache.isAvailable(
            key: key, days: 7,
            now: Date().addingTimeInterval(30 * 86_400)))
    }
}
