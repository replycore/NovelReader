import XCTest
@testable import NovelReader

/// D-41：自动深色/恢复默认/字体面映射；D-42 图标为资源不测
final class Wave7AppearanceFontTests: XCTestCase {

    func testAppearanceModeDefaultAndScheme() {
        XCTAssertEqual(AppearanceMode.system.colorScheme, nil)
        XCTAssertEqual(AppearanceMode.light.colorScheme, .light)
        XCTAssertEqual(AppearanceMode.dark.colorScheme, .dark)
    }

    func testAppearanceDetailTextFollowsSelection() {
        // D-56：说明文案按选择，不写死跟随系统
        XCTAssertTrue(AppearanceMode.system.detailText.hasPrefix("跟随系统"))
        XCTAssertTrue(AppearanceMode.light.detailText.hasPrefix("浅色"))
        XCTAssertTrue(AppearanceMode.dark.detailText.hasPrefix("深色"))
        XCTAssertEqual(Set(AppearanceMode.allCases.map(\.detailText)).count, 3)
    }

    func testDisplaySettingsAutoNight() {
        var settings = ReaderSettings() // 默认米黄 + 跟随自动夜间
        XCTAssertEqual(settings.displaySettings(colorScheme: .dark).themeName, "纯黑")
        XCTAssertEqual(settings.displaySettings(colorScheme: .light).themeName, "米黄")
        // 显示副本不改存储设置
        XCTAssertEqual(settings.themeName, "米黄")
        // 自定义色不被覆盖
        settings.useCustomColors = true
        XCTAssertEqual(settings.displaySettings(colorScheme: .dark).themeName, "米黄")
        settings.useCustomColors = false
        // 关跟随后手动主题不被覆盖
        settings.followAppearanceTheme = false
        XCTAssertEqual(settings.displaySettings(colorScheme: .dark).themeName, "米黄")
        // 背景图不被覆盖
        settings.followAppearanceTheme = true
        settings.backgroundImageName = "bg.jpg"
        XCTAssertEqual(settings.displaySettings(colorScheme: .dark).themeName, "米黄")
        // 已是深色主题保持
        settings.backgroundImageName = nil
        settings.themeName = "深灰"
        XCTAssertEqual(settings.displaySettings(colorScheme: .dark).themeName, "深灰")
    }

    func testFollowAppearanceOldJSONDefaultsTrue() throws {
        let json = #"{"font":"楷体","themeName":"米黄"}"#
        let settings = try JSONDecoder().decode(ReaderSettings.self, from: Data(json.utf8))
        XCTAssertTrue(settings.followAppearanceTheme)
    }

    func testFontPostScriptNames() {
        XCTAssertEqual(ReaderFont.song.postScriptName(weight: .regular), "STSongti-SC-Regular")
        XCTAssertEqual(ReaderFont.song.postScriptName(weight: .bold), "STSongti-SC-Black")
        XCTAssertEqual(ReaderFont.kai.postScriptName(weight: .regular), "STKaiti-SC-Regular")
        XCTAssertEqual(ReaderFont.kai.postScriptName(weight: .light), "STKaiti-SC-Regular")
        XCTAssertEqual(ReaderFont.yuan.postScriptName(weight: .regular), "STYuanti-SC-Regular")
        XCTAssertNil(ReaderFont.hei.postScriptName(weight: .regular))
        XCTAssertFalse(ReaderFont.kai.hasExactWeightFace(.light))
        XCTAssertTrue(ReaderFont.song.hasExactWeightFace(.light))
        XCTAssertTrue(ReaderFont.hei.isAvailable(weight: .regular))
    }

    func testTTSResetKeepsVoice() {
        var settings = TTSSettings()
        settings.region = "eastus"
        settings.voice = "zh-CN-YunxiNeural"
        settings.rate = 40
        settings.pauses.comma = 999
        settings.preCacheChars = 0
        settings.audioCacheDays = 90
        settings.sleepMinutes = 30
        settings.backgroundPlayback = false
        settings.resetToDefaultsKeepingVoice()
        let d = TTSSettings()
        XCTAssertEqual(settings.region, "eastus")
        XCTAssertEqual(settings.voice, "zh-CN-YunxiNeural")
        XCTAssertEqual(settings.rate, d.rate)
        XCTAssertEqual(settings.pauses, d.pauses)
        XCTAssertEqual(settings.preCacheChars, d.preCacheChars)
        XCTAssertEqual(settings.audioCacheDays, d.audioCacheDays)
        XCTAssertEqual(settings.sleepMinutes, d.sleepMinutes)
        XCTAssertEqual(settings.backgroundPlayback, d.backgroundPlayback)
    }

    func testReaderResetIsFactoryDefault() {
        var settings = ReaderSettings()
        settings.fontSize = 28
        settings.themeName = "纯黑"
        settings = ReaderSettings()
        XCTAssertEqual(settings, ReaderSettings())
        XCTAssertEqual(settings.font, .song)
        XCTAssertEqual(settings.themeName, "米黄")
    }
}
