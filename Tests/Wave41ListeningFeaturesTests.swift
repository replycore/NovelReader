import XCTest
@testable import NovelReader

/// D-79：听书补全（独占/全屏/常亮/锁屏显示/WiFi/
/// 全角过滤/翻页播放/后台动作/离线语音）纯逻辑
final class Wave41ListeningFeaturesTests: XCTestCase {

    func testDefaultsAndOldJSON() throws {
        let d = TTSSettings()
        XCTAssertTrue(d.exclusiveAudio)
        XCTAssertFalse(d.enterFullscreenOnPlay)
        XCTAssertFalse(d.fullscreenAutoPlay)
        XCTAssertEqual(d.fullscreenKeepAwake, .system)
        XCTAssertEqual(d.nowPlayingStyle, .bookChapter)
        XCTAssertFalse(d.wifiOnlySynthesis)
        XCTAssertFalse(d.filterFullWidthSymbols)
        XCTAssertFalse(d.pageTurnAutoPlay)
        XCTAssertEqual(d.backgroundPauseAction, .none)
        XCTAssertEqual(d.offlineVoiceID, "")
        // 旧 JSON 无 D-79 字段取默认不丢其余设置
        let old = try JSONDecoder().decode(
            TTSSettings.self,
            from: Data(#"{"voice":"v1","rate":10}"#.utf8))
        XCTAssertEqual(old.voice, "v1")
        XCTAssertTrue(old.exclusiveAudio)
        XCTAssertEqual(old.backgroundPauseAction, .none)
        // 往返
        var s = TTSSettings()
        s.engine = .offline
        s.offlineVoiceID = "com.apple.voice.test"
        s.wifiOnlySynthesis = true
        s.fullscreenKeepAwake = .always
        let back = try JSONDecoder().decode(
            TTSSettings.self,
            from: JSONEncoder().encode(s))
        XCTAssertEqual(back, s)
    }

    func testResetKeepsOfflineVoice() {
        var s = TTSSettings()
        s.offlineVoiceID = "v"
        s.exclusiveAudio = false
        s.pageTurnAutoPlay = true
        s.resetToDefaultsKeepingVoice()
        XCTAssertEqual(s.offlineVoiceID, "v")
        XCTAssertTrue(s.exclusiveAudio)
        XCTAssertFalse(s.pageTurnAutoPlay)
    }

    func testKeepAwakePolicy() {
        XCTAssertNil(FullscreenKeepAwake.system.idleTimerDisabled)
        XCTAssertEqual(FullscreenKeepAwake.always.idleTimerDisabled, true)
        XCTAssertEqual(FullscreenKeepAwake.never.idleTimerDisabled, false)
    }

    func testNowPlayingCompose() {
        var c = NowPlayingStyle.compose(
            style: .bookChapter, book: "书", chapter: "章",
            sentence: "句。")
        XCTAssertEqual(c.title, "书")
        XCTAssertEqual(c.subtitle, "章")
        c = NowPlayingStyle.compose(
            style: .chapterBook, book: "书", chapter: "章",
            sentence: "句。")
        XCTAssertEqual(c.title, "章")
        XCTAssertEqual(c.subtitle, "书")
        c = NowPlayingStyle.compose(
            style: .currentSentence, book: "书", chapter: "章",
            sentence: " 句。 ")
        XCTAssertEqual(c.title, "句。")
        XCTAssertEqual(c.subtitle, "书 · 章")
        c = NowPlayingStyle.compose(
            style: .currentSentence, book: "", chapter: "",
            sentence: "")
        XCTAssertEqual(c.title, "朗读")
        XCTAssertEqual(c.subtitle, "")
    }

    func testBackgroundPauseAction() {
        XCTAssertTrue(BackgroundPauseAction.shouldPause(
            action: .none, backgroundPlaybackEnabled: false))
        XCTAssertFalse(BackgroundPauseAction.shouldPause(
            action: .none, backgroundPlaybackEnabled: true))
        XCTAssertTrue(BackgroundPauseAction.shouldPause(
            action: .pause, backgroundPlaybackEnabled: true))
        XCTAssertFalse(BackgroundPauseAction.shouldPause(
            action: .keepPlaying, backgroundPlaybackEnabled: false))
    }

    func testWiFiOnlyPolicy() {
        XCTAssertTrue(WiFiOnlySynthesisPolicy.shouldBlock(
            enabled: true, engine: .azure, isWiFi: false))
        XCTAssertTrue(WiFiOnlySynthesisPolicy.shouldBlock(
            enabled: true, engine: .nrs, isWiFi: false))
        XCTAssertFalse(WiFiOnlySynthesisPolicy.shouldBlock(
            enabled: true, engine: .azure, isWiFi: true))
        XCTAssertFalse(WiFiOnlySynthesisPolicy.shouldBlock(
            enabled: true, engine: .offline, isWiFi: false))
        XCTAssertFalse(WiFiOnlySynthesisPolicy.shouldBlock(
            enabled: false, engine: .azure, isWiFi: false))
    }

    func testOfflineVoiceMapping() {
        XCTAssertEqual(OfflineVoicePolicy.rate(percent: 0), 0.5)
        XCTAssertEqual(OfflineVoicePolicy.rate(percent: 100), 1.0)
        XCTAssertEqual(OfflineVoicePolicy.rate(percent: -50), 0.25)
        XCTAssertEqual(OfflineVoicePolicy.pitch(percent: 0), 1.0)
        XCTAssertEqual(OfflineVoicePolicy.pitch(percent: 50), 1.5)
        XCTAssertEqual(OfflineVoicePolicy.volume(percent: 0), 1.0)
        XCTAssertEqual(OfflineVoicePolicy.volume(percent: -50), 0.5)
    }

    func testFullWidthSymbolFilter() {
        // 全角字母数字转半角，装饰符号删，中文标点保留
        XCTAssertEqual(
            FullWidthSymbolFilter.apply("ＡＢＣ１２３，他说：好！"),
            "ABC123，他说：好！")
        XCTAssertEqual(
            FullWidthSymbolFilter.apply("★☆求票★正文……——「好」"),
            "求票正文……——「好」")
        XCTAssertEqual(
            FullWidthSymbolFilter.apply("价格￥１００＄％＆＠"),
            "价格100")
        XCTAssertEqual(
            FullWidthSymbolFilter.apply("《书名》〈章〉【注】（一）·二"),
            "《书名》〈章〉【注】（一）·二")
        XCTAssertEqual(FullWidthSymbolFilter.apply(""), "")
    }

    func testPlannerFullWidthGate() {
        let chapter = Chapter(
            index: 0, title: "★第一章",
            paragraphs: ["★正文ＡＢ。"])
        var settings = TTSSettings()
        settings.prosody.enabled = false
        let off = ChapterSentencePlanner.plan(
            chapter: chapter, settings: settings, rules: [])
        XCTAssertTrue(off.sentences.joined().contains("★"))
        settings.filterFullWidthSymbols = true
        let on = ChapterSentencePlanner.plan(
            chapter: chapter, settings: settings, rules: [])
        XCTAssertFalse(on.sentences.joined().contains("★"))
        XCTAssertTrue(on.sentences.joined().contains("AB"))
        XCTAssertNotEqual(off.fingerprint, on.fingerprint)
    }

    func testOfflineFavorite() {
        var s = TTSSettings()
        let fav = FavoriteVoice(engine: .offline, configID: nil,
                                voiceName: "v1", display: "婷婷")
        s.applyFavoriteVoice(fav)
        XCTAssertEqual(s.engine, .offline)
        XCTAssertEqual(s.offlineVoiceID, "v1")
        XCTAssertTrue(s.isCurrentFavorite(fav))
    }
}
