import XCTest
@testable import NovelReader

/// D-100 悬浮球抄参考样式：胶囊显隐、语速/语调/
/// 音量夹取、当前段已读比例、音色显示名。
final class Wave60ListeningBallTests: XCTestCase {

    func testCapsuleOnlyWhileActive() {
        XCTAssertTrue(ListeningControlPolicy.capsuleVisible(
            isActive: true))
        XCTAssertFalse(ListeningControlPolicy.capsuleVisible(
            isActive: false))
    }

    func testAdjustmentsClamped() {
        XCTAssertEqual(ListeningControlPolicy.adjustedRate(
            95, delta: 10), 100)
        XCTAssertEqual(ListeningControlPolicy.adjustedRate(
            -45, delta: -10), -50)
        XCTAssertEqual(ListeningControlPolicy.adjustedPitch(
            48, delta: 5), 50)
        XCTAssertEqual(ListeningControlPolicy.adjustedPitch(
            -48, delta: -5), -50)
        XCTAssertEqual(ListeningControlPolicy.adjustedVolume(
            100, delta: 5), 100)
        XCTAssertEqual(ListeningControlPolicy.adjustedVolume(
            0, delta: 10), 10)
    }

    func testParagraphReadFraction() {
        // 段0 两句(10+30字) 段1 一句；当前段0第二句
        // 已读 (10+30)/40=1；第一句 10/40=0.25
        let lengths = [10, 30, 20]
        let paras = [0, 0, 1]
        XCTAssertEqual(ListeningControlPolicy
            .paragraphReadFraction(sentenceLengths: lengths,
                                   paragraphIndices: paras,
                                   currentIndex: 0), 0.25,
                       accuracy: 0.0001)
        XCTAssertEqual(ListeningControlPolicy
            .paragraphReadFraction(sentenceLengths: lengths,
                                   paragraphIndices: paras,
                                   currentIndex: 1), 1,
                       accuracy: 0.0001)
        // 越界/空计划返回 0 不崩
        XCTAssertEqual(ListeningControlPolicy
            .paragraphReadFraction(sentenceLengths: [],
                                   paragraphIndices: [],
                                   currentIndex: 0), 0)
        XCTAssertEqual(ListeningControlPolicy
            .paragraphReadFraction(sentenceLengths: lengths,
                                   paragraphIndices: paras,
                                   currentIndex: 9), 0)
    }

    func testVoiceDisplayName() {
        var settings = TTSSettings()
        // Azure 内置表命中中文名
        settings.engine = .azure
        settings.voice = "zh-CN-XiaoxiaoNeural"
        settings.customVoiceName = ""
        XCTAssertEqual(ListeningControlPolicy.voiceDisplayName(
            settings: settings, nrsVoiceDisplay: nil), "晓晓")
        // 收藏命中优先显示收藏名
        settings.favoriteVoices = [FavoriteVoice(
            engine: .azure, configID: nil,
            voiceName: "zh-CN-XiaoxiaoNeural", display: "云希")]
        XCTAssertEqual(ListeningControlPolicy.voiceDisplayName(
            settings: settings, nrsVoiceDisplay: nil), "云希")
        // 导入配置显示配置音色名
        settings.engine = .nrs
        settings.favoriteVoices = []
        XCTAssertEqual(ListeningControlPolicy.voiceDisplayName(
            settings: settings, nrsVoiceDisplay: "导入晓晓"),
            "导入晓晓")
        // 离线无选音色兜底
        settings.engine = .offline
        settings.offlineVoiceID = ""
        XCTAssertEqual(ListeningControlPolicy.voiceDisplayName(
            settings: settings, nrsVoiceDisplay: nil), "系统语音")
    }
}
