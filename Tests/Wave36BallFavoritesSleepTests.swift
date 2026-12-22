import XCTest
@testable import NovelReader

/// D-74 悬浮球：收藏音色 + 定时关闭快捷档
final class Wave36BallFavoritesSleepTests: XCTestCase {

    func testToggleFavoriteNoDuplicates() {
        var s = TTSSettings()
        let fav = FavoriteVoice(engine: .azure, configID: nil,
                                voiceName: "zh-CN-YunxiNeural",
                                display: "云希")
        XCTAssertTrue(s.toggleFavoriteVoice(fav))
        XCTAssertTrue(s.isFavoriteVoice(engine: .azure, configID: nil,
                                        voiceName: "zh-CN-YunxiNeural"))
        XCTAssertFalse(s.toggleFavoriteVoice(fav))
        XCTAssertTrue(s.favoriteVoices.isEmpty)
        // 同音色名不同配置是不同收藏项
        let a = FavoriteVoice(engine: .nrs, configID: "c1",
                              voiceName: "v", display: "甲")
        let b = FavoriteVoice(engine: .nrs, configID: "c2",
                              voiceName: "v", display: "乙")
        s.toggleFavoriteVoice(a); s.toggleFavoriteVoice(b)
        XCTAssertEqual(s.favoriteVoices.count, 2)
        XCTAssertNotEqual(a.id, b.id)
    }

    func testApplyFavoriteAzureAndNRS() {
        var s = TTSSettings()
        s.customVoiceName = "custom"
        s.applyFavoriteVoice(FavoriteVoice(
            engine: .azure, configID: nil,
            voiceName: "zh-CN-XiaoyiNeural", display: "晓伊"))
        XCTAssertEqual(s.engine, .azure)
        XCTAssertEqual(s.voice, "zh-CN-XiaoyiNeural")
        XCTAssertEqual(s.customVoiceName, "")
        XCTAssertTrue(s.isCurrentFavorite(FavoriteVoice(
            engine: .azure, configID: nil,
            voiceName: "zh-CN-XiaoyiNeural", display: "晓伊")))

        s.applyFavoriteVoice(FavoriteVoice(
            engine: .nrs, configID: "cfg1",
            voiceName: "zh-CN-YunjianNeural", display: "云健"))
        XCTAssertEqual(s.engine, .nrs)
        XCTAssertEqual(s.nrsConfigID, "cfg1")
        XCTAssertEqual(s.nrsVoiceByConfigID["cfg1"],
                       "zh-CN-YunjianNeural")
        XCTAssertTrue(s.isCurrentFavorite(FavoriteVoice(
            engine: .nrs, configID: "cfg1",
            voiceName: "zh-CN-YunjianNeural", display: "云健")))
        XCTAssertFalse(s.isCurrentFavorite(FavoriteVoice(
            engine: .nrs, configID: "cfg1",
            voiceName: "other", display: "其它")))
    }

    func testFavoritesCodableAndOldJSON() throws {
        var s = TTSSettings()
        s.toggleFavoriteVoice(FavoriteVoice(
            engine: .nrs, configID: "c", voiceName: "v",
            display: "音色"))
        let data = try JSONEncoder().encode(s)
        let back = try JSONDecoder().decode(TTSSettings.self, from: data)
        XCTAssertEqual(back.favoriteVoices, s.favoriteVoices)
        // 旧 JSON 无 favoriteVoices 字段取空、不丢其余
        let old = try JSONDecoder().decode(
            TTSSettings.self,
            from: Data(#"{"voice":"zh-CN-YunyangNeural"}"#.utf8))
        XCTAssertTrue(old.favoriteVoices.isEmpty)
        XCTAssertEqual(old.voice, "zh-CN-YunyangNeural")
        // 恢复默认保留收藏（同音色选择口径）
        s.resetToDefaultsKeepingVoice()
        XCTAssertEqual(s.favoriteVoices.count, 1)
    }

    func testSleepPresetRemainingText() {
        XCTAssertEqual(SleepTimerPreset.minutes, [15, 30, 45, 60])
        XCTAssertEqual(SleepTimerPreset.chapters, [1, 2, 3, 5])
        let now = Date(timeIntervalSince1970: 1_000_000)
        XCTAssertEqual(SleepTimerPreset.remainingText(
            deadline: now.addingTimeInterval(30 * 60), now: now),
            "30 分钟后停")
        XCTAssertEqual(SleepTimerPreset.remainingText(
            deadline: now.addingTimeInterval(89), now: now),
            "2 分钟后停")
        XCTAssertEqual(SleepTimerPreset.remainingText(
            deadline: now.addingTimeInterval(30), now: now),
            "不到 1 分钟后停")
        XCTAssertEqual(SleepTimerPreset.remainingText(
            deadline: now.addingTimeInterval(-5), now: now),
            "即将停止")
    }

    func testBallPanelHeightFitsPolicy() {
        // D-74 面板变高后展开底距仍夹在屏内口径
        let padding = ReaderLayoutPolicy.ballBottomPadding(
            viewHeight: 350, expanded: true)
        XCTAssertGreaterThanOrEqual(padding, 16)
        XCTAssertLessThanOrEqual(padding, 110)
        XCTAssertEqual(ReaderLayoutPolicy.ballBottomPadding(
            viewHeight: 800, expanded: false), 110)
    }
}
